#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: config.nims
#=======================================================

#=======================================
# Libraries
#=======================================

import os, strutils
import std/compilesettings

#=======================================
# Helpers
#=======================================

proc configWebTimes() =
    # Web builds are compiled with `--checks:off`, but then Nim's JS
    # backend breaks `std/times` (int64 → enum/range conversions stay
    # BigInts, e.g. in `fromEpochDay`). So we compile just that module 
    # with its checks on: `extras/web/times` includes a copy of it
    when defined(WEB):
        mkDir(".cache" / "web")
        cpFile(querySetting(libPath) / "pure" / "times.nim", ".cache" / "web" / "stdtimes.nim")
        patchFile("stdlib", "times", projectDir() / "extras" / "web" / "times")

proc configMimalloc() =
    let
        mimallocPath = projectDir() / "extras" / "mimalloc"
        mimallocStatic = "mimallocStatic=\"" & (mimallocPath / "src" / "static.c") & '"'
        mimallocIncludePath = "mimallocIncludePath=\"" & (mimallocPath / "include") & '"'

    --define:useMalloc 
    switch "define", mimallocStatic
    switch "define", mimallocIncludePath

    "stdlib".patchFile("malloc"):
        "src"/"extras"/"mimalloc"
 

proc configPCRE() =
    # -d:SYSTEM_PCRE: the system's PCRE, instead of the vendored one
    if defined(SYSTEM_PCRE):
        --passL:"-lpcre"

    if defined(windows):
        --dynlibOverride:pcre64
    else:
        --dynlibOverride:pcre

proc configWebkit() =
    if not (defined(linux) or defined(freebsd)):
        return

    const webkitVersions = ["4.1", "4.0"]

    proc getWebkitVersion(): string =
        let testPkg = gorgeEx("which pkg-config")
        if testPkg.exitCode != 0:
            # pkg-config not found
            # probably because we are not on Ubuntu
            if defined(freebsd):
                return "41"
            else:
                return "4.1"

        for version in webkitVersions:
            let ret = gorgeEx("pkg-config --exists webkit2gtk-" & version)
            if ret.exitCode == 0:
                return version

        if defined(freebsd):
            return "41"
        else:
            return "4.1"  # fallback if none found

    switch "define", "webkitVersion=" & getWebkitVersion()

proc configFeatures() =
    # in every native build
    # (Web builds have their own)
    if defined(WEB):
        return


proc configSSL() =
    # TLS: in every native build
    # (Web builds go through the browser's)
    if defined(WEB):
        return

    --define:ssl

    if defined(windows):
        --define:"noOpenSSLHacks"
        --define:"sslVersion:("
        --dynlibOverride:"ssl-"
        --dynlibOverride:"crypto-"
    else:
        --dynlibOverride:ssl
        --dynlibOverride:crypto

    # TLS goes through the vendored mbedTLS (see extras/tls),
    # with CA certificates embedded in the binary
    --define:useOpenssl3
    "stdlib".patchFile("ssl_certs"):
        "src"/"extras"/"tls"/"ssl_certs"

    if defined(gcc):
        # Nim declares SSL_read & SSL_write twice, with a different type for
        # the size: whichever one we use, gcc complains about the other
        --passL:"-Wno-lto-type-mismatch"

proc configPlatform() =
    if hostOS == "macosx":
        # Minimum macOS version (otherwise, it'd be the one of the SDK
        # we build with): 11.0 on arm64 (the first one there), 10.13 on
        # amd64 (the oldest one current Xcode versions can target)
        let macosMin = (if defined(arm64): "11.0" else: "10.13")
        switch "passC", "-mmacosx-version-min=" & macosMin
        switch "passL", "-mmacosx-version-min=" & macosMin

        # Headers, library & runtime search paths: ARM64 Homebrew, 
        # Intel Homebrew & MacPorts - whichever ones are there 
        # (only for libraries we don't vendor, e.g. GMP for --gmp)
        for prefix in ["/opt/homebrew", "/usr/local", "/opt/local"]:
            if dirExists(prefix / "include"):
                switch "passC", "-I" & prefix / "include"
            if dirExists(prefix / "lib"):
                switch "passL", "-L" & prefix / "lib"

        for path in ["/opt/homebrew/opt/mpfr/lib", "/opt/homebrew/opt/gmp/lib",
                     "/usr/local/opt/mpfr/lib", "/usr/local/opt/gmp/lib", "/opt/local/lib"]:
            if dirExists(path):
                switch "passL", "-Wl,-rpath," & path

        --passL:"-Wl,-headerpad_max_install_names"

    elif defined(windows):
        --passL:"-static-libstdc++ -static-libgcc -Wl,-Bstatic -lstdc++ -Wl,-Bdynamic"
        --gcc.linkerexe:"g++"

        # the main thread gets an 8MB stack, like on Linux & macOS
        # (by default, it'd be just 2MB: way less room for recursion)
        --passL:"-Wl,--stack,8388608"

    else:
        --passL:"-lm"
        --passL:"-pthread"

    # code that's never called doesn't get linked: e.g. the parts
    # of the vendored C libraries (SQLite, PCRE, mbedTLS...) we don't use
    # (on macOS, it's just the linker; elsewhere, every function gets
    # a section of its own too, so that the linker can drop it
    # - but for Windows/amd64: MinGW's GCC drops nothing there - & the
    # sections of their own only make the symbol table way bigger)
    if hostOS == "macosx":
        --passL:"-Wl,-dead_strip"
    elif not (defined(windows) and defined(amd64)):
        --passC:"-ffunction-sections -fdata-sections"
        --passL:"-Wl,--gc-sections"

#=======================================
# Main
#=======================================

proc main() =
    #--------------------------
    # paths
    #--------------------------
    --path:src
    --cincludes:extras
    --nimcache:".cache" 

    #--------------------------
    # compiler flags
    #--------------------------
    --skipUserCfg:on 
    --define:danger
    --checks:off
    --panics:off
    --opt:speed
    --mm:orc
    --threads:off

    #--------------------------
    # logging
    #--------------------------
    --hints:on
    --colors:off 
    --verbosity:1
    hint "ProcessingStmt":off
    hint "XCannotRaiseY":off
    hint "ConvFromXtoItselfNotNeeded":off
    warning "GcUnsafe":off
    warning "CastSizes":off
    warning "ProveInit":off
    warning "ProveField":off
    warning "Uninit":off
    warning "BareExcept":off

    #--------------------------
    # extra configuration
    #--------------------------
    configMimalloc()
    configWebTimes()
    configWebkit()
    configPCRE()
    configFeatures()
    configSSL()
    configPlatform()

main()