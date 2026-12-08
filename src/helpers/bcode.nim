#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/bcode.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import vm/[errors, parse]
import vm/values/[comparison, printable, value]

#=======================================
# Methods
#=======================================

proc deserializeConstants*(dataSeg: string): ValueArray =
    ## Read back the constants (data segment)
    ## of a bytecode file
    doParse(dataSeg, isFile=false).a[0].a

proc firstMismatch(original: ValueArray, readBack: ValueArray): Value =
    # the first value (looking into blocks too)
    # that wasn't read back as it was, or nil
    for i, v in original:
        if i >= readBack.len:
            return v
        let r = readBack[i]
        if v.kind in {Block, Inline} and r.kind == v.kind:
            let inner = firstMismatch(v.a, r.a)
            if not inner.isNil: return inner
        elif r.kind != v.kind or r != v:
            return v
    return nil

proc serializeConstants*(consts: ValueArray): string =
    ## Convert the constants of a Translation to code,
    ## to be stored as the data segment of a bytecode file
    ## - making sure they can be read back as the very same values
    result = codify(newBlock(consts), unwrapped=true, safeStrings=true)

    let culprit = firstMismatch(consts, deserializeConstants(result))
    if not culprit.isNil:
        Error_CannotConvert(codify(culprit), "bytecode", "the value cannot be read back from a bytecode file")
