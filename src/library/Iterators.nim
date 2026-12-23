#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Iterators.nim
#=======================================================

## The main Iterators module 
## (part of the standard library)

# TODO(Iterators) add `.rolling` option
#  this would allow us to have a rolling window of values
#  for example, if we have a list of 10 values, and we want to
#  iterate over it with a window of 3 values, we would get:
#  `[1,2,3], [2,3,4], [3,4,5], [4,5,6], [5,6,7], [6,7,8], [7,8,9], [8,9,10]`
#  labels: library, enhancement

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

import algorithm, sequtils, sugar, unicode

when not defined(WEB):
    import asyncdispatch
    import times
    import helpers/parallelism as ParallelismHelper
    import vm/values/custom/[vtask]

import helpers/dictionaries
import helpers/objects
import helpers/ranges
import helpers/stores

import vm/lib
import vm/[errors, eval, exec]

import vm/values/custom/vrange

#=======================================
# Definitions
#=======================================
# `tParallel` (set of accepted kinds for `.parallel`) is auto-injected
# per-builtin by the `attrTypes` macro in `vm/lib.nim` whenever a
# builtin declares a `"parallel"` attr. The dirty templates below pick
# it up from the surrounding scope.

type IterCap* = enum
    ## Compile-time capability flags for `doIterate`. Each bit toggles
    ## a piece of the iteration shape:
    ##
    ## * `AcceptsLit`, first arg may be a `'literal`; result is written
    ##                  back via `RawInPlaced` when so.
    ## * `WithCap`   , `act` exposes a `captured` symbol holding the
    ##                  current item(s).
    ## * `WithCounter`, `act` exposes a `cntr` running counter.
    ## * `IsRolling` , fold-style rolling iteration; `iterate*WithParams`
    ##                  feeds `res` back as the rolling accumulator.
    AcceptsLit
    WithCap
    WithCounter
    IsRolling

#---------------------------------------
# Low-level loop primitives
#---------------------------------------

template setIterSym(id: int32, v: Value) =
    ## Set an iteration variable, by symbol id
    Syms.setById(id, v)

proc inScope(body: Value): Value =
    ## `.scoped`: for the loop itself, it's just a body like any other
    newBlock(@[newWord("do"), newAttribute("scoped"), body])

template evalIteratorBodyIfNeeded() {.dirty.} =
    ## Whenever what we have cannot simply be used for all iterations:
    ## process the body - unless it just has paths that have to be
    ## checked every time, and they still are what they were
    if not preevaledHasPaths or not preevaled.isUpToDate():
        (preevaled, preevaledReusable) =
            if unlikely(inOwnScope): evalIteratorBody(inScope(z), y, withIndex)
            else: evalIteratorBody(z, y, withIndex)
        preevaledHasPaths = preevaledReusable and preevaled.trackedPaths.len > 0
        if preevaledHasPaths:
            preevaledReusable = false

template iteratorLoop(justLiteral: bool, forever: bool, before: untyped, body: untyped) {.dirty.} =
    var keepGoing {.inject, used.}: bool = true
    when forever:
        while keepGoing:
            before

            var indx = 0
            var run = 0
            while indx+(when justLiteral: 1 else: loopStep)<=collectionLen:
                handleBranching:
                    body
                do:
                    run += 1
                    indx += (when justLiteral: 1 else: loopStep)
    else:
        before

        var indx = 0
        var run = 0
        while indx+(when justLiteral: 1 else: loopStep)<=collectionLen:
            handleBranching:
                body
            do:
                run += 1
                indx += (when justLiteral: 1 else: loopStep)

template prepareRange(rng: VRange) {.dirty.} =
    let numeric = rng.numeric
    
    var step = rng.step
    if not rng.forward: step *= -1

    let collectionLen = rng.len

template prepareBlock(blk: ValueArray) {.dirty.} =
    # The block may be changed in place while we go through it:
    # items added to it are not visited & if it gets shorter, we stop there
    let startLen = blk.len
    template collectionLen(): int = min(startLen, blk.len)

template iterateRangeWithLiteral(
    rng: VRange,
    lit: string,
    cap: bool,
    inf: bool,
    doAction: untyped
) {.dirty.} =
    prepareRange(rng)
    # resolved once, for the whole loop
    let iterLitId = symId(lit)
    prepareLeaklessOne(iterLitId)

    when cap:
        var captured: Value

    # whatever happens in there (`break`, `return`, an error, or us
    # returning early), the variables we have used get restored
    try:
        iteratorLoop(justLiteral=true, inf):
            var jr = rng.start
        do:
            when cap:
                captured =
                    if likely(numeric): newInteger(jr)
                    else: newChar(Rune(jr))

                jr += step
            
                setIterSym(iterLitId, captured)
            else:
                setIterSym(iterLitId, (if likely(numeric): newInteger(jr) else: newChar(Rune(jr))))
                jr += step

            if unlikely(preevaled.isNil or not preevaledReusable):
                evalIteratorBodyIfNeeded()
            let blockStop {.inject, used.} = SP
            execUnscoped(preevaled)
            doAction
    finally:
        finalizeLeaklessOne()

template iterateBlockWithLiteral(
    blk: ValueArray,
    lit: string,
    cap: bool,
    inf: bool,
    doAction: untyped
) {.dirty.} =
    prepareBlock(blk)
    # resolved once, for the whole loop
    let iterLitId = symId(lit)
    prepareLeaklessOne(iterLitId)

    when cap:
        var captured: Value

    # whatever happens in there (`break`, `return`, an error, or us
    # returning early), the variables we have used get restored
    try:
        iteratorLoop(justLiteral=true, inf):
            discard
        do:
            when cap:
                captured = blk[indx]
            
                setIterSym(iterLitId, captured)
            else:
                setIterSym(iterLitId, blk[indx])

            if unlikely(preevaled.isNil or not preevaledReusable):
                evalIteratorBodyIfNeeded()
            let blockStop {.inject, used.} = SP
            execUnscoped(preevaled)
            doAction
    finally:
        finalizeLeaklessOne()

template iterateRangeWithParams(
    rng: VRange,
    prm: seq[string],
    rll: bool,
    idx: bool,
    cap: bool,
    inf: bool,
    doAction: untyped
) {.dirty.} =
    prepareRange(rng)
    # resolved once, for the whole loop
    let iterPrmIds = symIds(prm)
    prepareLeakless(iterPrmIds)

    let argsLen = 
        if idx: prm.len-1
        else: prm.len

    var loopStep = 
        if argsLen == 0: 1
        else: argsLen

    when rll:
        if loopStep > 1:
            loopStep -= 1
    
    when cap:
        var captured: ValueArray

    # whatever happens in there (`break`, `return`, an error, or us
    # returning early), the variables we have used get restored
    try:
        iteratorLoop(justLiteral=false, inf):
            var jr = rng.start
        do:
            when cap:
                captured = newSeq[Value](loopStep)
                var k = indx
                var cnt = 0
                while k < indx+loopStep:
                    captured[cnt] = 
                        if likely(numeric): newInteger(jr)
                        else: newChar(Rune(jr))
                    jr += step
                    k += 1
                    cnt += 1
            
            var ip = 0
            if idx:
                setIterSym(iterPrmIds[ip], newInteger(run))
                inc ip

            when rll:
                if not rollingRight:
                    setIterSym(iterPrmIds[ip], res)
                    inc ip

            if argsLen > 0:
                when cap:
                    for capt in captured:
                        setIterSym(iterPrmIds[ip], capt)
                        inc ip
                else:
                    for i in indx..indx+loopStep-1:     
                        setIterSym(iterPrmIds[ip], (if likely(numeric): newInteger(jr) else: newChar(Rune(jr))))
                        jr += step
                        inc ip

            when rll:
                if rollingRight:
                    setIterSym(iterPrmIds[ip], res)

            if unlikely(preevaled.isNil or not preevaledReusable):
                evalIteratorBodyIfNeeded()
            let blockStop {.inject, used.} = SP
            execUnscoped(preevaled)
            doAction
    finally:
        finalizeLeakless()

template iterateBlockWithParams(
    blk: ValueArray,
    prm: seq[string],
    rll: bool,
    idx: bool,
    cap: bool,
    inf: bool,
    doAction: untyped
) {.dirty.} =
    prepareBlock(blk)
    # resolved once, for the whole loop
    let iterPrmIds = symIds(prm)
    prepareLeakless(iterPrmIds)

    let argsLen = 
        if idx: prm.len-1
        else: prm.len

    var loopStep = 
        if argsLen == 0: 1
        else: argsLen

    when rll:
        if loopStep > 1:
            loopStep -= 1

    when cap:
        var captured: ValueArray

    # whatever happens in there (`break`, `return`, an error, or us
    # returning early), the variables we have used get restored
    try:
        iteratorLoop(justLiteral=false, inf):
            discard
        do:
            when cap:
                captured = blk[indx..indx+loopStep-1]
            
            var ip = 0
            if idx:
                setIterSym(iterPrmIds[ip], newInteger(run))
                inc ip

            when rll:
                if not rollingRight:
                    setIterSym(iterPrmIds[ip], res)
                    inc ip

            if argsLen > 0:
                when cap:
                    for capt in captured:
                        setIterSym(iterPrmIds[ip], capt)
                        inc ip
                else:
                    var j = indx
                    while j < indx+loopStep:
                        setIterSym(iterPrmIds[ip], blk[j])
                        inc ip
                        inc j

            when rll:
                if rollingRight:
                    setIterSym(iterPrmIds[ip], res)

            if unlikely(preevaled.isNil or not preevaledReusable):
                evalIteratorBodyIfNeeded()
            let blockStop {.inject, used.} = SP
            execUnscoped(preevaled)
            doAction
    finally:
        finalizeLeakless()

#---------------------------------------
# Iteration setup
#---------------------------------------

template fetchParamsBlock() {.dirty.} =
    var params: seq[string]
    if hasIndex: params.add(withIndex.s)
    if yKind != Null:
        for item in mitems(y.a):
            item.requireValue({Literal, Word})
            params.add(item.s)

proc evalIteratorBody(body: Value, params: Value, withIndex: Value): (Translation, bool) =
    ## Iterator variables named after an existing function
    ## should shadow it within the body - as function params do:
    ## so, while compiling, we hide any such function
    ##
    ## Also returns whether the translation can be reused for all
    ## iterations (it can't, if e.g. it contains a method call
    ## on one of the iterator variables)
    if body.kind == Bytecode:
        return (body.trans, true)

    if not body.cachedTrans.isNil and body.cachedTrans.isUpToDate():
        return (body.cachedTrans, true)

    var hidden: seq[(string, Value)]

    template hide(v: Value) =
        if v.kind in {Literal, Word}:
            if (let sym = Syms.getOrDefault(v.s, nil); not sym.isNil and sym.kind == Function):
                hidden.add((v.s, sym))
                Syms.del(v.s)

    if not withIndex.isNil: hide(withIndex)
    if params.kind == Block:
        for v in params.a: hide(v)
    else:
        hide(params)

    if hidden.len == 0:
        return doEvalAndCheckSafety(body)

    try:
        result = doEvalAndCheckSafety(body)
    finally:
        for (name, sym) in hidden:
            Syms[name] = sym

template prepareIteration(doesAcceptLiterals=true) {.dirty.} =
    var inOwnScope {.used.} = false
    let withIndex: Value = 
        if unlikely(Attrs.len > 0):
            if checkAttr("with"):
                inOwnScope = hadAttr("scoped")
                aWith
            else:
                inOwnScope = hadAttr("scoped")
                nil
        else: 
            nil
    let hasIndex = not withIndex.isNil
    # the body is processed lazily, right before the first iteration:
    # that is, with the iterator variables already set - just like a
    # function's body is processed on its first call, with its params
    # set (e.g. `x\method` can then be recognized as a method call)
    var preevaled {.used.}: Translation = nil
    var preevaledReusable {.used.} = true
    var preevaledHasPaths {.used.} = false
    var iterable{.cursor.} = x

    when doesAcceptLiterals:
        let inPlace = xKind==Literal
        if inPlace: 
            ensureInPlace()
            iterable = InPlaced

template fetchIterableRange() {.dirty.} =
    var rang =
        if iterable.kind == Range: iterable.rng
        else: VRange(start: 1, stop: iterable.i, step: 1, infinite: false, numeric: true, forward: true)

template fetchIterableItems(doesAcceptLiterals=true, defaultReturn: untyped) {.dirty.} =
    # Blocks are iterated in place (no copy of their items): `bloHold`
    # keeps the value alive, and `blo` is a view over its items.
    # For anything else, the items are created here, in `bloOwned`
    let bloHold {.used.}: Value = iterable
    var bloOwned: ValueArray
    var bloPtr: ptr ValueArray
    case iterable.kind:
        of Block,Inline:
            bloPtr = addr bloHold.a
        of Dictionary:
            bloOwned = iterable.d.flattenedDictionary()
            bloPtr = addr bloOwned
        of Store:
            bloOwned = getStoreData(iterable.sto).flattenedDictionary()
            bloPtr = addr bloOwned
        of Object:
            bloOwned = objectItems(iterable)
            bloPtr = addr bloOwned
        of String:
            bloOwned = newSeqOfCap[Value](iterable.s.len)
            for r in runes(iterable.s): bloOwned.add(newChar(r))
            bloPtr = addr bloOwned
        of Integer:
            bloOwned = newSeqOfCap[Value](iterable.i)
            for i in 1..iterable.i: bloOwned.add(newInteger(i))
            bloPtr = addr bloOwned
        of Binary:
            bloOwned = newSeqOfCap[Value](iterable.n.len)
            for b in iterable.n: bloOwned.add(newInteger(int(b)))
            bloPtr = addr bloOwned
        else: # won't ever reach here
            bloOwned = @[VNULL]
            bloPtr = addr bloOwned
    template blo(): untyped = bloPtr[]

    if blo.len == 0 and (when declared(hasSeed): not hasSeed else: true):
        when not (defaultReturn is typeof(nil)):
            pushResult(defaultReturn)
        return

#---------------------------------------
# Param-shape dispatch (sync)
#---------------------------------------

template iterateRange(withCap:bool, withInf:bool, withCounter:bool, rolling:bool, act: untyped) {.dirty.} =
    ## Main iteration helper for Range values
    when withCounter:
        var cntr = 0
                
    if likely(yKind==Literal):
        if likely(not hasIndex):
            iterateRangeWithLiteral(rang, y.s, cap=withCap, inf=withInf):
                act
                when withCounter:
                    cntr += 1
        else:
            let params = @[withIndex.s, y.s]
            iterateRangeWithParams(rang, params, rolling, hasIndex, cap=withCap, inf=withInf):
                act
                when withCounter:
                    cntr += 1
            when withCounter:
                res.setLen(cntr)

    else:
        fetchParamsBlock()
        iterateRangeWithParams(rang, params, rolling, hasIndex, cap=withCap, inf=withInf):
            act
            when withCounter:
                cntr += 1
        when withCounter:
            res.setLen(cntr)

template iterateBlock(withCap:bool, withInf:bool, withCounter:bool, rolling:bool, act: untyped) {.dirty.} =
    ## Main iteration helper for Block values
    when withCounter:
        var cntr = 0

    if likely(yKind==Literal):
        if likely(not hasIndex):
            iterateBlockWithLiteral(blo, y.s, cap=withCap, inf=withInf):
                act
                when withCounter:
                    cntr += 1
        else:
            let params = @[withIndex.s, y.s]
            iterateBlockWithParams(blo, params, rolling, hasIndex, cap=withCap, inf=withInf):
                act
                when withCounter:
                    cntr += 1
            when withCounter:
                res.setLen(cntr)
    else:
        fetchParamsBlock()
        iterateBlockWithParams(blo, params, rolling, hasIndex, cap=withCap, inf=withInf):
            act
            when withCounter:
                cntr += 1
        when withCounter:
            res.setLen(cntr)

#---------------------------------------
# Parallel iteration helpers
#---------------------------------------

template fetchIterableItemsForParallel(defaultReturn: untyped) {.dirty, used.} =
    ## Materialize any supported iterable kind (incl. Range) into a
    ## flat `ValueArray` named `blo`. Used by the parallel iteration
    ## path, which spawns one fiber per item and so doesn't benefit
    ## from the Range fast-path.
    var blo =
        case iterable.kind:
            of Block,Inline:    iterable.a
            of Range:           toSeq(iterable.rng.items)
            of Dictionary:      iterable.d.flattenedDictionary()
            of Store:           getStoreData(iterable.sto).flattenedDictionary()
            of Object:          objectItems(iterable)
            of String:          toSeq(runes(iterable.s)).map((w) => newChar(w))
            of Integer:         (toSeq(1..iterable.i)).map((w) => newInteger(w))
            of Binary:          iterable.n.map((w) => newInteger(int(w)))
            else:               @[]

    if blo.len == 0:
        when not (defaultReturn is typeof(nil)):
            pushResult(defaultReturn)
        return

template parallelIterateBlock(withCap:bool, withCounter:bool, act: untyped) {.dirty, used.} =
    ## Parallel sibling of `iterateBlock`. One fiber per item, sliding
    ## window (`.parallel: N`), drains in input order. Resolved value
    ## pushed before `act` (mirrors sync convention).
    when withCounter:
        var cntr = 0
    when withCap:
        var captured: Value

    if unlikely(yKind != Literal):
        Error_InvalidValue(currentBuiltinName, ".parallel", Dumper(y), "a single :literal parameter, e.g. `'x`")

    let pName = y.s
    let pIdxName =
        if hasIndex: withIndex.s
        else:        ""
    let pBody = z.a
    let pCap =
        if aParallel.kind == Integer:
            requireNormalInteger(aParallel)
            if aParallel.i < 1:
                Error_InvalidValue(currentBuiltinName, ".parallel:", Dumper(aParallel), "a positive :integer")
            aParallel.i
        else:
            blo.len

    var pTasks: seq[Value] = newSeq[Value](blo.len)
    var pSpawn = 0
    var pDrain = 0
    while pDrain < blo.len:
        while pSpawn < blo.len and (pSpawn - pDrain) < pCap:
            let wrapper =
                if pIdxName.len > 0:
                    newBlock(@[newLabel(pIdxName), newInteger(pSpawn),
                               newLabel(pName), blo[pSpawn]] & pBody)
                else:
                    newBlock(@[newLabel(pName), blo[pSpawn]] & pBody)
            pTasks[pSpawn] = ParallelismHelper.spawnInProcessDoBlock(wrapper)
            pSpawn += 1
        let pT = pTasks[pDrain]
        var pSlot: Value
        try:
            pSlot = ParallelismHelper.coopWait pT.tsk.future
            if pT.tsk.state == taskPending:
                pT.tsk.state = taskDone
        except CatchableError as pe:
            if pT.tsk.state == taskCancelled:
                pSlot = VNULL
            else:
                pT.tsk.state = taskFailed
                pSlot = ParallelismHelper.newTaskError(pe)
        when withCap:
            captured = blo[pDrain]
        let preSP = SP
        let blockStop {.inject, used.} = preSP
        push(pSlot)
        # Aliases so sync `act` can reference indx/keepGoing.
        let indx {.inject, used.} = pDrain
        var keepGoing {.inject, used.} = true
        act
        if SP > preSP:
            SP = preSP
        when withCounter:
            cntr += 1
        pDrain += 1

template parallelShortCircuit(answerOnHit: Value, defaultAnswer: Value, hitWhen: untyped) {.dirty, used.} =
    ## Used by `every?.parallel` / `some?.parallel`. First fiber whose
    ## body matches `hitWhen` decides; remaining fibers cancelled.
    if unlikely(yKind != Literal):
        Error_InvalidValue(currentBuiltinName, ".parallel", Dumper(y), "a single :literal parameter, e.g. `'x`")

    let pName = y.s
    let pIdxName =
        if hasIndex: withIndex.s
        else:        ""
    let pBody = z.a
    let pCap =
        if aParallel.kind == Integer:
            requireNormalInteger(aParallel)
            if aParallel.i < 1:
                Error_InvalidValue(currentBuiltinName, ".parallel:", Dumper(aParallel), "a positive :integer")
            aParallel.i
        else:
            blo.len

    var pTasks: seq[Value] = newSeq[Value](blo.len)
    var pSpawn = 0
    var pSettled = 0
    let pWinner = newFuture[Value]("Iterators.shortCircuit")

    proc pSpawnOne() {.gcsafe.} =
        {.cast(gcsafe).}:
            if pSpawn >= blo.len or pWinner.finished: return
            let pIdx = pSpawn
            let pWrap =
                if pIdxName.len > 0:
                    newBlock(@[newLabel(pIdxName), newInteger(pIdx),
                               newLabel(pName), blo[pIdx]] & pBody)
                else:
                    newBlock(@[newLabel(pName), blo[pIdx]] & pBody)
            let pT = ParallelismHelper.spawnInProcessDoBlock(pWrap)
            pTasks[pIdx] = pT
            pSpawn += 1
            pT.tsk.future.addCallback(proc(fin: Future[Value]) {.gcsafe.} =
                {.cast(gcsafe).}:
                    if pWinner.finished: return
                    pSettled += 1
                    if not fin.failed:
                        let pBodyResult {.inject.} = fin.read()
                        if hitWhen:
                            pWinner.complete(answerOnHit)
                            return
                    if pSpawn < blo.len:
                        pSpawnOne()
                    elif pSettled >= blo.len:
                        pWinner.complete(defaultAnswer)
            )

    let pInitial = min(pCap, blo.len)
    for _ in 0 ..< pInitial: pSpawnOne()

    let pResult = ParallelismHelper.coopWait pWinner
    for pT in pTasks:
        if (not pT.isNil) and pT.tsk.state == taskPending and (not pT.tsk.cancelHandle.isNil):
            try: pT.tsk.cancelHandle()
            except CatchableError: discard
            pT.tsk.state = taskCancelled
    push(pResult)
    return

#---------------------------------------
# High-level helpers
#---------------------------------------

template pushResult(value: untyped) {.dirty.} =
    ## Send the iteration's final value out: write back in-place when
    ## the calling builtin's first arg was a `'literal`, otherwise push
    ## on the stack. Falls back to `push` for builtins that don't
    ## accept literals (no `inPlace` symbol declared).
    when declared(inPlace):
        if unlikely(inPlace): RawInPlaced = value
        else: push(value)
    else:
        push(value)

template runParallelBranch(
    itCap: bool,
    itCounter: bool,
    itDefVal: untyped,
    parallelInit: untyped,
    parallelAct: untyped,
    parallelPost: untyped
) {.dirty, used.} =
    ## `.parallel` attr handler. Validates, runs init → spawn/drain → post.
    when not defined(WEB):
        if not aParallel.isNil:
            if aParallel.kind notin tParallel:
                Error_InvalidValue(currentBuiltinName, ".parallel:", Dumper(aParallel), ":logical or a positive :integer")
            fetchIterableItemsForParallel(itDefVal)
            parallelInit
            parallelIterateBlock(withCap=itCap, withCounter=itCounter):
                parallelAct
            parallelPost
            return

template doIterate(
    caps: static set[IterCap],  # iteration capability flags (compile-time)
    itInf: bool,                # runtime: may the iteration loop forever?
    itDefVal: untyped,          # value to push when the input is empty
    itPre: untyped,             # code to run once before iteration
    itAct: untyped,             # code to run per iteration
    itPost: untyped             # code to run once after iteration
) {.dirty.} =
    ## Main iterator helper. `.parallel`-aware builtins predeclare
    ## `let aParallel = popAttr("parallel")` so the parallel branch
    ## compiles in via `when declared`.
    const itLit     {.used.} = AcceptsLit  in caps
    const itCap     {.used.} = WithCap     in caps
    const itCounter {.used.} = WithCounter in caps
    const itRolling {.used.} = IsRolling   in caps

    prepareIteration(doesAcceptLiterals=itLit)

    when not defined(WEB):
        when declared(aParallel):
            runParallelBranch(itCap, itCounter, itDefVal):
                let sourceLen {.inject, used.} = blo.len
                template reverseSrc() {.inject, used.} =
                    blo = blo.reversed()
                template tailFrom(idx: int): ValueArray {.inject, used.} =
                    blo[idx..^1]
                template firstSrcElem(): Value {.inject, used.} =
                    blo[0]
                itPre
            do:
                itAct
            do:
                itPost

    if iterable.kind==Range or (iterable.kind==Integer and iterable.iKind==NormalInteger and iterable.i >= 1):
        fetchIterableRange()
        let sourceLen {.inject, used.} = rang.len
        template reverseSrc() {.inject, used.} =
            rang = rang.reversed(safe=true)
        template tailFrom(idx: int): ValueArray {.inject, used.} =
            rang[idx..rang.len-1]
        template firstSrcElem(): Value {.inject, used.} =
            rang[0]

        itPre
        iterateRange(withCap=itCap, withInf=itInf, withCounter=itCounter, rolling=itRolling):
            itAct

        itPost
    else:
        fetchIterableItems(doesAcceptLiterals=itLit):
            itDefVal
        let sourceLen {.inject, used.} = blo.len
        template reverseSrc() {.inject, used.} =
            bloOwned = blo.reversed()
            bloPtr = addr bloOwned
        template tailFrom(idx: int): ValueArray {.inject, used.} =
            (if idx < blo.len: blo[idx..^1] else: @[])
        template firstSrcElem(): Value {.inject, used.} =
            blo[0]

        itPre
        iterateBlock(withCap=itCap, withInf=itInf, withCounter=itCounter, rolling=itRolling):
            itAct

        itPost

#=======================================
# Methods
#=======================================

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    builtin "arrange",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "sort items in collection using value returned from given action, in ascending order",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "action"        : {Block,Bytecode}
        },
        attrs       = {
            "with"          : ({Literal}, "use given index"),
            "descending"    : ({Logical}, "sort in descending order"),
            "parallel"      : ({Logical,Integer}, "extract sort keys concurrently; integer caps the number of in-flight fibers"),
            "scoped"        : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Nothing},
        example     = """
            arrange ["the" "brown" "fox" "jumped" "over" "the" "lazy" "dog"] => size
            ; => ["the" "fox" "the" "dog" "over" "lazy" "brown" "jumped"]
            ..........
            arrange.descending 1..10 'x -> size factors.prime x
            ; => [8 4 6 9 10 2 3 5 7 1]
        """:
            #=======================================================
            var useOrder = SortOrder.Ascending

            if hadAttr("descending"):
                useOrder = SortOrder.Descending

            let aParallel {.used.} = popAttr("parallel")
            doIterate({AcceptsLit, WithCap}, false, newBlock()):
                var unsorted: seq[(ValueArray,Value)]
            do:
                let popped = popResult(blockStop)

                when captured is ValueArray:
                    unsorted.add((captured, popped))
                else:
                    unsorted.add((@[captured], popped))
            do:
                unsorted.sort(proc (a,b: (ValueArray,Value)): int =
                    cmp(a[1], b[1])
                , order=useOrder)

                # (e.g. fewer items than params: nothing to arrange)
                if unsorted.len == 0:
                    pushResult(newBlock())
                elif unsorted[0][0].len == 1:
                    let res = unsorted.map((w) => 
                        w[0][0]
                    )

                    pushResult(newBlock(res))

                else:
                    let res = unsorted.map((w) => 
                        newBlock(w[0])
                    )

                    pushResult(newBlock(res))

    builtin "chunk",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "chunk together consecutive items in collection that abide by given condition",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"  : ({Literal},"use given index"),
            "value" : ({Logical},"also include condition values"),
            "scoped": ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Nothing},
        example     = """
            chunk [1 1 2 2 3 22 3 5 5 7 9 2 5] => even?
            ; => [[1 1] [2 2] [3] [22] [3 5 5 7 9] [2] [5]]
            ..........
            chunk.value [1 1 2 2 3 22 3 5 5 7 9 2 5] 'x [ odd? x ]
            ; => [[true [1 1]] [false [2 2]] [true [3]] [false [22]] [true [3 5 5 7 9]] [false [2]] [true [5]]]
            ..........
            chunk.with:'i ["one" "two" "three" "four" "five" "six"] [] -> i < 4
            ; => [["one" "two" "three" "four"] ["five" "six"]]
            ..........
            chunk [1 7 5 4 3 6 8 2] [x y]-> even? x+y
            ; => [[1 7] [5 4 3 6] [8 2]]
        """:
            #=======================================================
            doIterate({AcceptsLit, WithCap}, false, newBlock()):
                let showValue = hadAttr("value")
                
                var res: ValueArray

                var state: Value = VNULL # important
                var currentSet: ValueArray
            do:
                let popped = popResult(blockStop)
                if popped != state:
                    if len(currentSet)>0:
                        if showValue: res.add(newBlock(@[state, newBlock(currentSet)]))
                        else: res.add(newBlock(currentSet))
                        currentSet.setLen(0)
                    state = popped

                currentSet.add(captured)
            do:
                if len(currentSet)>0:
                    if showValue: res.add(newBlock(@[state, newBlock(currentSet)]))
                    else: res.add(newBlock(currentSet))

                pushResult(newBlock(res))

    builtin "cluster",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "group together items in collection that abide by given condition",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"  : ({Literal},"use given index"),
            "value" : ({Logical},"also include condition values"),
            "scoped": ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Nothing},
        example     = """
            cluster 1..10 => odd?
            ; => [[1 3 5 7 9] [2 4 6 8 10]]

            cluster 1..10 'x -> prime? x
            ; => [[1 4 6 8 9 10] [2 3 5 7]]
            ..........
            cluster 1..10 [x y] -> 10 < x+y
            ; => [[1 2 3 4] [5 6 7 8 9 10]]
            ..........
            cluster.value 1..10 'x -> prime? x
            ; => [[false [1 4 6 8 9 10]] [true [2 3 5 7]]]
            ..........
            #.raw flatten.once cluster.value 1..10 'x [
                (prime? x)? -> "prime"
                            -> "composite"
            ]
            ; => [composite:[1 4 6 8 9 10] prime:[2 3 5 7]]
            ..........
            cluster.with: 'i ["one" "two" "three" "four" "five" "six"] [] -> even? i
            ; => [["one" "three" "five"] ["two" "four" "six"]]
        """:
            #=======================================================
            doIterate({AcceptsLit, WithCap}, false, newBlock()):
                let showValue = hadAttr("value")

                var res: ValueArray
                var sets = initOrderedTable[Value,ValueArray]()
            do:
                let popped = popResult(blockStop)

                discard sets.hasKeyOrPut(popped, @[])
                sets[popped].add(captured)
            do:
                if showValue:
                    for k,v in sets.pairs:
                        res.add(newBlock(@[k, newBlock(v)]))
                else:
                    for v in sets.values:
                        res.add(newBlock(v))

                pushResult(newBlock(res))

    builtin "collect",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "collect items from given collection condition while is true",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "after"     : ({Logical},"start collecting after given condition becomes true"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Nothing},
        example     = """
            collect [1 3 5 4 6 7] => odd?
            ; => [1 3 5]

            collect [1 2 3 4 3 2 1 2 3] 'x -> x < 4
            ; => [1 2 3]
            ..........
            collect.after [4 6 3 5 2 0 1] => odd?
            ; => [3 5 2 0 1]

            collect.after 1..10 'x -> x > 4
            ; => [5 6 7 8 9 10]
        """:
            #=======================================================
            if hadAttr("after"):
                doIterate({AcceptsLit}, false, newBlock()):
                    var stoppedAt = -1
                    var res: ValueArray
                do:
                    if isTrue(popResult(blockStop)):
                        stoppedAt = indx
                        keepGoing = false
                        break
                do:
                    if stoppedAt >= 0 and stoppedAt < sourceLen:
                        res = tailFrom(stoppedAt)
                    pushResult(newBlock(res))

            else:
                doIterate({AcceptsLit, WithCap}, false, newBlock()):
                    var res: ValueArray
                do:
                    if isTrue(popResult(blockStop)):
                        res.add(captured)
                    else:
                        keepGoing = false
                        break
                do:
                    pushResult(newBlock(res))

    builtin "enumerate",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "calculate the number of given collection's items that satisfy condition",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "parallel"  : ({Logical,Integer},"evaluate the predicate concurrently; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Integer},
        example     = """
            enumerate 1..10000000 => odd?
            ; => 5000000
            ..........
            enumerate.with:'i ["one" "two" "three" "four"] 'x -> i < 3
            ; => 3
        """:
            #=======================================================
            let aParallel {.used.} = popAttr("parallel")
            doIterate(set[IterCap]({}), false, I0.copyValue):
                var cntr = 0
            do:
                if isTrue(popResult(blockStop)):
                    cntr += 1
            do:
                push(newInteger(cntr))

    builtin "filter",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get collection's items by omitting those that do not satisfy given condition",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "first"     : ({Logical,Integer},"only filter first element/s"),
            "last"      : ({Logical,Integer},"only filter last element/s"),
            "parallel"  : ({Logical,Integer},"evaluate the predicate concurrently; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Any,Nothing},
        example     = """
            print filter 1..10 [x][
                even? x
            ]
            ; 1 3 5 7 9
            ..........
            arr: 1..10
            filter 'arr 'x -> even? x
            print arr
            ; 1 3 5 7 9
            ..........
            filter [1 1 2 3 5 8 13 21] [x y]-> odd? x+y
            ; => [1 1 13 21]
            ..........
            filter.with:'i ["zero" "one" "two" "three" "four" "five"] []-> even? i
            ; => ["one" "three" "five"]
            ..........
            filter.first 1..10 => odd?
            => [2 3 4 5 6 7 8 9 10]

            filter.first:3 1..10 => odd?
            => [2 4 6 7 8 9 10]
            ..........
            filter.last 1..10 => odd?
            => [1 2 3 4 5 6 7 8 10]

            filter.last:3 1..10 => odd?
            => [1 2 3 4 6 8 10]
        """:
            #=======================================================
            let aParallel {.used.} = popAttr("parallel")

            when not defined(WEB):
                if not aParallel.isNil:
                    if (getAttr("first") != VNULL) or (getAttr("last") != VNULL):
                        Error_IncompatibleAttributes(currentBuiltinName, ".parallel & .first/.last")

            var elemLimit = -1

            let onlyFirst =
                if checkAttr("first"):
                    if isTrue(aFirst): elemLimit = 1
                    else:
                        requireNormalInteger(aFirst)
                        elemLimit = aFirst.i
                    true
                else: false

            let onlyLast =
                if checkAttr("last"):
                    if isTrue(aLast): elemLimit = 1
                    else:
                        requireNormalInteger(aLast)
                        elemLimit = aLast.i
                    true
                else: false

            var stoppedAt = -1
            var filteredItems = 0

            doIterate({AcceptsLit, WithCap}, false, newBlock()):
                var res: ValueArray
                if onlyLast: reverseSrc()
            do:
                let popped = popResult(blockStop)
                if isFalse(popped):
                    res.add(captured)
                else:
                    if onlyFirst or onlyLast:
                        when captured is Value:
                            filteredItems += 1
                        else:
                            filteredItems += captured.len

                        if filteredItems >= elemLimit:
                            when captured is Value:
                                stoppedAt = indx+1
                            else:
                                stoppedAt = indx+captured.len
                            keepGoing = false
                            break
            do:
                if (onlyFirst or onlyLast) and stoppedAt < sourceLen and stoppedAt != -1:
                    res.add(tailFrom(stoppedAt))

                if onlyLast:
                    res.reverse()

                pushResult(newBlock(res))

    builtin "fold",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "reduce collection from the left using given action, returning the final accumulator",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object},
            "params"        : {Block,Null},
            "action"        : {Block,Bytecode}
        },
        attrs       = {
            "with"  : ({Literal},"use given index"),
            "seed"  : ({Any},"use specific seed value"),
            "right" : ({Logical},"perform right folding"),
            "scoped": ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Null,Nothing},
        example     = """
            fold 1..10 [x,y]-> x + y
            ; => 55 (1+2+3+4..)

            fold 1..10 .seed:1 [x,y][ x * y ]
            ; => 3628800 (10!)
            ..........
            fold 1..3 [x,y]-> x - y
            ; => -6

            fold.right 1..3 [x,y]-> x - y
            ; => 2
            ..........
            fold.seed:"0" to [:string] 1..5 [x,y] ->
                "(" ++ x ++ "+" ++ y ++ ")"
            ; => (((((0+1)+2)+3)+4)+5)

            fold.right.seed:"0" to [:string] 1..5 [x,y] ->
                "(" ++ x ++ "+" ++ y ++ ")"
            ; => (1+(2+(3+(4+(5+0)))))
            ..........
            fold 1..10 [x y z] [
                print [x y z]
                x + z - y
            ]
            ; 0 1 2
            ; 1 3 4
            ; 2 5 6
            ; 3 7 8
            ; 4 9 10
            ; => 5
            ..........
            fold.with:'i 1..5 [x y][
                print [i x y]
                i * x+y
            ]
            ; 0 0 1
            ; 1 0 2
            ; 2 2 3
            ; 3 10 4
            ; 4 42 5
            ; => 188
        """:
            #=======================================================
            let rollingRight = hadAttr("right")
            let hasSeed = checkAttr("seed")

            # we need (at least) one param for the accumulator & one for the item
            let foldParams = (if yKind == Block: y.a.len else: 0)
            if unlikely(foldParams < 2):
                Error_IncompatibleBlockSize("fold", foldParams, "at least 2 params")

            doIterate({IsRolling}, false, newBlock()):
                var res: Value
                if rollingRight: reverseSrc()
                if hasSeed:
                    res = aSeed
                else:
                    let firstElem {.cursor.} = firstSrcElem()
                    res = case firstElem.kind
                        of Char, String: newString("")
                        of Floating    : newFloating(0.0)
                        of Block       : newBlock()
                        else           : I0
            do:
                res = popResult(blockStop)
            do:
                pushResult(res)

    builtin "gather",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "group items in collection by value returned from given action, returning a dictionary",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "action"        : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "parallel"  : ({Logical,Integer},"compute keys concurrently; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Dictionary,Nothing},
        example     = """
            print gather [1 2 3 4 5 6] 'x [
                x % 2
            ]
            ; [1:[1 3 5] 0:[2 4 6]]

            print gather ["New York" "Washington" "Minnesota" "Montana" "New Hampshire" "New Mexico"] 'x [
                size x
            ]
            ; [8:[New York] 10:[Washington New Mexico] 9:[Minnesota] 7:[Montana] 13:[New Hampshire]]
            ..........
            gather.with:'i ["one" "two" "three" "four"] 'x -> i%2
            ; [0:[one three] 1:[two four]]
        """:
            #=======================================================
            let aParallel {.used.} = popAttr("parallel")
            doIterate({AcceptsLit, WithCap}, false, newDictionary()):
                var res = initOrderedTable[string,Value]()
            do:
                let popped = $(popResult(blockStop))
                discard res.hasKeyOrPut(popped, newBlock())
                res[popped].a.add(captured)
            do:
                pushResult(newDictionary(res))

    builtin "loop",
        alias       = unaliased,
        op          = opLoop,
        rule        = PrefixPrecedence,
        description = "iterate through collection, executing given block for each item",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Store,Binary},
            "params"        : {Literal,Block,Null},
            "action"        : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "forever"   : ({Logical},"cycle through collection infinitely"),
            "parallel"  : ({Logical,Integer},"run each item in its own cooperative fiber; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Nothing},
        example     = """
            loop [1 2 3] 'x [
                print x
            ]
            ; 1
            ; 2
            ; 3
            ..........
            loop 1..3 [x][
                print ["x =>" x]
            ]
            ; x => 1
            ; x => 2
            ; x => 3
            ..........
            loop [A a B b C c] [x y][
                print [x "=>" y]
            ]
            ; A => a
            ; B => b
            ; C => c
            ..........
            user: #[
                name: "John"
                surname: "Doe"
            ]

            loop user [k v][
                print [k "=>" v]
            ]
            ; name => John
            ; surname => Doe
            ..........
            loop.with:'i ["zero" "one" "two"] 'x [
                print ["item at:" i "=>" x]
            ]
            ; 0 => zero
            ; 1 => one
            ; 2 => two
            ..........
            total: 0
            loop.scoped 1..3 'x [         ; nothing in there gets out
                total: total + x
                print total
            ]
            ; 1
            ; 2
            ; 3
            print total                   ; 0
            ..........
            loop.forever [1 2 3] => print
            ; 1 2 3 1 2 3 1 2 3 ...
        """:
            #=======================================================
            let doForever = hadAttr("forever")
            let aParallel {.used.} = popAttr("parallel")
            when not defined(WEB):
                if doForever and (not aParallel.isNil):
                    Error_IncompatibleAttributes(currentBuiltinName, ".parallel & .forever")
            if doForever:
                doIterate(set[IterCap]({}), true, nil):
                    discard
                do:
                    discard
                do:
                    discard
            else:
                doIterate(set[IterCap]({}), false, nil):
                    discard
                do:
                    discard
                do:
                    discard

    builtin "map",
        alias       = unaliased,
        op          = opMap,
        rule        = PrefixPrecedence,
        description = "map items in collection to values returned from given action",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Binary,Literal},
            "params"        : {Literal,Block,Null},
            "action"        : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "parallel"  : ({Logical,Integer},"run each item in its own cooperative fiber; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Nothing},
        example     = """
            print map 1..5 [x][
                2*x
            ]
            ; 2 4 6 8 10
            ..........
            arr: 1..5
            map 'arr 'x -> 2*x
            print arr
            ; 2 4 6 8 10
            ..........
            map 1..6 [x y][
                print ["mapping" x "and" y "->" x+y]
                x+y
            ]
            ; mapping 1 and 2 -> 3
            ; mapping 3 and 4 -> 7
            ; mapping 5 and 6 -> 11
            ; => [3 7 11]
            ..........
            map.with:'i ["one" "two" "three" "four"] 'x [
                (even? i)? -> upper x -> x
            ]
            ; => ["ONE" "two" "THREE" "four"]
            ..........
            ; .parallel, fan out one cooperative fiber per item.
            ; Bare flag = unbounded; integer = sliding-window cap.
            results: map.parallel 1..5 'x [ pause 100 x*2 ]
            ; 5 fibers run concurrently; ~100ms total instead of ~500ms
            ; ⚠ each fiber gets a SHALLOW COPY of parent symbols;
            ; writes don't leak back. Return values; don't mutate
            ; outer state inside the body.
        """:
            #=======================================================
            let aParallel {.used.} = popAttr("parallel")
            doIterate({AcceptsLit, WithCounter}, false, newBlock()):
                # not every iteration gives us a value (e.g. after a `continue`)
                # & the source may be infinite: so, its size is only a hint
                var res: ValueArray = newSeqOfCap[Value](if sourceLen == InfiniteRange: 0 else: sourceLen)
            do:
                res.add(popResult(blockStop))
            do:
                pushResult(newBlock(res))

    builtin "maximum",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get item in collection with maximum value returned from given action",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "action"        : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "value"     : ({Logical},"also include predicate values"),
            "parallel"  : ({Logical,Integer},"extract keys concurrently; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Nothing},
        example     = """
            maximum 1..10 'x -> size factors.prime x
            ; => 8
            ; 8 has the maximum number of 
            ; prime factors: 2, 2, 2 (3)
            ..........
            maximum.value 1..10 'x -> size factors.prime x
            ; => [8 3]
        """:
            #=======================================================
            let withValue = hadAttr("value")
            let aParallel {.used.} = popAttr("parallel")

            doIterate({AcceptsLit, WithCap}, false, VNULL):
                var selected: ValueArray
                var maxVal: Value = VNULL
            do:
                let popped = popResult(blockStop)
                if selected.len == 0 or popped > maxVal:
                    maxVal = popped
                    when captured is Value:
                        selected = @[move captured]
                    else:
                        selected = move captured
            do:
                if selected.len == 1:
                    if withValue:
                        pushResult(newBlock(@[selected[0], maxVal]))
                    else:
                        pushResult(selected[0])
                else:
                    if withValue:
                        pushResult(newBlock(@[newBlock(selected), maxVal]))
                    else:
                        pushResult(newBlock(selected))

    builtin "minimum",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get item in collection with minimum value returned from given action",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "action"        : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "value"     : ({Logical},"also include predicate values"),
            "parallel"  : ({Logical,Integer},"extract keys concurrently; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Nothing},
        example     = """
            minimum [4 17 20] 'x -> size factors.prime x
            ; => 17
            ; 17 has the minimum number of 
            ; prime factors: 17 (1)
            ..........
            minimum.value [4 17 20] 'x -> size factors.prime x
            ; => [17 1]
        """:
            #=======================================================
            let withValue = hadAttr("value")
            let aParallel {.used.} = popAttr("parallel")

            doIterate({AcceptsLit, WithCap}, false, VNULL):
                var selected: ValueArray
                var minVal: Value = VNULL
            do:
                let popped = popResult(blockStop)
                if selected.len == 0 or popped < minVal:
                    minVal = popped
                    when captured is Value:
                        selected = @[move captured]
                    else:
                        selected = move captured
            do:
                if selected.len == 1:
                    if withValue:
                        pushResult(newBlock(@[selected[0], minVal]))
                    else:
                        pushResult(selected[0])
                else:
                    if withValue:
                        pushResult(newBlock(@[newBlock(selected), minVal]))
                    else:
                        pushResult(newBlock(selected))

    # TODO(Iterators\select) should `.first` & `.last` return just one element?
    #  Right now, they both return a block with this one element inside. 
    #  The original idea was that since `.first` can either be a switch-type of 
    #  attribute or an attributeLabel (that is: taking an argument), it would
    #  make sense to always return a block for consistency.
    # 
    #  The problem is that having to do something like `first select.first ...`
    #  seems a bit redundant.
    #
    #  P.S. This is totally *not* the case for `filter` which does something
    #  different altogether...
    #  labels: library, enhancement
    builtin "select",
        alias       = unaliased,
        op          = opSelect,
        rule        = PrefixPrecedence,
        description = "get items in collection that satisfy given condition",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object,Literal},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "first"     : ({Logical,Integer},"only return first element/s"),
            "last"      : ({Logical,Integer},"only return last element/s"),
            "n"         : ({Integer},"only return n-th element"),
            "parallel"  : ({Logical,Integer},"evaluate the predicate concurrently; integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Block,Any,Nothing},
        example     = """
            print select 1..10 [x][
                even? x
            ]
            ; 2 4 6 8 10
            ..........
            arr: 1..10
            select 'arr 'x -> even? x
            print arr
            ; 2 4 6 8 10
            ..........
            select [1 1 2 3 5 8 13 21] [x y]-> odd? x+y
            ; => [2 3 5 8]
            ..........
            select.with:'i ["zero" "one" "two" "three" "four" "five"] []-> even? i
            ; => ["zero" "two" "four"]
            ..........
            select.first 1..10 => odd?
            => [1]

            select.first:3 1..10 => odd?
            => [1 3 5]
            ..........
            select.last 1..10 => odd?
            => [9]

            select.last:3 1..10 => odd?
            => [5 7 9]
        """:
            #=======================================================
            let aParallel {.used.} = popAttr("parallel")

            when not defined(WEB):
                if not aParallel.isNil:
                    if (getAttr("first") != VNULL) or (getAttr("last") != VNULL) or (getAttr("n") != VNULL):
                        Error_IncompatibleAttributes(currentBuiltinName, ".parallel & .first/.last/.n")

            var elemLimit = -1

            let onlyFirst =
                if checkAttr("first"):
                    if isTrue(aFirst): elemLimit = 1
                    else:
                        requireNormalInteger(aFirst)
                        elemLimit = aFirst.i
                    true
                else: false

            let onlyLast =
                if checkAttr("last"):
                    if isTrue(aLast): elemLimit = 1
                    else:
                        requireNormalInteger(aLast)
                        elemLimit = aLast.i
                    true
                else: false

            var nth = -1
            let onlyN =
                if checkAttr("n"):
                    requireNormalInteger(aN)
                    nth = aN.i
                    true
                else: false

            var found: int = 0

            doIterate({AcceptsLit, WithCap}, false, newBlock()):
                var res: ValueArray
                if onlyLast: reverseSrc()
            do:
                if isTrue(popResult(blockStop)):
                    if likely(not onlyN):
                        res.add(captured)

                        if onlyFirst or onlyLast:
                            if res.len >= elemLimit:
                                keepGoing = false
                                break
                    else:
                        found += 1
                        if found == nth:
                            when captured is ValueArray:
                                if captured.len == 1:
                                    push(captured[0])
                                else:
                                    push(newBlock(captured))
                            else:
                                push(captured)
                            return
            do:
                if onlyLast:
                    res.reverse()

                if unlikely(onlyN): push(VNULL)
                else:
                    pushResult(newBlock(res))

    #----------------------------
    # Predicates
    #----------------------------

    builtin "every?",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if every item in collection satisfies given condition",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "parallel"  : ({Logical,Integer},"evaluate the predicate concurrently; first `false` decides and cancels the rest. integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Logical},
        example     = """
            if every? [2 4 6 8] 'x [even? x]
                -> print "every number is an even integer"
            ; every number is an even integer
            ..........
            print every? 1..10 'x -> x < 11
            ; true
            ..........
            print every? 1..10 [x y]-> 20 > x+y
            ; true
            ..........
            print every? [2 3 5 7 11 14] 'x [prime? x]
            ; false
            ..........
            print every?.with:'i ["one" "two" "three"] 'x -> 4 > (size x)-i
            ; true
        """:
            #=======================================================
            when not defined(WEB):
                block:
                    let aParallel = popAttr("parallel")
                    if not aParallel.isNil:
                        if aParallel.kind notin tParallel:
                            Error_InvalidValue(currentBuiltinName, ".parallel:", Dumper(aParallel), ":logical or a positive :integer")
                        prepareIteration(doesAcceptLiterals=false)
                        fetchIterableItemsForParallel(VTRUE)
                        parallelShortCircuit( answerOnHit=VFALSE, defaultAnswer=VTRUE):
                            isFalse(pBodyResult)

            doIterate(set[IterCap]({}), false, VTRUE):
                discard
            do:
                if isFalse(popResult(blockStop)):
                    push(VFALSE)
                    return
            do:
                push(VTRUE)

    builtin "some?",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if any of collection's items satisfy given condition",
        args        = {
            "collection"    : {Integer,String,Block,Range,Inline,Dictionary,Object},
            "params"        : {Literal,Block,Null},
            "condition"     : {Block,Bytecode}
        },
        attrs       = {
            "with"      : ({Literal},"use given index"),
            "parallel"  : ({Logical,Integer},"evaluate the predicate concurrently; first `true` decides and cancels the rest. integer caps the number of in-flight fibers"),
            "scoped"    : ({Logical},"whatever the block sets stays in there - every time, from scratch")
        },
        returns     = {Logical},
        example     = """
            if some? [1 3 5 6 7] 'x [even? x]
                -> print "at least one number is an even integer"
            ; at least one number is an even integer
            ..........
            print some? 1..10 'x -> x > 9
            ; true
            ..........
            print some? [4 6 8 10] 'x [prime? x]
            ; false
            ..........
            print some? 1..10 [x y]-> 15 < x+y
            ; true
            ..........
            print some? [2 4 6 9] 'x [prime? x]
            ; true
            ..........
            print some?.with:'i ["three" "two" "one" "four" "five"] 'x -> i >= size x
            ; true
        """:
            #=======================================================
            when not defined(WEB):
                block:
                    let aParallel = popAttr("parallel")
                    if not aParallel.isNil:
                        if aParallel.kind notin tParallel:
                            Error_InvalidValue(currentBuiltinName, ".parallel:", Dumper(aParallel), ":logical or a positive :integer")
                        prepareIteration(doesAcceptLiterals=false)
                        fetchIterableItemsForParallel(VFALSE)
                        parallelShortCircuit( answerOnHit=VTRUE, defaultAnswer=VFALSE):
                            isTrue(pBodyResult)

            doIterate(set[IterCap]({}), false, VFALSE):
                discard
            do:
                if isTrue(popResult(blockStop)):
                    push(VTRUE)
                    return
            do:
                push(VFALSE)
