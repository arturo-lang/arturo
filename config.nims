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

    if get("cc") in @["gcc", "clang", "icc", "icl"]:
        --passC:"-ftls-model=initial-exec -fno-builtin-malloc"

    "stdlib".patchFile("malloc"):
        "src"/"extras"/"mimalloc"
 

proc configPCRE() =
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
                if version == "4.0" or version == "40":
                    --define:"LEGACYUNIX"
                return version

        if defined(freebsd):
            return "41"
        else:
            return "4.1"  # fallback if none found

    switch "define", "webkitVersion=" & getWebkitVersion()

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

    # By default, TLS goes through the vendored mbedTLS (see extras/tls),
    # with CA certificates embedded in the binary. `-d:OPENSSL` links the
    # vendored OpenSSL instead (see library/Net), as before
    if not defined(OPENSSL):
        --define:useOpenssl3
        "stdlib".patchFile("ssl_certs"):
            "src"/"extras"/"tls"/"ssl_certs"

proc configPlatform() =
    if hostOS == "macosx":
        # Minimum macOS version (otherwise, it'd be the one of the SDK
        # we build with): 11.0 on arm64 (the first one there), 10.13 on
        # amd64 (the oldest one current Xcode versions can target)
        let macosMin = (if defined(arm64): "11.0" else: "10.13")
        switch "passC", "-mmacosx-version-min=" & macosMin
        switch "passL", "-mmacosx-version-min=" & macosMin

        # Headers
        --passC:"-I/opt/homebrew/include"      # ARM64 Homebrew
        --passC:"-I/usr/local/include"         # Intel Homebrew
        --passC:"-I/opt/local/include"         # MacPorts

        # Library paths
        --passL:"-L/opt/homebrew/lib"          # ARM64 Homebrew
        --passL:"-L/usr/local/lib"             # Intel Homebrew
        --passL:"-L/opt/local/lib"             # MacPorts

        # Runtime search paths
        --passL:"-Wl,-rpath,/opt/homebrew/opt/mpfr/lib"
        --passL:"-Wl,-rpath,/opt/homebrew/opt/gmp/lib"
        --passL:"-Wl,-rpath,/usr/local/opt/mpfr/lib"
        --passL:"-Wl,-rpath,/usr/local/opt/gmp/lib"
        --passL:"-Wl,-rpath,/opt/local/lib"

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
    configSSL()
    configPlatform()

main()