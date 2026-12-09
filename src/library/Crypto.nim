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

import base64, uri
when not defined(WEB):
    import extras/encodings

when not defined(WEB):
    import helpers/crypto
import helpers/strings
import helpers/url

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

    # TODO(Crypto\encode) Move function to different module?
    #  Function doesn't really correspond to cryptography anymore. Or at least most of it. What should be done?
    #  labels: library, open discussion

    builtin "encode",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "encode given value (default: base-64)",
        args        = {
            "value" : {String,Literal, PathLiteral}
        },
        attrs       = {
            "url"       : ({Logical},"encode URL based on RFC3986"),
            "spaces"    : ({Logical},"also encode spaces"),
            "slashes"   : ({Logical},"also encode slashes"),
            "from"      : ({String},"source character encoding (default: CP1252)"),
            "to"        : ({String},"target character encoding (default: UTF-8)")
        },
        returns     = {String,Nothing},
        example     = """
            print encode "Numquam fugiens respexeris"
            ; TnVtcXVhbSBmdWdpZW5zIHJlc3BleGVyaXM=
            ..........
            print encode.url "http://foo bar/"
            ; http%3A%2F%2Ffoo+bar%2F
        """:
            #=======================================================
            if (hadAttr("url")):
                let spaces = (hadAttr("spaces"))
                let slashes = (hadAttr("slashes"))
                if xKind in {Literal, PathLiteral}:
                    ensureInPlaceAny()
                    InPlaced.s = InPlaced.s.urlencode(encodeSpaces=spaces, encodeSlashes=slashes)
                else:
                    push(newString(x.s.urlencode(encodeSpaces=spaces, encodeSlashes=slashes)))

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

            let data = if xKind == Binary: x.n else: @(x.s.toOpenArrayByte(0, x.s.high))
            if yKind == Binary:
                push(newBinary(encryptBytes(data, y.n, isPassword=false)))
            else:
                push(newBinary(encryptBytes(data, y.s.toOpenArrayByte(0, y.s.high), isPassword=true)))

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
