#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/csources.nim
#=======================================================

## Compiling C files into dynamic libraries, for `import.library`
##
## It's the system's own compiler that does the job: the one in `CC`,
## or the first one we find, that makes code for the CPU we run on
## (also honoring `CFLAGS` & `LDFLAGS`).
##
## What we get is kept in ~/.arturo/cache - so, there's no need for
## a compiler from then on, until the file (or anything it includes)
## changes:
##
##   fast-<where it is>.txt             which library it is, and
##                                      what it was made from
##   fast-<where it is>-<contents>.so   the library itself
##
## On Windows, it's better to use a MinGW compiler (gcc or clang):
## with the ones for MSVC, only functions that are explicitly
## exported (`__declspec(dllexport)`) can be found.

#=======================================
# Libraries
#=======================================

import std/[os, osproc, streams, strutils, tempfiles]

import extras/checksums/sha1

import vm/errors

#=======================================
# Types
#=======================================

type
    Compiler = seq[string]      ## the command: compiler + arguments, if any

#=======================================
# Constants
#=======================================

const
    LibraryExtension =
        when defined(windows): ".dll"
        elif defined(macosx): ".dylib"
        else: ".so"

    KnownCompilers =
        when defined(windows): ["gcc", "clang", "cc"]
        else: ["cc", "clang", "gcc"]

    # how compilers call the CPU we run on
    CpuNames {.used.} =
        when defined(amd64): @["x86_64", "amd64"]
        elif defined(arm64): @["aarch64", "arm64"]
        else: newSeq[string]()

    CompilerFlags =
        when defined(windows): @["-O2", "-shared", "-static-libgcc"]
        elif defined(macosx):
            # (the compiler's default may be another one, with Rosetta)
            when defined(arm64): @["-O2", "-shared", "-fPIC", "-arch", "arm64"]
            else: @["-O2", "-shared", "-fPIC", "-arch", "x86_64"]
        # (whatever is missing: better find out now, than when loading it)
        elif defined(linux): @["-O2", "-shared", "-fPIC", "-Wl,-z,defs"]
        else: @["-O2", "-shared", "-fPIC"]

    LinkerFlags =
        when defined(windows) or defined(macosx): newSeq[string]()
        else: @["-lm"]

#=======================================
# Helpers
#=======================================

func digest(s: string): string =
    toLowerAscii($secureHash(s))

proc run(command: seq[string]): tuple[output: string, code: int] =
    ## Run given command, without a shell in between
    var options = {poStdErrToStdOut}
    when defined(windows):
        # (no console window popping up)
        options.incl(poDaemon)

    let p = startProcess(command[0], args=command[1..^1], options=options)
    defer: p.close()
    # (not `readAll`: on Windows, it would stop at the first piece)
    let output = p.outputStream
    while (let piece = output.readStr(4096); piece != ""):
        result.output.add(piece)
    result.code = p.waitForExit()

proc locate(command: string): string =
    ## Find compiler in the path
    ## (on Windows, the current folder comes first: that's not
    ## where we want to get a compiler from)
    result = findExe(command, followSymlinks=false)
    if not result.isAbsolute():
        result = ""

proc findCompiler(): Compiler =
    ## Find a C compiler (if there's none: an empty one)
    let wanted = getEnv("CC").strip()
    if wanted != "":
        # it may come with arguments, e.g. `ccache gcc`
        let command = if fileExists(wanted): @[wanted] else: parseCmdLine(wanted)
        let exe = if command[0].isAbsolute(): command[0] else: locate(command[0])
        if exe != "" and fileExists(exe):
            return exe & command[1..^1]
        return @[]

    for name in KnownCompilers:
        let exe = locate(name)
        if exe == "": continue

        when not defined(macosx):
            var target: tuple[output: string, code: int]
            try:
                target = run(@[exe, "-dumpmachine"])
            except OSError:
                continue
            let machine = target.output.strip()
            if target.code != 0: continue
            if CpuNames.len > 0 and machine.split('-')[0] notin CpuNames: continue
            if machine.contains("msvc"):
                # only if there's nothing better
                if result.len == 0: result = @[exe]
                continue

        return @[exe]

func parseDependencies(rule: string): seq[string] =
    ## Get the files a Makefile rule, as written by the compiler,
    ## depends on - e.g. `library: /some/where.c /some/where\ else.h`
    var current = ""
    var i = rule.find(':') + 1
    while i < rule.len:
        let next = if i+1 < rule.len: rule[i+1] else: '\0'
        case rule[i]:
            of '\\':
                if next in {' ', '#'}:
                    current.add(next)
                    inc i
                elif next notin {'\r', '\n'}:
                    current.add('\\')
            of '$':
                current.add('$')
                if next == '$': inc i
            of ' ', '\t', '\r', '\n':
                if current != "": result.add(current)
                current = ""
            else:
                current.add(rule[i])
        inc i
    if current != "": result.add(current)

proc upToDate(record: string): string =
    ## Get the library from given record, if it's there
    ## and nothing it was made from has changed
    if not fileExists(record): return ""

    let lines = readFile(record).strip().splitLines()
    let library = record.parentDir() / lines[0]
    if lines.len < 2 or not fileExists(library): return ""

    for line in lines[1..^1]:
        let parts = line.split(' ', maxsplit=1)
        if parts.len != 2 or not fileExists(parts[1]) or digest(readFile(parts[1])) != parts[0]:
            return ""
    library

proc compile(compiler: Compiler, source: string, folder: string, name: string): string =
    ## Compile given C file into a library, and keep it in given folder
    let workplace = createTempDir("compiling-", "", folder)
    defer:
        try: removeDir(workplace)
        except OSError: discard

    let built = workplace / ("library" & LibraryExtension)
    let rule = workplace / "library.d"

    let command = compiler & CompilerFlags & parseCmdLine(getEnv("CFLAGS")) &
                  @["-MMD", "-MF", rule, "-MT", "library", "-o", built, source] &
                  parseCmdLine(getEnv("LDFLAGS")) & LinkerFlags

    let (output, code) = run(command)
    if code != 0 or not fileExists(built):
        Error_LibraryNotCompiled(source, output.strip())

    var sources = @[source]
    if fileExists(rule):
        for dependency in parseDependencies(readFile(rule)):
            let path = absolutePath(dependency)
            if path notin sources and fileExists(path):
                sources.add(path)

    var madeFrom, contents = ""
    for path in sources:
        let hash = digest(readFile(path))
        madeFrom.add(hash & " " & path & "\n")
        contents.add(hash)

    let library = name & "-" & digest(contents)[0..11] & LibraryExtension
    result = folder / library

    # (moved there in one go: somebody else may be doing the same.
    # And if it's being used, Windows won't let us replace it: no need to)
    try:
        moveFile(built, result)
    except OSError:
        if not fileExists(result): raise

    let record = workplace / "record.txt"
    writeFile(record, library & "\n" & madeFrom)

    # the one before is of no use anymore
    let previousRecord = folder / (name & ".txt")
    if fileExists(previousRecord):
        let previous = folder / readFile(previousRecord).splitLines()[0].extractFilename()
        if previous != result:
            discard tryRemoveFile(previous)
    moveFile(record, previousRecord)

#=======================================
# Methods
#=======================================

func isCSource*(name: string): bool =
    ## Check if given library name is, in fact, a C file
    name.endsWith(".c")

proc getCompiledLibrary*(source: string): string =
    ## Get the path of the dynamic library made from given C file:
    ## compiling it, if it's the first time - or if it has changed.
    ## If we should, but there's no compiler: an empty string
    try:
        let folder = getHomeDir() / ".arturo" / "cache"
        let path = absolutePath(source).normalizedPath()
        let name = path.splitFile().name & "-" & digest(
            [path, hostOS, hostCPU, getEnv("CC"), getEnv("CFLAGS"), getEnv("LDFLAGS")].join("\n")
        )[0..11]

        result = upToDate(folder / (name & ".txt"))
        if result == "":
            let compiler = findCompiler()
            if compiler.len > 0:
                createDir(folder)
                result = compile(compiler, path, folder, name)
    except OSError, IOError:
        Error_LibraryNotCompiled(source, getCurrentExceptionMsg())
