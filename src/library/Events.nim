#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Events.nim
#=======================================================

## The main Events module
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

# Dispatcher + signal hooks unusable on JS; gate the machinery.
when not defined(WEB):
    import algorithm
    import asyncdispatch
    import os
    import sequtils
    import std/exitprocs
    import tables

    when not defined(windows):
        import posix

    import vm/values/custom/[vevent, vtask, verror]

when not defined(WEB):
    import helpers/parallelism
    import vm/checks
    import vm/errors
    import vm/lib
    import vm/exec

#=======================================
# Variables
#=======================================

when not defined(WEB):
    type
        EventHandler = object
            param: string   ## empty string means "no payload binding"
            body: Value     ## raw block; executed via `execUnscoped`

        Subscription = object
            id: int         ## unique id for this registration; surfaced via `on.id` and used by `off id`
            once: bool      ## if true, drop from subscribers after the next fire
            handler: EventHandler

    # Subscribers keyed by event name.
    var subscribers: Table[string, seq[Subscription]]
    var nextSubscriberId: int = 0

    # How many `.unique` events, so far
    var uniqueEvents: int = 0

    # Child-side outbound emit file (`ARTURO_EVENT_FILE`). Nil on top-level VM.
    var emitChannel: File = nil

    # Flips inbound tail's `alive` to false during `BeforeExit` drain.
    var shuttingDown: bool = false

#=======================================
# Helpers
#=======================================

when not defined(WEB):
    proc dispatchEvent(name: string, payload: Value) {.gcsafe.}

    proc runHandler(handler: EventHandler, payload: Value) =
        ## Run handler, reporting any errors:
        ## whatever got interrupted just carries on
        let callerLine = CurrentLine
        let stop = SP
        try:
            if handler.param.len > 0:
                putSym(handler.param, payload)
            execUnscoped(handler.body)
        except CatchableError as e:
            showError(toVError(e))
        finally:
            # nothing it leaves behind is of any use to
            # whatever got interrupted (an error's leftovers included)
            dropUntil(stop)
            CurrentLine = callerLine

    proc enqueueEmit(handler: EventHandler, payload: Value) =
        ## Schedule handler on next dispatcher tick (avoids reentrancy).
        let cap = handler
        let pay = payload
        sleepAsync(0).addCallback(proc() {.gcsafe.} =
            {.cast(gcsafe).}:
                runHandler(cap, pay)
        )

    proc initEmitChannel() =
        let path = getEnv("ARTURO_EVENT_FILE")
        if path.len == 0: return
        try:
            var f: File
            if open(f, path, fmAppend):
                emitChannel = f
        except CatchableError:
            discard

    proc initInboundChannel() =
        let path = getEnv("ARTURO_EVENT_INBOUND")
        if path.len == 0: return
        asyncCheck tailEventChannel(path,
            proc(): bool {.gcsafe.} = not shuttingDown)

    proc dispatchEvent(name: string, payload: Value) {.gcsafe.} =
        ## Enqueue each subscriber for `name` on next tick. Shared by
        ## `emit` and OS-signal hooks (CtrlC etc.).
        {.cast(gcsafe).}:
            if subscribers.hasKey(name):
                var oneShotIds: seq[int]
                for sub in subscribers[name]:
                    enqueueEmit(sub.handler, payload)
                    if sub.once:
                        oneShotIds.add(sub.id)
                if oneShotIds.len > 0:
                    var keep: seq[Subscription]
                    for sub in subscribers[name]:
                        if sub.id notin oneShotIds:
                            keep.add(sub)
                    subscribers[name] = keep
            wakeEventWaiters(name, payload)

    proc takesValue(obj: Value): bool =
        ## Does its `event` magic method want to know about values,
        ## too - as in `on.held: 2 button [...]`?
        let meth = obj.proto.content.getOrDefault($EventM, nil)
        # (the first one is always `this`)
        (not meth.isNil) and meth.kind == Method and meth.marity > 2

    proc eventFrom(obj: Value, what: Value, given: Value): Value =
        ## The event the object has for given name (or `null`: for no name
        ## at all) & value - or `nil`, if there's none: whatever its `event`
        ## magic method gives back
        let stop = SP
        if obj.magic.fetch(EventM):
            mgk(if obj.takesValue(): @[obj, what, given] else: @[obj, what])
        result = if SP > stop: stack.pop() else: VNULL
        dropUntil(stop)

        if result.kind == Null: return nil
        if result.kind != Event:
            Error_CannotConvert(dumped(obj), "event", "The object's `event` magic method has to return an :event - or null, if there's no such event")

    proc eventsFrom(obj: Value): ValueArray =
        ## The events of an object that `on` or `off` are about:
        ## that's what the attributes are for, e.g. `on.pressed button [...]`
        ##
        ## **Hint:** The names it doesn't know are left where they are. They
        ## may not even be ours, but some function's that hasn't read them
        ## yet. If they are, there will be a warning - as for any other call
        let withValues = obj.takesValue()
        var names: seq[string]
        for name, given in Attrs:
            if withValues or (given.kind == Logical and given.b == True):
                names.add(name)
        names.sort()

        # (they're not for whatever the method calls)
        let pending = Attrs
        emptyAttrs()
        var known: seq[string]
        try:
            for name in names:
                let found = eventFrom(obj, newLiteral(name), pending[name])
                if not found.isNil:
                    known.add(name)
                    result.add(found)
            if known.len == 0:
                let found = eventFrom(obj, VNULL, VNULL)
                if found.isNil:
                    Error_CannotConvert(dumped(obj), "event", "Which one of its events? (e.g. `on.changed ...`)")
                result.add(found)
        finally:
            Attrs = pending
            for name in known: Attrs.del(name)

    proc drainDispatcher() {.gcsafe.} =
        ## Run pending handlers for a bounded number of ticks. Bounded,
        ## since long-lived registrations (e.g. a `serve` listener and
        ## its periodic timer) keep the dispatcher non-empty forever.
        {.cast(gcsafe).}:
            var ticks = 0
            try:
                while hasPendingOperations() and ticks < 100:
                    poll(0)
                    inc ticks
            except CatchableError:
                discard

# TODO(Events): per-handler unsubscribe via `on`-returned handles.

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =
    when not defined(WEB):

        initEmitChannel()
        setInboundEventDispatcher(dispatchEvent)
        initInboundChannel()

        #----------------------------
        # Functions
        #----------------------------

        builtin "event",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "create a new event with given name",
            args        = {
                "name"  : {Literal,String}
            },
            attrs       = {
                "unique"    : ({Logical},"make it different from any other event - even if they have the same name")
            },
            returns     = {Event},
            example     = """
            DataReady: event 'dataReady
            ; => <event>(dataReady)
            ..........
            ; events with the same name are the same event...
            print (event 'click) = event 'click                 ; true

            ; ...unless they're unique
            mine: event.unique 'click
            yours: event.unique 'click
            print mine = yours                                  ; false
            """:
                #=======================================================
                if hadAttr("unique"):
                    # (with the process too: events travel between them)
                    inc uniqueEvents
                    push newEvent(x.s & "#" & $getCurrentProcessId() & "-" & $uniqueEvents)
                else:
                    push newEvent(x.s)

        builtin "on",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "register a handler block to fire whenever given event or task settles - or whenever something happens to given object",
            args        = {
                "target" : {Event,Task,Object},
                "action" : {Block,Bytecode}
            },
            attrs       = {
                "with"      : ({Literal},"bind the emitted payload (or task result) to given symbol inside the handler"),
                "done"      : ({Logical},"with `:task`: fire only when the task ends successfully"),
                "failed"    : ({Logical},"with `:task`: fire only when the task ends with an error"),
                "cancelled" : ({Logical},"with `:task`: fire only when the task ends by cancellation"),
                "finished"  : ({Logical},"with `:task`: fire on any termination (default)"),
                "id"        : ({Logical},"return an :integer id identifying this registration (for use with `off`)"),
                "once"      : ({Logical},"with `:event` or `:object`: auto-remove the handler after its first fire")
            },
            returns     = {Nothing,Integer},
            example     = """
            DataReady: event 'dataReady
            on.with:'payload DataReady [ print ["got:" payload] ]
            ..........
            on CtrlC [ print "graceful shutdown..." ]
            ..........
            ; task callbacks
            t: do.async [pause 200 42]
            on.done.with:'r t [ print ["ok:" r] ]
            on.failed.with:'e t [ print ["fail:" e] ]
            ..........
            on.once DataReady [ print "fires once" ]
            ..........
            ; objects may have events, too: it's their `event` magic
            ; method that says which one is meant (or null: none)
            define :button [
                init: method [][
                    this\pressed: event.unique 'pressed
                    this\released: event.unique 'released
                ]
                event: method [what][
                    case what [
                        'pressed  -> this\pressed
                        'released -> this\released
                        any       -> null
                    ]
                ]
                press: method [][ emit this\pressed ]
            ]

            knob: to :button []!
            on.pressed knob [ print "hello!" ]
            on.pressed.released knob [ print "one or the other" ]
            knob\press
            ..........
            ; names may come with a value, too: it's what the method's
            ; second parameter is for (`true`, if there's none)
            define :clock [
                init: method [][ this\alarms: #[] ]
                event: method [what value][
                    if what <> 'at -> return null
                    ; (the same value? then, it's the same event)
                    unless key? this\alarms value ->
                        this\alarms\[value]: event.unique 'at
                    this\alarms\[value]
                ]
            ]

            wall: to :clock []!
            on.at: "07:00" wall [ print "wake up!" ]
            off.at: "07:00" wall
            """:
                #=======================================================
                var handler = EventHandler(body: y)
                if checkAttr("with"):
                    handler.param = aWith.s

                inc nextSubscriberId
                let subId = nextSubscriberId
                let sub = Subscription(id: subId, once: hadAttr("once"), handler: handler)

                if xKind == Event:
                    subscribers.mgetOrPut(x.evt.name, @[]).add(sub)
                elif xKind == Object:
                    if not x.magic.hasKey(EventM):
                        showWrongArgumentTypeError(currentBuiltinName, 0, [x], {"target": {Event,Task}, "action": {Block,Bytecode}})
                    # (the same id for all of them: it's a single registration)
                    for evt in eventsFrom(x):
                        subscribers.mgetOrPut(evt.evt.name, @[]).add(sub)
                else:
                    # `:task` callbacks. Modes filter which terminations
                    # the handler fires on; `.finished` (the default)
                    # fires for any outcome.
                    let mode =
                        if hadAttr("done"): "done"
                        elif hadAttr("failed"): "failed"
                        elif hadAttr("cancelled"): "cancelled"
                        else:
                            discard hadAttr("finished")
                            "finished"
                    let cap = handler
                    let tsk = x.tsk
                    let target = x
                    target.tsk.future.addCallback(proc(fin: Future[Value]) {.gcsafe.} =
                        {.cast(gcsafe).}:
                            var state: string
                            var payload: Value
                            if fin.failed:
                                if tsk.state == taskCancelled:
                                    state = "cancelled"
                                    payload = VNULL
                                else:
                                    tsk.state = taskFailed
                                    state = "failed"
                                    payload = newError(RuntimeErr, fin.error.msg)
                            elif tsk.state == taskCancelled:
                                # cancellation may surface as a successful
                                # `VNULL` rather than a raised future
                                # (subprocess case, see helpers/parallelism)
                                state = "cancelled"
                                payload = VNULL
                            else:
                                if tsk.state == taskPending:
                                    tsk.state = taskDone
                                state = "done"
                                payload = fin.read()

                            if mode == "finished" or mode == state:
                                # Fire synchronously (we're already inside
                                # the future's dispatcher callback).
                                runHandler(cap, payload)
                    )

                if hadAttr("id"):
                    push newInteger(subId)

        builtin "emit",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "fire given event, scheduling each registered handler on the next dispatcher tick",
            args        = {
                "event"   : {Event}
            },
            attrs       = {
                "with"    : ({Any},"pass given value as the event's payload")
            },
            returns     = {Nothing},
            example     = """
            DataReady: event 'dataReady
            on.with:'p DataReady [ print ["got:" p] ]
            emit.with: "hello" DataReady
            ; → got: hello   (fires on next dispatcher tick)
            ..........
            ; no payload, just emit:
            emit CtrlC
            """:
                #=======================================================
                let payload =
                    if checkAttr("with"): aWith
                    else: VNULL
                dispatchEvent(x.evt.name, payload)
                # Built-in events stay local; user events propagate cross-process.
                let isBuiltIn = x.evt.name in [
                    "CtrlC", "BeforeExit", "SigTerm", "SigHup"
                ]
                if not isBuiltIn:
                    if not emitChannel.isNil:
                        # child → parent: 2-line record (name + codified payload)
                        try:
                            emitChannel.writeLine(x.evt.name)
                            emitChannel.writeLine(codify(payload, safeStrings = true))
                            emitChannel.flushFile()
                        except IOError:
                            discard
                    else:
                        # Parent → all live children. Same two-line wire
                        # format. No-op when there are no live children.
                        broadcastToChildren(x.evt.name, codify(payload, safeStrings = true))

        builtin "off",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "remove registered handler(s), either every handler for given event (or given object's one), or the one with given id",
            args        = {
                "target" : {Event,Integer,Object}
            },
            attrs       = NoAttrs,
            returns     = {Nothing},
            example     = """
            E: event 'tick
            on E [ print "tick!" ]
            emit E
            off E
            emit E   ; → no-op; nothing prints
            ..........
            ; per-handler removal via the id `on.id` returns:
            id: on.id E [ print "first" ]
            on E [ print "second" ]
            off id          ; drops only the "first" handler
            emit E          ; → second
            ..........
            ; for an object with events
            off.pressed knob
            """:
                #=======================================================
                if xKind == Event:
                    subscribers.del(x.evt.name)
                elif xKind == Object:
                    if not x.magic.hasKey(EventM):
                        showWrongArgumentTypeError(currentBuiltinName, 0, [x], {"target": {Event,Integer}})
                    for evt in eventsFrom(x):
                        subscribers.del(evt.evt.name)
                else:
                    # per-handler removal by id (linear scan): there may be
                    # more than one, e.g. after `on.id.pressed.released`
                    requireNormalInteger(x)
                    let targetId = x.i
                    for subs in subscribers.mvalues:
                        subs.keepItIf(it.id != targetId)

        #----------------------------
        # Predicates
        #----------------------------

        builtin "listening?",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if there's any handler for given event - or anybody waiting for it",
            args        = {
                "event" : {Event}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            E: event 'tick
            print listening? E          ; false
            on E [ print "tick!" ]
            print listening? E          ; true
            ..........
            ; no need to prepare something, if nobody wants it
            if listening? E -> emit.with: read "big.txt" E
            """:
                #=======================================================
                push newLogical(subscribers.getOrDefault(x.evt.name).len > 0 or isAwaited(x.evt.name))

        #----------------------------
        # Constants
        #----------------------------

        constant "CtrlC",
            alias       = unaliased,
            description = "built-in event fired when the user presses Ctrl+C":
                newEvent("CtrlC")

        constant "BeforeExit",
            alias       = unaliased,
            description = "built-in event fired just before the program exits":
                newEvent("BeforeExit")

        constant "SigTerm",
            alias       = unaliased,
            description = "built-in event fired on a SIGTERM signal (POSIX only)":
                newEvent("SigTerm")

        constant "SigHup",
            alias       = unaliased,
            description = "built-in event fired on a SIGHUP signal (POSIX only)":
                newEvent("SigHup")

        # POSIX-only: catch SIGTERM / SIGHUP and dispatch the matching
        # event before letting the process exit. Strictly speaking, the
        # signal-handler context is async-unsafe and `addCallback` /
        # `dispatchEvent` are not signal-safe, but in practice the
        # handler is short and the alternative (a polled flag) needs a
        # main loop Arturo doesn't have. We drain inline so the user's
        # handler actually gets to run before `quit`. Exit codes follow
        # the conventional `128 + signum`.
        when not defined(windows):
            signal(SIGTERM, proc(s: cint) {.noconv.} =
                {.cast(gcsafe).}:
                    dispatchEvent("SigTerm", VNULL)
                    drainDispatcher()
                    quit(128 + int(SIGTERM))
            )

            signal(SIGHUP, proc(s: cint) {.noconv.} =
                {.cast(gcsafe).}:
                    dispatchEvent("SigHup", VNULL)
                    drainDispatcher()
                    quit(128 + int(SIGHUP))
            )

        # Process exit → emit `BeforeExit`, drain dispatcher (bounded).
        addExitProc(proc() {.noconv.} =
            {.cast(gcsafe).}:
                shuttingDown = true
                dispatchEvent("BeforeExit", VNULL)
                drainDispatcher()
        )

        # SIGINT → emit `CtrlC`, drain (Nim invokes hook at safe point).
        # In the REPL, just stop whatever is running & get back to the prompt.
        setControlCHook(proc() {.noconv.} =
            {.cast(gcsafe).}:
                if IsRepl:
                    Interrupted = true
                    return
                dispatchEvent("CtrlC", VNULL)
                drainDispatcher()
                quit(128 + 2)   # SIGINT
        )

        # Pre-bound built-in events (`BeforeExit`, `SigTerm`, `SigHup`)
        # and the OS hooks that fire them land in follow-up commits;
        # see EVENT_NOTES.md.
