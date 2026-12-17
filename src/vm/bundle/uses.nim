#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/bundle/uses.nim
#=======================================================

## What a bundle uses - as found by the bundler:
## so that anything else stays out of it

# Note: this one has to stay import-free (as far as Arturo goes):
# it's meant for even the lowest-level parts of the VM

#=======================================
# Libraries
#=======================================

when defined(BUNDLE):
    import json, sequtils

import os, strutils

#=======================================
# Compile-time
#=======================================

when defined(BUNDLE):
    let BundleModules* {.compileTime.} = parseJson(static readFile(getEnv("BUNDLE_CONFIG")))["modules"].getElems().mapIt(it.getStr())
else:
    let BundleModules* {.compileTime.} : seq[string] = @[]

#=======================================
# Templates
#=======================================

template bundleUses*(module: static string): bool =
    ## Is the given library module part of the bundle?
    ## (outside of bundles: always)
    not defined(BUNDLE) or BundleModules.contains(module)

#=======================================
# Helpers
#=======================================

proc bundledAs*(path: string): string =
    ## What a file is listed as in the bundle
    ## (with forward slashes: on Windows, paths come with backslashes)
    path.replace('\\', '/')

proc importedAs*(name: string, version = ""): string =
    ## What an imported package/file/library is listed as
    ## in the bundle: the name/path `import` is given when run
    ## (the same for the bundler & the bundle - on every OS)
    result = name.normalizedPath().bundledAs()
    if version != "":
        result &= " " & version
