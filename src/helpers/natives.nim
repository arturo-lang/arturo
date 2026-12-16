#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/natives.nim
#=======================================================

## Native (C) number types: `:i8` ... `:u64`, `:f32`, `:f64`
## & the platform-sized ones (`:cint`, `:clong`, `:csize`, ...)
##
## These are not new kinds of values: an `:i32` is a plain :integer
## that fits in 32 bits, an `:f32` a plain :floating. They are used
## in FFI signatures and struct definitions (& by `is?`) to tell
## how a value is to be stored.

#=======================================
# Libraries
#=======================================

import std/parseutils

import helpers/nativenames
export nativenames

import vm/values/value
import vm/values/printable

#=======================================
# Constants
#=======================================

const
    NativeIntegers*     = {nnI8..nnU64}
    NativeUnsigned*     = {nnU8..nnU64}
    NativeFloats*       = {nnF32, nnF64}

    NativeSizes*: array[NativeNumber, int] = [1, 2, 4, 8, 1, 2, 4, 8, 4, 8]

#=======================================
# Helpers
#=======================================

func minOf(n: NativeNumber): int64 {.inline.} =
    case n:
        of nnI8     : int64(low(int8))
        of nnI16    : int64(low(int16))
        of nnI32    : int64(low(int32))
        of nnI64    : low(int64)
        else        : 0

func maxOf(n: NativeNumber): uint64 {.inline.} =
    case n:
        of nnI8     : uint64(high(int8))
        of nnI16    : uint64(high(int16))
        of nnI32    : uint64(high(int32))
        of nnI64    : uint64(high(int64))
        of nnU8     : uint64(high(uint8))
        of nnU16    : uint64(high(uint16))
        of nnU32    : uint64(high(uint32))
        else        : high(uint64)

#=======================================
# Methods
#=======================================

proc nativeInteger*(v: Value, n: NativeNumber, res: var uint64): bool =
    ## get the bits of :integer `v` as a native integer of type `n`,
    ## returns false if it doesn't fit
    if v.kind == Char:
        res = uint64(int(v.c))
        return res <= maxOf(n)

    if v.kind != Integer:
        return false

    if v.iKind == NormalInteger:
        let i = int64(v.i)
        if i < 0:
            if i < minOf(n): return false
        elif uint64(i) > maxOf(n):
            return false
        res = cast[uint64](i)
        return true
    else:
        # a big integer can only be a u64 (or a
        # platform-sized type that's a u64)
        if n != nnU64: return false
        var parsed: uint64
        let digits = $(v)
        try:
            if parseBiggestUInt(digits, parsed) != digits.len:
                return false
        except ValueError:
            return false
        res = parsed
        return true

proc fitsNative*(name: string, v: Value): bool =
    ## does value `v` fit in native type `name`?
    ## (used by `is?` & typed function parameters)
    var n: NativeNumber
    if not nativeNumber(name, n):
        return false

    if n in NativeFloats:
        return v.kind in {Integer, Floating, Rational}
    else:
        var dummy: uint64
        return v.kind == Integer and nativeInteger(v, n, dummy)
