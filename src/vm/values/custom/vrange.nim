#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/values/custom/vrange.nim
#=======================================================

## The internal `:range` type

#=======================================
# Libraries
#=======================================

import std/unicode

#=======================================
# Types
#=======================================

# TODO(VRange) Should we support BigNum bounds?
#  so that somebody can e.g. select.first:3 167126537612537126536127..∞ => prime?
# labels: enhancement, values, open discussion

type
    GenericRange[T] = ref object
        start*      : T
        stop*       : T
        step*       : T
        infinite*   : bool
        numeric*    : bool 
        forward*    : bool

    VRange* = GenericRange[int]

#=======================================
# Constants
#=======================================

const
    InfiniteRange* = high(int) - 1

#=======================================
# Methods
#=======================================

func len*(self: VRange): int =
    if self.infinite:
        return InfiniteRange
    else:
        return (abs(self.stop - self.start) div abs(self.step)) + 1

func reversed*(self: VRange, safe: bool = false): VRange =
    if self.infinite or not safe:
        result = VRange(
            start: self.stop,
            stop: self.start,
            step: self.step,
            infinite: self.infinite,
            numeric: self.numeric,
            forward: not self.forward
        )
    else:
        var fromI, toI: int
        
        fromI = self.start
        if self.forward:
            toI = self.start + (self.len-1)*self.step
        else:
            toI = self.start - (self.len-1)*self.step

        result = VRange(
            start: toI,
            stop: fromI,
            step: self.step,
            infinite: self.infinite,
            numeric: self.numeric,
            forward: not self.forward
        )

func codify*(v: VRange): string {.inline.} =
    var start: string
    var stop: string

    if v.numeric: start = $(v.start)
    else: start = "'" & $(Rune(v.start)) & "'"

    if v.infinite: stop = "∞"
    else: 
        if v.numeric: stop = $(v.stop)
        else: stop = "'" & $(Rune(v.stop)) & "'"

    # (negative numbers: the way they are written in code)
    if v.start < 0: start = "neg " & start[1..^1]
    if v.stop < 0 and not v.infinite: stop = "neg " & stop[1..^1]

    if v.step != 1:
        result = "range.step: " & $(v.step) & " " & start & " " & stop
    elif v.start < 0:
        result = "range " & start & " " & stop
    else:
        result = start & " .. " & stop

#=======================================
# Overloads
#=======================================

func `==`*(a, b: VRange): bool {.inline.} =
    a[] == b[]

func `$`*(v: VRange): string {.inline.} =
    var start: string
    var stop: string

    if v.numeric: start = $(v.start)
    else: start = "'" & $(Rune(v.start)) & "'"

    if v.infinite: stop = "∞"
    else: 
        if v.numeric: stop = $(v.stop)
        else: stop = "'" & $(Rune(v.stop)) & "'"

    result = start & ".." & stop

    if v.step != 1:
        result &= " (" & $(v.step) & ")"