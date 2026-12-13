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

import extras/checksums/md5, extras/checksums/sha1, extras/checksums/sha2

when not defined(WEB):
    import helpers/crypto
import helpers/strings

import vm/lib

when not defined(WEB):
    import vm/errors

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
        description = "calculate the CRC32 polynomial of given string or binary",
        args        = {
            "value" : {String,Binary,Literal, PathLiteral}
        },
        attrs       = NoAttrs,
        returns     = {String,Nothing},
        example     = """
            print crc "The quick brown fox jumps over the lazy dog"
            ; 414FA339
            ..........
            print crc to :binary [1 2 3]
            ; 55BC801D
        """:
            #=======================================================
            if xKind in {Literal, PathLiteral}:
                ensureInPlaceAny()
                InPlaced.s = InPlaced.s.crc32()
            elif xKind == Binary:
                push(newString(x.n.crc32()))
            else:
                push(newString(x.s.crc32()))

    builtinWhen not defined(WEB), "decrypt",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "decrypt given value with given key or password (AES-256-GCM)",
        args        = {
            "value" : {Binary},
            "key"   : {String,Binary}
        },
        attrs       = NoAttrs,
        returns     = {Binary},
        example     = """
            secret: encrypt "attack at dawn" "my password"

            print to :string decrypt secret "my password"
            ; attack at dawn
        """:
            #=======================================================
            if yKind == Binary and y.n.len != KeySize:
                Error_InvalidValue(currentBuiltinName, "", "a key of " & $(y.n.len) & " bytes", "a key of " & $(KeySize) & " bytes, or a password")

            var res: seq[byte]
            let ok = if yKind == Binary: decryptBytes(x.n, y.n, isPassword=false, res)
                     else: decryptBytes(x.n, y.s.toOpenArrayByte(0, y.s.high), isPassword=true, res)
            if not ok:
                Error_InvalidValue(currentBuiltinName, "", Dumper(x), "data encrypted with given key or password")

            push(newBinary(res))

    builtin "digest",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get digest for given value (default: MD5)",
        args        = {
            "value" : {String, Literal, PathLiteral}
        },
        attrs       = {
            "sha"   : ({Logical},"use SHA1"),
            "sha256": ({Logical},"use SHA-256"),
            "sha512": ({Logical},"use SHA-512")
        },
        returns     = {String,Nothing},
        example     = """                
        print digest "Hello world"
        ; 3e25960a79dbc69b674cd4ec67a72c62
        ..........
        print digest.sha "Hello world"
        ; 7b502c3a1f48c8609ae212cdfb639dee39673f5e
        ..........
        print digest.sha256 "Hello world"
        ; 64ec88ca00b268e5ba1a35678a1b5316d212f4f366b2477232534a8aeca37f3c
        """:
            #=======================================================
            if (hadAttr("sha")):
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newString(($(secureHash(InPlaced.s))).toLowerAscii()))
                else:
                    push(newString(($(secureHash(x.s))).toLowerAscii()))
            elif (hadAttr("sha256")):
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newString($(secureHash(Sha_256, InPlaced.s))))
                else:
                    push(newString($(secureHash(Sha_256, x.s))))
            elif (hadAttr("sha512")):
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newString($(secureHash(Sha_512, InPlaced.s))))
                else:
                    push(newString($(secureHash(Sha_512, x.s))))
            else:
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newString(($(toMD5(InPlaced.s))).toLowerAscii()))
                else:
                    push(newString(($(toMD5(x.s))).toLowerAscii()))

    builtinWhen not defined(WEB), "encrypt",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "encrypt given value with given key or password (AES-256-GCM)",
        args        = {
            "value" : {String,Binary},
            "key"   : {String,Binary}
        },
        attrs       = NoAttrs,
        returns     = {Binary},
        example     = """
            secret: encrypt "attack at dawn" "my password"
            ; (different every time)

            print to :string decrypt secret "my password"
            ; attack at dawn
            ..........
            ; or with a key of 32 bytes
            key: read.binary "secret.key"

            secret: encrypt "attack at dawn" key
        """:
            #=======================================================
            if yKind == Binary and y.n.len != KeySize:
                Error_InvalidValue(currentBuiltinName, "", "a key of " & $(y.n.len) & " bytes", "a key of " & $(KeySize) & " bytes, or a password")

            template encrypted(data: untyped): Value =
                newBinary(
                    if yKind == Binary: encryptBytes(data, y.n, isPassword=false)
                    else: encryptBytes(data, y.s.toOpenArrayByte(0, y.s.high), isPassword=true)
                )

            push(if xKind == Binary: encrypted(x.n) else: encrypted(x.s.toOpenArrayByte(0, x.s.high)))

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
