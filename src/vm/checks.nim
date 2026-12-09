#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/checks.nim
#=======================================================

## Helpers & value checkers for Arturo's standard library.

#=======================================
# Libraries
#=======================================

import sequtils, strutils

import helpers/terminal

import vm/[globals, stack, errors]
import vm/values/[value, printable]

#=======================================
# Constants
#=======================================

const
    BigIntegerBuiltins* = [
        "abs", "acos", "acosh", "acsec", "acsech", "actan", "actanh",
        "add", "and", "arrange", "asec", "asech", "asin", "asinh",
        "atan", "atan2", "atanh", "ceil", "chunk", "clamp", "cluster",
        "collect", "convert", "cos", "cosh", "csec", "csech", "ctan",
        "ctanh", "dec", "digits", "div", "divmod", "enumerate", "even?",
        "every?", "exp", "factorial", "factors", "fdiv", "floor",
        "fold", "gamma", "gather", "hypot", "in", "inc", "ln", "log",
        "loop", "map", "maximum", "minimum", "mod", "mul", "neg",
        "negative?", "not", "odd?", "one?", "or", "positive?", "pow",
        "powmod", "prime?", "round", "sec", "sech", "serve", "shl",
        "shr", "sign", "sin", "sinh", "some?", "sqrt", "sub", "tan",
        "tanh", "xor", "zero?"
    ]
    ## the builtins that take care of big :integer arguments themselves;
    ## for every other one, a big :integer where an :integer is expected
    ## is an error (it would only see garbage, instead of its value)

#=======================================
# Helpers
#=======================================

proc markArgument*(names: openArray[string], pos: int): string =
    ## the function's arguments, with
    ## the one at given position marked
    result = names[0..pos].join(" ") & fg(redColor) & " \u25c4" & resetColor()
    if pos < names.high:
        result &= " " & names[pos+1..^1].join(" ")

proc showWrongArgumentTypeError*(name: string, pos: int, params: openArray[Value], expected: openArray[(string, set[ValueKind])]) =
    ## show relevant error message in case ``require`` 
    ## fails to validate the arguments passed to the 
    ## function
    var expectedValues = toSeq((expected[pos][1]).items)
    let acceptedStr = expectedValues.map(proc(x:ValueKind):string = stringify(x)).join(", ")
    let names = expected.map(proc(aa:(string,set[ValueKind])):string = aa[0])

    Error_WrongArgumentType(name, markArgument(names, pos), Dumper(params[^1]), $(pos+1), acceptedStr)

proc showIntegerTooLargeError*(name: string, v: Value) {.noinline.} =
    ## a big :integer, where a normal one is needed
    Error_IntegerOperationOverflow(name, @[Dumper(v)])

proc checkAttributeInteger*(name: string, v: Value, expected: set[ValueKind]): bool {.inline.} =
    ## an attribute's value: not a big :integer,
    ## unless the builtin can take care of it
    if unlikely(v.kind == Integer and v.iKind == BigInteger and Integer in expected and name notin BigIntegerBuiltins):
        showIntegerTooLargeError(name, v)
    true

proc showWrongInPlaceTypeError*(name: string, actual: Value, expected: openArray[(string, set[ValueKind])]) {.noinline.} =
    ## same, for the value of an in-place target (`'x`);
    ## kept out of line, so as not to weigh on the builtins
    showWrongArgumentTypeError(name, 0, [actual], expected)

proc showWrongAttributeTypeError*(fName: string, aName: string, actual:Value, expected: set[ValueKind]): bool =
    ## show relevant error message in case an attribute
    ## fails to validate its argument
    var expectedValues = toSeq(expected.items)
    let acceptedStr = expectedValues.map(proc(x:ValueKind):string = stringify(x)).join(" ")
    Error_WrongAttributeType(fName, aName & ":" & fg(redColor) & " \u25c4" & resetColor(), Dumper(actual), acceptedStr)

proc showWrongValueTypeError*(fName: string, actual: Value, pre: string, expected: set[ValueKind] | string) =
    let actualStr = pre & "[" & valueKind(actual) & "...]"
    let acceptedStr = 
        when expected is set[ValueKind]:
            (toSeq(expected.items)).map(proc(x:ValueKind):string = stringify(x)).join(" ")
        else:
            expected

    Error_IncompatibleBlockValue(fName, actualStr, acceptedStr)

proc showWrongValueAttrTypeError*(fName: string, attr: string, actual: Value, expected: set[ValueKind] | string) =
    let actualStr = "[" & valueKind(actual) & "...]"
    let acceptedStr = 
        when expected is set[ValueKind]:
            (toSeq(expected.items)).map(proc(x:ValueKind):string = stringify(x)).join(" ")
        else:
            expected

    Error_IncompatibleBlockValueAttribute(fName, "." & attr, actualStr, acceptedStr)

proc showUnsupportedFeatureError*(fName: string, feature = "ui") =
    when defined(WEB):
        Error_UnsupportedFeature(fName, "Web builds")
    else:
        Error_MissingFeature(fName, feature)

#=======================================
# Methods
#=======================================

template require*(name: string, spec: untyped): untyped =
    ## make sure that the given arguments match the given spec, 
    ## before passing the control to the function
    when spec!=NoArgs:
        const currentBuiltinName {.inject.} = name

        if unlikely(SP<(static spec.len)):
            Error_NotEnoughArguments(currentBuiltinName, SP, spec.len)

    when (static spec.len)>=1 and spec!=NoArgs:
        # what an in-place target (`'x`) may hold: the
        # first argument's types, minus Literal & PathLiteral
        const inPlaceSpec {.inject, used.} = block:
            var s = spec
            s[0][1] = s[0][1] - {Literal, PathLiteral}
            s

        let x {.inject.} = stack.pop()
        let xKind {.inject, used.} = x.kind
        when not (ANY in static spec[0][1]):
            if unlikely(not (xKind in (static spec[0][1]))):
                showWrongArgumentTypeError(currentBuiltinName, 0, [x], spec)
            when Integer in (static spec[0][1]) and name notin BigIntegerBuiltins:
                if unlikely(xKind == Integer and x.iKind == BigInteger):
                    showIntegerTooLargeError(currentBuiltinName, x)
                
        when (static spec.len)>=2:
            let y {.inject.} = stack.pop()
            let yKind {.inject, used.} = y.kind
            when not (ANY in static spec[1][1]):
                if unlikely(not (yKind in (static spec[1][1]))):
                    showWrongArgumentTypeError(currentBuiltinName, 1, [x,y], spec)
                when Integer in (static spec[1][1]) and name notin BigIntegerBuiltins:
                    if unlikely(yKind == Integer and y.iKind == BigInteger):
                        showIntegerTooLargeError(currentBuiltinName, y)
                    
            when (static spec.len)>=3:
                let z {.inject.} = stack.pop()
                let zKind {.inject, used.} = z.kind
                when not (ANY in static spec[2][1]):
                    if unlikely(not (zKind in (static spec[2][1]))):
                        showWrongArgumentTypeError(currentBuiltinName, 2, [x,y,z], spec)
                    when Integer in (static spec[2][1]) and name notin BigIntegerBuiltins:
                        if unlikely(zKind == Integer and z.iKind == BigInteger):
                            showIntegerTooLargeError(currentBuiltinName, z)

template requireBlockSize*(v: Value, expected: int, maxExpected: int = 0) =
    when not defined(BUNDLE):
        when maxExpected == 0:
            if unlikely(v.a.len != expected):
                Error_IncompatibleBlockSize(currentBuiltinName, v.a.len, $(expected))
        else:
            if unlikely(v.a.len < expected or v.a.len > maxExpected):
                Error_IncompatibleBlockSize(currentBuiltinName, v.a.len, $(expected) & ".." & $(maxExpected))

template requireValue*(v: Value, expected: set[ValueKind], position: int = 1, message: set[ValueKind] | string = {}) = 
    when not defined(BUNDLE):
        template pre(): untyped {.redefine.} = 
            when position == 2:
                valueKind(x) & " "
            elif position == 3:
                valueKind(x) & " " & valueKind(y) & " "
            else:
                ""

        if unlikely(v.kind notin expected):
            when message is string:
                showWrongValueTypeError(currentBuiltinName, v, pre, message)
            else:
                showWrongValueTypeError(currentBuiltinName, v, pre, expected)

template requireValueBlock*(v: Value, expected: set[ValueKind], position: int = 1, message: set[ValueKind] | string = {}) = 
    for item in v.a:
        requireValue(item, expected, position, message)

template requireParamTypes*(v: Value) =
    ## Every block in a list of parameters must be a type
    ## specification: `[:T]` or `[N :T]` (e.g. `[3 :integer]`)
    for item in v.a:
        if item.kind == Block and not isTypeSpec(item):
            Error_InvalidTypeSpecification($(item))

template requireAttrValue*(attr: string, v: Value, expected: set[ValueKind], message: set[ValueKind] | string = {}) =
    when not defined(BUNDLE):
        if unlikely(v.kind notin expected):
            when message is string:
                showWrongValueAttrTypeError(currentBuiltinName, attr, v, message)
            else:
                showWrongValueAttrTypeError(currentBuiltinName, attr, v, expected)

template requireAttrValueBlock*(attr: string, v: Value, expected: set[ValueKind], message: set[ValueKind] | string = {}) = 
    for item in v.a:
        requireAttrValue(attr, item, expected, message)
