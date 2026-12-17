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
import sequtils, sets, strutils, sugar, tables

import vm/[
    bytecode, 
    errors, 
    eval, 
    globals, 
    parse, 
    stack, 
    values/value
]

when not defined(WEB):
    import vm/[faults, runtime]

import helpers/strings

import vm/values/custom/[vbinary, vsymbol]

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
    if unlikely(SP < 1):
        Error_NotEnoughArguments(cnst[idx].s & ":", SP, 1)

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
    if unlikely(SP < 1):
        Error_NotEnoughArguments(cnst[idx].s & ":", SP, 1)

    var stackTop {.cursor.} = stack.peek(0)

    SetDictSym(cnst[idx].s, stackTop, safe=true)
    when doPop:
        stack.popN(1)

template loadByIndex(idx: int):untyped =
    stack.push(FetchSymById(cnst[idx]))

template loadScopedByIndex(idx: int):untyped =
    stack.push(FetchScopedSymById(cnst[idx]))

template checkRecursion() =
    ## A runaway recursion is an error (that can be caught),
    ## not a crash - in a fiber too
    when not defined(WEB):
        if unlikely(stackExhausted()): Error_StackOverflow()

proc callFunction*(f: Value, fnName: string, args: ValueArray) =
    ## Take a Function value, whether a user or a built-in one, 
    ## and execute it with given arguments
    if f.fnKind==UserFunction:
        var safeToProceed = true
        for arg in args.reversed:
            push arg
            if arg.kind == Function:
                safeToProceed = false

        if unlikely(SP < f.arity):
            Error_NotEnoughArguments(fnName, SP, f.arity)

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
        if unlikely(SP < f.arity):
            Error_NotEnoughArguments(fnName, SP, f.arity)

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
    for arg in args.reversed:
        push arg
    if unlikely(SP < f.marity):
        Error_NotEnoughArguments(methName, SP, f.marity)

    execMethod(f)

template callMethod*(f: Value, methName: string = "<closure>"):untyped =
    ## Take a Method value, 
    ## and execute it
    if unlikely(SP < f.marity):
        Error_NotEnoughArguments(methName, SP, f.marity)

    execMethod(f)

proc followToCall(path: Value): Value {.noinline.} =
    ## Get the function - or method - that given path leads to,
    ## ready to be called: with the method's owner already on the stack
    var owner: Value
    result = CheckCallablePath(path.p, owner)
    if unlikely(argsTaken(result) == NotACall):
        # it changed while the very code calling it is running
        push FetchPathSym(path.p)
        result = nil
    elif result.kind == Method:
        push owner

proc callReplaced(v: Value, name: string) {.noinline.} =
    ## It was a function when the code calling it was compiled,
    ## but it's been set to something else: so, if it's
    ## not a method, it's just its value
    if v.kind == Method: callMethod(v, name)
    else: push v

template callSymbol(sym: Value, name: string):untyped =
    let fun = sym
    if likely(fun.kind == Function):
        callFunction(fun, name)
    else:
        callReplaced(fun, name)

template callByIndex(idx: int):untyped =
    callSymbol(FetchSymById(cnst[idx]), cnst[idx].s)

template callScopedByIndex(idx: int):untyped =
    callSymbol(FetchScopedSymById(cnst[idx]), cnst[idx].s)

template fetchAttributeByIndex(idx: int):untyped =
    stack.pushAttr(cnst[idx].s, stack.pop())

when not defined(WEB):
    var CheckedCalls: HashSet[int]   ## calls already checked for stray attributes (once is enough)

proc checkStrayAttributes(given: Value) =
    ## Warn about the attributes given to a call, and left there,
    ## that aren't even among the function's options (e.g. a typo)
    ##
    ## **Hint:** In Web builds, built-in functions don't carry their options
    let name = given.a[0].s
    let fun = Syms.getOrDefault(name, nil)
    if fun.isNil or fun.kind != Function: return
    when defined(WEB):
        if fun.fnKind == BuiltinFunction: return

    var options: seq[string]
    if not fun.info.isNil:
        for k in fun.info.attrs.keys:
            options.add(k)

    for i in 1..given.a.high:
        let attr = given.a[i].s
        if Attrs.hasKey(attr) and attr notin options:
            Warning_UnusedAttribute(name, attr, attr.getSimilar(options))

proc clearStrayAttributes(given: Value) {.noinline.} =
    ## Attributes given to a call, that neither the function
    ## nor anything it called used: they go - so that they
    ## don't end up in whatever comes next
    ##
    ## **Hint:** `given` is the function's name, followed by the
    ## attributes given to it
    # (in Web builds, there's no address to tell a call by: so, every time)
    when not defined(WEB):
        let unchecked = not NoWarnings and cast[int](given) notin CheckedCalls
    else:
        let unchecked = not NoWarnings

    if unlikely(unchecked) and given.a[1..^1].anyIt(Attrs.hasKey(it.s)):
        when not defined(WEB):
            CheckedCalls.incl(cast[int](given))
        checkStrayAttributes(given)

    var dropped: Value
    for i in 1..given.a.high:
        discard Attrs.pop(given.a[i].s, dropped)

template clearAttributesByIndex(idx: int):untyped =
    if unlikely(Attrs.len > 0):
        clearStrayAttributes(cnst[idx])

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
    ## Prepare for leak-less block execution: the given symbols
    ## are the running code's own (see: `shadowParam`), until
    ## `finalizeLeakless` puts back whatever they replaced

    let toRestoreAt {.inject.} = InlineShadows.len
    inc ScopeSerial
    for li in 0 ..< protected.len:
        let protectedId = leaklessId(protected, li)
        shadowParam(protectedId, Syms.getById(protectedId))

template finalizeLeakless*(): untyped =
    ## Finalize leak-less block execution

    unshadowParams(toRestoreAt)

template prepareLeaklessOne*(protected: int32 | string | Value): untyped =
    ## Prepare for leak-less block execution
    ## with a single protected argument

    let toRestoreAt {.inject.} = InlineShadows.len
    let toRestoreId: int32 =
        when protected is int32: protected
        elif protected is Value: symIdOf(protected)
        else: symId(protected)
    inc ScopeSerial
    shadowParam(toRestoreId, Syms.getById(toRestoreId))

template finalizeLeaklessOne*(): untyped =
    ## Finalize leak-less block execution
    ## with a single protected argument

    unshadowParams(toRestoreAt)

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

template execUnscoped*(input: Translation or Value) =
    ## Execute given bytecode without scoping
    ## 
    ## This means:
    ## - Symbols declared inside will be available 
    ##   in the outer scope
    ## - Symbols re-assigned inside will overwrite 
    ##   the value in the outer scope (if it exists)
    
    when input is Translation:
        ExecLoop(input.constants, input.instructions)
    else:
        let preevaled = evalOrGet(input)
        ExecLoop(preevaled.constants, preevaled.instructions)

template withOwnScope*(action: untyped) =
    ## Perform action in a scope of its own: whatever it sets
    ## is gone - or back to what it was - when it's done
    pushScopeFrame()
    try:
        action
    finally:
        var frame = popScopeFrame()
        restoreScopeFrame(frame)
        releaseScopeFrame(frame)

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

    # what it has set: anything new or different - or what it sets
    # right in there, even if we already had the very same value
    var ownLabels: HashSet[string]
    for item in blk.a:
        # (whatever comes after `::` is a block of its own)
        if item.kind == Symbol and item.m == doublecolon: break
        if item.kind == Label: ownLabels.incl(item.s)

    result = 
        collect(initOrderedTable()):
            for i,d in Syms.pairs:
                if (exportAll or exporting.contains(i) or i.startsWith("__module")) and
                   (not olderSyms.hasKey(i) or i in ownLabels or olderSyms[i] != d):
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

proc isActiveFrame(serial: uint64): bool =
    ## Is the scope frame with given serial still there?
    ## (frames are always sorted by serial: the newest one is the last)
    for i in countdown(ScopeStack.high, 0):
        if ScopeStack[i].serial <= serial:
            return ScopeStack[i].serial == serial
    false

template enterCode(fun: Value) {.dirty.} =
    ## Entering a function body, in the frame just pushed:
    ## if it's scoped code, its symbols are looked up (see: `unshadowed`)
    ## from the frame of the method that created it - for as long as that
    ## one is running, so that the function can see its variables, too -
    ## otherwise, from its own
    let wasScope = ScopedFrame
    if fun.main.scoped:
        if fun.scope == 0 or (fun.scope != wasScope and not isActiveFrame(fun.scope)):
            ScopedFrame = ScopeStack[^1].serial
        else:
            ScopedFrame = fun.scope

template leaveCode() {.dirty.} =
    ScopedFrame = wasScope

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
    CurrentLine = notThereYet(callerLine)

    pushScopeFrame()
    enterCode(fun)

    if not fun.imports.isNil:
        for k,v in pairs(fun.imports.d):
            SetSym(k, v)

    setParams(fun.params, fun.paramIds)

    try:
        if not fun.bcode.isNil:
            ExecLoop(fun.bcode().trans.constants, fun.bcode().trans.instructions)
        elif not fun.pathCode.isNil and fun.pathCode.isUpToDate():
            ExecLoop(fun.pathCode().constants, fun.pathCode().instructions)
        else:
            let (trans, storable) = doEvalAndCheckSafety(fun.main, isFunctionBlock=true, params=fun.params)
            if storable:
                if trans.trackedPaths.len == 0: fun.bcode = newBytecode(trans)
                else: fun.pathCode = trans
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
    CurrentLine = callerLine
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
    CurrentLine = notThereYet(callerLine)

    if unlikely(fun.paramIds.len != argsL):
        fun.paramIds = symIds(fun.params)

    let shadowsAt = InlineShadows.len

    setInlineParams(fun.params, fun.paramIds)

    if not fun.imports.isNil:
        # what it was given, when it was made (see: `.import`) -
        # kept aside & put back, just like its params
        # (& a param by the same name still wins)
        for k, v in pairs(fun.imports.d):
            if k notin fun.params:
                let id = symId(k)
                let prev = Syms.getById(id)
                SetSymById(id, v)
                shadowParam(id, prev)

    inc InlineCalls

    try:
        if not fun.bcode.isNil:
            ExecLoop(fun.bcode().trans.constants, fun.bcode().trans.instructions)
        elif not fun.pathCode.isNil and fun.pathCode.isUpToDate():
            ExecLoop(fun.pathCode().constants, fun.pathCode().instructions)
        else:
            let (trans, storable) = doEvalAndCheckSafety(fun.main, isFunctionBlock=true, params=fun.params)
            if storable:
                if trans.trackedPaths.len == 0: fun.bcode = newBytecode(trans)
                else: fun.pathCode = trans
            ExecLoop(trans.constants, trans.instructions)

    except ReturnTriggered:
        CurrentLine = callerLine

    finally:
        when not defined(WEB):
            if framed:
                discardFrame()

        dec InlineCalls
        unshadowParams(shadowsAt)

    # (only if it didn't fail)
    CurrentLine = callerLine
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
    CurrentLine = notThereYet(callerLine)

    let shadowsAt = InlineShadows.len
    let wasScope = ScopedFrame

    if meth.minline:
        # no frame of its own (just like inline functions):
        # its params are kept aside, and whatever else gets set
        # while it runs - e.g. by a block passed to it - stays set
        setInlineParams(meth.mparams, meth.mparamIds)

        if not meth.mimports.isNil:
            # (kept aside & put back, just like its params - see:
            # `execFunctionInline`: a param by the same name still wins)
            for k, v in pairs(meth.mimports.d):
                if k notin meth.mparams:
                    let id = symId(k)
                    let prev = Syms.getById(id)
                    SetSymById(id, v)
                    shadowParam(id, prev)

        inc InlineCalls
        if meth.mmain.scoped:
            ScopedFrame = ScopeSerial
    else:
        pushScopeFrame()
        if meth.mmain.scoped:
            ScopedFrame = ScopeStack[^1].serial

        if not meth.mimports.isNil:
            for k,v in pairs(meth.mimports.d):
                SetSym(k, v)

        setParams(meth.mparams, meth.mparamIds)

    try:
        if not meth.mbcode.isNil:
            ExecLoop(meth.mbcode().trans.constants, meth.mbcode().trans.instructions)
        elif not meth.mpathCode.isNil and meth.mpathCode.isUpToDate():
            ExecLoop(meth.mpathCode().constants, meth.mpathCode().instructions)
        else:
            let (trans, storable) = doEvalAndCheckSafety(meth.mmain, isFunctionBlock=true, params=meth.mparams)
            if storable:
                if trans.trackedPaths.len == 0: meth.mbcode = newBytecode(trans)
                else: meth.mpathCode = trans
            ExecLoop(trans.constants, trans.instructions)

    except ReturnTriggered:
        CurrentLine = callerLine

    finally:
        ScopedFrame = wasScope

        if meth.minline:
            dec InlineCalls
            unshadowParams(shadowsAt)
        else:
            var frame = popScopeFrame()
            restoreScopeFrame(frame, meth.mexports)
            releaseScopeFrame(frame)

        when not defined(WEB):
            if framed:
                discardFrame()

    # (only if it didn't fail)
    CurrentLine = callerLine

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

            of opClearA             : i += 1; clearAttributesByIndex(int(it[i]))
            of opClearAX            : i += 2; clearAttributesByIndex(int(uint16(it[i-1]) shl 8 + byte(it[i])))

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

            of RSRV1                : discard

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

            of opLoadS              : i += 1; loadScopedByIndex(int(it[i]))
            of opLoadSX             : i += 2; loadScopedByIndex(int(uint16(it[i-1]) shl 8 + byte(it[i])))
            of opCallS              : i += 1; callScopedByIndex(int(it[i]))
            of opCallSX             : i += 2; callScopedByIndex(int(uint16(it[i-1]) shl 8 + byte(it[i])))
            of RSRV2                : discard

            # [0xA0-0xAF]
            # branching
            of opIf                 : DoIf()
            of opUnless             : DoUnless()
            of opSwitch             : DoSwitch()
            of opWhile              : DoWhile()

            of RSRV3                : discard
            of RSRV4                : discard
            of RSRV5                : discard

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

            of RSRV6                : discard
            of RSRV7                : discard
            of RSRV8                : discard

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

            of RSRV9                : discard
            of RSRV10               : discard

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
            of opInvoke             :
                let path = stack.pop()
                let target = followToCall(path)
                if likely(not target.isNil):
                    if target.kind == Method: callMethod(target, pathName(path.p))
                    else: callFunction(target, pathName(path.p))

            of RSRV11               : discard

            # block execution
            of opExec               :
                let blo = stack.pop()
                execUnscoped(doEval(blo, isDictionary=(blo.kind==Inline), useStored=false))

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
