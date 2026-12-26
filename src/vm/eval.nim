#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/eval.nim
#=======================================================

## This module contains the evaluator for the VM.
## 
## The evaluator:
## - takes a Block of values coming from the parser
## - passes to the AST generator
## - interpretes the AST and returns a Translation object
## 
## The main entry point is ``doEval``.

#=======================================
# Libraries
#=======================================

import hashes, tables

import vm/[ast, bytecode, errors, globals, values/value]
import vm/values/custom/[vbinary, vlogical]

#=======================================
# Constants
#=======================================

const
    # how many translations we keep around, at most:
    # blocks made while running (e.g. `print @[x y]`, in a loop) may
    # well be different every single time - and they'd just pile up
    MaxStoredTranslations = 4096

#=======================================
# Variables
#=======================================

var
    StoredTranslations : Table[Hash, Translation]
    InlinedCanStore    : bool

#=======================================
# Helpers
#=======================================

func indexOfValue(a: ValueArray, item: Value): int {.inline.}=
    result = 0
    for i in items(a):
        if (item.kind notin {Block, Inline} or item.ln == i.ln) and consideredEqual(item, i): return
        inc(result)
    result = -1

template addByte(instructions: var VBinary, b: untyped): untyped = 
    when b is OpCode:
        instructions.add(byte(b))
    else:
        instructions.add(b)

template addOpWithNumber(instructions: var VBinary, oper: OpCode, num: untyped, hasShortcut = true): untyped =
    if num > 255:
        instructions.addByte([
            byte(oper)+1,
            byte(num shr 8),
            byte(num)
        ])
    else:
        when hasShortcut:
            if num <= 13:
                instructions.addByte((byte(oper)-0x0E) + byte(num))
            else:
                instructions.addByte([
                    byte(oper),
                    byte(num)
                ])
        else:
            instructions.addByte([
                byte(oper),
                byte(num)
            ])

template addReplaceOpWithIndex(instructions: var VBinary, oper: OpCode, num: untyped): untyped =
    if num > 255:
        instructions[^1] = byte(oper)+1
        instructions.addByte([
            byte(num shr 8),
            byte(num)
        ])
    else:
        instructions[^1] = byte(oper)
        instructions.addByte(byte(num))

proc addConst(consts: var ValueArray, instructions: var VBinary, v: Value, op: OpCode, hasShortcut: static bool=true) {.inline.} =
    var indx = consts.indexOfValue(v)
    if indx == -1:
        let newv = v
        # objects (& dictionaries) are never literals: when one
        # ends up here (e.g. `this` for a method call, or a value
        # from an evaluated `@[...]`), it's the value itself
        # - so, marking it would make it be copied on assignment
        if newv.kind notin {Object, Dictionary, Store}:
            newv.readonly = true
        consts.add(newv)
        indx = consts.len-1

    instructions.addOpWithNumber(op, indx, hasShortcut)

proc addConstAndGetIndex(consts: var ValueArray, instructions: var VBinary, v: Value, op: OpCode, hasShortcut: static bool=true): int {.inline.} =
    result = consts.indexOfValue(v)
    if result == -1:
        let newv = v
        # (objects & dictionaries: see above)
        if newv.kind notin {Object, Dictionary, Store}:
            newv.readonly = true
        consts.add(newv)
        result = consts.len-1

    instructions.addOpWithNumber(op, result, hasShortcut)

proc addVariableLoad(consts: var ValueArray, instructions: var VBinary, nd: Node, v: Value, previousStore: int, previousStorePos: int) {.inline.} =
    var indx = consts.indexOfValue(v)
    if indx == -1:
        let newv = v
        newv.readonly = true
        consts.add(newv)
        indx = consts.len-1

    if indx == previousStore and nd.parent.kind != VariableStore:

        if indx <= 13:
            instructions[previousStorePos-1] = (byte(opStorl)-0x0E) + byte(indx)
        elif indx <= 255:
            instructions[previousStorePos-2] = byte(opStorl)
        else:
            instructions[previousStorePos-3] = byte(opStorlX)
    elif unlikely(ScopedCode):
        instructions.addOpWithNumber(opLoadS, indx, hasShortcut=false)
    else:
        instructions.addOpWithNumber(opLoad, indx, hasShortcut=true)

proc getOperand*(node: Node, inverted: static bool=false): (OpCode, bool) =
    if node.kind notin CallNode:
        when inverted: (opJmpIfNot, false)   else: (opJmpIf, false)
    else:
        case node.op:
            of opEq: 
                when inverted: (opJmpIfNe, true)    else: (opJmpIfEq, true) 
            of opNe: 
                when inverted: (opJmpIfEq, true)    else: (opJmpIfNe, true) 
            of opLt: 
                when inverted: (opJmpIfGe, true)    else: (opJmpIfLt, true) 
            of opLe: 
                when inverted: (opJmpIfGt, true)    else: (opJmpIfLe, true) 
            of opGt: 
                when inverted: (opJmpIfLe, true)    else: (opJmpIfGt, true) 
            of opGe: 
                when inverted: (opJmpIfLt, true)    else: (opJmpIfGe, true) 
            of opNot: 
                when inverted: (opJmpIf, true)      else: (opJmpIfNot, true) 
            else: 
                when inverted: (opJmpIfNot, false)  else: (opJmpIf, false)

# TODO(VM/eval) better `while` optimization?
#  what if the user has actually re-defined `continue` or `break`?
#  labels: vm, evaluator, enhancement
func doesNotContainBranching(blok: Value): bool  =
    for subvalue in blok.a:
        if subvalue.kind == Word and subvalue.s in ["continue", "break"]:
            return false
        elif subvalue.kind == Block:
            if not doesNotContainBranching(subvalue):
                return false
    return true

func doesNotContainBranching(node: Node): bool  =
    for subnode in node.children:
        if subnode.kind == BuiltinCall and subnode.op in {opContinue, opBreak}:
            return false
        elif subnode.kind == ConstantValue and subnode.value.kind == Block:
            if not doesNotContainBranching(subnode.value):
                return false
        else:
            if not doesNotContainBranching(subnode):
                return false
    return true

func surelyGivesValue(node: Node): bool {.inline.} =
    # (an assignment, for example, doesn't - and a function call may not)
    node.kind in {ConstantValue, VariableLoad} or 
    (node.kind == BuiltinCall and node.op in {opEq, opNe, opLt, opLe, opGt, opGe, opNot, opAnd, opOr})

#------------------------
# Optimization
#------------------------

# TODO(VM/eval) optimize conditionals combined with `and?`
#  Not sure what the benefit-to-effort ratio of this proposal would be, 
#  but we could definitely optimize this type of scenario.
# 
#  For example, right now, `if? x = 2 -> print "X is 2" else -> "X is not 2"`
#  would lead to pseudo-bytecode looking like this:
#  ```
#  push 2
#  load x
#  jump_if_not_equal_to else
#  push "X is 2"
#  print
#  else: 
#   push "X is not 2"
#   print
#  ```
#
#  Now, what if there is lazy `and?` involved?
#  E.g. `if? and? [x = 2][y = 3] -> print "YES" -> print "NO"`
#
#  Right now, it produces something like:
#  ```
#  push [y=3]
#  push [x=2]
#  and
#  jump_if_not
#  push "YES"
#  print
#  else:
#   push "NO"
#   print
#  ```
#
#  This could/should produce bytecode like this:
#  ```
#  push 2
#  load x
#  jump_if_not_equal_to else
#  push 3
#  load y
#  jump_if_not_equal_to else
#  push "YES"
#  print
#  else: 
#   push "NO"
#   print
#  ```
#
#  The produced/suggested bytecode is longer but it should be faster,
#  given that there'll be no implicit function calls; but just linear,
#  more cache-friendly code to just jump through.
#
#  labels: vm, evaluator, enhancement, open discussion

template optimizeConditional(
    consts: var ValueArray, 
    it: var VBinary, 
    special: untyped, 
    withLoop=false,
    isSwitch=false,
    withInversion=false
): untyped =
    # let's keep some references
    # to the children
    let left {.cursor.} = special.children[0]
    let right {.cursor.} = special.children[1]

    # can we optimize?
    var canWeOptimize = false

    when not isSwitch:
        when withLoop:
            canWeOptimize = right.kind == ConstantValue and right.value.kind == Block and 
                            left.kind == ConstantValue and left.value.kind == Block
        else:
            canWeOptimize = right.kind == ConstantValue and right.value.kind == Block

    if canWeOptimize:
        let (rightNode, rightCanStore) = generateAst(right.value, reuseArities=true)

        when withLoop:
            var leftIt: VBinary
            let (leftNode, leftCanStore) = generateAst(left.value, reuseArities=true)

        let stillProceed =
            when withLoop:
                leftNode.children.len > 0 and leftNode.children[^1].surelyGivesValue() and doesNotContainBranching(rightNode)
            else:
                true

        if stillProceed:
            InlinedCanStore = InlinedCanStore and rightCanStore
            when withLoop:
                InlinedCanStore = InlinedCanStore and leftCanStore

            when withLoop:
                # separately ast+evaluate right child block     
                evaluateBlock(leftNode, consts, leftIt, omitNewlines=omitNewlines)
                it.add(leftIt)
            else:
                # inline-evaluate left child
                evaluateBlock(Node(kind:RootNode, children: @[left]), consts, it, omitNewlines=omitNewlines)

            # separately ast+evaluate right child block     
            var rightIt: VBinary
            evaluateBlock(rightNode, consts, rightIt, omitNewlines=omitNewlines)

            # get operand & added to the instructions
            let (newOp, replaceOp) = 
                when withLoop:
                    getOperand(leftNode.children[0], inverted=withInversion)
                else:
                    getOperand(left, inverted=withInversion)

            # get jump distance
            var jumpDistance =
                when isSwitch: 
                    0
                elif withLoop:
                    if (leftIt.len + rightIt.len) > 255:
                        rightIt.len + 3
                    else:
                        rightIt.len + 2
                else:
                    rightIt.len

            # add operand to our instructions
            if replaceOp:
                it.addReplaceOpWithIndex(newOp, jumpDistance)
                jumpDistance -= 1
            else:
                it.addOpWithNumber(newOp, jumpDistance, hasShortcut=false)

            # add the evaluated right block            
            it.add(rightIt)

            # finally add some potential else block
            # preceded by an appropriate jump around it
            when withLoop and not isSwitch:
                let upDistance = leftIt.len + jumpDistance
                it.addOpWithNumber(opGoup, upDistance, hasShortcut=false)

            # processing finished
            alreadyProcessed = true

#=======================================
# Methods
#=======================================

proc evaluateBlock*(blok: Node, consts: var ValueArray, it: var VBinary, isDictionary=false, omitNewlines: bool = false) =
    let nLen = blok.children.len
    var i = 0

    var lastOpStore = -1
    var lastOpStorePos = -1

    #------------------------
    # Shortcuts
    #------------------------

    template addConst(v: Value, op: OpCode, hasShortcut: static bool=true): untyped =
        lastOpStore = -1
        addConst(consts, it, v, op, hasShortcut)

    template addConstAndGetIndex(v: Value, op: OpCode, hasShortcut: static bool=true): untyped =
        addConstAndGetIndex(consts, it, v, op, hasShortcut)

    template addVariableLoad(nd: Node): untyped =
        addVariableLoad(consts, it, nd, nd.value, lastOpStore, lastOpStorePos)
        lastOpStore = -1

    template addSingleCommand(op: untyped): untyped =
        lastOpStore = -1
        it.addByte(op)

    template addAttributesCleanup(call: Node): untyped =
        # whatever attributes were given to a call, and it didn't use
        # (or a function it called), shouldn't end up in the next one;
        # so, they go: the function's name first - in case we have
        # to say something about them - and then, these attributes
        # (only these: others, already set, may be for another call)
        var given: ValueArray
        var names, twice: seq[string]
        for child in call.children:
            if child.kind == AttributeNode:
                if child.value.s in names: twice.add(child.value.s)
                names.add(child.value.s)
                given.add(newString(child.value.s))
        if given.len > 0:
            # (a path call, e.g. `this\p.title: ...`, has no name to give)
            let name = if (not call.value.isNil) and call.value.kind in {Word, Literal, Label, String}: call.value.s
                       else: ""
            for attr in twice:
                warnAt(call.line): Warning_DuplicateAttribute(name, attr)
            given.insert(newString(name), 0)
            addConst(newBlock(given), opClearA, hasShortcut=false)

    template warnAt(line: uint32, action: untyped): untyped =
        # (we're compiling, not running: so, the line is
        # the node's own - not whatever is running now)
        let runningLine = CurrentLine
        CurrentLine = int(line)
        action
        CurrentLine = runningLine

    func lastLine(node: Node): uint32 =
        result = node.line
        for child in node.children:
            result = max(result, child.lastLine())

    proc isTrailing(i: int): bool =
        # an attribute after a call's last argument (e.g. `print x .lines`)
        # belongs to no call: if there's nothing else after it on the same
        # line, it'd just end up in the next one (on another line)
        let attr = blok.children[i]
        attr.kind == AttributeNode and attr.children.len == 1 and
            attr.children[0].kind == ConstantValue and
            i > 0 and blok.children[i-1].lastLine() == attr.line and
            (i+1 == nLen or blok.children[i+1].line != attr.line)

    var lastMarker: uint32 = 0

    # Right before an instruction that may fail. Arguments are generated
    # right-to-left, so this has to follow the generated code, not the source
    template addEol(nd: Node): untyped =
        if likely(not omitNewlines) and nd.line != 0 and nd.line != lastMarker:
            lastMarker = nd.line
            if lastMarker > 65535:
                it.addByte([byte(opEolY), byte(lastMarker shr 24), byte(lastMarker shr 16), byte(lastMarker shr 8), byte(lastMarker)])
            else:
                it.addOpWithNumber(opEol, lastMarker, hasShortcut=false)

    #------------------------
    # MainLoop
    #------------------------

    while i < nLen:
        let item = blok.children[i]

        var alreadyProcessed = false

        if item.kind == AttributeNode and isTrailing(i):
            warnAt(item.line): Warning_TrailingAttribute(item.value.s)
            alreadyProcessed = true
        elif item.kind == SpecialCall:
            lastOpStore = -1
            case item.op:
                of opIf:        
                    optimizeConditional(consts, it, item, withInversion=true)
                of opUnless:    
                    optimizeConditional(consts, it, item)
                of opSwitch:    
                    optimizeConditional(consts, it, item, isSwitch=true, withInversion=true)
                of opWhile:     
                    optimizeConditional(consts, it, item, withLoop=true, withInversion=true)
                else:
                    discard # won't reach here

        if alreadyProcessed:
            lastMarker = 0
        else:

            for instruction in traverse(item):

                case instruction.kind:
                    of RootNode:
                        discard
                    of ConstantValue:
                        var alreadyPut = false
                        let iv {.cursor.} = instruction.value
                        case instruction.value.kind:
                            of Null:
                                addSingleCommand(opConstN)
                                alreadyPut = true
                            of Logical:
                                if iv.b == True:
                                    addSingleCommand(opConstBT)
                                    alreadyPut = true
                                elif iv.b == False:
                                    addSingleCommand(opConstBF)
                                    alreadyPut = true
                            of Integer:
                                if likely(iv.iKind==NormalInteger) and iv.i >= -1 and iv.i <= 15: 
                                    addSingleCommand(byte(opConstI0) + byte(iv.i))
                                    alreadyPut = true
                            of Floating:
                                case iv.f:
                                    of -1.0:
                                        addSingleCommand(opConstF1M)
                                        alreadyPut = true
                                    of 0.0:
                                        addSingleCommand(opConstF0)
                                        alreadyPut = true
                                    of 1.0:
                                        addSingleCommand(opConstF1)
                                        alreadyPut = true
                                    of 2.0:
                                        addSingleCommand(opConstF2)
                                        alreadyPut = true
                                    else:
                                        discard
                            of String:
                                if iv.s == "":
                                    addSingleCommand(opConstS)
                                    alreadyPut = true
                            of Block:
                                if iv.a.len == 0:
                                    addSingleCommand(opConstA)
                                    alreadyPut = true
                            # (no shortcut for empty Dictionaries: they're
                            # never literals, but actual values - that may be
                            # changed in-place; so we have to push the very
                            # value, not a shared constant)
                            else:
                                discard

                        if not alreadyPut:
                            addConst(instruction.value, opPush)
                    of VariableLoad:
                        addEol(instruction)
                        addVariableLoad(instruction)
                    of AttributeNode:
                        addConst(instruction.value, opAttr)
                    of VariableStore:
                        if unlikely(isDictionary):
                            addConst(instruction.value, opDStore, hasShortcut=false)
                        else:
                            lastOpStore = addConstAndGetIndex(instruction.value, opStore)
                            lastOpStorePos = it.len
                    of OtherCall:
                        addEol(instruction)
                        if unlikely(ScopedCode):
                            addConst(instruction.value, opCallS, hasShortcut=false)
                        else:
                            addConst(instruction.value, opCall)
                        addAttributesCleanup(instruction)
                    of BuiltinCall:
                        addEol(instruction)
                        addSingleCommand(instruction.op)
                        addAttributesCleanup(instruction)
                    of SpecialCall:
                        addEol(instruction)
                        # TODO(VM/eval) nested `switch` calls are not being optimized
                        #  labels: vm, evaluator, performance, enhancement
                        addSingleCommand(instruction.op)
                        addAttributesCleanup(instruction)
                    # of MethodCall:
                    #     addSingleCommand(opInvoke)
                        #addConst(instruction.value, opMeth)

        i += 1

func holdsReferenceValues(v: Value, depth = 0): bool =
    ## Check whether given block contains values - not code -
    ## that may be changed in-place, or even reference themselves:
    ## e.g. a Dictionary or an Object, coming from an evaluated `@[...]`
    ##
    ## Such a block can be neither (safely) hashed, nor share its
    ## translation with another one that just looks the same
    if depth > 1000: return true     # most likely, a block containing itself

    for item in v.a:
        case item.kind:
            of Dictionary, Object, Store:
                return true
            of Block, Inline:
                if holdsReferenceValues(item, depth+1):
                    return true
            else:
                discard
    return false

#=======================================
# Main
#=======================================

proc doEvalAndCheckSafety*(root: Value, isDictionary=false, isFunctionBlock=false, omitNewlines=false, useStored: static bool = true, params: seq[string] = @[]): (Translation, bool) {.inline.} = 
    ## Take a parsed Block of values and return its Translation - 
    ## that is: the constants found + the list of bytecode instructions
    
    var vhash {.used.}: Hash = -1
    
    when useStored:
        # Read-only blocks (i.e. compiled constants) are copied on assignment
        # and when passed to functions, while direct writes (`set`, paths)
        # reset the cache: so, their translation can live on the value itself,
        # and we can skip deep-hashing them on every execution
        let cacheable = root.readonly and not root.dynamic and root.kind in {Block, Inline} and
                        not isDictionary and not isFunctionBlock and not omitNewlines
        if cacheable and not root.cachedTrans.isNil and root.cachedTrans.isUpToDate():
            return (root.cachedTrans, true)

        if not root.dynamic and not (root.kind in {Block, Inline} and holdsReferenceValues(root)):
            HashingCode = true
            try:     vhash = hash(root)
            finally: HashingCode = false
            if root.kind in {Block, Inline}:
                for tok in root.a:
                    vhash = vhash !& int(tok.ln)
                # same body, different params => different translation
                for param in params:
                    vhash = vhash !& hash(param)
                # scoped code => different translation
                if root.scoped:
                    vhash = vhash !& 1
                vhash = !$vhash
            if (let storedTranslation = StoredTranslations.getOrDefault(vhash, nil); not storedTranslation.isNil and storedTranslation.isUpToDate()):
                if cacheable: root.cachedTrans = storedTranslation
                return (storedTranslation, true)

    var consts: ValueArray
    var it: VBinary

    let wasScoped = ScopedCode
    ScopedCode = root.scoped
    var trackedPaths = move TrackedPaths
    let wasTracking = TrackPaths
    TrackPaths = useStored
    var canStore {.used.}: bool
    try:
        var astNode: Node
        (astNode, canStore) = generateAst(root, asDictionary=isDictionary, asFunction=isFunctionBlock, params=params)
        InlinedCanStore = true
        evaluateBlock(astNode, consts, it, isDictionary=isDictionary, omitNewlines=omitNewlines)
    finally:
        ScopedCode = wasScoped
        TrackPaths = wasTracking
        swap(trackedPaths, TrackedPaths)
    canStore = canStore and InlinedCanStore
    it.add(byte(opEnd))

    var res = Translation(constants: consts, instructions: it, trackedPaths: move trackedPaths)

    #dump(newBytecode(result))
    when useStored:
        if canStore and (vhash != -1):
            if unlikely(StoredTranslations.len >= MaxStoredTranslations):
                StoredTranslations.clear()
            StoredTranslations[vhash] = res
            if cacheable: root.cachedTrans = res
        return (res, canStore)
    else:
        return (res, false)

proc doEval*(root: Value, isDictionary=false, isFunctionBlock=false, omitNewlines=false, useStored: static bool = true): Translation {.inline.} =
    return doEvalAndCheckSafety(root, isDictionary, isFunctionBlock, omitNewlines, useStored)[0]

template evalOrGet*(item: Value, isFunction=false): untyped =
    if item.kind==Bytecode: item.trans
    else: doEval(item, isFunctionBlock=isFunction)