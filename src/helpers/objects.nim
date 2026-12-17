#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/objects.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import std/sequtils, strutils, sugar, tables
    
import helpers/types

import vm/values/[value, comparison]
import vm/values/custom/[vsymbol]

import vm/[exec, errors, opcodes, stack]
import vm/values/printable

#=======================================
# Constants
#=======================================

const
    ThisRef*            = "this"
    SuperRef*           = "super"

    # TODO(OOP) Should we allow subtyping "some" of our built-in types?
    #  and if so: what would that mean?
    #  labels: open discussion, oop, values
    # GenerateNumericSubtype* = """
    #     init: method [v %TYPE%][
    #         this\value: v
    #     ]

    #     compare: method [that][
    #         (is? %TYPE% that)? -> compare this\value that\value
    #                            -> compare this\value that
    #     ]

    #     add: method [that][
    #         to %TYPE% @[
    #             add this\value (is? %TYPE% that)? -> that\value -> that
    #         ]
    #     ]

    #     sub: method [that][
    #         to %TYPE% @[
    #             sub this\value (is? %TYPE% that)? -> that\value -> that
    #         ]
    #     ]

    #     mul: method [that][
    #         to %TYPE% @[
    #             mul this\value (is? %TYPE% that)? -> that\value -> that
    #         ]
    #     ]

    #     div: method [that][
    #         to %TYPE% @[
    #             div this\value (is? %TYPE% that)? -> that\value -> that
    #         ]
    #     ]

    #     fdiv: method [that][
    #         to %TYPE% @[
    #             fdiv this\value (is? %TYPE% that)? -> that\value -> that
    #         ]
    #     ]

    #     mod: method [that][
    #         to %TYPE% @[
    #             mod this\value (is? %TYPE% that)? -> that\value -> that
    #         ]
    #     ]

    #     pow: method [that][
    #         to %TYPE% @[
    #             pow this\value (is? %TYPE% that)? -> that\value -> that
    #         ]
    #     ]

    #     inc: method [][
    #         to %TYPE% @[
    #             inc this\value
    #         ]
    #     ]

    #     dec: method [][
    #         to %TYPE% @[
    #             dec this\value
    #         ]
    #     ]

    #     neg: method [][
    #         to %TYPE% @[
    #             neg this\value
    #         ]
    #     ]

    #     string: method []-> to :string this\value
    #     integer: method []-> to :integer this\value
    #     floating: method []-> to :floating this\value
    #     rational: method []-> to :rational this\value
    #     complex: method []-> to :complex this\value
    #     quantity: method []-> to :quantity this\value
    # """

#=======================================
# Helpers
#=======================================

template checkArguments(pr: Prototype, values: ValueArray | ValueDict) =
    when values is ValueArray:
        if pr.fields.len != values.len:
            Error_IncorrectNumberOfArgumentsForInitializer(pr.name, values.len, toSeq(pr.fields.keys))
    else:
        if (pr.fields.len != 0 or (pr.fields.len == 0 and pr.content.hasKey($ConstructorM))) and pr.fields.len != values.len:
            Error_IncorrectNumberOfArgumentsForInitializer(pr.name, values.len, toSeq(pr.fields.keys))

proc fetchConstructorArguments(pr: Prototype, values: ValueArray | ValueDict, args: var ValueArray): bool =
    result = true

    when values is ValueArray:
        for v in values:
            args.add(v)
    else:
        if pr.fields.len == 0:
            return false
        else:
            for k,v in pr.fields:
                if k != ThisRef:
                    if (let vv = values.getOrDefault(k, nil); not vv.isNil):
                        args.add(vv)
                    else:
                        Error_MissingArgumentForInitializer(pr.name, k)

# TODO(Helpers/objects) Should check defined magic methods for validity
#  obviously, we cannot check everything beforehand (if the parems are correct
#  or if the method return what it should - or if it returns at all, for that
#  matter). But we should - at least - check if the given magic method has the
#  correct number of arguments. And if not, throw an error.
#  labels: oop, error handling
func processMagic(mm: var MagicMethods, methodName: string, target: Value) {.inline.} =
    try:
        let mgk = parseEnum[MagicMethod](methodName)
        mm[mgk] = proc (args: ValueArray) =
            callMethod(target, "\\" & methodName, args)
    except:
        discard

#=======================================
# Iterators
#=======================================

iterator objectKeys*(vd: ValueDict): string =
    for k,v in vd:
        if v.kind != Method:
            yield k

iterator objectMethods*(vd: ValueDict): string =
    for k,v in vd:
        if v.kind == Method:
            yield k

iterator objectValues*(vd: ValueDict): Value =
    for _,v in vd:
        if v.kind != Method:
            yield v

iterator objectPairs*(vd: ValueDict): (string, Value) =
    for k,v in vd:
        if v.kind != Method:
            yield (k,v)

#=======================================
# Methods
#=======================================

func flattenedObject*(vd: ValueDict): ValueArray =
    for k,v in vd.objectPairs:
        result.add(newString(k))
        result.add(v)

func objectSize*(vd: ValueDict): int =
    for v in vd.objectValues:
        if v.kind != Method:
            result += 1

func generatedConstructor*(params: ValueArray): Value {.inline.} =
    if params.len > 0 and params.all((x) => x.kind in {Word, Literal, String, Type} or isTypeSpec(x)):
        let constructorBody = newBlock()
        for val in params:
            if val.kind in {Word, Literal, String}:
                constructorBody.a.add(@[
                    newPathLabel(@[newWord(ThisRef), newWord(val.s)]),
                    newWord(val.s)
                ])

        return newMethodFromDefinition(params, constructorBody)
    
    return nil

proc plainFields*(params: ValueArray): seq[PlainField] =
    ## the fields of a type defined with nothing but these
    ## (e.g. `define :point [x :integer y :integer]`) & their types:
    ## so that they can be set directly, without calling a constructor
    for item in params:
        if item.kind in {Word, Literal, String}: result.add((item.s, @[]))
        elif result.len == 0: return @[]
        else: result[^1].types.add(item)

func mentionsSuper*(blk: Value): bool =
    for item in blk.a:
        if item.kind in {Word, Label} and item.s == SuperRef: return true
        if item.kind in {Block, Inline} and mentionsSuper(item): return true
    false

proc generatedDerivedConstructor*(parentConstructor: Value, params: ValueArray): Value =
    ## constructor for a derived type defined with just its fields
    ## (e.g. `define :dog is :animal [breed]`): it takes the parent's
    ## parameters first - with their types - doing what the parent's
    ## constructor does, and then its own fields
    ## (just like a C struct extending another one)
    if (let own = generatedConstructor(params); own.isNil or parentConstructor.isNil):
        return own

    # the parent's parameters - & types - as they were defined
    # (we find the types in the checks generated for them)
    var types = initTable[string,ValueArray]()
    let body {.cursor.} = parentConstructor.mmain.a
    let ensureW = newWord("ensure")
    var i = 0
    while i + 1 < body.len and body[i] == ensureW and body[i+1].kind == Block and not body[i+1].data.isNil:
        let info {.cursor.} = body[i+1].data.a
        types[info[1].a[info[2].i].s] = info[3..^1]
        i += 2

    # the parent's constructor code goes right in
    # (or, if it calls its own parent, it's called as `super`)
    let callsSuper = mentionsSuper(parentConstructor.mmain)
    let constructorBody =
        if callsSuper: newBlock(@[newWord(SuperRef)])
        else: newBlock(body[i..^1])

    var allParams: ValueArray
    for p in parentConstructor.mparams:
        if p != ThisRef:
            allParams.add(newWord(p))
            allParams.add(types.getOrDefault(p, @[]))
            if callsSuper: constructorBody.a.add(newWord(p))

    # & then its own fields
    # (except for the ones the parent already has)
    var j = 0
    while j < params.len:
        let isNew = params[j].s notin parentConstructor.mparams
        if isNew:
            allParams.add(params[j])
            constructorBody.a.add(@[
                newPathLabel(@[newWord(ThisRef), newWord(params[j].s)]),
                newWord(params[j].s)
            ])
        j += 1
        while j < params.len and (params[j].kind == Type or isTypeSpec(params[j])):
            if isNew: allParams.add(params[j])
            j += 1

    newMethodFromDefinition(allParams, constructorBody)

func generatedCompare*(key: Value): Value {.inline.} =
    let compareBody = newBlock(@[
        newWord("if"), newPath(@[newWord(ThisRef), key]), newSymbol(greaterthan), newPath(@[newWord("that"), key]), newBlock(@[newWord("return"),newInteger(1)]),
        newWord("if"), newPath(@[newWord(ThisRef), key]), newSymbol(equal), newPath(@[newWord("that"), key]), newBlock(@[newWord("return"),newInteger(0)]),
        newWord("return"), newWord("neg"), newInteger(1)
    ])

    return newMethodFromDefinition(@[newWord("that")], compareBody)

proc getFieldTable*(defs: ValueDict): ValueDict {.inline.} =
    result = newOrderedTable[string,Value]()

    if (let constructorMethod = defs.getOrDefault($ConstructorM, nil); not constructorMethod.isNil and constructorMethod.kind == Method):
        for p in constructorMethod.mparams:
            if p != "this":
                result[p] = newType(Any)

        let ensureW = newWord("ensure")
        var i = 0
        while i < constructorMethod.mmain.a.len - 1:
            if (let ensureBlock = constructorMethod.mmain.a[i+1]; constructorMethod.mmain.a[i] == ensureW and ensureBlock.kind == Block):
                let lastElement = ensureBlock.a[^1]
                if lastElement.kind == Word:
                    if ensureBlock.a[^2].kind == Type or isTypeSpec(ensureBlock.a[^2]):
                        result[lastElement.s] = ensureBlock.a[^2]
                elif lastElement.kind == Block:
                    let sublastElement = lastElement.a[^1]
                    if sublastElement.kind == Word and lastElement.a[^2].kind == Type:
                        result[sublastElement.s] = newBlock(lastElement.a.filter((x) => x.kind == Type))
                i += 2
            else:
                i += 1

proc markAsScopedCode*(blk: Value) =
    ## Mark given block - and the ones in it - as scoped code:
    ## it won't see the variables of whoever calls it
    ## (nor will the code in its strings: e.g. `~"|x|"`, `do "x"`)
    if blk.isNil or blk.kind notin {Block, Inline}: return
    blk.scoped = true
    blk.cachedTrans = nil
    for item in blk.a:
        if item.kind in {Block, Inline}:
            markAsScopedCode(item)
        elif item.kind == String:
            item.scoped = true

iterator codeIn(blk: Value): Value =
    ## Everything in given block - and the ones in it
    var pending = @[blk]
    while pending.len > 0:
        let current = pending.pop()
        for item in (if current.kind in {Block, Inline}: current.a else: current.p):
            if item.kind in {Block, Inline, Path, PathLabel, PathLiteral}:
                pending.add(item)
            else:
                yield item

proc moduleTypeScope*(blk: Value, current: uint32): uint32 =
    ## The scope for the types of the module with given body:
    ## whatever it defines - or imports - is just for itself
    if blk.typeScope != 0: return blk.typeScope

    var hasTypes = false
    var types: ValueArray
    for item in codeIn(blk):
        if item.kind == Word and item.s in ["define", "import"]:
            hasTypes = true
        elif item.kind == Type and item.tpKind == UserType:
            types.add(item)

    let parent = (if types.len > 0: types[0].tscope else: current)
    if not hasTypes: return parent

    result = newTypeScope(parent)
    blk.typeScope = result
    for tp in types:
        if tp.tscope == parent: tp.tscope = result

proc scopeMethods*(definitions: ValueDict) =
    ## The methods of a module - or a custom type - are scoped code
    for v in definitions.values:
        if v.kind == Method:
            markAsScopedCode(v.mmain)

proc injectThis*(fun: Value) {.inline.} =
    if fun.mparams.len < 1 or fun.mparams[0] != ThisRef:
        fun.mparams.insert(ThisRef)
        fun.marity += 1

proc uninjectingThis*(fun: Value): Value {.inline.} =
    result = copyValue(fun)
    if result.mparams.len >= 1 and result.mparams[0] == ThisRef:
        result.mparams.delete(0..0)
        result.marity -= 1

proc injectingSuper*(fun: Value, super: Value): Value {.inline.} =
    result = copyValue(fun)
    # (with a body of its own: another method, with the
    # very same one, may be sharing it)
    result.mmain = newBlock(fun.mmain.a)

    let injection = @[
        newLabel(SuperRef), newWord("function"), newBlock(super.mparams.map((w)=>newWord(w))), super.mmain
    ]

    result.mmain.a.insert(injection)

proc findMagic(pr: Prototype) =
    ## the magic methods of given type: we only have to look once
    for k,v in pr.content:
        if v.kind == Method and not v.mdistinct:
            processMagic(pr.magic, k, v)
    discard pr.magic.pop(ConstructorM, pr.constructor)
    pr.hasMagic = true

proc setPlainFields(obj: Value, args: ValueArray): bool =
    ## for a type with nothing but fields: set them right away - if
    ## they're all fine (otherwise, its constructor has more to say)
    let fields {.cursor.} = obj.proto.plain
    if fields.len == 0 or fields.len != args.len: return false
    for i in 0..fields.high:
        if fields[i].types.len > 0 and not fields[i].types.anyIt(isOfType(it, args[i], maybeEmpty = true)):
            return false
    for i in 0..fields.high:
        obj.o[fields[i].name] = (if args[i].readonly: copyValue(args[i]) else: args[i])
    true

proc generateNewObject*(pr: Prototype, values: ValueArray | ValueDict): Value =
    # create basic object
    if not pr.hasMagic: findMagic(pr)
    result = newObject(pr)

    # migrate all content
    # (methods are never changed: no need for one's own)
    for k,v in pr.content:
        result.o[k] = (if v.kind == Method: v else: copyValue(v))

    # verify arguments
    checkArguments(pr, values)

    # and process them accordingly
    var args: ValueArray = @[]
    if not fetchConstructorArguments(pr, values, args):
        when values is ValueDict:
            # if there is no constructor defined
            # and we try to initialize the object with a dictionary,
            # let's just copy the values
            for k,v in values:
                result.o[k] = v
    
    # perform initialization 
    # using the available constructor
    if not pr.constructor.isNil and not setPlainFields(result, args):
        args.insert(result)
        pr.constructor(args)

    # embed magic methods as well
    # (only now: its constructor sets its fields, as they are)
    result.magic = pr.magic

proc methodAsFunction*(meth: Value, obj: Value): Value =
    ## Given method of `obj`, as a function: calling it is the very
    ## same as calling the method (with `this` set to `obj`)
    var args =
        if not meth.info.isNil and meth.info.args.len > 0: meth.info.args
        else: {"": {Nothing}}.toOrderedTable
    # (its options too: e.g. for the warnings about
    # attributes that aren't among them)
    var attrs =
        if not meth.info.isNil: meth.info.attrs
        else: initOrderedTable[string,(ValueSpec,string)]()
    newBuiltin(
        "", "", 0, meth.marity - 1, args,
        attrs,
        {Any}, "", opNop,
        proc () =
            push(obj)
            execMethod(meth)
    )

proc methodsAsFunctions*(obj: Value, all: bool): ValueDict =
    ## The (public - or `all`) methods of given object, as
    ## functions that can be called by their name alone
    result = newOrderedTable[string,Value]()
    for k,v in obj.o.pairs:
        if v.kind == Method and (all or v.mpublic):
            let fun = methodAsFunction(v, obj)
            # its documentation comes along too
            if not v.info.isNil:
                fun.info.descr = v.info.descr
                fun.info.attrs = v.info.attrs
                if v.info.returns.len > 0:
                    fun.info.returns = v.info.returns
                when not defined(WEB):
                    fun.info.example = v.info.example
            result[k] = fun

proc objectItems*(obj: Value): ValueArray =
    ## The items of an object: whatever its `block` magic
    ## method gives back, if it has one - otherwise, its fields
    if obj.magic.fetch(ToBlockM):
        mgk(@[obj])
        let res = stack.pop()
        if res.kind notin {Block,Inline}:
            Error_CannotConvert(dumped(obj), "block", "The object's `block` magic method has to return a :block")
        return res.a
    obj.o.flattenedObject()
