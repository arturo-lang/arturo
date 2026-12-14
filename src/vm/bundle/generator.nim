#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/bundle/generator.nim
#=======================================================

## Bundled executable generator

#=======================================
# Libraries
#=======================================

import algorithm, options, os, osproc, re
import sequtils, strutils, sugar, tables

import std/private/ospaths2

when defined(DEV):
    import std/private/osdirs

import extras/checksums/sha1

import helpers/csources
import helpers/io
import helpers/jsonobject

import vm/[errors, globals, vm, exec, parse, packager, version]
import vm/bundle/uses
import vm/values/[value, types]
import vm/values/custom/[verror, vlogical, vquantity, vsymbol, vversion]

#=======================================
# Types
#=======================================

type
    BundleConfig = ref object
        name        :   string
        curpath     :   string

        main        :   string
        files       :   Table[string,string]
        aliases     :   Table[string,string]
        libraries   :   Table[string,string]    # native libraries: the file each one goes into
        binaries    :   Table[string,string]    # & what that file is made from
        symbols     :   seq[string]
        modules     :   seq[string]
        needsUI     :   bool
        currencies  :   bool

#=======================================
# Constants
#=======================================

const 
    BundleSuffix = "_bundle.json"

    TmpFolder       = 
        when defined(DEV): "../_tmpart"
        else:              "_tmpart"
    
    PackageCache    = "packages/cache/"

    ImportCall      = "import"
    RelativeCall    = "relative"
    ReadCall        = "read"
    DoCall          = "do"
    DictionaryCall  = "dictionary"
    ArrayCall       = "array"
    ForeignCall     = "foreign"

    UiSymbols       = @[
        "alert", "clip", "dialog", "popup", "unclip", "webview"
    ]

#=======================================
# Variables
#=======================================

var
    pathStack           : seq[string] = @[]

    forceUI             : bool = false
    forceImplicit       : seq[string] = @[]
    implicitAll         : bool = false
    forceFlags          : string = ""

    warnings            : seq[string] = @[]


#=======================================
# Forward declarations
#=======================================

proc analyzeFile(conf: BundleConfig, filename: string)

#=======================================
# Helpers
#=======================================


template section(msg: string, blk: untyped): untyped =
    stdout.write "- " & msg & "..."
    stdout.flushFile()

    blk

    stdout.write " OK\n"
    stdout.flushFile()

proc copyDirRecursively(source: string, dest: string) =
    createDir(dest)
    for kind, path in walkDir(source):
        var noSource = splitPath(path).tail
        if noSource != ".git":
            if kind == pcDir:
                copyDirRecursively(path, dest / noSource)
            else:
                copyFile(path, dest / noSource, {cfSymlinkAsIs})

proc commandExists(cmd: string) =
    if findExe(cmd) == "":
        echo "\t`" & cmd & "` command required; cannot proceed!"
        quit(1)
    # let (_, exitCode) = execCmdEx("[ -x \"$(command -v " & cmd & ")\" ]")
    # if exitCode != 0:
    #     echo "\t`" & cmd & "` command required; cannot proceed!"
    #     quit(1)

proc startVM() =
    var str = ""
    discard run(str, @[], isFile=false)

proc isPackageFile(p: string): bool =
    # (with forward slashes: on Windows, paths come with backslashes)
    return p.replace('\\', '/').contains(PackageCache)

proc cleanedPath(conf: BundleConfig, p: string): string =
    if not p.isPackageFile():
        return relativePath(p, conf.curpath)

    return ":" & p.replace('\\', '/').split(PackageCache)[^1]

proc relativePathTo(p: string): string =
    joinPath(pathStack[^1], p)

proc isRelativeCall(v: Value): bool =
    (v.kind == Symbol and v.m == dotslash) or 
    (v.kind == Word and v.s == RelativeCall)

proc isStdlibSymbol(name: string, v: Value): bool =
    v.kind == Function or 
    (let info = symbolInfo(name, v); (not info.isNil) and (info.module != ""))

proc implicitSymbols(): seq[string] =
    ## What's to be bundled, no matter what the analysis finds:
    ## everything (`implicit: true`) - or the given built-ins
    ## & whole modules (capitalized: e.g. `Strings`)
    var stdlib: seq[(string, string)]
    for name, v in Syms.pairs:
        if isStdlibSymbol(name, v):
            let info = symbolInfo(name, v)
            stdlib.add((name, (if info.isNil: "" else: info.module)))

    if implicitAll:
        return stdlib.mapIt(it[0])

    for name in forceImplicit:
        if name.len > 0 and name[0].isUpperAscii():
            let fromModule = stdlib.filterIt(it[1] == name).mapIt(it[0])
            if fromModule.len == 0:
                echo "\timplicit: unknown module: " & name
                quit(1)
            result &= fromModule
        elif stdlib.anyIt(it[0] == name):
            result.add(name)
        else:
            echo "\timplicit: unknown built-in: " & name
            quit(1)

proc attributeSize(bl: ValueArray, i: int): int =
    ## How many values does the attribute at bl[i] take up?
    ## Itself, plus its own value - or two of them:
    ## e.g. `.as: #[..]`, `.only: @[..]` or `.from: relative "x"`
    if bl[i].kind == Attribute: 1
    elif i+1 < bl.len and (bl[i+1].kind == Symbol or bl[i+1].isRelativeCall()): 3
    else: 2

proc followingValues(bl: ValueArray, i: int): (Value, Value) =
    ## The two values after bl[i], skipping attributes
    ## (& an attribute label's value): e.g. for
    ## `read.lines relative "x"` or `import.safe "x"`
    var found: seq[Value]
    var j = i + 1
    while j < bl.len and found.len < 2:
        if bl[j].kind in {Attribute, AttributeLabel}:
            j += bl.attributeSize(j)
        else:
            found.add(bl[j])
            j += 1

    while found.len < 2:
        found.add(VNULL)

    (found[0], found[1])

proc followingAttributes(bl: ValueArray, i: int): Table[string, (Value, Value)] =
    ## The attributes right after bl[i], each one with the two
    ## values after it: e.g. for `.version: 1.0.0` - or
    ## `.from: relative "x"` - the first (or both) being its own
    var j = i + 1
    while j < bl.len and bl[j].kind in {Attribute, AttributeLabel}:
        let next = (if j+1 < bl.len: bl[j+1] else: VNULL)
        let afterNext = (if j+2 < bl.len: bl[j+2] else: VNULL)
        result[bl[j].s] = (next, afterNext)
        j += bl.attributeSize(j)

proc analyzeCode(conf: BundleConfig, filename: string, code: string)

proc analyzeInterpolated(conf: BundleConfig, filename: string, str: string) =
    ## Code inside strings: `~"..|code|.."` 
    ## & `<||= code ||>` (render, render.template)
    if '|' notin str:
        return

    # (all of a template's pieces together: one alone may not
    # even parse - e.g. `<||if x [||> ... <||]||>`)
    var pieces: seq[string]
    for m in str.findAll(re"<\|\|=?([\s\S]*?)\|\|>"):
        pieces.add(m[3..^3].strip(chars={'=', ' ', '\n', '\t'}))
    if pieces.len > 0:
        conf.analyzeCode(filename, pieces.join("\n"))

    for m in str.findAll(re"\|([^|\n]+)\|"):
        conf.analyzeCode(filename, m[1..^2])

proc warnDynamic(filename: string, what: string) =
    ## Code that's only known at runtime: whatever it
    ## needs, the analysis can't find
    let source = (if filename == "": "main script" else: filename.extractFilename())
    warnings.add(source & ": " & what & " - what it uses can't be known\n" &
                 "\t  (if it fails, try --implicit:<what it needs> - or just --implicit)")

proc addFile(conf: BundleConfig, fname: string): bool =
    ## Bundle the given file (if it's there - otherwise:
    ## a warning, and the app will look for it when run)
    if not fileExists(fname):
        warnings.add("file not found (not bundled): " & fname)
        return false

    conf.files[conf.cleanedPath(fname)] = readFile(fname)
    return true

proc importedFrom(conf: BundleConfig, filename: string, what: string, given: (Value, Value)): seq[(string, string)] =
    ## What's given to `import` (or `foreign.from`): a name/path,
    ## or a block of them. For each one: the name it's going to have
    ## when the bundle runs - and where to find it right now
    let items =
        if given[0].kind == Block: given[0].a
        elif given[0].kind == Symbol and given[0].m == at and given[1].kind == Block: given[1].a
        elif given[0].isRelativeCall(): @[given[0], given[1]]
        else: @[given[0]]

    var i = 0
    while i < items.len:
        if items[i].kind in {Literal, String}:
            result.add((items[i].s, items[i].s))
        elif items[i].isRelativeCall() and i+1 < items.len and items[i+1].kind == String:
            let path = relativePathTo(items[i+1].s)
            result.add((conf.cleanedPath(path), path))
            i += 1
        elif items[i].kind != Null:
            warnDynamic(filename, "`" & what & "` with a name/path known at runtime")
            return
        i += 1

proc addPackage(conf: BundleConfig, name: string, path: string, verspec: VersionSpec, branch: string, latest: bool) =
    ## Bundle given package, folder or file
    let version = (if verspec.ver == NoPackageVersion: "" else: $(verspec.ver))

    var entry: Option[string]
    try:
        entry = getEntryForPackage(path, verspec, branch, latest)
    except VError:
        discard

    if entry.isNone:
        warnings.add("can't be imported (not bundled): " & path)
        return

    let src = entry.get()
    let clean = conf.cleanedPath(src)
    conf.files[clean] = readFile(src)
    conf.aliases[importedAs(name, version)] = clean
    conf.analyzeFile(src)

proc addLibrary(conf: BundleConfig, name: string, path: string) =
    ## Bundle given native library, if it's one of our own: a C file
    ## (compiled now: so, no compiler needed to run the bundle), or
    ## a library file. The system's ones are looked for when run
    var library = path
    if path.isCSource():
        if not fileExists(path):
            warnings.add("file not found (not bundled): " & path)
            return
        library = getCompiledLibrary(path)
        if library == "":
            warnings.add("no C compiler found (not bundled): " & path)
            return
    else:
        let isFile = path.contains({'/', '\\'}) or path.splitFile().ext in [".so", ".dylib", ".dll"]
        if not isFile or isAbsolute(name) or not fileExists(path):
            return

    let hash = toLowerAscii($secureHash(readFile(library)))
    let file = path.splitFile().name & "-" & hash[0..11] & library.splitFile().ext
    conf.libraries[importedAs(name)] = file
    conf.binaries[file] = library

proc configFile(conf: BundleConfig): string =
    conf.name & BundleSuffix

proc analyzeBlock(conf: BundleConfig, filename: string, bl: ValueArray) =
    var i = 0
    while i < bl.len:
        
        let item = bl[i]

        case item.kind:
            of Word:
                if (let symv = Syms.getOrDefault(item.s, nil); not symv.isNil):
                    if isStdlibSymbol(item.s, symv):
                        conf.symbols.add(item.s)

                if UiSymbols.contains(item.s):
                    conf.needsUI = true

                if i+1 < bl.len:
                    let (nextItem, afterNextItem) = bl.followingValues(i)

                    if item.s == ImportCall:
                        let attrs = bl.followingAttributes(i)
                        let imported = conf.importedFrom(filename, ImportCall, (nextItem, afterNextItem))

                        if attrs.hasKey("library"):
                            for (name, path) in imported:
                                conf.addLibrary(name, path)
                        else:
                            var verspec = (min: true, ver: NoPackageVersion)
                            if attrs.hasKey("version"):
                                if attrs["version"][0].kind == Version:
                                    verspec = (attrs.hasKey("min"), attrs["version"][0].version)
                                else:
                                    warnDynamic(filename, "`import` with a version known at runtime")

                            var branch = "main"
                            if attrs.hasKey("branch") and attrs["branch"][0].kind in {Literal, String}:
                                branch = attrs["branch"][0].s

                            for (name, path) in imported:
                                conf.addPackage(name, path, verspec, branch, attrs.hasKey("latest"))

                    elif item.s == ForeignCall:
                        let attrs = bl.followingAttributes(i)
                        if attrs.hasKey("from"):
                            for (name, path) in conf.importedFrom(filename, "foreign.from", attrs["from"]):
                                conf.addLibrary(name, path)

                    elif item.s == ReadCall:
                        if afterNextItem.kind == String and nextItem.isRelativeCall():
                            let fname = relativePathTo(afterNextItem.s)
                            if conf.addFile(fname):
                                let (_, _, ext) = splitFile(fname)
                                if ext == ".art":
                                    conf.analyzeFile(fname)
       
                    elif item.s == DoCall:
                        if nextItem.kind == String:
                            # code to be executed: what does it use?
                            conf.analyzeCode(filename, nextItem.s)
                        elif afterNextItem.kind == String and nextItem.isRelativeCall():
                            let fname = relativePathTo(afterNextItem.s)
                            if conf.addFile(fname):
                                let (_, _, ext) = splitFile(fname)
                                if ext == ".art":
                                    conf.analyzeFile(fname)
                        elif nextItem.kind in {Word, Path, Inline}:
                            warnDynamic(filename, "`do` with code known at runtime")

                    elif item.s == DictionaryCall:
                        if afterNextItem.kind == String and nextItem.isRelativeCall():
                            let fname = relativePathTo(afterNextItem.s)
                            discard conf.addFile(fname)

                    elif item.s == ArrayCall:
                        if afterNextItem.kind == String and nextItem.isRelativeCall():
                            let fname = relativePathTo(afterNextItem.s)
                            discard conf.addFile(fname)
        
            of Symbol:
                if (let aliased = Aliases.getOrDefault(item.m, NoAliasBinding); aliased != NoAliasBinding):
                    if (let symv = Syms.getOrDefault(aliased.name.s, nil); not symv.isNil):
                        if isStdlibSymbol(aliased.name.s, symv):
                            conf.symbols.add(aliased.name.s)
                
                if item.m in [sharp, at]:
                    if i+1 < bl.len and i+2 < bl.len:
                        let nextItem = bl[i+1]
                        let afterNextItem = bl[i+2]
                        if afterNextItem.kind == String and nextItem.isRelativeCall():
                            let fname = relativePathTo(afterNextItem.s)
                            discard conf.addFile(fname)

            of Literal:
                # e.g. `call 'reverse [...]`
                if (let symv = Syms.getOrDefault(item.s, nil); not symv.isNil):
                    if isStdlibSymbol(item.s, symv):
                        conf.symbols.add(item.s)

            of String:
                conf.analyzeInterpolated(filename, item.s)

            of Inline, Block:
                conf.analyzeBlock(filename, item.a)

            of Quantity:
                # currencies need exchange rates (online)
                if item.q.atoms.hasCurrencies():
                    conf.currencies = true

            of Unit:
                if item.u.hasCurrencies():
                    conf.currencies = true

            of Path:
                conf.symbols.add("get")

                if item.p[0].kind == Inline:
                    conf.analyzeBlock(filename, item.p[0].a)
                elif (let symv = Syms.getOrDefault(item.p[0].s, nil); not symv.isNil):
                    if isStdlibSymbol(item.p[0].s, symv):
                        conf.symbols.add(item.p[0].s)

                # & code in the rest of it: e.g. `a\[index map ...]`
                for part in item.p[1..^1]:
                    if part.kind in {Inline, Block}:
                        conf.analyzeBlock(filename, part.a)

            of PathLabel:
                conf.symbols.add("set")

                for part in item.p:
                    if part.kind in {Inline, Block}:
                        conf.analyzeBlock(filename, part.a)

            else:
                discard

        i += 1

proc analyzeCode(conf: BundleConfig, filename: string, code: string) =
    ## Code given as a string (e.g. for `do`, or interpolated):
    ## if it parses, analyze it just like the rest
    try:
        let parsed = doParse(code, isFile=false)
        if not parsed.isNil and parsed.kind == Block:
            conf.analyzeBlock(filename, parsed.a)
    except CatchableError, Defect:
        discard

template pushpopPath(newPath: string, action: untyped): untyped =
    pathStack.add(newPath)
    action
    pathStack.delete((pathStack.len-1)..(pathStack.len-1))

var analyzedFiles: seq[string]

proc analyzeFile(conf: BundleConfig, filename: string) =
    # once is enough, and imports may well be circular
    let analyzed = absolutePath(filename)
    if analyzed in analyzedFiles:
        return
    analyzedFiles.add(analyzed)

    let (dir, _, _) = splitFile(filename)
    pushpopPath dir:
        conf.analyzeBlock(filename, doParse(filename, isFile=true).a)

proc addImplicit(syms: var seq[string]) =
    # TODO(bundle/generator) Quantity values require `to`
    #  but it's not currently handled.
    #  we should probably add it as an implicit symbol no matter what(?)
    #  labels: bundler,bug
    if syms.contains("webview"):
        # (its window object comes from an internal script:
        # src/library/internal/Ui/window.art - so, whatever it uses)
        syms.add(@["define", "method", "case", "get", "set", "switch"])

    if syms.contains("define"):
        # (& the code it generates: e.g. with `define :point [x y]`,
        # a constructor doing `this\x: x` - i.e. set - & a compare
        # method reading this\x - i.e. get)
        syms.add(@["ensure", "function", "if", "greater?", "equal?", "return", "neg", "to", "set", "get"])

    if syms.contains("is"):
        syms.add("function")

    if syms.contains("sortable"):
        syms.add(@["if", "return", "neg", "greater?", "equal?"])

    if syms.contains("function") or syms.contains("method"):
        syms.add(@["any?", "array", "is?", "ensure"])

    if syms.contains("export"):
        syms.add("do")

    if syms.contains("add"):
        syms.add(@["inc", "mul"])

    if syms.contains("sub"):
        syms.add("dec")

#=======================================
# Methods
#=======================================

proc checkInfo(filepath: string): string =
    if not dirExists(filepath):
        return filepath

    var entryFile: string = filepath
    let possibleInfoFile = joinPath(@[filepath, "info.art"])
    if fileExists(possibleInfoFile):
        let info = execDictionary(doParse(possibleInfoFile, isFile=true))
        if (var execPath = info.getOrDefault("executable", nil); not execPath.isNil):
            entryFile = joinPath(@[filepath, execPath.s])
            let (_, _, ext) = splitFile(entryFile)
            if ext == "":
                entryFile &= ".art"

    let possibleBundleFile = joinPath(@[filepath, "bundle.info.art"])
    if fileExists(possibleBundleFile):
        let bundleInfo = execDictionary(doParse(possibleBundleFile, isFile=true))
        
        if (let forceUIOption = bundleInfo.getOrDefault("ui", nil); not forceUIOption.isNil):
            forceUI = forceUIOption.b == True

        if (let forceImplicitOption = bundleInfo.getOrDefault("implicit", nil); not forceImplicitOption.isNil):
            # `implicit: true`: everything
            # `implicit: [shuffle Strings]`: those built-ins & modules
            if forceImplicitOption.kind == Logical:
                implicitAll = implicitAll or forceImplicitOption.b == True
            else:
                forceImplicit &= forceImplicitOption.a.map((z)=>z.s)

        if (let forceFlagsOption = bundleInfo.getOrDefault("flags", nil); not forceFlagsOption.isNil):
            forceFlags = forceFlagsOption.s

        if (let forceEntryOption = bundleInfo.getOrDefault("entry", nil); not forceEntryOption.isNil):
            entryFile = joinPath(@[filepath, forceEntryOption.s])

    if not fileExists(entryFile):
        echo "\tentry file not valid: " & entryFile
        quit(1)

    return entryFile

proc lookForNim() = commandExists("nim")
proc lookForGit() = commandExists("git")

proc cloneArturo() =
    removeDir(TmpFolder)
    when defined(DEV):
        copyDirRecursively(getCurrentDir(), TmpFolder)
    else:
        # local Arturo sources to use instead (e.g. offline, or for testing)
        if (let sources = getEnv("ARTURO_SOURCES"); sources != ""):
            if not fileExists(sources / "build.nims"):
                echo "\tARTURO_SOURCES doesn't point to Arturo's sources: " & sources
                quit(1)
            copyDirRecursively(sources, TmpFolder)
            return

        let branch =
            if ArturoVersion.contains("-dev"): ""
            else: "--branch v" & ArturoVersion & " "
        let (_, res) = execCmdEx("git clone --depth 1 " & branch & "https://github.com/arturo-lang/arturo.git " & TmpFolder)
        if res != 0:
            echo "\tsomething went wrong when cloning Arturo sources..."
            quit(1)

proc analyzeSources(filename: string, target: string): BundleConfig =
    let (dir, name, _) = splitFile(filename)

    result = BundleConfig()
    result.name = 
        if target == "": name
        else: target
    result.curpath = dir
    result.main = readFile(filename)
    result.files = initTable[string,string]()
    result.aliases = initTable[string,string]()

    pushpopPath dir:
        result.analyzeBlock("", doParse(filename, isFile=true).a)

    # (before the implicit dependencies: they may need some too)
    let implicit = implicitSymbols()
    result.symbols &= implicit

    # asking for UI functions means a UI build
    # (but not just for everything)
    if not implicitAll and implicit.anyIt(UiSymbols.contains(it)):
        result.needsUI = true

    result.symbols.addImplicit()

    result.symbols = sorted(deduplicate(result.symbols))
    result.modules = result.symbols.map(
        proc (z: string): string =
            symbolInfo(z, Syms[z]).module
    )

    # exchange rates come with Quantities
    if result.currencies:
        result.modules.add("Quantities")

    result.modules = sorted(deduplicate(result.modules))

proc saveConfiguration(conf: BundleConfig) =
    let output = {
        "name"      : newString(conf.name),
        "main"      : newString(conf.main),
        "files"     : newStringDictionary(conf.files),
        "aliases"   : newStringDictionary(conf.aliases),
        "libraries" : newStringDictionary(conf.libraries),
        "symbols"   : newStringBlock(conf.symbols),
        "modules"   : newStringBlock(conf.modules)
    }.toOrderedTable

    writeToFile(joinPath(@[TmpFolder, conf.configFile()]), jsonFromValueDict(output))

    # (right next to it: that's where the bundle gets them from)
    for file, library in conf.binaries.pairs:
        copyFile(library, TmpFolder / file)

when defined(DEV):
    proc debug(conf: BundleConfig) =
        echo "\tFound " & $(conf.symbols.len) & " stdlib symbols:"
        for s in conf.symbols:
            echo "\t\t- " & s

        echo ""
        echo "\tFrom " & $(conf.modules.len) & " stdlib modules:"
        for m in conf.modules:
            echo "\t\t- " & m

        echo ""
        echo "\tNeeds UI?"
        echo "\t\t- " & $(conf.needsUI)

        echo ""
        echo "\tFound " & $(conf.files.len) & " files:"
        for k,v in conf.files.pairs():
            echo "\t\t- " & k

        echo ""
        echo "\tFound " & $(conf.aliases.len) & " aliases:"
        for k,v in conf.aliases.pairs():
            echo "\t\t- " & k & " -> " & v

        echo ""
        echo "\tFound " & $(conf.libraries.len) & " native libraries:"
        for k,v in conf.libraries.pairs():
            echo "\t\t- " & k & " -> " & v
        
proc buildExecutable(conf: BundleConfig) =
    let currentFolder = getCurrentDir()
    setCurrentDir(TmpFolder)

    let ui =
        if conf.needsUI or forceUI: "--ui"
        else: ""

    # the bundle is built just like the Arturo doing the bundling:
    # for the same architecture (& not whatever Nim's default is - e.g.
    # amd64 for an emulated Nim on Windows arm64) & as fully static,
    # if it's a musl one
    let variant =
        (when defined(arm64): " --arch arm64" elif defined(amd64): " --arch amd64" else: "") &
        (when defined(MUSL): " --musl" else: "")

    let (outp, err) = execCmdEx("nim build.nims build " & conf.configFile() & " --bundle " & ui & variant & " " & forceFlags & " --log --as " & conf.name)

    if err != 0:
        echo "\tSomething went wrong when building the project..."
        echo outp
        setCurrentDir(currentFolder)
        removeDir(TmpFolder)
        quit(1)

    setCurrentDir(currentFolder)

    let finalName =
        when defined(windows):
            conf.name & ".exe"
        else:
            conf.name

    # (with its permissions: on Linux & FreeBSD, plain copyFile drops the executable bit)
    copyFileWithPermissions(TmpFolder / "bin" / finalName, currentFolder / finalName)

proc cleanUp() =
    removeDir(TmpFolder)

#=======================================
# Main entry point
#=======================================

proc generateBundle*(filepath: string, target: string, implicit: seq[string] = @[], everything = false) =
    forceImplicit = implicit
    implicitAll = everything

    section "Firing up the VM":
        startVM()

    var entryFile: string
    section "Checking information":
        entryFile = checkInfo(filepath)

    section "Looking for Nim":
        lookForNim()

    section "Looking for Git":
        lookForGit()
    
    section "Cloning Arturo":
        cloneArturo()
    
    var conf: BundleConfig
    section "Analyzing source code":
        try:
            conf = analyzeSources(entryFile, target)
        except VError as e:
            # e.g. C code that doesn't compile
            echo ""
            showError(e)
            cleanUp()
            quit(1)

    for warning in deduplicate(warnings):
        echo "\t! " & warning

    section "Saving configuration":
        conf.saveConfiguration()
        
    when defined(DEV):
        conf.debug()
    
    section "Building executable":
        conf.buildExecutable()
    
    section "Cleaning up":
        cleanUp()
