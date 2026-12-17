#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/globals.nim
#=======================================================

## VM globals & helpers.

#=======================================
# Libraries
#=======================================

import sequtils, sets, tables, unicode

import helpers/strings

import vm/[errors, symslots, values/value]
export symslots

#=======================================
# Globals
#=======================================

# TODO(VM/globals) Is there any way to actually avoid them altogether?
#  Having all these global variables is practical, but it actually causes problems when we end up wanting to work with multiple threads. An idea would be to add them as fields in a VM object, and pass this object around. But it would still need to be properly benchmark as it would - undoubtedly - add some serious overhead.
#  labels: vm, enhancement, benchmark, open discussion

type
    InlineShadow* = tuple[id: int32, prev: Value, stamp: uint64, serial: uint64]

var
    # symbols
    Syms* {.global.}        : SymSlots                      ## The symbol table: all the variables 
                                                            ## with their associated values

    # symbol aliases
    Aliases* {.global.}     : SymbolDict                    ## The symbol aliases: all the symbols
                                                            ## with all their associated variables
                                                            ## they point to

    # builtin constants' info
    ConstantInfo* {.global.}    : Table[string, tuple[value: Value, info: ValueInfo]]
                                                            ## The info of all builtin constants, by name
                                                            ## (values that aren't heap-allocated - e.g.
                                                            ## with NaN-boxing - can't carry it themselves)

    # libraries 
    LibraryModules* {.global.}  : Table[string, ModuleDef]  ## The table of all builtin libraries
                                                            ## to be imported at startup
    
    # dictionary symbols stack
    DictSyms* {.global.}        : seq[ValueDict]            ## The stack of dictionaries to be filled
                                                            ## when using `execDictionary`

    # function scope stack
    ScopeStack* {.global.}      : seq[ScopeFrame]               ## Per-call undo log of touched
                                                                ## symbols (nil = didn't exist)

    # scope frame pool
    ScopeFramePool* {.global.}  : seq[ScopeFrame]               ## Recycled frames, to avoid
                                                                ## reallocating on every call
    
    # active stores
    ScopeStamps* {.global.}     : seq[uint64]                   ## Per symbol: the frame that last
                                                                ## recorded it
    ScopeSerial* {.global.}     : uint64

    # params of inline functions & loop variables
    InlineShadows* {.global.}   : seq[InlineShadow]             ## What the params of the inline functions
                                                                ## & the loop variables running replaced
                                                                ## (they have no frame of their own)
    InlineCalls* {.global.}     : int                           ## How many of these functions we're in

    # scoped code (a module's or a custom type's methods)
    ScopedCode* {.global.}      : bool                          ## Are we compiling scoped code?
                                                                ## (if so: it gets loads & calls of its own)
    ScopedFrame* {.global.}     : uint64                        ## ...and the frame of the
                                                                ## method it belongs to

    Stores* {.global.}          : seq[VStore]               ## The list of active stores to be stored
                                                            ## before app termination

    # global configuration
    Config* {.global.}          : Value                     ## The global configuration store

    # dump values (from anywhere!)
    Dumper* {.global.}          : proc (v:Value):string


#=======================================
# Info
#=======================================

proc symbolInfo*(name: string, v: Value): ValueInfo =
    ## Returns the info of the given symbol's value: 
    ## either its own, or - for a builtin constant that
    ## can't carry it (e.g. with NaN-boxing) - the
    ## constant's, as long as it's still its value
    result = v.info
    when defined(NANBOX):
        if result.isNil:
            let c = ConstantInfo.getOrDefault(name)
            if (not c.info.isNil) and c.value.bits == v.bits:
                result = c.info

#=======================================
# Helpers
#=======================================

proc suggestAlternative(s: string, reference: SymSlots | SymTable | ValueDict = Syms): seq[string] {.inline.} =
    return s.getSimilar(toSeq(reference.keys()))

proc suggestAlternativeField(s: string, obj: Value): seq[string] =
    ## Like `suggestAlternative`, for objects:
    ## without their magic methods (e.g. `init`)
    var fields: seq[string]
    for k in obj.o.keys:
        block check:
            for m in MagicMethod:
                if k == $m: break check
            fields.add(k)
    return s.getSimilar(fields)

#=======================================
# Methods
#=======================================

#---------------------
# Safe access
#---------------------

template GetKey*(dict: ValueDict, key: string, withError: static bool = true): untyped =
    ## Checks if a symbol name exists in given dictionary
    ## - if it doesn't, raise a SymbolNotFound error
    ## - otherwise, return its value
    let toRet = dict.getOrDefault(key, nil)
    when withError:
        if unlikely(toRet.isNil):
            Error_KeyNotFound(key, Dumper(newDictionary(dict)), suggestAlternative(key, reference=dict))
    toRet

template GetDictionaryKey*(dict: Value, key: string, withError: static bool = true): untyped =
    ## Checks if a symbol name exists in given dictionary
    ## - if it doesn't, raise a SymbolNotFound error
    ## - otherwise, return its value
    let toRet = dict.d.getOrDefault(key, nil)
    when withError:
        if unlikely(toRet.isNil):
            Error_KeyNotFound(key, Dumper(dict), suggestAlternative(key, reference=dict.d))
    toRet

template GetObjectKey*(obj: Value, key: string, withError: static bool = true): untyped =
    ## Checks if a symbol name exists in given dictionary
    ## - if it doesn't, raise a SymbolNotFound error
    ## - otherwise, return its value
    let toRet = obj.o.getOrDefault(key, nil)
    when withError:
        if unlikely(toRet.isNil):
            Error_KeyNotFound(key, Dumper(obj), suggestAlternativeField(key, obj))
    toRet

template GetArrayIndex*(arr: Value, indx: int): untyped =
    ## Get element by index in given ValueArray
    ## with bounds checking
    if unlikely(indx < 0 or indx > (arr.a.len)-1):
        Error_OutOfBounds(indx, Dumper(arr), arr.a.len-1)
    arr.a[indx]

template SetArrayIndex*(arr: Value, indx: int, v: Value): untyped =
    ## Set element at index in given ValueArray
    ## with bounds checking
    if unlikely(indx < 0 or indx > (arr.a.len)-1):
        Error_OutOfBounds(indx, Dumper(arr), arr.a.len-1)
    arr.a[indx] = v
    arr.cachedTrans = nil

#---------------------
# Symbol table
#---------------------

template SymExists*(s: string): untyped =
    ## Checks if a symbol name exists in the symbol table
    Syms.hasKey(s)

proc FetchSym*(s: string, unsafe: static bool = false): Value {.inline.} =
    ## Checks if a symbol name exists in the symbol table
    ## - if it doesn't, raise a SymbolNotFound error
    ## - otherwise, return its value
    when not unsafe:
        if (result = Syms.getOrDefault(s, nil); unlikely(result.isNil)):
            Error_SymbolNotFound(s, suggestAlternative(s))
    else:
        Syms[s]

proc growScopeStamps(id: int32) {.noinline.}

template setByCaller(id: int32): bool =
    ## Has this symbol been set by one of the callers
    ## of the scoped code running (in a frame older than its own)?
    id < ScopeStamps.len and ScopeStamps[id] != 0 and ScopeStamps[id] < ScopedFrame

proc unshadowed*(id: int32, current: Value): Value {.noinline.} =
    ## What scoped code sees: a symbol set by one of its callers,
    ## as it was before any of them touched it
    result = current
    if not setByCaller(id): return

    # the oldest of them knows
    var oldest = ScopedFrame
    block frames:
        for frame in ScopeStack:
            if frame.serial >= ScopedFrame: break
            for entry in frame.entries:
                if entry.id == id:
                    result = entry.prev
                    oldest = frame.serial
                    break frames

    for shadow in InlineShadows:
        if shadow.serial >= oldest: break
        if shadow.id == id:
            return shadow.prev

proc shadowParam*(id: int32, prev: Value) {.inline.} =
    ## An inline function's param - or a loop variable - gets set
    ## (replacing `prev`): it's the running code's own, for as long
    ## as it runs
    if unlikely(id >= ScopeStamps.len): growScopeStamps(id)
    InlineShadows.add((id, prev, ScopeStamps[id], ScopeSerial))
    ScopeStamps[id] = ScopeSerial

proc unshadowParams*(start: int) {.inline.} =
    ## ...and put everything back
    for i in countdown(InlineShadows.high, start):
        let shadow = addr InlineShadows[i]
        if shadow.id < ScopeStamps.len:
            ScopeStamps[shadow.id] = shadow.stamp
        if shadow.prev.isNil: Syms.delById(shadow.id)
        else: Syms.setById(shadow.id, move shadow.prev)
    InlineShadows.setLen(start)

proc FetchSymById*(v: Value): Value {.inline.} =
    ## Same as `FetchSym`, for a Word/Literal/... value
    if (result = Syms.getById(symIdOf(v)); unlikely(result.isNil)):
        Error_SymbolNotFound(v.s, suggestAlternative(v.s))

proc FetchScopedSymById*(v: Value): Value {.inline.} =
    ## Same as `FetchSymById`, from scoped code (see: `unshadowed`)
    let id = symIdOf(v)
    result = Syms.getById(id)
    if setByCaller(id):
        result = unshadowed(id, result)
    if unlikely(result.isNil):
        Error_SymbolNotFound(v.s, suggestAlternative(v.s))

# TODO(VM/globals) Paths should look up their root symbol by id
#  Right now, whenever we have a path (e.g. `a\b`, `this\x`, `arr\0`), its first element is still looked up by name, every single time, in `CheckCallablePath`, `FetchPathSym` and `SetPathSym`. Since this first element is a Word constant, we could just use its (cached) symbol id, exactly like we do for normal variables.
#  labels: vm, enhancement, performance, benchmark

proc CheckCallablePath*(pl: ValueArray, owner: var Value): Value =
    ## What given path leads to - or nil, if nowhere -
    ## along with its owner: whatever we found it in
    if pl[0].kind != Word: return nil
    result = Syms.getOrDefault(pl[0].s)
    if result.isNil: return

    var pidx = 1

    while pidx < pl.len:
        let p {.cursor.} = pl[pidx]
        if pidx == pl.high:
            # (a module's methods run on the module's object)
            owner = if result.kind == Module: result.singleton else: result

        if p.kind == Block:
            # it contains\[variable]\parts
            return nil
        
        case result.kind:
            of Block:       
                if p.kind != Integer: return nil
                if unlikely(p.i < 0 or p.i > (result.a.len)-1):
                    return nil
                result = result.a[p.i]
            of Dictionary:  
                if p.kind notin {String,Literal,Word}: return nil
                result = result.d.getOrDefault(p.s, nil)
            of Object:      
                if p.kind notin {String,Literal,Word}: return nil
                result = result.o.getOrDefault(p.s, nil)
            of Module:
                # from the outside: only public methods
                if p.kind notin {String,Literal,Word}: return nil
                result = result.singleton.o.getOrDefault(p.s, nil)
                if result.isNil or result.kind != Method or not result.mpublic:
                    return nil
            else: 
                return nil

        if result.isNil:
            return

        pidx = pidx + 1

proc CheckCallablePath*(pl: ValueArray): Value {.inline.} =
    var owner: Value
    CheckCallablePath(pl, owner)

proc pathName*(pl: ValueArray): string =
    for i, part in pl:
        if i > 0: result.add('\\')
        result.add(if part.kind == Integer: $(part.i) else: part.s)

proc argsTaken*(target: Value): int8 =
    ## How many arguments - other than `this` - calling
    ## what a path led to takes; `NotACall`, if it's not callable
    if target.isNil: NotACall
    elif target.kind == Method: target.marity - 1
    elif target.kind == Function: target.arity
    else: NotACall

proc newTrackedPath*(path: ValueArray, args: int8 = NotACall): TrackedPath =
    ## A path that has just been compiled:
    ## as a call with that many arguments, or as a plain lookup
    result = TrackedPath(rootId: symIdOf(path[0]), path: path, args: args)
    if args != NotACall: return
    let root = Syms.getById(result.rootId)
    if (not root.isNil) and root.kind == Object:
        result.protos.add(root.proto)

proc mayLeadToMethod(plain: TrackedPath): bool =
    ## Is there a method - of any type - with that name?
    for i in 1..plain.path.high:
        if plain.path[i].kind in {Word, Literal, String} and plain.path[i].s in MethodNames:
            return true

proc leadsToMethod(plain: TrackedPath): bool =
    let target = CheckCallablePath(plain.path)
    (not target.isNil) and target.kind == Method

proc recheckPaths(trans: Translation): bool {.noinline.} =
    var nothingToCheck = true
    for plain in trans.trackedPaths:
        if plain.args != NotACall:
            # (what exactly it leads to is looked up when it's called)
            if argsTaken(CheckCallablePath(plain.path)) != plain.args: return false
            nothingToCheck = false
            continue

        if not mayLeadToMethod(plain): continue
        nothingToCheck = false

        let root = Syms.addrById(plain.rootId)
        if root.isNil or root[].kind != Object: continue
        if plain.path.len == 2 and root[].proto in plain.protos: continue
        if leadsToMethod(plain): return false
        if plain.protos.len < 8: plain.protos.add(root[].proto)

    if nothingToCheck:
        trans.checkedAt = MethodNamesCount
    true

template isUpToDate*(trans: Translation): bool =
    ## Can this - already compiled - code be used as it is?
    ## It can't, if any of its paths was a plain lookup when
    ## it was compiled, but is a method call now (e.g. `x\name`, where
    ## `x` was a dictionary and now is an object with a `name` method) -
    ## or the other way around, or if it takes a different number of arguments
    ##
    ## **Hint:** This runs every time the code does; so, unless there is
    ## a method with the same name as (a part of) one of its paths, all
    ## there is to do is to make sure that no new ones have been defined
    (let code {.cursor.} = trans; likely(code.checkedAt == MethodNamesCount) or recheckPaths(code))

proc FetchPathSym*(pl: ValueArray, inplace: static bool = false): Value =
    ## Gets the `.p` field of a Path or PathLiteral value
    ## looks up all subsequent path fields
    ## and returns the value
    result = FetchSym(pl[0].s)
    
    var pidx = 1

    while pidx < pl.len:
        var p = pl[pidx]
        
        case result.kind:
            of Block:
                result = GetArrayIndex(result, p.i)
            of Dictionary:
                result = GetDictionaryKey(result, p.s)
            of Object:
                result = GetKey(result.o, p.s)
            of Store:
                result.sto.forceLoad(result.sto)
                let sto = result.sto
                result = GetKey(sto.data, p.s)
                when inplace:
                    # it's going to be changed in-place
                    sto.pending = true
            of String:
                when inplace:
                    Error_PathLiteralModifyingString()
                else:
                    result = newChar(result.s.runeAtPos(p.i))
            else: 
                discard

        pidx = pidx + 1

proc SetPathSym*(pl: ValueArray, val: Value) =
    ## Gets a the `.p` field of a PathLiteral value
    ## looks up all subsequent path fields
    ## and set it to given value
    var current = FetchSym(pl[0].s)
    var pidx = 1
    while pidx < pl.len:
        var p = pl[pidx]
        
        case current.kind:
            of Block:
                if pidx != pl.len - 1:
                    current = GetArrayIndex(current, p.i)
                else:
                    current.a[p.i] = val
                    current.cachedTrans = nil
            of Dictionary:
                if pidx != pl.len - 1:
                    current = GetDictionaryKey(current, p.s)
                else:
                    current.d[p.s] = val
            of Object:
                if pidx != pl.len - 1:
                    current = GetKey(current.o, p.s)
                else:
                    current.o[p.s] = val
            of Store:
                current.sto.forceLoad(current.sto)
                current.sto.pending = true
                if pidx != pl.len - 1:
                    current = GetKey(current.sto.data, p.s)
                else:
                    current.sto.data[p.s] = val
            of String:
                if pidx != pl.len - 1:
                    current = newChar(current.s.runeAtPos(p.i))
                else:
                    Error_PathLiteralModifyingString()
            else: 
                discard

        pidx = pidx + 1

template GetSym*(s: string): untyped =
    ## Get value for given symbol in table
    ## 
    ## **Hint:** if the key doesn't exist, it will throw an error;
    ## so, we have to make sure we know it exists beforehand
    Syms[s]

proc pushScopeFrame*() {.inline.} =
    ## Push a fresh - or recycled - scope frame
    inc ScopeSerial
    if ScopeFramePool.len > 0:
        ScopeStack.add(ScopeFramePool.pop())
    else:
        ScopeStack.add(ScopeFrame())
    ScopeStack[^1].serial = ScopeSerial

proc popScopeFrame*(): ScopeFrame {.inline.} =
    ## Pop the topmost scope frame
    result = ScopeStack.pop()

const ScopeFramePoolMax = 64

proc releaseScopeFrame*(frame: var ScopeFrame) {.inline.} =
    ## Hand a used frame back to the pool - dropped if pool is full
    if ScopeFramePool.len < ScopeFramePoolMax:
        frame.entries.setLen(0)
        ScopeFramePool.add(move frame)

proc growScopeStamps(id: int32) {.noinline.} =
    ScopeStamps.setLen(max(int(id) + 1, max(1024, ScopeStamps.len * 2)))

proc recordShadowedWrite(frame: ptr ScopeFrame, id: int32) {.noinline.} =
    ## ...when it's a loop variable (or an inline function's param),
    ## set by something else in the meantime: what the function has to
    ## restore, is whatever was there before - not one of our own values
    for shadow in InlineShadows:
        if shadow.id == id and shadow.serial > frame.serial:
            frame.entries.add((id, shadow.prev, shadow.stamp))
            return
    frame.entries.add((id, Syms.getById(id), ScopeStamps[id]))

proc recordScopeWriteById*(id: int32) {.inline.} =
    ## Record symbol's previous value in the current scope frame,
    ## the first time it's touched - nil if it didn't exist
    if ScopeStack.len > 0:
        if unlikely(id >= ScopeStamps.len): growScopeStamps(id)
        let frame = addr ScopeStack[^1]
        if ScopeStamps[id] != frame.serial:
            if unlikely(ScopeStamps[id] > frame.serial):
                recordShadowedWrite(frame, id)
            else:
                frame.entries.add((id, Syms.getById(id), ScopeStamps[id]))
            ScopeStamps[id] = frame.serial

proc recordScopeWrite*(s: string) {.inline.} =
    recordScopeWriteById(symId(s))

proc restoreScopeFrame*(frame: var ScopeFrame, exports: Value = nil) =
    ## Undo everything recorded in given frame - last one first,
    ## as a symbol may have been recorded more than once
    for i in countdown(frame.entries.high, 0):
        let e = addr frame.entries[i]
        ScopeStamps[e.id] = e.stamp
        if not exports.isNil:
            var isExport = false
            for ek in exports.a:
                if symIdOf(ek) == e.id:
                    isExport = true
                    break
            if isExport: continue
        if e.prev.isNil:
            Syms.delById(e.id)
        else:
            Syms.setById(e.id, move e.prev)

proc symIds*(names: seq[string]): seq[int32] {.noinline.} =
    ## Get the ids for given symbol names
    result = newSeq[int32](names.len)
    for i, name in names:
        result[i] = symId(name)

proc putSym*(s: string, v: sink Value) {.inline.} =
    ## Write to the symbol table, by name
    Syms[s] = v

template SetSymById*(id: int32, v: Value, safe: static bool = false, forceReadOnly: static bool = false): untyped =
    ## Sets symbol to given value in the symbol table
    recordScopeWriteById(id)
    when safe:
        # When doing it safely, also check if the value to be assigned is a read-only value
        # - if it is - we have to copy it first
        # - otherwise, go ahead and just assign it (pointer copy!)
        when forceReadOnly:
            Syms.setById(id, copyValue(v))
        else:
            if v.readonly:
                Syms.setById(id, copyValue(v))
            else:
                Syms.setById(id, v)
    else:
        Syms.setById(id, v)

template SetSym*(s: string, v: Value, safe: static bool = false, forceReadOnly: static bool = false): untyped =
    ## Sets symbol to given value in the symbol table
    block:
        let symbolId = symId(s)
        SetSymById(symbolId, v, safe, forceReadOnly)

template UnsetSym*(s: string): untyped =
    recordScopeWrite(s)
    Syms.del(s)

template SetDictSym*(s: string, v: Value, safe: static bool = false): untyped =
    ## Sets symbol to topmost Dictionary symbol table
    when safe:
        # When doing it safely, also check if the value to be assigned is a read-only value
        # - if it is - we have to copy it first
        # - otherwise, go ahead and just assign it (pointer copy!)
        if v.readonly:
            DictSyms[^1][s] = copyValue(v)
        else:
            DictSyms[^1][s] = v
    else:
        DictSyms[^1][s] = v

#---------------------
# In-Place symbols
#---------------------

template RawInPlaced*(): untyped =
    ## Get InPlaced symbol without any checks
    ## 
    ## **Hint:** if the key doesn't exist, it will throw an error;
    ## so, we have to make sure we know it exists beforehand
    Syms[x.s]

template InPlaced*(): untyped =
    ## Get access to InPlaced symbol
    ## 
    ## **Hint:** always after having called `ensureInPlace` first!
    InPlaceAddr[]

template inPlaceDo*(op: untyped): untyped =
    ## Call an in-place operation (one taking a `var Value`) on InPlaced
    ##
    ## **Hint:** with the JS backend, a dereferenced pointer passed 
    ## as `var` is passed by value - so, in Web builds, we go through
    ## a copy & store it back
    when defined(WEB):
        var inPlacedValue = InPlaced
        op(inPlacedValue)
        InPlaced = inPlacedValue
    else:
        op(InPlaced)

template inPlaceDo*(op: untyped, y: untyped): untyped =
    ## Call an in-place operation (one taking a `var Value`) 
    ## on InPlaced, with `y` as its second argument
    ##
    ## **Hint:** see above
    when defined(WEB):
        var inPlacedValue = InPlaced
        op(inPlacedValue, y)
        InPlaced = inPlacedValue
    else:
        op(InPlaced, y)

proc showInPlaceError*(varname: string) =
    ## Show error in case `ensureInPlace` fails
    if SymExists(varname):
        Error_CannotModifyConstant(varname)
    else:
        Error_SymbolNotFound(varname, suggestAlternative(varname))

template checkInPlaceType(): untyped =
    ## The value about to be modified in place must be of
    ## a type the builtin accepts, just like any argument
    when declared(inPlaceSpec):
        when inPlaceSpec[0][1] != {} and not (ANY in inPlaceSpec[0][1]):
            when card(inPlaceSpec[0][1]) <= 3:
                # a few kinds: as many comparisons
                const accepted = inPlaceSpec[0][1]
                if unlikely(InPlaced.kind notin accepted):
                    showWrongInPlaceTypeError(currentBuiltinName, InPlaced, inPlaceSpec)
            else:
                if unlikely(InPlaced.kind notin inPlaceSpec[0][1]):
                    showWrongInPlaceTypeError(currentBuiltinName, InPlaced, inPlaceSpec)

template ensureInPlace*(checked: static bool = true): untyped =
    ## To be used whenever, and always before, 
    ## we want to access an InPlace symbol
    var InPlaceAddr {.inject.}: ptr Value = Syms.addrById(symIdOf(x))
    if unlikely(InPlaceAddr.isNil):
        showInPlaceError(x.s)
    if unlikely(InPlaced.readonly):
        Error_CannotModifyConstant(x.s)
    when checked: checkInPlaceType()

template ensureInPlaceAny*(checked: static bool = true): untyped =
    ## To be used whenever, and always before, 
    ## we want to access an InPlace symbol
    ## In contrast to `ensureInPlace`, this
    ## actually checks whether we have a Literal
    ## or a PathLiteral and treats it accordingly.
    var InPlaceAddr {.inject.}: ptr Value
    var fetchedPathSym {.inject.}: Value
    if likely(xKind==Literal):
        InPlaceAddr = Syms.addrById(symIdOf(x))
        if unlikely(InPlaceAddr.isNil):
            showInPlaceError(x.s)
        if unlikely(InPlaced.readonly):
            Error_CannotModifyConstant(x.s)
    else:
        fetchedPathSym = FetchPathSym(x.p, inplace=true)
        if unlikely(fetchedPathSym.readonly):
            # a constant ended up in there: we must
            # change a copy of it, not the constant itself
            fetchedPathSym = copyValue(fetchedPathSym)
            SetPathSym(x.p, fetchedPathSym)
        InPlaceAddr = addr fetchedPathSym
    when checked: checkInPlaceType()

# TODO(VM/globals) In-place writes should set their symbol by id
#  `ensureInPlace` & `ensureInPlaceAny` already get to the symbol by id, but when the value has to be replaced altogether, `SetInPlace` & `SetInPlaceAny` still go by name (`SetSym(x.s, ...)`). They could use `SetSymById(symIdOf(x), ...)` instead.
#  labels: vm, enhancement, performance, benchmark

template SetInPlace*(v: Value, safe: static bool = false): untyped =
    ## Sets InPlace symbol to given value in the symbol table
    SetSym(x.s, v, safe)

template commitInPlaceAny*(): untyped =
    ## With NaN-boxing, a value that's held inline and reached 
    ## through a path is a copy of the element - so, after 
    ## an in-place change, it has to be stored back
    when defined(NANBOX):
        if xKind != Literal: SetPathSym(x.p, InPlaced)

template SetInPlaceAny*(v: Value, safe: static bool = false): untyped =
    ## Sets InPlace symbol to given value in the symbol table
    if likely(xKind == Literal):
        SetSym(x.s, v, safe)
    else:
        SetPathSym(x.p, v)

#---------------------
# Global config
#---------------------

template retrieveConfig*(globalKey: string, attrKey: string): untyped =
    var config {.inject.}: ValueDict
    var configFound = false

    if (let globalConfig = Config.sto.getStoreKey(globalKey, unsafe=true); not globalConfig.isNil):
        configFound = true
        config = globalConfig.d
    
    if (let attrConfig = getAttr(attrKey); attrConfig != VNULL and attrConfig.kind == Dictionary):
        configFound = true
        config = attrConfig.d

    if not configFound:
        Error_ConfigNotFound(globalKey, attrKey)