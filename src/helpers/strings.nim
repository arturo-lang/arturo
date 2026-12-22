#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/string.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import lenientops, math, sequtils
import strutils, sugar, tables, unicode

#=======================================
# Methods
#=======================================

func runeToByteIndex*(s: string, idx: int): int =
    ## Convert given character index to the corresponding
    ## byte index (indices out of range are kept as such,
    ## relative to the end of the string)
    if idx <= 0: return idx
    result = s.runeOffset(idx)
    if result < 0:
        result = s.len + (idx - s.runeLen)

func byteToRuneIndex*(s: string, idx: int): int =
    ## Convert given byte index to the corresponding
    ## character index
    if idx <= 0: return idx
    if idx >= s.len: return s.runeLen + (idx - s.len)
    return s.toOpenArray(0, idx-1).runeLen

func unescaped*(s: string): string =
    ## Resolve all escape sequences: the ones supported
    ## in string literals - anything else is left as it is
    result = newStringOfCap(s.len)
    var i = 0
    while i < s.len:
        if s[i] != '\\' or i == s.high:
            result.add(s[i])
            inc i
            continue

        let c = s[i+1]
        inc i, 2
        case c:
            of '\\', '"', '\'', '/': result.add(c)
            of 'a':         result.add('\a')
            of 'b':         result.add('\b')
            of 'e':         result.add('\e')
            of 'f':         result.add('\f')
            of 'n', 'l':    result.add('\L')
            of 'r', 'c':    result.add('\C')
            of 't':         result.add('\t')
            of 'v':         result.add('\v')
            of 'x':
                var digits = 0
                while digits < 2 and i + digits < s.len and s[i+digits] in HexDigits:
                    inc digits
                if digits == 0:
                    result.add("\\x")
                else:
                    result.add(chr(fromHex[int](s[i ..< i+digits])))
                    inc i, digits
            else:
                result.add('\\')
                result.add(c)

func truncatePreserving*(s: string, at: int, with: string = "..."): string =
    result = s
    if runeLen(s) > at:
        let chars = s.toRunes()
        var i = at
        while i > 0 and ($(chars[i]))[0] notin Whitespace: dec i
        dec i
        while i > 0 and ($(chars[i]))[0] in Whitespace: dec i
        result = $(chars[0..max(i, -1)])
        result.add with

func truncate*(s: string, at: int, with: string = "..."): string =
    result = s
    if runeLen(s) > (at + len(with)):
        result = $(s.toRunes()[0..max(at, -1)])
        result.add with

iterator tokenize*(text: string; sep: openArray[string]): string =
    var i, lastMatch = 0
    while i < text.len:
        for j, s in sep:
            if text[i..text.high].startsWith s:
                if i > lastMatch: yield text[lastMatch ..< i]
                lastMatch = i + s.len
                i += s.high
                break
        inc i
    if i > lastMatch: yield text[lastMatch ..< i]

func centerUnicode*(s: string, width: int, padding = ' '.Rune): string =
    let sLen = s.runeLen
    if width <= sLen: return s
    let leftPadding = (width - sLen) div 2
    result = unicode.align(s, leftPadding+sLen, padding)
    
    for i in (leftPadding+sLen) ..< width:
        result.add $padding

func levenshteinAlign*(astr, bstr: string, filler: Rune): tuple[a, b: string] =
    let a = astr
    let b = bstr
    var costs = newSeqWith(a.len + 1, newSeq[int](b.len + 1))
    for j in 0..b.len: costs[0][j] = j
    for i in 1..a.len:
        costs[i][0] = i
        for j in 1..b.len:
            let tmp = costs[i - 1][j - 1] + ord(a[i - 1] != b[j - 1])
            costs[i][j] = min(1 + min(costs[i - 1][j], costs[i][j - 1]), tmp)
 
    var aPathRev, bPathRev: string
    var i = a.len
    var j = b.len
    while i != 0 and j != 0:
        let tmp = costs[i - 1][j - 1] + ord(a[i - 1] != b[j - 1])
        if costs[i][j] == tmp:
            dec i
            dec j
            aPathRev.add a[i]
            bPathRev.add b[j]
        elif costs[i][j] == 1 + costs[i-1][j]:
            dec i
            aPathRev.add a[i]
            bPathRev.add filler
        elif costs[i][j] == 1 + costs[i][j-1]:
            dec j
            aPathRev.add filler
            bPathRev.add b[j]
        else:
            discard
 
    result = (reversed(aPathRev).join(), reversed(bPathRev).join())
 
type TCrc32* = uint32
const InitCrc32* = TCrc32(0xffffffff)
 
func createCrcTable(): array[0..255, TCrc32] =
    for i in 0..255:
        var rem = TCrc32(i)
        for j in 0..7:
            if (rem and 1) > 0: rem = (rem shr 1) xor TCrc32(0xedb88320)
            else: rem = rem shr 1
        result[i] = rem
 
# Table created at compile time
const crc32table = createCrcTable()
 
func crc32*(s: string | seq[byte]): string =
    var res = InitCrc32
    for c in s:
        res = (res shr 8) xor crc32table[(res and 0xff) xor byte(c)]
    res = not res
    return res.toHex(8)

func jaro*(s1, s2: string): float =
    if s1.len == 0 and s2.len == 0: return 1
    if s1.len == 0 or s2.len == 0: return 0
 
    let matchDistance = max(s1.len, s2.len) div 2 - 1
    var s1Matches = newSeq[bool](s1.len)
    var s2Matches = newSeq[bool](s2.len)
    var matches = 0
    for i in 0..s1.high:
        for j in max(0, i - matchDistance)..min(i + matchDistance, s2.high):
            if not s2Matches[j] and s1[i] == s2[j]:
                s1Matches[i] = true
                s2Matches[j] = true
                inc matches
                break
    if matches == 0: return 0
 
    var transpositions = 0.0
    var k = 0
    for i in 0..s1.high:
        if not s1Matches[i]: continue
        while not s2Matches[k]: inc k
        if s1[i] != s2[k]: transpositions += 0.5
        inc k
 
    result = (matches / s1.len + matches / s2.len + (matches - transpositions) / matches) / 3

when defined(WEB):
    template replaceAll*(original, match, replacement: string): string =
        original.replace(match, replacement)
else:
    func replaceAll*(original, match, replacement: string): string =
        ## Replace every occurrence of `match` (non-overlapping, from the start):
        ## like strutils' replace, but copying the pieces straight into the
        ## result - instead of a new substring for every one of them
        if match.len == 0: return original
        var table {.noinit.}: SkipTable
        initSkipTable(table, match)
        let last = original.high
        var j = find(table, original, match, 0, last)
        if j < 0: return original

        result = newStringUninit(
            if replacement.len > match.len: original.len + original.len div 8
            else: original.len
        )
        var i, pos = 0

        template put(src: string, start, count: int) =
            if count > 0:
                if pos + count > result.len: result.setLen(max(2 * result.len, pos + count))
                copyMem(addr result[pos], unsafeAddr src[start], count)
                pos += count

        while j >= 0:
            put(original, i, j - i)
            put(replacement, 0, replacement.len)
            i = j + match.len
            j = find(table, original, match, i, last)
        put(original, i, original.len - i)
        result.setLen(pos)

func replaceOnce*(s, sub: string, by = ""): string =
    let subLen = sub.len
    if subLen == 0:
        result = s
    else:
        var a {.noinit.}: SkipTable
        initSkipTable(a, sub)
        let last = s.high
        var i = 0
        let j = find(a, s, sub, i, last)
        if j >= 0: 
            add result, substr(s, i, j - 1)
            add result, by
            i = j + subLen

        add result, substr(s, i)

func stripColors*(s: string): string =
    ## Given string without its terminal color codes
    ## (an escape, then anything up to the next `m`)
    if '\e' notin s: return s
    result = newStringOfCap(s.len)
    var i = 0
    while i < s.len:
        if s[i] == '\e' and i + 1 < s.len and s[i + 1] != 'm':
            let j = s.find('m', i + 2)
            if j > 0:
                i = j + 1
                continue
        result.add(s[i])
        inc i

proc realLen*(s: string): int =
    let cleanString = 
        when not defined(WEB):
            s.stripColors()
        else:
            s
    return cleanString.runeLen()

func firstChars*(s: string, n: int): string =
    ## The first `n` characters of given string (all of it,
    ## if it's shorter) - only going through those
    if n <= 0: return ""
    var pos, count = 0
    while pos < s.len and count < n:
        pos += s.runeLenAt(pos)
        inc count
    result = s[0 ..< min(pos, s.len)]

func lastCharsStart*(s: string, n: int): int =
    ## Where the last `n` characters of given string start
    ## (0, if it's shorter) - only going through those
    result = s.len
    var count = 0
    while result > 0 and count < n:
        result -= s.lastRune(result - 1)[1]
        inc count
    result = max(result, 0)

func lastChars*(s: string, n: int): string =
    ## The last `n` characters of given string (all of it,
    ## if it's shorter) - only going through those
    if n <= 0: return ""
    result = s[lastCharsStart(s, n) ..< s.len]

func dropChars*(s: string, times: int): string =
    ## Given string without its first `times` characters
    ## (its last ones, for a negative `times`): empty if it
    ## doesn't have that many
    if times == 0: return s
    let k = abs(times)
    var count = 0
    if times > 0:
        var pos = 0
        while pos < s.len and count < k:
            pos += s.runeLenAt(pos)
            inc count
        if count < k: return ""
        result = s[min(pos, s.len) ..< s.len]
    else:
        var pos = s.len
        while pos > 0 and count < k:
            pos -= s.lastRune(pos - 1)[1]
            inc count
        if count < k: return ""
        result = s[0 ..< max(pos, 0)]

func splitEvery*(s: string, n: int): seq[string] =
    ## Split given string into chunks of `n` characters
    ## (the last one may be shorter), in a single pass
    if n <= 0: return @[s]
    var start, pos, count = 0
    while pos < s.len:
        pos += s.runeLenAt(pos)
        inc count
        if count == n:
            result.add(s[start ..< pos])
            start = pos
            count = 0
    if start < s.len:
        result.add(s[start ..< s.len])

proc realFind*(s: string, subs: string): int =
    let cleanString = 
        when not defined(WEB):
            s.stripColors()
        else:
            s
    # (a plain search, then the character index of what was found)
    let pos = cleanString.find(subs)
    if pos < 0: return -1
    return cleanString.byteToRuneIndex(pos)

func wrapped*(initial: string, limit=50, delim="\n"): string =
    if initial.len < limit:
        return initial
    else:
        let words = unicode.splitWhitespace(initial)
        var lines: seq[seq[string]] = @[@[]]

        var i = 0

        while i < len(words):
            let newWord = words[i]
            if (sum(map(lines[^1], (x) => x.len)) + lines[^1].len + newWord.len) >= limit:
                lines.add(@[])
            lines[^1].add(newWord)
            i += 1

        return (lines.map((l) => l.join(" "))).join(delim)

func getSimilar*(s: string, options: seq[string]): seq[string] =
    var levs = initOrderedTable[string,float]()

    for k in options:
        levs[k] = 1 - jaro(s,k)

    proc cmper (x, y: (string, float)): int {.closure.} = 
        let pts = cmp(x[1], y[1])
        if pts == 0: return cmp(x[0], y[0])
        else: return pts

    levs.sort(cmper)

    if levs.len > 3: result = toSeq(levs.keys)[0..2]
    else: result = toSeq(levs.keys)

func isWhitespace*(s: string): bool =
    if s.len == 0: return false
    for c in s:
        if c notin Whitespace: return false
    return true

func parseNumFromString*(s: string, base: int): string =
    ## Convert given number string (in given base, with or without
    ## its `0x`/`0b`/`0o` prefix) to its decimal representation
    ## - whatever its size: if it doesn't fit in a normal Integer,
    ## it's up to whoever parses the result to deal with it
    var digits: seq[int] = @[0]     # (least significant first)

    var start = 0
    if s.len > 1 and s[0] == '0' and s[1] in {'x', 'b', 'o'}:
        start = 2

    for i in start ..< s.len:
        let ch = s[i]
        var carry =
            case ch:
                of '0'..'9': ord(ch) - ord('0')
                of 'a'..'f': ord(ch) - ord('a') + 10
                of 'A'..'F': ord(ch) - ord('A') + 10
                else: -1
        if carry < 0 or carry >= base:
            raise newException(ValueError, "Invalid digit: " & ch)

        for j in 0 ..< digits.len:
            let v = digits[j] * base + carry
            digits[j] = v mod 10
            carry = v div 10
        while carry > 0:
            digits.add(carry mod 10)
            carry = carry div 10

    result = newStringOfCap(digits.len)
    for j in countdown(digits.high, 0):
        result.add(char(ord('0') + digits[j]))

proc findTagEnd(s: string, closing: string, start: int): int =
    ## Where the code of a tag ends: if the closing tag
    ## is inside one of the code's strings, it doesn't count
    var i = start
    while i < s.len:
        if s.continuesWith(closing, i):
            return i
        case s[i]:
            of '"':
                inc i
                while i < s.len and s[i] != '"':
                    i += (if s[i] == '\\': 2 else: 1)
            of '{':
                var level = 1
                while level > 0 and i+1 < s.len:
                    inc i
                    if s[i] == '{': inc level
                    elif s[i] == '}': dec level
                if level > 0: break
            of '\'':
                # a character, e.g. '"'
                if i+2 < s.len and s[i+2] == '\'': i += 2
            of ';':
                while i+1 < s.len and s[i+1] != '\n' and not s.continuesWith(closing, i+1):
                    inc i
            else:
                discard
        inc i

    # (there's a string that never ends: better not guess)
    return s.find(closing, start)

proc hasTag*(s: string, opening: string): bool =
    ## Whether there may be a tag in given string - quickly,
    ## by looking only where its first character is
    var i = s.find(opening[0])
    while i >= 0:
        if s.continuesWith(opening, i): return true
        i = s.find(opening[0], i + 1)

proc splitTags*(s: string, opening, closing: string): seq[string] =
    ## Split given string into: text, code, text, code, ..., text
    ## (so, there's always some text around the code - even if empty)
    var textStart = 0
    var i = s.find(opening)
    while i >= 0:
        let codeStart = i + opening.len
        let codeEnd = s.findTagEnd(closing, codeStart)
        if codeEnd < 0: break
        if codeEnd == codeStart:
            # (nothing in there: not a tag)
            i = s.find(opening, i + 1)
        else:
            result.add(s[textStart ..< i])
            result.add(s[codeStart ..< codeEnd])
            textStart = codeEnd + closing.len
            i = s.find(opening, textStart)

    result.add(s[textStart .. ^1])
