#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/nativenames.nim
#=======================================================

## The names of our native (C) number types
##
## (on their own, without any Value in sight: so that
## the VM's values can use them as well)

#=======================================
# Libraries
#=======================================

import std/tables

#=======================================
# Types
#=======================================

type
    NativeNumber* = enum
        nnI8, nnI16, nnI32, nnI64
        nnU8, nnU16, nnU32, nnU64
        nnF32, nnF64

#=======================================
# Constants
#=======================================

let
    NativeNumberNames* = {
        "i8"    : nnI8,
        "i16"   : nnI16,
        "i32"   : nnI32,
        "i64"   : nnI64,
        "u8"    : nnU8,
        "u16"   : nnU16,
        "u32"   : nnU32,
        "u64"   : nnU64,
        "f32"   : nnF32,
        "f64"   : nnF64,

        # platform-sized:
        # what C's `int`, `long` & `size_t` are, where we are
        "cint"  : nnI32,
        "cuint" : nnU32,
        "clong" : (when defined(windows) or sizeof(int) == 4: nnI32 else: nnI64),
        "culong": (when defined(windows) or sizeof(int) == 4: nnU32 else: nnU64),
        "csize" : (when sizeof(int) == 4: nnU32 else: nnU64)
    }.toTable

#=======================================
# Methods
#=======================================

proc nativeNumber*(name: string, res: var NativeNumber): bool {.inline.} =
    ## is `name` a native number type? (& which one)
    if NativeNumberNames.hasKey(name):
        res = NativeNumberNames[name]
        return true
    return false

proc isNativeNumberName*(name: string): bool {.inline.} =
    var dummy: NativeNumber
    nativeNumber(name, dummy)
