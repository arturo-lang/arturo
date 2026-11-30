#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Native.nim
#=======================================================

## The main Native module
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

when not defined(WEB):
    import sequtils, tables

    import helpers/ffi

    import vm/lib
    import vm/errors

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    when not defined(WEB):

        builtin "allocate",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "allocate given number of bytes of native memory",
            args        = {
                "size"  : {Integer}
            },
            attrs       = NoAttrs,
            returns     = {Pointer},
            example     = """
            buf: allocate 64
            print size to :binary buf       ; 64
            ..........
            ; the memory is freed automatically,
            ; once it's not used anymore -
            ; or right away, with `release`
            buf: allocate 1024
            release buf
            """:
                #=======================================================
                push(allocateNative(x.i))

        builtin "callback",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "create native function pointer, calling given function",
            args        = {
                "params"    : {Block},
                "returns"   : {Type},
                "action"    : {Block, Function}
            },
            attrs       = NoAttrs,
            returns     = {Pointer},
            example     = """
            onTick: callback [n :i32] :nothing [
                print ["tick:" n]
            ]
            ..........
            ; the function given must take the same
            ; number of arguments as the signature
            twice: function [x][2 * x]
            cb: callback [x :i32] :i32 twice
            ..........
            ; the function pointer is valid for as long as
            ; the callback is used (or until we `release` it)
            library "mylib" [
                setHandler: [h [[n :i32] :nothing]] :nothing
            ]!
            setHandler onTick
            """:
                #=======================================================
                let sig = parseSignature(x, y, "callback")
                if sig.variadic:
                    Error_InvalidNativeCallback("Callbacks cannot be variadic")

                let fun =
                    if zKind == Function:
                        z
                    else:
                        # the parameters, as for a normal function:
                        # `'a` (by reference) only matters for C
                        let params = x.a.mapIt(if it.kind == Literal: newWord(it.s) else: it)
                        newFunctionFromDefinition(params, z)

                push(newCallbackPointer(sig, fun))

        builtin "library",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "load native library & define given functions from it",
            args        = {
                "name"          : {String, Literal, Block},
                "definitions"   : {Block}
            },
            attrs       = {
                "lean"  : ({Logical},"return as a dictionary, instead of defining the functions in the current scope")
            },
            returns     = {Nothing, Dictionary},
            example     = """
            library "m" [
                cos: [x :f64] :f64
                pow: [x :f64 y :f64] :f64
            ]!

            print cos 0.5                   ; 0.8775825618903728
            print pow 2 10                  ; 1024.0
            ..........
            ; a different name than the C function's
            ; & as a dictionary
            m: library.lean "m" [
                power: 'pow [x :f64 y :f64] :f64
            ]!

            print m\power 2 3               ; 8.0
            ..........
            ; pointers & by-reference parameters
            sql: library.lean "sqlite3" [
                open:   'sqlite3_open   [file :string 'db :pointer] :i32
                errmsg: 'sqlite3_errmsg [db :pointer] :string
                close:  'sqlite3_close  [db :pointer] :i32
            ]!

            db: null
            unless zero? sql\open "test.db" 'db ->
                panic sql\errmsg db
            sql\close db
            ..........
            ; structs, arrays & callbacks
            define :divResult [quot :cint rem :cint]

            library "c" [
                divide: 'div [num :cint den :cint] :divResult
                qsort:  ['base [:i32] n :csize width :csize cmp [['a :i32 'b :i32] :cint]] :nothing
            ]!

            r: divide 17 5
            print [r\quot r\rem]            ; 3 2

            nums: [42 7 19 3]
            qsort 'nums 4 4 function [a b][a - b]
            print nums                      ; [3 7 19 42]
            ..........
            ; variadic functions
            library "c" [
                printf: [format :string ...] :cint
            ]!

            printf "%s is %d\n" ["Arturo" 7]
            """:
                #=======================================================
                var names: seq[string]
                if xKind == Block:
                    for item in x.a:
                        if item.kind notin {String, Literal}:
                            Error_InvalidNativeDeclaration($(item), "Library names must be strings")
                        names.add(item.s)
                else:
                    names.add(x.s)

                let functions = declareNativeFunctions(names, y)

                if hadAttr("lean"):
                    var dict = newOrderedTable[string, Value]()
                    for k, v in functions:
                        dict[k] = v
                    push(newDictionary(dict))
                else:
                    for k, v in functions:
                        SetSym(k, v)

        builtin "release",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "free given native memory or callback right away",
            args        = {
                "pointer"   : {Pointer}
            },
            attrs       = NoAttrs,
            returns     = {Nothing},
            example     = """
            buf: allocate 1024
            ; ...
            release buf
            """:
                #=======================================================
                releaseNative(x)

    #----------------------------
    # Constants
    #----------------------------

    discard
