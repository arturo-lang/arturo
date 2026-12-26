#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/parse.nim
#=======================================================

## This module contains the parser/lexer for the VM.
## 
## In general, the parser:
## - takes a string/text
## - parses the different tokens and returns a Block of
##   valid values (that can later be used in conjuction 
##   with e.g. the evaluator)
## 
## The main entry point is `doParse`.

# TODO(VM/parser) Enhance/rewrite the whole file
#  - The parser is currently a bit of a mess
#  - It should be rewritten to be cleaner & more efficient
#  - It should also be more error-aware
#  labels: vm, parser, cleanup

#=======================================
# Libraries
#=======================================

import lexbase, os, streams
import strutils, tables, unicode

import vm/[errors, runtime, values/value]
import vm/values/custom/[verror, vquantity, vsymbol]

import helpers/[identifiers, strings]

when defined(WEB):
    import helpers/jsbignums

#=======================================
# Types
#=======================================

type
    Parser = object of BaseLexer
        noLines: bool
        fileId: int
        typeScope: uint32
        value: string
        values: seq[ValueArray]
        symbol: VSymbol

#=======================================
# Constants
#=======================================

const
    LBracket                    = '['
    RBracket                    = ']'
    LParen                      = '('
    RParen                      = ')'
    LCurly                      = '{'
    RCurly                      = '}'

    Quote                       = '"'
    Colon                       = ':'
    Semicolon                   = ';'
    Dot                         = '.'
    Tick                        = '\''
    BackTick                    = '`'

    Backslash                   = '\\'
    Dash                        = '-'

    QuestionMark                = '?'
    Underscore                  = '_'

    CR                          = '\c'
    LF                          = '\L'
    EOF                         = '\0'
    
    Tab                         = '\t'
    Whitespace                  = {' ', Tab}

    Numbers                     = {'0'..'9'}
    PermittedNumbers_Start      = Numbers
    ScientificNotation          = PermittedNumbers_Start + {'+', '-'}
    ScientificNotation_Start    = {'e', 'E'}
    Symbols                     = {'~', '!', '@', '#', '$', '%', '^', '&', '*', '-', '=', '+', '<', '>', '/', '|', '?'}
    Letters                     = {'a'..'z', 'A'..'Z'}
    PermittedIdentifiers_Start  = Letters + {Underscore}
    PermittedIdentifiers_In     = PermittedIdentifiers_Start + Numbers
    PermittedColorChars         = Letters + Numbers
    PermittedQuantityChars      = Letters + Numbers + {'.', '/'}
    
    SemVerExtra                 = Letters + PermittedNumbers_Start + {'+', '-', '.'}
    RadixTrailingChars          = PermittedIdentifiers_In

#=======================================
# Forward declarations
#=======================================

proc doParse*(input: string, isFile: bool = true, inFile: bool = false): Value
proc parseDataBlock*(blk: Value): Value 

#=======================================
# Templates
#=======================================

template Empty(s: var string): bool =
    s.len == 0

func radixName(base: int): string =
    case base:
        of 2  : "binary"
        of 8  : "octal"
        else  : "hexadecimal"

template invalidRadixDigit(buf: untyped, pos: int): char =
    (if buf[pos] in RadixTrailingChars: buf[pos] else: EOF)

func addAnnotatedTokenToBlock(blok: var Value, token: Value, line: int)  =
    token.ln = uint32(line)
    blok.a.add(token)

template AddToken(token: untyped): untyped =
    topBlock.addAnnotatedTokenToBlock(token, tokenLine)

template LastToken(): untyped = 
    topBlock.a[^1]

template ReplaceLastToken(with: untyped): untyped =
    topBlock.a[^1] = with

#=======================================
# Helpers
#=======================================

proc charFromLiteral(literal: string): Value =
    if unlikely(runeLen(literal) > 1):
        Error_InvalidCharacter(literal)
    newChar(literal)

proc currentTypeScope*(): uint32 =
    ## The scope types are looked up in, in the current file
    if FSP > 0: typeScopeOf(currentFrame().path)
    else: 0

# Error reporting

# func getContext(p: var Parser, curPos: int): string =
#     var i = curPos

#     while i > 0 and p.buf[i] notin {CR,LF,'\n'}:
#         result.add(p.buf[i])
#         dec(i)

#     result = reversed(result)
#     let initial = i
#     i = curPos+1

#     while p.buf[i]!=EOF and p.buf[i] notin {CR,LF,'\n'}:
#         result.add(p.buf[i])
#         inc(i)

#     result &= "\n" & repeat("~%",6 + curPos-initial) & "_^_"

# Lexer/parser

template skip(p: var Parser, scriptStr: var string) =
  var pos = p.bufpos
  while true:
    case p.buf[pos]
        of Semicolon:
            inc(pos)
            if p.buf[pos]==Semicolon:
                inc(pos)
                while true:
                    scriptStr &= p.buf[pos]
                    case p.buf[pos]:
                        of EOF:
                            break
                        of CR:
                            pos = lexbase.handleCR(p, pos)
                            # when not defined(NOERRORLINES):
                            #     AddToken newNewline(p.lineNumber)
                            scriptStr &= "\n"
                            break
                        of LF:
                            pos = lexbase.handleLF(p, pos)
                            # when not defined(NOERRORLINES):
                            #     AddToken newNewline(p.lineNumber)
                            scriptStr &= "\n"
                            break
                        else:
                            inc(pos)
            else:
                while true:
                    case p.buf[pos]:
                        of EOF:
                            break
                        of CR:
                            pos = lexbase.handleCR(p, pos)
                            # when not defined(NOERRORLINES):
                            #     AddToken newNewline(p.lineNumber)
                            break
                        of LF:
                            pos = lexbase.handleLF(p, pos)
                            # when not defined(NOERRORLINES):
                            #     AddToken newNewline(p.lineNumber)
                            break
                        else:
                            inc(pos)
        of Whitespace:
            inc(pos)
        of CR:
            pos = lexbase.handleCR(p, pos)
            # when not defined(NOERRORLINES):
            #     AddToken newNewline(p.lineNumber)
        of LF:
            pos = lexbase.handleLF(p, pos)
            # when not defined(NOERRORLINES):
            #     AddToken newNewline(p.lineNumber)
        of '#':
            if p.buf[pos+1]=='!':
                inc(pos)
                while true:
                    case p.buf[pos]:
                        of EOF:
                            break
                        of CR:
                            pos = lexbase.handleCR(p, pos)
                            break
                        of LF:
                            pos = lexbase.handleLF(p, pos)
                            break
                        else:
                            inc(pos)
            else:
                break
        else:
            break
    
    p.bufpos = pos

template parseString(p: var Parser, stopper: char = Quote) =
    var pos = p.bufpos + 1
    var inCode = false
    let initialLine = p.lineNumber
    while true:
        case p.buf[pos]:
            of EOF: 
                p.lineNumber = initialLine
                Error_UnterminatedString("")
            of stopper:
                inc(pos)
                break
            of '|':
                add(p.value, '|')
                inc(pos)
                inCode = not inCode
            of '\\':
                if not inCode:
                    case p.buf[pos+1]
                        of '\\', '"', '\'', '/':
                            add(p.value, p.buf[pos+1])
                            inc(pos, 2)
                        of 'a':
                            add(p.value, '\a')
                            inc(pos, 2)
                        of 'b':
                            add(p.value, '\b')
                            inc(pos, 2)
                        of 'e':
                            add(p.value, '\e')
                            inc(pos, 2)
                        of 'f':
                            add(p.value, '\f')
                            inc(pos, 2)
                        of 'n', 'l':
                            add(p.value, '\L')
                            inc(pos, 2)
                        of 'r', 'c':
                            add(p.value, '\C')
                            inc(pos, 2)
                        of 't':
                            add(p.value, '\t')
                            inc(pos, 2)
                        of 'v':
                            add(p.value, '\v')
                            inc(pos, 2)
                        of 'x':
                            inc(pos, 2)
                            var xi = 0
                            let endpos = pos + 1
                            while pos <= endpos:
                                case p.buf[pos]
                                    of '0'..'9':
                                        xi = `shl`(xi, 4) or (ord(p.buf[pos]) - ord('0'))
                                        inc(pos)
                                    of 'a'..'f':
                                        xi = `shl`(xi, 4) or (ord(p.buf[pos]) - ord('a') + 10)
                                        inc(pos)
                                    of 'A'..'F':
                                        xi = `shl`(xi, 4) or (ord(p.buf[pos]) - ord('A') + 10)
                                        inc(pos)
                                    else:
                                        break
                            add(p.value, chr(xi))
                        else:
                            add(p.value, "\\")
                            add(p.value, p.buf[pos+1])
                            inc(pos, 2)
                elif p.buf[pos+1] == stopper:
                    add(p.value, stopper)
                    inc(pos, 2)
                elif p.buf[pos+1] == '\\':
                    add(p.value, "\\\\")
                    inc(pos, 2)
                else:
                    add(p.value, p.buf[pos])
                    inc(pos)
            of CR:
                pos = lexbase.handleCR(p, pos)
                p.lineNumber -= 1
                Error_NewlineInQuotedString()
            of LF:
                pos = lexbase.handleLF(p, pos)
                p.lineNumber -= 1
                Error_NewlineInQuotedString()
            else:
                add(p.value, p.buf[pos])
                inc(pos)

    p.bufpos = pos

template parseMultilineString(p: var Parser) =
    var pos = p.bufpos + 1
    while p.buf[pos]==Dash:
        inc(pos)
    
    while true:
        case p.buf[pos]:
            of CR:
                pos = lexbase.handleCR(p, pos)
                when not defined(windows):
                    add(p.value, LF)
                else:    
                    add(p.value, CR)
                    add(p.value, LF)
            of LF:
                pos = lexbase.handleLF(p, pos)
                when defined(windows):
                    add(p.value, CR)
                    add(p.value, LF)
                else:
                    add(p.value, LF)
            of EOF:
                break
            else:
                add(p.value, p.buf[pos])
                inc(pos)

    p.bufpos = pos

template parseCurlyString(p: var Parser) =
    var pos = p.bufpos + 1
    var curliesExpected = 1
    var verbatimString = false
    var regexString = false
    var regexFlags = ""
    if p.buf[pos]=='!':
        inc(pos)
        while p.buf[pos] in Letters:
            inc(pos)

    if p.buf[pos]==':':
        inc(pos)
        verbatimString = true
    elif p.buf[pos]=='/':
        inc(pos)
        regexString = true

    let initialLine = p.lineNumber
    while true:
        case p.buf[pos]:
            of EOF: 
                p.lineNumber = initialLine
                if verbatimString:
                    Error_UnterminatedString("verbatim")
                else:
                    Error_UnterminatedString("curly")
            of LCurly:
                curliesExpected += 1
                add(p.value, p.buf[pos])
                inc(pos)
            of RCurly:
                if not verbatimString:
                    if curliesExpected==1:
                        inc(pos)
                        break
                    else:
                        curliesExpected -= 1
                        add(p.value, p.buf[pos])
                else:
                    add(p.value, p.buf[pos])
                inc(pos)
            of CR:
                pos = lexbase.handleCR(p, pos)
                when not defined(windows):
                    add(p.value, LF)
                else:    
                    add(p.value, CR)
                    add(p.value, LF)
            of LF:
                pos = lexbase.handleLF(p, pos)
                when defined(windows):
                    add(p.value, CR)
                    add(p.value, LF)
                else:
                    add(p.value, LF)
            of ':':
                if verbatimString:
                    if p.buf[pos+1]==RCurly:
                        inc(pos, 2)
                        break
                    else:
                        add(p.value, p.buf[pos])
                        inc(pos)
                else:
                    add(p.value, p.buf[pos])
                    inc(pos)
            of '\\':
                if regexString:
                    if p.buf[pos+1]=='/':
                        add(p.value, '/')
                        inc(pos, 2)
                    else:
                        add(p.value, '\\')
                        inc(pos)
                else:
                    add(p.value, p.buf[pos])
                    inc(pos)
            of '/':
                if regexString:
                    # a `/` only closes the regex if followed by
                    # (optional) flags and then `}`; otherwise,
                    # it's just part of the pattern (e.g. `{//items/}`)
                    var flagsEnd = pos + 1
                    while p.buf[flagsEnd] in {'i','m','s'}:
                        inc(flagsEnd)
                    if p.buf[flagsEnd]==RCurly:
                        for i in pos+1 ..< flagsEnd:
                            add(regexFlags, p.buf[i])
                        pos = flagsEnd + 1
                        break
                    else:
                        add(p.value, p.buf[pos])
                        inc(pos)
                else:
                    add(p.value, p.buf[pos])
                    inc(pos)
            else:
                add(p.value, p.buf[pos])
                inc(pos)
    p.bufpos = pos

    if unlikely(p.buf[p.bufpos] == Colon):
        inc(p.bufpos)
        AddToken newLabel(p.value)
    else:
        if verbatimString:
            AddToken newString(p.value)
        elif regexString:
            AddToken newRegex(p.value, regexFlags)
        else:
            AddToken newString(p.value, dedented=true)

template parseFullLineString(p: var Parser) =
    var pos = p.bufpos + 2
    while true:
        case p.buf[pos]:
            of EOF: 
                break
            of CR:
                pos = lexbase.handleCR(p, pos)
                break
            of LF:
                pos = lexbase.handleLF(p, pos)
                break
            else:
                add(p.value, p.buf[pos])
                inc(pos)

    p.bufpos = pos

template parseSafeString(p: var Parser) =
    var pos = p.bufpos + 4
    while true:
        case p.buf[pos]:
            of EOF: 
                Error_UnterminatedString("")
                break
            of CR:
                pos = lexbase.handleCR(p, pos)
                when not defined(windows):
                    add(p.value, LF)
                else:    
                    add(p.value, CR)
                    add(p.value, LF)
            of LF:
                pos = lexbase.handleLF(p, pos)
                when defined(windows):
                    add(p.value, CR)
                    add(p.value, LF)
                else:
                    add(p.value, LF)
            of '\194':
                if p.buf[pos+1]=='\187': # got »
                    if p.buf[pos+2]=='\194' and p.buf[pos+3]=='\187':
                        inc(pos, 4)
                        break
                    else:
                        add(p.value, p.buf[pos])
                        add(p.value, p.buf[pos+1])
                        inc(pos, 2)
                else:
                    add(p.value, p.buf[pos])
                    inc(pos)
            else:
                add(p.value, p.buf[pos])
                inc(pos)

    p.bufpos = pos

template parseIdentifier(p: var Parser, alsoAddCurrent: bool) =
    var pos = p.bufpos
    when alsoAddCurrent:
        if p.buf[pos] < '\128':
            add(p.value, p.buf[pos])
            inc(pos)
        else:
            let startLen = identifierCharLen(p.buf, pos, start=true)
            for i in 0..<startLen:
                add(p.value, p.buf[pos+i])
            inc(pos, startLen)
    else:
        inc(pos)
    let initialPos = pos
    while true:
        # fast path: plain ASCII
        while p.buf[pos] in PermittedIdentifiers_In:
            add(p.value, p.buf[pos])
            inc(pos)
        if p.buf[pos] < '\128': break
        # unicode letters
        let idLen = identifierCharLen(p.buf, pos)
        if idLen == 0: break
        for i in 0..<idLen:
            add(p.value, p.buf[pos+i])
        inc(pos, idLen)
    # '?' by itself shouldn't be a valid identifier   
    if p.buf[pos] == QuestionMark and pos != initialPos:
        add(p.value, QuestionMark)
        inc(pos)
    p.bufpos = pos

template parseNumber(p: var Parser, inPath: bool = false) =
    var pos = p.bufpos
    var alreadyParsedNumber = false

    when not inPath:
        var numBase = 10
        if p.buf[pos] == '0':
            add(p.value, p.buf[pos])
            var numAllowedChars = {'0'..'9'}
            
            if p.buf[pos+1] in {'x'}:
                numBase = 16
                numAllowedChars = {'0'..'9', 'a'..'f', 'A'..'F'}
                add(p.value, p.buf[pos+1])
                inc(pos, 2)
            elif p.buf[pos+1] in {'b'}:
                numBase = 2
                numAllowedChars = {'0','1'}
                add(p.value, p.buf[pos+1])
                inc(pos, 2)
            elif p.buf[pos+1] in {'o'}:
                numBase = 8
                numAllowedChars = {'0'..'7'}
                add(p.value, p.buf[pos+1])
                inc(pos, 2)
            else:
                numAllowedChars = {}
        
            if numBase != 10 and p.buf[pos] notin numAllowedChars:
                # a radix prefix (`0x`, `0b`, `0o`) with no valid digits after it
                Error_InvalidNumberLiteral(radixName(numBase), invalidRadixDigit(p.buf, pos))

            if p.buf[pos] in numAllowedChars:
                while p.buf[pos] in numAllowedChars:
                    add(p.value, p.buf[pos])
                    inc(pos)

                # e.g. `0o049` or `0xfg`: don't silently split it in two
                if p.buf[pos] in RadixTrailingChars or (p.buf[pos] == Dot and p.buf[pos+1] in Digits):
                    Error_InvalidNumberLiteral(radixName(numBase), p.buf[pos])

                when defined(WEB):
                    # (JS numbers can't hold more than 32 bits here)
                    p.value = toString(big(cstring(p.value)))
                else:
                    p.value = parseNumFromString(p.value, numBase)
                p.bufpos = pos
                alreadyParsedNumber = true
            else:
                pos = p.bufpos
                p.value = ""

    var hasDot{.inject.} = false

    if likely(not alreadyParsedNumber):
        while p.buf[pos] in Digits:
            add(p.value, p.buf[pos])
            inc(pos)

        if p.buf[pos] == Dot and p.buf[pos+1] in Digits:
            hasDot = true

            add(p.value, Dot)
            inc(pos)

            while p.buf[pos] in Digits:
                add(p.value, p.buf[pos])
                inc(pos)

            if p.buf[pos] == Dot:
                if p.buf[pos+1] in Digits:
                    add(p.value, Dot)
                    inc(pos)
                    while p.buf[pos] in Digits:
                        add(p.value, p.buf[pos])
                        inc(pos)
                    
                    if p.buf[pos] in {'+','-'}:
                        while p.buf[pos] in SemVerExtra:
                            add(p.value, p.buf[pos])
                            inc(pos)

    p.bufpos = pos

template parseAndAddSymbol(p: var Parser, topBlock: var Value) =
    var pos = p.bufpos
    var isSymbol = true
    case p.buf[pos]:
        of '~'  : 
            if p.buf[pos+1]=='>':
                inc(pos)
                p.symbol = tilderight
            else:
                p.symbol = tilde
        of '!'  : 
            if p.buf[pos+1]=='!':
                inc(pos)
                p.symbol = doubleexclamation
            else:
                p.symbol = exclamation
        of '?'  : 
            if p.buf[pos+1]=='?': inc(pos); p.symbol = doublequestion
            else: p.symbol = question
        of '@'  : p.symbol = at
        of '#'  : 
            if p.buf[pos+1] in PermittedColorChars:
                inc pos
                var colorCode: string
                while p.buf[pos] in PermittedColorChars:
                    colorCode &= p.buf[pos]
                    inc pos

                isSymbol = false
                AddToken newColor(colorCode)
                p.bufpos = pos
            else: 
                if p.buf[pos+1] == '#':
                    inc pos
                    if p.buf[pos+1] == '#':
                        inc pos
                        if p.buf[pos+1] == '#':
                            inc pos 
                            if p.buf[pos+1] == '#':
                                inc pos
                                if p.buf[pos+1] == '#':
                                    inc pos
                                    p.symbol = sextuplesharp
                                else:
                                    p.symbol = quintuplesharp
                            else:
                                p.symbol = quadruplesharp
                        else:
                            p.symbol = triplesharp
                    else:
                        p.symbol = doublesharp
                else:
                    p.symbol = sharp
        of '$'  : p.symbol = dollar
        of '%'  : p.symbol = percent
        of '^'  : p.symbol = caret
        of '&'  : p.symbol = ampersand
        of '*'  : 
            if p.buf[pos+1]=='*':
                inc(pos)
                p.symbol = doubleasterisk
            else:
                p.symbol = asterisk
        of '|'  : 
            if p.buf[pos+1]=='|': 
                inc(pos)
                p.symbol = doublepipe
            elif p.buf[pos+1]=='-':
                inc(pos)
                p.symbol = turnstile
            elif p.buf[pos+1]=='=':
                inc(pos)
                p.symbol = doubleturnstile
            elif p.buf[pos+1]=='>':
                inc(pos)
                p.symbol = triangleright
            else: 
                p.symbol = pipe
        of '/'  : 
            if p.buf[pos+1]=='/': 
                inc(pos)
                p.symbol = doubleslash
            elif p.buf[pos+1]=='%':
                inc(pos)
                p.symbol = slashpercent
            elif p.buf[pos+1]==Backslash:
                inc(pos)
                p.symbol = logicaland
            else: 
                p.symbol = slash
        of '+'  : 
            if p.buf[pos+1]=='+': inc(pos); p.symbol = doubleplus
            else: p.symbol = plus
        of '-'  : 
            if p.buf[pos+1]=='>': 
                inc(pos)
                if p.buf[pos+1]=='>':
                    inc(pos)
                    p.symbol = arrowdoubleright
                else:
                    p.symbol = arrowright
            elif p.buf[pos+1]=='<':
                inc(pos)
                if p.buf[pos+1]=='<':
                    inc(pos)
                    p.symbol = reversearrowdoubleleft
                else:
                    p.symbol = reversearrowleft
            elif p.buf[pos+1]==':': inc(pos); p.symbol = minuscolon
            elif p.buf[pos+1]=='-': 
                inc(pos)
                if p.buf[pos+1]=='-':
                    isSymbol = false
                    p.bufpos = pos+1
                    parseMultilineString(p)
                    AddToken newString(p.value, dedented=true)
                elif p.buf[pos+1]=='>':
                    inc(pos)
                    p.symbol = longarrowright
                else:
                    p.symbol = doubleminus
            else: p.symbol = minus
        of '=': 
            if p.buf[pos+1]=='~':
                inc(pos)
                p.symbol = approxequal
            elif p.buf[pos+1]=='>': 
                inc(pos)
                if p.buf[pos+1]=='>':
                    inc(pos)
                    p.symbol = thickarrowdoubleright
                else:
                    p.symbol = thickarrowright
            elif p.buf[pos+1]=='<': inc(pos); p.symbol = equalless
            elif p.buf[pos+1]=='=':
                inc(pos)
                if p.buf[pos+1]=='>':
                    inc(pos)
                    p.symbol = longthickarrowright
                else:
                    p.symbol = doubleequal
            else:
                p.symbol = equal
        of '<':
            case p.buf[pos+1]:
                of '=': 
                    inc(pos)
                    if p.buf[pos+1]=='=':
                        inc(pos)
                        if p.buf[pos+1]=='>':
                            inc(pos)
                            p.symbol = longthickarrowboth
                        else:
                            p.symbol = longthickarrowleft
                    elif p.buf[pos+1]=='>':
                        inc(pos)
                        p.symbol = thickarrowboth
                    else:
                        p.symbol = thickarrowleft
                of '-': 
                    inc(pos)
                    if p.buf[pos+1]=='-':
                        inc(pos)
                        if p.buf[pos+1]=='>':
                            inc(pos)
                            p.symbol = longarrowboth
                        else:
                            p.symbol = longarrowleft
                    elif p.buf[pos+1]=='>':
                        inc(pos)
                        p.symbol = arrowboth
                    else:
                        p.symbol = arrowleft
                of '~':
                    inc(pos)
                    if p.buf[pos+1]=='>':
                        inc(pos)
                        p.symbol = tildeboth
                    else:
                        p.symbol = tildeleft
                of '>': inc(pos); p.symbol = lessgreater
                of '<': 
                    inc(pos)
                    if p.buf[pos+1]=='<':
                        inc(pos)
                        p.symbol = triplearrowleft
                    elif p.buf[pos+1]=='-':
                        inc(pos)
                        if p.buf[pos+1]=='>' and p.buf[pos+2]=='>':
                            inc(pos,2)
                            p.symbol = arrowdoubleboth
                        else:
                            p.symbol = arrowdoubleleft
                    elif p.buf[pos+1]=='=':
                        inc(pos)
                        if p.buf[pos+1]=='>' and p.buf[pos+2]=='>':
                            inc(pos,2)
                            p.symbol = thickarrowdoubleboth
                        else:
                            p.symbol = thickarrowdoubleleft
                    else:
                        p.symbol = doublearrowleft
                of '|':
                    inc (pos)
                    if p.buf[pos+1]=='>':
                        inc(pos)
                        p.symbol = triangleboth
                    else:
                        p.symbol = triangleleft
                of ':': inc(pos); p.symbol = lesscolon
                else: p.symbol = lessthan
        of '>':
            case p.buf[pos+1]:
                of '=': inc(pos); p.symbol = greaterequal
                of '-':
                    inc(pos)
                    if p.buf[pos+1]=='<':
                        inc(pos)
                        p.symbol = reversearrowboth
                    else:
                        p.symbol = reversearrowright
                of '>': 
                    inc(pos)
                    if p.buf[pos+1]=='>':
                        inc(pos)
                        p.symbol = triplearrowright
                    elif p.buf[pos+1]=='-':
                        inc(pos)
                        if p.buf[pos+1]=='<' and p.buf[pos+2]=='<':
                            inc(pos,2)
                            p.symbol = reversearrowdoubleboth
                        else:
                            p.symbol = reversearrowdoubleright
                    else:
                        p.symbol = doublearrowright
                of ':': inc(pos); p.symbol = greatercolon
                else: p.symbol = greaterthan
        else: 
            discard # shouldn't reach here

    if isSymbol:
        inc(pos)
        p.bufpos = pos
        AddToken newSymbol(p.symbol)

template parsePath(p: var Parser, root: Value, curLevel: int, asLiteral: bool = false) =
    p.values.add(@[root])

    while p.buf[p.bufpos]==Backslash:
        inc(p.bufpos)
        if isIdentifierStart(p.buf, p.bufpos):
            setLen(p.value, 0)
            parseIdentifier(p, alsoAddCurrent=true)
            p.values[^1].add(newLiteral(p.value))
            continue

        case p.buf[p.bufpos]:
            of PermittedNumbers_Start:
                setLen(p.value, 0)
                parseNumber(p, inPath=true)
                if hasDot: p.values[^1].add(newFloating(p.value))
                else: p.values[^1].add(newInteger(p.value))
            of LBracket:
                when asLiteral:
                    break
                else:
                    inc(p.bufpos)
                    setLen(p.value,0)
                    var subblock = parseBlock(p,curLevel+1,isSubBlock=true)
                    p.values[^1].add(subblock)
            else:
                break

template parseUnit(p: var Parser) =
    setLen(p.value, 0)
    var pos = p.bufpos
    inc(pos)
    while p.buf[pos] in PermittedQuantityChars:
        add(p.value, p.buf[pos])
        inc(pos)
    p.bufpos = pos

template parseExponent(p: var Parser) =
    setLen(p.value, 0)
    var pos = p.bufpos
    inc(pos)
    if p.buf[pos] in {'+', '-'}:
        add(p.value, p.buf[pos])
        inc(pos)

    while p.buf[pos] in Digits:
        add(p.value, p.buf[pos])
        inc(pos)

    p.bufpos = pos

proc parseBlock(p: var Parser, level: int, isSubBlock: bool = false, isSubInline: bool = false): Value {.inline.} =
    #var topBlock: Value
    var scriptStr: string
    var topBlock =
        if isSubInline:
            newInline()
        else:
            newBlock()
    # if isSubBlock: topBlock = newBlock()
    # else: topBlock = newInline()
    let initialLine = p.lineNumber
    var tokenLine: int

    template parseAndAddIdentifier() =
        parseIdentifier(p, alsoAddCurrent=true)
        if p.value.len == 1 and p.value[0] == Underscore:
            AddToken newSymbol(underscore)
        elif p.buf[p.bufpos] == Colon:
            inc(p.bufpos)
            AddToken newLabel(p.value)
        elif p.buf[p.bufpos] == Backslash:
            if isIdentifierStart(p.buf, p.bufpos+1) or 
               (p.buf[p.bufpos+1] in PermittedNumbers_Start) or
               p.buf[p.bufpos+1]==LBracket:
                parsePath(p, newWord(p.value), level)
                if p.buf[p.bufpos]==Colon:
                    inc(p.bufpos)
                    AddToken newPathLabel(p.values[^1])
                else:
                    AddToken newPath(p.values[^1])
                discard p.values.pop()
            else:
                inc(p.bufpos)
                AddToken newSymbol(backslash)
        else:
            AddToken newWord(p.value)

    while true:
        setLen(p.value, 0)
        skip(p, scriptStr)
        tokenLine = if p.noLines: 0 else: lineMarker(p.lineNumber, p.fileId)

        # identifiers starting with a non-ASCII letter
        if unlikely(p.buf[p.bufpos] >= '\128') and isIdentifierStart(p.buf, p.bufpos):
            parseAndAddIdentifier()
            continue

        case p.buf[p.bufpos]
            of EOF:
                if unlikely(level!=0): 
                    p.lineNumber = initialLine
                    if isSubBlock:
                        Error_MissingClosingSquareBracket()
                    else:
                        Error_MissingClosingParenthesis()
                break
            of Quote:
                parseString(p)
                if unlikely(p.buf[p.bufpos] == Colon):
                    inc(p.bufpos)
                    AddToken newLabel(p.value)
                else:
                    AddToken newString(p.value)
            # of BackTick:
            #     parseString(p, stopper=BackTick)
            #     AddToken newChar(p.value)
            of Colon:
                parseIdentifier(p, alsoAddCurrent=false)
                if Empty(p.value):
                    if p.buf[p.bufpos]==Colon:
                        inc(p.bufpos)
                        AddToken newSymbol(doublecolon)
                    elif p.buf[p.bufpos]=='=':
                        inc(p.bufpos)
                        AddToken newSymbol(colonequal)
                    else:
                        AddToken newSymbol(colon)
                else:
                    AddToken newType(p.value, p.typeScope)
            of PermittedNumbers_Start:
                parseNumber(p)
                if hasDot: 
                    if p.value.count(Dot)>1:
                        AddToken newVersion(p.value)
                    else:
                        if p.buf[p.bufpos]==BackTick:
                            let pv = newFloating(p.value)
                            parseUnit(p)
                            AddToken newQuantity(pv, p.value)
                        elif p.buf[p.bufpos] in ScientificNotation_Start and p.buf[p.bufpos+1] in ScientificNotation:
                            let pv = p.value
                            parseExponent(p)
                            AddToken newFloating(pv & "e" & p.value)
                        else:
                            AddToken newFloating(p.value)
                else:
                    if p.buf[p.bufpos]==BackTick:
                        let pv = newInteger(p.value, p.lineNumber)
                        parseUnit(p)
                        AddToken newQuantity(pv, p.value)
                    elif p.buf[p.bufpos]==Colon:
                        inc(p.bufpos)
                        let leftValue = newInteger(p.value, p.lineNumber)
                        setLen(p.value, 0)
                        parseNumber(p)
                        if hasDot: 
                            raise newException(ValueError, "Invalid syntax for rationals")
                        else:
                            if p.buf[p.bufpos]==BackTick:
                                let pv = newRational(leftValue, newInteger(p.value, p.lineNumber))
                                parseUnit(p)
                                AddToken newQuantity(pv, p.value)
                            else:
                                AddToken newRational(leftValue, newInteger(p.value, p.lineNumber))
                    elif p.buf[p.bufpos]=='e' and p.buf[p.bufpos+1] in ScientificNotation:
                        let pv = p.value
                        parseExponent(p)
                        AddToken newFloating(pv & "e" & p.value)
                    else:
                        AddToken newInteger(p.value, p.lineNumber)
            of Symbols:
                parseAndAddSymbol(p,topBlock)
            of Backslash:
                if isIdentifierStart(p.buf, p.bufpos+1) or
                   (p.buf[p.bufpos+1] == LBracket):
                    parsePath(p, newWord("this"), level)
                    if p.buf[p.bufpos]==Colon:
                        inc(p.bufpos)
                        AddToken newPathLabel(p.values[^1])
                    else:
                        AddToken newPath(p.values[^1])
                    discard p.values.pop()
                elif p.buf[p.bufpos+1]==Backslash: 
                    inc(p.bufpos, 2)
                    AddToken newSymbol(doublebackslash)
                elif p.buf[p.bufpos+1] == '/':
                    inc(p.bufpos, 2)
                    AddToken newSymbol(logicalor)
                else: 
                    inc(p.bufpos)
                    AddToken newSymbol(backslash)
                    
            of PermittedIdentifiers_Start:
                parseAndAddIdentifier()
            of Tick:
                # first try parsing it as a normal :literal
                let initialP = p.bufpos
                parseIdentifier(p, alsoAddCurrent=false)
                if Empty(p.value): 
                    # if it's empty, then try parsing it as :symbolLiteral
                    if likely(p.buf[p.bufpos] in Symbols):
                        parseAndAddSymbol(p,topBlock)
                        if LastToken.m == backslash and p.buf[p.bufpos] in ['n', 'r', 't', 'b', 'f', 'v', 'a', 'e', 'x', 'u', 'U', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9']:
                            p.bufpos = p.bufpos - 2
                            parseString(p, stopper=Tick)
                            ReplaceLastToken charFromLiteral(p.value)
                        elif p.buf[p.bufpos]==Tick:
                            p.bufpos = initialP
                            parseString(p, stopper=Tick)
                            ReplaceLastToken charFromLiteral(p.value)
                        else:
                            ReplaceLastToken(newSymbolLiteral(LastToken.m))
                    else:
                        p.bufpos = p.bufpos - 1
                        parseString(p, stopper=Tick)
                        if Empty(p.value):
                            Error_EmptyCharacter()
                        AddToken charFromLiteral(p.value)
                else:
                    if p.buf[p.bufpos] == Backslash:
                        if isIdentifierStart(p.buf, p.bufpos+1) or 
                           (p.buf[p.bufpos+1] in PermittedNumbers_Start):
                            parsePath(p, newWord(p.value), level, asLiteral=true)
                            # if p.buf[p.bufpos]==Colon:
                            #     inc(p.bufpos)
                            #     AddToken newPathLabel(p.values[^1])
                            # else:
                            AddToken newPathLiteral(p.values[^1])
                            discard p.values.pop()
                        else:
                            inc(p.bufpos)
                            AddToken newSymbol(backslash)
                    elif p.buf[p.bufpos]==Tick:
                        #parseString(p, stopper=BackTick)
                        AddToken charFromLiteral(p.value)
                        inc(p.bufpos)
                    else:
                        AddToken newLiteral(p.value)
            of BackTick:
                parseUnit(p)
                AddToken newUnit(p.value)
            of Dot:
                if p.buf[p.bufpos+1] == Dot:
                    inc(p.bufpos, 2)
                    if p.buf[p.bufpos] == Dot:
                        inc(p.bufpos)
                        AddToken newSymbol(longellipsis)
                    else:
                        AddToken newSymbol(ellipsis)
                elif p.buf[p.bufpos+1] == '/':
                    inc(p.bufpos, 2)
                    AddToken newSymbol(dotslash)
                else:
                    parseIdentifier(p, alsoAddCurrent=false)
                    if p.buf[p.bufpos] == Colon:
                        inc(p.bufpos)
                        AddToken newAttributeLabel(p.value)
                    else:
                        AddToken newAttribute(p.value)
            of LBracket:
                inc(p.bufpos)
                var subblock = parseBlock(p,level+1, isSubBlock=true)
                AddToken subblock
            of RBracket:
                if isSubBlock:
                    inc(p.bufpos)
                    break
                else:
                    if isSubInline:
                        p.lineNumber = initialLine
                        Error_MissingClosingParenthesis()
                    else:
                        Error_StrayClosingSquareBracket()
            of LParen:
                inc(p.bufpos)
                var subblock = parseBlock(p, level+1, isSubInline=true)
                if p.buf[p.bufpos] == Backslash and
                   (isIdentifierStart(p.buf, p.bufpos+1) or
                    (p.buf[p.bufpos+1] in PermittedNumbers_Start) or
                    p.buf[p.bufpos+1] == LBracket):
                    # `(...)\path`
                    parsePath(p, subblock, level)
                    if p.buf[p.bufpos]==Colon:
                        inc(p.bufpos)
                        AddToken newPathLabel(p.values[^1])
                    else:
                        AddToken newPath(p.values[^1])
                    discard p.values.pop()
                else:
                    AddToken subblock
            of RParen:
                if isSubInline:
                    inc(p.bufpos)
                    break
                else:
                    if isSubBlock:
                        p.lineNumber = initialLine
                        Error_MissingClosingSquareBracket()
                    else:
                        Error_StrayClosingParenthesis()
            of LCurly:
                parseCurlyString(p)
            of RCurly:
                Error_StrayClosingCurlyBracket()
            of '\194':
                if p.buf[p.bufpos+1]=='\171': # got «
                    if p.buf[p.bufpos+2]=='\194' and p.buf[p.bufpos+3]=='\171':
                        parseSafeString(p)
                        AddToken newString(p.value)
                    else:
                        parseFullLineString(p)
                        AddToken newString(unicode.strip(p.value))
                elif p.buf[p.bufpos+1]=='\172': # ¬
                    AddToken newSymbol(logicalnot)
                    inc(p.bufpos, 2)
                else:
                    inc(p.bufpos)
            of '\195':
                if p.buf[p.bufpos+1]=='\184': # ø
                    AddToken newSymbol(slashedzero)
                    inc(p.bufpos, 2)
                else:
                    inc(p.bufpos)
            of '\226':
                if p.buf[p.bufpos+1]=='\136': 
                    case p.buf[p.bufpos+2]:
                        of '\133': # ø
                            AddToken newSymbol(slashedzero)
                            inc(p.bufpos, 3)
                        of '\136': # ∈
                            AddToken newSymbol(element)
                            inc(p.bufpos, 3)
                        of '\137': # ∉
                            AddToken newSymbol(notelement)
                            inc(p.bufpos, 3)
                        of '\143': # ∏
                            AddToken newSymbol(product)
                            inc(p.bufpos, 3)
                        of '\145': # ∑
                            AddToken newSymbol(summation)
                            inc(p.bufpos, 3)
                        of '\158': # ∞
                            AddToken newSymbol(infinite)
                            inc(p.bufpos, 3)
                        of '\167': # ∧
                            AddToken newSymbol(logicaland)
                            inc(p.bufpos, 3)
                        of '\168': # ∨
                            AddToken newSymbol(logicalor)
                            inc(p.bufpos, 3)
                        of '\169': # ∩
                            AddToken newSymbol(intersection)
                            inc(p.bufpos, 3)
                        of '\170': # ∪
                            AddToken newSymbol(union)
                            inc(p.bufpos, 3)
                        else:
                            inc(p.bufpos, 2)
                elif p.buf[p.bufpos+1]=='\138':
                    case p.buf[p.bufpos+2]:
                        of '\130': # ⊂
                            AddToken newSymbol(subset)
                            inc(p.bufpos, 3)
                        of '\131': # ⊃
                            AddToken newSymbol(superset)
                            inc(p.bufpos, 3)
                        of '\134': # ⊆
                            AddToken newSymbol(subsetorequal)
                            inc(p.bufpos, 3)
                        of '\135': # ⊇
                            AddToken newSymbol(supersetorequal)
                            inc(p.bufpos, 3)
                        of '\187': # ⊻
                            AddToken newSymbol(logicalxor)
                            inc(p.bufpos, 3)
                        of '\188': # ⊼
                            AddToken newSymbol(logicalnand)
                            inc(p.bufpos, 3)    
                        else:
                            inc(p.bufpos, 2)
                else:
                    inc(p.bufpos)
            else:
                inc(p.bufpos)

    if scriptStr!="":
        topBlock.data = parseDataBlock(doParse(scriptStr,false))
    return topBlock

proc parseAsDictionary(blk: Value, start: int): Value =
    result = newDictionary()
    var i = start
    while i < blk.a.len:
        case blk.a[i].kind:
            of Label: 
                let lbl = blk.a[i].s
                i += 1
                var values: ValueArray
                while i < blk.a.len and blk.a[i].kind!=Label:
                    case blk.a[i].kind:
                        of Block:
                            values.add(parseDataBlock(blk.a[i]))
                        of String, Literal, Word:
                            values.add(newString(blk.a[i].s))
                        else:
                            values.add(blk.a[i])
                    i += 1
                if values.len > 1:
                    result.d[lbl] = newBlock(values)
                elif values.len == 1:
                    result.d[lbl] = values[0]
                else:
                    result.d[lbl] = VNULL
            else:
                discard

        if i < blk.a.len and blk.a[i].kind!=Label:
            i += 1

proc parseAsBlock(blk: Value, start: int): Value =
    result = newBlock()
    var i = start
    var values: ValueArray
    while i < blk.a.len:
        case blk.a[i].kind:
            of Block:
                values.add(parseDataBlock(blk.a[i]))
            of String, Literal, Word, Label:
                values.add(newString(blk.a[i].s))
            # of Newline:
            #     if values.len > 1:
            #         result.a.add(newBlock(values))
            #         values.setLen(0)
            #     elif values.len == 1:
            #         result.a.add(values[0])
            #         values.setLen(0)
            #     else:
            #         discard
            else:
                values.add(blk.a[i])
        
        i += 1
    
    if values.len > 0:
        if result.a.len == 0 or values.len == 1:
            result.a.add(values)
        else:
            result.a.add(newBlock(values))

#=======================================
# Methods
#=======================================

proc parseDataBlock*(blk: Value): Value =
    ## Parse given value as a data block
    ## and return the parsed result
    if blk.kind != Block or blk.a.len == 0:
        return VNULL

    var i = 0
    # while i < blk.a.len and blk.a[i].kind==Newline:
    #     i += 1

    if i==blk.a.len:
        return VNULL

    if blk.a[i].kind==Label:
        result = parseAsDictionary(blk, i)
    else:
        result = parseAsBlock(blk, i)

proc doParse*(input: string, isFile: bool = true, inFile: bool = false): Value =
    ## Parse a string or file path
    ## and return the result as a Block of values
    ## 
    ## Use ``inFile`` when ``input`` is the contents of the file
    ## in the current frame, so that syntax errors are reported 
    ## at the corresponding line

    var p: Parser
    p.noLines = not (isFile or inFile)

    let sourcePath =
        if isFile: input
        elif inFile: currentFrame().path
        else: ""

    if not p.noLines:
        p.fileId = sourceFileId(sourcePath)

    p.typeScope = (if isFile: typeScopeOf(sourcePath) else: currentTypeScope())

    # open stream
    if isFile:
        var filePath = input
        when not defined(WEB):
            if unlikely(not fileExists(filePath)):
                Error_ScriptNotExists(input)

            var stream = newFileStream(filePath)
        else:
            var stream = newStringStream(filePath)
        lexbase.open(p, stream)
    else:
        var stream = newStringStream(input)

        # (a buffer just as big as the input, 
        # instead of the default 8KB - each time)
        lexbase.open(p, stream, bufLen = min(input.len + 1, 8192))
    try:
        # do parse    
        result = parseBlock(p, 0)
    except VError as e:
        if not p.noLines:
            e.context = ErrorContext(line: p.lineNumber, file: sourcePath)
        raise e
    except CatchableError as e:
        if not p.noLines:
            CurrentLine = lineMarker(p.lineNumber, p.fileId)
        raise e

    # close lexer
    lexbase.close(p)
