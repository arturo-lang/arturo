#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/values/printable.nim
#=======================================================

## Printing & stringication for Value objects.

#=======================================
# Libraries
#=======================================

import sequtils, strformat, strutils
import sugar, tables, times, unicode

when defined(WEB):
    import helpers/jsbignums
else:
    import helpers/bignums as BignumsHelper

import helpers/identifiers
import helpers/terminal as TerminalHelper

import vm/[errors, globals, opcodes, stack]
import vm/values/value

import vm/values/custom/[vbinary, vcolor, vcomplex, verror, vlogical, vquantity, vrange, vrational, vregex, vtask, vversion]

when not defined(WEB):
    import vm/values/custom/[vsocket]
    
#=======================================
# Helpers
#=======================================

when defined(WEB):
    var stdout*: string

    proc resetStdout*()=
        stdout = ""

    proc write*(buffer: var string, str: string) =
        buffer &= str

    proc write*(buffer: var string, c: char) =
        buffer &= c
    
    proc flushFile*(buffer: var string) =
        # `echo` can only print whole lines: so we print
        # whatever is complete & keep the rest (e.g. from
        # `prints`) for later
        let nl = buffer.rfind('\n')
        if nl >= 0:
            echo buffer[0 ..< nl]
            buffer = buffer[nl+1 .. ^1]

    proc flushPending*() =
        if stdout.len > 0:
            echo stdout
            stdout = ""

# repeated from Helpers/objects
# to avoid recursive imports
iterator objectKeys(vd: ValueDict): string =
    for k,v in vd:
        if v.kind != Method:
            yield k

# repeated from Helpers/objects
# to avoid recursive imports
iterator objectPairs(vd: ValueDict): (string, Value) =
    for k,v in vd:
        if v.kind != Method:
            yield (k,v)

#=======================================
# Constants
#=======================================

const
    INDENT = "    "

#=======================================
# Methods
#=======================================

proc stringify*(vk: ValueKind): string =
    result = ":" & ($(vk)).toLowerAscii()

proc valueKind*(v: Value, withBigInfo: static bool = false): string {.inline.} =
    if v.kind==Type:
        if v.tpKind==BuiltinType:
            result = stringify(v.t)
        else:
            result = ":" & v.tid#s.name
    else:
        result = stringify(v.kind)
        when withBigInfo:
            if v.kind==Integer and v.iKind==BigInteger:
                result &= " (big)"

var
    # the blocks, dictionaries & objects we are currently printing,
    # so that we can spot a value that contains itself
    Printing {.threadvar.}: seq[uint]

proc containerId(v: Value): uint {.inline.} =
    ## What identifies a value that contains others
    ## (0, for anything else)
    case v.kind:
        of Inline, Block    : cast[uint](v)
        of Dictionary       : cast[uint](v.d)
        of Object           : cast[uint](v.o)
        else                : 0'u

proc donePrinting(container: uint) {.inline.} =
    # (normally, it's the last one)
    if Printing[^1] == container: Printing.setLen(Printing.len - 1)
    else: Printing.delete(Printing.find(container))

proc `$`*(v: Value): string {.inline.}

proc addPrinted(s: var string, v: Value) =
    ## Add given value to a string,
    ## without another one in between, if possible
    if v.kind == String: s.add(v.s)
    elif v.kind == Integer and v.iKind == NormalInteger: s.addInt(v.i)
    else: s.add($(v))

template whilePrinting(v: Value, action: untyped) =
    let container = containerId(v)
    if container in Printing: return "[...]"
    Printing.add(container)
    try:
        action
    finally:
        donePrinting(container)

proc `$`*(v: Value): string {.inline.} =
    case v.kind:
        of Null         : return "null"
        of Logical      : return $(v.b)
        of Integer      : 
            if likely(v.iKind==NormalInteger): return $(v.i)
            else:
                when not defined(WEB):
                    return $(v.bi)
                else:
                    return toString(v.bi)
        of Floating     : 
            #if v.fKind==NormalFloating: 
            if v.f==Inf: return "∞"
            elif v.f==NegInf: return "-∞"
            else: return $(v.f)
            # else:
            #     when not defined(WEB): 
            #         return "BIG:" & $(v.bf)
        of Complex      : 
            return $(v.z.re) & (if v.z.im >= 0: "+" else: "") & $(v.z.im) & "i"
        of Rational     :
            return $(v.rat)
        of Version      : return $(v.version)
        of Type         : 
            return valueKind(v)
        of Char         : return $(v.c)
        of String,
           Word, 
           Literal,
           Label,
           Attribute,
           AttributeLabel        : return v.s
        of Path,
           PathLabel,
           PathLiteral   :
            result = v.p.map((x) => $(x)).join("\\")
        of Symbol,
           SymbolLiteral:
            return $(v.m)
        of Unit:
            return $(v.u)
        of Quantity:
            return $(v.q)
        of Regex:
            return $(v.rx)
        of Error:
            return $(v.err)
        of ErrorKind:
            return $(v.errKind)
        of Color        :
            return $(v.l)

        of Date     : return $(v.eobj)
        of Binary   : 
            result = $(v.n)
        of Inline,
           Block    :
            # result = "["
            # for i,child in v.a:
            #     result &= $(child) & " "
            # result &= "]"
            whilePrinting(v):
                result = newStringOfCap(8 * v.a.len + 2)
                result.add('[')
                for i, child in v.a:
                    if i > 0: result.add(' ')
                    result.addPrinted(child)
                result.add(']')

        of Module   :
            result = "<module>" & "(" & fmt("{cast[uint](v):#X}") & ")"
        of Range     : 
            result = $(v.rng)

        of Dictionary   :
            whilePrinting(v):
                result = newStringOfCap(16 * v.d.len + 2)
                result.add('[')
                for key,value in v.d:
                    if result.len > 1: result.add(' ')
                    result.add(key)
                    result.add(':')
                    result.addPrinted(value)
                result.add(']')

        of Object:
            whilePrinting(v):
                if v.magic.fetch(ToStringM):
                    mgk(@[v])
                    let res = stack.pop()
                    if res.kind == String:
                        return res.s
                    elif res.kind != Object:
                        return $(res)
                    # if `string` returned an Object, there's nothing
                    # sensible to stringify it with (it could even be
                    # `this` itself), so fall back to the default

                result = newStringOfCap(32)
                result.add('[')
                for key,value in v.o.objectPairs:
                    if result.len > 1: result.add(' ')
                    result.add(key)
                    result.add(':')
                    result.addPrinted(value)
                result.add(']')

        of Store:
            ensureStoreIsLoaded(v.sto)

            var items: seq[string]
            for key,value in v.sto.data:
                items.add(key  & ":" & $(value))

            result = "[" & items.join(" ") & "]"

        of Function     : 
            result = ""
            if v.fnKind==UserFunction:
                result &= "<function>" & $(newWordBlock(v.params))
                result &= "(" & fmt("{cast[uint](v.main):#X}") & ")"
            else:
                result &= "<function:builtin>" 

        of Method       :
            result = ""
            result &= "<method>" & $(newWordBlock(v.mparams))
            result &= "(" & fmt("{cast[uint](v.mmain):#X}") & ")"

        of Database:
            when not defined(WEB):
                if v.dbKind==SqliteDatabase: result = fmt("<database>({cast[uint](v.sqlitedb):#X})")
                elif v.dbKind==PostgresDatabase: result = fmt("<database>({cast[uint](v.pgdb):#X})")
        
        of Socket:
            when not defined(WEB):
                result = $(v.sock)

        of Bytecode:
            result = "<bytecode>" & "(" & fmt("{cast[uint](v):#X}") & ")"

        of Task:
            if v.tsk.name.len > 0:
                result = "<task:" & v.tsk.name & ">" & "(" & fmt("{cast[uint](v.tsk):#X}") & ")"
            else:
                result = "<task>" & "(" & fmt("{cast[uint](v.tsk):#X}") & ")"

        of Event:
            result = "<event>" & "(" & v.evt.name & ")"

        of Channel:
            when not defined(WEB):
                result = "<channel>" & "(" & v.chn.name & ")"

        of Pointer:
            when not defined(WEB):
                result = "<pointer>" & "(" & fmt("{cast[uint](v.pt.address):#X}") & ")"

        of Nothing: discard
        of ANY: discard

template stdoutWrite(sss: string): untyped = 
    if target.isNil: stdout.write sss
    else: target[] &= sss

proc dump*(v: Value, level: int=0, isLast: bool=false, muted: bool=false, prepend="", inline: bool=false, compact: bool=false, indexed: bool=false, target: ref string = nil) {.exportc.} =

    let container = containerId(v)
    if container != 0:
        if container in Printing:
            stdoutWrite "[...]"
            return
        Printing.add(container)

    defer:
        if container != 0: donePrinting(container)

    let typeSuffix = proc (v: Value): string =
        if compact: ""
        else: " :" & ($(v.kind)).toLowerAscii()

    proc dumpPrimitive(str: string, v: Value) =
        if not muted:   stdoutWrite fmt("{bold(greenColor)}{str}{fg(grayColor)}{typeSuffix(v)}{resetColor}")
        else:           stdoutWrite fmt("{str}{typeSuffix(v)}")

    proc dumpIdentifier(v: Value) =
        if not muted:   stdoutWrite fmt("{resetColor}{v.s}{fg(grayColor)}{typeSuffix(v)}{resetColor}")
        else:           stdoutWrite fmt("{v.s}{typeSuffix(v)}")

    proc dumpAttribute(v: Value) =
        if not muted:   stdoutWrite fmt("{resetColor}{v.s}{fg(grayColor)}{typeSuffix(v)}{resetColor}")
        else:           stdoutWrite fmt("{v.s}{typeSuffix(v)}")

    proc dumpSymbol(v: Value) =
        if not muted:   stdoutWrite fmt("{resetColor}{v.m}{fg(grayColor)}{typeSuffix(v)}{resetColor}")
        else:           stdoutWrite fmt("{v.m}{typeSuffix(v)}")

    proc dumpBinary(b: Byte) =
        if not muted:   stdoutWrite fmt("{resetColor}{fg(grayColor)}{b:02X} {resetColor}")
        else:           stdoutWrite fmt("{b:02X} ")

    proc dumpBlockStart(v: Value) =
        var tag = ""
        if not compact:
            var tp = ($(v.kind)).toLowerAscii()
            if v.kind==Object: tp = v.proto.name
            tag = " :" & tp
        if not muted:   stdoutWrite fmt("{bold(magentaColor)}[{fg(grayColor)}{tag}{resetColor}\n")
        else:           stdoutWrite fmt("[{tag}\n")

    proc dumpBlockEnd() =
        for i in 0..level-1: stdoutWrite INDENT
        if not muted:   stdoutWrite fmt("{bold(magentaColor)}]{resetColor}")
        else:           stdoutWrite fmt("]")

    proc dumpHeader(str: string) =
        if not muted: stdoutWrite fmt("{resetColor}{fg(cyanColor)}")
        let lln = "================================\n"
        for i in 0..level: stdoutWrite INDENT
        stdoutWrite lln
        for i in 0..level: stdoutWrite INDENT
        stdoutWrite " " & str & "\n"
        for i in 0..level: stdoutWrite INDENT
        stdoutWrite lln
        if not muted: stdoutWrite fmt("{resetColor}")

    if not inline:
        for i in 0..level-1: stdoutWrite INDENT

    if prepend!="":
        stdoutWrite prepend

    if compact and not indexed and v.kind in {Inline, Block, Dictionary, Object, Store}:
        let oneLine = $(v)
        if oneLine.len + level * INDENT.len <= 60:
            if not muted: stdoutWrite fmt("{bold(magentaColor)}{oneLine}{resetColor}")
            else:         stdoutWrite oneLine
            if not isLast: stdoutWrite "\n"
            return

    case v.kind:
        of Null         : dumpPrimitive("null",v)
        of Logical      : dumpPrimitive($(v.b), v)
        of Integer      : 
            if likely(v.iKind==NormalInteger): dumpPrimitive($(v.i), v)
            else: 
                when not defined(WEB):
                    dumpPrimitive($(v.bi), v)
                else:
                    dumpPrimitive(toString(v.bi), v)
        of Floating     :
            #if v.fKind==NormalFloating:
            if v.f==Inf: dumpPrimitive("∞", v)
            elif v.f==NegInf: dumpPrimitive("-∞", v)
            else: dumpPrimitive($(v.f), v)
            # else:
            #     when not defined(WEB): 
            #         dumpPrimitive($(v.bf), v)
        of Complex      : dumpPrimitive($(v.z.re) & (if v.z.im >= 0: "+" else: "") & $(v.z.im) & "i", v)
        of Rational     : dumpPrimitive($(v.rat), v)
        of Version      : dumpPrimitive($(v.version), v)
        of Type         : 
            if v.tpKind==BuiltinType:
                dumpPrimitive(($(v.t)).toLowerAscii(), v)
            else:
                dumpPrimitive(v.tid, v)
        of Char         : dumpPrimitive($(v.c), v)
        of String       : dumpPrimitive(v.s, v)
        
        of Word,
           Literal,
           Label        : dumpIdentifier(v)

        of Attribute,
           AttributeLabel    : dumpAttribute(v)

        of Path,
           PathLabel,
           PathLiteral  :
            dumpBlockStart(v)

            for i,child in v.p:
                dump(child, level+1, i==(v.p.len-1), muted=muted, compact=compact, indexed=indexed, target=target)

            if v.p.len > 0: stdoutWrite "\n"

            dumpBlockEnd()

        of Symbol, 
           SymbolLiteral: dumpSymbol(v)

        of Unit         : dumpPrimitive($(v.u), v)
        of Quantity     : dumpPrimitive($(v.q), v)

        of Error        : dumpPrimitive($(v.err), v)       
        of ErrorKind    : dumpPrimitive($(v.errKind), v)

        of Regex        : dumpPrimitive($(v.rx), v)

        of Color        : dumpPrimitive($(v.l), v)

        of Date         : 
            dumpBlockStart(v)

            let keys = toSeq(v.e.keys)

            if keys.len > 0:
                let maxLen = if compact: 0 else: (keys.map(proc (x: string):int = x.len)).max + 1

                for key,value in v.e:
                    for i in 0..level: stdoutWrite INDENT

                    if compact: stdoutWrite key & ": "
                    else:       stdoutWrite unicode.alignLeft(key & " ", maxLen) & ": "

                    dump(value, level+1, false, muted=muted, inline=true, compact=compact, indexed=indexed, target=target)

            dumpBlockEnd()

        of Binary       : 
            dumpBlockStart(v)

            for i in 0..level: stdoutWrite INDENT
            for i,child in v.n:
                dumpBinary(child)
                if (i+1) mod 20 == 0:
                    stdoutWrite "\n"
                    for i in 0..level: stdoutWrite INDENT
            
            stdoutWrite "\n"

            dumpBlockEnd()

        of Inline,
            Block        :
            dumpBlockStart(v)
            for i,child in v.a:
                var prep = ""
                if indexed:
                    if not muted: prep = fmt("{resetColor}{fg(grayColor)}[{i}]{resetColor} ")
                    else:         prep = fmt("[{i}] ")
                dump(child, level+1, i==(v.a.len-1), muted=muted, prepend=prep, compact=compact, indexed=indexed, target=target)

            if v.a.len > 0: stdoutWrite "\n"

            dumpBlockEnd()

        of Module       :
            dumpBlockStart(v)

            let keys = toSeq(v.singleton.o.keys)

            if keys.len > 0:
                let maxLen = if compact: 0 else: (keys.map(proc (x: string):int = x.len)).max + 1

                for key,value in v.singleton.o.pairs:
                    for i in 0..level: stdoutWrite INDENT

                    if compact: stdoutWrite key & ": "
                    else:       stdoutWrite unicode.alignLeft(key & " ", maxLen) & ": "

                    dump(value, level+1, false, muted=muted, inline=true, compact=compact, indexed=indexed, target=target)

            dumpBlockEnd()

        of Range        : dumpPrimitive($(v.rng), v)

        of Dictionary   : 
            dumpBlockStart(v)

            let keys = toSeq(v.d.keys)

            if keys.len > 0:
                let maxLen = if compact: 0 else: (keys.map(proc (x: string):int = x.len)).max + 1

                for key,value in v.d:
                    for i in 0..level: stdoutWrite INDENT

                    if compact: stdoutWrite key & ": "
                    else:       stdoutWrite unicode.alignLeft(key & " ", maxLen) & ": "

                    dump(value, level+1, false, muted=muted, inline=true, compact=compact, indexed=indexed, target=target)

            dumpBlockEnd()

        of Store        :
            ensureStoreIsLoaded(v.sto)

            dumpBlockStart(v)

            let keys = toSeq(v.sto.data.keys)

            if keys.len > 0:
                let maxLen = if compact: 0 else: (keys.map(proc (x: string):int = x.len)).max + 1

                for key,value in v.sto.data:
                    for i in 0..level: stdoutWrite INDENT

                    if compact: stdoutWrite key & ": "
                    else:       stdoutWrite unicode.alignLeft(key & " ", maxLen) & ": "

                    dump(value, level+1, false, muted=muted, inline=true, compact=compact, indexed=indexed, target=target)

            dumpBlockEnd()
        
        of Object   : 
            dumpBlockStart(v)

            let keys = toSeq(v.o.objectKeys)

            if keys.len > 0:
                let maxLen = if compact: 0 else: (keys.map(proc (x: string):int = x.len)).max + 1

                for key,value in v.o.objectPairs:
                    for i in 0..level: stdoutWrite INDENT

                    if compact: stdoutWrite key & ": "
                    else:       stdoutWrite unicode.alignLeft(key & " ", maxLen) & ": "

                    dump(value, level+1, false, muted=muted, inline=true, compact=compact, indexed=indexed, target=target)

            dumpBlockEnd()

        of Function     : 
            dumpBlockStart(v)

            if v.fnKind==UserFunction:
                dump(newWordBlock(v.params), level+1, false, muted=muted, compact=compact, indexed=indexed, target=target)
                dump(v.main, level+1, true, muted=muted, compact=compact, indexed=indexed, target=target)
            else:
                for i in 0..level: stdoutWrite INDENT
                stdoutWrite "(builtin)"

            stdoutWrite "\n"

            dumpBlockEnd()

        of Method       :
            dumpBlockStart(v)

            dump(newWordBlock(v.mparams), level+1, false, muted=muted, compact=compact, indexed=indexed, target=target)
            dump(v.mmain, level+1, true, muted=muted, compact=compact, indexed=indexed, target=target)

            stdoutWrite "\n"

            dumpBlockEnd()

        of Database     :
            when not defined(WEB):
                if v.dbKind==SqliteDatabase:
                    dumpPrimitive(fmt("[sqlite] {cast[uint](v.sqlitedb):#X}"), v)
                elif v.dbKind==PostgresDatabase:
                    dumpPrimitive(fmt("[postgres] {cast[uint](v.pgdb):#X}"), v)

        of Socket       :
            when not defined(WEB):
                dumpPrimitive($(v.sock), v)

        of Task         :
            let tag =
                case v.tsk.state
                    of taskPending  : "pending"
                    of taskDone     : "done"
                    of taskFailed   : "failed"
                    of taskCancelled: "cancelled"
            let nameTag = if v.tsk.name.len > 0: " " & v.tsk.name else: ""
            dumpPrimitive(fmt("[{tag}]{nameTag} {cast[uint](v.tsk):#X}"), v)

        of Event        :
            dumpPrimitive(v.evt.name, v)

        of Channel      :
            when not defined(WEB):
                dumpPrimitive(v.chn.name, v)

        of Pointer      :
            when not defined(WEB):
                dumpPrimitive(fmt("{cast[uint](v.pt.address):#X}"), v)

        of Bytecode     : 
            dumpBlockStart(v)

            var instrs: ValueArray
            var j = 0
            while j < v.trans.instructions.len:
                let op = OpCode(v.trans.instructions[j])
                instrs.add(newWord(stringify((OpCode(op)))))
                if op in {opPush, opStore, opDStore, opCall, opLoad, opCallS, opLoadS, opStorl, opAttr, opClearA, opEol, opJmpIf, opJmpIfNot, opJmpIfEq, opJmpIfNe, opJmpIfGt, opJmpIfGe, opJmpIfLt, opJmpIfLe, opGoto, opGoup}:
                    j += 1
                    instrs.add(newInteger(int(v.trans.instructions[j])))
                elif op in {opPushX, opStoreX, opDStoreX, opCallX, opLoadX, opCallSX, opLoadSX, opStorlX, opAttrX, opClearAX, opEolX, opJmpIfX, opJmpIfNotX, opJmpIfEqX, opJmpIfNeX, opJmpIfGtX, opJmpIfGeX, opJmpIfLtX, opJmpIfLeX, opGotoX, opGoupX}:
                    j += 2
                    instrs.add(newInteger(int(uint16(v.trans.instructions[j-1]) shl 8 + byte(v.trans.instructions[j]))))
                elif op == opEolY:
                    j += 4
                    instrs.add(newInteger((int(v.trans.instructions[j-3]) shl 24) or (int(v.trans.instructions[j-2]) shl 16) or (int(v.trans.instructions[j-1]) shl 8) or int(v.trans.instructions[j])))

                j += 1

            dumpHeader("DATA")

            for i,child in v.trans.constants:
                var prep: string
                if not muted:   prep=fmt("{resetColor}{bold(whiteColor)}{i}: {resetColor}")
                else:           prep=fmt("{i}: ")

                dump(child, level+1, false, muted=muted, prepend=prep, compact=compact, indexed=indexed, target=target)

            stdoutWrite "\n"

            dumpHeader("CODE")

            var i = 0
            while i < instrs.len:
                for i in 0..level: stdout.write INDENT
                let preop = instrs[i].s
                stdoutWrite preop
                i += 1
                if i < instrs.len and instrs[i].kind==Integer:
                    stdoutWrite " ".repeat(20 - preop.len)
                    while i < instrs.len and instrs[i].kind==Integer:
                        var numstr = $(instrs[i].i)
                        if preop.contains("jmp") or preop.contains("go"):
                            numstr = "@" & numstr
                        else:
                            numstr = "#" & numstr
                        if not muted: stdoutWrite fmt("{resetColor}{fg(grayColor)} {numstr}{resetColor}")
                        else: stdoutWrite numstr
                        i += 1
                stdoutWrite "\n"

            dumpBlockEnd()

        of Nothing      : discard
        of ANY          : discard

    if not isLast:
        stdoutWrite "\n"

proc dumped*(v: Value, level: int=0, isLast: bool=false, muted: bool=false, prepend=""): string = 
    var ss: ref string = new(string)
    ss[] = ""
    dump(v,target=ss)
    return ss[]

# TODO Fix pretty-printing for unwrapped blocks
#  Indentation is not working right for inner dictionaries and blocks
#  Check: `print as.pretty.code.unwrapped info.get 'get`
#  labels: values,enhancement,library

# TODO(VM/values/printable) Implement `as.code` for Object values
#  we should over a magic method for that - `asCode`? - and if it's not
#  there, either throw an error, or do sth (but what?!)
#  labels: values,enhancement,oop

func negated(s: string): string {.inline.} =
    # there is no literal for negative numbers:
    # `-5` would be parsed as the symbol `-`, followed by `5`
    if s.startsWith("-"): "neg " & s[1..^1]
    else: s

func fitsInCurlies(s: string): bool =
    # whether a string can be written as a `{..}` block and still
    # be read back intact: curly blocks get stripped & unindented,
    # and their curly brackets have to be balanced
    if s != strutils.strip(s): return false

    var depth = 0
    for c in s:
        case c:
            of '{': depth += 1
            of '}':
                depth -= 1
                if depth < 0: return false
            of '\t', '\r': return false
            else: discard
    if depth != 0: return false

    for line in splitLines(s):
        if line.len > 0 and line.isEmptyOrWhitespace: return false

    return true

func quoted(s: string): string =
    # the string as a `".."` literal, in a way that it can be
    # read back intact: between `|`s, the parser doesn't process any
    # escape sequences (other than `\"`) - so, there, we have to write
    # it as it is
    if '|' notin s: return escape(s)

    result = "\""
    var inCode = false
    for c in s:
        if c == '|': inCode = not inCode
        elif inCode and (c == '"' or c < ' ' or c == '\127'):
            # this one cannot be written as it is: so, escape everything -
            # an escaped `|` doesn't start any code
            return escape(s).replace("|", "\\x7C")
        result &= (if inCode: $c else: escape($c, "", ""))

    # (it would escape the closing quote)
    if inCode and s[^1] == '\\':
        return escape(s).replace("|", "\\x7C")
    result &= "\""

var
    # the blocks, dictionaries & objects we are currently generating code for,
    # so that we can spot a value that contains itself
    Codifying {.threadvar.}: seq[uint]

proc codify*(v: Value, pretty = false, unwrapped = false, level: int=0, isLast: bool=true, isKeyVal: bool=false, safeStrings: bool = false): string {.inline.} =
    result = ""

    # when unwrapping, the top-level block loses its brackets
    # and its contents take its place, at the very same level
    let unwrap = pretty and unwrapped and level==0
    let childLevel = if unwrap: level else: level+1

    # empty blocks & dictionaries stay in one line
    let isEmpty = (v.kind in {Inline, Block} and v.a.len==0) or (v.kind==Dictionary and v.d.len==0)
    let multiline = pretty and not unwrap and not isEmpty

    let container = containerId(v)

    if container != 0:
        if container in Codifying:
            Codifying.setLen(0)
            Error_CircularReference()
        Codifying.add(container)

    defer:
        if container != 0 and Codifying.len > 0:
            discard Codifying.pop()

    if pretty:
        if isKeyVal:
            result &= " "
        else:
            for i in 0..level-1: result &= INDENT

    case v.kind:
        of Null         : result &= "null"
        of Logical      : result &= $(v.b)
        of Integer      :
            if likely(v.iKind==NormalInteger): result &= negated($(v.i))
            else: 
                when not defined(WEB):
                    result &= negated($(v.bi))
                else:
                    result &= negated(toString(v.bi))
        of Floating     :
            if v.f==Inf: result &= "infinite"
            elif v.f==NegInf: result &= "neg infinite"
            else: result &= negated($(v.f))
        of Complex      : 
            if v.z.re < 0 and v.z.im < 0:
                result &= fmt("to :complex @[neg {v.z.re * -1} neg {v.z.im * -1}]")
            elif v.z.re < 0:
                result &= fmt("to :complex @[neg {v.z.re * -1} {v.z.im}]")
            elif v.z.im < 0:
                result &= fmt("to :complex @[{v.z.re} neg {v.z.im * -1}]")
            else:
                result &= fmt("to :complex [{v.z.re} {v.z.im}]")
        of Rational     :
            # under `safeStrings`, the result has to be read back
            # as a single value, so we use the literal form
            # (there is no literal for negative rationals, but
            # then they can never be parsed as one either)
            if safeStrings and not v.rat.isNegative:
                result &= codify(v.rat, asLiteral=true)
            else:
                result &= codify(v.rat) 
        of Version      : result &= fmt("{v.major}.{v.minor}.{v.patch}{v.prerelease}{v.extra}")
        of Type         : 
            if v.tpKind==BuiltinType:
                result &= ":" & ($v.t).toLowerAscii()
            else:
                result &= ":" & v.tid
        of Char         : 
            result &= "'"
            case $(v.c):
                of "'"  : result &= "\\'"
                of "\\" : result &= "\\\\"
                of "\n" : result &= "\\n"
                of "\r" : result &= "\\r"
                of "\t" : result &= "\\t"
                else    : result &= $(v.c)
            result &= "'"
        of String       : 
            if safeStrings and not (v.s.contains("»»") or v.s.endsWith("»") or v.s.contains({'\n', '\r'})):
                result &= "««" & v.s & "»»"
            elif safeStrings:
                # it would close the safe string too early, or -
                # since safe strings read newlines as the platform's
                # line ending - it wouldn't be read back as it was
                result &= quoted(v.s)
            else:
                if (countLines(v.s)>1 or v.s.contains("\"")) and fitsInCurlies(v.s):
                    var splitl = join(toSeq(splitLines(v.s)),"\n" & repeat(INDENT,level+1))
                    result &= "{\n" & repeat(INDENT,level+1) & splitl & "\n" & repeat(INDENT,level) & "}"
                else:
                    # TODO(Values/printable) `codify` could work better for String values
                    #  right now, it also escape Unicode values and that may not be what we need
                    #  on the other hand, perhaps it shouldn't even be used for that type of things(?)
                    #  labels: vm,values,open discussion
                    result &= quoted(v.s)
        of Word         : result &= v.s
        of Literal      : result &= "'" & v.s
        of Label        : 
            # e.g. `"content length": 1`
            if safeStrings and not isIdentifier(v.s):
                result &= quoted(v.s) & ":"
            else:
                result &= v.s & ":"
        of Attribute         : result &= "." & v.s
        of AttributeLabel    : result &= "." & v.s & ":"
        of Path,
           PathLabel,
           PathLiteral  :
            if v.kind==PathLiteral:
                result &= "'"
            result &= v.p.map(proc (x: Value): string =
                case x.kind:
                    of Word, Literal            : x.s
                    of Integer, Floating, Block,
                       Inline                   : codify(x, safeStrings=safeStrings)
                    # anything else can only be read back as a computed field
                    else                        : "[" & codify(x, safeStrings=safeStrings) & "]"
            ).join("\\")
            if v.kind==PathLabel:
                result &= ":"
        of Symbol       :  result &= $(v.m)
        of SymbolLiteral: result &= "'" & $(v.m)
        of Unit         : result &= "`" & codify(v.u)
        of Quantity     : result &= negated(codify(v.q))
        of Binary       : result &= "to :binary [" & v.n.map((b) => $(b)).join(" ") & "]"
        of ErrorKind    :
            # e.g. "Runtime Error" => `runtimeError`
            let words = strutils.splitWhitespace($(v.errKind))
            result &= words[0].toLowerAscii() & words[1..^1].join("")
        of Regex        : result &= "{/" & $(v.rx) & "/}"
        of Color        : result &= $(v.l)
        of Date         : result &= fmt("to :date \"{v.eobj}\"")

        of Range        : result &= codify(v.rng)

        of Inline, Block:
            if not unwrap:
                if v.kind==Inline: result &= "("
                else: result &= "["

            if multiline:
                result &= "\n"
            
            var parts: seq[string]
            var afterLabel = false
            for i,child in v.a:
                # labels stay in the same line with their value
                let isLabel = child.kind in {Label, PathLabel, AttributeLabel} and i != v.a.len-1
                parts.add(codify(child,pretty,false,childLevel, isLabel or i==(v.a.len-1), isKeyVal=afterLabel, safeStrings=safeStrings))
                afterLabel = isLabel

            # when prettifying, every item already comes with its own indentation
            result &= parts.join(if pretty: "" else: " ")

            if multiline:
                result &= "\n"
                for i in 0..level-1: result &= INDENT

            if not unwrap:
                if v.kind==Inline: result &= ")"
                else: result &= "]"

        of Dictionary:
            if not unwrap:
                result &= "#["

            if multiline:
                result &= "\n"

            let keys = toSeq(v.d.keys)

            if keys.len > 0:

                var idx = 0
                for k,v in pairs(v.d):
                    # under `safeStrings`, quote keys so dicts with non-identifier
                    # keys (e.g. `content-length`) can round-trip through the parser
                    let keyStr =
                        if safeStrings:         quoted(k)
                        elif isIdentifier(k):   k
                        else:                   quoted(k)
                    if pretty:
                        for i in 0..childLevel-1: result &= INDENT
                        result &= keyStr & ":"
                    else:
                        if idx > 0: result &= " "
                        result &= keyStr & ": "

                    idx += 1
                    result &= codify(v,pretty,false,childLevel, unwrap and idx==keys.len, isKeyVal=true, safeStrings=safeStrings) 

            if multiline:
                for i in 0..level-1: result &= INDENT
            
            if not unwrap:
                result &= "]"

        of Object:
            let fields = newOrderedTable[string,Value]()
            for key,value in v.o.objectPairs:
                fields[key] = value

            result &= "to :" & v.proto.name
            if not pretty:
                result &= " "
            result &= codify(newDictionary(fields),pretty,false,level, true, isKeyVal=true, safeStrings=safeStrings)

        of Function:
            if v.fnKind==UserFunction:
                result &= "function "
                result &= codify(newWordBlock(v.params), safeStrings=safeStrings)
                if v.inline:
                    result &= ".inline"
                if v.memoize:
                    result &= ".memoize"
                if not v.imports.isNil:
                    result &= ".import:"
                    result &= codify(newWordBlock(toSeq(keys(v.imports.d))), safeStrings=safeStrings)
                if not v.exports.isNil:
                    result &= ".export:"
                    result &= codify(newWordBlock(v.exports.a.map((w)=>w.s)), safeStrings=safeStrings)
                if not pretty:
                    result &= " "
                result &= codify(v.main,pretty,false,level, true, isKeyVal=true, safeStrings=safeStrings)
            else:
                for sym,val in pairs(Syms):
                    if val==v:
                        result &= "var'" & sym
                        break

        of Method:
            result &= "method "
            # `this` is injected automatically, when the method gets created
            result &= codify(newWordBlock(v.mparams.filter((prm) => prm != "this")), safeStrings=safeStrings)
            if not v.mimports.isNil:
                result &= ".import:"
                result &= codify(newWordBlock(toSeq(keys(v.mimports.d))), safeStrings=safeStrings)
            if not v.mexports.isNil:
                result &= ".export:"
                result &= codify(newWordBlock(v.mexports.a.map((w)=>w.s)), safeStrings=safeStrings)

            if not pretty:
                result &= " "
            result &= codify(v.mmain,pretty,false,level, true, isKeyVal=true, safeStrings=safeStrings)

        else:
            result &= ""
    
    if pretty:
        if not isLast:
            result &= "\n"
