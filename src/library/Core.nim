#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Core.nim
#=======================================================

## The main Core module 
## (part of the standard library)

# TODO(Core) General cleanup needed
#  labels: library, enhancement, cleanup

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

import algorithm, hashes
import sequtils, sugar

when not defined(WEB):
    import helpers/parallelism as ParallelismHelper

when not defined(WEB):
    import oids, options, os, times

    import helpers/ffi

    import vm/packager
else:
    import random

import helpers/datasource
import helpers/objects

import vm/values/printable

import vm/lib
import vm/[errors, eval, exec, parse, runtime]

when defined(BUNDLE):
    import std/private/ospaths2
    import vm/bundle/resources
    import vm/values/custom/vversion

#=======================================
# Helpers
#=======================================

when not defined(WEB):
    proc enterImport(path: string, name: string) =
        let importing = absolutePath(path)
        if importing in ImportsInProgress or importing == absolutePath(entryFrame().path):
            Error_CircularImport(name)
        ImportsInProgress.add(importing)

    template importingFile(path: string, name: string, body: untyped) =
        enterImport(path, name)
        pushFrame(path, fromFile=true)
        try:
            body
        finally:
            discardFrame()
            discard ImportsInProgress.pop()

    type ImportedType = tuple[name: string, proto: Prototype, passedOn: bool]

    proc enterTypeScope(path: string, importer: uint32): uint32 =
        ## The scope for the types of the file we're about to import
        ## (always the same one, for the same file)
        let file = absolutePath(path)
        result = typeScopeOf(file)
        if result == 0 or TypeScopes[result].file != file:
            result = newTypeScope(importer, file)
            FileTypeScopes[file] = result
        FileTypeScopes[path] = result

    proc importedTypes(scope: uint32, importer: uint32, force: bool, newNames: Value, clashes: var seq[string]): seq[ImportedType] =
        ## The types a file we've just imported has, under the names
        ## they'll have for us (`#[newName: :name]`)
        ##
        ## If a name is already taken by another type, it's a clash -
        ## unless either of them just came from some other package:
        ## then, that's the one left out
        var renaming: Table[string,string]
        if not newNames.isNil:
            for newName,v in newNames.d.pairs:
                if v.kind == Type and v.tpKind == UserType:
                    renaming[v.tid] = newName

        let folder = parentDir(TypeScopes[scope].file)
        for k,proto in TypeScopes[scope].names.pairs:
            let name = renaming.getOrDefault(k, k)
            let passedOn = proto.scope == 0 or not TypeScopes[proto.scope].file.isRelativeTo(folder)
            let existing = TypeScopes[importer].names.getOrDefault(name, nil)
            if not (force or existing.isNil or sameType(existing, proto)):
                if passedOn: continue
                if not isPassedOn(importer, name):
                    clashes.add(":" & name)
                    continue
            result.add((name, proto, passedOn))

    var ImportedModules: Table[string,ValueDict]  ## modules already run, by path
    proc setTypes(types: seq[ImportedType], scope: uint32) =
        for (name,proto,passedOn) in types:
            addType(scope, name, proto, passedOn)

    var ImportedModulesTime: Table[string,Time]   ## ...and when they were last modified

    proc scopedModule(path: string, parsed: Value, only: seq[string], previous: var ValueDict): ValueDict =
        ## Run the module only the first time: importing it again
        ## gives back the very same symbols it exported then
        ## (unless the file has changed since: then, `previous`
        ## is what it had exported the last time)
        let key = absolutePath(path)
        let modified = (if fileExists(key): getLastModificationTime(key) else: Time())
        if not ImportedModules.hasKey(key) or ImportedModulesTime.getOrDefault(key) != modified:
            previous = ImportedModules.getOrDefault(key)
            ImportedModules[key] = execScopedModule(parsed)
            ImportedModulesTime[key] = modified
        result = ImportedModules[key]
        if only.len > 0:
            result = newOrderedTable[string,Value]()
            for k,v in ImportedModules[key].pairs:
                if k in only: result[k] = v

when not defined(WEB):
    type
        ModuleBody = object
            dictionaries    : int       ## where we are, while its body runs:
            scopes          : int       ## so that we can tell an `import` right in it
            inlineCalls     : int
            imports         : int       ## from one in a function it calls, or a file it imports
            imported        : ValueDict ## what got imported in it, by name
            typeScope       : uint32

    var ModuleBodies: seq[ModuleBody]  ## the modules whose body is running

    proc inModuleBody(): bool =
        ## Are we right in the body of a module (not in a function
        ## it calls, nor in a file it imports, nor in a dictionary)?
        ModuleBodies.len > 0 and
            ModuleBodies[^1].dictionaries == DictSyms.len and
            ModuleBodies[^1].scopes == ScopeStack.len and
            ModuleBodies[^1].inlineCalls == InlineCalls and
            ModuleBodies[^1].imports == ImportsInProgress.len

proc ownTypeScope(): uint32 =
    ## Where the types go, of whatever we import right here
    when not defined(WEB):
        if inModuleBody(): return ModuleBodies[^1].typeScope
    currentTypeScope()

proc setSymbols(syms: ValueDict, force: bool, newNames: Value, previous: ValueDict = nil, inModule = false, typeClashes: seq[string] = @[]) =
    ## Set given symbols, overwriting nothing (unless `force`d):
    ## if any of them is already set, set none of them - or set
    ## them under the new names given (`#[newName: 'name]`)
    ##
    ## `inModule`: in the module whose body is running, instead
    var renaming = initTable[string,string]()
    if not newNames.isNil:
        for newName,v in newNames.d.pairs:
            if v.kind in {String,Literal,Word}:
                renaming[v.s] = newName

    var renamed = newOrderedTable[string,Value]()
    var clashes = typeClashes
    for k,v in syms.pairs:
        let name = renaming.getOrDefault(k, k)
        if not force:
            let existing =
                if inModule: DictSyms[^1].getOrDefault(name)
                else: Syms.getOrDefault(name)
            if not existing.isNil:
                # the very same value (e.g. imported again): nothing to do
                if system.`==`(existing, v) or existing == v:
                    continue
                # what the same file had set, before it changed: not a clash
                if previous.isNil or not system.`==`(existing, previous.getOrDefault(k)):
                    clashes.add(name)
        renamed[name] = v

    if clashes.len > 0:
        Error_SymbolsAlreadySet(clashes)

    for k,v in renamed.pairs:
        when not defined(WEB):
            if inModule:
                SetDictSym(k, v)
                if not force: ModuleBodies[^1].imported[k] = v
                continue
        SetSym(k, v)

template forceAttr(): bool =
    ## Whether to overwrite existing symbols: with `.force` - or
    ## while a file is being imported, where nothing is set for real
    ## (the import itself checks what eventually reaches our scope)
    hadAttr("force") or ImportsInProgress.len > 0

template asAttr(): Value =
    ## The new names given with `.as`, if any
    var newNames: Value = nil
    if checkAttr("as"):
        newNames = aAs
    newNames

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    builtin "alias",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "assign symbol to given function",
        args        = {
            "symbol"      : {Symbol, SymbolLiteral, String, Block},
            "function"    : {Word, Literal, String}
        },
        attrs       = {
            "infix"  : ({Logical},"use infix precedence")
        },
        returns     = {Nothing},
        example     = """
            addThem: function [x, y][
                x + y
            ]
            alias '--> 'addThem!
    
            print --> 2 3
            ; 5
            ..........
            multiplyThem: function [x, y][ x * y ]
            alias.infix {<=>} 'multiplyThem!

            print 2 <=> 3
            ; 6
        """:
            #=======================================================
            var prec = PrefixPrecedence
            if (hadAttr("infix")):
                prec = InfixPrecedence

            var sym: VSymbol
            if xKind==String:
                let parsed = doParse(x.s, isFile=false)
                if parsed.a.len == 0:
                    Error_InvalidValue(currentBuiltinName, "", codify(x), "a symbol")
                requireValue(parsed.a[0], {Symbol, SymbolLiteral})

                sym = parsed.a[0].m
            elif xKind==Block:
                if x.a.len == 0:
                    Error_InvalidValue(currentBuiltinName, "", codify(x), "a block with a symbol")

                let elem {.cursor.} = x.a[0]
                requireValue(elem, {Symbol, SymbolLiteral})

                sym = elem.m
            else:
                sym = x.m

            Aliases[sym] = AliasBinding(
                precedence: prec,
                name: newWord(y.s)
            )

    builtin "break",
        alias       = unaliased, 
        op          = opBreak,
        rule        = PrefixPrecedence,
        description = "break out of current block or loop",
        args        = NoArgs,
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            loop 1..5 'x [
                print ["x:" x]
                if x=3 -> break
                print "after check"
            ]
            print "after loop"

            ; x: 1
            ; after check
            ; x: 2
            ; after check
            ; x: 3
            ; after loop
        """:
            #=======================================================
            raise BreakTriggered()

    builtin "call",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "call function with given list of parameters",
        args        = {
            "function"  : {String,Word,Literal,PathLiteral,Function,Method},
            "params"    : {Block}
        },
        attrs       = NoAttrs,
        returns     = {Any},
        example     = """
            multiply: function [x y][
                x * y
            ]
            
            call 'multiply [3 5]          ; => 15
            ..........
            call $[x][x+2] [5]            ; 7
        """:
            #=======================================================
            var fun: Value

            if xKind in {Literal, String, Word}:
                fun = FetchSym(x.s)
            elif xKind == PathLiteral:
                fun = FetchPathSym(x.p)
            else:
                fun = x

            if fun.kind notin {Function, Method}:
                Error_IncompatibleValueType(currentBuiltinName, valueKind(fun), ":function or :method")

            let given = y.a.len
            let needed = (if fun.kind == Function: int(fun.arity) else: int(fun.marity))
            if unlikely(given < needed):
                Error_NotEnoughArguments((if xKind in {Literal, String, Word}: x.s else: "<closure>"), given, needed)

            for v in y.a.reversed:
                push(v)

            if fun.kind == Function:
                if fun.fnKind==UserFunction:
                    var fid: Hash = 0
                    if fun.memoize:
                        if xKind in {Literal,String}:
                            fid = hash(x.s)
                        else:
                            fid = hash(fun)

                    execFunction(fun, fid)
                else:
                    fun.action()()
            else:
                execMethod(fun)

    builtin "case",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "match given argument against different values and execute corresponding block",
        args        = {
            "argument"  : {Any},
            "matches"   : {Block, Dictionary}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            x: 2

            ; the main block is always evaluated!
            case x [
                1   -> print "x is one!"
                2   -> print "x is two!"
                any -> print "x is none of the above"
            ]
            ; x is two!
            ..........
            key: "one"
            case key [
                "one" 1,        ; we can also return
                "two" 2         ; simple constant values directly
            ]
            ; => 2
            ..........
            case "hello" #[
                hello: "hola"
                adios: "goodbye"
            ]
            ; => "hola"
        """:
            #=======================================================
            if likely(yKind == Block):
                let stop = SP
                execUnscoped(y)
                let arr: ValueArray = sTopsFrom(stop)
                SP = stop

                var i = 0
                while i < arr.len-1:
                    if x == arr[i]:
                        let blk {.cursor.} = arr[i+1]
                        if likely(blk.kind == Block):
                            execUnscoped(arr[i+1])
                            break
                        else:
                            push(blk)
                    i += 2
            else:
                var gotValue: Value = nil
                case xKind:
                    of String, Word, Literal:
                        gotValue = GetDictionaryKey(y, x.s, withError=false)
                    else:
                        gotValue = GetDictionaryKey(y, $(x), withError=false)

                if gotValue.isNil:
                    gotValue = GetDictionaryKey(y, "any", withError=false)
                
                if not gotValue.isNil:
                    if gotValue.kind == Block:
                        execUnscoped(gotValue)
                    else:
                        push(gotValue)

    builtin "coalesce",
        alias       = doublequestion, 
        op          = opNop,
        rule        = InfixPrecedence,
        description = "if first value is null or false, return second value; otherwise return the first one",
        args        = {
            "value"         : {Any},
            "alternative"   : {Any}
        },
        attrs       = NoAttrs,
        returns     = {Any},
        example     = """
            ; Note that 'attr returns null if it has no attribute          
            print coalesce attr "myAttr" "attr not found"
            print (attr "myAttr") ?? "attr not found"
            
            print (myData) ?? defaultData
        """:
            #=======================================================
            let condition = not (xKind==Null or isFalse(x))
            if condition:
                push(x)
            else:
                push(y)

    builtin "continue",
        alias       = unaliased, 
        op          = opContinue,
        rule        = PrefixPrecedence,
        description = "immediately continue with next iteration",
        args        = NoArgs,
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            loop 1..5 'x [
                print ["x:" x]
                if x=3 -> continue
                print "after check"
            ]
            print "after loop"

            ; x: 1 
            ; after check
            ; x: 2 
            ; after check
            ; x: 3 
            ; x: 4 
            ; after check
            ; x: 5 
            ; after check
            ; after loop
        """:
            #=======================================================
            raise ContinueTriggered()

    # TODO(Core\discard) could be assigned an individual *op*?
    #   this could potentially allow us to further optimize it, at a bytecode level.
    #   for example, `push - opdiscard` could be reduced to... nothing at all ;-)
    #  labels: library, bytecode, enhancement
    builtin "discard",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "discard given value, without pushing it onto the stack",
        args        = {
            "value"         : {Any}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            validInteger?: function [str][
                not? throws? [
                    discard to :integer str
                    ; we don't really need the value here -
                    ; we just want to see if the operation throws an error
                ]
            ]

            print validInteger? "123"
            ; true
        """:
            #=======================================================
            discard

    builtin "do",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "evaluate and execute given code",
        args        = {
            "code"  : {String,Block,Bytecode,Task}
        },
        attrs       = {
            "times"    : ({Integer},"repeat block execution given number of times"),
            "scoped"   : ({Logical},"whatever the code sets stays in there: nothing leaks to the current scope"),
            "async"    : ({Logical},"evaluate concurrently and return a `:task`"),
            "isolated" : ({Logical},"with `.async`: run in a fresh child process instead of an in-VM fiber (slower spawn, no closure capture, full process isolation)"),
            "lazy"     : ({Logical},"with `.async`: queue the task without running it; first scheduler tick (`wait`/`pause`/...) starts it"),
            "as"       : ({String},"with `.async`: tag the resulting `:task` with a symbolic name (shown in `print` / `inspect` for debugging)"),
            "timeout"  : ({Integer,Quantity},"with a `:task` arg: give up draining after the given duration (ms by default; accepts time `:quantity` like ``2`s``); returns an `:error` value on timeout and leaves the task pending")
        },
        returns     = {Any,Task},
        example     = """
            do "print 123"                ; 123
            ..........
            do [
                x: 3
                print ["x =>" x]          ; x => 3
            ]
            ..........
            print do "https://raw.githubusercontent.com/arturo-lang/arturo/master/examples/projecteuler/euler1.art"
            ; 233168
            ..........
            do.times: 3 [
                print "Hello!"
            ]
            ; Hello!
            ; Hello!
            ; Hello!
            ..........
            x: 1
            y: do.scoped [                ; nothing in there gets out
                x: 41
                x + 1
            ]
            print [x y]                   ; 1 42
            ..........
            ; Importing modules

            ; let's say you have a 'module.art' with  this code:
            ;
            ; pi: 3.14
            ;
            ; hello: $[name :string] [
            ;    print ["Hello" name]
            ;]

            do relative "module.art"

            print pi
            ; 3.14

            do [
                hello "John Doe"
                ; Hello John Doe
            ]

            ; Note: always use imported functions inside a 'do block
            ; since they need to be evaluated beforehand.
            ; On the other hand, simple variables can be used without
            ; issues, as 'pi in this example
            ..........
            ; concurrent evaluation, returns a `:task`
            x: 10
            t: do.async [ x + 32 ]
            print wait t                  ; 42
            ..........
            ; ⚠ closure capture is shallow-copy: writes do NOT leak back
            u: 1
            wait do.async [ u: 99 ]
            print u                       ; 1
            ..........
            ; subprocess flavor: fresh VM, no closure capture
            t: do.async.isolated [ print "fresh VM" ]
            wait t
        """:
            #=======================================================
            var times = 1
            var currentTime = 0

            let inOwnScope = hadAttr("scoped")

            if checkAttr("times"):
                requireNormalInteger(aTimes)
                times = aTimes.i

            when not defined(WEB):
                if hadAttr("async"):
                    let isolated = hadAttr("isolated")
                    let taskName =
                        if checkAttr("as"): aAs.s
                        else: ""
                    if (not isolated) and xKind in {Block, Bytecode}:
                        let lazy = hadAttr("lazy")
                        push ParallelismHelper.spawnInProcessDoBlock(x, taskName, eager = not lazy)
                    else:
                        let src =
                            case xKind
                                of Block, Bytecode: codify(x)
                                of String:          x.s
                                else:               ""
                        push ParallelismHelper.spawnAsTask(src, taskName)
                    return

                if hadAttr("isolated"):
                    # sugar for `wait do.async.isolated [block]`
                    let src =
                        case xKind
                            of Block, Bytecode: codify(x)
                            of String:          x.s
                            else:               ""
                    let tsk = ParallelismHelper.spawnAsTask(src, "")
                    push ParallelismHelper.drainTask(tsk.tsk, -1)
                    return

            # `do task` is sugar for `wait task`.
            if xKind == Task:
                when not defined(WEB):
                    let timeoutMs =
                        if checkAttr("timeout"): ParallelismHelper.timeoutMsOf(aTimeout)
                        else: -1
                    push ParallelismHelper.drainTask(x.tsk, timeoutMs)
                return

            var evaled: Translation
            if xKind != String:
                evaled = evalOrGet(x)

            template execute() =
                if xKind in {Block,Bytecode}:
                    execUnscoped(evaled)
                    
                else: # string
                    when defined(BUNDLE):
                        # (only for actual filepaths: `main` is code,
                        # even if there is a `main.art` in there)
                        let (src, tp) =
                            if x.s.isBundledFile(): getBundledOrSource(x.s)
                            else: getSource(x.s)
                    else:
                        let (src, tp) = getSource(x.s)

                    if tp==FileData:
                        # (as with its words: whatever it defines is for everybody around)
                        FileTypeScopes[x.s] = currentTypeScope()
                        pushFrame(x.s, fromFile=true)

                    try:
                        let parsed = doParse(src, isFile=false, inFile=(tp==FileData))
                        if not parsed.isNil:
                            if tp != FileData and x.scoped:
                                markAsScopedCode(parsed)
                            execUnscoped(parsed)
                    finally:
                        if tp==FileData:
                            discardFrame()

            while currentTime < times:
                if inOwnScope:
                    withOwnScope: execute()
                else:
                    execute()

                currentTime += 1

    builtin "dup",
        alias       = thickarrowleft, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "duplicate the top of the stack and convert non-returning call to a do-return call",
        args        = {
            "value" : {Any}
        },
        attrs       = NoAttrs,
        returns     = {Any},
        example     = """
            ; a label normally consumes its inputs
            ; and returns nothing

            ; using dup before a call, the non-returning function
            ; becomes a returning one

            a: b: <= 3

            print a         ; 3
            print b         ; 3
        """:
            #=======================================================
            push(x)
            push(x)
            
    builtin "ensure",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "assert given condition is true, or exit",
        args        = {
            "condition"     : {Block}
        },
        attrs       = {
            "that"   : ({String},"prints a custom message when ensure fails")
        },
        returns     = {Nothing},
        example     = """
            num: input "give me a positive number"

            ensure [num > 0]

            print "good, the number is positive indeed. let's continue..."
            ..........
            ensure.that: "Wrong calc" ->  0 = 1 + 1
            ; >> Assertion | "Wrong calc": [0 = 1 + 1]
            ;        error |
        """:
            #=======================================================
            
            template holds(): bool =
                # (if there's no condition at all, there's nothing that holds)
                let stop = SP
                execUnscoped(x)
                SP > stop and not isFalse(stack.pop())

            if checkAttr("that"):
                if not holds():
                    Error_AssertionFailed(x.codify(), aThat.s)
            else:
                if not holds():
                    if (let spec = x.data; not spec.isNil and spec.kind == Block):
                        # a function's own type check,
                        # for one of its parameters
                        # (see: `newFunctionFromDefinition`)
                        let names = spec.a[1].a.map((n) => n.s)
                        let pos = spec.a[2].i
                        Error_WrongArgumentType(spec.a[0].s, markArgument(names, pos), Dumper(FetchSym(names[pos])), $(pos+1), spec.a[3..^1].map((t) => codify(t)).join(", "))
                    Error_AssertionFailed(x.codify())

    builtin "export",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "export given container children to current scope",
        args        = {
            "module"     : {Module, Dictionary, Object}
        },
        attrs       = {
            "all"   : ({Logical},"export everything, regardless of whether it's been marked as public (makes sense only for modules)"),
            "force" : ({Logical},"overwrite existing symbols"),
            "as"    : ({Dictionary},"set symbols under the new names given")
        },
        returns     = {Nothing},
        example     = """
        greeting: module [
            greet: method.public [user :string][
                print ~"Hello, |user|!"
            ]
        ]

        export greeting!

        greet "Anonymous"   ; Hello, Anonymous!
        ..........
        ; You can't use private methods
        greeting: module [
            greet: method [user :string][
                print ~"Bye, bye, |user|!"
            ]
        ]

        export greeting!

        greet "Anonymous"
        ; Cannot resolve requested value
        ;
        ; Identifier not found: 
        ;     greet
        ;
        ; ┃ File: example.art
        ; ┃ Line: 9
        ; ┃ 
        ; ┃    7 ║  ]
        ; ┃    8 ║  
        ; ┃    9 ║► export greeting!
        ; ┃   10 ║  
        ; ┃   11 ║  greet "Anonymous"
        ; 
        ; Hint: Perhaps you meant... greeting ?
        ;                     or... repeat ?
        ;                     or... greater? ?
        ..........
        ; You can export private functions using the `.all` attribute
        greeting: module [
            greet: method [user :string][
                print ~"Bye, bye, |user|!"
            ]
        ]

        export.all greeting!

        greet "Anonymous" ; Bye, bye, Anonymous!
        ..........
        ; Nothing already set gets overwritten
        shapes: module [
            size: method.public [x][ ~"shape of size |x|" ]
        ]

        export shapes!
        ; Cannot overwrite existing symbol(s):
        ;     size

        export.as: #[shapeSize: 'size] shapes!

        shapeSize 3         ; => "shape of size 3"
        size [1 2 3]        ; => 3

        export.force shapes!

        size 3              ; => "shape of size 3"
        """:
            #=======================================================
            let exportAll = hadAttr("all")
            let force = forceAttr()
            let newNames = asAttr()

            if xKind in {Module, Object}:
                let obj = (if xKind == Module: x.singleton else: x)
                setSymbols(methodsAsFunctions(obj, exportAll), force, newNames)
            else:
                setSymbols(x.d, force, newNames)

    builtin "express",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "convert given value to Arturo code",
        args        = {
            "value" : {Any}
        },
        attrs       = {
            "pretty"    : ({Logical},"prettify generated code"),
            "unwrapped" : ({Logical},"omit external block notation"),
            "safe"      : ({Logical},"use safe strings")
        },
        returns     = {String},
        example     = """
            example: "Hello, world"
            example                 ; => Hello, world
            express example         ; => "Hello, world"
            ..........
            d: #[name: "John"]
            d\surname: "Doe"
            
            express d
            ; => #[name: "John" surname: "Doe"]
            ..........
            express.pretty #[name: "John" surname: "Doe"]
            ; => #[
            ;         name: "John"
            ;         surname: "Doe"
            ; ]
        """:
            #=======================================================
            push(newString(codify(x,
                pretty = (hadAttr("pretty")), 
                unwrapped = (hadAttr("unwrapped")), 
                safeStrings = (hadAttr("safe"))
            )))

    builtin "function",
        alias       = dollar,
        op          = opFunc,
        rule        = PrefixPrecedence,
        description = "create function with given arguments and body",
        args        = {
            "arguments" : {Literal, Block},
            "body"      : {Block}
        },
        attrs       = {
            "import"    : ({Block},"import/embed given list of symbols from current environment"),
            "export"    : ({Block},"export given symbols to parent"),
            "memoize"   : ({Logical},"store results of function calls"),
            "inline"    : ({Logical},"execute function without scope")
        },
        returns     = {Function},
        example     = """
            f: function [x][ x + 2 ]
            print f 10                ; 12

            f: $[x][x+2]
            print f 10                ; 12
            ..........
            multiply: function [x,y][
                x * y
            ]
            print multiply 3 5        ; 15
            ..........
            ; forcing typed parameters
            addThem: function [
                x :integer
                y :integer :floating
            ][
                x + y
            ]
            ..........
            ; adding complete documentation for user function
            ; using data comments within the body
            addThem: function [
                x :integer :floating
                y :integer :floating
            ][
                ;; description: « takes two numbers and adds them up
                ;; options: [
                ;;      mult: :integer « also multiply by given number
                ;; ]
                ;; returns: :integer :floating
                ;; example: {
                ;;      addThem 10 20
                ;;      addThem.mult:3 10 20
                ;; }

                mult?: attr 'mult
                switch not? null? mult? 
                    -> return mult? * x + y
                    -> return x + y
            ]

            info'addThem

            ; |--------------------------------------------------------------------------------
            ; |        addThem  :function                                          0x10EF0E528
            ; |--------------------------------------------------------------------------------
            ; |                 takes two numbers and adds them up
            ; |--------------------------------------------------------------------------------
            ; |          usage  addThem x :integer :floating
            ; |                         y :integer :floating
            ; |
            ; |        options  .mult :integer -> also multiply by given number
            ; |
            ; |        returns  :integer :floating
            ; |--------------------------------------------------------------------------------
            ..........
            publicF: function [z].export:['x][
                print ["z =>" z]
                x: 5
            ]

            publicF 10
            ; z => 10

            print x
            ; 5
            ..........
            ; memoization
            fib: $[x].memoize[
                switch x<2 -> 1
                           -> (fib x-1) + (fib x-2)
            ]

            loop 1..25 [x][
                print ["Fibonacci of" x "=" fib x]
            ]
            ..........
            ; a block of exactly 3 integers
            average: function [xs [3 :integer]][
                (sum xs) / 3
            ]

            average [3 6 9]     ; => 6
            average [1 2]
            ; >> Assertion | [is? [3 :integer] xs]
        """:
            #=======================================================
            var imports: Value = nil
            if checkAttr("import"):
                var ret = initOrderedTable[string,Value]()
                for item in aImport.a:
                    requireAttrValue("import", item, {Word, Literal})
                    ret[item.s] = FetchSym(item.s)
                imports = newDictionary(ret)

            var exports: Value = nil

            if checkAttr("export"):
                requireAttrValueBlock("export", aExport, {Word, Literal})
                exports = aExport

            var memoize = (hadAttr("memoize"))
            var inline = (hadAttr("inline"))

            let argBlock =
                if xKind == Block: 
                    requireValueBlock(x, {Word, Literal, Type, Block})
                    requireParamTypes(x)
                    x.a
                else: @[x]

            var inPath: ref string = nil
            if (let currentF = currentFrame(); currentF != entryFrame()):
                new(inPath)
                inPath[] = currentF.path

            let fun = newFunctionFromDefinition(argBlock, y, imports, exports, memoize, inline, inPath)
            if y.scoped:
                # it can see the variables of the method it's in
                fun.scope = ScopedFrame
            push(fun)

    builtin "if",
        alias       = unaliased, 
        op          = opIf,
        rule        = PrefixPrecedence,
        description = "perform action, if given condition is not false or null",
        args        = {
            "condition" : {Any},
            "action"    : {Block,Bytecode}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            x: 2
            
            if x=2 -> print "yes, that's right!"
            ; yes, that's right!
        """:
            #=======================================================
            let condition = not (xKind==Null or isFalse(x))
            if condition: 
                execUnscoped(y)

    when not defined(WEB):
        # TODO(Core/__VerbosePackager) Find an elegant way to inject hidden functions
        #  labels: library, enhancement, cleanup
        builtin "__VerbosePackager",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "",
            args        = NoArgs,
            attrs       = NoAttrs,
            returns     = {Nothing,Dictionary,Block},
            example     = """
            """:
                #=======================================================
                VerbosePackager = true
                
        # TODO(Core/import) `.lean` not always working properly
        #  basically, if you make 2 imports of the same package, one `.lean` and another normal one
        #  the 2nd one breaks. Does it have to do with our `execDictionary`?
        #  labels: library, bug, unit-test
        builtin "import",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "import given package",
            args        = {
                "package"   : {String,Literal,PathLiteral,Block}
            },
            attrs       = {
                "version"   : ({Version},"specify package version"),
                "min"       : ({Logical},"get any version >= the specified one"),
                "branch"    : ({String,Literal},"use specific branch for repository url (default: main)"),
                "latest"    : ({Logical},"always check for the latest version available"),
                "lean"      : ({Logical},"return as a dictionary, instead of importing in main namespace"),
                "only"      : ({Block},"import only selected symbols, if available"),
                "force"     : ({Logical},"overwrite existing symbols & types"),
                "as"        : ({Dictionary},"set symbols & types under the new names given"),
                "verbose"   : ({Logical},"output extra information"),
                "library"   : ({Logical},"import native (C) library - or C file, compiling it first - to look for `foreign` functions in (from a block: the first one found)")
            },
            returns     = {Nothing,Dictionary,Block},
            example     = """
                import "dummy"                      ; import the package 'dummy'
                do ::
                    print dummyFunc 10              ; and use it :)
                ..........
                import.version:0.0.3 "dummy"        ; import a specific version

                import.min.version:0.0.3 "dummy"    ; import at least the give version;
                                                    ; if there is a newer one, it will pull this one
                ..........
                import.latest "dummy"               ; whether we already have the package or not
                                                    ; always try to pull the latest version
                ..........
                import "https://github.com/arturo-lang/dummy-package"
                ; we may also import user repositories directly

                import.branch:"main" "https://github.com/arturo-lang/dummy-package"
                ; even specifying the branch to pull
                ..........
                import "somefile.art"               ; importing a local file is possible

                import "somepackage"                ; the same works if we have a folder that
                                                    ; is actually structured like a package
                ..........
                import "somepackage/extras"         ; import an optional part of a package:
                                                    ; one its `info.art` says it provides, e.g.
                                                    ;     provides: #[extras: {src/extras}]

                import 'somepackage\extras          ; (the very same)
                ..........
                d: import.lean "dummy"              ; importing a package as a dictionary
                                                    ; for better namespace isolation

                do [
                    print d\dummyFunc 10            ; works fine :)
                ]
                ..........
                import "dummy"                      ; throws an error, if importing it
                                                    ; would overwrite any existing symbol - or type

                import.as: #[myFunc: 'dummyFunc] "dummy"
                                                    ; so: set it under a different name

                import.as: #[dummyPoint: :point] "dummy"
                                                    ; (the same goes for types)

                import.force "dummy"                ; or overwrite it
                ..........
                greetings: module [
                    import "dummy"                  ; in a module: just for the module itself,
                                                    ; nothing is set outside of it (types included)

                    greet: method.public [x][
                        \dummyFunc x               ; used like its own methods
                    ]
                ]
                ..........
                import.library "sqlite3"            ; import a native library
                open: foreign 'sqlite3_open [file :string 'db :pointer] :i32

                import.library ["z" "zlib1"]        ; the first one found
                ..........
                import.library "fast.c"             ; import our own C code: compiled just once
                                                    ; (unless it changes), with the system's compiler
                twice: foreign 'twice [n :cint] :cint

                import.library ["fast" "fast.c"]    ; already compiled? then, no compiler needed
            """:
                #=======================================================

                when not defined(WEB):
                    if hadAttr("library"):
                        when not defined(FFI):
                            showUnsupportedFeatureError("import.library", "ffi")
                        if xKind == Block:
                            var names: seq[string]
                            for item in x.a:
                                if item.kind notin {String, Literal}:
                                    Error_LibraryNotLoaded($(item))
                                names.add(item.s)
                            importNativeLibrary(names)
                        else:
                            if xKind notin {String, Literal}:
                                Error_LibraryNotLoaded($(x))
                            importNativeLibrary(@[x.s])
                        return

                var branch = "main"
                let latest = hadAttr("latest")
                let verbose = hadAttr("verbose")
                let lean = hadAttr("lean")
                # right in a module's body: just for the module itself
                # (nothing set for real elsewhere: what we have, we check)
                let inModule = not lean and inModuleBody()
                let hadForce = hadAttr("force")
                let force = hadForce or (not inModule and ImportsInProgress.len > 0)
                let newNames = asAttr()
                var importOnly: seq[string] = @[]

                var verspec = (true, NoPackageVersion)
                # (a path is a part of a package: 'somepackage\extras)
                let packageName = proc (v: Value): string =
                    if v.kind in {Path, PathLiteral}:
                        v.p.map((p) => (if p.kind in {Word, Literal, String}: p.s else: $(p))).join("/")
                    else:
                        v.s

                var pkgs: seq[string]
                if xKind in {String, Literal, PathLiteral}:
                    pkgs.add(packageName(x))
                else:
                    requireValueBlock(x, {String, Literal, Word, Path, PathLiteral})
                    pkgs = x.a.map(packageName)

                let multiple = pkgs.len > 1
                
                if checkAttr("version"):
                    verspec = (hadAttr("min"), aVersion.version)

                if checkAttr("branch"):
                    branch = aBranch.s

                if checkAttr("only"):
                    requireAttrValueBlock("only", aOnly, {String, Literal, Word})
                    importOnly = aOnly.a.map((w) =>  w.s)

                let verboseBefore = VerbosePackager
                if verbose:
                    VerbosePackager = true

                var ret: ValueArray

                for pkg in pkgs:
                    when defined(BUNDLE):
                        # which one it is, has already been decided
                        let version = (if verspec[1] == NoPackageVersion: "" else: $(verspec[1]))
                        let (code, src) = getBundledModule(pkg, version)
                        if src == "":
                            Error_PackageNotFound(pkg)
                    else:
                        let res = getEntryForPackage(pkg, verspec, branch, latest)
                        if res.isNone:
                            Error_PackageNotFound(pkg)

                        let src = res.get()
                        if not src.fileExists():
                            Error_PackageNotValid(pkg)

                    let importer = ownTypeScope()
                    let typeScope = enterTypeScope(src, importer)

                    importingFile(src, pkg):
                        let parsed =
                            when defined(BUNDLE): doParse(code, isFile=false, inFile=true)
                            else: doParse(src, isFile=true)

                        if not parsed.isNil:
                            if not lean:
                                var previous: ValueDict
                                let syms = scopedModule(src, parsed, importOnly, previous)
                                var typeClashes: seq[string]
                                let types = importedTypes(typeScope, importer, hadForce, newNames, typeClashes)
                                setSymbols(syms, force, newNames, previous, inModule, typeClashes)
                                setTypes(types, importer)
                            else:
                                let got = execScopedModule(parsed, importOnly)
                                # (nothing gets overwritten: we haven't asked for anything to be set)
                                var ignored: seq[string]
                                setTypes(importedTypes(typeScope, importer, false, newNames, ignored), importer)
                                if multiple:
                                    ret.add(newDictionary(got))
                                else:
                                    push(newDictionary(got))

                VerbosePackager = verboseBefore

                if multiple and lean:
                    push(newBlock(ret))

    # TOOD(Core\let) Update thrown errors
    # Basically those errors are placeholders, and need to be replaced very soon.
    # Related: https://github.com/arturo-lang/arturo/pull/1601#issuecomment-2059027876
    builtin "let",
        alias       = colon, 
        op          = opNop,
        rule        = InfixPrecedence,
        description = "set symbol to given value",
        args        = {
            "symbol"    : {String,Literal,Block,Word},
            "value"     : {Any}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            let 'x 10               ; x: 10
            print x                 ; 10
            ..........
            ; variable assignments
            "a": 2                  ; a: 2
            
            {_someValue}: 3
            print var {_someValue}  ; 3
            ..........
            ; multiple assignments
            [a b]: [1 2]
            print a                 ; 1
            print b                 ; 2
            ..........
            ; multiple assignment to single value
            [a b c]: 5
            print a                 ; 5
            print b                 ; 5
            print c                 ; 5
            ..........
            ; unpacking slices and multiple assignment
            [a [b] d c]: [1 2 3 4 5]
            print a                 ; 1
            print b                 ; [2 3]
            print c                 ; 4
            print d                 ; 5
            ..........
            ; tuple unpacking
            divmod: function [x,y][
                @[x/y x%y]
            ]
            [d,m]: divmod 10 3      ; d: 3, m: 1
        """:
            #=======================================================
            if xKind==Block and yKind!=Block:
                for symbol in x.a:
                    if symbol.kind != Word:
                        Error_CannotUnpack(codify(x), "Not a valid name: " & codify(symbol))

                for symbol in x.a:
                    SetSym(symbol.s, y, safe=true)
            
            elif xKind==Block:

                if x.a.len > y.a.len:
                    # Example: [a b]: [1]
                    # Example: [a [b]]: [1]
                    Error_CannotUnpack(codify(x), "Not enough values: got " & $(y.a.len) & ", expected " & $(x.a.len))

                let diff = y.a.len - x.a.len
                var leftItems = 0
                var blockFound = false
                
                for idx, el in x.a.pairs:
                    if el.kind notin {Block, Word, String, Literal}:
                        Error_CannotUnpack(codify(x), "Not a valid name: " & codify(el))
                    if el.kind == Block:
                        if blockFound:
                            # Example: [[a] [b]]: [1 2]
                            Error_CannotUnpack(codify(x), "Only one slice (e.g. `[b]`) is allowed")
                        if el.a.len == 1:
                            if el.a[0].kind notin {Word, String, Literal}:
                                Error_CannotUnpack(codify(x), "Not a valid name: " & codify(el.a[0]))
                        if el.a.len > 1:
                            # Example: [[a b]]: [1 2]
                            Error_CannotUnpack(codify(x), "A slice takes a single name, e.g. `[b]`")
                        blockFound = true
                        leftItems = idx

                if not blockFound:
                    if x.a.len < y.a.len:
                        # Example: [a]: [1 2]
                        Error_CannotUnpack(codify(x), "Too many values: got " & $(y.a.len) & ", expected " & $(x.a.len))

                    for idx, symbol in x.a.pairs:
                        SetSym(symbol.s, y.a[idx], safe=true)
                else:

                    # Left side
                    for idx in 0..<leftItems:
                        let symbol = x.a[idx]
                        SetSym(symbol.s, y.a[idx], safe=true)

                    # Unpack
                    if x.a[leftItems].a.len != 0:
                        let 
                            symbol = x.a[leftItems].a[0]
                            unpackedBuffer = y.a[(leftItems)..(leftItems + diff)]

                        SetSym(symbol.s, newBlock(unpackedBuffer), safe=true)

                    # Right side
                    for idx in (leftItems + 1)..x.a.high:
                        let symbol = x.a[idx]
                        SetSym(symbol.s, y.a[idx + diff], safe=true)

            else:
                SetInPlace(y, safe=true)

    builtin "method",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "create type method with given arguments and body",
        args        = {
            "arguments" : {Literal, Block},
            "body"      : {Block}
        },
        attrs       = {
            "distinct"  : ({Logical},"shouldn't be treated as a magic method"),
            "public"    : ({Logical},"make method public (relevant only in modules!)"),
            "inline"    : ({Logical},"execute method without scope (what blocks passed to it set, stays set)"),
            "import"    : ({Block},"import/embed given list of symbols from current environment"),
            "export"    : ({Block},"export given symbols to parent")
        },
        returns     = {Method},
        example     = """
        define :cat [
            init: method [nick :string age :integer][
                this\nick: join.with: " " @["Mr." capitalize nick]
                this\age: age
            ]

            ; Function overloading
            add: method [years :integer][
                this\age: age + this\age
            ]

            meow: method [][
                print [~"|this\nick|:" "'meow!'"]
            ]
        ]

        a: to :cat [15 15]
        ; >> Assertion | [is? :string nick]
        ;        error |  

        snowflake: to :cat ["snowflake" 3]

        snowflake\meow
        ; Mr. Snowflake: 'meow!'

        ; use `do -> snowflake\meow` instead 
        ; when running the above code from a file

        add snowflake 3
        snowflake\age
        ; => 6

        snowflake\add 3
        print snowflake\age
        ; => 9

        ; use `do [snowflake\add 3]` instead
        ; when running the above code from a file
        ..........
        counter: module [
            run: method.public [b][ do b ]
            runInline: method.public.inline [b][ do b ]
        ]!

        count: 0
        counter\run [ count: count + 1 ]
        print count             ; 0 (undone, when `run` returns)

        counter\runInline [ count: count + 1 ]
        print count             ; 1
        """:
            #=======================================================
            let isDistinct = hadAttr("distinct")
            let isPublic = hadAttr("public")
            let isInline = hadAttr("inline")

            var imports: Value = nil
            if checkAttr("import"):
                var ret = initOrderedTable[string,Value]()
                for item in aImport.a:
                    requireAttrValue("import", item, {Word, Literal})
                    ret[item.s] = FetchSym(item.s)
                imports = newDictionary(ret)

            var exports: Value = nil
            if checkAttr("export"):
                requireAttrValueBlock("export", aExport, {Word, Literal})
                exports = aExport
            
            let argBlock =
                if xKind == Block: 
                    requireValueBlock(x, {Word, Literal, Type, Block})
                    requireParamTypes(x)
                    x.a
                else: @[x]

            var inPath: ref string = nil
            if (let currentF = currentFrame(); currentF != entryFrame()):
                new(inPath)
                inPath[] = currentF.path

            push(newMethodFromDefinition(argBlock, y, isDistinct, isPublic, inPath, isInline, imports, exports))

    builtin "module",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "create new module with given contents",
        args        = {
            "contents"  : {Block, Dictionary}
        },
        attrs       = {
            "with"  : ({Block},"use given initialization parameters"),
        },
        returns     = {Module},
        example     = """
        ui: module [

            namedRule: method [title :string width :integer][
                title: ~" |title| "
                pad.center.with: '=' title width
            ]

            section: method.public [title :string content :string width :integer][
                ~{
                    |\namedRule title width|
                    |content|
                    |\namedRule title width|
                }
            ]
        ]

        export ui!

        print section "Hello" "World" 50
        ; ===================== Hello ======================
        ; World
        ; ===================== Hello ======================
        print set? 'ui          ; true
        print set? 'namedRule   ; false
        print set? 'section     ; true
        ..........
        ui: [

            init: method [symbol :char][
                \symbol: symbol
            ]

            namedRule: method [title :string width :integer][
                title: ~" |title| "
                pad.center.with: \symbol title width
            ]

            section: method.public [title :string content :string width :integer][
                ~{
                    |\namedRule title width|
                    |content|
                    |\namedRule title width|
                }
            ]
        ]

        export module.with: ['~'] ui!  
        print section "Example" "This is an example" 40
        ; ~~~~~~~~~~~~~~~ Example ~~~~~~~~~~~~~~~~
        ; This is an example
        ; ~~~~~~~~~~~~~~~ Example ~~~~~~~~~~~~~~~~
        ..........
        ; public methods can also be called through the module,
        ; without exporting anything (and - like all methods -
        ; they don't see the variables of whoever calls them)
        greeter: module [
            hello: method.public [name][ ~"Hello, |name|!" ]
        ]!

        print greeter\hello "World"     ; Hello, World!
        print set? 'hello               ; false
        ..........
        ; types defined in a module - or imported in it - are
        ; just for the module
        ; (those meant for everybody go outside of it)
        bank: module [
            define :account [owner :string]

            open: method.public [name][ to :account @[name] ]
        ]!

        account: bank\open "John"
        print account\owner             ; John
        print defined? :account         ; false
        """:
            #=======================================================
            var definitions: ValueDict = newOrderedTable[string,Value]()
            var inherits: Value = VNULL
            var super: ValueDict = newOrderedTable[string,Value]()
            var initUsing: ValueArray = @[]

            if checkAttr("with"):
                initUsing = aWith.a

            if xKind == Block:
                if (let constructorMethod = generatedConstructor(x.a); not constructorMethod.isNil):
                    definitions[$ConstructorM] = constructorMethod
                else:
                    when not defined(WEB):
                        let typeScope = moduleTypeScope(x, ownTypeScope())
                        ModuleBodies.add(ModuleBody(
                            dictionaries: DictSyms.len + 1,
                            scopes: ScopeStack.len,
                            inlineCalls: InlineCalls,
                            imports: ImportsInProgress.len,
                            imported: newOrderedTable[string,Value](),
                            typeScope: typeScope
                        ))
                        var body: ModuleBody
                        try:
                            for k,v in newDictionary(execDictionary(x)).d:
                                definitions[k] = v
                        finally:
                            body = ModuleBodies.pop()

                        # what we imported, we can't replace with our own
                        # (unless `.force`d: we'd be calling the wrong one)
                        var clashes: seq[string]
                        for k,v in body.imported.pairs:
                            if not system.`==`(definitions.getOrDefault(k), v):
                                clashes.add(k)
                        if clashes.len > 0:
                            Error_SymbolsAlreadySet(clashes)
                    else:
                        discard moduleTypeScope(x, ownTypeScope())
                        for k,v in newDictionary(execDictionary(x)).d:
                            definitions[k] = v
            elif xKind == Dictionary:
                for k,v in x.d:
                    definitions[k] = copyValue(v)

            # TODO(Core\module) should show error in case magic methods are included
            #  magic methods are of no use in that case
            #  labels: vm, error handling

            scopeMethods(definitions)
            
            # Get fields
            let fieldTable = getFieldTable(definitions)

            # Generate internal module identifier
            when not defined(WEB):
                let moduleId = "module" & "_" & $(genOid())
            else:
                let moduleId = "module" & "_" & $(rand(1_000_000_000..2_000_000_000))

            let proto = newPrototype(moduleId, definitions, inherits, fieldTable, super)
            let singleton = generateNewObject(proto, initUsing)

            push(newModule(singleton))

    builtin "new",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "create new value by cloning given one",
        args        = {
            "value"     : {Any}
        },
        attrs       = NoAttrs,
        returns     = {Any},
        example     = """
            c: "Hello"
            d: new c        ; make a copy of the older string

            ; changing one string in-place
            ; will change only the string in question

            'd ++ "World"
            print d                 ; HelloWorld
            print c                 ; Hello
        """:
            #=======================================================
            push(copyValue(x))

    builtin "parse",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "parse given string as an Arturo value",
        args        = {
            "code"   : {String, Block}
        },
        attrs       = {
            "all"       : ({Logical},"get all values - in a block - and not just the first one"),
            "data"      : ({Logical},"parse input as Arturo data block (unstable!)")
        },
        returns     = {Any},
        example     = """
            parse "123"         ; 123 (:integer)
            parse "3.14"        ; 3.14 (:floating)
            parse "true"        ; true (:logical)
            parse "[1 2 3]"     ; [1 2 3] (:block)
            ..........
            parse "1 2 3"       ; 1
            parse.all "1 2 3"   ; [1 2 3]
        """:
            #=======================================================
            if xKind == String:
                when defined(BUNDLE):
                    let (src, _) = getBundledOrSource(x.s)
                else:
                    let (src, _) = getSource(x.s)
                
                let ret = doParse(src, isFile=false)
                if unlikely(hadAttr("data")):
                    push(parseDataBlock(ret))
                elif hadAttr("all"):
                    push(ret)
                elif ret.a.len == 0:
                    push(VNULL)
                else:
                    push(ret.a[0])
            else:
                if unlikely(hadAttr("data")):
                    push(parseDataBlock(x))
                else:
                    push(x)

    builtin "return",
        alias       = unaliased, 
        op          = opReturn,
        rule        = PrefixPrecedence,
        description = "return given value from current function",
        args        = {
            "value" : {Any}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            f: function [x][ 
                loop 1..x 'y [ 
                    if y=5 [ return y*2 ] 
                ] 
                return x*2
            ]
            
            print f 3         ; 6
            print f 6         ; 10
        """:
            #=======================================================
            push(x)
            raise ReturnTriggered()

    builtin "switch",
        alias       = question, 
        op          = opSwitch,
        rule        = InfixPrecedence,
        description = "if condition is not false or null perform given action, otherwise perform alternative action",
        args        = {
            "condition"     : {Any},
            "action"        : {Block},
            "alternative"   : {Block}
        },
        attrs       = NoAttrs,
        returns     = {Any},
        example     = """
            x: 2
            
            switch x=2 -> print "yes, that's right!"
                       -> print "nope, that's not right!"
            ; yes, that's right!
        """:
            #=======================================================
            let condition = not (xKind==Null or isFalse(x))
            if condition: 
                execUnscoped(y)
            else:
                execUnscoped(z)

    builtin "unless",
        alias       = unaliased, 
        op          = opUnless,
        rule        = PrefixPrecedence,
        description = "perform action, if given condition is false or null",
        args        = {
            "condition" : {Any},
            "action"    : {Block,Bytecode}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            x: 2
            
            unless x=1 -> print "yep, x is not 1!"
            ; yep, x is not 1!
        """:
            #=======================================================
            let condition = xKind==Null or isFalse(x)
            if condition: 
                execUnscoped(y)

    builtin "unset",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "undefine given symbol, if already defined",
        args        = {
            "symbol"    : {String,Literal}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            a: 2
            print a
            ; 2

            unset 'a
            print a
            ; will throw an error
        """:
            #=======================================================
            UnsetSym(x.s)

    builtin "unstack",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "pop top N values from stack",
        args        = {
            "number"    : {Integer}
        },
        attrs       = NoAttrs,
        returns     = {Any},
        example     = """
            1 2 3
            a: unstack 1        ; a: 3

            1 2 3
            b: unstack 2        ; b: [3 2]
            ..........
            ; You can also discard the values using `discard`
            1 2 3
            discard unstack 1   ; popped 3 from the stack
        """:
            #=======================================================
            requireNormalInteger(x)
            if Stack[0..SP-1].len < x.i: 
                Error_StackUnderflow()
            
            if x.i==1:
                discard
            else:
                var res: ValueArray
                var i = 0
                while i<x.i:
                    res.add stack.pop()
                    i+=1
                push(newBlock(res))

    builtin "until",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "execute action until the given condition is not false or null",
        args        = {
            "action"    : {Block,Bytecode},
            "condition" : {Block,Bytecode}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            i: 0 
            until [
                print ["i =>" i] 
                i: i + 1
            ][i = 10]
            
            ; i => 0 
            ; i => 1 
            ; i => 2 
            ; i => 3 
            ; i => 4 
            ; i => 5 
            ; i => 6 
            ; i => 7 
            ; i => 8 
            ; i => 9 
        """:
            #=======================================================
            let preevaledX = evalOrGet(x)
            let preevaledY = evalOrGet(y)

            # (if the condition gives nothing, whatever
            # the action gave is what counts)
            let stop = SP

            while true:
                handleBranching:
                    execUnscoped(preevaledX)
                do:
                    discard
                execUnscoped(preevaledY)

                let popped = popResult(stop)
                if not (popped.kind==Null or isFalse(popped)):
                    break

    builtin "using",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "execute block with a pre-defined given `this` value",
        args        = {
            "this"  : {Any},
            "body"  : {Block}
        },
        attrs       = {
            "flat"  : ({Logical},"call the public methods of given module (or object) by their name alone, too")
        },
        returns     = {Nothing},
        example     = """
            p: #[name: "John" surname: "Doe" age: 38]
            using p [
                print \name             ; access our
                print \age              ; fields directly

                \surname: "Smith"       ; or change their value
            ]
            ; John
            ; 38
            ..........
            html: module [
                div: method.public [b][ ~"<div>|join do b|</div>" ]
                p: method.public [t][ ~"<p>|t|</p>" ]
            ]!

            using.flat html [
                print div [ @[p "Hello" p upper "world"] ]
            ]
            ; <div><p>Hello</p><p>WORLD</p></div>

            ; (with `.flat`, a module's public methods can be called
            ; by their name alone, for as long as the block runs)
        """:
            #=======================================================
            let thisId = symId("this")

            if hadAttr("flat") and xKind in {Module, Object}:
                let obj = (if xKind == Module: x.singleton else: x)
                let words = methodsAsFunctions(obj, all=false)

                var protected = @[thisId]
                for k in words.keys: protected.add(symId(k))

                prepareLeakless(protected)

                SetSymById(thisId, x, safe=true)
                for k,v in words.pairs:
                    SetSym(k, v)

                try:
                    let evaled: Translation = doEval(y, useStored=false)
                    execUnscoped(evaled)
                finally:
                    finalizeLeakless()
            else:
                prepareLeaklessOne(thisId)

                SetSymById(thisId, x, safe=true)

                try:
                    let evaled: Translation = doEval(y, useStored=false)
                    execUnscoped(evaled)
                finally:
                    finalizeLeaklessOne()

    builtin "var",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get symbol value by given name",
        args        = {
            "symbol"    : {String,Literal,PathLiteral,Word}
        },
        attrs       = NoAttrs,
        returns     = {Any},
        example     = """
            a: 2
            print var 'a            ; 2

            f: function [x][x+2]
            print f 10              ; 12

            g: var 'f               
            print g 10              ; 12
        """:
            #=======================================================
            if xKind in {String,Literal,Word}:
                push(FetchSym(x.s))
            else:
                push(FetchPathSym(x.p))

    builtin "when",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check conditions one by one and execute corresponding block accordingly",
        args        = {
            "conditions"   : {Block}
        },
        attrs       = {
            "any"   : ({Logical},"check all conditions, without breaking, regardless of success"),
            "has"   : ({Any}, "prepend given value to each of the conditions")
        },
        returns     = {Logical},
        example     = """
            ; the main block is always evaluated!
            when [
                prime? 4 -> print "yes, 4 is prime - wait, what?!"
                prime? 5 -> print "yes, 5 is prime"
                prime? 7 -> print "yes, 6 is prime"
                true     -> print "none of the above was true"
            ]
            ; yes, 5 is prime
            ..........
            when.any [
                prime? 4 -> print "yes, 4 is prime - wait, what?!"
                prime? 5 -> print "yes, 5 is prime"
                prime? 7 -> print "yes, 7 is prime"
            ]
            ; yes, 5 is prime
            ; yes, 7 is prime
            ..........
            x: 2
            when.has: x [
                [=0] -> print "x is zero!"
                [<1] -> print "x is less than 1"
                [<4] -> print "x is less than 4"
                true -> print "x is >= 4"
            ]
            ; x is less than 4
            ..........
            f: function [x][
                print ["called F with:" x]
                return odd? x
            ]
            ; short-circuiting:
            ; conditions are not evaluated unless needed
            when [
                [f 10]-> print "F 10"
                [f 11]-> print "F 11"
                [f 12]-> print "F 12"
            ]
            ; called F with: 10 
            ; called F with: 11 
            ; F 11

        """:
            #=======================================================
            let withAny = (hadAttr("any"))
            var has: Value = nil
            if checkAttr("has"):
                has = aHas
            
            let stop = SP
            execUnscoped(x)
            let arr: ValueArray = sTopsFrom(stop)
            SP = stop

            var i = 0
            while i < arr.len-1:
                var item = arr[i]

                if item.kind == Block:
                    var blk = newBlock(item.a)

                    if not has.isNil:
                        blk.a = @[has] & blk.a

                    let conditionStop = SP
                    execUnscoped(blk)
                    item = popResult(conditionStop)
                
                if not (item.kind==Null or isFalse(item)):
                    requireValue(arr[i+1], {Block, Bytecode})
                    execUnscoped(arr[i+1])
                    if not withAny:
                        break
                i += 2

    builtin "while",
        alias       = unaliased, 
        op          = opWhile,
        rule        = PrefixPrecedence,
        description = "execute action while the given condition is is not false or null",
        args        = {
            "condition" : {Block,Bytecode,Null},
            "action"    : {Block,Bytecode}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            i: 0 
            while [i<10][
                print ["i =>" i] 
                i: i + 1
            ]
            
            ; i => 0 
            ; i => 1 
            ; i => 2 
            ; i => 3 
            ; i => 4 
            ; i => 5 
            ; i => 6 
            ; i => 7 
            ; i => 8 
            ; i => 9 

            while ø [
                print "something"   ; infinitely
            ]
        """:
            #=======================================================
            if xKind==Null:
                let preevaledY = evalOrGet(y)
                while true:
                    handleBranching:
                        execUnscoped(preevaledY)
                    do:
                        discard
            else:
                let preevaledX = evalOrGet(x)
                let preevaledY = evalOrGet(y)

                # (a condition that gives nothing - e.g. an empty block -
                # is as good as null)
                let stop = SP
                execUnscoped(preevaledX)
                var popped = popResult(stop)

                while not (popped.kind==Null or isFalse(popped)):
                    handleBranching:
                        execUnscoped(preevaledY)
                    do:
                        discard
                    execUnscoped(preevaledX)
                    popped = popResult(stop)
    
    builtin "with",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "create closure-style block by embedding given words",
        args        = {
            "embed" : {String, Literal, Word, Block, Dictionary},
            "body"  : {Block}
        },
        attrs       = NoAttrs,
        returns     = {Block},
        example     = """
            f: function [x][
                with [x][
                    "the multiple of" x "is" 2*x
                ]
            ]

            multiplier: f 10

            print multiplier
            ; the multiple of 10 is 20
        """:
            #=======================================================
            var blk: ValueArray = y.a
            if xKind in {String,Literal,Word}:
                blk.insert(FetchSym(x.s))
                blk.insert(newLabel(x.s))
            elif xKind == Dictionary:
                for k,v in x.d.pairs:
                    blk.insert(v)
                    blk.insert(newLabel(k))
            else:
                for item in x.a:
                    requireValue(item, {Word,Literal})
                    blk.insert(FetchSym(item.s))
                    blk.insert(newLabel(item.s))

            push(newBlock(blk))

    #----------------------------
    # Predicates
    #----------------------------

    builtin "set?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given variable is defined",
        args        = {
            "symbol"    : {String,Literal}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            boom: 12
            print set? 'boom          ; true
            
            print set? 'zoom          ; false
        """:
            #=======================================================
            push(newLogical(SymExists(x.s)))

    #----------------------------
    # Constants
    #----------------------------

    constant "any",
        alias       = underscore,
        description = "the ANY constant":
            VANY

    constant "null",
        alias       = slashedzero,
        description = "the NULL constant":
            VNULL
