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

proc isOfType*(tp: Value, v: Value): bool =
    ## Does given value match the type specification?
    ## (`:T`, `[:T]` for a block of them - or `[N :T]`,
    ## for a block of exactly N of them)
    if tp.kind == Block:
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
            return false

        for item in v.a:
            if not isOfType(elem, item):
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

    let givenPrototype = getType(tp.tid, safe=true)
    if givenPrototype.isNil or givenPrototype == NoPrototypeFound:
        return false

    # (the most common case: it's that very type)
    if v.proto == givenPrototype:
        return true

    var currentPrototype = v.proto
    while true:
        # TODO(Types\is?) better inheritance identification needed
        #  right now, we're merely comparing the names of the prototypes
        #  but what if the prototype has been redefined in the meantime?
        #  we actually have to implement a proper `==` overload for 
        #  Prototype values!
        #  labels: bug, values
        if currentPrototype.name == givenPrototype.name:
            return true

        # ...and then its parent, the parent of its parent, etc
        let parent = currentPrototype.inherits
        if parent.isNil or parent.kind != Type: break
        if (let newProto = getType(parent.tid, safe=true); not newProto.isNil and newProto != NoPrototypeFound):
            currentPrototype = newProto
        else:
            break

    return false
