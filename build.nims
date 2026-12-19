#!/usr/bin/env nim
######################################################
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: build.nims
######################################################
# initial conversion to NimScript thanks to:
# - Patrick (skydive241@gmx.de)

#=======================================
# Libraries
#=======================================

import std/json, os
import strformat, strutils

import ".config/utils/ui.nims"
import ".config/utils/cli.nims"

#=======================================
# Initialize globals
#=======================================

mode = ScriptMode.Silent
--hints:off

#=======================================
# Flag system
#=======================================

include ".config/utils/flags.nims"

include ".config/arch.nims"
include ".config/features.nims"
include ".config/devtools.nims"
include ".config/who.nims"
include ".config/pgo.nims"

#=======================================
# Constants
#=======================================

let
    targetDir = getHomeDir()/".arturo"

    paths: tuple = (
        targetBin:      targetDir/"bin",
        targetLib:      targetDir/"lib",
        targetStores:   targetDir/"stores",
        mainFile:       "src"/"arturo.nim",
    )

#=======================================
# Types
#=======================================

type BuildConfig = tuple
    binary, bundle: string
    web, ui, musl, shouldCompress, shouldInstall, shouldLog, generateBundle, isDeveloper, withPGO: bool

func backend(config: BuildConfig): string =
    result = "c"
    if config.web:
        return "js"

func silentCompilation(config: BuildConfig): bool =
    ## CI and User builds should actually be silent,
    ## the most important is the exit code.
    ## But for developers, it's useful to have a detailed log.
    not (config.isDeveloper or config.shouldLog)

func kind(config: BuildConfig): string =
    if config.web: "web"
    elif config.ui: "native, with UI"
    elif config.musl: "native, static (musl)"
    else: "native"

func buildConfig(): BuildConfig =
    (
        binary:             "bin/arturo".toExe,
        bundle:             "",
        web:                false,
        ui:                 false,
        musl:               false,
        shouldCompress:     true,
        shouldInstall:      false,
        shouldLog:          false,
        generateBundle:     false,
        isDeveloper:        false,
        withPGO:            false,
    )

#=======================================
# Helpers
#=======================================

func toErrorCode(a: bool): int =
    if a:
        return QuitSuccess
    else:
        return QuitFailure

template unless(condition: bool, body: untyped) =
    if not condition:
        body

# TODO(build.nims) JavaScript compression not working correctly
#  labels: web,bug
proc recompressJS*(jsFile: string, config: BuildConfig) =
    var js: string
    "testsed.txt".writeFile("""
        s/Field([0-5])/F\1/g
        s/field [^\"]+ is not accessible [^\"]+//g
    """)

    let CompressionResult =
        gorgeEx fmt"""
            sed -E -f testsed.txt {jsFile}
        """

    if CompressionResult.exitCode != QuitSuccess:
        js = readFile(jsFile)
            .replaceWord("Field0", "F0")
            .replaceWord("Field1", "F1")
            .replaceWord("Field2", "F2")
            .replaceWord("Field3", "F3")
    else:
        js = CompressionResult.output

    jsFile.writeFile js

proc postProcess(config: BuildConfig) =
    if ((not config.shouldCompress) or (not config.web)) and (hostOS != "macosx"):
        return

    section "Post-processing"
 
    if hostOS == "macosx":
        ## Fix library paths on macOS to use @rpath 
        ## for Homebrew/MacPorts compatibility
    
        log "fixing library paths for macOS compatibility..."
        
        let otoolResult = gorgeEx fmt"otool -L {config.binary}"
        if otoolResult.exitCode != QuitSuccess:
            return
        
        for line in otoolResult.output.splitLines():
            let trimmed = line.strip()

            # "Fix" MacPorts dependencies
            if "/opt/homebrew" in trimmed or "/usr/local/opt/" in trimmed or "/opt/local" in trimmed:
                let libPath = trimmed.split()[0]
                let libName = libPath.splitPath().tail
                let changeResult = gorgeEx fmt"install_name_tool -change {libPath} @rpath/{libName} {config.binary}"
                if changeResult.exitCode == QuitSuccess:
                    log fmt"  changed {libPath} -> @rpath/{libName}"

    if config.shouldCompress and config.web:

        log "compressing javascript..."
        let minBin = config.binary.replace(".js",".min.js")

        let CompressionResult =
            gorgeEx fmt"uglifyjs {config.binary} -c -m ""toplevel,reserved=['A$']"" -c -o {minBin}"

        if CompressionResult.exitCode != QuitSuccess:
            warn "uglifyjs: 3rd-party tool not available"
            minBin.writeFile readFile(config.binary)
        
        recompressJS(minBin, config)

proc verifyDirectories*() =
    ## Create target dirs recursively, if they don't exist
    log "setting up directories..."
    for path in [paths.targetBin, paths.targetLib, paths.targetStores]:
        mkdir path

proc compile*(config: BuildConfig, showFooter: bool = false): int
    {. raises: [OSError, ValueError, Exception] .} =

    result = QuitSuccess

    flags.add getEnv("ARTURO_EXTRA").splitWhitespace()

    let
        params = flags.join(" ")
        cmd = fmt"nim {config.backend} {params} -o:{config.binary} {paths.mainFile}"

    if config.silentCompilation:
        return cmd.gorgeEx().exitCode
    else:
        echo fmt"{colors.gray}"
        cmd.exec()

proc installAll*(config: BuildConfig, targetFile: string) =

    # Helper functions

    # Methods

    proc copyArturo(config: BuildConfig, targetFile: string) =
        log "copying files..."
        cpFile(config.binary, targetFile)

    proc giveBinaryPermission(targetFile: string) =
        exec fmt"chmod +x {targetFile}"

    proc main(config: BuildConfig) =

        if not config.shouldInstall:
            return

        section "Installation"

        if config.web:
            log "Web builds can't be installed, please don't use --install"

        verifyDirectories()
        config.copyArturo(targetFile)

        if hostOS != "windows":
            giveBinaryPermission(targetFile)

        log fmt"deployed to: {targetDir}"

    main(config)

proc showBuildInfo*(config: BuildConfig) =
    let
        params = flags.join(" ")
        version = "version/version".staticRead()
        revision = "version/revision".staticRead()

    if config.generateBundle:
        section "Bundling"
    else:
        section "Compilation"
    log fmt"version: {version} @ {revision}"
    log fmt"config: {config.kind}"

    if not config.silentCompilation:
        log fmt"flags: {params}"
 
#=======================================
# Methods
#=======================================

proc buildArturo*(config: BuildConfig, targetFile: string) =
    
    # Methods 

    proc showInfo(config: BuildConfig) =
        showEnvironment()
        config.showBuildInfo()

    proc setDevmodeUp() =
        devConfig()

    proc setBundlemodeUp() =
        bundleConfig()
        putEnv "BUNDLE_CONFIG", config.bundle

    proc tryCompilation(config: BuildConfig) =
        ## Panics if can't compile.
        if (let cd = config.compile(showFooter=true); cd != 0):
            panic "Compilation failed. Please try again with --log and report it.", cd

    proc tryOptimizedCompilation(config: BuildConfig) =
        ## Profile-guided build: instrumented build,
        ## training run, then the final build
        let baseLen = flags.len

        log "building instrumented binary (" & (if pgoUsesClang: "clang" else: "gcc") & ")..."
        pgoCleanUp()
        flags.add pgoFlags(generate=true)
        config.tryCompilation()

        log "training..."
        pgoTrain(config.binary)
        unless pgoMergeProfile():
            panic "Could not collect any profile data. Please try again without --pgo and report it."

        log "building optimized binary..."
        flags.setLen(baseLen)
        flags.add pgoFlags(generate=false)
        config.tryCompilation()

    proc main() =
        showHeader "install"

        if config.isDeveloper:
            setDevmodeUp()

        if config.generateBundle:
            setBundlemodeUp()

        config.showInfo()
        if config.withPGO:
            config.tryOptimizedCompilation()
        else:
            config.tryCompilation()
        config.postProcess()

        if config.shouldInstall:
            config.installAll(targetFile)

        showFooter()

    main()
 
proc buildPackage*(config: BuildConfig) =

    # Helper functions

    proc dataFile(package: string): string =
        return fmt"{package}.data.json"

    proc file(package: string): string =
        return fmt"{package}.art"

    proc info(package: string): string =
        staticExec fmt"arturo --package-info {package.file}"

    # Subroutines

    proc generateData(package: string) =
        section "Processing data..."
        (package.dataFile).writeFile(package.info)
        log fmt"written to: {package.dataFile}"

    proc setEnvUp(package: string) =
        section "Setting up options..."

        putEnv "PORTABLE_INPUT", package.file
        putEnv "PORTABLE_DATA", package.dataFile

        log fmt"done!"

    proc setFlagsUp() =
        --forceBuild:on
        --opt:size
        --define:NOERRORLINES
        --define:PORTABLE

    proc showFlags() =
        let params = flags.join(" ")
        log fmt"FLAGS: {params}"
        echo ""

    proc cleanUp(package: string) =
        rmFile package.dataFile
        echo fmt"{styles.clear}"

    proc main() =
        let package = config.binary

        showHeader "package"

        package.generateData()
        package.setEnvUp()
        showEnvironment()
        config.showBuildInfo()

        setFlagsUp()
        showFlags()

        if (let cd = compile(config, showFooter=false); cd != 0):
            panic "Package building failed. Please try again with --log and report it.", cd

        package.cleanUp()

    main()

proc buildDocs*() =
    let 
        params = flags.join(" ")
        genDocs = fmt"nim doc --project --index:on --outdir:dev-docs {params} src/arturo.nim"
        genIndex = "nim buildIndex -o:dev-docs/theindex.html dev-docs"

    showHeader "docs"

    section "Generating documentation..."
    genDocs.exec()
    genIndex.exec()

proc performTests*(binary: string, web = false): bool =
    result = true

    showHeader "test"
    try:
        let interpreter = quoteShell(absolutePath(binary))
        if web:
            exec fmt"{interpreter} ./tools/tester.art --web"
        else:
            putEnv("UNITT_SNAPSHOT_DIR", "tests/unitt")
            exec fmt"unitt --binary={interpreter} --output failures"
    except:
        return false

proc performBenchmarks*(binary: string): bool =
    result = true

    showHeader "benchmark"
    try:
        exec fmt"{binary} ./tools/benchmarker.art"
    except:
        return false

#=======================================
# Main
#=======================================

cliInstance.header = getLogo()
cliInstance.defaultCommand = "build"
let 
    args = cliInstance.args


proc useNanbox(config: BuildConfig, disabled: bool): bool =
    ## NaN-boxed values: for every 64-bit native build,
    ## unless asked not to (--no-nanbox, or -d:NONANBOX
    ## through ARTURO_EXTRA)
    not disabled and
        not config.web and
        targetCPU in ["amd64", "arm64"] and
        not getEnv("ARTURO_EXTRA").contains("NONANBOX")

cmd build, "[default] Build arturo and optionally install the executable":
    ## build:
    ##     Provides a cross-compilation for the Arturo's binary.
    ##
    ##     --arch -a: $hostCPU          chooses the target CPU
    ##          [amd64, arm64]
    ##     --as: arturo                 changes the name of the binary
    ##     --os: $hostOS                chooses the target OS
    ##          [freebsd, linux, mac, macos, macosx, win, windows]
    ##     --profiler -p: none          defines which profiler use
    ##          [native, none]
    ##     --who: none                  defines who is compiling the code
    ##          [dev, user]
    ##     --web -w                     builds for the Web (JavaScript)
    ##     --ui                         with UI (webview, dialogs, clipboard)
    ##     --musl                       fully static, with musl (no FFI) - on e.g. Alpine
    ##     --debug -d                   enables debugging
    ##     --gmp                        links to the system's GMP & MPFR (instead
    ##                                  of the bundled PocketBignum)
    ##     --install -i                 installs the final binary
    ##     --log -l                     shows compilation logs
    ##     --no-nanbox                  no NaN-boxed values (they're the default
    ##                                  for 64-bit native builds)
    ##     --pgo                        profile-guided optimization (slower build, faster binary)
    ##     --raw                        disables compression
    ##     --release                    enable release config mode
    ##     --help

    let
        availableCPUs = @["amd-64", "x64", "x86-64", "arm-64"]
        availableOSes = @["freebsd", "linux", "mac",
                          "macos", "macosx", "win", "windows",]
        availableProfilers = @["native"]

    var config = buildConfig()

    config.binary = "bin"/args.getOptionValue("as", default="arturo").toExe

    match args.getOptionValue("arch", short="a",
                              default=hostCPU,
                              into=availableCPUs):
        let
            amd64 = availableCPUs[0..2]
            arm64 = [availableCPUs[3]]

        >> amd64: amd64Config()
        >> arm64: arm64Config()

    config.web = args.hasFlag("web", "w")
    config.ui = args.hasFlag("ui")
    config.musl = args.hasFlag("musl")

    if args.getOptionValue("mode", short="m", default="") != "":
        quit "--mode is no more: builds are native by default, " &
             "with --ui for UI (formerly: full), or --web (formerly: web)", QuitFailure

    if config.web and config.ui:
        quit "--web & --ui cannot be combined", QuitFailure

    if config.web:
        config.binary = config.binary.replace(".exe", "") & ".js"
        webConfig()

    if config.ui:
        uiConfig()

    if config.musl:
        if config.web or config.ui or hostOS != "linux":
            quit "--musl is for Linux builds without UI (& on a musl-based system, e.g. Alpine)", QuitFailure
        muslConfig()

    # FFI: everywhere, but in Web & musl (fully static) builds,
    # where there are no shared libraries to load
    if not (config.web or config.musl):
        ffiConfig()

    match args.getOptionValue("os", default=hostOS, into=availableOSes):
        let
            freebsd = [availableOSes[0]]
            linux = [availableOSes[1]]
            macos = availableOSes[2..4]
            windows = availableOSes[5..6]

        >> freebsd: discard
        >> linux:   discard
        >> macos:   discard
        >> windows: discard

    match args.getOptionValue("profiler", default="none", short="p",
                              into=availableProfilers):
        >> ["native"]:  nativeProfileConfig()

    match args.getOptionValue("who", default="", into= @["user", "dev"]):
        >> ["user"]:
            config.isDeveloper = false
            userConfig()
        >> ["dev"]:
            config.isDeveloper = true
            devConfig()

    if args.hasFlag("bundle", "b"):
        config.generateBundle = true
        config.bundle = args.getPositionalArg(2)

    if args.hasFlag("debug", "d"):
        config.shouldCompress = false
        debugConfig()

    if args.hasFlag("install", "i"):
        config.shouldInstall = true

    if args.hasFlag("log", "l"):
        config.shouldLog = true

    if args.hasFlag("raw"):
        config.shouldCompress = false

    if args.hasFlag("release"):
        releaseConfig()

    if useNanbox(config, args.hasFlag("no-nanbox")):
        --define:NANBOX

    if args.hasFlag("gmp"):
        --define:GMP

    if args.hasFlag("pgo"):
        if config.web:
            warn "--pgo has no effect on web builds"
        else:
            config.withPGO = true

    config.buildArturo(targetDir/config.binary)

cmd package, "Package arturo app and build executable":
    ## package <pkg-name>:
    ##     Compiles packages into executables.
    ##
    ##     --arch: $hostCPU             chooses the target CPU
    ##          [amd64, arm64]
    ##     --debug -d                   enables debugging
    ##     --gmp                        links to the system's GMP & MPFR
    ##     --help

    const availableCPUs = @["amd-64", "x64", "x86-64", "arm-64"]

    var config = buildConfig()
    config.binary = args.getPositionalArg(2)

    match args.getOptionValue("arch", short="a",
                              default=hostCPU,
                              into=availableCPUs):
        let
            amd64 = availableCPUs[0..2]
            arm64 = [availableCPUs[3]]

        >> amd64: amd64Config()
        >> arm64: arm64Config()

    if args.hasFlag("debug", "d"):
        config.shouldCompress = false
        debugConfig()

    if useNanbox(config, args.hasFlag("no-nanbox")):
        --define:NANBOX

    if args.hasFlag("gmp"):
        --define:GMP

    config.buildPackage()

cmd docs, "Build the internal documentation":
    ## docs:
    ##     Builds the developer documentation
    ##
    ##     --help

    buildDocs()

cmd test, "Run test suite":
    ## test:
    ##     Runs test suite
    ##
    ##     --web -w                     runs Web tests with the existing JS build
    ##     --using -u: arturo           runs with the given binary
    ##     --help

    let
        binary = args.getOptionValue("using", default="arturo", short="u").toExe
        paths: tuple = (
            local: "bin"/binary,
            global: paths.targetBin/binary
        )

    let interpreter = if fileExists(paths.local): paths.local else: paths.global
    quit interpreter.performTests(web=args.hasFlag("web", "w")).toErrorCode

cmd benchmark, "Run benchmark suite":
    ## benchmark:
    ##     Runs benchmark suite
    ## 
    ##     --using -u: arturo           runs with the given binary
    ##     --help
    
    let
        binary = args.getOptionValue("using", default="arturo", short="u").toExe
        paths: tuple = (
            local: "bin"/binary,
            global: paths.targetBin/binary
        )

    unless paths.global.performBenchmarks():
        quit paths.local.performBenchmarks().toErrorCode

helpForMissingCommand()
