#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/types.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import helpers/natives

import vm/errors
import vm/values/printable
import vm/values/value

#=======================================
# Methods
#=======================================

proc isOfType*(tp: Value, v: Value, maybeEmpty = false): bool =
    ## Does given value match the type specification?
    ## (`:T`, `[:T]` for a block of them - or `[N :T]`,
    ## for a block of exactly N of them)
    ##
    ## **Hint:** For a parameter (or a field), `[:T]` may be empty
    if tp.kind == Block:
        let maybeEmpty = maybeEmpty or not tp.data.isNil
        if not isTypeSpec(tp):
            Error_InvalidTypeSpecification($(tp))

        let counted = tp.a.len == 2
        let elem {.cursor.} = tp.a[^1]

        if not counted and elem.kind == Type and elem.tpKind == BuiltinType and elem.t == Any:
            return true

        if v.kind != Block:
            return false

        if counted:
            if v.a.len != tp.a[0].i: return false
        elif v.a.len == 0:
            return maybeEmpty

        for item in v.a:
            if not isOfType(elem, item, maybeEmpty):
                return false
        return true

    if v.kind != Object:
        if tp.t == Any:
            return true
        elif tp.t == Object and tp.tpKind == UserType and isNativeNumberName(tp.tid):
            # native number types (`:i32`, `:u8`, `:f64`, ...)
            return fitsNative(tp.tid, v)
        else:
            return tp.t == v.kind

    if tp.t in {Object,Any} and tp.tpKind == BuiltinType:
        return true

    if tp.tpKind == BuiltinType:
        return false

    let givenPrototype = getType(tp)
    if givenPrototype.isNil:
        return false

    # (the most common case: it's that very type)
    if v.proto == givenPrototype:
        return true

    var currentPrototype = v.proto
    while true:
        if sameType(currentPrototype, givenPrototype):
            return true

        # ...and then its parent, the parent of its parent, etc
        let parent = currentPrototype.inherits
        if parent.isNil or parent.kind != Type: break
        if (let newProto = getType(parent); not newProto.isNil):
            currentPrototype = newProto
        else:
            break

    return false
