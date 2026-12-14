#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/ffi.nim
#=======================================================

## Calling native (C) functions - and being called back by them.
##
## A native function is declared once, with a signature
## (see: `library`), and then it's a normal Arturo function:
## arguments are converted & checked according to the signature,
## and the result is converted back into an Arturo value.
##
## Signature notation:
##
##   x :i32           int32_t x
##   'x :i32          int32_t* x  (written back to the given variable)
##   xs [:i32]        int32_t* xs (from a block - or a :binary)
##   xs [4 :i32]      int32_t* xs, to exactly 4 items
##                    (in a struct: int32_t xs[4], stored inline)
##   'xs [:i32]       same, written back to the given variable
##   p :vector2       struct vector2 p   (a type defined with `define`)
##   'p :vector2      struct vector2* p  (written back)
##   cb [[a :i32] :i32]   int32_t (*cb)(int32_t a)
##   ... t :f64       variadic arguments, with fixed types
##   ...              variadic arguments: types from the values

#=======================================
# Libraries
#=======================================

import std/[dynlib, os, sequtils, strutils, tables]

import extras/libffi

import helpers/csources
import helpers/natives
import helpers/objects

when defined(BUNDLE):
    import vm/bundle/resources

import vm/[errors, exec, globals, opcodes, stack]
import vm/values/[comparison, value, printable]
import vm/values/custom/[vrational, vsymbol]

#=======================================
# Types
#=======================================

type
    NativeKind* = enum
        nkVoid
        nkNumber
        nkBool
        nkString
        nkPointer
        nkBinary
        nkStruct
        nkArray
        nkFixed         # an array of a fixed number of items
        nkCallback

    NativeField* = object
        name*       : string
        t*          : NativeType
        offset*     : int

    NativeType* = ref object
        name*       : string
        size*       : int
        align*      : int
        ffi*        : ptr FfiType
        ffiStruct   : FfiType               # (for structs & fixed arrays)
        ffiElements : seq[ptr FfiType]

        case kind*: NativeKind:
            of nkNumber:
                num*        : NativeNumber
            of nkStruct:
                proto*      : Prototype
                fields*     : seq[NativeField]
            of nkArray, nkFixed:
                elem*       : NativeType
                count*      : int               # (fixed arrays only)
            of nkCallback:
                sig*        : NativeSignature
            else:
                discard

    NativeParam* = object
        name*       : string
        t*          : NativeType
        byRef*      : bool

    NativeSignature* = ref object
        params*     : seq[NativeParam]
        ret*        : NativeType
        variadic*   : bool          # there's a `...`
        fixed*      : int           # number of parameters before the `...`
        open*       : bool          # just `...`, at the end: the extra arguments come in a block
        prepared    : bool
        cif         : FfiCif
        atypes      : seq[ptr FfiType]

    NativeFunction* = ref object
        name*       : string
        symbol*     : string
        library*    : string
        address*    : pointer
        sig*        : NativeSignature
        owner*      : RootRef           # whatever the address belongs to (when it's a :pointer we were given)
        free*       : pointer           # the C function that frees what we get from this one (if any)

    # memory we allocated ourselves
    # (freed along with the last :pointer value referring to it)
    NativeMemoryObj = object of RootObj
        address     : pointer

    NativeMemory = ref NativeMemoryObj

    # something given to us by a library, along with the function
    # that frees it (called with the last :pointer referring to it)
    NativeHandleObj = object of RootObj
        address     : pointer
        free        : proc (p: pointer) {.cdecl, raises: [].}

    NativeHandle = ref NativeHandleObj

    # a C function pointer, calling an Arturo function
    NativeCallbackObj = object of RootObj
        sig         : NativeSignature
        fun         : Value
        closure     : pointer
        code        : pointer
        cif         : FfiCif
        atypes      : seq[ptr FfiType]
        arena       : seq[pointer]       # memory used by the last returned value

    NativeCallback = ref NativeCallbackObj

    # everything allocated during a call,
    # to be freed when it's done
    WriteBack = object
        target      : Value             # the Literal/PathLiteral given
        current     : Value             # its value, before the call
        t           : NativeType
        address     : pointer           # where the value is
        count       : int               # for arrays: the number of items; -1 otherwise

    CallContext = object
        fn          : string
        arena       : seq[pointer]
        callbacks   : seq[NativeCallback]
        writebacks  : seq[WriteBack]

#=======================================
# Globals
#=======================================

var
    NativeLibraries     = initTable[string, LibHandle]()

    # the libraries `foreign` looks into
    # (the ones loaded with `import.library`, in order)
    SearchedLibraries   : seq[(string, LibHandle)]
    ProcessLibrary      : LibHandle = nil
    NativeTypes         = initTable[string, NativeType]()

    # an error raised by Arturo code, while running as a callback:
    # we cannot let it go through C code, so we keep it here,
    # and raise it again once we are back
    PendingCallbackError: ref Exception = nil

#=======================================
# Destructors
#=======================================

proc `=destroy`(m: NativeMemoryObj) =
    if not m.address.isNil:
        dealloc(m.address)

proc `=destroy`(h: NativeHandleObj) =
    if not h.address.isNil:
        h.free(h.address)

proc `=destroy`(cb: NativeCallbackObj) =
    if not cb.closure.isNil:
        ffi_closure_free(cb.closure)
    for p in cb.arena:
        dealloc(p)
    `=destroy`(cb.arena)
    `=destroy`(cb.atypes)
    `=destroy`(cb.fun)
    `=destroy`(cb.sig)

#=======================================
# Threads
#=======================================

when defined(windows):
    proc GetCurrentThreadId(): uint32 {.importc, stdcall, dynlib: "kernel32".}
    let MainThread = GetCurrentThreadId()
    template onMainThread(): bool = GetCurrentThreadId() == MainThread
else:
    type PThread {.importc: "pthread_t", header: "<pthread.h>".} = object
    proc pthread_self(): PThread {.importc, header: "<pthread.h>".}
    proc pthread_equal(a, b: PThread): cint {.importc, header: "<pthread.h>".}
    let MainThread = pthread_self()
    template onMainThread(): bool = pthread_equal(pthread_self(), MainThread) != 0

#=======================================
# Helpers
#=======================================

template at(p: pointer, offset: int): pointer =
    cast[pointer](cast[int](p) + offset)

proc load[T](src: pointer): T {.inline.} =
    # read a `T` from any address
    # (e.g. a field of a packed struct: not necessarily aligned)
    copyMem(addr result, src, sizeof(T))

proc store[T](dest: pointer, v: T) {.inline.} =
    # write a `T` to any address
    var x = v
    copyMem(dest, addr x, sizeof(T))

func alignedTo(n: int, align: int): int {.inline.} =
    (n + align - 1) and not (align - 1)

proc describe(v: Value): string =
    if v.kind in {Null, Nothing}:
        return ":" & ($(v.kind)).toLowerAscii()
    result = $(v)
    if result.len > 40:
        result = result[0..36] & "..."
    if v.kind == Object:
        result &= " :" & v.proto.name
    else:
        result &= " :" & ($(v.kind)).toLowerAscii()

proc describe*(t: NativeType): string =
    case t.kind:
        of nkArray      : "[:" & t.elem.name & "]"
        of nkFixed      : "[" & $t.count & " " & describe(t.elem) & "]"
        of nkCallback   : ":function"
        else            : ":" & t.name

proc allocIn(ctx: var CallContext, size: int): pointer {.inline.} =
    result = alloc0(max(size, 8))
    ctx.arena.add(result)

proc freeAll(ctx: var CallContext) =
    for p in ctx.arena:
        dealloc(p)
    ctx.arena.setLen(0)
    ctx.callbacks.setLen(0)
    ctx.writebacks.setLen(0)

proc toFloat(v: Value): float {.inline.} =
    case v.kind:
        of Floating     : v.f
        of Rational     : toFloat(v.rat)
        of Integer      :
            if v.iKind == NormalInteger: float(v.i)
            else: parseFloat($(v))
        else            : 0.0

#=======================================
# Native types
#=======================================

proc newNumberType(name: string, n: NativeNumber): NativeType =
    result = NativeType(kind: nkNumber, name: name, num: n, size: NativeSizes[n], align: NativeSizes[n])
    result.ffi = case n:
        of nnI8     : addr ffi_type_sint8
        of nnI16    : addr ffi_type_sint16
        of nnI32    : addr ffi_type_sint32
        of nnI64    : addr ffi_type_sint64
        of nnU8     : addr ffi_type_uint8
        of nnU16    : addr ffi_type_uint16
        of nnU32    : addr ffi_type_uint32
        of nnU64    : addr ffi_type_uint64
        of nnF32    : addr ffi_type_float
        of nnF64    : addr ffi_type_double

proc newPointerLike(kind: NativeKind, name: string): NativeType =
    result = NativeType(kind: kind, name: name, size: sizeof(pointer), align: sizeof(pointer))
    result.ffi = addr ffi_type_pointer

proc builtinNativeType(t: ValueKind): NativeType =
    case t:
        of Integer      : newNumberType("integer", nnI64)
        of Floating     : newNumberType("floating", nnF64)
        of Logical      :
            var res = NativeType(kind: nkBool, name: "logical", size: 1, align: 1)
            res.ffi = addr ffi_type_uint8
            res
        of String       : newPointerLike(nkString, "string")
        of Pointer      : newPointerLike(nkPointer, "pointer")
        of Binary       : newPointerLike(nkBinary, "binary")
        of Nothing      :
            var res = NativeType(kind: nkVoid, name: "nothing", size: 0, align: 1)
            res.ffi = addr ffi_type_void
            res
        else            :
            Error_InvalidNativeType(($t).toLowerAscii(), "Supported Arturo types: :integer :floating :logical :string :pointer :binary :nothing")
            nil

proc parseSignature*(params: Value, ret: Value, name: string): NativeSignature
proc nativeTypeOf*(tp: Value): NativeType

proc structNativeType(tid: string, proto: Prototype): NativeType =
    result = NativeType(kind: nkStruct, name: tid, proto: proto)

    # (packed: no padding at all - every field right after the previous one)
    let packed = proto.packed

    var offset = 0
    var align = 1

    for fieldName, fieldType in proto.fields:
        let isFixed = fieldType.kind == Block and fieldType.a.len == 2 and fieldType.a[0].kind == Integer
        if not isFixed and (fieldType.kind != Type or (fieldType.tpKind == BuiltinType and fieldType.t == Any)):
            Error_InvalidNativeType(tid, "Every field of a type used as a C struct must have a single type, e.g.: `define :" & tid & " [x :i32 y :i32]` (or be an array of a fixed size, e.g. `xs [4 :i32]`)")

        let ft = nativeTypeOf(fieldType)
        if ft.kind in {nkVoid, nkArray, nkCallback}:
            Error_InvalidNativeType(tid, "Field `" & fieldName & "` cannot be of type " & describe(ft))

        if not packed:
            offset = alignedTo(offset, ft.align)
            align = max(align, ft.align)
        result.fields.add(NativeField(name: fieldName, t: ft, offset: offset))
        offset += ft.size

    if result.fields.len == 0:
        Error_InvalidNativeType(tid, "A type used as a C struct must have typed fields, e.g.: `define :" & tid & " [x :i32 y :i32]`")

    result.size = alignedTo(offset, align)
    result.align = align

    for f in result.fields:
        result.ffiElements.add(f.t.ffi)
    result.ffiElements.add(nil)

    result.ffiStruct = FfiType(
        size: 0, alignment: 0,
        `type`: FFI_TYPE_STRUCT,
        elements: addr result.ffiElements[0]
    )
    result.ffi = addr result.ffiStruct

proc fixedNativeType(count: int, elem: NativeType): NativeType =
    ## an array of exactly `count` items: stored inline, in a struct
    ## (as a parameter: a pointer to them)
    result = NativeType(kind: nkFixed, name: "array", elem: elem, count: count)
    result.size = alignedTo(elem.size, elem.align) * count
    result.align = elem.align

    # libffi has no arrays: in a struct, it's
    # laid out just like `count` fields of its type
    for i in 0..<count:
        result.ffiElements.add(elem.ffi)
    result.ffiElements.add(nil)

    result.ffiStruct = FfiType(
        size: 0, alignment: 0,
        `type`: FFI_TYPE_STRUCT,
        elements: addr result.ffiElements[0]
    )
    result.ffi = addr result.ffiStruct

proc nativeTypeOf*(tp: Value): NativeType =
    ## get the native type for given type specification:
    ## a :type (`:i32`, `:string`, `:vector2`, ...),
    ## `[:T]` for arrays, `[N :T]` for arrays of exactly
    ## N items, or `[[params] :ret]` for callbacks
    if tp.kind == Block:
        if tp.a.len == 1 and tp.a[0].kind == Type:
            let elem = nativeTypeOf(tp.a[0])
            if elem.kind in {nkVoid, nkArray, nkCallback}:
                Error_InvalidNativeType("[" & $(tp.a[0]) & "]", "Arrays can only hold numbers, logicals, strings, pointers or structs")
            result = newPointerLike(nkArray, "array")
            result.elem = elem
            return
        elif tp.a.len == 2 and tp.a[0].kind == Integer and tp.a[1].kind in {Type, Block}:
            if tp.a[0].iKind != NormalInteger or tp.a[0].i <= 0:
                Error_InvalidNativeType($(tp), "The number of items must be positive, e.g. `[4 :f32]`")
            let elem = nativeTypeOf(tp.a[1])
            if elem.kind in {nkVoid, nkArray, nkCallback}:
                Error_InvalidNativeType($(tp), "Arrays can only hold numbers, logicals, strings, pointers, structs or arrays of a fixed size")
            return fixedNativeType(tp.a[0].i, elem)
        elif tp.a.len == 2 and tp.a[0].kind == Block and tp.a[1].kind == Type:
            result = newPointerLike(nkCallback, "function")
            result.sig = parseSignature(tp.a[0], tp.a[1], "callback")
            if result.sig.variadic:
                Error_InvalidNativeType("function", "Callbacks cannot be variadic")
            return
        else:
            Error_InvalidNativeType($(tp), "Use `[:T]` for arrays, `[N :T]` for arrays of exactly N items or `[[params] :T]` for callbacks")

    if tp.kind != Type:
        Error_InvalidNativeType($(tp))

    if tp.tpKind == BuiltinType:
        return builtinNativeType(tp.t)

    let tid = tp.tid
    var n: NativeNumber
    if nativeNumber(tid, n):
        if (let cached = NativeTypes.getOrDefault(tid, nil); not cached.isNil):
            return cached
        result = newNumberType(tid, n)
        NativeTypes[tid] = result
        return

    let proto = getType(tp)
    if proto.isNil:
        Error_InvalidNativeType(tid, "Not a native type, nor a type defined with `define`")

    # structs are cached, as long as their
    # definition doesn't change
    if (let cached = NativeTypes.getOrDefault(tid, nil); not cached.isNil and cached.kind == nkStruct and cached.proto == proto):
        return cached

    result = structNativeType(tid, proto)
    NativeTypes[tid] = result

#=======================================
# Signatures
#=======================================

proc packedInside(t: NativeType): bool =
    ## is there a packed struct in it, stored inline?
    ## (libffi only knows how C lays out structs normally,
    ## so these cannot be passed or returned by value)
    case t.kind:
        of nkStruct:
            if t.proto.packed: return true
            for f in t.fields:
                if packedInside(f.t): return true
            false
        of nkFixed: packedInside(t.elem)
        else: false

proc parseSignature*(params: Value, ret: Value, name: string): NativeSignature =
    ## parse a parameter block (`[x :i32 'y :f64 ...]`)
    ## along with the return type
    result = NativeSignature()

    var i = 0
    let items {.cursor.} = params.a
    while i < items.len:
        let item {.cursor.} = items[i]

        if item.kind == Symbol and item.m == longellipsis:
            if result.variadic:
                Error_InvalidNativeDeclaration(name, "Only one `...` is allowed")
            result.variadic = true
            result.fixed = result.params.len
            if result.fixed == 0:
                Error_InvalidNativeDeclaration(name, "A variadic C function needs at least one parameter before `...`")
            i += 1
            continue

        if item.kind notin {Word, Literal}:
            Error_InvalidNativeDeclaration(name, "Expected a parameter name, found: " & $(item))

        if i + 1 >= items.len or items[i+1].kind notin {Type, Block}:
            Error_InvalidNativeDeclaration(name, "Parameter `" & item.s & "` needs a type, e.g. `" & item.s & " :i32`")

        let t = nativeTypeOf(items[i+1])
        if t.kind == nkVoid:
            Error_InvalidNativeDeclaration(name, "Parameter `" & item.s & "` cannot be :nothing")
        if item.kind != Literal and t.kind == nkStruct and packedInside(t):
            Error_InvalidNativeDeclaration(name, "Parameter `" & item.s & "` is a packed struct: pass it by reference, e.g. `'" & item.s & " :" & t.name & "`")

        result.params.add(NativeParam(name: item.s, t: t, byRef: item.kind == Literal))
        i += 2

    if result.variadic and result.fixed == result.params.len:
        result.open = true

    result.ret = nativeTypeOf(ret)
    if result.ret.kind in {nkArray, nkFixed, nkCallback, nkBinary}:
        Error_InvalidNativeDeclaration(name, "Cannot return " & describe(result.ret) & " - use :pointer instead")
    if result.ret.kind == nkStruct and packedInside(result.ret):
        Error_InvalidNativeDeclaration(name, "Cannot return a packed struct - use :pointer instead")

proc paramFfiType(p: NativeParam): ptr FfiType {.inline.} =
    # (a fixed array is always passed as a pointer, like in C)
    if p.byRef or p.t.kind == nkFixed: addr ffi_type_pointer
    else: p.t.ffi

proc prepare(sig: NativeSignature, extra: seq[ptr FfiType] = @[]) =
    ## prepare the libffi call interface
    ## (once - unless it's an "open" variadic function)
    if sig.prepared and not sig.open:
        return

    sig.atypes.setLen(0)
    for p in sig.params:
        sig.atypes.add(paramFfiType(p))
    for e in extra:
        sig.atypes.add(e)

    let argsPtr = if sig.atypes.len > 0: addr sig.atypes[0] else: nil

    let status =
        if sig.variadic:
            ffi_prep_cif_var(addr sig.cif, FFI_DEFAULT_ABI, cuint(sig.fixed), cuint(sig.atypes.len), sig.ret.ffi, argsPtr)
        else:
            ffi_prep_cif(addr sig.cif, FFI_DEFAULT_ABI, cuint(sig.atypes.len), sig.ret.ffi, argsPtr)

    if status != FFI_OK:
        Error_InvalidNativeDeclaration("", "libffi couldn't prepare a call with this signature (status: " & $status & ")")

    sig.prepared = true

#=======================================
# Reading native values
#=======================================

proc readNumber(src: pointer, n: NativeNumber): Value =
    case n:
        of nnI8     : newInteger(int(load[int8](src)))
        of nnI16    : newInteger(int(load[int16](src)))
        of nnI32    : newInteger(int(load[int32](src)))
        of nnI64    : newInteger(int(load[int64](src)))
        of nnU8     : newInteger(int(load[uint8](src)))
        of nnU16    : newInteger(int(load[uint16](src)))
        of nnU32    : newInteger(int(load[uint32](src)))
        of nnU64    :
            let u = load[uint64](src)
            if u > uint64(high(int)): newInteger($u)
            else: newInteger(int(u))
        of nnF32    : newFloating(float(load[float32](src)))
        of nnF64    : newFloating(load[float64](src))

proc readNative*(src: pointer, t: NativeType): Value =
    ## read a value of native type `t`, stored at `src`
    case t.kind:
        of nkVoid       : VNULL
        of nkNumber     : readNumber(src, t.num)
        of nkBool       : newLogical(load[uint8](src) != 0)
        of nkString     :
            let s = load[cstring](src)
            if s.isNil: VNULL
            else: newString($s)
        of nkPointer,
           nkBinary,
           nkArray,
           nkCallback   :
            let p = load[pointer](src)
            if p.isNil: VNULL
            else: newPointer(p)
        of nkStruct     :
            # (a NULL pointer is `null` - which the field's own type
            # wouldn't take, when the object is made: so, the field
            # gets a value of that type first, and `null` right after)
            var values: ValueArray
            var nulls: seq[string]
            for f in t.fields:
                let v = readNative(at(src, f.offset), f.t)
                if v.kind == Null and f.t.kind in {nkString, nkPointer, nkBinary}:
                    nulls.add(f.name)
                    values.add(case f.t.kind:
                        of nkString     : newString("")
                        of nkBinary     : newBinary()
                        else            : newPointer(nil))
                else:
                    values.add(v)
            let res = generateNewObject(t.proto, values)
            for name in nulls:
                res.o[name] = VNULL
            res
        of nkFixed      :
            let elemSize = alignedTo(t.elem.size, t.elem.align)
            var items = newSeqOfCap[Value](t.count)
            for i in 0..<t.count:
                items.add(readNative(at(src, i * elemSize), t.elem))
            newBlock(items)

#=======================================
# Writing native values
#=======================================

proc writeNumber(dest: pointer, n: NativeNumber, bits: uint64) {.inline.} =
    case n:
        of nnI8, nnU8   : store[uint8](dest, uint8(bits and 0xFF))
        of nnI16, nnU16 : store[uint16](dest, uint16(bits and 0xFFFF))
        of nnI32, nnU32 : store[uint32](dest, uint32(bits and 0xFFFF_FFFF'u64))
        of nnI64, nnU64 : store[uint64](dest, bits)
        else            : discard

proc newCallback(sig: NativeSignature, fun: Value): NativeCallback
proc plainBytes(t: NativeType): bool

proc writeNative(v: Value, t: NativeType, dest: pointer, ctx: var CallContext, param: string) =
    ## write Arturo value `v` as native type `t` at `dest`,
    ## or complain if it's not possible
    template wrong(hint: string = "") =
        if ctx.fn.len == 0:
            # not for a call: for `to.as:`
            Error_InvalidNativeValue(param, describe(t), describe(v), hint)
        else:
            Error_InvalidNativeArgument(ctx.fn, param, describe(t), describe(v), hint)

    case t.kind:
        of nkVoid:
            wrong()

        of nkNumber:
            if t.num in NativeFloats:
                if v.kind notin {Integer, Floating, Rational}: wrong()
                if t.num == nnF32: store[float32](dest, float32(toFloat(v)))
                else: store[float64](dest, toFloat(v))
            else:
                var bits: uint64
                if v.kind notin {Integer, Char}: wrong()
                if not nativeInteger(v, t.num, bits):
                    wrong("The value doesn't fit in :" & t.name)
                writeNumber(dest, t.num, bits)

        of nkBool:
            if v.kind != Logical or (v != VTRUE and v != VFALSE): wrong()
            store[uint8](dest, (if v == VTRUE: 1'u8 else: 0'u8))

        of nkString:
            case v.kind:
                of Null     : store[pointer](dest, nil)
                of String   :
                    let buf = ctx.allocIn(v.s.len + 1)
                    if v.s.len > 0: copyMem(buf, unsafeAddr v.s[0], v.s.len)
                    store[pointer](dest, buf)
                else        : wrong()

        of nkPointer:
            case v.kind:
                of Null     : store[pointer](dest, nil)
                of Pointer  : store[pointer](dest, v.pt.address)
                of Binary   : store[pointer](dest, (if v.n.len > 0: addr v.n[0] else: nil))
                of String   :
                    let buf = ctx.allocIn(v.s.len + 1)
                    if v.s.len > 0: copyMem(buf, unsafeAddr v.s[0], v.s.len)
                    store[pointer](dest, buf)
                else        : wrong()

        of nkBinary:
            case v.kind:
                of Null     : store[pointer](dest, nil)
                of Binary   : store[pointer](dest, (if v.n.len > 0: addr v.n[0] else: nil))
                of Pointer  : store[pointer](dest, v.pt.address)
                else        : wrong()

        of nkStruct:
            case v.kind:
                of Object:
                    if not sameType(v.proto, t.proto): wrong()
                    for f in t.fields:
                        writeNative(v.o.getOrDefault(f.name, VNULL), f.t, at(dest, f.offset), ctx, (if param.len == 0: f.name else: param & "\\" & f.name))
                of Dictionary:
                    for f in t.fields:
                        if not v.d.hasKey(f.name): wrong("Missing field: " & f.name)
                        writeNative(v.d[f.name], f.t, at(dest, f.offset), ctx, (if param.len == 0: f.name else: param & "\\" & f.name))
                of Block:
                    if v.a.len != t.fields.len:
                        wrong("Expected " & $t.fields.len & " values")
                    for i, f in t.fields:
                        writeNative(v.a[i], f.t, at(dest, f.offset), ctx, (if param.len == 0: f.name else: param & "\\" & f.name))
                else:
                    wrong()

        of nkArray:
            case v.kind:
                of Null     : store[pointer](dest, nil)
                of Binary   : store[pointer](dest, (if v.n.len > 0: addr v.n[0] else: nil))
                of Pointer  : store[pointer](dest, v.pt.address)
                of Block    :
                    let elemSize = alignedTo(t.elem.size, t.elem.align)
                    let buf = ctx.allocIn(elemSize * v.a.len)
                    for i, item in v.a:
                        writeNative(item, t.elem, at(buf, i * elemSize), ctx, param & "\\" & $i)
                    store[pointer](dest, buf)
                else        : wrong()

        of nkFixed:
            case v.kind:
                of Block    :
                    if v.a.len != t.count:
                        wrong("Expected " & $t.count & " items, got " & $v.a.len)
                    let elemSize = alignedTo(t.elem.size, t.elem.align)
                    for i, item in v.a:
                        writeNative(item, t.elem, at(dest, i * elemSize), ctx, param & "\\" & $i)
                of Binary   :
                    if not plainBytes(t): wrong()
                    if v.n.len != t.size:
                        wrong("Expected " & $t.size & " bytes, got " & $v.n.len)
                    copyMem(dest, unsafeAddr v.n[0], t.size)
                else        : wrong()

        of nkCallback:
            case v.kind:
                of Null     : store[pointer](dest, nil)
                of Pointer  : store[pointer](dest, v.pt.address)
                of Function :
                    if v.arity != t.sig.params.len:
                        wrong("The function must take " & $t.sig.params.len & " arguments")
                    let cb = newCallback(t.sig, v)
                    ctx.callbacks.add(cb)
                    store[pointer](dest, cb.code)
                else        : wrong()

#=======================================
# Callbacks
#=======================================

proc callbackHandler(cif: ptr FfiCif, ret: pointer, args: ptr pointer, userData: pointer) {.cdecl.} =
    if not onMainThread():
        stderr.write "\nFatal: a native callback was called from another thread - this is not supported\n"
        quit(1)

    let cb = cast[NativeCallback](userData)
    let sig = cb.sig

    if not ret.isNil and sig.ret.kind != nkVoid:
        zeroMem(ret, max(sig.ret.size, sizeof(uint64)))

    # an earlier call failed:
    # don't do anything until we're back
    if not PendingCallbackError.isNil:
        return

    try:
        for p in cb.arena: dealloc(p)
        cb.arena.setLen(0)

        let argv = cast[ptr UncheckedArray[pointer]](args)
        var values: ValueArray
        for i, p in sig.params:
            var src = argv[i]
            if p.byRef or p.t.kind == nkFixed:
                src = cast[ptr pointer](src)[]
                if src.isNil:
                    values.add(VNULL)
                    continue
            values.add(readNative(src, p.t))

        let before = SP
        callFunction(cb.fun, "<callback>", values)

        if sig.ret.kind != nkVoid:
            if SP <= before:
                Error_InvalidNativeCallback("The function didn't return a value (expected " & describe(sig.ret) & ")")
            let res = stack.pop()

            var ctx = CallContext(fn: "<callback>")
            if sig.ret.kind == nkNumber and sig.ret.num in NativeIntegers:
                # libffi wants a full machine word here,
                # sign-/zero-extended
                var bits: uint64
                if res.kind notin {Integer, Char} or not nativeInteger(res, sig.ret.num, bits):
                    Error_InvalidNativeCallback("Expected a return value of type " & describe(sig.ret) & ", got: " & describe(res))
                if sig.ret.num in NativeUnsigned:
                    cast[ptr uint64](ret)[] = bits
                else:
                    let shift = 64 - 8 * NativeSizes[sig.ret.num]
                    cast[ptr int64](ret)[] = (cast[int64](bits shl shift)) shr shift
            else:
                writeNative(res, sig.ret, ret, ctx, "<return value>")
                # whatever got allocated, is valid
                # until the next call
                cb.arena = move ctx.arena
    except Exception as e:
        PendingCallbackError = e

proc newCallback(sig: NativeSignature, fun: Value): NativeCallback =
    result = NativeCallback(sig: sig, fun: fun)

    for p in sig.params:
        result.atypes.add(paramFfiType(p))

    let argsPtr = if result.atypes.len > 0: addr result.atypes[0] else: nil
    if ffi_prep_cif(addr result.cif, FFI_DEFAULT_ABI, cuint(result.atypes.len), sig.ret.ffi, argsPtr) != FFI_OK:
        Error_InvalidNativeCallback("libffi couldn't prepare the callback")

    result.closure = ffi_closure_alloc(FFI_CLOSURE_SIZE, addr result.code)
    if result.closure.isNil:
        Error_InvalidNativeCallback("Couldn't allocate the callback")

    if ffi_prep_closure_loc(result.closure, addr result.cif, callbackHandler, cast[pointer](result), result.code) != FFI_OK:
        Error_InvalidNativeCallback("libffi couldn't prepare the callback")

proc newCallbackPointer*(sig: NativeSignature, fun: Value): Value =
    ## a C function pointer calling given Arturo function,
    ## alive for as long as the :pointer is
    if fun.arity != sig.params.len:
        Error_InvalidNativeCallback("The function must take " & $sig.params.len & " arguments")
    let cb = newCallback(sig, fun)
    newPointer(cb.code, 0, cb)

#=======================================
# Libraries
#=======================================

proc libraryCandidates(name: string): seq[string] =
    if name.contains({'/', '\\'}) or name.endsWith(".dylib") or name.endsWith(".dll") or name.endsWith(".so") or name.contains(".so."):
        return @[name]

    when defined(windows):
        if name in ["c", "m"]:
            result.add("msvcrt.dll")
        result.add(name & ".dll")
        result.add("lib" & name & ".dll")
    elif defined(macosx):
        if name in ["c", "m"]:
            result.add("/usr/lib/libSystem.B.dylib")
        for prefix in ["", "/opt/homebrew/lib/", "/usr/local/lib/", "/opt/local/lib/"]:
            result.add(prefix & "lib" & name & ".dylib")
        result.add(name & ".framework/" & name)
    else:
        if name in ["c", "m"]:
            result.add("lib" & name & ".so.6")
        result.add("lib" & name & ".so")
        for version in countdown(9, 0):
            result.add("lib" & name & ".so." & $version)

proc loadNativeLibrary*(names: seq[string]): (string, LibHandle) =
    ## load the first library found
    ## (every library loaded stays loaded)
    var notCompiled = ""
    for name in names:
        when defined(BUNDLE):
            if (let library = getBundledLibrary(name); library != ""):
                if not NativeLibraries.hasKey(library):
                    let handle = loadLib(library)
                    if handle.isNil: continue
                    NativeLibraries[library] = handle
                return (name, NativeLibraries[library])

        if name.isCSource():
            # our own C code: the library is made from it
            if not fileExists(name): continue
            let library = getCompiledLibrary(name)
            if library == "":
                notCompiled = name
                continue
            if not NativeLibraries.hasKey(library):
                let handle = loadLib(library)
                if handle.isNil: continue
                NativeLibraries[library] = handle
            return (absolutePath(name), NativeLibraries[library])

        for candidate in libraryCandidates(name):
            if (let handle = NativeLibraries.getOrDefault(candidate, nil); not handle.isNil):
                return (candidate, handle)
            let handle = loadLib(candidate)
            if not handle.isNil:
                NativeLibraries[candidate] = handle
                return (candidate, handle)

    if notCompiled != "":
        Error_NoCompilerFound(notCompiled)
    Error_LibraryNotLoaded(names.join(", "))

proc nativeSymbol*(lib: (string, LibHandle), symbol: string): pointer =
    result = lib[1].symAddr(symbol.cstring)
    if result.isNil:
        Error_LibrarySymbolNotFound(lib[0], symbol)

proc importNativeLibrary*(names: seq[string]) =
    ## load given library (the first one found) 
    ## & look into it for every `foreign` function from now on
    let lib = loadNativeLibrary(names)
    for searched in SearchedLibraries.mitems:
        if searched[1] == lib[1]:
            return
        # (a C file that has changed since: the new one takes its place)
        if searched[0] == lib[0]:
            searched = lib
            return
    SearchedLibraries.add(lib)

proc searchSymbol(symbol: string): (string, pointer) =
    ## look for given symbol in every library imported,
    ## and then in the process itself (libc, libm, ...)
    for lib in SearchedLibraries:
        let address = lib[1].symAddr(symbol.cstring)
        if not address.isNil:
            return (lib[0], address)

    if ProcessLibrary.isNil:
        ProcessLibrary = loadLib()
    if not ProcessLibrary.isNil:
        let address = ProcessLibrary.symAddr(symbol.cstring)
        if not address.isNil:
            return ("<process>", address)

    when defined(windows):
        # the C runtime is not part of the executable's
        # own symbols on Windows: let's look there too
        let crt = loadNativeLibrary(@["msvcrt.dll"])
        let address = crt[1].symAddr(symbol.cstring)
        if not address.isNil:
            return (crt[0], address)

    var searched: seq[string]
    for lib in SearchedLibraries:
        searched.add(lib[0])
    searched.add("<process>")
    Error_LibrarySymbolNotFound(searched.join(", "), symbol)

#=======================================
# Calling
#=======================================

proc variadicType(v: Value, fn: string, i: int): NativeType =
    ## the native type of a value passed as a variadic argument,
    ## when the signature doesn't say (C's default promotions apply:
    ## all integers are passed as 64 bits, all floats as doubles)
    case v.kind:
        of Integer, Char    : NativeTypes.mgetOrPut("i64", newNumberType("i64", nnI64))
        of Floating,
           Rational         : NativeTypes.mgetOrPut("f64", newNumberType("f64", nnF64))
        of Logical          : NativeTypes.mgetOrPut("i64", newNumberType("i64", nnI64))
        of String           : builtinNativeType(String)
        of Null, Pointer,
           Binary           : builtinNativeType(Pointer)
        else                :
            Error_InvalidNativeArgument(fn, "..." & $i, ":integer :floating :string :pointer :binary", describe(v))
            nil

proc fetchTarget(target: Value): Value {.inline.} =
    if target.kind == Literal:
        Syms.getOrDefault(target.s, nil)
    else:
        FetchPathSym(target.p)

proc storeTarget(target: Value, v: Value) {.inline.} =
    if target.kind == Literal:
        SetSym(target.s, v)
    else:
        SetPathSym(target.p, v)

proc prepareArgument(ctx: var CallContext, p: NativeParam, v: Value, slot: pointer) =
    ## fill in the argument `slot` for parameter `p`, with value `v`
    let t = p.t

    if t.kind in {nkArray, nkFixed}:
        # an array is always passed as a pointer:
        # `'xs` just means "write it back"
        var actual = v
        if v.kind in {Literal, PathLiteral}:
            if not p.byRef:
                Error_InvalidNativeArgument(ctx.fn, p.name, describe(t), describe(v), "Declare the parameter as `'" & p.name & "` to pass a variable by reference")
            actual = fetchTarget(v)
            if actual.isNil: actual = VNULL

        if t.kind == nkArray:
            writeNative(actual, t, slot, ctx, p.name)
        else:
            # exactly as many items as it says
            case actual.kind:
                of Null     : cast[ptr pointer](slot)[] = nil
                of Pointer  : cast[ptr pointer](slot)[] = actual.pt.address
                of Binary   :
                    if not plainBytes(t):
                        Error_InvalidNativeArgument(ctx.fn, p.name, describe(t), describe(actual))
                    if actual.n.len != t.size:
                        Error_InvalidNativeArgument(ctx.fn, p.name, describe(t), describe(actual), "Expected " & $t.size & " bytes, got " & $actual.n.len)
                    cast[ptr pointer](slot)[] = addr actual.n[0]
                of Block    :
                    let buf = ctx.allocIn(t.size)
                    writeNative(actual, t, buf, ctx, p.name)
                    cast[ptr pointer](slot)[] = buf
                else        :
                    Error_InvalidNativeArgument(ctx.fn, p.name, describe(t), describe(actual))

        if v.kind in {Literal, PathLiteral} and actual.kind == Block:
            ctx.writebacks.add(WriteBack(target: v, current: actual, t: t.elem, address: cast[ptr pointer](slot)[], count: actual.a.len))
        return

    if not p.byRef:
        writeNative(v, t, slot, ctx, p.name)
        return

    # by reference: we pass a pointer
    # to a copy of the value
    case v.kind:
        of Null:
            cast[ptr pointer](slot)[] = nil
        of Pointer:
            cast[ptr pointer](slot)[] = v.pt.address
        of Literal, PathLiteral:
            let current = fetchTarget(v)
            let target = ctx.allocIn(t.size)
            if not current.isNil and current.kind != Null:
                writeNative(current, t, target, ctx, p.name)
            cast[ptr pointer](slot)[] = target
            ctx.writebacks.add(WriteBack(target: v, current: current, t: t, address: target, count: -1))
        else:
            let target = ctx.allocIn(t.size)
            writeNative(v, t, target, ctx, p.name)
            cast[ptr pointer](slot)[] = target

proc owned(p: Value, free: pointer): Value =
    ## given :pointer, freed with given C function (if there's
    ## one) along with the last value referring to it
    if free.isNil or p.kind != Pointer:
        return p
    newPointer(p.pt.address, 0, NativeHandle(
        address: p.pt.address,
        free: cast[proc (p: pointer) {.cdecl, raises: [].}](free)
    ))

proc performWritebacks(ctx: var CallContext, free: pointer = nil) =
    for wb in ctx.writebacks:
        if wb.count >= 0:
            let elemSize = alignedTo(wb.t.size, wb.t.align)
            var items: ValueArray
            for i in 0..<wb.count:
                items.add(readNative(at(wb.address, i * elemSize), wb.t))
            storeTarget(wb.target, newBlock(items))
        else:
            let got = readNative(wb.address, wb.t)
            if wb.t.kind == nkStruct and not wb.current.isNil and wb.current.kind == Object and sameType(wb.current.proto, wb.t.proto):
                # update the existing object, in place
                for f in wb.t.fields:
                    wb.current.o[f.name] = got.o[f.name]
            elif wb.t.kind == nkPointer and not free.isNil:
                let same =
                    got.kind == Pointer and
                    not wb.current.isNil and wb.current.kind == Pointer and
                    not wb.current.pt.owner.isNil and
                    wb.current.pt.address == got.pt.address

                # (if it's still the same one, it has an owner already)
                if not same:
                    storeTarget(wb.target, owned(got, free))
            else:
                storeTarget(wb.target, got)

proc callNative*(nf: NativeFunction) =
    ## call given native function, with the
    ## arguments on the stack, & push the result
    let sig = nf.sig
    var ctx = CallContext(fn: nf.name)

    let arity = sig.params.len + (if sig.open: 1 else: 0)
    if unlikely(SP < arity):
        Error_NotEnoughArguments(nf.name, SP, arity)

    var args = newSeq[Value](arity)
    for i in 0..<arity:
        args[i] = stack.pop()

    try:
        # the extra (variadic) arguments
        var extraTypes: seq[NativeType]
        var extraValues: ValueArray
        if sig.open:
            let extra = args[^1]
            if extra.kind != Block:
                Error_InvalidNativeArgument(nf.name, "...", ":block", describe(extra), "Variadic arguments are given in a block, e.g. `printf \"%d %s\" [3 \"apples\"]`")
            extraValues = extra.a
            for i, v in extraValues:
                extraTypes.add(variadicType(v, nf.name, i))

            var ffiExtra: seq[ptr FfiType]
            for t in extraTypes: ffiExtra.add(t.ffi)
            sig.prepare(ffiExtra)
        else:
            sig.prepare()

        # the arguments
        let total = sig.params.len + extraValues.len
        var argPtrs = newSeq[pointer](total)

        for i, p in sig.params:
            let slot = ctx.allocIn(max(p.t.size, sizeof(pointer)))
            ctx.prepareArgument(p, args[i], slot)
            argPtrs[i] = slot

        for i, v in extraValues:
            let slot = ctx.allocIn(max(extraTypes[i].size, sizeof(pointer)))
            writeNative(v, extraTypes[i], slot, ctx, "..." & $i)
            argPtrs[sig.params.len + i] = slot

        # the call
        let ret = ctx.allocIn(max(sig.ret.size, 16))
        PendingCallbackError = nil

        ffi_call(addr sig.cif, cast[FfiFunction](nf.address), ret, (if total > 0: addr argPtrs[0] else: nil))

        if not PendingCallbackError.isNil:
            let e = PendingCallbackError
            PendingCallbackError = nil
            raise e

        # the results
        if sig.ret.kind == nkPointer:
            ctx.performWritebacks()
            push(owned(readNative(ret, sig.ret), nf.free))
        else:
            ctx.performWritebacks(nf.free)
            if sig.ret.kind != nkVoid:
                push(readNative(ret, sig.ret))

    finally:
        ctx.freeAll()

#=======================================
# Memory
#=======================================

proc allocateNative*(size: int): Value =
    ## allocate `size` bytes of (zeroed) native memory,
    ## freed along with the last :pointer to it
    if size <= 0:
        Error_InvalidPointerOperation("Cannot allocate " & $size & " bytes")
    let mem = NativeMemory(address: alloc0(size))
    newPointer(mem.address, size, mem)

proc releaseNative*(p: Value) =
    ## free native memory (or a callback, or whatever
    ## a `foreign.free:` function gave us) right away
    if p.pt.owner.isNil:
        Error_InvalidPointerOperation("This :pointer doesn't point to memory we allocated (or a callback we created)")
    if p.pt.owner of NativeMemory:
        let mem = NativeMemory(p.pt.owner)
        if not mem.address.isNil:
            dealloc(mem.address)
            mem.address = nil
    elif p.pt.owner of NativeHandle:
        let handle = NativeHandle(p.pt.owner)
        if not handle.address.isNil:
            let address = handle.address
            handle.address = nil
            handle.free(address)
    elif p.pt.owner of NativeCallback:
        let cb = NativeCallback(p.pt.owner)
        if not cb.closure.isNil:
            ffi_closure_free(cb.closure)
            cb.closure = nil
    p.pt.owner = nil
    p.pt.size = 0

proc readPointer*(tp: Value, p: Value, count: int): Value =
    ## read a value of given type, at the address `p` points to:
    ## used by `to` (e.g. `to :i32 p`, `to :vector2 p`,
    ## `to.size: 16 :binary p`, `to.size: 3 [:i32] p`)
    let address = p.pt.address
    if address.isNil:
        Error_InvalidPointerOperation("Cannot read from a NULL pointer")

    if tp.kind == Block and tp.a.len == 2:
        # `[N :T]`: exactly N items
        return readNative(address, nativeTypeOf(tp))

    if tp.kind == Block:
        if count < 0:
            Error_InvalidPointerOperation("To read an array, its size must be given, e.g. `to.size: 3 [:i32] p` (or `to [3 :i32] p`)")
        let t = nativeTypeOf(tp.a[0])
        let elemSize = alignedTo(t.size, t.align)
        var items: ValueArray
        for i in 0..<count:
            items.add(readNative(at(address, i * elemSize), t))
        return newBlock(items)

    if tp.tpKind == BuiltinType:
        case tp.t:
            of Binary:
                let size = if count >= 0: count else: p.pt.size
                if size <= 0:
                    Error_InvalidPointerOperation("The size of the memory pointed to is not known: give it with `.size:`, e.g. `to.size: 16 :binary p`")
                var res = newSeq[byte](size)
                copyMem(addr res[0], address, size)
                return newBinary(res)
            of String:
                if count >= 0:
                    var res = newString(count)
                    if count > 0: copyMem(addr res[0], address, count)
                    return newString(res)
                return newString($(cast[cstring](address)))
            of Integer:
                if count < 0:
                    return newInteger(cast[int](address))
            of Pointer:
                let got = cast[ptr pointer](address)[]
                return (if got.isNil: VNULL else: newPointer(got))
            else:
                discard

    let t = nativeTypeOf(tp)
    if t.kind == nkVoid:
        Error_InvalidPointerOperation("Cannot read :nothing")
    return readNative(address, t)

#=======================================
# Binary values
#=======================================

proc plainBytes(t: NativeType): bool =
    ## can a value of type `t` be stored inside a :binary?
    ## (numbers, logicals & structs of them: no addresses)
    case t.kind:
        of nkNumber, nkBool : true
        of nkStruct         :
            for f in t.fields:
                if not plainBytes(f.t): return false
            true
        of nkFixed          : plainBytes(t.elem)
        else                : false

proc bytesTypeOf(tp: Value, isArray: var bool): NativeType =
    ## get the native type for given `:T` (or `[:T]`), to be
    ## read from (or written to) a :binary
    isArray = tp.kind == Block and tp.a.len == 1
    if tp.kind == Block and not (tp.a.len == 1 and tp.a[0].kind == Type) and not (tp.a.len == 2 and tp.a[0].kind == Integer):
        Error_InvalidNativeType($(tp), "Use `[:T]` for arrays, or `[N :T]` for arrays of exactly N items")

    result = nativeTypeOf(if isArray: tp.a[0] else: tp)
    if not plainBytes(result):
        Error_InvalidNativeType(result.name, "Only numbers, logicals & structs of them can be stored in a :binary")

proc swapBytes(p: pointer, t: NativeType) =
    ## reverse the byte order of every number
    ## in the value of type `t` at `p` (in place)
    case t.kind:
        of nkNumber:
            let bytes = cast[ptr UncheckedArray[byte]](p)
            for i in 0..<(t.size div 2):
                swap(bytes[i], bytes[t.size - 1 - i])
        of nkStruct:
            for f in t.fields:
                swapBytes(at(p, f.offset), f.t)
        of nkFixed:
            let elemSize = alignedTo(t.elem.size, t.elem.align)
            for i in 0..<t.count:
                swapBytes(at(p, i * elemSize), t.elem)
        else:
            discard

proc readSwapped(src: pointer, t: NativeType): Value =
    ## read a value of type `t` from `src`,
    ## in the opposite byte order
    var bytes = newSeq[byte](t.size)
    copyMem(addr bytes[0], src, t.size)
    swapBytes(addr bytes[0], t)
    readNative(addr bytes[0], t)

proc readBinary*(tp: Value, b: Value, count: int, swapped = false): Value =
    ## read a value of given type, from the bytes of :binary `b`
    ## (native byte order, unless `swapped`) - used by `to` (e.g.
    ## `to :u32 b`, `to :header b`, `to [:i16] b`, `to.size: 3 [:i16] b`)
    var isArray: bool
    let t = bytesTypeOf(tp, isArray)
    let available = b.n.len

    if isArray:
        var n = count
        if n < 0:
            if available mod t.size != 0:
                Error_NotEnoughBytes("[:" & t.name & "]", (available div t.size + 1) * t.size, available, "Give the number of items to read with `.size:`, e.g. `to.size: 3 [:" & t.name & "] b`")
            n = available div t.size
        if n * t.size > available:
            Error_NotEnoughBytes("[:" & t.name & "]", n * t.size, available)

        var items = newSeqOfCap[Value](n)
        for i in 0..<n:
            if swapped: items.add(readSwapped(addr b.n[i * t.size], t))
            else: items.add(readNative(addr b.n[i * t.size], t))
        return newBlock(items)
    else:
        if t.size > available:
            Error_NotEnoughBytes(":" & t.name, t.size, available)
        if swapped: return readSwapped(addr b.n[0], t)
        return readNative(addr b.n[0], t)

proc writeBinary*(tp: Value, v: Value, swapped = false): Value =
    ## get the bytes of value `v`, stored as given type
    ## (native byte order, unless `swapped`) - used by `to` (e.g.
    ## `to.as: :u32 :binary 1000`, `to.as: [:i16] :binary [1 2]`)
    var isArray: bool
    let t = bytesTypeOf(tp, isArray)
    var ctx = CallContext(fn: "")

    var res: seq[byte]
    if isArray:
        if v.kind != Block:
            Error_InvalidNativeValue("", "[" & describe(t) & "]", describe(v))
        res = newSeq[byte](v.a.len * t.size)
        for i, item in v.a:
            writeNative(item, t, addr res[i * t.size], ctx, "item " & $i)
            if swapped: swapBytes(addr res[i * t.size], t)
    else:
        res = newSeq[byte](t.size)
        writeNative(v, t, addr res[0], ctx, "")
        if swapped: swapBytes(addr res[0], t)

    newBinary(res)

#=======================================
# Native functions
#=======================================

proc acceptedKinds(p: NativeParam): ValueSpec =
    ## what an Arturo function needs to know: 
    ## which kinds of values each parameter accepts
    result = case p.t.kind:
        of nkVoid       : {}
        of nkNumber     :
            if p.t.num in NativeFloats: {Integer, Floating, Rational}
            else: {Integer, Char}
        of nkBool       : {Logical}
        of nkString     : {String, Null}
        of nkPointer    : {Pointer, Binary, String, Null}
        of nkBinary     : {Binary, Pointer, Null}
        of nkStruct     : {Object, Dictionary, Block}
        of nkArray,
           nkFixed      : {Block, Binary, Pointer, Null}
        of nkCallback   : {Function, Pointer, Null}

    if p.byRef:
        result = result + {Literal, PathLiteral, Pointer, Null}

proc returnedKinds(t: NativeType): ValueSpec =
    case t.kind:
        of nkVoid       : {Nothing}
        of nkNumber     : (if t.num in NativeFloats: {Floating} else: {Integer})
        of nkBool       : {Logical}
        of nkString     : {String, Null}
        of nkStruct     : {Object}
        else            : {Pointer, Null}

proc nativeBuiltin*(nf: NativeFunction): Value =
    ## turn given native function into an Arturo function
    var args = initOrderedTable[string, ValueSpec]()
    for p in nf.sig.params:
        args[p.name] = acceptedKinds(p)
    if nf.sig.open:
        args["values"] = {Block}
    if args.len == 0:
        args[""] = {Nothing}

    let arity = nf.sig.params.len + (if nf.sig.open: 1 else: 0)

    newBuiltin(
        "native function: " & nf.symbol & " (" & nf.library & ")",
        "Native",
        0,
        int8(arity),
        args,
        initOrderedTable[string, (ValueSpec, string)](),
        returnedKinds(nf.sig.ret),
        "",
        opNop,
        proc () = callNative(nf)
    )

proc checkFreeable(sig: NativeSignature, symbol: string) =
    ## there must be exactly one thing to be freed: the :pointer
    ## returned or - if there isn't one - the one written to a `'param`
    if sig.ret.kind == nkPointer:
        return
    if sig.params.countIt(it.byRef and it.t.kind == nkPointer) != 1:
        Error_InvalidNativeDeclaration(symbol, "With `.free:`, the function must either return a `:pointer`, or have exactly one `'param :pointer`")

proc foreignFunction*(symbol: string, params: Value, ret: Value, fromLibrary: seq[string], freeSymbol = ""): Value =
    ## create an Arturo function, calling given C function:
    ## from the given library, or wherever we find it
    let sig = parseSignature(params, ret, symbol)

    if freeSymbol != "":
        checkFreeable(sig, symbol)

    var library: string
    var address, free: pointer
    if fromLibrary.len > 0:
        let lib = loadNativeLibrary(fromLibrary)
        library = lib[0]
        address = nativeSymbol(lib, symbol)
        if freeSymbol != "": free = nativeSymbol(lib, freeSymbol)
    else:
        (library, address) = searchSymbol(symbol)
        if freeSymbol != "": free = searchSymbol(freeSymbol)[1]

    nativeBuiltin(NativeFunction(
        name: symbol,
        symbol: symbol,
        library: library,
        address: address,
        sig: sig,
        free: free
    ))

proc foreignPointer*(fp: Value, params: Value, ret: Value): Value =
    ## create an Arturo function, calling the C function
    ## given C function pointer points to
    if fp.pt.address.isNil:
        Error_InvalidPointerOperation("Cannot call a null function pointer")

    let name = "0x" & toHex(cast[uint](fp.pt.address))

    nativeBuiltin(NativeFunction(
        name: name,
        symbol: name,
        library: "<pointer>",
        address: fp.pt.address,
        sig: parseSignature(params, ret, name),
        owner: fp.pt.owner
    ))
