#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/exec.nim
#=======================================================

## This module contains the main loop for the VM.
## 
## Here:
## - we take a Translation object
## - go through each and every one of the bytecode
##   instructions and execute them, one by one
## 
## The main entry point is ``execBlock``.

# TODO(VM/exec) General cleanup needed
#  labels: vm, execution, enhancement, cleanup

#=======================================
# Libraries
#=======================================

import algorithm, hashes, macros
import strutils, sugar, tables

import vm/[
    bytecode, 
    errors, 
    eval, 
    globals, 
    parse, 
    profiler, 
    stack, 
    values/value
]

when not defined(WEB):
    import vm/[faults, runtime]

import vm/values/custom/[vbinary]

import vm/values/comparison
import vm/values/operators

#=======================================
# Types
#=======================================

type
    MemoizerKey = (Hash, Hash)
    MemoizerTable = Table[MemoizerKey, Value]

#=======================================
# Variables
#=======================================

var
    Memoizer: MemoizerTable = initTable[MemoizerKey,Value]()

#=======================================
# Forward Declarations
#=======================================

proc execFunction*(fun: Value, fid: Hash)
proc execFunctionInline*(fun: Value, fid: Hash)
proc execMethod*(meth: Value)

proc ExecLoop*(cnst: ValueArray, it: VBinary)

#=======================================
# Helpers
#=======================================

proc argValue(v: Value): Value {.inline.} =
    ## Constant blocks are passed to functions by (shallow) copy:
    ## the function may modify its argument, but never the constant
    ## itself - whose translation may already be cached on it
    if unlikely(v.readonly) and v.kind in {Block, Inline}:
        result = if v.kind == Block: newBlock(v.a, v.data) else: newInline(v.a)
        result.dynamic = v.dynamic
    else:
        result = v

template setParams(names: seq[string], ids: untyped): untyped =
    ## Pop the arguments and set them, one by one, by symbol id:
    ## the ids get resolved once, the first time we're called
    if unlikely(ids.len != names.len):
        ids = symIds(names)
    let paramIds {.cursor.} = ids
    for paramId in paramIds:
        SetSymById(paramId, argValue(stack.pop()))

template setInlineParams(names: seq[string], ids: untyped): untyped =
    ## Same as `setParams`, for inline functions (no frame of their own):
    ## what they replace is kept aside (see: `shadowParam`)
    if unlikely(ids.len != names.len):
        ids = symIds(names)
    inc ScopeSerial
    let paramIds {.cursor.} = ids
    for paramId in paramIds:
        let prev = Syms.getById(paramId)
        SetSymById(paramId, argValue(stack.pop()))
        shadowParam(paramId, prev)

template pushByIndex(idx: int):untyped =
    stack.push(cnst[idx])

proc storeByIndex(cnst: ValueArray, idx: int, doPop: static bool = true) {.inline.}=
    hookProcProfiler("exec/storeByIndex"):
        if unlikely(SP < 1):
            Error_NotEnoughArguments(cnst[idx].s & ":", 1)

        var stackTop {.cursor.} = stack.peek(0)

        when not doPop:
            # what's left on the stack must be the very value
            # we store - and not the (readonly) original
            if stackTop.readonly:
                Stack[SP-1] = copyValue(stackTop)
                stackTop = Stack[SP-1]

        SetSymById(symIdOf(cnst[idx]), stackTop, safe=true)
        when doPop:
            stack.popN(1)

proc dStoreByIndex(cnst: ValueArray, idx: int, doPop: static bool = true) {.inline.}=
    hookProcProfiler("exec/storeByIndex"):
        if unlikely(SP < 1):
            Error_NotEnoughArguments(cnst[idx].s & ":", 1)

        var stackTop {.cursor.} = stack.peek(0)

        SetDictSym(cnst[idx].s, stackTop, safe=true)
        when doPop:
            stack.popN(1)

template loadByIndex(idx: int):untyped =
    hookProcProfiler("exec/loadByIndex"):
        stack.push(FetchSymById(cnst[idx]))

template checkRecursion() =
    ## A runaway recursion is an error (that can be caught),
    ## not a crash - in a fiber too
    when not defined(WEB):
        if unlikely(stackExhausted()): Error_StackOverflow()

proc callFunction*(f: Value, fnName: string, args: ValueArray) =
    ## Take a Function value, whether a user or a built-in one, 
    ## and execute it with given arguments
    if f.fnKind==UserFunction:
        hookProcProfiler("exec/callFunction:user"):
            var safeToProceed = true
            for arg in args.reversed:
                push arg
                if arg.kind == Function:
                    safeToProceed = false

            if unlikely(SP < f.arity):
                Error_NotEnoughArguments(fnName, f.arity)

            let fid = if f.memoize: hash(fnName) else: 0

            if f.inline:
                if safeToProceed: execFunctionInline(f, fid)
                else: execFunction(f, fid)
            else: execFunction(f, fid)
    else:
        f.action()()

template callFunction*(f: Value, fnName: string = "<closure>"):untyped =
    ## Take a Function value, whether a user or a built-in one, 
    ## and execute it
    if f.fnKind==UserFunction:
        hookProcProfiler("exec/callFunction:user"):
            if unlikely(SP < f.arity):
                Error_NotEnoughArguments(fnName, f.arity)

            let fid = if f.memoize: hash(fnName) else: 0

            if f.inline:
                var safeToProceed = true
                for i in 0..f.params.high:
                    if stack.peek(i).kind==Function:
                        safeToProceed = false
                        break
                if safeToProceed: execFunctionInline(f, fid)
                else: execFunction(f, fid)
            else: execFunction(f, fid)
    else:
        f.action()()

proc callMethod*(f: Value, methName: string, args: ValueArray) =
    ## Take a Method value,
    ## and execute it with given arguments
    hookProcProfiler("exec/callMethod"):
        for arg in args.reversed:
            push arg
        if unlikely(SP < f.marity):
            Error_NotEnoughArguments(methName, f.marity)

        execMethod(f)

template callMethod*(f: Value, methName: string = "<closure>"):untyped =
    ## Take a Method value, 
    ## and execute it
    hookProcProfiler("exec/callMethod"):
        if unlikely(SP < f.marity):
            Error_NotEnoughArguments(methName, f.marity)

        execMethod(f)

template callByIndex(idx: int):untyped =
    hookProcProfiler("exec/callByIndex"):
        let fun = FetchSymById(cnst[idx])
        callFunction(fun, cnst[idx].s)

template fetchAttributeByIndex(idx: int):untyped =
    stack.pushAttr(cnst[idx].s, stack.pop())

template performConditionalJump(symb: untyped, short: static bool=false): untyped {.dirty.} =
    # (dirty: `i` is the caller's instruction index)
    when short:
        let x = stack.pop()
        let y = stack.pop()
        i += 1
        if `symb`(x,y):
            i += int(it[i])
    else:
        let x = stack.pop()
        let y = stack.pop()
        i += 2
        if `symb`(x,y):
            i += int(uint16(it[i-1]) shl 8 + byte(it[i]))

#---------------------------------------

template getMemoized(fid: Hash, v: Value): Value =
    Memoizer.getOrDefault((fid, value.hash(v)), nil)

template setMemoized(fid: Hash, v: Value, res: Value) =
    Memoizer[(fid, value.hash(v))] = res

template memoizeResult(fid: Hash, v: Value, stop: int) =
    ## Remember the result of a call that went fine
    ## (if there's one: it may have returned nothing)
    if SP > stop:
        setMemoized(fid, v, stack.peek(0))

template callInternal*(fname: string, getValue: bool, args: varargs[Value]): untyped =
    ## Call function by name, directly and - 
    ## optionally - return the result
    let fun = GetSym(fname)
    for v in args.reversed:
        push(v)

    callFunction(fun)

    when getValue:
        stack.pop()

# TODO(VM/exec) Leakless blocks not working properly with pre-defined functions
#  Let's say we have a pre-defined function (e.g. `arg`) and this symbol is used
#  as an iterator variable - which is precisely where leakless blocks come into play -
#  this creates a total mess, since their arities are not properly handled.
#  e.g.
#  ```
#  for arr 'arg [ 
#      ; do sth
#  ]
#  ```
#  Also see: https://github.com/arturo-lang/arturo/blob/master/examples/rosetta/call%20a%20function.art
#  and https://github.com/arturo-lang/arturo/blob/master/examples/rosetta/variadic%20function.art
#  labels: bug, critical, library, vm, execution

template leaklessId*(keys: seq[int32] | seq[string] | ValueArray, i: int): int32 =
    when keys is seq[int32]: keys[i]
    elif keys is ValueArray: symIdOf(keys[i])
    else: symId(keys[i])

template prepareLeakless*(protected: seq[int32] | seq[string] | ValueArray): untyped =
    ## Prepare for leak-less block execution

    let toRestoreKeys {.inject, cursor.} = protected
    var toRestoreOne {.inject.}: Value = nil
    var toRestoreId {.inject.}: int32
    var toRestoreStamp {.inject.}: uint64
    var toRestore {.inject.}: seq[Value]
    var toRestoreStamps {.inject.}: seq[uint64]
    when protected isnot seq[int32]:
        var toRestoreIds {.inject.}: seq[int32]

    # the symbol ids are resolved just once, right here
    if toRestoreKeys.len == 1:
        toRestoreId = leaklessId(toRestoreKeys, 0)
        toRestoreOne = Syms.getById(toRestoreId)
        toRestoreStamp = stampHere(toRestoreId)
    else:
        toRestore = newSeq[Value](toRestoreKeys.len)
        toRestoreStamps = newSeq[uint64](toRestoreKeys.len)
        when protected is seq[int32]:
            for li in 0 ..< toRestoreKeys.len:
                toRestore[li] = Syms.getById(toRestoreKeys[li])
                toRestoreStamps[li] = stampHere(toRestoreKeys[li])
        else:
            toRestoreIds = newSeq[int32](toRestoreKeys.len)
            for li in 0 ..< toRestoreKeys.len:
                toRestoreIds[li] = leaklessId(toRestoreKeys, li)
                toRestore[li] = Syms.getById(toRestoreIds[li])
                toRestoreStamps[li] = stampHere(toRestoreIds[li])

template finalizeLeakless*(): untyped =
    ## Finalize leak-less block execution

    if toRestoreKeys.len == 1:
        ScopeStamps[toRestoreId] = toRestoreStamp
        if toRestoreOne.isNil: Syms.delById(toRestoreId)
        else: Syms.setById(toRestoreId, move toRestoreOne)
    else:
        for li in 0 ..< toRestore.len:
            let restoreId =
                when toRestoreKeys is seq[int32]: toRestoreKeys[li]
                else: toRestoreIds[li]
            ScopeStamps[restoreId] = toRestoreStamps[li]
            if toRestore[li].isNil: Syms.delById(restoreId)
            else: Syms.setById(restoreId, move toRestore[li])

template prepareLeaklessOne*(protected: int32 | string | Value): untyped =
    ## Prepare for leak-less block execution
    ## with a single protected argument

    let toRestoreId {.inject.}: int32 =
        when protected is int32: protected
        elif protected is Value: symIdOf(protected)
        else: symId(protected)

    var toRestoreVal {.inject.} = Syms.getById(toRestoreId)
    let toRestoreStamp {.inject.} = stampHere(toRestoreId)

template finalizeLeaklessOne*(): untyped =
    ## Finalize leak-less block execution
    ## with a single protected argument

    ScopeStamps[toRestoreId] = toRestoreStamp
    if toRestoreVal.isNil:
        Syms.delById(toRestoreId)
    else:
        Syms.setById(toRestoreId, move toRestoreVal)

# TODO(VM/exec) Should also catch any *CatchableError* in `handleBranching`?
#  labels: vm, execution, error handling
template handleBranching*(tryDoing, finalize: untyped): untyped =
    ## Wrapper for code that may throw *Break* or *Continue* signals, 
    ## or other errors that are to be caught
    let callerLine = CurrentLine
    try:
        tryDoing
    except BreakTriggered:
        CurrentLine = callerLine
        return
    except ContinueTriggered:
        CurrentLine = callerLine
    except Defect as e:
        raise e 
    finally:
        finalize

#=======================================
# Methods
#=======================================

proc runSwitching*(trans: Translation) {.noinline.} =
    ## Run given bytecode, from module code to not
    ## (or the other way round)
    let wasClosed = ClosedCode
    ClosedCode = trans.closed
    try:
        ExecLoop(trans.constants, trans.instructions)
    finally:
        ClosedCode = wasClosed

template runTranslation(trans: Translation) =
    ## Run given bytecode, as module code or not
    ## (whatever it is, depending on where it came from)
    if likely(trans.closed == ClosedCode):
        ExecLoop(trans.constants, trans.instructions)
    else:
        runSwitching(trans)

template execUnscoped*(input: Translation or Value) =
    ## Execute given bytecode without scoping
    ## 
    ## This means:
    ## - Symbols declared inside will be available 
    ##   in the outer scope
    ## - Symbols re-assigned inside will overwrite 
    ##   the value in the outer scope (if it exists)
    
    when input is Translation:
        runTranslation(input)
    else:
        let preevaled = evalOrGet(input)
        runTranslation(preevaled)

template execInternal*(path: string) =
    ## Execute internal script using given path
    
    let preevaled = doEval(
        doParse(
            static readFile(
                normalizedPath(
                    parentDir(currentSourcePath()) & "/../library/internal/" & path & ".art"
                )
            ),
            isFile = false
        )
    )

    ExecLoop(preevaled.constants, preevaled.instructions)

proc execDictionary*(blk: Value): ValueDict =
    ## Execute given Block value and return 
    ## a Dictionary
    
    DictSyms.add(initOrderedTable[string,Value]())

    let preevaled = doEval(blk, isDictionary=true)

    ExecLoop(preevaled.constants, preevaled.instructions)

    result = DictSyms.pop()

proc execScopedModule*(blk: Value, exporting: seq[string] = @[]): ValueDict =
    let olderSyms: SymSlots = Syms

    let exportAll = exporting.len == 0
    let preevaled = doEval(blk)

    ExecLoop(preevaled.constants, preevaled.instructions)

    result = 
        collect(initOrderedTable()):
            for i,d in Syms.pairs:
                let hasK = olderSyms.hasKey(i)
                if (exportAll or exporting.contains(i) or i.startsWith("__module")) and ((hasK and olderSyms[i] != d) or not hasK):
                    {i: d}

    Syms = olderSyms

    for i,d in result.pairs:
        if i.startsWith("__module"):
            putSym(i, d)
            result.del(i)

when not defined(WEB):
    proc pushDefinitionFrame(fun: Value): bool {.inline.} =
        ## Run function in the frame of the file it was defined in,
        ## unless that's where we already are. (Those from the entry
        ## script have no path: their file is that of the entry frame)
        if (let fpath = fun.info.path; not fpath.isNil()):
            if currentFrame().path == fpath[]:
                return false
            pushFrame(fpath[], fromFile=true)
            return true
        if FSP > 1 and currentFrame().path != entryFrame().path:
            pushFrame(entryFrame())
            return true
        return false

template enterCode(main: Value) {.dirty.} =
    ## Entering a function/method body - in the frame
    ## just pushed: if it's module code, it's that frame
    ## its symbols are looked up from (see: `unshadowed`)
    let wasClosed = ClosedCode
    let wasScope = ClosedScope
    ClosedCode = main.closed
    if ClosedCode:
        ClosedScope = ScopeStack[^1].serial

template leaveCode() {.dirty.} =
    ClosedCode = wasClosed
    ClosedScope = wasScope

proc execFunction*(fun: Value, fid: Hash) =
    ## Execute given Function value with scoping
    ## 
    ## This means:
    ## - All symbols declared inside will NOT be 
    ##   available in the outer scope
    ## - Symbols re-assigned inside will NOT 
    ##   overwrite the value in the outer scope
    ## - Symbols declared in `.exports` will not 
    ##   abide by this rule
    checkRecursion()

    var memoizedParams: Value = nil

    let argsL = len(fun.params)

    if fun.memoize:
        memoizedParams = newBlock()

        var i=0
        while i < argsL:
            memoizedParams.a.add(stack.peek(i))
            inc i

        # this specific call result has already been memoized
        # so we can just return it
        if (let memd = getMemoized(fid, memoizedParams); not memd.isNil):
            popN argsL
            push memd
            return

    let resultAt = SP - argsL

    when not defined(WEB):
        let framed = pushDefinitionFrame(fun)

    let callerLine = CurrentLine

    pushScopeFrame()
    enterCode(fun.main)

    if not fun.imports.isNil:
        for k,v in pairs(fun.imports.d):
            SetSym(k, v)

    setParams(fun.params, fun.paramIds)

    try:
        if not fun.bcode.isNil:
            ExecLoop(fun.bcode().trans.constants, fun.bcode().trans.instructions)
        else:
            let (trans, storable) = doEvalAndCheckSafety(fun.main, isFunctionBlock=true, params=fun.params)
            if storable:
                fun.bcode = newBytecode(trans)
            ExecLoop(trans.constants, trans.instructions)

    except ReturnTriggered:
        CurrentLine = callerLine

    finally:
        when not defined(WEB):
            if framed:
                discardFrame()

        leaveCode()

        var frame = popScopeFrame()
        restoreScopeFrame(frame, fun.exports)
        releaseScopeFrame(frame)

    # (only if it didn't fail)
    if fun.memoize:
        memoizeResult(fid, memoizedParams, resultAt)

proc execFunctionInline*(fun: Value, fid: Hash) =
    ## Execute given Function value without scoping
    ## 
    ## This means:
    ## - No symbols are expected to be declared inside
    ## - Symbols re-assigned inside will NOT 
    ##   overwrite the value in the outer scope
    ## - Symbols declared in `.exports` will not 
    ##   abide by this rule
    checkRecursion()

    var memoizedParams: Value = nil
 
    let argsL = len(fun.params)

    if fun.memoize:
        memoizedParams = newBlock()

        var i=0
        while i < argsL:
            memoizedParams.a.add(stack.peek(i))
            inc i

        # this specific call result has already been memoized
        # so we can just return it
        if (let memd = getMemoized(fid, memoizedParams); not memd.isNil):
            popN argsL
            push memd
            return

    let resultAt = SP - argsL

    when not defined(WEB):
        let framed = pushDefinitionFrame(fun)

    let callerLine = CurrentLine

    if unlikely(fun.paramIds.len != argsL):
        fun.paramIds = symIds(fun.params)

    let shadowsAt = InlineShadows.len

    let wasClosed = ClosedCode
    ClosedCode = false

    setInlineParams(fun.params, fun.paramIds)

    try:
        if not fun.bcode.isNil:
            ExecLoop(fun.bcode().trans.constants, fun.bcode().trans.instructions)
        else:
            let (trans, storable) = doEvalAndCheckSafety(fun.main, isFunctionBlock=true, params=fun.params)
            if storable:
                fun.bcode = newBytecode(trans)
            ExecLoop(trans.constants, trans.instructions)

    except ReturnTriggered:
        CurrentLine = callerLine

    finally:
        when not defined(WEB):
            if framed:
                discardFrame()

        ClosedCode = wasClosed
        unshadowParams(shadowsAt)

    # (only if it didn't fail)
    if fun.memoize:
        memoizeResult(fid, memoizedParams, resultAt)

proc execMethod*(meth: Value) =
    ## Execute given Method value with scoping
    ## 
    ## This means:
    ## - All symbols declared inside will NOT be 
    ##   available in the outer scope
    ## - Symbols re-assigned inside will NOT 
    ##   overwrite the value in the outer scope
    checkRecursion()

    when not defined(WEB):
        let framed = pushDefinitionFrame(meth)

    let callerLine = CurrentLine

    pushScopeFrame()
    enterCode(meth.mmain)

    setParams(meth.mparams, meth.mparamIds)

    try:
        if not meth.mbcode.isNil:
            ExecLoop(meth.mbcode().trans.constants, meth.mbcode().trans.instructions)
        else:
            let (trans, storable) = doEvalAndCheckSafety(meth.mmain, isFunctionBlock=true, params=meth.mparams)
            if storable:
                meth.mbcode = newBytecode(trans)
            ExecLoop(trans.constants, trans.instructions)

    except ReturnTriggered:
        CurrentLine = callerLine

    finally:
        leaveCode()

        var frame = popScopeFrame()
        restoreScopeFrame(frame)
        releaseScopeFrame(frame)

        when not defined(WEB):
            if framed:
                discardFrame()

proc ExecLoop*(cnst: ValueArray, it: VBinary) =
    ## The main execution loop.
    ## 
    ## It takes an array of constants, our data (``cnst``)
    ## and array of bytes, our instructions/bytecode (``it``),
    ## goes through them and executes them one-by-one
    ## 
    ## **Hint:** Not to be called directly! Better use one 
    ## of the helpers above!

    var
        i   {.register.}: int = 0
        op  {.register.}: OpCode

    let callerLine = CurrentLine

    if unlikely(Interrupted): Error_Interrupted()
    # a loop filling up the stack is a regular error
    # (not a crash)
    if unlikely(stackAlmostFull()): stackFull()
    when not defined(WEB):
        # in the REPL, a runaway recursion
        # shouldn't kill the whole session
        if unlikely(IsRepl):
            if stackExhausted(): Error_StackOverflow()

    while true:
        {.computedGoTo.}

        op = OpCode(it[i])

        #echo "Executing: " & (stringify(op)) & " at " & $(i)# & " with next: " & $(it[i+1])

        hookOpProfiler($(op)):

            case op:
                # [0x00-0x1F]
                # push constants 
                of opConstI1M           : stack.push(I1M)
                of opConstI0            : stack.push(I0)
                of opConstI1            : stack.push(I1)
                of opConstI2            : stack.push(I2)
                of opConstI3            : stack.push(I3)
                of opConstI4            : stack.push(I4)
                of opConstI5            : stack.push(I5)
                of opConstI6            : stack.push(I6)
                of opConstI7            : stack.push(I7)
                of opConstI8            : stack.push(I8)
                of opConstI9            : stack.push(I9)
                of opConstI10           : stack.push(I10)
                of opConstI11           : stack.push(I11)
                of opConstI12           : stack.push(I12)
                of opConstI13           : stack.push(I13)
                of opConstI14           : stack.push(I14)
                of opConstI15           : stack.push(I15)

                of opConstF1M           : stack.push(F1M)
                of opConstF0            : stack.push(F0)
                of opConstF1            : stack.push(F1)
                of opConstF2            : stack.push(F2)

                of opConstBT            : stack.push(VTRUE)
                of opConstBF            : stack.push(VFALSE)
                of opConstBM            : stack.push(VMAYBE)

                of opConstS             : stack.push(VEMPTYSTR)
                of opConstA             : stack.push(VEMPTYARR)
                of opConstD             : stack.push(VEMPTYDICT)

                of opConstN             : stack.push(VNULL)

                of opDStore             : i += 1; dStoreByIndex(cnst, int(it[i]))
                of opDStoreX            : i += 2; dStoreByIndex(cnst, int(uint16(it[i-1]) shl 8 + byte(it[i]))) 

                of RSRV1                : discard
                of RSRV2                : discard

                # [0x20-0x2F]
                # push values
                of opPush0              : pushByIndex(0)
                of opPush1              : pushByIndex(1)
                of opPush2              : pushByIndex(2)
                of opPush3              : pushByIndex(3)
                of opPush4              : pushByIndex(4)
                of opPush5              : pushByIndex(5)
                of opPush6              : pushByIndex(6)
                of opPush7              : pushByIndex(7)
                of opPush8              : pushByIndex(8)
                of opPush9              : pushByIndex(9)
                of opPush10             : pushByIndex(10)
                of opPush11             : pushByIndex(11)
                of opPush12             : pushByIndex(12)
                of opPush13             : pushByIndex(13)
                #of opPush0..opPush13    : pushByIndex(int(op)-int(opPush0))
                of opPush               : i += 1; pushByIndex(int(it[i]))
                of opPushX              : i += 2; pushByIndex(int(uint16(it[i-1]) shl 8 + byte(it[i]))) 

                # [0x30-0x3F]
                # store variables (from <- stack)
                of opStore0             : storeByIndex(cnst, 0)
                of opStore1             : storeByIndex(cnst, 1)
                of opStore2             : storeByIndex(cnst, 2)
                of opStore3             : storeByIndex(cnst, 3)
                of opStore4             : storeByIndex(cnst, 4)
                of opStore5             : storeByIndex(cnst, 5)
                of opStore6             : storeByIndex(cnst, 6)
                of opStore7             : storeByIndex(cnst, 7)
                of opStore8             : storeByIndex(cnst, 8)
                of opStore9             : storeByIndex(cnst, 9)
                of opStore10            : storeByIndex(cnst, 10)
                of opStore11            : storeByIndex(cnst, 11)
                of opStore12            : storeByIndex(cnst, 12)
                of opStore13            : storeByIndex(cnst, 13)
                of opStore              : i += 1; storeByIndex(cnst, int(it[i]))   
                of opStoreX             : i += 2; storeByIndex(cnst, int(uint16(it[i-1]) shl 8 + byte(it[i])))              

                # [0x40-0x4F]
                # load variables (to -> stack)
                of opLoad0              : loadByIndex(0)
                of opLoad1              : loadByIndex(1)
                of opLoad2              : loadByIndex(2)
                of opLoad3              : loadByIndex(3)
                of opLoad4              : loadByIndex(4)
                of opLoad5              : loadByIndex(5)
                of opLoad6              : loadByIndex(6)
                of opLoad7              : loadByIndex(7)
                of opLoad8              : loadByIndex(8)
                of opLoad9              : loadByIndex(9)
                of opLoad10             : loadByIndex(10)
                of opLoad11             : loadByIndex(11)
                of opLoad12             : loadByIndex(12)
                of opLoad13             : loadByIndex(13)
                of opLoad               : i += 1; loadByIndex(int(it[i]))
                of opLoadX              : i += 2; loadByIndex(int(uint16(it[i-1]) shl 8 + byte(it[i]))) 

                # [0x50-0x5F]
                # store-load variables (from <- stack, without popping)
                of opStorl0             : storeByIndex(cnst, 0, doPop=false)
                of opStorl1             : storeByIndex(cnst, 1, doPop=false)
                of opStorl2             : storeByIndex(cnst, 2, doPop=false)
                of opStorl3             : storeByIndex(cnst, 3, doPop=false)
                of opStorl4             : storeByIndex(cnst, 4, doPop=false)
                of opStorl5             : storeByIndex(cnst, 5, doPop=false)
                of opStorl6             : storeByIndex(cnst, 6, doPop=false)
                of opStorl7             : storeByIndex(cnst, 7, doPop=false)
                of opStorl8             : storeByIndex(cnst, 8, doPop=false)
                of opStorl9             : storeByIndex(cnst, 9, doPop=false)
                of opStorl10            : storeByIndex(cnst, 10, doPop=false)
                of opStorl11            : storeByIndex(cnst, 11, doPop=false)
                of opStorl12            : storeByIndex(cnst, 12, doPop=false)
                of opStorl13            : storeByIndex(cnst, 13, doPop=false)
                of opStorl              : i += 1; storeByIndex(cnst, int(it[i]), doPop=false)   
                of opStorlX             : i += 2; storeByIndex(cnst, int(uint16(it[i-1]) shl 8 + byte(it[i])), doPop=false)              

                # [0x60-0x6F]
                # function calls
                of opCall0              : callByIndex(0)  
                of opCall1              : callByIndex(1)
                of opCall2              : callByIndex(2)
                of opCall3              : callByIndex(3)
                of opCall4              : callByIndex(4)
                of opCall5              : callByIndex(5)
                of opCall6              : callByIndex(6)
                of opCall7              : callByIndex(7)
                of opCall8              : callByIndex(8)
                of opCall9              : callByIndex(9)
                of opCall10             : callByIndex(10)
                of opCall11             : callByIndex(11)
                of opCall12             : callByIndex(12)
                of opCall13             : callByIndex(13)          
                of opCall               : i += 1; callByIndex(int(it[i]))
                of opCallX              : i += 2; callByIndex(int(uint16(it[i-1]) shl 8 + byte(it[i]))) 

                # [0x70-0x7F]
                # attributes
                of opAttr0              : fetchAttributeByIndex(0)
                of opAttr1              : fetchAttributeByIndex(1)
                of opAttr2              : fetchAttributeByIndex(2)
                of opAttr3              : fetchAttributeByIndex(3)
                of opAttr4              : fetchAttributeByIndex(4)
                of opAttr5              : fetchAttributeByIndex(5)
                of opAttr6              : fetchAttributeByIndex(6)
                of opAttr7              : fetchAttributeByIndex(7)
                of opAttr8              : fetchAttributeByIndex(8)
                of opAttr9              : fetchAttributeByIndex(9)
                of opAttr10             : fetchAttributeByIndex(10)
                of opAttr11             : fetchAttributeByIndex(11)
                of opAttr12             : fetchAttributeByIndex(12)
                of opAttr13             : fetchAttributeByIndex(13)
                #of opAttr0..opAttr13    : fetchAttributeByIndex(int(op)-int(opAttr0))
                of opAttr               : i += 1; fetchAttributeByIndex(int(it[i]))
                of opAttrX              : i += 2; fetchAttributeByIndex(int(uint16(it[i-1]) shl 8 + byte(it[i]))) 

                #---------------------------------
                # OP FUNCTIONS
                #---------------------------------

                # [0x80-0x8F]
                # arithmetic operators
                of opAdd                : arithmeticFastpathB(DoAdd, normalIntegerAdd)
                of opSub                : arithmeticFastpathB(DoSub, normalIntegerSub)
                of opMul                : arithmeticFastpathB(DoMul, normalIntegerMul)
                of opDiv                : arithmeticFastpathB(DoDiv, normalIntegerDiv)
                of opFdiv               : arithmeticFastpathB(DoFdiv, normalIntegerFDiv)
                of opMod                : arithmeticFastpathB(DoMod, normalIntegerMod)
                of opPow                : arithmeticFastpathB(DoPow, normalIntegerPow)

                of opNeg                : arithmeticFastpathA(DoNeg, normalIntegerNeg)

                # increment/decrement
                of opInc                : arithmeticFastpathA(DoInc, normalIntegerInc)
                of opDec                : arithmeticFastpathA(DoDec, normalIntegerDec)

                # binary operators
                of opBNot               : arithmeticFastpathA(DoBNot, normalIntegerNot)
                of opBAnd               : arithmeticFastpathB(DoBAnd, normalIntegerAnd)
                of opBOr                : arithmeticFastpathB(DoBOr, normalIntegerOr)

                of opShl                :
                    # `shl` takes a `.safe` attribute, which the fast path would ignore
                    if Attrs.len == 0:  arithmeticFastpathB(DoShl, normalIntegerShl)
                    else:               DoShl()
                of opShr                : arithmeticFastpathB(DoShr, normalIntegerShr)

                of RSRV3                : discard

                # [0x90-0x9F]
                # logical operators
                of opNot                : DoNot()
                of opAnd                : DoAnd()
                of opOr                 : DoOr()

                # comparison operators
                of opEq                 : DoEq()
                of opNe                 : DoNe()
                of opGt                 : DoGt()
                of opGe                 : DoGe()
                of opLt                 : DoLt()
                of opLe                 : DoLe()

                # getters/setters
                of opGet                : DoGet()
                of opSet                : DoSet()

                of RSRV4                : discard
                of RSRV5                : discard   
                of RSRV6                : discard
                of RSRV7                : discard
                of RSRV8                : discard

                # [0xA0-0xAF]
                # branching
                of opIf                 : DoIf()
                of opUnless             : DoUnless()
                of opSwitch             : DoSwitch()
                of opWhile              : DoWhile()

                of RSRV9                : discard
                of RSRV10               : discard
                of RSRV11               : discard

                of opReturn             : DoReturn()
                of opBreak              : DoBreak()
                of opContinue           : DoContinue()

                # converters
                of opTo                 : DoTo()
                of opToS                : 
                    stack.push(VSTRINGT)
                    DoTo()
                of opToI                : 
                    stack.push(VINTEGERT)
                    DoTo()

                of RSRV12               : discard
                of RSRV13               : discard
                of RSRV14               : discard

                # [0xB0-0xBF]
                # generators          
                of opArray              : DoArray()
                of opDict               : DoDict()
                of opFunc               : DoFunc()
                of opRange              : DoRange()
                
                # iterators
                of opLoop               : DoLoop()
                of opMap                : DoMap()
                of opSelect             : DoSelect()

                # collections
                of opSize               : DoSize()
                of opReplace            : DoReplace()
                of opSplit              : DoSplit()
                of opJoin               : DoJoin()
                of opReverse            : DoReverse()
                of opAppend             : DoAppend()

                # i/o operations
                of opPrint              : DoPrint()

                of RSRV15               : discard
                of RSRV16               : discard

                #---------------------------------
                # LOW-LEVEL OPERATIONS
                #---------------------------------

                # [0xC0-0xE0]
                # no operation
                of opNop                : discard

                # stack operations
                of opPop                : discard stack.pop()
                of opDup                : stack.push(sTop())
                of opOver               : stack.push(stack.peek(1))
                of opSwap               : swap(Stack[SP-1], Stack[SP-2])

                # conditional jumps
                of opJmpIf              :
                    let x = stack.pop()
                    i += 1
                    if not (x.kind==Null or isFalse(x)):
                        i += int(it[i])

                of opJmpIfX:
                    let x = stack.pop()
                    i += 2
                    if not (x.kind==Null or isFalse(x)):
                        i += int(uint16(it[i-1]) shl 8 + byte(it[i]))
                
                of opJmpIfNot           :
                    let x = stack.pop()
                    i += 1
                    if x.kind==Null or isFalse(x):
                        i += int(it[i])
                
                of opJmpIfNotX:
                    let x = stack.pop()
                    i += 2
                    if x.kind==Null or isFalse(x):
                        i += int(uint16(it[i-1]) shl 8 + byte(it[i]))

                of opJmpIfEq            : performConditionalJump(`==`, short=true)
                of opJmpIfEqX           : performConditionalJump(`==`)
                of opJmpIfNe            : performConditionalJump(`!=`, short=true)
                of opJmpIfNeX           : performConditionalJump(`!=`)
                of opJmpIfGt            : performConditionalJump(`>`, short=true)
                of opJmpIfGtX           : performConditionalJump(`>`)
                of opJmpIfGe            : performConditionalJump(`>=`, short=true)
                of opJmpIfGeX           : performConditionalJump(`>=`)
                of opJmpIfLt            : performConditionalJump(`<`, short=true)
                of opJmpIfLtX           : performConditionalJump(`<`)
                of opJmpIfLe            : performConditionalJump(`<=`, short=true)
                of opJmpIfLeX           : performConditionalJump(`<=`)

                # calls
                of opInvokeM            :
                    let meth = stack.pop()
                    callMethod(meth)

                of opInvokeF            :
                    let fun = stack.pop()
                    callFunction(fun)

                # block execution
                of opExec               :
                    let blo = stack.pop()
                    execUnscoped(doEval(blo, useStored=false))

                # flow control
                of opGoto               :
                    i += 1
                    i += int(it[i])

                of opGotoX              :
                    i += 2
                    i += int(uint16(it[i-1]) shl 8 + byte(it[i]))

                of opGoup               :
                    if unlikely(Interrupted): Error_Interrupted()
                    if unlikely(stackAlmostFull()): stackFull()
                    i += 1
                    i -= (int(it[i]) + 2)

                of opGoupX              :
                    if unlikely(Interrupted): Error_Interrupted()
                    if unlikely(stackAlmostFull()): stackFull()
                    i += 2
                    i -= (int(uint16(it[i-1]) shl 8 + byte(it[i])) + 3)

                of opRet                :
                    discard

                # lines & error reporting
                of opEol                : 
                    i += 1
                    when not defined(NOERRORLINES):
                        CurrentLine = int(it[i])
                of opEolX               :   
                    i += 2
                    when not defined(NOERRORLINES):
                        CurrentLine = int(uint16(it[i-1]) shl 8 + byte(it[i]))
                of opEolY               :
                    i += 4
                    when not defined(NOERRORLINES):
                        CurrentLine = (int(it[i-3]) shl 24) or (int(it[i-2]) shl 16) or (int(it[i-1]) shl 8) or int(it[i])

                of opEnd                :
                    CurrentLine = callerLine
                    break

        i += 1
