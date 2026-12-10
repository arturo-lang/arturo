#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/yaml.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import json, math, strutils, tables

import extras/libyaml

import helpers/[jsonobject, objects]

import vm/[errors, faults]
import vm/values/[printable, value]

#=======================================
# Constants
#=======================================

const
    YamlTagPrefix = "tag:yaml.org,2002:"

#=======================================
# Helpers
#=======================================

# Plain scalars are resolved as in YAML 1.2's Core Schema:
# https://yaml.org/spec/1.2.2/#1023-core-schema

func isYamlNull(s: string): bool =
    s in ["", "~", "null", "Null", "NULL"]

func isYamlBool(s: string): bool =
    s in ["true", "True", "TRUE", "false", "False", "FALSE"]

func isYamlInt(s: string): bool =
    if s.len == 0: return false
    if s.len > 2 and s[0] == '0' and s[1] in {'o', 'x'}:
        let digits = if s[1] == 'o': {'0'..'7'} else: HexDigits
        for c in s[2..^1]:
            if c notin digits: return false
        return true
    let start = if s[0] in {'-', '+'}: 1 else: 0
    if start == s.len: return false
    for c in s[start..^1]:
        if c notin Digits: return false
    return true

func isYamlFloat(s: string): bool =
    if s in [".nan", ".NaN", ".NAN"]: return true
    var i = 0
    if i < s.len and s[i] in {'-', '+'}: inc i
    if s.len - i == 4 and s[i..^1] in [".inf", ".Inf", ".INF"]: return true
    # [0-9]+ ( . [0-9]* )? | . [0-9]+ - followed by an optional exponent
    var digits = 0
    while i < s.len and s[i] in Digits: inc i; inc digits
    if i < s.len and s[i] == '.':
        inc i
        while i < s.len and s[i] in Digits: inc i; inc digits
    if digits == 0: return false
    if i < s.len and s[i] in {'e', 'E'}:
        inc i
        if i < s.len and s[i] in {'-', '+'}: inc i
        let expStart = i
        while i < s.len and s[i] in Digits: inc i
        if i == expStart: return false
    return i == s.len

proc yamlInt(s: string): Value =
    if s.len > 2 and s[0] == '0' and s[1] == 'x':
        newInteger(fromHex[int](s[2..^1]))
    elif s.len > 2 and s[0] == '0' and s[1] == 'o':
        newInteger(fromOct[int](s[2..^1]))
    else:
        newInteger(if s[0] == '+': s[1..^1] else: s)

proc yamlFloat(s: string): Value =
    case s
        of ".nan", ".NaN", ".NAN":
            newFloating(NaN)
        of ".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF":
            newFloating(Inf)
        of "-.inf", "-.Inf", "-.INF":
            newFloating(NegInf)
        else:
            newFloating(s)

proc resolveScalar(s: string, style: YamlScalarStyle, tag: string): Value =
    # explicitly tagged
    if tag.startsWith(YamlTagPrefix):
        case tag[YamlTagPrefix.len..^1]
            of "str"    : return newString(s)
            of "null"   : return VNULL
            of "bool"   : return newLogical(s.toLowerAscii() == "true")
            of "int"    :
                if s.isYamlInt(): return yamlInt(s)
            of "float"  :
                if s.isYamlFloat() or s.isYamlInt(): return yamlFloat(s)
            else        : discard

    # anything quoted (or a block) is a string
    if style != yamlPlain or tag == "!":
        return newString(s)

    if s.isYamlNull()   : return VNULL
    if s.isYamlBool()   : return newLogical(s[0] in {'t', 'T'})
    if s.isYamlInt()    : return yamlInt(s)
    if s.isYamlFloat()  : return yamlFloat(s)
    return newString(s)

func needsQuotes(s: string): bool =
    # would it read back as anything but this very string?
    s.isYamlNull() or s.isYamlBool() or s.isYamlInt() or s.isYamlFloat()

#=======================================
# Reading
#=======================================

type
    YamlParsingContext = object
        reader: YamlReader
        anchors: Table[string, Value]

proc yamlParsingError(ctx: YamlParsingContext) =
    Error_ParsingFailed("YAML",
        $(ctx.reader.yamlError()) &
        " (line " & $(ctx.reader.yamlErrorLine()) &
        ", column " & $(ctx.reader.yamlErrorColumn()) & ")")

proc next(ctx: var YamlParsingContext): YamlEvent =
    result = ctx.reader.yamlNext()
    if result == yamlError:
        ctx.yamlParsingError()

proc anchor(ctx: var YamlParsingContext, value: Value, name: cstring) =
    if not name.isNil:
        ctx.anchors[$name] = value

proc parseNode(ctx: var YamlParsingContext, event: YamlEvent): Value

proc keyOf(key: Value): string =
    if key.kind == String: key.s
    elif key.kind == Null: "null"
    else: $(key)

proc parseMapping(ctx: var YamlParsingContext): Value =
    var dict = initOrderedTable[string, Value]()
    var merged: seq[Value]

    result = newDictionary(dict)
    ctx.anchor(result, ctx.reader.yamlAnchor())

    var event = ctx.next()
    while event != yamlMappingEnd:
        let isMergeKey = event == yamlScalar and
                         ctx.reader.yamlScalarStyle() == yamlPlain and
                         ctx.reader.yamlScalar() == "<<"
        let key = ctx.parseNode(event)
        let value = ctx.parseNode(ctx.next())

        if isMergeKey:
            # merge keys: https://yaml.org/type/merge.html
            if value.kind == Dictionary: merged.add(value)
            elif value.kind == Block:
                for item in value.a:
                    if item.kind == Dictionary: merged.add(item)
        else:
            result.d[keyOf(key)] = value

        event = ctx.next()

    # whatever is set explicitly overrides
    # anything that gets merged in
    for source in merged:
        for k, v in source.d:
            if not result.d.hasKey(k):
                result.d[k] = v

proc parseSequence(ctx: var YamlParsingContext): Value =
    result = newBlock()
    ctx.anchor(result, ctx.reader.yamlAnchor())

    var event = ctx.next()
    while event != yamlSequenceEnd:
        result.a.add(ctx.parseNode(event))
        event = ctx.next()

proc parseNode(ctx: var YamlParsingContext, event: YamlEvent): Value =
    case event
        of yamlScalar:
            let tag = ctx.reader.yamlTag()
            result = resolveScalar(
                ctx.reader.yamlScalar(),
                ctx.reader.yamlScalarStyle(),
                if tag.isNil: "" else: $tag
            )
            ctx.anchor(result, ctx.reader.yamlAnchor())
        of yamlSequenceStart:
            result = ctx.parseSequence()
        of yamlMappingStart:
            result = ctx.parseMapping()
        of yamlAlias:
            let name = $(ctx.reader.yamlAnchor())
            if not ctx.anchors.hasKey(name):
                Error_ParsingFailed("YAML", "unknown alias (*" & name & ")")
            result = ctx.anchors[name]
        else:
            raise newException(ValueError, "YAML: unexpected " & $event)

#=======================================
# Writing
#=======================================

proc yamlFloat(f: float): string =
    if f.isNaN: ".nan"
    elif f == Inf: ".inf"
    elif f == NegInf: "-.inf"
    else: $f

proc emitString(w: YamlWriter, str: string, flow: bool, isKey: bool = false): bool =
    let style =
        if str.needsQuotes(): yamlDoubleQuoted
        elif not flow and not isKey and '\n' in str: yamlLiteral
        else: yamlAnyStyle
    w.yamlEmitScalar(str, style) == 1

proc emitNode(w: YamlWriter, node: JsonNode, flow: bool): bool =
    case node.kind
        of JNull:
            result = w.yamlEmitScalar("null", yamlPlain) == 1
        of JBool:
            result = w.yamlEmitScalar(if node.bval: "true" else: "false", yamlPlain) == 1
        of JInt:
            result = w.yamlEmitScalar($(node.num), yamlPlain) == 1
        of JFloat:
            result = w.yamlEmitScalar(yamlFloat(node.fnum), yamlPlain) == 1
        of JString:
            result = w.emitString(node.str, flow)
        of JArray:
            if w.yamlEmitSequenceStart(cint(flow)) != 1: return false
            for item in node.elems:
                if not w.emitNode(item, flow): return false
            result = w.yamlEmitSequenceEnd() == 1
        of JObject:
            if w.yamlEmitMappingStart(cint(flow)) != 1: return false
            for k, v in node.fields:
                if not w.emitString(k, flow, isKey=true): return false
                if not w.emitNode(v, flow): return false
            result = w.yamlEmitMappingEnd() == 1

proc emitValue(w: YamlWriter, val: Value, flow: bool): bool

template emitMapping(w: YamlWriter, pairs: untyped, flow: bool): bool =
    var ok = w.yamlEmitMappingStart(cint(flow)) == 1
    if ok:
        for k, v in pairs:
            if not w.emitString(k, flow, isKey=true) or not w.emitValue(v, flow):
                ok = false
                break
    ok and w.yamlEmitMappingEnd() == 1

proc emitValue(w: YamlWriter, val: Value, flow: bool): bool =
    # numbers & containers directly (e.g. so that big integers stay
    # integers), everything else exactly the way it'd be in JSON
    checkNesting()
    case val.kind
        of Integer:
            result = w.yamlEmitScalar($(val), yamlPlain) == 1
        of Floating:
            result = w.yamlEmitScalar(yamlFloat(val.f), yamlPlain) == 1
        of Block, Inline:
            if w.yamlEmitSequenceStart(cint(flow)) != 1: return false
            for item in val.a:
                if not w.emitValue(item, flow): return false
            result = w.yamlEmitSequenceEnd() == 1
        of Dictionary:
            result = w.emitMapping(val.d.pairs, flow)
        of Object:
            result = w.emitMapping(val.o.objectPairs, flow)
        of Store:
            result = w.emitMapping(val.sto.data.pairs, flow)
        else:
            result = w.emitNode(generateJsonNode(val), flow)

#=======================================
# Methods
#=======================================

proc valueFromYaml*(src: string): Value =
    ## parse given YAML source into a value
    ## (if it has more than one documents, into a block of them)
    var ctx = YamlParsingContext(reader: yamlReaderNew(src.cstring, csize_t(src.len)))
    if pointer(ctx.reader).isNil:
        raise newException(ValueError, "YAML: could not initialize parser")

    try:
        var documents: ValueArray
        var event = ctx.next()
        while event != yamlStreamEnd:
            if event == yamlDocumentStart:
                ctx.anchors.clear()
                documents.add(ctx.parseNode(ctx.next()))
                discard ctx.next()      # document end
            event = ctx.next()

        result =
            case documents.len
                of 0: VNULL
                of 1: documents[0]
                else: newBlock(documents)
    finally:
        yamlReaderFree(ctx.reader)

proc yamlFromValue*(val: Value, pretty: bool = true): string =
    ## generate YAML for given value
    ## (`pretty` = block style, otherwise everything in flow style: `{a: 1, b: [2, 3]}`)
    let w = yamlWriterNew(2)
    if pointer(w).isNil:
        raise newException(ValueError, "YAML: could not initialize emitter")

    try:
        if w.yamlEmitStart() != 1 or
           not w.emitValue(val, flow = not pretty) or
           w.yamlEmitEnd() != 1:
            raise newException(ValueError, "YAML: " & $(w.yamlWriterError()))

        result = w.yamlWriterOutput()
        result.removeSuffix("\n")
    finally:
        yamlWriterFree(w)
