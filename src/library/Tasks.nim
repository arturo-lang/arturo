#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Tasks.nim
#=======================================================

## The main Tasks module
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

# `asyncdispatch` unusable on JS; gate the whole module.
when not defined(WEB):
    import asyncdispatch
    import times

    import helpers/parallelism as ParallelismHelper

    import vm/values/custom/[vevent, vtask, verror]

when not defined(WEB):
    import vm/errors
    import vm/lib

#=======================================
# Definitions
#=======================================

when not defined(WEB):
    template timeoutMsOf(v: Value): int = ParallelismHelper.timeoutMsOf(v)

proc defineModule*(moduleName: string) =
    when not defined(WEB):

        #----------------------------
        # Functions
        #----------------------------

        builtin "standby",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "keep the program running, and handle whatever happens - until there are no more tasks left",
            args        = NoArgs,
            attrs       = NoAttrs,
            returns     = {Nothing},
            example     = """
            loop ["one" "two" "three"] 'name [
                t: do.async [ pause random 100 500  name ]
                on.with: 'result t [ print [result "is ready"] ]
            ]
            standby
            print "that's all"
            ..........
            ; also for tasks that start other tasks:
            ; no need to know how many there will be
            visit: $[page][
                t: read.async page
                on.done.with: 'content t [
                    loop linksIn content 'link -> visit link
                ]
            ]
            visit "https://example.com"
            standby
            """:
                #=======================================================
                if unlikely(ParallelismHelper.insideTask()):
                    Error_NotInsideTask("standby")
                ParallelismHelper.runUntilNoTasksLeft()

        builtin "wait",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "block until given task is finished - or given event is emitted - and return its result",
            args        = {
                "task"  : {Task,Event,Block}
            },
            attrs       = {
                "all"     : ({Logical},"wait for all tasks in the given block to settle and return their results in order"),
                "first"   : ({Logical},"wait for the first task in the given block to settle and return its result; the others are left running"),
                "any"     : ({Integer},"wait for the first N tasks in the given block to settle and return their results in completion order"),
                "cancel"  : ({Logical},"with `.first` or `.any`: cancel the remaining (still-pending) tasks once enough have settled"),
                "timeout" : ({Integer,Quantity},"give up waiting after the given duration (ms by default; accepts time `:quantity` like ``2`s``); returns an `:error` value on timeout")
            },
            returns     = {Any,Block},
            example     = """
            t: request.async "https://example.com" #[]
            data: wait t
            ..........
            ; fan-out: settle all
            tasks: map urls 'u -> request.async u #[]
            results: wait.all tasks
            ..........
            ; settle for first N (completion order)
            top3: wait.any: 3 tasks
            top3: wait.any.cancel: 3 tasks       ; abort remaining
            ..........
            ; wait for an event: we get its payload
            data: wait DataReady
            data: wait.timeout: 5`s DataReady    ; ...or an :error, if it takes too long
            """:
                #=======================================================
                # (.all, .first & .any with a single task: as a block of one)
                let ts = if xKind == Task and Attrs.len > 0: newBlock(@[x]) else: x

                if xKind == Event:
                    push ParallelismHelper.waitForEvent(x.evt.name,
                        if checkAttr("timeout"): timeoutMsOf(aTimeout) else: -1)
                elif (hadAttr("all")):
                    # block until each task settles, return values in input order
                    for t in ts.a:
                        if unlikely(t.kind != Task):
                            showWrongValueTypeError(currentBuiltinName, t, "", {Task})
                    var resolved: ValueArray = newSeq[Value](ts.a.len)
                    let hasDeadline = checkAttr("timeout")
                    let deadline =
                        if hasDeadline: epochTime() + timeoutMsOf(aTimeout) / 1000
                        else: 0.0
                    for i, t in ts.a.pairs:
                        if hasDeadline:
                            let remainingMs = max(0, int((deadline - epochTime()) * 1000))
                            if not ParallelismHelper.coopWait ParallelismHelper.settledWithin(t.tsk.future, remainingMs):
                                resolved[i] = newError(RuntimeErr, "wait.all timed out")
                                continue
                        try:
                            let r = ParallelismHelper.coopWait t.tsk.future
                            if t.tsk.state == taskPending:
                                t.tsk.state = taskDone
                            resolved[i] = r
                        except CatchableError as e:
                            if t.tsk.state == taskCancelled:
                                resolved[i] = VNULL
                            else:
                                t.tsk.state = taskFailed
                                resolved[i] = ParallelismHelper.newTaskError(e)
                    push newBlock(resolved)
                elif (hadAttr("first")):
                    # first to settle wins (success or failure); `.cancel` aborts the rest
                    for t in ts.a:
                        if unlikely(t.kind != Task):
                            showWrongValueTypeError(currentBuiltinName, t, "", {Task})
                    let winner = newFuture[Value]("Tasks.waitFirst")
                    for t in ts.a:
                        let cap = t
                        cap.tsk.future.addCallback(proc(fin: Future[Value]) {.gcsafe.} =
                            {.cast(gcsafe).}:
                                if winner.finished: return
                                if fin.failed:
                                    if cap.tsk.state == taskCancelled:
                                        winner.complete(VNULL)
                                    else:
                                        cap.tsk.state = taskFailed
                                        let err = fin.error
                                        winner.complete(
                                            ParallelismHelper.newTaskError(err)
                                        )
                                else:
                                    if cap.tsk.state == taskPending:
                                        cap.tsk.state = taskDone
                                    winner.complete(fin.read())
                        )
                    if checkAttr("timeout"):
                        let timer = sleepAsync(timeoutMsOf(aTimeout))
                        timer.addCallback(proc() {.gcsafe.} =
                            {.cast(gcsafe).}:
                                if not winner.finished:
                                    winner.complete(newError(RuntimeErr, "wait.first timed out"))
                        )
                    let res = ParallelismHelper.coopWait winner
                    let killLosers = hadAttr("cancel")
                    for t in ts.a:
                        if t.tsk.state == taskPending and killLosers:
                            t.tsk.cancel()
                    push res
                elif (checkAttr("any")):
                    # block until first N settle, return values in completion order
                    requireNormalInteger(aAny)
                    let target = aAny.i
                    if target < 1:
                        Error_InvalidValue(currentBuiltinName, ".any:", Dumper(aAny), "a positive :integer")
                    if target > ts.a.len:
                        Error_InvalidValue(currentBuiltinName, ".any:", Dumper(aAny), "at most " & $(ts.a.len) & " (the number of tasks)")
                    for t in ts.a:
                        if unlikely(t.kind != Task):
                            showWrongValueTypeError(currentBuiltinName, t, "", {Task})
                    var collected: ValueArray = @[]
                    let sentinel = newFuture[Value]("Tasks.waitAny")
                    for t in ts.a:
                        let cap = t
                        cap.tsk.future.addCallback(proc(fin: Future[Value]) {.gcsafe.} =
                            {.cast(gcsafe).}:
                                if sentinel.finished: return
                                var resolved: Value
                                if fin.failed:
                                    if cap.tsk.state == taskCancelled:
                                        resolved = VNULL
                                    else:
                                        cap.tsk.state = taskFailed
                                        # Same `VError`-preservation as
                                        # `.first` / `.all`: in-process
                                        # fibers carry the real kind+hint;
                                        # subprocess fall back to `RuntimeErr`.
                                        let err = fin.error
                                        resolved = ParallelismHelper.newTaskError(err)
                                else:
                                    if cap.tsk.state == taskPending:
                                        cap.tsk.state = taskDone
                                    resolved = fin.read()
                                collected.add(resolved)
                                if collected.len >= target:
                                    sentinel.complete(VNULL)
                        )
                    discard ParallelismHelper.coopWait sentinel
                    let killLosers = hadAttr("cancel")
                    for t in ts.a:
                        if t.tsk.state == taskPending and killLosers:
                            t.tsk.cancel()
                    push newBlock(collected)
                elif xKind == Block:
                    Error_IncompatibleValueType(currentBuiltinName, valueKind(x), ":task - or a block of them, with `.all`, `.first` or `.any`")
                elif x.tsk.state == taskCancelled:
                    push VNULL
                else:
                    var timedOut = false
                    if checkAttr("timeout"):
                        let ms = timeoutMsOf(aTimeout)
                        if not ParallelismHelper.coopWait ParallelismHelper.settledWithin(x.tsk.future, ms):
                            timedOut = true
                    if timedOut:
                        push newError(RuntimeErr, "wait timed out")
                    else:
                        # Surface raises as `:error`; cancellation as `:null`.
                        try:
                            let res = ParallelismHelper.coopWait x.tsk.future
                            x.tsk.state = taskDone
                            push res
                        except CatchableError as e:
                            if x.tsk.state == taskCancelled:
                                push VNULL
                            else:
                                x.tsk.state = taskFailed
                                push (
                                    ParallelismHelper.newTaskError(e)
                                )

        builtin "cancel",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "abort given task if still pending",
            args        = {
                "task"  : {Task}
            },
            attrs       = NoAttrs,
            returns     = {Nothing},
            example     = """
            ; cancel a long-running task
            s: serve.async.silent.port: 9000 [
                GET "/" -> "hi"
            ]
            ..........
            pause 1000
            cancel s          ; actually kills the child process
            """:
                #=======================================================
                x.tsk.cancel()

        #----------------------------
        # Predicates
        #----------------------------

        builtin "failed?",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if given task ended in failure",
            args        = {
                "task"  : {Task}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            ; t: do.async [1 / 0]
            ; wait t
            ; failed? t   ; => true
            """:
                #=======================================================
                push newLogical(x.tsk.state == taskFailed)

        builtin "finished?",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if given task has finished (successfully, with error, or cancelled)",
            args        = {
                "task"  : {Task}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            ; (draft) poll a task without blocking
            ;
            ; t: request.async "https://example.com"
            ; while [not? finished? t][ pause 100 ]
            """:
                #=======================================================
                push newLogical(x.tsk.state != taskPending or x.tsk.future.finished)
