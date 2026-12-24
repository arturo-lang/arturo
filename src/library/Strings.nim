#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Strings.nim
#=======================================================

## The main Strings module 
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

when not defined(WEB):
    import extras/nre except Regex, toSeq

    import extras/encodings

import base64, std/editdistance, json, os, uri
import sequtils, strutils, sugar
import unicode, std/wordwrap, xmltree

import helpers/charsets
import helpers/objects
import helpers/strings
import helpers/url

when not defined(WEB):
    import helpers/html as htmlHelper
    import helpers/xml as xmlHelper

import vm/errors
import vm/lib

import vm/[eval, exec]

import vm/parse

import vm/values/custom/[verror, vrange]

#=======================================
# Types
#=======================================

type
    TemplateTags = tuple[opening, closing: string]

#=======================================
# Constants
#=======================================

const
    DefaultTags: TemplateTags = ("<|", "|>")

#=======================================
# Variables
#=======================================

var
    templateStore = initTable[string,Translation]()
    interpolatedStore = initTable[string,Translation]()

#=======================================
# Helpers
#=======================================

template replaceStrWith(str: var string, src: Value, dst: Value): untyped =
    requireValue(src, {String,Regex})
    requireValue(dst, {String})
    if src.kind==String:
        str = str.replaceAll(src.s, dst.s)
    elif src.kind==Regex:
        str = str.replaceAll(src.rx, dst.s)

proc evalInterpolated(code: string, scoped: bool): Value =
    # (each `|...|` is parsed & compiled just once - and,
    # if it comes from scoped code, compiled as such)
    let key = if scoped: "\0" & code else: code
    var evaled = interpolatedStore.getOrDefault(key, nil)
    if evaled.isNil or not evaled.isUpToDate():
        let parsed = doParse(code, isFile=false)
        if scoped: markAsScopedCode(parsed)
        let (translation, canStore) = doEvalAndCheckSafety(parsed)
        evaled = translation
        if canStore: interpolatedStore[key] = evaled

    let stop = SP
    execUnscoped(evaled)
    # (there may be nothing to pop, e.g. with `| |`)
    if SP > stop: stack.pop()
    else: nil

template addRendered(res: var string, v: Value) =
    if v.kind == String: res.add(v.s)
    else: res.add($(v))

proc renderInterpolated(s: string, scoped: bool): string =
    result = newStringOfCap(s.len)
    for i, piece in splitTags(s, "|", "|"):
        if i mod 2 == 0:
            result.add(piece)
        else:
            let value = evalInterpolated(piece, scoped)
            if not value.isNil:
                result.addRendered(value)

proc fillTexts(code: Value, texts: Table[string,string]) =
    for v in code.a:
        if v.kind == String:
            if v.s in texts:
                v.s = texts[v.s]
                v.templateText = true
        elif v.kind in {Block, Inline}:
            fillTexts(v, texts)

proc execTemplate(s: string, tags: TemplateTags, scoped: bool): ValueArray =
    var key = if scoped: "\0" & s else: s
    if tags != DefaultTags:
        key = tags.opening & "\0" & tags.closing & "\0" & key
    var evaled = templateStore.getOrDefault(key, nil)
    if evaled.isNil or not evaled.isUpToDate():
        let pieces = splitTags(s, tags.opening, tags.closing)
        if pieces.len == 1:
            let text = newString(s)
            text.templateText = true
            return @[text]

        # the whole template becomes code, with its text as strings
        # (so that code can go around it: `<| if x [ |> ... <| ] |>`)
        #
        # the text itself is not parsed, since it should be left
        # exactly as it is (e.g. its line endings): we fill it in later
        var code: string
        var texts: Table[string,string]
        for i, piece in pieces:
            if i mod 2 == 0:
                if piece.len == 0: continue
                let placeholder = "\1" & $(i)
                texts[placeholder] = piece
                code.add("««" & placeholder & "»»")
            else:
                code.add(piece & "\n")

        let parsed = doParse(code, isFile=false)
        fillTexts(parsed, texts)
        if scoped: markAsScopedCode(parsed)
        let (translation, canStore) = doEvalAndCheckSafety(parsed)
        evaled = translation
        if canStore: templateStore[key] = evaled

    # execute/reduce ('array') the resulting block
    let stop = SP
    execUnscoped(evaled)

    result = sTopsFrom(stop)
    SP = stop

proc renderTemplate(s: string, tags: TemplateTags, scoped: bool): string =
    for v in execTemplate(s, tags, scoped):
        if (not v.isNil) and v.kind notin {Null, Nothing}:
            result.addRendered(v)

proc interpolatedParts(s: string, scoped: bool): ValueArray =
    for i, piece in splitTags(s, "|", "|"):
        if i mod 2 == 0:
            result.add(newString(piece))
        else:
            let value = evalInterpolated(piece, scoped)
            result.add(if value.isNil: VNULL else: value)

proc templateParts(s: string, tags: TemplateTags, scoped: bool): ValueArray =
    # (with code around text, there may be more than one
    # text - or value - in a row: so, we have to tidy them up)
    var text: string
    for v in execTemplate(s, tags, scoped):
        if v.isNil or v.kind == Nothing: continue
        if v.kind == String and v.templateText:
            text.add(v.s)
        else:
            result.add(newString(text))
            result.add(v)
            text = ""
    result.add(newString(text))

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------
    
    # TODO(Strings\alphabet) Should we move it to the Sets module?
    #  yes, strings are composed by characters which - together - form an alphabet.
    #  But what does this function return, if it's not a Set?
    #  labels: library, enhancement, cleanup, open discussion
    builtin "alphabet",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get dictionary-index charset for given locale",
        args        = {
            "locale": {String,Literal}
        },
        attrs       = {
            "lower" : ({Logical},"return lowercase characters (default)"),
            "upper" : ({Logical},"return uppercase characters"),
            "all"   : ({Logical},"also return non-dictionary characters")
        },
        returns     = {Block,Null},
        example     = """
            alphabet'es
            ; => [a b c d e f g h i j k l m n ñ o p q r s t u v w x y z]

            alphabet.upper 'es
            ; => [A B C D E F G H I J K L M N Ñ O P Q R S T U V W X Y Z]

            alphabet.all 'es
            ; => [a b c d e f g h i j k l m n ñ o p q r s t u v w x y z á é í ó ú ü]

            alphabet.lower.upper.all 'es
            ; => [a b c d e f g h i j k l m n ñ o p q r s t u v w x y z á é í ó ú ü A B C D E F G H I J K L M N Ñ O P Q R S T U V W X Y Z Á É Í Ó Ú Ü]
        """:
            #=======================================================
            let lower = hadAttr("lower")
            let upper = hadAttr("upper")
            let all = hadAttr("all")

            var got: ValueArray

            if upper:
                if lower:
                    got = getCharset(x.s, withExtras=all)

                got.add(getCharset(x.s, withExtras=all, doUppercase=true))
            else:
                got = getCharset(x.s, withExtras=all)

            push(newBlock(got))

    builtin "capitalize",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "convert given string to capitalized",
        args        = {
            "string": {String,Char,Literal,PathLiteral}
        },
        attrs       = NoAttrs,
        returns     = {String,Char,Nothing},
        example     = """
            print capitalize "hello World"      ; "Hello World"
            ..........
            str: "hello World"
            capitalize 'str                     ; str: "Hello World"
        """:
            #=======================================================
            if xKind==String: push(newString(x.s.capitalize()))
            elif xKind==Char: push(newChar(x.c.toUpper()))
            else: 
                ensureInPlaceAny()
                if InPlaced.kind==String:
                    InPlaced.s = InPlaced.s.capitalize()
                else:
                    InPlaced.c = InPlaced.c.toUpper()
                    commitInPlaceAny()

    builtin "decode",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "decode given value (default: base-64)",
        args        = {
            "value" : {String,Literal, PathLiteral}
        },
        attrs       = {
            "url"   : ({Logical},"decode URL based on RFC3986")
        },
        returns     = {String,Nothing},
        example     = """
            print decode "TnVtcXVhbSBmdWdpZW5zIHJlc3BleGVyaXM="
            ; Numquam fugiens respexeris
            ..........
            print decode.url "http%3A%2F%2Ffoo+bar%2F"
            ; http://foo bar/
        """:
            #=======================================================
            if (hadAttr("url")):
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    InPlaced.s = InPlaced.s.decodeUrl()
                else:
                    push(newString(x.s.decodeUrl()))
            else:
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    InPlaced.s = InPlaced.s.decode()
                else:
                    push(newString(x.s.decode()))

    builtin "encode",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "encode given value (default: base-64)",
        args        = {
            "value" : {String,Literal, PathLiteral}
        },
        attrs       = {
            "url"       : ({Logical},"encode URL based on RFC3986 (leaving its slashes & colons)"),
            "spaces"    : ({Logical},"also encode spaces"),
            "slashes"   : ({Logical},"also encode slashes & colons (e.g. for a single value)"),
            "from"      : ({String},"source character encoding (default: CP1252)"),
            "to"        : ({String},"target character encoding (default: UTF-8)")
        },
        returns     = {String,Nothing},
        example     = """
            print encode "Numquam fugiens respexeris"
            ; TnVtcXVhbSBmdWdpZW5zIHJlc3BleGVyaXM=
            ..........
            print encode.url "http://foo bar/"
            ; http://foo+bar/

            print encode.url.spaces "http://foo bar/"
            ; http://foo%20bar/

            print encode.url.slashes "http://foo bar/"
            ; http%3A%2F%2Ffoo+bar%2F
        """:
            #=======================================================
            if (hadAttr("url")):
                let spaces = (hadAttr("spaces"))
                let slashes = (hadAttr("slashes"))
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    InPlaced.s = InPlaced.s.urlencode(encodeSpaces=spaces, encodeSlashes=slashes, encodeColons=slashes)
                else:
                    push(newString(x.s.urlencode(encodeSpaces=spaces, encodeSlashes=slashes, encodeColons=slashes)))

            elif checkAttr("from"):
                when not defined(WEB):
                    var src = aFrom.s
                    var dest = "UTF-8"
                    if checkAttr("to"):
                        dest = aTo.s

                    if xKind in {Literal, PathLiteral}:
                        ensureInPlaceAny()
                        InPlaced.s = convert(InPlaced.s, srcEncoding=src, destEncoding=dest)
                    else:
                        push(newString(convert(x.s, srcEncoding=src, destEncoding=dest)))
                else:
                    if xKind==String:
                        push(newString(x.s))

            elif checkAttr("to"):
                when not defined(WEB):
                    var src = "CP1252"
                    var dest = aTo.s

                    if xKind in {Literal, PathLiteral}:
                        ensureInPlaceAny()
                        InPlaced.s = convert(InPlaced.s, srcEncoding=src, destEncoding=dest)
                    else:
                        push(newString(convert(x.s, srcEncoding=src, destEncoding=dest)))
                else:
                    if xKind==String:
                        push(newString(x.s))

            else:
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    InPlaced.s = InPlaced.s.encode()
                else:
                    push(newString(x.s.encode()))

    builtin "escape",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "escape given string",
        args        = {
            "string": {String,Literal,PathLiteral}
        },
        attrs       = {
            "json"  : ({Logical},"for literal use in JSON strings"),
            "regex" : ({Logical},"for literal use in regular expression"),
            "shell" : ({Logical},"for use in a shell command"),
            "xml"   : ({Logical},"for use in an XML document"),
            "html"  : ({Logical},"for use in an HTML document")
        },
        returns     = {String,Nothing},
        example     = """
            str: {a long "string" + with \diffe\rent symbols.}

            print escape str
            ; "a long \"string\" + with \\diffe\\rent symbols."

            print escape.json str
            ; a long \"string\" + with \\diffe\\rent symbols.

            print escape.regex str
            ; a\x20long\x20\x22string\x22\x20\x2B\x20with\x20\x5Cdiffe\x5Crent\x20symbols\x2E

            print escape.shell str
            ; 'a long "string" + with \diffe\rent symbols.'

            print escape.xml str
            ; a long &quot;string&quot; + with \diffe\rent symbols.
        """:
            #=======================================================
            if xKind in {Literal, PathLiteral}:
                ensureInPlaceAny()
                if (hadAttr("json")):
                    SetInPlaceAny(newString(escapeJsonUnquoted(InPlaced.s)))
                elif (hadAttr("regex")):
                    SetInPlaceAny(newString(escapeForRegex(InPlaced.s)))
                elif (hadAttr("shell")):
                    when not defined(WEB):
                        SetInPlaceAny(newString(quoteShell(InPlaced.s)))
                elif (hadAttr("xml")):
                    SetInPlaceAny(newString(xmltree.escape(InPlaced.s)))
                elif (hadAttr("html")):
                    SetInPlaceAny(newString(xmltree.escape(InPlaced.s).replace("&apos;", "&#39;")))
                else:
                    SetInPlaceAny(newString(strutils.escape(InPlaced.s)))
            else:
                if (hadAttr("json")):
                    push(newString(escapeJsonUnquoted(x.s)))
                elif (hadAttr("regex")):
                    push(newString(escapeForRegex(x.s)))
                elif (hadAttr("shell")):
                    when not defined(WEB):
                        push(newString(quoteShell(x.s)))
                elif (hadAttr("xml")):
                    push(newString(xmltree.escape(x.s)))
                elif (hadAttr("html")):
                    push(newString(xmltree.escape(x.s).replace("&apos;", "&#39;")))
                else:
                    push(newString(strutils.escape(x.s)))

    builtin "indent",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "indent each line of given text",
        args        = {
            "text"  : {String,Literal,PathLiteral}
        },
        attrs       = {
            "n"     : ({Integer},"pad by given number of spaces (default: 4)"),
            "with"  : ({String},"use given padding")
        },
        returns     = {String,Nothing},
        example     = """
            str: "one\ntwo\nthree"

            print indent str
            ;     one
            ;     two
            ;     three

            print indent .n:10 .with:"#" str
            ; ##########one
            ; ##########two
            ; ##########three
        """:
            #=======================================================
            var count = 4
            var padding = " "

            if checkAttr("n"):
                requireNormalInteger(aN)
                count = aN.i

            if checkAttr("with"):
                padding = aWith.s

            if xKind in {Literal, PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newString(indent(InPlaced.s, count, padding)))
            else:
                push(newString(indent(x.s, count, padding)))      

    builtin "jaro",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "calculate Jaro distance/similarity between given strings",
        args        = {
            "stringA"   : {String},
            "stringB"   : {String}
        },
        attrs       = NoAttrs,
        returns     = {Floating},
        example     = """
            jaro "one" "one"        ; => 1.0

            jaro "crate" "trace"    ; => 0.7333333333333334
            jaro "dwayne" "duane"   ; => 0.8222222222222223

            jaro "abcdef" "fedcba"  ; => 0.3888888888888888
            jaro "abcde" "vwxyz"    ; => 0.0
        """:
            push(newFloating(jaro(x.s,y.s)))    

    builtin "join",
        alias       = unaliased, 
        op          = opJoin,
        rule        = PrefixPrecedence,
        description = "join collection of values into string",
        args        = {
            "collection"    : {Block,Literal,PathLiteral}
        },
        attrs       = {
            "with"  : ({String, Char},"use given separator"),
            "path"  : ({Logical},"join as path components"),
            "lines" : ({Logical},"join with newlines as separator."),
            "words" : ({Logical},"join with spaces as separator")
        },
        returns     = {String,Binary,Nothing},
        example     = """
            arr: ["one" "two" "three"]
            print join arr
            ; onetwothree
            
            print join.with:"," arr
            ; one,two,three
            
            join 'arr
            ; arr: "onetwothree"
            ..........
            print join ['H' 'e' 'l' 'l' 'o' '!']
            ; Hello!

            print join @["1 + 2 = " 1+2]
            ; 1 + 2 = 3
            ..........
            print join @[to :binary [1 2] to :binary [3]]
            ; 01 02 03
            ..........
            join.with:'-' ["Hello" "world"]
            ; => "Hello-world"
            ..........
            join.words ["This" "is" "a" "sentence."]
            ; => "This is a sentence."
            ..........
            ; This example uses the universal new line character
            ; If you need to use carriage return for some reason, use join.with: "\\r\\n" instead.
            print join.lines ["# Recipe" "" "1. Apple" "2. Banana"]
            ; # Recipe
            ;
            ; 1. Apple
            ; 2. Banana
        """:
            #=======================================================
            if (hadAttr("path")):
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newString(joinPath(InPlaced.a.map(proc (v:Value):string = $(v)))))
                else:
                    push(newString(joinPath(x.a.map(proc (v:Value):string = $(v)))))
            else:
                var sep: string
                if checkAttr("with"):
                    if likely(aWith.kind == String):
                        sep = aWith.s
                    else:
                        sep = $(aWith.c)
                elif hadAttr("words"):
                    sep = " "
                elif hadAttr("lines"):
                    sep = "\n"
                else:
                    sep = ""

                template joined(items: ValueArray): Value =
                    if items.len > 0 and items.allIt(it.kind == Binary):
                        # binaries are joined into a :binary
                        var res: seq[byte]
                        for i, item in items:
                            if i > 0 and sep.len > 0:
                                res.add(sep.toOpenArrayByte(0, sep.high))
                            res.add(item.n)
                        newBinary(res)
                    else:
                        newString(items.map(proc (v:Value):string = $(v)).join(sep))

                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(joined(InPlaced.a))
                else:
                    push(joined(x.a))

    builtin "levenshtein",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "calculate Levenshtein distance/similarity between given strings",
        args        = {
            "stringA"   : {String},
            "stringB"   : {String}
        },
        attrs       = {
            "align" : ({Logical},"return aligned strings"),
            "with"  : ({Char},"use given filler for alignment (default: -)")
        },
        returns     = {Integer,Block},
        example     = """
            print levenshtein "for" "fur"         ; 1
            print levenshtein "one" "one"         ; 0
            ..........
            print join.with:"\n" levenshtein .align "ACTGCACTGAC" "GCATGACTAT"
            ; AC-TGCACTGAC
            ; GCATG-ACT-AT
        """:
            if ( hadAttr("align")):
                var filler:Rune = "-".runeAt(0)
                if checkAttr("with"):
                    filler = aWith.c
                let aligned = levenshteinAlign(x.s,y.s,filler)
                push(newStringBlock(@[aligned[0], aligned[1]]))
            else:
                push(newInteger(editDistance(x.s,y.s)))

    builtin "lower",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "convert given string to lowercase",
        args        = {
            "string": {String,Char,Literal,PathLiteral}
        },
        attrs       = NoAttrs,
        returns     = {String,Char,Nothing},
        example     = """
            print lower "hello World, 你好!"      ; "hello world, 你好!"
            ..........
            str: "hello World, 你好!"
            lower 'str                           ; str: "hello world, 你好!"
            ..........
            ch: 'A'
            lower ch    
            ; => 'a'  
        """:
            #=======================================================
            if xKind==String: push(newString(x.s.toLower()))
            elif xKind==Char: push(newChar(x.c.toLower()))
            else: 
                ensureInPlaceAny()
                if InPlaced.kind==String:
                    InPlaced.s = InPlaced.s.toLower()
                else:
                    InPlaced.c = InPlaced.c.toLower()
                    commitInPlaceAny()

    builtin "match",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get matches within string, using given pattern or regular expression",
        args        = {
            "string": {String},
            "regex" : {Regex, String, Char}
        },
        attrs       = {
            "once"      : ({Logical},"get just the first match"),
            "count"     : ({Logical},"just get number of matches"),
            "capture"   : ({Logical},"get capture groups only"),
            "named"     : ({Logical},"get named capture groups as a dictionary"),
            "bounds"    : ({Logical},"get match bounds only"),
            "in"        : ({Range},"get matches within given range"),
            "full"      : ({Logical},"get results as an array of match results")
        },
        returns     = {Integer,Block,Dictionary},
        example     = """
        match "hello" "hello"                   ; => ["hello"]
        match "x: 123, y: 456" {/[0-9]+/}       ; => ["123" "456"]
        match "this is a string" {/[0-9]+/}     ; => []
        ..........
        match.once "x: 123, y: 456" {/[0-9]+/}      ; => ["123"]
        ..........
        match.count "some words" {/\w+/}        ; => 2
        ..........
        match.capture "abc" {/(.)/}             ; => ["a" "b" "c"]

        match.capture "x: 123, y: 456 - z: 789, w: 012" 
                      {/\w: (\d+), \w: (\d+)/}
        ; => [["123" "456"] ["789" "012"]]
        ..........
        inspect match.capture.named "x: 123, y: 456 - z: 789, w: 012" 
                                    {/\w: (?<numA>\d+), \w: (?<numB>\d+)/}
        ;[ :block
        ;    [ :dictionary
        ;        numA  :		123 :string
        ;        numB  :		456 :string
        ;    ]
        ;    [ :dictionary
        ;        numA  :		789 :string
        ;        numB  :		012 :string
        ;    ]
        ;]
        ..........
        match.bounds "hELlo wORLd" {/[A-Z]+/} 
        ; => [1..2 7..9]
        ..........
        match.in:0..2 "hello" {/l/}             ; => ["l"]
        """:
            #=======================================================
            let rgx : VRegex =
                if yKind==Regex: y.rx
                elif yKind==String: newRegex(y.s).rx
                else: newRegex($(y.c)).rx

            var iFrom = 0
            var iTo = int.high

            let doOnce = hadAttr("once")
            let doCount = hadAttr("count")
            let doCapture = hadAttr("capture")
            let doNamed = hadAttr("named")
            let doBounds = hadAttr("bounds")
            let doFull = hadAttr("full")

            # match bounds are in bytes: return
            # them as character indices instead
            proc runeBounds(a, b: int): Value =
                newRange(x.s.byteToRuneIndex(a), x.s.byteToRuneIndex(b+1)-1, 1, false, true, true)

            if checkAttr("in"):
                iFrom = aIn.rng.start
                if iFrom < 0: 
                    iFrom = 0
                    
                iTo = aIn.rng.stop
                if iTo >= x.s.len: 
                    iTo = x.s.len-1

            if doCount:
                var cnt = 0
                for m in x.s.findIter(rgx, iFrom, iTo):
                    cnt += 1
                push(newInteger(cnt))

            elif doFull:
                var matches, matchesBounds: ValueArray
                var captures, capturesBounds: ValueArray

                for m in x.s.findIter(rgx, iFrom, iTo):
                    matches.add(newString(m.match))
                    let mBounds = m.matchBounds
                    matchesBounds.add(runeBounds(mBounds.a, mBounds.b))

                    # optional groups that didn't participate
                    # in the match have no value: use `null`
                    let capts = (m.captures.toSeq).map((w) => (if w.isSome: newString(w.get) else: VNULL))
                    captures.add(newBlock(capts))
                    let cBounds = (m.captureBounds.toSeq).map((w) => (if w.isSome: runeBounds(w.get.a, w.get.b) else: VNULL))
                    capturesBounds.add(newBlock(cBounds))

                    if doOnce: break

                let fMatches = (matches.zip(matchesBounds)).map((w) => newBlock(w))
                let fCaptures = (captures.zip(capturesBounds)).map((w) => newBlock(w))

                push(newDictionary({
                    "matches":  newBlock(fMatches),
                    "captures": newBlock(fCaptures)
                }.toOrderedTable))

            else:
                var res: ValueArray

                for m in x.s.findIter(rgx, iFrom, iTo):
                    if doCapture:
                        if doNamed:
                            when defined(WEB):
                                # (in the order of the groups)
                                var named = newDictionary()
                                for (k, v) in m.captures.named:
                                    named.d[k] = newString(v)
                                res.add(named)
                            else:
                                res.add(newStringDictionary(m.captures.toTable))
                        else:
                            # optional groups that didn't participate
                            # in the match have no value: use `null`
                            let captures = (m.captures.toSeq).map((w) => (if w.isSome: newString(w.get) else: VNULL))
                            if captures.len == 1:
                                res.add(captures[0])
                            else:
                                res.add(newBlock(captures))
                    elif doBounds:
                        let bounds = m.matchBounds
                        res.add(runeBounds(bounds.a, bounds.b))
                    else:
                        res.add(newString(m.match))
                    
                    if doOnce: break

                push(newBlock(res))

    builtin "outdent",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "outdent each line of given text, by using minimum shared indentation",
        args        = {
            "text"  : {String,Literal,PathLiteral}
        },
        attrs       = {
            "n"     : ({Integer},"unpad by given number of spaces"),
            "with"  : ({String},"use given padding")
        },
        returns     = {String,Nothing},
        example     = """
            print outdent {:
                one
                    two
                    three
            :}
            ; one
            ;     two
            ;     three
            ..........
            print outdent.n:1 {:
                one
                    two
                    three
            :}
            ;  one
            ;      two
            ;      three

        """:
            #=======================================================
            var count = 0
            if xKind in {Literal,PathLiteral}:
                ensureInPlaceAny()
                count = indentation(InPlaced.s)
            else:
                count = indentation(x.s)

            var padding = " "

            if checkAttr("n"):
                requireNormalInteger(aN)
                count = aN.i

            if checkAttr("with"):
                padding = aWith.s

            if xKind in {Literal, PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newString(unindent(InPlaced.s, count, padding)))
            else:
                push(newString(unindent(x.s, count, padding))) 

    builtin "pad",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "align string by adding given padding",
        args        = {
            "string"    : {String,Literal,PathLiteral},
            "padding"   : {Integer}
        },
        attrs       = {
            "center"    : ({Logical},"add padding to both sides"),
            "right"     : ({Logical},"add right padding"),
            "with"      : ({Char},"pad with given character")
        },
        returns     = {String},
        example     = """
            pad "good" 10                 ; => "      good"
            pad.right "good" 10           ; => "good      "
            pad.center "good" 10          ; => "   good   "
            ..........
            a: "hello"
            pad 'a 10                     ; a: "     hello"
            ..........
            pad.with:'0' to :string 123 5
            ; => 00123
        """:
            #=======================================================
            requireNormalInteger(y)
            var padding = ' '.Rune
            if checkAttr("with"):
                padding = aWith.c

            if (hadAttr("right")):
                if xKind==String: push(newString(unicode.alignLeft(x.s, y.i, padding=padding)))
                else: 
                    ensureInPlaceAny()
                    InPlaced.s = unicode.alignLeft(InPlaced.s, y.i, padding=padding)
            elif (hadAttr("center")):
                if xKind==String: push(newString(centerUnicode(x.s, y.i, padding=padding)))
                else: 
                    ensureInPlaceAny()
                    InPlaced.s = centerUnicode(InPlaced.s, y.i, padding=padding)
            else:
                if xKind==String: push(newString(unicode.align(x.s, y.i, padding=padding)))
                else: 
                    ensureInPlaceAny()
                    InPlaced.s = unicode.align(InPlaced.s, y.i, padding=padding)

    builtin "render",
        alias       = tilde, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "render template with |string| interpolation",
        args        = {
            "template"  : {String,Literal,PathLiteral}
        },
        attrs       = {
            "parts"     : ({Logical},"get a block with the text and the values in it, one after the other"),
            "recursive" : ({Logical},"keep rendering the result, until there's nothing left to render (not with .parts)"),
            "template"  : ({Logical,Block},"render as a template, with <| code |> (or given opening & closing) tags - also around text")
        },
        returns     = {String,Block,Nothing},
        example     = """
        x: 2
        greeting: "hello"
        print ~"|greeting|, your number is |x|"       ; hello, your number is 2
        ..........
        ; the values are left as they are, and there's always
        ; some text (even if empty) before and after each one
        name: "John"
        render.parts "select * from users where name = |name|"
        ; => ["select * from users where name = " "John" ""]
        ..........
        ; careful: whatever is in the values gets executed, too
        name: "John"
        greeting: "Hello |name|"
        print render "|greeting|!"                    ; Hello |name|!
        print render.recursive "|greeting|!"          ; Hello John!
        ..........
        fruit: ["apple" "banana"]
        print render.template {
            <ul>
            <| loop fruit 'f [ |><li><| f |></li><| ] |>
            </ul>
        }
        ; <ul>
        ; <li>apple</li><li>banana</li>
        ; </ul>
        ..........
        ; using different tags
        name: "John"
        print render.template: ["#{" "}"] "Hello #{name}!"
        ; Hello John!
        """:
            #=======================================================
            let recursive = (hadAttr("recursive"))
            var tags = DefaultTags
            let templated = (
                if checkAttr("template"):
                    if aTemplate.kind == Block:
                        requireAttrValueBlock("template", aTemplate, {String})
                        aTemplate.requireBlockSize(2)
                        tags = (aTemplate.a[0].s, aTemplate.a[1].s)
                        if tags.opening.len == 0 or tags.closing.len == 0:
                            Error_InvalidValue(currentBuiltinName, ".template:", Dumper(aTemplate), "two non-empty strings")
                    true
                else: false
            )
            let inParts = (hadAttr("parts"))
            let scoped = xKind == String and x.scoped
            var res: string
            if xKind in {Literal,PathLiteral}:
                ensureInPlaceAny()
                res = InPlaced.s
            else:
                res = x.s

            if inParts:
                let parts = (
                    if templated: templateParts(res, tags, scoped)
                    else: interpolatedParts(res, scoped)
                )

                if xKind in {Literal,PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newBlock(parts))
                else:
                    push(newBlock(parts))
                return

            # (if there are no tags, there's nothing to do)
            let opening = (if templated: tags.opening else: "|")
            while res.hasTag(opening):
                let rendered = (
                    if templated: renderTemplate(res, tags, scoped)
                    else: renderInterpolated(res, scoped)
                )
                let finished = (not recursive) or rendered == res
                res = rendered
                if finished: break

            if xKind in {Literal,PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newString(res))
            else:
                push(newString(res))

    # TODO(Strings\replace) better implementation with more options needed
    #  Obviously, no need to overdo it here. But at least, we could add support for things like `.once`
    #  or strict replacement of the matched groups, etc - if possible, in the style of `match`
    #
    #  see: https://discord.com/channels/765519132186640445/829324913097048065/1078717850270842962
    #  labels: enhancement,library

    builtin "replace",
        alias       = unaliased, 
        op          = opReplace,
        rule        = PrefixPrecedence,
        description = "replace every matched substring/s with given replacement string and return result",
        args        = {
            "string"        : {String, Literal,PathLiteral},
            "match"         : {String, Regex, Block},
            "replacement"   : {String, Block}
        },
        attrs       = NoAttrs,
        returns     = {String,Nothing},
        example     = """
            replace "hello" "l" "x"         ; => "hexxo"
            ..........
            str: "hello"
            replace 'str "l" "x"            ; str: "hexxo"
            ..........
            replace "hello" ["h" "l"] "x"           ; => "xexxo"
            replace "hello" ["h" "o"] ["x" "z"]     ; => "xellz"
        """:
            #=======================================================
            if zKind==Block and yKind!=Block:
                # a single match, with a block of replacements: as a block of one
                if xKind==String:
                    var final = x.s
                    if z.a.len > 0: replaceStrWith(final, y, z.a[0])
                    push(newString(final))
                else:
                    ensureInPlaceAny()
                    if z.a.len > 0: replaceStrWith(InPlaced.s, y, z.a[0])
                return

            if xKind==String:
                if yKind==String:
                    push(newString(x.s.replaceAll(y.s, z.s)))
                elif yKind==Regex:
                    push(newString(x.s.replaceAll(y.rx, z.s)))
                else:
                    var final = x.s
                    if zKind==String:
                        for item in y.a:
                            replaceStrWith(final, item, z)
                    else:
                        let lim = min(len(y.a), len(z.a))
                        var i = 0
                        while i < lim:
                            replaceStrWith(final, y.a[i], z.a[i])
                            inc i
                    push(newString(final))
            else:
                ensureInPlaceAny()
                if yKind==String:
                    InPlaced.s = InPlaced.s.replaceAll(y.s, z.s)
                elif yKind==Regex:
                    InPlaced.s = InPlaced.s.replaceAll(y.rx, z.s)
                else:
                    if zKind==String:
                        for item in y.a:
                            replaceStrWith(InPlaced.s, item, z)
                    else:
                        let lim = min(len(y.a), len(z.a))
                        var i = 0
                        while i < lim:
                            replaceStrWith(InPlaced.s, y.a[i], z.a[i])
                            inc i

    builtin "strip",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "strip whitespace from given string",
        args        = {
            "string": {String,Literal,PathLiteral}
        },
        attrs       = {
            "start" : ({Logical},"strip leading whitespace"),
            "end"   : ({Logical},"strip trailing whitespace")
        },
        returns     = {String,Nothing},
        example     = """
            str: "     Hello World     "

            print ["strip all:"      ">" strip str       "<"]
            print ["strip leading:"  ">" strip.start str "<"]
            print ["strip trailing:" ">" strip.end str   "<"]

            ; strip all: > Hello World < 
            ; strip leading: > Hello World      < 
            ; strip trailing: >      Hello World <
        """:
            #=======================================================
            var leading = (hadAttr("start"))
            var trailing = (hadAttr("end"))

            if not leading and not trailing:
                leading = true
                trailing = true

            if xKind==String: push(newString(strutils.strip(x.s, leading, trailing)))
            else: 
                ensureInPlaceAny()
                InPlaced.s = strutils.strip(InPlaced.s, leading, trailing) 

    builtin "translate",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "takes a dictionary of translations and replaces each instance sequentially",
        args        = {
            "string"        : {String, Literal, PathLiteral},
            "translations"  : {Dictionary}
        },
        attrs       = NoAttrs,
        returns     = {String,Nothing},
        example     = """
            print translate "the brown fox jumped over the lazy dog" #[
                brown: "green" 
                fox: "wolf" 
                jumped:"flew" 
                dog:"cat"
            ]
            ; the green wolf flew over the lazy cat
        """:
            #=======================================================
            for replacement in y.d.values:
                requireValue(replacement, {String})
            let replacements = (toSeq(y.d.pairs)).map((w) => (w[0], w[1].s))

            if xKind==String:
                push(newString(x.s.multiReplace(replacements)))
            else:
                ensureInPlaceAny()
                InPlaced.s = InPlaced.s.multiReplace(replacements)

    builtin "truncate",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "truncate string at given length",
        args        = {
            "string": {String,Literal,PathLiteral},
            "cutoff": {Integer}
        },
        attrs       = {
            "with"      : ({String},"use given filler"),
            "preserve"  : ({Logical},"preserve word boundaries")
        },
        returns     = {String,Nothing},
        example     = """
            str: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Suspendisse erat quam"

            truncate str 30
            ; => "Lorem ipsum dolor sit amet, con..."

            truncate.preserve str 30
            ; => "Lorem ipsum dolor sit amet,..."

            truncate.with:"---" str 30
            ; => "Lorem ipsum dolor sit amet, con---"

            truncate.preserve.with:"---" str 30
            ; => "Lorem ipsum dolor sit amet,---"
        """: 
            #=======================================================
            requireNormalInteger(y)
            var with = "..."
            if checkAttr("with"):
                with = aWith.s

            if (hadAttr("preserve")):
                if xKind==String: push(newString(truncatePreserving(x.s, y.i, with)))
                else: 
                    ensureInPlaceAny()
                    InPlaced.s = truncatePreserving(InPlaced.s, y.i, with)
            else:
                if xKind==String: push(newString(truncate(x.s, y.i, with)))
                else: 
                    ensureInPlaceAny()
                    InPlaced.s = truncate(InPlaced.s, y.i, with)

    builtin "unescape",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "unescape given string",
        args        = {
            "string": {String,Literal,PathLiteral}
        },
        attrs       = {
            "json"  : ({Logical},"from a JSON-escaped string"),
            "xml"   : ({Logical},"from an XML document"),
            "html"  : ({Logical},"from an HTML document")
        },
        returns     = {String,Nothing},
        example     = """
            print unescape "a\\nb\\tc"
            ; a
            ; b   c
            ..........
            print unescape.json {a \"b\" c}
            ; a "b" c
            ..........
            print unescape.html "a &amp; b &lt; c &#65;"
            ; a & b < c A
        """:
            #=======================================================
            proc doUnescape(s: string): string =
                if (hadAttr("json")):
                    result = parseJson("\"" & s & "\"").getStr()
                elif (hadAttr("xml")):
                    when not defined(WEB):
                        result = unescapeXmlEntities(s)
                    else:
                        result = s
                elif (hadAttr("html")):
                    when not defined(WEB):
                        result = unescapeHtmlEntities(s)
                    else:
                        result = s
                else:
                    result = unescaped(s)

            if xKind in {Literal, PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newString(doUnescape(InPlaced.s)))
            else:
                push(newString(doUnescape(x.s)))

    builtin "upper",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "convert given string to uppercase",
        args        = {
            "string": {String,Char,Literal,PathLiteral}
        },
        attrs       = NoAttrs,
        returns     = {String,Char,Nothing},
        example     = """
            print upper "hello World, 你好!"       ; "HELLO WORLD, 你好!"
            ..........
            str: "hello World, 你好!"
            upper 'str                           ; str: "HELLO WORLD, 你好!"
            ..........
            ch: 'a'
            upper ch    
            ; => 'A'                     
        """:
            #=======================================================
            if xKind==String: push(newString(x.s.toUpper()))
            elif xKind==Char: push(newChar(x.c.toUpper()))
            else: 
                ensureInPlaceAny()
                if InPlaced.kind==String:
                    InPlaced.s = InPlaced.s.toUpper()
                else:
                    InPlaced.c = InPlaced.c.toUpper()
                    commitInPlaceAny()

    builtin "wordwrap",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "word wrap a given string",
        args        = {
            "string": {String,Literal,PathLiteral}
        },
        attrs       = {
            "at"    : ({Integer},"use given max line width (default: 80)")
        },
        returns     = {String},
        example     = """
            print wordwrap {Lorem ipsum dolor sit amet, consectetur adipiscing elit. In eget mauris non justo mattis dignissim. Cras in lobortis felis, id ultricies ligula. Curabitur egestas tortor sed purus vestibulum auctor. Cras dui metus, euismod sit amet suscipit et, cursus ullamcorper felis. Integer elementum condimentum neque, et sagittis arcu rhoncus sed. In luctus congue eros, viverra dapibus mi rhoncus non. Pellentesque nisl diam, auctor quis sapien nec, suscipit aliquam velit. Nam ac nisi justo.}
            ; Lorem ipsum dolor sit amet, consectetur adipiscing elit. In eget mauris non
            ; justo mattis dignissim. Cras in lobortis felis, id ultricies ligula. Curabitur
            ; egestas tortor sed purus vestibulum auctor. Cras dui metus, euismod sit amet
            ; suscipit et, cursus ullamcorper felis. Integer elementum condimentum neque, et
            ; sagittis arcu rhoncus sed. In luctus congue eros, viverra dapibus mi rhoncus
            ; non. Pellentesque nisl diam, auctor quis sapien nec, suscipit aliquam velit. Nam
            ; ac nisi justo.
            ..........
            print wordwrap.at: 10 "one two three four five six seven eight nine ten"
            ; one two
            ; three four
            ; five six
            ; seven 
            ; eight nine
            ; ten 
        """:
            #=======================================================
            var cutoff = 80
            if checkAttr("at"):
                requireNormalInteger(aAt)
                cutoff = aAt.i
            
            if xKind in {Literal, PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newString(wrapWords(InPlaced.s, maxLineWidth=cutoff)))
            else:
                push newString(wrapWords(x.s, maxLineWidth=cutoff))

    #----------------------------
    # Predicates
    #----------------------------

    builtin "ascii?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given character/string is in ASCII",
        args        = {
            "string": {String,Char}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            ascii? 'd'              ; true
            ..........
            ascii? '😀'             ; false

            ascii? "hello world"    ; true
            ascii? "Hællø wœrld"    ; false
            ascii? "Γειά!"          ; false
        """:
            #=======================================================
            if xKind==Char:
                push(newLogical(ord(x.c)<128))
            else:
                var allOK = true
                for ch in runes(x.s):
                    if ord(ch) >= 128:
                        allOK = false
                        push(VFALSE)
                        break

                if allOK:
                    push(VTRUE)

    builtin "lower?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given string is lowercase",
        args        = {
            "string": {String,Char}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            lower? "ñ"               ; => true
            lower? "X"               ; => false
            lower? "Hello World"     ; => false
            lower? "hello"           ; => true
            ..........
            lower? 'a'               ; => true
            lower? 'A'               ; => false
        """:
            #=======================================================
            if xKind==Char:
                push(newLogical(x.c.isLower()))
            else:
                var broken = false
                for c in runes(x.s):
                    if not c.isLower():
                        push(VFALSE)
                        broken = true
                        break

                if not broken:
                    push(VTRUE)

    builtin "match?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if string matches given regular expression",
        args        = {
            "string": {String},
            "regex" : {Regex, String}
        },
        attrs       = {
            "in"        : ({Range},"get matches within given range")
        },
        returns     = {Logical},
        example     = """
        match? "hello" {/l/}            ; => true
        match? "hello" {/x/}            ; => false

        match? "hello" "l"              ; => true
        ..........
        match?.in:0..1 "hello" {/l/}        ; => false
        match?.in:2..4 "hello" {/l/}        ; => true
        """:
            #=======================================================
            let rgx : VRegex =
                if yKind==Regex: y.rx
                else: newRegex(y.s).rx

            var iFrom = 0
            var iTo = int.high

            if checkAttr("in"):
                iFrom = aIn.rng.start
                if iFrom < 0: 
                    iFrom = 0
                    
                iTo = aIn.rng.stop
                if iTo >= x.s.len: 
                    iTo = x.s.len-1

            var matched = false
            for m in x.s.findIter(rgx, iFrom, iTo):
                matched = true
                break

            push newLogical(matched)

    builtin "numeric?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given string is numeric",
        args        = {
            "string": {String,Char}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            numeric? "hello"            ; => false
            numeric? "3.14"             ; => true
            numeric? "18966"            ; => true
            numeric? "3:5"              ; => true
            numeric? "0xdeadbeef"       ; => true
            numeric? "123xxy"           ; => false
        """:
            #=======================================================
            let str =
                if likely(xKind==String): x.s.strip(leading=true,trailing=false,{'-'})
                else: $(x.c)

            let isNumeric =
                try:
                    let res = doParse(str, isFile=false)
                    res.a.len==1 and res.a[0].kind in {Integer,Floating,Rational}
                except VError:
                    # not even valid code (e.g. an unmatched parenthesis)
                    false

            push(newLogical(isNumeric))

    builtin "prefix?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if string starts with given prefix",
        args        = {
            "string": {String},
            "prefix": {String, Regex, Char}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            prefix? "hello" "he"          ; => true
            prefix? "boom" "he"           ; => false
            ..........
            prefix? "hello" {/\w+/}       ; => true
            prefix? "world" {/\d+/}       ; => false
            ..........
            prefix? "hello" 'h'           ; => true
        """:
            #=======================================================
            if likely(yKind==String):
                push(newLogical(x.s.startsWith(y.s)))
            elif yKind==Regex:
                push(newLogical(x.s.startsWith(y.rx)))
            else:
                push(newLogical(x.s.len > 0 and x.s.runeAtPos(0)==y.c))

    builtin "suffix?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if string ends with given suffix",
        args        = {
            "string": {String},
            "suffix": {String, Regex, Char}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            suffix? "hello" "lo"          ; => true
            suffix? "boom" "lo"           ; => false
            ..........
            suffix? "hello" {/\w/}        ; => true
            suffix? "world" {/\d/}        ; => false
            ..........
            suffix? "hello" 'o'           ; => true
            suffix? "world" 'o'           ; => false
        """:
            #=======================================================
            if likely(yKind==String):
                push(newLogical(x.s.endsWith(y.s)))
            elif yKind==Regex:
                push(newLogical(x.s.endsWith(y.rx)))
            else:
                # (just the last character)
                push(newLogical(x.s.len > 0 and x.s.lastRune(x.s.high)[0] == y.c))

    builtin "upper?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given string is uppercase",
        args        = {
            "string": {String,Char}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            upper? "Ñ"               ; => true
            upper? "x"               ; => false
            upper? "Hello World"     ; => false
            upper? "HELLO"           ; => true
            ..........
            upper? 'A'               ; => true
            upper? 'a'               ; => false
        """:
            #=======================================================
            if xKind==Char:
                push(newLogical(x.c.isUpper()))
            else:
                var broken = false
                for c in runes(x.s):
                    if not c.isUpper():
                        push(VFALSE)
                        broken = true
                        break

                if not broken:
                    push(VTRUE)

    builtin "whitespace?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given string consists only of whitespace",
        args        = {
            "string": {String,Char}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            whitespace? "hello"           ; => false
            whitespace? " "               ; => true
            whitespace? "\n \n"           ; => true
            whitespace? ""                ; => false
            ..........
            whitespace? ' '               ; => true
            whitespace? '\n'              ; => true
            whitespace? 'a'               ; => false
        """:
            #=======================================================
            if xKind==Char:
                push(newLogical(x.c.isWhitespace()))
            else:
                push(newLogical(x.s.isWhitespace()))
