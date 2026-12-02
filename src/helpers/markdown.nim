#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/markdown.nim
#=======================================================

#=======================================
# Libraries
#=======================================

when not defined(WEB):
    import extras/md4c

import vm/values/value

#=======================================
# Methods
#=======================================

when not defined(WEB):

    func parseMarkdownInput*(input: string): Value =
        var ret: memBuffer = memBuffer(size: 0, asize: 0, data: "")
        discard toMarkdown( cstring(input), cint(len(input)), addr ret,0,0)
        var str = newString(ret.size)
        copyMem(addr(str[0]), ret.data, ret.size)
        freeMarkdownBuffer(addr ret)
        return newString(str)