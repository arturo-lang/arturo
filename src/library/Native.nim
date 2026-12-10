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
    import sequtils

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

        builtinFor defined(FFI), "ffi", "allocate",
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
                requireNormalInteger(x)
                push(allocateNative(x.i))

        builtinFor defined(FFI), "ffi", "callback",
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
            setHandler: foreign 'setHandler [h [[n :i32] :nothing]] :nothing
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
                        var params: ValueArray
                        var byRef = false
                        for item in x.a:
                            if item.kind == Type:
                                params.add(item)
                                # whatever is an address in C, may also be NULL
                                if byRef or item.t in {Pointer, String}:
                                    params.add(newType(Null))
                            else:
                                byRef = item.kind == Literal
                                params.add(if byRef: newWord(item.s) else: item)
                        newFunctionFromDefinition(params, z)

                push(newCallbackPointer(sig, fun))

    # TODO(Core\case) could add `.match` option
    #  that would actually allow us to match and 
    #  extract pattern matches
    #  Previous implementation:
    #  ```
    #  if unlikely(doMatch):
    #      while i < arr.len-1:
    #          var comparable {.cursor.}: Value 
    #          if arr[i].kind == Block:
    #              let stop = SP
    #              execUnscoped(arr[i])
    #              let pattern: ValueArray = sTopsFrom(stop)
    #              comparable = newBlock(pattern)
    #              SP = stop
    #          else:
    #              comparable = arr[i]
    #          
    #          if x == comparable:
    #              handleBranching:
    #                  execUnscoped(arr[i+1])
    #              do:
    #                  break
    #          i += 2
    #  ```
    #  labels: library, new feature,

        builtinFor defined(FFI), "ffi", "foreign",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "create function calling given native (C) function (by name, or function pointer)",
            args        = {
                "symbol"    : {String, Literal, Pointer},
                "params"    : {Block},
                "returns"   : {Type}
            },
            attrs       = {
                "from"  : ({String, Literal, Block},"look for the function only in given library"),
                "free"  : ({String, Literal},"free the :pointer we get with given native function, when it's no longer used (or when we `release` it)")
            },
            returns     = {Function},
            example     = """
            ; functions from libc & libm are always there
            cosine: foreign 'cos [x :f64] :f64
            print cosine 0.5                ; 0.8775825618903728
            ..........
            ; from any other library, we have to import it first
            import.library "sqlite3"

            open:   foreign 'sqlite3_open   [file :string 'db :pointer] :i32
            errmsg: foreign 'sqlite3_errmsg [db :pointer] :string
            close:  foreign 'sqlite3_close  [db :pointer] :i32

            db: null
            unless zero? open "test.db" 'db ->
                panic errmsg db
            close db
            ..........
            ; or look for it in a specific library
            compress: foreign.from: ["z" "zlib1"] 'compress2 [
                dest :binary 'destLen :culong
                src :binary srcLen :culong
                level :i32
            ] :i32
            ..........
            ; structs, arrays & callbacks
            define :divResult [quot :cint rem :cint]
            divide: foreign 'div [num :cint den :cint] :divResult

            r: divide 17 5
            print [r\quot r\rem]            ; 3 2

            qsort: foreign 'qsort ['base [:i32] n :csize width :csize cmp [['a :i32 'b :i32] :cint]] :nothing

            nums: [42 7 19 3]
            qsort 'nums 4 4 function [a b][a - b]
            print nums                      ; [3 7 19 42]
            ..........
            ; arrays of a fixed size
            ; (in a struct, stored inline: e.g. `float params[4]`)
            define :material [shininess :f32 params [4 :f32]]

            copyFour: foreign 'memcpy ['dst [4 :i32] src [4 :i32] n :csize] :pointer

            dst: [0 0 0 0]
            copyFour 'dst [1 2 3 4] 16
            print dst                       ; [1 2 3 4]
            ..........
            ; what a library gives us, usually has to be freed as well:
            ; that will happen on its own, when nobody uses it anymore
            surface: foreign.free: 'cairo_surface_destroy
                             'cairo_image_surface_create [format :cint w :cint h :cint] :pointer

            ; (also works for whatever is written to a parameter)
            open: foreign.free: 'sqlite3_close 'sqlite3_open [file :string 'db :pointer] :i32
            ..........
            ; variadic functions
            printf: foreign 'printf [format :string ...] :cint
            printf "%s is %d\n" ["Arturo" 7]
            ..........
            ; C function pointers we get at runtime
            define :api [initialize :pointer getVersion :pointer]
            getApi: foreign 'get_api [] :pointer

            api: to :api getApi
            getVersion: foreign api\getVersion [] :string
            print getVersion
            """:
                #=======================================================
                if xKind == Pointer:
                    if hadAttr("from"):
                        Error_InvalidNativeDeclaration("foreign", "A function pointer doesn't need `.from:`")
                    if hadAttr("free"):
                        Error_InvalidNativeDeclaration("foreign", "`.free:` only works for functions given by name")
                    push(foreignPointer(x, y, z))
                    return

                var fromLibrary: seq[string]
                if checkAttr("from"):
                    if aFrom.kind == Block:
                        for item in aFrom.a:
                            if item.kind notin {String, Literal}:
                                Error_InvalidNativeDeclaration(x.s, "Library names must be strings")
                            fromLibrary.add(item.s)
                    else:
                        fromLibrary.add(aFrom.s)

                let freeSymbol = (if checkAttr("free"): aFree.s else: "")

                push(foreignFunction(x.s, y, z, fromLibrary, freeSymbol))

        builtinFor defined(FFI), "ffi", "release",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "free given native memory, callback or handle right away",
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
