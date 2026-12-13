#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/packager.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import algorithm, options, re
import sequtils, strformat, strutils, tables

import asyncdispatch, httpClient, os

import extras/miniz

# TLS through mbedTLS: httpclient needs it here too
# (e.g. in bundles that don't include the Net module)
import extras/tls

import helpers/io
import helpers/terminal
import helpers/url

import vm/[env, errors, exec, parse, version, values/types, values/value]
import vm/values/printable

import vm/values/custom/[vsymbol, vversion]

#=======================================
# Types
#=======================================

type
    VersionSpec*        = tuple[min: bool, ver: VVersion]
    VersionLocation*    = tuple[loc: string, ver: VVersion]

#=======================================
# Constants
#=======================================

let
    NoPackageVersion*   = VVersion(major: 0, minor: 0, patch: 0, extra: "")

const
    # Paths
    TmpFolder           = "{HomeDir}.arturo" / "tmp"
    PackageFolder       = "{HomeDir}.arturo" / "packages"
    PackageTmpZip       = TmpFolder / "pkg.zip"

    SpecLatestUrl       = "https://{pkg}.pkgr.art/spec"
    SpecVersionUrl      = "https://{pkg}.pkgr.art/{version}/spec"

    BinFolder           = PackageFolder / "bin"

    SpecFolder          = PackageFolder / "specs"
    SpecPackage         = SpecFolder / "{pkg}"
    SpecFile            = SpecPackage / "{version}.art"

    CacheFolder         = PackageFolder / "cache"
    CachePackage        = CacheFolder / "{pkg}"
    CacheFiles          = CachePackage / "{version}"

    RepoFolder          = PackageFolder / "repos"
    RepoPackage         = RepoFolder / "{repo}@{owner}"
    RepoPackageUrl      = "{repoUrl}" / "archive" / "{branch}.zip"

    # Warnings
    MalformedDepends    = "Malformed .depends field"
    MalformedRequires   = "Malformed .requires field"
    MalformedNeeds      = "Malformed .needs field"
    MalformedProvides   = "Malformed .provides field"

#=======================================
# Global Variables
#=======================================

var
    VerbosePackager* = false
    CmdlinePackager* = false

#=======================================
# Forward declarations
#=======================================

proc getLocalVersionsInPath(path: string): seq[VersionLocation]

proc processLocalPackage(pkg: string, verspec: VersionSpec, latest: bool = false): Option[string]
proc processRemotePackage(pkg: string, verspec: VersionSpec, doLoad: bool = true): Option[string]
proc verifyDependencies*(deps: seq[Value])

#=====================================
# Template
#=====================================

template ShowMessage(msg: string): untyped =
    if VerbosePackager:
        stdout.write "- " & msg

template ShowWarning(msg: string): untyped =
    if VerbosePackager:
        stdout.write bold(redColor) & "! " & resetColor() & msg & "\n"
        stdout.flushFile()

template ShowMessageNl(msg: string, trail="..."): untyped =
    if VerbosePackager:
        ShowMessage msg & trail
        stdout.write "\n"

template ShowSuccess(): untyped =
    if VerbosePackager:
        stdout.write bold(greenColor) & " ✔" & resetColor() & "\n"
        stdout.flushFile()

template WillShowError(): untyped = 
    if VerbosePackager:
        stdout.flushFile()
        echo ""

#=======================================
# Helpers
#=======================================

proc hasEntry(item: ValueDict): Option[string] {.inline.} =
    ## Check if there is an .entry field in the spec
    ## and return it if it's properly set

    if (item.hasKey("entry") and item["entry"].kind in {String,Literal}):
        return some(item["entry"].s)

proc hasExecutable(item: ValueDict): Option[string] {.inline.} =
    ## Check if there is an .executable field in the spec
    ## and return it if it's properly set

    if (item.hasKey("executable") and item["executable"].kind in {String,Literal}):
        return some(item["executable"].s)

proc hasDependencies(item: ValueDict): Option[ValueArray] {.inline.} =
    ## Check if there is a .depends field in the spec
    ## and return its content if it's properly set

    if (item.hasKey("depends") and item["depends"].kind == Block):
        return some(item["depends"].a)

proc hasVersion(item: ValueDict): Option[VVersion] {.inline.} =
    ## Check if there is an .version field in the spec
    ## and return it if it's properly set

    if (item.hasKey("version") and item["version"].kind == Version):
        return some(item["version"].version)

proc hasUrl(item: ValueDict): Option[string] {.inline.} =
    ## Check if there is an .url field in the spec
    ## and return it if it's properly set

    if (item.hasKey("url") and item["url"].kind == String):
        return some(item["url"].s)

proc hasRequirements(item: ValueDict): Option[ValueArray] {.inline.} =
    ## Check if there is a .requires field in the spec
    ## (the Arturo versions it works with, e.g. `[>= 0.10.0]`)
    ## and return its content if it's properly set
    ##
    ## A version on its own means: at least that one
    ## (`0.10.0` -> `[>= 0.10.0]`)

    if item.hasKey("requires"):
        if item["requires"].kind == Block:
            return some(item["requires"].a)
        elif item["requires"].kind == Version:
            return some(@[newSymbol(greaterequal), item["requires"]])

proc hasNeeds(item: ValueDict): Option[ValueArray] {.inline.} =
    ## Check if there is a .needs field in the spec
    ## (the optional features it needs, e.g. `[ui]`)
    ## and return its content if it's properly set

    if (item.hasKey("needs") and item["needs"].kind == Block):
        return some(item["needs"].a)

proc hasProvided(item: ValueDict): Option[ValueDict] {.inline.} =
    ## Check if there is a .provides field in the spec
    ## (the optional parts that can be imported on their own,
    ## e.g. `#[cards: {src/extras/cards}]`)
    ## and return its content if it's properly set

    if item.hasKey("provides"):
        if item["provides"].kind == Dictionary:
            return some(item["provides"].d)
        else:
            ShowWarning MalformedProvides

proc verifyRequirements(pkg: string, spec: ValueDict) =
    ## Verify that the current Arturo build meets the
    ## package's requirements - if not, it's an error:
    ## - .requires: a comparison with Arturo's version,
    ##   e.g. `[>= 0.10.0]` (as in: `ArturoVersion >= 0.10.0`)
    ##   - or just a version: at least that one (e.g. `0.10.0`)
    ## - .needs: e.g. `[ui]`, `['ffi]`

    if (let requires = spec.hasRequirements(); requires.isSome):
        let reqs = requires.get()
        if reqs.len != 2 or reqs[0].kind != Symbol or reqs[1].kind != Version or
           reqs[0].m notin {equal, greaterthan, greaterequal, lessthan, equalless, lessgreater}:
            ShowWarning MalformedRequires
        else:
            let c = cmp(newVVersion(ArturoVersion), reqs[1].version)
            let met = case reqs[0].m:
                of equal:           c == 0
                of greaterthan:     c > 0
                of greaterequal:    c >= 0
                of lessthan:        c < 0
                of equalless:       c <= 0
                else:               c != 0

            if not met:
                WillShowError()
                Error_PackageRequiresArturo(pkg, reqs.map(proc (v: Value): string = codify(v)).join(" "), ArturoVersion)

    if (let needs = spec.hasNeeds(); needs.isSome):
        var missing: seq[string]
        for need in needs.get():
            if need.kind in {Word, Literal, String}:
                if need.s notin ArturoFeatures:
                    missing.add(need.s)
            else:
                ShowWarning MalformedNeeds

        if missing.len > 0:
            WillShowError()
            Error_PackageNeedsFeatures(pkg, missing.join(", "))

proc readSpec(content: string): ValueDict =
    ## Read spec from existing content;
    ## mostly for remote packages where we actually
    ## download the spec directly

    result = execDictionary(doParse(content, isFile=false))

proc readSpec(pkg: string, version: VVersion): ValueDict =
    ## Read spec from locally installed package
    
    let specFile = SpecFile.fmt
    result = execDictionary(doParse(specFile, isFile=true))

proc getEntryPointFromSourceFolder*(folder: string): Option[string] =
    ## In a supposed package source folder,
    ## look either for the 'entry' as defined in the package's info.art
    ## or a main.art file - our default entry point

    var entryPoint = ("{folder}" / "main.art").fmt
    var allOk = true

    if (let infoPath = ("{folder}" / "info.art").fmt; infoPath.fileExists()):
        let infoArt = execDictionary(doParse(infoPath, isFile=true))
        verifyRequirements(folder.lastPathPart(), infoArt)

        if (let entryName = infoArt.hasEntry(); entryName.isSome):
            # (`entry: {src/api}` or `entry: {src/api.art}`)
            entryPoint = folder / entryName.get()
            if not entryPoint.endsWith(".art"):
                entryPoint &= ".art"

        if (let deps = infoArt.hasDependencies(); deps.isSome):
            verifyDependencies(deps.get())

    if not entryPoint.fileExists():
        # should throw?
        allOk = false

    if allOk:
        return some(entryPoint)

proc splitPart(pkg: string): (string, string) =
    ## Split `package/part` into the package's name (or path)
    ## and the part of it we want - an empty one, if there isn't any
    ## (with a dot in there, it's a file: e.g. `folder/file.art`)

    let slash = pkg.rfind({'/', '\\'})
    if slash > 0 and slash < pkg.high and '.' notin pkg[slash..^1]:
        return (pkg[0..<slash], pkg[slash+1..^1])

    return (pkg, "")

proc getPartFromSourceFolder(folder: string, pkg: string, part: string): Option[string] =
    ## Get the file for given part of a package,
    ## as set by the 'provides' field in its info.art

    var provided = newOrderedTable[string,Value]()
    if (let infoPath = folder / "info.art"; infoPath.fileExists()):
        if (let parts = execDictionary(doParse(infoPath, isFile=true)).hasProvided(); parts.isSome):
            provided = parts.get()

    if provided.hasKey(part) and provided[part].kind in {String,Literal}:
        result = some(folder / provided[part].s)
        if not result.get().endsWith(".art"):
            result = some(result.get() & ".art")
    else:
        WillShowError()
        Error_PackagePartNotFound(pkg, part, toSeq(provided.keys))

proc getAllLocalPackages(): seq[(string,string)] =
    ## Get a list of all the packages - name & path -
    ## that are installed locally

    return (toSeq(walkDir(CacheFolder.fmt))).map(
            proc (vers: tuple[kind: PathComponent, path: string]): (string,string) = 
                let filepath = vers.path
                let (_, name, _) = splitFile(filepath)
                let pkg = name
                let specPath = SpecPackage.fmt
                if specPath.dirExists():
                    (name, filepath)
                else:
                    ("", "")
        ).filter(
            proc (z: (string,string)): bool =
                z[0]!="" and z[1]!=""
        )

proc removeLocalPackage(pkg: string, version: VVersion): bool =
    let cacheFolder = CacheFiles.fmt
    
    if cacheFolder.dirExists():
        ShowMessageNl "Uninstalling package: {pkg} {version}".fmt
        ShowMessage "Deleting cache"
        removeDir(cacheFolder)
        ShowSuccess()
    else:
        ShowMessage "Deleting cache"
        stdout.write "\n"
        stdout.flushFile()
        return false

    ShowMessage "Deleting spec"
    let specFile = SpecFile.fmt
    if specFile.fileExists():
        try:
            discard tryRemoveFile(specFile)
            ShowSuccess()
        except Exception:
            stdout.write "\n"
            stdout.flushFile()
            return false
    else: 
        stdout.write "\n"
        stdout.flushFile()
        return false

    ShowMessage "Cleaning up"
    let packagesPath = CachePackage.fmt
    if getLocalVersionsInPath(packagesPath).len == 0:
        removeDir(packagesPath)

        let specPath = SpecPackage.fmt
        removeDir(specPath)

        when defined(windows):
            let executableDest = BinFolder.fmt / "{pkg}.bat".fmt
            discard tryRemoveFile(executableDest)
        else:
            let executableDest = BinFolder.fmt / pkg
            discard tryRemoveFile(executableDest)
    
    ShowSuccess()

    return true

proc removeAllLocalPackageVersions(pkg: string): bool =
    let packagesPath = CachePackage.fmt
    let localVersions =  getLocalVersionsInPath(packagesPath)
    if localVersions.len == 0:
        return false
    for found in localVersions:
        if not removeLocalPackage(pkg, found.ver):
            return false

    return true

proc getLocalVersionsInPath(path: string): seq[VersionLocation] =
    ## Get a sorted list of all cached versions found
    ## for a given package, using path

    for vers in walkDir(path):
        let filepath = vers.path
        let (_, name, ext) = splitFile(filepath)

        when defined(macosx):
            if name != ".DS_Store":
                result.add((filepath, newVVersion(name & ext)))
        else:
            result.add((filepath, newVVersion(name & ext)))

    result = result.sorted(
        proc (a: VersionLocation, b: VersionLocation): int = 
            cmp(a.ver, b.ver)
        ,order=SortOrder.Descending)


    # return (toSeq(walkDir(path))).map(
    #         proc (vers: tuple[kind: PathComponent, path: string]): VersionLocation = 
    #             let filepath = vers.path
    #             let (_, name, ext) = splitFile(filepath)
    #             (filepath, newVVersion(name & ext))
    #     ).sorted(proc (a: VersionLocation, b: VersionLocation): int = cmp(a.ver, b.ver), order=SortOrder.Descending)

proc lookupLocalPackageVersion(pkg: string, version: VersionSpec): Option[VersionLocation] =
    ## Look for a specific package by name and a version specification
    ## among the ones that are already installed locally

    let packagesPath = CachePackage.fmt

    if packagesPath.dirExists():
        # Get all local versions
        let localVersions =  getLocalVersionsInPath(packagesPath)

        # Go through them and return the one - if any -
        # that matches the version specification we are looking for
        # (a pre-release, only if we asked for one - or if there's
        # nothing else that would do)
        var preRelease = none(VersionLocation)
        for found in localVersions:
            if version.min:
                if (found.ver > version.ver or found.ver == version.ver):
                    if found.ver.prerelease != "" and version.ver.prerelease == "":
                        if preRelease.isNone: preRelease = some(found)
                        continue
                    return some(found)
            else:
                if found.ver == version.ver:
                    return some(found)

        return preRelease

proc downloadPackageSourceInto*(url: string, target: string) =
    ## Download url containing a package source, unzip it
    ## and move everything into the target folder
    
    ShowMessage "Downloading sources"

    createDir(TmpFolder.fmt) # make sure the tmp folder exists
    removeDir(target) # delete it, just in case
    newHttpClient().downloadFile(url, PackageTmpZip.fmt)
    let files = miniz.unzipAndGetFiles(PackageTmpZip.fmt, TmpFolder.fmt)

    let actualSubFolder = (toSeq(parentDirs(files[0])))[^1]
    let actualFolder = TmpFolder.fmt / actualSubFolder
    createDir(target) # make sure the path (and all subdirs) exist

    moveDir(actualFolder, target)
    discard tryRemoveFile(PackageTmpZip.fmt)

    ShowSuccess()

proc verifyDependencies*(deps: seq[Value]) = 
    ## Verify that all declared dependencies for given package
    ## are met and - if not - install them

    ShowMessageNl "Verifying dependencies"
    
    var depList: seq[(string, VersionSpec)] = @[]
    var depsOk = true
    for dep in deps:
        if dep.kind == Word or dep.kind == Literal or dep.kind == String:
            depList.add((dep.s, (false, NoPackageVersion)))
        elif dep.kind == Block:
            if dep.a[0].kind == Word or dep.a[0].kind == Literal or dep.a[0].kind == String:
                if dep.a.len == 1:
                    depList.add((dep.a[0].s, (false, NoPackageVersion)))
                elif dep.a.len == 2 and dep.a[1].kind == Version:
                    depList.add((dep.a[0].s, (false, dep.a[1].version)))
                elif dep.a.len == 3 and dep.a[1].kind == Symbol and dep.a[2].kind == Version:
                    if dep.a[1].m == greaterequal or dep.a[1].m == greaterthan:
                        depList.add((dep.a[0].s, (true, dep.a[2].version)))
                    elif dep.a[1].m == equal:
                        depList.add((dep.a[0].s, (false, dep.a[2].version)))
                    else:
                        depsOk = false
                else:
                    depsOk = false
            else:
                depsOk = false
        else:
            depsOk = false

    if not depsOk:
        ShowWarning MalformedDepends

    for dep in depList:
        let src = dep[0]
        let version = dep[1]
        if processLocalPackage(src, version).isSome:
            discard
        else:
            if processRemotePackage(src,version).isSome:
                discard

proc getVersionSpecFromString(vers: string): VersionSpec =
    if vers != "": 
        try:
            let ps = doParse(vers, isFile=false)
            if ps.kind != Block or ps.a.len != 1 or ps.a[0].kind != Version:
                Error_PackageInvalidVersion(vers)
            return (false, ps.a[0].version)
        except Exception as ex:
            let message = ex.msg.replacef(re"_([^_]+)_",fmt("{bold()}$1{resetColor}"))
            echo fg(redColor) & "\n! Something went wrong\n" & resetColor()
            for m in message.split(";"):
                echo "  " & m
            echo ""
            quit(1)
    else:
        return (true, NoPackageVersion)

func getShortData(initial: string, lim: int): seq[string] =
    result = @[initial]
    if result[0].len>lim:
        let parts = result[0].splitWhitespace()
        let middle = (parts.len div 2)
        result = @[
            parts[0..middle].join(" "),
            parts[middle+1..^1].join(" ")
        ]

proc updatePackage(pkg: string, path: string): bool =
    let versions = getLocalVersionsInPath(path)
    if versions.len == 0: 
        return false

    let maxLocalVersion = versions[0].ver

    ShowMessageNl "Updating package: {pkg}".fmt
    var packageSpecUrl = SpecLatestUrl.fmt
    var specContent: string
    try:
        specContent = waitFor (newAsyncHttpClient().getContent(packageSpecUrl))
    except Exception:
        Error_PackageNotFound(pkg)

    let spec = readSpec(specContent)
    var version: VVersion
    if (let vv = spec.hasVersion(); vv.isSome):
        version = vv.get()
    else:
        Error_CorruptRemoteSpec(pkg)

    if version > maxLocalVersion:
        discard processRemotePackage(pkg, (true, NoPackageVersion), doLoad=false)
    else:
        return false

    return true

#=====================================

proc processLocalFile(filePath: string): Option[string] =
    ## Check if file exists at given path
    ## or alternatively "file.art"

    if filePath.fileExists():
        ShowMessage "Loading from local file"
        ShowSuccess()
        return some(filePath)
    else:
        if (let fileWithExtension = filePath & ".art"; fileWithExtension.fileExists()):
            ShowMessage "Loading from local file"
            ShowSuccess()
            return some(fileWithExtension)

proc processLocalFolder(folderPath: string): Option[string] =
    ## Check if valid package folder exists 
    ## at given path and return entry filepath

    if folderPath.dirExists():
        if (result = getEntryPointFromSourceFolder(folderPath); result.isSome):
            ShowMessage "Loading from local folder"
            ShowSuccess()

proc processLocalFolderPart(path: string): Option[string] =
    ## Check if it's a part of a valid package folder
    ## and return its filepath

    let (folder, part) = path.splitPart()
    if part != "" and processLocalFolder(folder).isSome:
        return getPartFromSourceFolder(folder, folder, part)

proc processRemoteRepo(pkg: string, branch: string = "main", latest: bool = false): Option[string] =
    ## Check remote github repo with an Arturo
    ## package in it and clone it locally
    
    if pkg.isUrl():

        ShowMessage "Fetching repository"

        # (`https://github.com/owner/repo` or `https://github.com/owner/repo/part`)
        var matches: array[4, string]
        if not pkg.match(re"^(https://github\.com/([\w\-]+)/([\w\-]+)[\w\-\.]*)(?:/([\w\-]+))?/?$", matches):
            WillShowError()
            Error_PackageRepoNotCorrect(pkg)

        ShowSuccess()

        let repoUrl = matches[0]
        let owner = matches[1]
        let repo = matches[2]
        let part = matches[3]

        let repoFolder = RepoPackage.fmt

        if (not dirExists(repoFolder)) or latest:
            let pkgUrl = RepoPackageUrl.fmt
            try:
                pkgUrl.downloadPackageSourceInto(repoFolder)
            except Exception as e:
                WillShowError()
                if e.msg.contains("404"):
                    Error_PackageRepoNotFound(repoUrl)
                else:
                    Error_PackageUnknownError(pkg)

        result = getEntryPointFromSourceFolder(repoFolder)
        if part != "":
            result = getPartFromSourceFolder(repoFolder, repoUrl, part)

proc processLocalPackage(pkg: string, verspec: VersionSpec, latest: bool = false): Option[string] =
    ## Check for local package installed in our home folder
    ## and return its entry point

    if latest:
        return processRemotePackage(pkg, verspec)

    if (let localPackage = lookupLocalPackageVersion(pkg, verspec); localPackage.isSome):
        let (packageLocation, version) = localPackage.get()
        if not CmdlinePackager:
            ShowMessage "Loading local package: {pkg} {version}".fmt
        
        let packageSpec = readSpec(pkg, version)
        verifyRequirements(pkg, packageSpec)

        if not CmdlinePackager:
            ShowSuccess()

        if (let entryName = hasEntry(packageSpec); entryName.isSome):
            if (let entryFile = packageLocation / entryName.get(); entryFile.fileExists()):
                return some(entryFile)

proc processRemotePackage(pkg: string, verspec: VersionSpec, doLoad: bool = true): Option[string] =
    ## Check if there is a remote package with the given name/specificiation
    ## in our registry

    ShowMessageNl "Querying registry"
    var packageSpecUrl: string 
    if verspec.min:
        packageSpecUrl = SpecLatestUrl.fmt
    else:
        let version = verspec.ver
        packageSpecUrl = SpecVersionUrl.fmt

    var specContent: string
    try:
        specContent = waitFor (newAsyncHttpClient().getContent(packageSpecUrl))
    except Exception:
        Error_PackageNotFound(pkg)

    ShowMessage "Downloading spec: {pkg}.pkgr.art".fmt

    let spec = readSpec(specContent)
    var version: VVersion
    if (let vv = spec.hasVersion(); vv.isSome):
        version = vv.get()
    else:
        Error_CorruptRemoteSpec(pkg)

    # before downloading anything: does it work with this Arturo?
    verifyRequirements(pkg, spec)

    let specFolder = SpecPackage.fmt
    createDir(specFolder)
    let specFile = ("{specFolder}" / "{version}.art").fmt
    writeToFile(specFile, specContent)
    ShowSuccess()
    
    var pkgUrl: string
    if (let uu = spec.hasUrl(); uu.isSome):
        pkgUrl = uu.get()
    else:
        Error_CorruptRemoteSpec(pkg)
    
    pkgUrl.downloadPackageSourceInto(CacheFiles.fmt)

    if (let deps = spec.hasDependencies(); deps.isSome):
        verifyDependencies(deps.get())

    ShowMessage "Installing package: {pkg} {version}".fmt

    if (let executable = spec.hasExecutable(); executable.isSome):
        if (let localPackage = lookupLocalPackageVersion(pkg, verspec); localPackage.isSome):
            let (packageLocation, _) = localPackage.get()
            if (let executableFile = packageLocation / executable.get(); executableFile.fileExists()):
                createDir(BinFolder.fmt)
                when defined(windows):
                    let executableDest = BinFolder.fmt / "{pkg}.bat".fmt
                    writeToFile(executableDest, "@echo off\narturo {executableFile} %*".fmt)
                else:
                    let executableDest = BinFolder.fmt / pkg
                    writeToFile(executableDest, "#!/usr/bin/env bash\narturo {executableFile} \"$@\"".fmt)
                setFilePermissions(executableDest, {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpGroupWrite, fpGroupExec, fpOthersRead, fpOthersWrite, fpOthersExec})

    try:
        discard waitFor (newAsyncHttpClient().getContent("https://pkgr.art/download.php?pkg={pkg}&ver={version}&mgk=18966".fmt))
    except Exception:
        # if this fails, the worst thing that could happen
        # is the package stats won't be updated; so, no big deal
        discard 

    ShowSuccess()

    if doLoad:
        return processLocalPackage(pkg, verspec)

#=======================================
# Command-line interface
#=======================================

proc packageListLocal*() =
    let localPackages = getAllLocalPackages()

    if localPackages.len > 0:
        echo fg(cyanColor) & "\n  Local packages\n" & resetColor()
        echo "-".repeat(80)
        echo "  " & "Package".alignLeft(30) & "Available Version(s)"
        echo "-".repeat(80)
        for local in localPackages:
            let packageName = local[0]

            let versions = getLocalVersionsInPath(local[1])
            var vers: seq[string]
            for version in versions:
                vers.add($(version.ver))
            let packageVersions = vers.join(", ")
            
            stdout.write "- " & bold(whiteColor) & packageName.alignLeft(30) & resetColor()
            stdout.write fg(grayColor) & packageVersions & resetColor()
            stdout.write "\n"
            stdout.flushFile()
        echo fg(greenColor) & "\n  {localPackages.len} packages found.".fmt & resetColor()
        echo ""
    else:
        echo fg(redColor) & "\n! No local packages found\n" & resetColor()
        echo "  You may find the complete list at https://pkgr.art"
        echo "  or use: " & fg(grayColor) & "arturo --package remote\n" & resetColor()

proc packageListRemote*() =
    try:
        let list = waitFor (newAsyncHttpClient().getContent("https://pkgr.art/list.art".fmt))
        let listDict = execDictionary(doParse(list, isFile=false))

        echo fg(cyanColor) & "\n  Remote packages\n" & resetColor()
        echo "-".repeat(80)
        echo "  " & "Package".alignLeft(30) & "Description"
        echo "-".repeat(80)
        for key,val in listDict:
            let desc = val.d["description"].s
            var installed = "-"
            if lookupLocalPackageVersion(key, (true,NoPackageVersion)).isSome:
                installed = "*"
            stdout.write "{installed} ".fmt & bold(whiteColor) & key.alignLeft(30) & resetColor()
            for i,line in getShortData(desc, 46):
                if i > 0:
                    stdout.write "  " & "".alignLeft(30)
                stdout.write line
                stdout.write "\n"
                stdout.flushFile()
            
        echo fg(greenColor) & "\n  {listDict.len} packages found.".fmt & resetColor()
        echo ""
    except Exception:
        echo fg(redColor) & "\n! Something went wrong!\n" & resetColor()
        echo "  Try again later or submit an issue report if the bug persists:"
        echo "  " & fg(grayColor) & "https://github.com/arturo-lang/arturo/issues" & resetColor()

proc packageInstall*(pkg: string, version: string) =
    let verspec = getVersionSpecFromString(version)

    echo fg(cyanColor) & "\n  Install package\n" & resetColor()

    try:
        if processRemoteRepo(pkg, "main", true).isSome:
            echo fg(greenColor) & "\n  Done.\n" & resetColor()
            return

        if processLocalPackage(pkg, verspec, false).isSome:
            echo fg(redColor) & "\n! The package is already installed\n" & resetColor()
            echo "  You may install a different version https://pkgr.art"
            echo "  by using: " & fg(grayColor) & "arturo --package install {pkg} <version>\n".fmt & resetColor()
            return # already installed
    
        discard processRemotePackage(pkg, verspec, doLoad=false)

    except Exception as ex:
        let message = ex.msg.replacef(re"_([^_]+)_",fmt("{bold()}$1{resetColor}"))
        echo fg(redColor) & "\n! Something went wrong\n" & resetColor()
        for m in message.split(";"):
            echo "  " & m
        echo ""
        return

    echo fg(greenColor) & "\n  Done.\n" & resetColor()

proc packageUninstall*(pkg: string, version: string) =
    let verspec = getVersionSpecFromString(version)

    echo fg(cyanColor) & "\n  Uninstall package\n" & resetColor()

    if verspec.ver == NoPackageVersion:
        if removeAllLocalPackageVersions(pkg):
            echo fg(greenColor) & "\n  Done.\n" & resetColor()
        else:
            echo fg(redColor) & "\n! The package was not found\n" & resetColor()
            echo "  You may see the list of available packages"
            echo "  by using: " & fg(grayColor) & "arturo --package list\n".fmt & resetColor()
    else:
        if removeLocalPackage(pkg, verspec.ver):
            echo fg(greenColor) & "\n  Done.\n" & resetColor()
        else:
            echo fg(redColor) & "\n! The package was not found\n" & resetColor()
            echo "  You may see the list of local packages"
            echo "  by using: " & fg(grayColor) & "arturo --package list\n".fmt & resetColor()

proc packageUpdateAll*() =
    echo fg(cyanColor) & "\n  Update packages\n" & resetColor()

    let localPackages = getAllLocalPackages()

    if localPackages.len > 0:
        for local in localPackages:
            if not updatePackage(local[0], local[1]):
                echo "- Package is up-to-date"
    else:
        echo fg(redColor) & "! No local packages found\n" & resetColor()
        echo "  You may find the complete list at https://pkgr.art"
        echo "  or use: " & fg(grayColor) & "arturo --package remote\n" & resetColor()
        return

    echo fg(greenColor) & "\n  Done.\n" & resetColor()

#=======================================
# Methods
#=======================================

proc getEntryForPackage*(
    pkg: string, 
    verspec: VersionSpec, 
    branch: string = "main",
    latest: bool = false,
    checkForLocalPaths: bool = true
): Option[string] {.inline.} =
    ## Given a package name and a version specification
    ## try to find the best match and return
    ## the appropriate entry source filepath

    if checkForLocalPaths:
        # is it a file?
        if (result = processLocalFile(pkg); result.isSome):
            return

        # maybe it's a folder with a "package" in it?
        if (result = processLocalFolder(pkg); result.isSome):
            return

        # or a part of one? (`folder/part`)
        if (result = processLocalFolderPart(pkg); result.isSome):
            return
    
    # maybe it's a github repository url?
    if (result = processRemoteRepo(pkg, branch, latest); result.isSome):
        return

    # maybe it's a package we already have locally?
    let (name, part) = pkg.splitPart()
    if name.startsWith(".") or name.contains({'/', '\\'}):
        # just a path to something that isn't there
        return none(string)

    result = processLocalPackage(name, verspec, latest)
    
    # maybe it's a remote package we should fetch?
    if result.isNone:
        result = processRemotePackage(name, verspec)

    # do we want just a part of it?
    if result.isSome and part != "":
        if (let localPackage = lookupLocalPackageVersion(name, verspec); localPackage.isSome):
            return getPartFromSourceFolder(localPackage.get().loc, name, part)
