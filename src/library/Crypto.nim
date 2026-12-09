#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Crypto.nim
#=======================================================

## The main Crypto module 
## (part of the standard library)

# TODO(Crypto) more potential built-in function candidates?
#  labels: library, enhancement, open discussion

# TODO(Crypto) is module's name a misnomer?
#  labels: library, enhancement, open discussion

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

import extras/checksums/md5, extras/checksums/sha1

import helpers/strings

import vm/lib

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    builtin "crc",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "calculate the CRC32 polynomial of given string",
        args        = {
            "value" : {String,Literal, PathLiteral}
        },
        attrs       = NoAttrs,
        returns     = {String,Nothing},
        example     = """
            print crc "The quick brown fox jumps over the lazy dog"
            ; 414FA339
        """:
            #=======================================================
            if xKind in {Literal, PathLiteral}:
                ensureInPlaceAny()
                InPlaced.s = InPlaced.s.crc32()
            else:
                push(newString(x.s.crc32()))

    builtin "digest",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get digest for given value (default: MD5)",
        args        = {
            "value" : {String, Literal, PathLiteral}
        },
        attrs       = {
            "sha"   : ({Logical},"use SHA1")
        },
        returns     = {String,Nothing},
        example     = """                
        print digest "Hello world"
        ; 3e25960a79dbc69b674cd4ec67a72c62
        ..........
        print digest.sha "Hello world"
        ; 7b502c3a1f48c8609ae212cdfb639dee39673f5e
        """:
            #=======================================================
            if (hadAttr("sha")):
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newString(($(secureHash(InPlaced.s))).toLowerAscii()))
                else:
                    push(newString(($(secureHash(x.s))).toLowerAscii()))
            else:
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newString(($(toMD5(InPlaced.s))).toLowerAscii()))
                else:
                    push(newString(($(toMD5(x.s))).toLowerAscii()))

    builtin "hash",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get hash for given value",
        args        = {
            "value" : {Any}
        },
        attrs       = {
            "string": ({Logical},"get as a string")
        },
        returns     = {Integer,String},
        example     = """
            print hash "hello"      ; 613153351
            print hash [1 2 3]      ; 645676735036410
            print hash 123          ; 123

            a: [1 2 3]
            b: [1 2 3]
            print (hash a)=(hash b) ; true
        """:
            #=======================================================
            if (hadAttr("string")):
                push(newString($(hash(x))))
            else:
                push(newInteger(hash(x)))
