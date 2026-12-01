#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/values/custom/vbinary.nim
#=======================================================

## The internal `:binary` type

#=======================================
# Libraries
#=======================================

import algorithm, sequtils, strformat
import strutils, sugar

#=======================================
# Types
#=======================================

type 
    Byte* = byte
    VBinary*  = seq[Byte]
    
#=======================================
# Helpers
#=======================================

template loopOp(a, b: VBinary, op: untyped) =
    if 0 notin [a.len, b.len]:
        result = newSeq[byte](min(a.len, b.len))
        for i in 0..result.high:
            result[i] = op(a[i], b[i])

#=======================================
# Overloads
#=======================================

proc `and`*(a, b: VBinary): VBinary =
    loopOp(a, b, `and`)

proc `or`*(a: VBinary, b: VBinary): VBinary =
    loopOp(a, b, `or`)

proc `xor`*(a: VBinary, b: VBinary): VBinary =
    loopOp(a, b, `xor`)

proc `not`*(a: VBinary): VBinary =
    a.map((w) => not w)

func compareBytes(a, b: VBinary): int =
    # byte by byte - and if one of them is
    # a prefix of the other, the shorter one
    # comes first
    for i in 0..<min(a.len, b.len):
        if a[i] != b[i]:
            return (if a[i] < b[i]: -1 else: 1)
    cmp(a.len, b.len)

func `<`*(a, b: VBinary): bool {.inline.} =
    compareBytes(a, b) < 0

func `>`*(a, b: VBinary): bool {.inline.} =
    compareBytes(a, b) > 0

func `$`*(a: VBinary): string =
    a.map((child) => fmt"{child:02X}").join(" ")

#=======================================
# Methods
#=======================================

func matchesAt*(a: VBinary, needle: VBinary, at: int): bool =
    ## does `needle` appear in `a`, at position `at`?
    if at < 0 or at + needle.len > a.len:
        return false
    for j in 0..<needle.len:
        if a[at+j] != needle[j]:
            return false
    return true

func findBytes*(a: VBinary, needle: VBinary): int =
    ## the position of `needle` in `a` (or -1)
    for i in 0..a.len-needle.len:
        if a.matchesAt(needle, i):
            return i
    return -1

proc substitute*(a: VBinary, needle: VBinary, replacement: VBinary): VBinary =
    var i = 0
    let aLen = a.len
    let needleLen = needle.len
    while i < aLen-needleLen+1:
        if a[i..i+needleLen-1] == needle:
            result.add(replacement)
            i += needleLen
        else:
            result.add(a[i])
            i = i + 1
    result.add(a[i..^1])

when defined(WEB):
    # (on JS, we cannot `cast` a number to its bytes:
    # we get them - little-endian - through typed arrays)
    func numberBytes(i: int): seq[byte] {.importjs: "Array.from(new Uint8Array(new BigInt64Array([BigInt(#)]).buffer))".}
    func numberBytes(f: float): seq[byte] {.importjs: "Array.from(new Uint8Array(new Float64Array([#]).buffer))".}

proc numberToBinary*(i: int | float): VBinary =
    when i is int:
        if i==0: return @[byte(0)]
    when defined(WEB):
        var bytes = numberBytes(i).reversed
    else:
        var bytes = toSeq(cast[array[0..7, byte]](i)).reversed
    when i is float:
        # a :floating is always 8 bytes
        return bytes
    var i=0
    while i < bytes.len and bytes[i] == 0:
        i += 1
    while i < bytes.len:
        result.add(bytes[i])
        i += 1
