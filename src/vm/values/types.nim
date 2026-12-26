#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/values/types.nim
#=======================================================

## The main type definitions for the VM.

#=======================================
# Libraries
#=======================================

import std/[deques, sets, setutils, tables, times, unicode]

when not defined(WEB):
    import std/asyncfutures, std/osproc

    import extras/db_connector/db_sqlite as sqlite
    import helpers/processes

when defined(WEB):
    import std/jsbigints
else:
    import helpers/bignums

import helpers/nativenames

import vm/opcodes
import vm/values/custom/[vbinary, vcolor, vcomplex, verror, vevent, vlogical, vquantity, vrange, vrational, vregex, vsymbol, vtask, vversion]
import vm/values/flags

when defined(NANBOX):
    when defined(WEB) or sizeof(int) < 8:
        {.error: "NaN-boxing (-d:NANBOX) needs a 64-bit native build".}
    import std/macros

when not defined(WEB):
    import vm/values/custom/[vsocket]

#=======================================
# Types
#=======================================

type
    ValueArray* = seq[Value]

    ValueDictObj*   = OrderedTable[string, Value]
    ValueDict*      = OrderedTableRef[string, Value]

    SymTable*   = Table[string, Value]

    SymSlots*   = object
        vals*: seq[Value]

    ScopeEntry* = tuple[id: int32, prev: Value, stamp: uint64]
    ScopeFrame* = object
        serial*: uint64
        entries*: seq[ScopeEntry]

    TrackedPath* = ref object
        rootId*     : int32
        path*       : ValueArray
        args*       : int8              # how many arguments it takes - or NotACall, if it's a plain lookup
        protos*     : seq[Prototype]    # types of objects - as its root - it's still a plain lookup for

    Translation* = ref object
        constants*: ValueArray
        instructions*: VBinary
        trackedPaths*: seq[TrackedPath]     # paths compiled as calls, or plain lookups (see: `isUpToDate`)
        checkedAt*: int                 # what `MethodNamesCount` was, when none of them could be one

    IntArray*   = seq[int]

    BuiltinAction*  = proc ()
    ModuleDef*      = proc(moduleName: string)

    # TODO(VM/values/types) add new `:matrix` type?
    #  this would normally go with a separate Linear Algebra-related stdlib module
    #  labels: vm, values, enhancement, open discussion

    # TODO(VM/values/types) add new `:typeset` type?
    #  or... could this be encapsulated in our existing `:type` values?
    #  labels: vm, values, enhancement, open discussion

    ValueKind* = enum
        Null            = 0
        Logical         = 1
        Integer         = 2
        Floating        = 3
        Complex         = 4
        Rational        = 5
        Version         = 6
        Type            = 7
        Char            = 8
        String          = 9
        Word            = 10
        Literal         = 11
        Label           = 12
        Attribute       = 13
        AttributeLabel  = 14
        Path            = 15
        PathLabel       = 16
        PathLiteral     = 17
        Symbol          = 18
        SymbolLiteral   = 19

        Unit            = 20
        Quantity        = 21
        Error           = 22
        ErrorKind       = 23
        Regex           = 24
        Color           = 25
        Date            = 26
        Binary          = 27
        Dictionary      = 28
        Object          = 29
        Store           = 30
        Function        = 31
        Method          = 32
        Inline          = 33
        Block           = 34
        Module          = 35
        Range           = 36
        Database        = 37
        Socket          = 38    
        Bytecode        = 39
        Task            = 40
        Event           = 41
        Channel         = 42
        Pointer         = 43

        Nothing         = 44
        Any             = 45

    ValueSpec* = set[ValueKind]

    IntegerKind* = enum
        NormalInteger
        BigInteger

    FunctionKind* = enum
        UserFunction
        BuiltinFunction

    StoreKind* = enum
        NativeStore
        JsonStore
        SqliteStore
        UndefinedStore

    TypeKind* = enum
        UserType
        BuiltinType

    DatabaseKind* = enum
        SqliteDatabase
        PostgresDatabase

    PrecedenceKind* = enum
        InfixPrecedence
        PrefixPrecedence
        PostfixPrecedence

    AliasBinding* = object
        precedence*: PrecedenceKind
        name*:       Value

    Prototype* {.acyclic.} = ref object
        name*           : string
        content*        : ValueDict
        inherits*       : Value
        fields*         : ValueDict
        super*          : ValueDict
        packed*         : bool          # laid out without padding (as a native struct)
        scope*          : uint32        # the scope it was defined in (see: `TypeScope`)
        plain*          : seq[PlainField]   # if it's nothing but a list of fields (& their types)
        magic*          : MagicMethods  # its magic methods: the same, for every object
        constructor*    : MagicMethodInternal
        hasMagic*       : bool          # have we looked for them yet?

    PlainField* = tuple[name: string, types: ValueArray]

    TypeScope* = object
        ## The types known by name in a file: its own, and those
        ## of the files it imports. Any other name is looked up in
        ## the file that imported it - up to the entry script
        ##
        ## The same goes for a module (& the file it's in)
        parent*         : uint32
        file*           : string
        names*          : OrderedTable[string,Prototype]
        passedOn*       : HashSet[string]   # names that just came from some other package

    MagicMethodInternal* = 
        proc (values: ValueArray)

    MagicMethod* = enum
        ConstructorM        = "init"

        GetM                = "get"
        SetM                = "set"

        ChangingM           = "changing"
        ChangedM            = "changed"

        CompareM            = "compare"
        EqualQM             = "equal?"
        LessQM              = "less?"
        GreaterQM           = "greater?"

        AddM                = "add"
        SubM                = "sub"
        MulM                = "mul"
        DivM                = "div"
        FDivM               = "fdiv"
        ModM                = "mod"
        PowM                = "pow"

        IncM                = "inc"
        DecM                = "dec"

        NegM                = "neg"

        KeyQM               = "key?"
        ContainsQM          = "contains?"
        SizeM               = "size"

        AppendM             = "append"
        RemoveM             = "remove"

        ToStringM           = "string"
        ToIntegerM          = "integer"
        ToFloatingM         = "floating"
        ToRationalM         = "rational"
        ToComplexM          = "complex"
        ToQuantityM         = "quantity"
        ToLogicalM          = "logical"
        ToBlockM            = "block"
        ToDictionaryM       = "dictionary"

    MagicMethods* = Table[MagicMethod, MagicMethodInternal]

    SymbolDict*   = OrderedTable[VSymbol,AliasBinding]

    ValueInfo* = ref object
        descr*          : string
        module*         : string

        when not defined(WEB):
            line*       : int

        case kind*: ValueKind:
            of Function, Method:
                args*       : OrderedTable[string,ValueSpec]
                attrs*      : OrderedTable[string,(ValueSpec,string)]
                returns*    : ValueSpec
                when not defined(WEB):
                    example*    : string
                path*       : ref string
            else:
                discard

    VFunction* = ref object
        arity*  : int8

        case fnKind*: FunctionKind:
            of UserFunction:
                params*     : seq[string]
                paramIds*   : seq[int32]    # their symbol ids, resolved on first call
                main*       : Value
                imports*    : Value
                exports*    : Value
                memoize*    : bool
                inline*     : bool
                scope*      : uint64        # for functions created by scoped code: the frame
                                            # of the method it belongs to (see: `ScopedFrame`)
                bcode*      : Value
                pathCode*   : Translation   # same, when it has paths to check (see: `isUpToDate`)
            of BuiltinFunction:
                op*         : OpCode
                namesParams*: bool          # takes the names of the params, right before 
                                            # the block they are for (e.g. `map`)
                action*     : BuiltinAction

    VMethod* = ref object
        marity*     : int8
        mparams*    : seq[string]
        mparamIds*  : seq[int32]    # their symbol ids, resolved on first call
        mmain*      : Value
        mimports*   : Value         # symbols captured when it's made (`.import`)
        mexports*   : Value         # symbols it leaves set (`.export`)
        mbcode*     : Value
        mpathCode*  : Translation   # same, when it has paths to check (see: `isUpToDate`)
        mdistinct*  : bool
        mpublic*    : bool
        minline*    : bool          # run without a scope of its own

    VStore* = ref object
        data*       : ValueDict     # the actual data
        path*       : string        # the path to the store

        global*     : bool          # whether the store is global (saved in the main ~/.arturo/stores folder) or not
        loaded*     : bool          # has the store been loaded (=read from disk) yet?
        autosave*   : bool          # should the store be saved automatically after every change?
        pending*    : bool          # are there pending changes to be saved?
        
        forceLoad*  : proc(store:VStore)    # ensureLoaded wrapped as a field proc

        case kind*: StoreKind:
            of SqliteStore:
                when not defined(WEB):
                    db* : sqlite.DbConn
                    removed* : seq[string]  # keys that still have to be removed from the database
            else:
                discard

    VTask* = ref object
        state*       : VTaskState        # bookkeeping for `done?` / `cancel`
        name*        : string            # optional symbolic name (`do.async.as: "fetch-1"`); shown in print/inspect for debugging. empty = unnamed
        when not defined(WEB):
            future*  : Future[Value]    # the actual handle a producer (e.g. `request.async`) feeds
            process* : Process          # the underlying OS process (for subprocess-backed tasks); nil otherwise
            cancelHandle* : proc() {.closure.}  # invoked by `cancel` for in-process tasks; closes the live handle (file, http client, …) so the future actually unwinds. nil for subprocess-backed tasks.
            waiters* : seq[tuple[inTime: Future[bool], timer: Future[void]]]    # the ones currently waiting for it, with a timeout
            watched* : bool             # do the above get notified, once it settles?

    VChannel* = ref object
        name*         : string              # symbolic identity for `print` / `inspect`
        capacity*     : int                 # 0 = unbuffered, -1 = unbounded, N > 0 = bounded
        closed*       : bool                # once true, sends raise, recvs drain then return null
        when not defined(WEB):
            buffer*      : Deque[Value]                       # buffered items
            senders*     : Deque[tuple[v: Value, f: Future[void]]]  # parked while full
            receivers*   : Deque[Future[Value]]                # parked while empty

    # A native (C) memory address, as handed to us by a foreign function
    # or allocated by us. If `owner` is set, it is what keeps the memory
    # (or the callback trampoline) alive: once the last :pointer value
    # referring to it goes away, so does the memory.
    VPointer* = ref object
        address*    : pointer
        size*       : int           # known size in bytes (0 = unknown)
        owner*      : RootRef       # nil = not ours (we never free it)

    ValueRef* {.final,acyclic.} = ref object
        info*   : ValueInfo

        ln*     : uint32
        flags*  : ValueFlags

        case kind*: ValueKind:
            of Null,
               Nothing,
               Any,
               Logical:
                   discard
            of Integer:
                case iKind*: IntegerKind:
                    # TODO(VM/values/types) Wrap Normal and BigInteger in one type
                    #  Perhaps, we could do that via class inheritance, with the two types inheriting a new `Integer` type, provided that it's properly benchmarked first.
                    #  labels: vm, values, enhancement, benchmark, open discussion
                    of NormalInteger:   i*  : int
                    of BigInteger:
                        when defined(WEB):
                            bi* : JsBigInt
                        else:
                            bi* : Int
            of Floating: f*: float
            of Complex:     z*  : VComplex
            of Rational:    rat*  : VRational
            of Version:
                version*: VVersion
            of Type:
                t*  : ValueKind
                case tpKind*: TypeKind:
                    of UserType:
                        tid*    : string
                        tscope* : uint32    # where its name is looked up
                    of BuiltinType: discard
            of Char:        c*  : Rune
            of String,
               Word,
               Literal,
               Label,
               Attribute,
               AttributeLabel:
                   s*  : string
                   sid*: int32
            of Path,
               PathLabel,
               PathLiteral      :   p*  : ValueArray
            of Symbol,
               SymbolLiteral:
                m*  : VSymbol
            of Regex:       rx* : VRegex
            of Unit:        u*  : VUnit
            of Quantity:    q*  : VQuantity
            of Error: 
                err*: VError
            of ErrorKind:
                errKind*: VErrorKind
            of Color:       l*  : VColor
            of Date:
                e*     : ValueDict
                eobj*  : ref DateTime
            of Binary:      n*  : VBinary
            of Inline,
               Block:
                   a*       : ValueArray
                   data*    : Value
                   cachedTrans* : Translation   # set only on read-only (constant) blocks
                   typeScope*   : uint32        # that of its own types, for the body of a module
            of Module:
                singleton*  : Value
            of Range:
                rng*    : VRange
            of Dictionary:  d*  : ValueDict
            of Object:
                proto*  : Prototype 
                o*      : ValueDict 
                magic*  : MagicMethods
            of Store:
                sto*: VStore
            of Function:
                funcType*: VFunction
            of Method:
                methType*: VMethod
            of Database:
                case dbKind*: DatabaseKind:
                    of SqliteDatabase:
                        when not defined(WEB):
                            sqlitedb*: sqlite.DbConn
                    of PostgresDatabase:
                        when not defined(WEB):
                            pgdb*: pointer      # PGconn* (libpq, loaded on first use)
            of Socket:
                when not defined(WEB):
                    sock*: VSocket
            of Bytecode:
                trans*: Translation
            of Task:
                tsk*: VTask
            of Event:
                evt*: VEvent
            of Channel:
                when not defined(WEB):
                    chn*: VChannel
            of Pointer:
                when not defined(WEB):
                    pt*: VPointer

    ValueObj* = typeof(ValueRef()[])

    # With -d:NANBOX, a Value is a single 64-bit word
    # (see: NaN-boxing, below)
    NanBoxedValue* = object
        bits*: uint64

    Value* = (when defined(NANBOX): NanBoxedValue else: ValueRef)

#=======================================
# NaN-boxing
#=======================================

# With -d:NANBOX, a Value is a single 64-bit word: the values that fit in it
# are held right there (no allocation, no reference counting) and everything
# else is a pointer to a ValueRef on the heap.
#
# An IEEE 754 double is laid out like this:
#
#   S[Exponent-][Mantissa------------------------------------------]
#   1 sign bit, 11 exponent bits, 52 mantissa bits
#
# and any double with all of its exponent bits set is a NaN - there are
# lots of different bit patterns for it, but we need just one. All the others
# are free for us to use.
#
# Here, the top 16 bits of a Value tell what it is:
#
#   top 16 bits      | what it is          | the rest (48 bits)
#   -----------------|---------------------|------------------------------
#   0x0000           | pointer to ValueRef | the address (0 = nil)
#   0x0001           | -                   | (unused)
#   0x0002 .. 0xFFF2 | Floating            | its bits + 2^49 (with the top 16)
#   0xFFF3 .. 0xFFFA | -                   | (unused)
#   0xFFFB           | Type (built-in)     | the ValueKind it stands for
#   0xFFFC           | Char                | its code point
#   0xFFFD           | Null, Any, Logical  | 0: null, 1: any, 2: false,
#                    |                     | 3: true, 4: maybe
#   0xFFFE           | -                   | (unused)
#   0xFFFF           | Integer             | its value: 48 bits, signed
#
# Why so:
#
# - A pointer is held as it is: no tag, no masking. On 64-bit systems,
#   addresses only use the lower 48 bits, so the top 16 bits are always 0.
#   And all-zero is nil - which is what the memory we get from Nim
#   (new sequence items, fields, results) starts as.
#
# - A Floating is held with 2^49 added to its bits - so that 0.0 is not
#   all-zero (that's nil), and that no double ends up in 0x0000 or 0x0001.
#   Doubles go up to 0xFFF0... (-inf), so they end up between 0x0002...
#   and 0xFFF2... - and every NaN is held as the same one, so that none of
#   them gets in the way of the other kinds.
#
# - A built-in Type (:integer, :string, ...) is the ValueKind it stands for;
#   user-defined types are regular ValueRefs.
#
# - A Char is its code point (a Rune: 32 bits).
#
# - Null, Any & the three Logicals are just a number each: comparing them
#   is comparing the bits.
#
# - An Integer that doesn't fit in 48 bits (beyond ±140737488355327) is
#   a regular ValueRef on the heap. Values are always constructed through
#   newInteger, so the inline form is used whenever possible.

when defined(NANBOX):
    # The accessors are tiny & on every hot path: {.inline.} is
    # only a hint to the C compiler, so we insist
    when defined(gcc) or defined(clang) or defined(llvm_gcc):
        {.pragma: nbInline, inline, codegenDecl: "static inline __attribute__((always_inline)) $# $#$#".}
    else:
        {.pragma: nbInline, inline.}

    const
        NbPayload       = 0x0000_FFFF_FFFF_FFFF'u64
        NbIntegerTag    = 0xFFFF_0000_0000_0000'u64
        NbFloatingShift = 1'u64 shl 49
        NbTypeTag       = 0xFFFB_0000_0000_0000'u64
        NbCharTag       = 0xFFFC_0000_0000_0000'u64
        NbSingletonTag  = 0xFFFD_0000_0000_0000'u64
        NbNullBits*     = NbSingletonTag or 0
        NbFalseBits*    = NbSingletonTag or 2
        NbTrueBits*     = NbSingletonTag or 3
        NbMaybeBits*    = NbSingletonTag or 4
        NbIntegerMin*   = -(1 shl 47)
        NbIntegerMax*   = (1 shl 47) - 1

    # The hooks have to be declared before anything that contains a Value
    # gets its own ones generated
    proc `=wasMoved`*(v: var NanBoxedValue) {.nbInline.}
    proc `=destroy`*(v: NanBoxedValue) {.nbInline.}
    proc `=copy`*(d: var NanBoxedValue, s: NanBoxedValue) {.nbInline.}
    proc `=dup`*(s: NanBoxedValue): NanBoxedValue {.nbInline.}
    proc `=sink`*(d: var NanBoxedValue, s: NanBoxedValue) {.nbInline.}

    template nbTop(v: NanBoxedValue): uint64 = v.bits shr 48
    template isRef*(v: NanBoxedValue): bool = nbTop(v) == 0         # (nil included)
    template heapObj*(v: NanBoxedValue): ptr ValueObj = cast[ptr ValueObj](v.bits)
    template heapRef(v: NanBoxedValue): ValueRef = cast[ValueRef](cast[pointer](v.bits))
    template ownsRef(v: NanBoxedValue): bool = isRef(v) and v.bits != 0

    proc `=wasMoved`*(v: var NanBoxedValue) {.nbInline.} =
        v.bits = 0

    proc `=destroy`*(v: NanBoxedValue) {.nbInline.} =
        if ownsRef(v): GC_unref(heapRef(v))

    proc `=copy`*(d: var NanBoxedValue, s: NanBoxedValue) {.nbInline.} =
        if d.bits == s.bits: return
        if ownsRef(s): GC_ref(heapRef(s))
        if ownsRef(d): GC_unref(heapRef(d))
        d.bits = s.bits

    proc `=dup`*(s: NanBoxedValue): NanBoxedValue {.nbInline.} =
        if ownsRef(s): GC_ref(heapRef(s))
        result.bits = s.bits

    proc `=sink`*(d: var NanBoxedValue, s: NanBoxedValue) {.nbInline.} =
        if ownsRef(d): GC_unref(heapRef(d))
        d.bits = s.bits

    converter toValue*(r: sink ValueRef): NanBoxedValue {.nbInline.} =
        ## a heap value, as a Value (that holds a reference to it)
        result.bits = cast[uint64](cast[pointer](r))
        if not r.isNil: GC_ref(r)

    converter toValue*(n: typeof(nil)): NanBoxedValue {.nbInline.} =
        result.bits = 0

    proc isNil*(v: NanBoxedValue): bool {.nbInline.} = v.bits == 0
    proc `==`*(v: NanBoxedValue, n: typeof(nil)): bool {.nbInline.} = v.bits == 0

    template isInlineInteger*(v: NanBoxedValue): bool = nbTop(v) == 0xFFFF

    template isInlineFloating*(v: NanBoxedValue): bool = nbTop(v) >= 0x0002 and nbTop(v) <= 0xFFF2

    template isSingleton*(v: NanBoxedValue): bool = nbTop(v) == 0xFFFD

    func inlineSingleton*(k: ValueKind, l: VLogical = False): NanBoxedValue {.nbInline.} =
        NanBoxedValue(bits: NbSingletonTag or (
            case k:
                of Null: 0'u64
                of Any: 1'u64
                else:
                    if l == False: 2'u64
                    elif l == True: 3'u64
                    else: 4'u64
        ))

    template isInlineType*(v: NanBoxedValue): bool = nbTop(v) == 0xFFFB

    func inlineType*(t: ValueKind): NanBoxedValue {.nbInline.} =
        NanBoxedValue(bits: NbTypeTag or uint64(ord(t)))

    template isInlineChar*(v: NanBoxedValue): bool = nbTop(v) == 0xFFFC

    func inlineChar*(c: Rune): NanBoxedValue {.nbInline.} =
        NanBoxedValue(bits: NbCharTag or uint64(cast[uint32](c)))

    func inlineInteger*(i: int): NanBoxedValue {.nbInline.} =
        NanBoxedValue(bits: NbIntegerTag or (cast[uint64](i) and NbPayload))

    func inlineFloating*(f: float): NanBoxedValue {.nbInline.} =
        var b = cast[uint64](f)
        if f != f: b = 0x7FF8_0000_0000_0000'u64       # one NaN for all
        NanBoxedValue(bits: b + NbFloatingShift)

    # The fields of a ValueRef, on a Value

    proc otherKind(v: NanBoxedValue): ValueKind {.noinline.} =
        if isInlineChar(v): Char
        elif isInlineType(v): Type
        else: Floating

    proc kind*(v: NanBoxedValue): ValueKind {.nbInline.} =
        if likely(isRef(v)): heapObj(v).kind
        elif isInlineInteger(v): Integer
        elif isInlineFloating(v): Floating
        elif isSingleton(v):
            let k = v.bits and 0xFF
            if k >= 2: Logical elif k == 0: Null else: Any
        else: otherKind(v)

    proc iKind*(v: NanBoxedValue): IntegerKind {.nbInline.} =
        if isRef(v): heapObj(v).iKind else: NormalInteger

    proc i*(v: NanBoxedValue): int {.nbInline.} =
        if isInlineInteger(v): cast[int](v.bits shl 16) shr 16
        else: heapObj(v).i

    proc `i=`*(v: var NanBoxedValue, x: int) {.nbInline.} =
        if isRef(v): heapObj(v).i = x
        elif x >= NbIntegerMin and x <= NbIntegerMax: v = inlineInteger(x)
        else: v = ValueRef(kind: Integer, iKind: NormalInteger, i: x)

    proc t*(v: NanBoxedValue): ValueKind {.nbInline.} =
        if isRef(v): heapObj(v).t
        else: ValueKind(v.bits and 0xFF)

    proc tpKind*(v: NanBoxedValue): TypeKind {.nbInline.} =
        if isRef(v): heapObj(v).tpKind else: BuiltinType

    proc tid*(v: NanBoxedValue): string =
        ## (a built-in Type has no name of its own: "", as when reading it from a ValueRef)
        if isRef(v): heapObj(v).tid else: ""

    proc tscope*(v: NanBoxedValue): uint32 {.nbInline.} =
        if isRef(v) and heapObj(v).tpKind == UserType: heapObj(v).tscope else: 0'u32

    proc `tscope=`*(v: NanBoxedValue, x: uint32) {.nbInline.} =
        if isRef(v) and heapObj(v).tpKind == UserType: heapObj(v).tscope = x

    proc c*(v: NanBoxedValue): Rune {.nbInline.} =
        if isRef(v): heapObj(v).c
        else: Rune(cast[int32](uint32(v.bits and 0xFFFF_FFFF'u64)))

    proc `c=`*(v: var NanBoxedValue, x: Rune) {.nbInline.} =
        if isRef(v): heapObj(v).c = x
        else: v = inlineChar(x)

    proc f*(v: NanBoxedValue): float {.nbInline.} =
        if isRef(v): heapObj(v).f
        else: cast[float](v.bits - NbFloatingShift)

    proc `f=`*(v: var NanBoxedValue, x: float) {.nbInline.} =
        if isRef(v): heapObj(v).f = x
        else: v = inlineFloating(x)

    proc flags*(v: NanBoxedValue): ValueFlags {.nbInline.} =
        if isRef(v): heapObj(v).flags
        elif isSingleton(v):
            case v.bits and 0xFF:
                of 2: ValueFlags(False)
                of 3: ValueFlags(True)
                of 4: ValueFlags(Maybe)
                else: {}
        else: {}

    proc `flags=`*(v: NanBoxedValue, x: ValueFlags) {.nbInline.} =
        if isRef(v): heapObj(v).flags = x

    proc info*(v: NanBoxedValue): ValueInfo {.nbInline.} =
        if isRef(v): heapObj(v).info else: nil

    proc `info=`*(v: NanBoxedValue, x: ValueInfo) {.nbInline.} =
        if isRef(v): heapObj(v).info = x

    proc ln*(v: NanBoxedValue): uint32 {.nbInline.} =
        if isRef(v): heapObj(v).ln else: 0

    proc `ln=`*(v: NanBoxedValue, x: uint32) {.nbInline.} =
        if isRef(v): heapObj(v).ln = x

    template `[]`*(v: NanBoxedValue): untyped = heapObj(v)[]

    macro refFields(names: varargs[untyped]): untyped =
        ## the fields that only heap values have: read & written in place
        result = newStmtList()
        for n in names:
            let name = postfix(n, "*")
            result.add quote do:
                template `name`(v: NanBoxedValue): untyped = heapObj(v).`n`

    refFields(bi, z, rat, version, s, sid, p, m, rx, u, q, err, errKind,
              l, e, eobj, n, a, data, cachedTrans, typeScope, singleton, rng, d, proto, o, magic,
              sto, funcType, methType, dbKind, trans, tsk, evt)
    when not defined(WEB): refFields(sqlitedb, pgdb, sock, chn, pt)

#=======================================
# Constants
#=======================================

let 
    NoMagicMethod*: MagicMethodInternal = nil

const
    NotACall* = -1i8

#=======================================
# Variables
#=======================================

var
    TypeScopes*: seq[TypeScope] = @[TypeScope()]    # the first one: the entry script's
    FileTypeScopes*: Table[string,uint32]           # by path: anything else belongs to the entry script
    RenamedTypes: bool                              # is there any type known by another name? (see: `import.as`)
    HashingCode*: bool                              # are we hashing a block, to look for its translation?

    # the names of all the methods there are, in any type or module
    MethodNames*: HashSet[string]
    MethodNamesCount*: int = 1

#=======================================
# Compile-Time Warnings
#=======================================

when sizeof(ValueObj) > 64:
    type
        FuncObj = typeof(VFunction()[])

    {.warning: "Value's inner object is large which will impact performance".}
    {.hints: on.} # Apparently we cannot disable just `Name` hints?
    {.hint: "Value's inner type is currently " & $sizeof(ValueObj) & ".".}
    {.hint: "Function's inner type is currently " & $sizeof(FuncObj) & ".".}
    {.hints: off.}

#=======================================
# Accessors
#=======================================

# Flags

when defined(NANBOX):
    # (values held inline are never read-only or dynamic:
    # they can't be shared, so there's nothing to look up)
    template readonly*(val: Value): bool =
        let v = val
        isRef(v) and IsReadOnly in heapObj(v).flags
else:
    template readonly*(val: Value): bool = IsReadOnly in val.flags
template `readonly=`*(val: Value, newVal: bool) =
    var fl = val.flags; fl[IsReadOnly] = newVal; val.flags = fl

when defined(NANBOX):
    template dynamic*(val: Value): bool =
        let v = val
        isRef(v) and IsDynamic in heapObj(v).flags
else:
    template dynamic*(val: Value): bool = IsDynamic in val.flags
template `dynamic=`*(val: Value, newVal: bool) =
    var fl = val.flags; fl[IsDynamic] = newVal; val.flags = fl

when defined(NANBOX):
    template scoped*(val: Value): bool =
        let v = val
        isRef(v) and IsScoped in heapObj(v).flags
else:
    template scoped*(val: Value): bool = IsScoped in val.flags
template `scoped=`*(val: Value, newVal: bool) =
    var fl = val.flags; fl[IsScoped] = newVal; val.flags = fl

when defined(NANBOX):
    template templateText*(val: Value): bool =
        let v {.cursor.} = val
        isRef(v) and IsTemplateText in heapObj(v).flags
else:
    template templateText*(val: Value): bool = IsTemplateText in val.flags
template `templateText=`*(val: Value, newVal: bool) =
    var fl = val.flags; fl[IsTemplateText] = newVal; val.flags = fl

when defined(NANBOX):
    # (Logicals are held inline: no need to go through the flags)
    proc b*(val: Value): VLogical {.nbInline.} =
        case val.bits:
            of NbTrueBits: True
            of NbFalseBits: False
            of NbMaybeBits: Maybe
            else: VLogical(val.flags - NonLogicalF)
else:
    template b*(val: Value): VLogical = VLogical(val.flags - NonLogicalF)
template `b=`*(val: Value, newVal: VLogical) = val.flags = val.flags - LogicalF + newVal

template makeAccessor(field, subfield: untyped) =
    template subfield*(val: Value): typeof(val.field.subfield) =
        val.field.subfield

    template `subfield=`*(val: Value, newVal: typeof(val.field.subfield)) =
        val.field.subfield = newVal

# Info

makeAccessor(info, descr)
makeAccessor(info, module)
makeAccessor(info, args)
makeAccessor(info, attrs)
makeAccessor(info, returns)
when not defined(WEB):
    makeAccessor(info, example)
makeAccessor(info, path)

# Version

makeAccessor(version, major)
makeAccessor(version, minor)
makeAccessor(version, patch)
makeAccessor(version, prerelease)
makeAccessor(version, extra)

# Function

makeAccessor(funcType, arity)
makeAccessor(funcType, fnKind)
makeAccessor(funcType, params)
makeAccessor(funcType, paramIds)
makeAccessor(funcType, main)
makeAccessor(funcType, imports)
makeAccessor(funcType, exports)
makeAccessor(funcType, memoize)
makeAccessor(funcType, bcode)
makeAccessor(funcType, pathCode)
makeAccessor(funcType, inline)
makeAccessor(funcType, scope)
makeAccessor(funcType, action)
makeAccessor(funcType, op)

# Method

makeAccessor(methType, marity)
makeAccessor(methType, mparams)
makeAccessor(methType, mparamIds)
makeAccessor(methType, mmain)
makeAccessor(methType, mimports)
makeAccessor(methType, mexports)
makeAccessor(methType, mbcode)
makeAccessor(methType, mpathCode)
makeAccessor(methType, mdistinct)
makeAccessor(methType, mpublic)
makeAccessor(methType, minline)

#=======================================
# Helpers
#=======================================

template getValuePair*(): untyped =
    ## get ValuePair value for given x and y Value objects
    ## so that we can check against given ValuePair's inside
    ## a case statement
    ##
    ## Caution: since it's a template, its value is meant to
    ## be assigned first to a variable and *then* we may use
    ## that variable. Doing something like `case getValuePair():`
    ## would lead to an infinite number of code repetitions!
    when not declared(xKind):
        let xKind {.inject.} = x.kind
    when not declared(yKind):
        let yKind {.inject.} = y.kind

    when defined(WEB):
        # JS backend trips the case-object guard on `x.iKind` if `kind != Integer`,
        # so guard the reads behind a short-circuit.
        (cast[uint32](ord(xKind)) shl 16.uint32) or
        (cast[uint32](ord(yKind))) or
        (if xKind==Integer and x.iKind==BigInteger: 1.uint32 shl 31 else: 0.uint32) or
        (if yKind==Integer and y.iKind==BigInteger: 1.uint32 shl 15 else: 0.uint32)
    else:
        (cast[uint32](ord(xKind)) shl 16.uint32) or
        (cast[uint32](ord(yKind))) or
        (cast[uint32](cast[uint32](xKind==Integer) * cast[uint32](x.iKind==BigInteger)) shl 31) or
        (cast[uint32](cast[uint32](yKind==Integer) * cast[uint32](y.iKind==BigInteger)) shl 15)

proc `||`*(va: static[ValueKind | IntegerKind], vb: static[ValueKind | IntegerKind]): uint32 {.compileTime.}=
    ## generate a ValuePair value for given va and vb Value kinds
    ## the codes are produced statically, at compile time and are
    ## meant to be used solely in a case statement
    when va is ValueKind:
        result = cast[uint32](ord(va)) shl 16
    elif va is IntegerKind:
        when va == NormalInteger:
            result = cast[uint32](ord(Integer)) shl 16
        elif va == BigInteger:
            result = cast[uint32](ord(Integer)) shl 16 or (1.uint32 shl 31)

    when vb is ValueKind:
        result = result or cast[uint32](ord(vb))
    elif vb is IntegerKind:
        when vb == NormalInteger:
            result = result or cast[uint32](ord(Integer))
        elif vb == BigInteger:
            result = result or cast[uint32](ord(Integer)) or (1.uint32 shl 15)

template fetch*(what: MagicMethods, magicMethodId: typed): untyped {.dirty.} =
    (let mgk = what.getOrDefault(magicMethodId); not mgk.isNil)

template `in`*(z: ValueKind, typeset: untyped): untyped {.dirty.} =
    contains(system.set[ValueKind](typeset), z)

#=======================================
# Methods
#=======================================

proc addType*(scope: uint32, name: string, proto: Prototype, passedOn = false) =
    ## Make given type known by that name, in given scope
    TypeScopes[scope].names[name] = proto
    if scope != proto.scope and name != proto.name: RenamedTypes = true
    if passedOn: TypeScopes[scope].passedOn.incl(name)
    else: TypeScopes[scope].passedOn.excl(name)

proc isPassedOn*(scope: uint32, name: string): bool =
    name in TypeScopes[scope].passedOn

proc setType*(scope: uint32, tid: string, proto: Prototype) {.inline.} =
    proto.scope = scope
    addType(scope, tid, proto)

proc getType*(tid: string, scope: uint32 = 0): Prototype =
    ## Get type by name, as seen from given scope
    ## (or nil, if there isn't any)
    var current = scope
    while true:
        result = TypeScopes[current].names.getOrDefault(tid, nil)
        if current == 0 or not result.isNil: return
        current = TypeScopes[current].parent

proc getType*(v: Value): Prototype {.inline.} =
    getType(v.tid, v.tscope)

proc sameType*(x, y: Prototype): bool {.inline.} =
    ## Is it the same type? (even if it has been redefined since)
    x == y or (x.scope == y.scope and x.name == y.name)

func sameUserType*(x, y: Value): bool =
    ## Do both names stand for the same type?
    let sameName = x.tid == y.tid
    if sameName and x.tscope == y.tscope: return true
    {.cast(noSideEffect).}:
        # (different names are different types, unless we've renamed any)
        if not sameName and not RenamedTypes: return false
        let xproto = getType(x)
        let yproto = getType(y)
        # (native types aren't defined anywhere: `:i32` is the same one, everywhere)
        if xproto.isNil and yproto.isNil: return sameName and isNativeNumberName(x.tid)
        return xproto == yproto

proc newTypeScope*(parent: uint32, file: string = ""): uint32 =
    TypeScopes.add(TypeScope(parent: parent, file: file))
    uint32(TypeScopes.high)

proc typeScopeOf*(path: string): uint32 {.inline.} =
    FileTypeScopes.getOrDefault(path, 0)

proc newPrototype*(name: string, content: ValueDict, inherits: Value, fields: ValueDict = newOrderedTable[string,Value](), super: ValueDict = newOrderedTable[string,Value]()): Prototype {.inline.} =
    for k,v in content:
        if v.kind == Method and not MethodNames.containsOrIncl(k):
            inc MethodNamesCount
    Prototype(name: name, content: content, inherits: inherits, fields: fields, super: super)

when not defined(WEB):
    proc cancel*(tsk: VTask) =
        ## Move given task to the cancelled state and tear down its
        ## underlying handle (subprocess or in-process producer's cancel hook).
        ## Idempotent, calling on a non-pending task is a no-op.
        if tsk.state != taskPending:
            return
        tsk.state = taskCancelled
        if not tsk.process.isNil and tsk.process.running:
            tsk.process.terminateAll()
        if not tsk.cancelHandle.isNil:
            try: tsk.cancelHandle()
            except CatchableError: discard
