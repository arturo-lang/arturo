#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/identifiers.nim
#=======================================================

## Helpers for recognizing identifier characters,
## including non-ASCII (UTF-8) letters.

#=======================================
# Libraries
#=======================================

import unicode

#=======================================
# Constants
#=======================================

const
    AsciiIdentifierStart*   = {'a'..'z', 'A'..'Z', '_'}
    AsciiIdentifierIn*      = AsciiIdentifierStart + {'0'..'9'}

    # runes that look like letters, but are reserved as symbols
    ReservedRunes           = [
        Rune(0x00AB),       # «
        Rune(0x00AC),       # ¬
        Rune(0x00BB),       # »
        Rune(0x00F8)        # ø
    ]

#=======================================
# Helpers
#=======================================

func decodeRuneAt(s: openArray[char], pos: int, r: var Rune): int {.inline.} =
    # decodes the (multi-byte) UTF-8 sequence starting at `pos`
    # returns its length in bytes, or 0 if it's not valid
    let c = ord(s[pos])
    var expected, value: int
    if c shr 5 == 0b110:
        expected = 2; value = c and 0b0001_1111
    elif c shr 4 == 0b1110:
        expected = 3; value = c and 0b0000_1111
    elif c shr 3 == 0b11110:
        expected = 4; value = c and 0b0000_0111
    else:
        return 0

    if pos + expected > s.len: return 0

    for i in 1..<expected:
        let b = ord(s[pos+i])
        if b shr 6 != 0b10: return 0
        value = (value shl 6) or (b and 0b0011_1111)

    r = Rune(value)
    return expected

#=======================================
# Methods
#=======================================

func identifierCharLen*(s: openArray[char], pos: int, start: bool = false): int {.inline.} =
    ## returns the length in bytes of the identifier character
    ## at `pos` (or 0, if it isn't a valid one)
    ##
    ## `start`: whether it's the first character of the identifier
    let c = s[pos]
    if c < '\128':
        if start:
            return (if c in AsciiIdentifierStart: 1 else: 0)
        else:
            return (if c in AsciiIdentifierIn: 1 else: 0)

    var r: Rune
    let l = decodeRuneAt(s, pos, r)
    if l == 0: return 0

    # quick reject: Arturo's own unicode symbols (∅ ∞ ∈ ∑ ⊂ ¬ « ...)
    # without going through the - much costlier - unicode tables
    if (int(r) >= 0x2200 and int(r) <= 0x22FF) or r in ReservedRunes: return 0

    if r.isAlpha:
        return l

    if not start and r.isCombining:
        return l

    return 0

func isIdentifierStart*(s: openArray[char], pos: int): bool {.inline.} =
    ## whether the character at `pos` may start an identifier
    pos < s.len and identifierCharLen(s, pos, start=true) > 0

func isIdentifier*(s: string): bool =
    ## whether a string can be used as an identifier, as it is
    if s.len == 0: return false

    var pos = 0
    var first = true
    while pos < s.len:
        let l = identifierCharLen(s, pos, start=first)
        if l == 0: return false
        inc(pos, l)
        first = false

    return true
