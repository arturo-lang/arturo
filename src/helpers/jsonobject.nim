#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/json.nim
#=======================================================

# TODO(Helpers/jsonobject) Rename file?
#  The filename seems a bit confusing even to me? Could we not change it to something more... self-explanatory? 
#  The only catch is that it shouldn't clash with any of Nim's stdlib modules.
#  labels: helpers, cleanup

#=======================================
# Libraries
#=======================================

import std/[json, math], sequtils, sugar
import tables, unicode

import helpers/objects

when defined(WEB):
    import jsffi, strutils

import vm/errors
when not defined(WEB):
    import vm/faults
import vm/values/[printable, value]
import vm/values/custom/[vregex, verror]

#=======================================
# Helpers
#=======================================

# TODO(Helpers/jsonobject) Verify it's working properly & add missing types, if any
#  This is both for `generateJsonNode` and `parseJsonNode` - and their WEB-specific equivalents
#  labels: helpers, enhancement, unit-test

proc generateJsonNode*(n: Value): JsonNode =
    when not defined(WEB): checkNesting()
    case n.kind
        of Null         : result = newJNull()
        of Logical      : result = newJBool(if isTrue(n): true else: false)
        of Integer      : 
            if n.iKind == NormalInteger:
                result = newJInt(n.i)
            else:
                # a raw number - i.e. as many digits as it takes
                # (that's what std/json parses big integers into, too)
                result = parseJson($(n))
        of Floating     :
            # there's no infinity or NaN in JSON
            if n.f.classify in {fcInf, fcNegInf, fcNan}:
                result = newJNull()
            else:
                result = newJFloat(n.f)
        of Version      : result = newJString($(n))
        of Type         : result = newJString($(n.t))
        of Char         : result = newJString($(n.c))
        of String,
           Word,
           Literal,
           Label,
           Attribute,
           AttributeLabel   : result = newJString(n.s)
        of Path,
           PathLabel,
           PathLiteral  : 
           result = newJArray()
           for v in n.p:
                result.add(generateJsonNode(v))
        of Symbol,
           SymbolLiteral: result = newJString($(n.m))
        of Unit         : result = newJString($(n.u))
        of Quantity     : result = newJString($(n))
        of Error        : result = newJString($(n.err))
        of ErrorKind    : result = newJString($(n.errKind))
        of Regex        : result = newJString($(n.rx))
        of Color        : result = newJString($(n))
        of Date         : result = newJString($(n))
        of Binary       : result = newJString($(n))
        of Complex      : result = newJString($(n))
        of Rational     : result = newJString($(n))
        of Inline,
           Block        : 
           result = newJArray()
           for v in n.a:
                result.add(generateJsonNode(v))
        of Range        :
            result = newJArray()
            result.add(newJInt(n.rng.start))
            result.add(newJInt(n.rng.stop))
        of Dictionary   :
            result = newJObject()
            for k,v in pairs(n.d):
                result.add(k, generateJsonNode(v))

        of Object       :
            result = newJObject()
            for k,v in n.o.objectPairs:
                result.add(k, generateJsonNode(v))
        of Store        :
            result = newJObject()
            for k,v in pairs(n.sto.data):
                result.add(k, generateJsonNode(v))

        of Function,
           Method,
           Database,
           Socket,
           Module,
           Bytecode,
           Task,
           Event,
           Channel,
           Pointer,
           Nothing,
           Any          : result = newJNull()

proc parseJsonNode*(n: JsonNode): Value =

    case n.kind
        of JString  : 
            # integers too big for a JInt are kept as raw numbers:
            # strings, that are not printed in quotes
            if n.str.len > 0 and n.str[0] in {'-', '0'..'9'} and ($(n))[0] != '"':
                result = newInteger(n.str)
            else:
                result = newString(n.str)
        of JInt     : result = newInteger(int(n.num))
        of JFloat   : result = newFloating(n.fnum)
        of JBool    : result = newLogical(n.bval)
        of JNull    : result = VNULL
        of JArray   : result = newBlock(n.elems.map((x) => parseJsonNode(x)))
        of JObject  : 
            var ret: ValueDict = initOrderedTable[string,Value]()
            for k,v in n.fields:
                ret[k] = parseJsonNode(v)

            result = newDictionary(ret)

when defined(WEB):

    proc generateJsObject*(n: Value): JsObject =
        case n.kind
            of Null         : result = toJs(nil)
            of Logical      : result = toJs(n.b)
            of Integer      : 
                if n.iKind==NormalInteger:
                    result = toJs(n.i)
                else:
                    result = toJs(n.bi)
            of Floating     : result = toJs(n.f)
            of Version      : result = toJs($(n))
            of Type         : result = toJs($(n.t))
            of Char         : result = toJs($(n.c))
            of String,
               Word,
               Literal,
               Label,
               Attribute,
               AttributeLabel   : result = toJs(n.s)
            of Path,
               PathLabel    : 
                var ret: seq[JsObject]
                for v in n.p:
                    ret.add(generateJsObject(v))
                result = toJs(ret)
            of Symbol,
               SymbolLiteral: result = toJs($(n.m))
            of Unit         : result = toJs($(n.u))
            of Quantity     : result = toJs($(n))
            of Regex        : result = toJs($(n.rx))
            of Color        : result = toJs($(n))
            of Date         : result = toJs($(n))
            of Binary       : result = toJs($(n))
            of Complex      : result = toJs($(n))
            of Rational     : result = toJs($(n))
            of Inline,
               Block        : 
                var ret: seq[JsObject]
                for v in n.a:
                    ret.add(generateJsObject(v))
                result = toJs(ret)
            of Range        :
                var ret: seq[JsObject]
                ret.add(toJs(n.rng.start))
                ret.add(toJs(n.rng.stop))
                result = toJs(ret)
            of Dictionary   :
                result = newJsObject()
                for k,v in pairs(n.d):
                    result[cstring(k)] = generateJsObject(v)
            of Object       :
                result = newJsObject()
                for k,v in n.o.objectPairs:
                    result[cstring(k)] = generateJsObject(v)
            of Store        :
                result = newJsObject()
                for k,v in pairs(n.sto.data):
                    result[cstring(k)] = generateJsObject(v)
            of Function,
               Database,
               PathLiteral,
               Error,
               ErrorKind,
               Method,
               Module,
               Socket,
               Bytecode,
               Task,
               Event,
               Channel,
               Pointer,
               Nothing,
               Any          : discard

    func isArray(x: JsObject): bool {.importcpp: "(Array.isArray(#))".}
    func jsonified(x: JsObject): cstring {.importcpp: "(JSON.stringify(#))".}

    proc parseJsObject*(n: JsObject): Value =
        if n.isNull() or n.isUndefined(): return VNULL
        case $(jsTypeOf(n)):
            of "boolean"    : result = newLogical($(jsonified(n)))
            of "number"     : 
                let got = $(jsonified(n))
                if got.contains("."):
                    result = newFloating(got)
                else:
                    result = newInteger(got)
            of "string"     : result = newString($(jsonified(n)))
            of "object"     :
                if isArray(n):
                    var ret: ValueArray
                    for item in items(n):
                        ret.add(parseJsObject(item))
                    result = newBlock(ret)
                else:
                    var ret: ValueDict = initOrderedTable[string,Value]()
                    for key,value in pairs(n):
                        ret[$(key)] = parseJsObject(value)
                    result = newDictionary(ret)

            else            : result = VNULL

#=======================================
# Methods
#=======================================

proc valueFromJson*(src: string): Value =
    let node =
        try: parseJson(src)
        except JsonParsingError as e: Error_ParsingFailed("JSON", e.msg); nil
    parseJsonNode(node)

proc jsonFromValue*(val: Value, pretty: bool = true): string =
    let node = generateJsonNode(val)
    if pretty: json.pretty(node, indent=4)
    else: $(node)

proc jsonFromValueDict*(dict: ValueDict, pretty: bool = true): string =
    let node = newJObject()
    for k,v in pairs(dict):
        node.add(k, generateJsonNode(v))
    if pretty: json.pretty(node, indent=4)
    else: $(node)