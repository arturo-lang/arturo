#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/dictionaries.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import tables

when not defined(WEB):
    import vm/[errors, faults]
import vm/values/value

#=======================================
# Methods
#=======================================

proc flattenedDictionary*(vd: ValueDict): ValueArray =
    for k,v in vd.pairs:
        result.add(newString(k))
        result.add(v)
        
        
proc getValuesinDeep*(dict: ValueDict): ValueArray =
    when not defined(WEB): checkNesting()

    for key, value in dict.pairs:
        if value.kind == Dictionary:
            result.add getValuesinDeep(value.d)
        else:
            result.add value
