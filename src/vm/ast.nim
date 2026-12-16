#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/ast.nim
#=======================================================

## This module contains the AST implementation for the VM.
## 
## In a few words, it:
## - takes a Block of values coming from the parser
## - transforms it into an AST tree with semantics
##   ready for the evaluator
## 
## The main entry point is ``generateAst``.

# TODO(VM/ast) show warning in case `else` is preceded by `if` - and not `if?`
#  labels: vm, ast, enhancement, error handling

# TODO(VM/ast) make it so that pipes work inside arrow blocks
#  something like this could/should be working:
#  ```red
#  f: function [x]-> 2..x | select => even?
#  ```
#  labels: vm, ast, enhancement

# TODO(VM/ast) Are inline function declarations properly handled?
#  see also: https://github.com/arturo-lang/arturo/blob/9fa7828494bb84a986ecf5fe1d31c8270ff115b8/tests/unittests/lib.comparison.art#L4089
#  labels: vm, ast, enhancement, unit-test

#=======================================
# Libraries
#=======================================

import sequtils, strutils
import tables, unicode, std/with

import vm/[globals, values/value, values/comparison, values/operators, values/types]
import vm/values/printable
import vm/values/custom/[vbinary, vcolor, vlogical, vquantity, vsymbol, vversion]

import vm/bytecode
#=======================================
# Types
#=======================================

type
    # abstract syntax tree definition
    NodeKind* = enum
        RootNode            # Root node of the AST

        # TerminalNode
        ConstantValue       # Terminal node of the AST containing a value
        VariableLoad        # Load a variable

        # CallNode
        AttributeNode       # Either an Attribute or an AttributeLabel
        VariableStore       # Store a variable

        OtherCall           # Call to a function that is not a builtin
        BuiltinCall         # Call to a builtin function
        SpecialCall         # Call to a special function

    NodeArray* = seq[Node]

    Node* = ref object
        line*: uint32
        case kind*: NodeKind:
            of RootNode, ConstantValue, VariableLoad:
                discard
            else:
                op*: OpCode
                arity*: int8
                params*: int8
                
        value*: Value
        parent*: Node
        children*: NodeArray

    NodeObj = typeof(Node()[])

var
    NodeLine {.global.}: uint32 = 0

func currentNodeLine(): uint32 {.inline.} =
    {.cast(noSideEffect).}:
        result = NodeLine

#=======================================
# Compile-Time Warnings
#=======================================

when sizeof(NodeObj) > 40:
    {.warning: "Node's inner object is large which will impact performance".}
    {.hints: on.}
    {.hint: "Node's inner type is currently " & $sizeof(NodeObj) & ".".}
    {.hints: off.}

#=======================================
# Variables
#=======================================
        
var
    TmpArities : Table[string,int8]
    ArrowBlock : seq[ValueArray]

    PipeParent : Node
    CanStore   : bool

    # paths compiled as plain lookups, as what they led to
    # was not a function or a method - at that moment
    TrackedPaths* : seq[TrackedPath]
    TrackPaths* : bool     # (no need to, if the code won't be used again)

    # the params of the function whose body we're processing:
    # whatever they hold, they're not to be bound to a fixed builtin
    # opcode, since the very same compiled body is used for every call
    FunctionParams : seq[string]

template newCodeBlock(items: ValueArray): Value =
    ## A block made out of the code being compiled
    ## (scoped code's blocks are scoped code too)
    let codeBlock = newBlock(items)
    if unlikely(ScopedCode): codeBlock.scoped = true
    codeBlock

template newCodeInline(items: ValueArray): Value =
    let codeInline = newInline(items)
    if unlikely(ScopedCode): codeInline.scoped = true
    codeInline

proc getArity(s: string): int8 {.inline.} =
    ## get the arity of given symbol, or -1 if it's not a function:
    ## first check what the code being compiled has (re)defined,
    ## and then the actual symbol table
    if TmpArities.len > 0:
        let overlaid = TmpArities.getOrDefault(s, -2)
        if overlaid != -2: return overlaid
    var v = Syms.getOrDefault(s, nil)
    if unlikely(ScopedCode): v = unshadowed(symId(s), v)
    result = if not v.isNil and v.kind == Function: v.arity else: -1

#=======================================
# Constants
#=======================================

const
    TerminalNode*   : set[NodeKind] = {ConstantValue, VariableLoad}
    CallNode*       : set[NodeKind] = {AttributeNode..SpecialCall}

#=======================================
# Forward declarations
#=======================================

proc dumpNode*(node: Node, level = 0, single: static bool=false): string 

#=======================================
# Helpers
#=======================================

#------------------------
# Tree manipulation
#------------------------

func setOnlyChild(node: Node, child: Node)  =
    child.parent = node
    node.children.setLen(1)
    node.children[0] = child

func addChild*(node: Node, child: Node)  =
    child.parent = node
    node.children.add(child)
    if node.kind in CallNode and child.kind != AttributeNode:
        node.params += 1

func addChildToFront*(node: Node, child: Node): int  =
    result = 0
    while node.children[result].kind==AttributeNode:
        result += 1

    child.parent = node
    node.children.insert(child, result)
    if node.kind in CallNode and child.kind != AttributeNode:
        node.params += 1

func addChildren*(node: Node, children: openArray[Node])  =
    for child in children:
        node.addChild(child)

# NOT USED

# func deleteNode(node: Node) =
#     if not node.parent.isNil:
#         node.parent.children.delete(node.parent.children.find(node))
#         node.parent = nil

proc isFoldable(v: Value): bool {.inline.} =
    # a folded constant has to be something that could
    # also be written as a literal (e.g. so that it can be
    # stored in a bytecode file): negative numbers & 
    # non-finite floats cannot - except for -1, which
    # has its own opcode anyway (and never becomes a constant)
    if v.kind == Floating: (v.f >= 0.0 and v.f != Inf) or v.f == -1.0
    else: not (v < I0) or (v.iKind == NormalInteger and v.i == -1)

proc replaceNode(node: Node, newNode: Node) =
    newNode.line = node.line
    newNode.parent = node.parent
    node.parent.children[node.parent.children.find(node)] = newNode

# NOT USED

# proc addSibling(node: Node, newNode: Node) =
#     newNode.parent = node.parent
#     node.parent.children.insert(newNode, node.parent.children.find(node)+1)

proc isLastChild(node: Node): bool =
    return node.parent.children[^1] == node

#------------------------
# Iterators
#------------------------

iterator traverse*(node: Node): Node =
    # reverse post-order traversal (RLN)
    var preStack = @[node]
    var postStack: seq[Node]

    while preStack.len > 0:
        var subnode = preStack.pop() 
        postStack.add(subnode)
        var j = subnode.children.len-1
        while j >= 0:
            preStack.add(subnode.children[j])
            j -= 1

    while postStack.len > 0:
        var subnode = postStack.pop()
        yield subnode

#------------------------
# Misc
#------------------------

template isSymbol(val: Value, sym: VSymbol): bool =
    val.kind == Symbol and val.m == sym

#=======================================
# Constructors
#=======================================

template newRootNode(): Node =
    Node(
        kind: RootNode
    )

template newTerminalNode(kn: NodeKind, va: Value): Node =
    Node(
        line: currentNodeLine(),
        kind: kn,
        value: va
    )

template newConstant(v: Value): Node =
    newTerminalNode(ConstantValue, v)

template newVariable(v: Value): Node =
    newTerminalNode(VariableLoad, v)

template newCallNode(kn: NodeKind, ar: int8, va: Value, oper: OpCode = opNop): Node =
    Node(
        line: currentNodeLine(),
        kind: kn,
        arity: ar,
        op: oper,
        value: va
    )

func copyNode(node: Node): Node =
    result = Node(kind: node.kind, line: node.line)
    case node.kind:
        of ConstantValue, VariableLoad:
            result.value = node.value
        else:
            result.op = node.op
            result.arity = node.arity
            result.params = node.params
            result.value = node.value
            result.addChildren(node.children)        

#=======================================
# Methods
#=======================================

proc processBlock*(
    root: Node, 
    blok: Value, 
    start = 0, 
    asDictionary: bool = false, 
    asFunction: bool = false, 
    processingArrow: static bool = false
): int =
    var i: int = start
    var nLen: int = blok.a.len

    var current = root

    when processingArrow:
        ArrowBlock.add(@[])

    proc addCall(target: var Node, name: string, arity: int8 = -1, fun: Value = nil)

    #------------------------
    # Optimization
    #------------------------

    proc optimizeAdd(target: var Node)  =
        var left = target.children[0]
        var right = target.children[1]

        if left.kind == ConstantValue and left.value.kind in {Integer, Floating}:
            # Constant folding
            if right.kind == ConstantValue and right.value.kind in {Integer, Floating}:
                let folded = left.value + right.value
                if folded.isFoldable:
                    target.replaceNode(newConstant(folded))
            # Convert 1 + X -> inc X
            elif right.kind==VariableLoad and left.kind==ConstantValue and left.value.kind == Integer and left.value == I1:
                target.op = opInc
                target.arity = 1
                target.setOnlyChild(right)
        
        # Convert X + 1 -> inc X
        elif left.kind==VariableLoad and right.kind==ConstantValue and right.value.kind == Integer and right.value == I1:
            target.op = opInc
            target.arity = 1
            target.setOnlyChild(left)
        
        # Convert X + X * Y -> X * (1 + Y) and
        #         X + Y * X -> X * (Y + 1)
        elif left.kind == VariableLoad and right.op == opMul:
            if right.children[0].kind == VariableLoad and right.children[0].value == left.value:
                target.op = opMul
                if right.children[1].kind == ConstantValue and right.children[1].value.kind in {Integer, Floating}:
                    right.replaceNode(newConstant(right.children[1].value + I1))
                else:
                    right.op = opAdd
                    right.children[0].kind = ConstantValue
                    right.children[0].value = newInteger(1)
            elif right.children[1].kind == VariableLoad and right.children[1].value == left.value:
                target.op = opMul
                if right.children[0].kind == ConstantValue and right.children[0].value.kind in {Integer, Floating}:
                    right.replaceNode(newConstant(right.children[0].value + I1))
                else:
                    right.op = opAdd
                    right.children[1].kind = ConstantValue
                    right.children[1].value = newInteger(1)
        
        # Convert (X * Y) + X -> (1 + Y) * X and
        #         (Y * X) + X -> (Y + 1) * X
        elif right.kind == VariableLoad and left.op == opMul:
            if left.children[0].kind == VariableLoad and left.children[0].value == right.value:
                target.op = opMul
                if left.children[1].kind == ConstantValue and left.children[1].value.kind in {Integer, Floating}:
                    left.replaceNode(newConstant(left.children[1].value + I1))
                else:
                    left.op = opAdd
                    left.children[0].kind = ConstantValue
                    left.children[0].value = newInteger(1)
            elif left.children[1].kind == VariableLoad and left.children[1].value == right.value:
                target.op = opMul
                if left.children[0].kind == ConstantValue and left.children[0].value.kind in {Integer, Floating}:
                    left.replaceNode(newConstant(left.children[0].value + I1))
                else:
                    left.op = opAdd
                    left.children[1].kind = ConstantValue
                    left.children[1].value = newInteger(1)

    proc optimizeSub(target: var Node)  =
        var left = target.children[0]
        var right = target.children[1]

        if left.kind == ConstantValue and left.value.kind in {Integer,Floating} and right.kind == ConstantValue and right.value.kind in {Integer,Floating}:
            # Constant folding
            let folded = left.value - right.value
            if folded.isFoldable:
                target.replaceNode(newConstant(folded))
        elif left.kind == VariableLoad and right.kind == ConstantValue and right.value.kind == Integer and right.value == I1:
            # Convert X - 1 -> dec X
            target.op = opDec
            target.arity = 1
            target.setOnlyChild(left)

    template optimizeArithmeticOp(target: var Node, op: untyped) =
        var left = target.children[0]
        var right = target.children[1]

        if left.kind == ConstantValue and left.value.kind in {Integer,Floating} and 
           right.kind == ConstantValue and right.value.kind in {Integer,Floating}:
            let folded = op(left.value,right.value)
            if folded.isFoldable:
                target.replaceNode(newConstant(folded))

    proc optimizeAppend(target: var Node)  =
        var left = target.children[0]
        var right = target.children[1]

        if left.kind == ConstantValue and left.value.kind == String:
            # Constant folding
            if right.kind == ConstantValue and right.value.kind == String:
                target.replaceNode(newConstant(newString(left.value.s & right.value.s)))

    proc optimizeTo(target: var Node)  =
        var left = target.children[0]

        if left.kind == ConstantValue and left.value.kind==Type:
            if left.value.t == Integer:
                # convert `to :integer` -> opToI
                target.op = opToI
                target.arity = 1
                target.children.delete(0)
            elif left.value.t == String:
                # convert `to :string` -> opToS
                target.op = opToS
                target.arity = 1
                target.children.delete(0)

    proc optimizeReturn(target: var Node)  =
        if isLastChild(target):
            # Replace last return
            var left = target.children[0]
            target.replaceNode(left)

    proc updateAritiesFromStore(target: var Node)  =
        var child = target.children[0]

        if child.kind in CallNode and child.op == opFunc:
            let params {.cursor.} = child.children[0]

            if params.value.isNil:
                # params built by an expression (e.g. `@[...]`):
                # arity not known at this point
                discard
            elif params.value.kind == Literal:
                TmpArities[target.value.s] = 1
            elif params.value.kind == Block:
                TmpArities[target.value.s] = int8(params.value.a.countIt(it.kind != Type and not isTypeSpec(it)))
        elif child.kind == OtherCall and child.value.s == "foreign" and "foreign" notin FunctionParams and not TmpArities.hasKey("foreign"):
            # `x: foreign 'sym [params] :ret` -
            # the arity is what the params say: names (or literals),
            # along with an open `...` that takes a block of values
            var params: Node = nil
            var idx = 0
            for subnode in child.children:
                if subnode.kind == AttributeNode: continue
                if idx == 1:
                    params = subnode
                    break
                idx += 1

            if params.isNil or params.kind != ConstantValue or params.value.kind != Block:
                TmpArities[target.value.s] = -1
            else:
                let items {.cursor.} = params.value.a
                var arity = items.countIt(it.kind in {Word, Literal})
                if items.len > 0 and items[^1].kind == Symbol and items[^1].m == longellipsis:
                    arity += 1
                TmpArities[target.value.s] = int8(arity)
        else:
            TmpArities[target.value.s] = -1

    proc updateAritiesFromLet(target: Node) =
        ## `[a b]: ...`, `let [a b] ...` or `let 'a ...`: from
        ## now on, these are variables - even if there are
        ## functions with the same name
        if target.children[0].kind != ConstantValue: return
        let names {.cursor.} = target.children[0].value

        if names.kind == Block:
            for item in names.a:
                # (a slice: `[a [b]]: ...`)
                let name = (if item.kind == Block and item.a.len == 1: item.a[0] else: item)
                if name.kind in {Word, Literal, String}:
                    TmpArities[name.s] = -1
        elif names.kind in {Literal, String}:
            let value {.cursor.} = target.children[1]
            if not (value.kind in CallNode and value.op == opFunc):
                TmpArities[names.s] = -1
 
    #------------------------
    # Helper Functions
    #------------------------

    template rewindCallBranches(target: var Node, optimize: bool = false, clearPipes: bool = true): untyped =
        while target.kind in CallNode and target.params == target.arity:
            when optimize:
                if target.kind == VariableStore:
                    target.updateAritiesFromStore()
                elif target.kind == OtherCall and target.value.s == "let" and target.params == 2:
                    target.updateAritiesFromLet()
                else:
                    try:
                        case target.op:
                            of opAdd        : target.optimizeAdd()
                            of opSub        : target.optimizeSub()
                            of opMul        : target.optimizeArithmeticOp(operators.`*`)
                            of opDiv        : target.optimizeArithmeticOp(operators.`/`)
                            of opFDiv       : target.optimizeArithmeticOp(operators.`//`)
                            of opMod        : target.optimizeArithmeticOp(operators.`%`)
                            of opPow        : target.optimizeArithmeticOp(operators.`^`)
                            of opAppend     : target.optimizeAppend()
                            of opTo         : target.optimizeTo()
                            of opReturn     : 
                                if asFunction and i == nLen-1:
                                    target.optimizeReturn()
                                
                            else:
                                discard
                    except Defect, CatchableError:
                        discard

            target = target.parent

            when clearPipes:
                if target.kind == RootNode:
                    PipeParent = nil

    template rollThrough(target: var Node): untyped =
        target = target.children[^1]

    #------------------------
    # AST Generation
    #------------------------

    template addPotentialInfixCall(target: var Node): untyped =
        if i < nLen - 1:
            let nextNode {.cursor.} = blok.a[i+1]
            if nextNode.kind == Symbol and nextNode.m notin {arrowright, thickarrowright, pipe}:
                if (let aliased = Aliases.getOrDefault(nextNode.m, NoAliasBinding); aliased != NoAliasBinding):
                    var symfunc {.cursor.} = GetSym(aliased.name.s)

                    if symfunc.kind==Function and aliased.precedence==InfixPrecedence:
                        when processingArrow:
                            ArrowBlock[^1].add(nextNode)
                        i += 1
                        if nextNode.ln != 0:
                            NodeLine = nextNode.ln
                        target.addCall(aliased.name.s, fun=symfunc)

    proc getCallNode(name: string, arity: int8 = -1, fun: Value = nil): Node =
        var callType: OtherCall..SpecialCall = OtherCall

        var fn {.cursor.}: Value =
            if fun.isNil:
                if unlikely(ScopedCode): unshadowed(symId(name), Syms.getOrDefault(name, nil))
                else: Syms.getOrDefault(name, nil)
            else:
                fun

        var ar: int8 =
            if arity == -1 and not fn.isNil:
                fn.arity
            else:
                arity

        var op: OpCode = opNop

        if (not fn.isNil) and fn.kind == Function and fn.fnKind == BuiltinFunction and name notin FunctionParams:
            if (op = fn.op; op != opNop):
                callType = 
                    if op in {opIf, opUnless, opSwitch, opWhile}:
                        SpecialCall
                    else:
                        BuiltinCall

        # (builtin calls don't need it to be called, but
        # it's how we know which function was given any
        # attributes that it didn't use - see: `opClearA`)
        let v: Value = newWord(name)

        result = newCallNode(callType, ar, v, op)

    proc addCall(target: var Node, name: string, arity: int8 = -1, fun: Value = nil) =
        let newCall = getCallNode(name, arity, fun)
        
        if newCall.arity != 0:
            with target:
                addChild(newCall)
                rollThrough()
        else:
            with target:
                addPotentialInfixCall()
                addChild(newCall)
                rewindCallBranches(optimize=true)

    proc addBuiltinCall(target: var Node, op: OpCode, arity: int8) =
        target.addChild(newCallNode(BuiltinCall, arity, nil, op))
        target.rollThrough()

    func addStore(target: var Node, val: Value)  =
        target.addChild(newCallNode(VariableStore, 1, val))

        target.rollThrough()

    proc addAttribute(target: var Node, val: Value, isLabel: static bool = false)  =
        let attrNode = newCallNode(AttributeNode, 1, val)

        when not isLabel:
            attrNode.addChild(newConstant(VTRUE))

        if not PipeParent.isNil:
            let injectionIndex {.used.} = PipeParent.addChildToFront(attrNode)
            target = PipeParent
            when isLabel:
                target = target.children[injectionIndex]
            target.rewindCallBranches(clearPipes=false)
        else:
            target.addChild(attrNode)

            when isLabel:
                target.rollThrough()

    proc addTerminal(target: var Node, node: Node) =
        with target:
            rewindCallBranches()

            addPotentialInfixCall()

            addChild(node)

            rewindCallBranches(optimize=true)
            
    proc addTerminals(target: var Node, nodes: openArray[Node], dontOptimize: bool =false) =
        with target:
            rewindCallBranches()
            addPotentialInfixCall()
            addChildren(nodes)
        
        if dontOptimize:
            target.rewindCallBranches(optimize=false)
        else:
            target.rewindCallBranches(optimize=true)

    proc rememberPath(path: ValueArray, args: int8 = NotACall) =
        ## The very same compiled code may run again, with the path's
        ## root being something else (e.g. a function's param)
        if not TrackPaths or path[0].kind != Word: return
        # (`this` always is an object of the same type)
        if args == NotACall and path[0].s == "this": return
        for part in path:
            if part.kind notin {Word, Literal, String, Integer}: return
        for known in TrackedPaths:
            if known.path == path: return
        TrackedPaths.add(newTrackedPath(path, args))

    proc addPath(target: var Node, val: Value, isLabel: static bool=false) =
        when not isLabel:
            if (let args = argsTaken(CheckCallablePath(val.p)); args != NotACall):
                # (the path is followed when it's time to call it,
                # since it may be a different object every time)
                var invocation = newCallNode(BuiltinCall, args + 1, nil, opInvoke)
                invocation.addChild(newConstant(val))

                if args > 0:
                    target.addChild(invocation)
                    target.rollThrough()
                else:
                    target.addTerminal(invocation)

                rememberPath(val.p, args)
                return

            rememberPath(val.p)

        let basePath {.cursor.} = val.p[0]

        # `(...)\path`: the root is an expression
        var baseNodes: seq[Node]
        if basePath.kind == Inline:
            var subNode = newRootNode()
            discard subNode.processBlock(basePath, asDictionary=false)
            baseNodes = subNode.children

        when isLabel:
            var baseNode = 
                if basePath.kind == Inline: nil
                else: newVariable(basePath)
        else:
            var baseNode = 
                if basePath.kind == Inline:
                    nil
                elif getArity(basePath.s) == 0:
                    newCallNode(OtherCall, 0, basePath)
                else:
                    newVariable(basePath)

        var i = 1
        while i < val.p.len:
            when isLabel:
                let newNode = 
                    if i == val.p.len - 1:
                        newCallNode(BuiltinCall, 3, nil, opSet)
                    else:
                        newCallNode(BuiltinCall, 2, nil, opGet)
            else:
                let newNode = newCallNode(BuiltinCall, 2, nil, opGet)
            
            if baseNode.isNil:
                newNode.addChildren(baseNodes)
            else:
                newNode.addChild(baseNode)
            
            if val.p[i].kind==Block:
                var subNode = newRootNode()
                discard subNode.processBlock(val.p[i], asDictionary=false)
                newNode.addChildren(subNode.children)
            else:
                newNode.addChild(newConstant(val.p[i]))
            
            baseNode = newNode
            i += 1

        when isLabel:
            target.addChild(baseNode)
            target.rollThrough()
        else:
            target.addTerminal(baseNode)

    template addPotentialTrailingPipe(target: var Node): untyped =
        var added = false
        if i < nLen - 1:
            var nextNode {.cursor.} = blok.a[i+1]
            if nextNode.kind == Word:
                if (let funcArity = getArity(nextNode.s); funcArity != -1):
                    i += 1
                    if nextNode.ln != 0:
                        NodeLine = nextNode.ln

                    target.rewindCallBranches()

                    var toSpot = target.children.len - 1
                    var toWrap: Node

                    var lastChild: Node = target.children[toSpot]
                    
                    toWrap = lastChild

                    if lastChild.kind == VariableStore:
                        toSpot = 0
                        toWrap = copyNode(lastChild.children[0])

                        let newCall = getCallNode(nextNode.s, funcArity)
                        newCall.addChild(toWrap)

                        PipeParent = newCall
                        lastChild.children[0].replaceNode(newCall)
                        target = lastChild

                        target.rollThrough()
                    elif lastChild.kind == BuiltinCall and lastChild.op == opSet:
                        let valueIdx = lastChild.children.len - 1
                        toWrap = copyNode(lastChild.children[valueIdx])

                        let newCall = getCallNode(nextNode.s, funcArity)
                        newCall.addChild(toWrap)

                        PipeParent = newCall
                        lastChild.children[valueIdx].replaceNode(newCall)
                        target = lastChild

                        target.rollThrough()
                    else:
                    
                        target.children.delete(toSpot)

                        target.addCall(nextNode.s, funcArity)
                        target.addChild(toWrap)
                        PipeParent = target

                    target.rewindCallBranches(clearPipes=false)
                    
                    added = true

        if not added:
            target.addTerminal(newConstant(newSymbol(pipe)))

    proc addInline(target: var Node, val: Value) =
        var subNode = newRootNode()
        discard subNode.processBlock(val, asDictionary=false)

        target.addTerminals(subNode.children)

    proc getBlockParams(call: Node): seq[string] =
        ## the names of the params, for the block we are about to
        ## give to this call - e.g. `x`, in `map 1..10 'x -> ...`
        ##
        ## whether it takes any, is something only the function itself 
        ## knows (see: `namesParams`)
        if call.kind notin {OtherCall, BuiltinCall} or call.params != call.arity - 1 or
           call.value.isNil or call.value.kind != Word or call.value.s in TmpArities: return

        let fn {.cursor.} = Syms.getOrDefault(call.value.s, nil)
        if fn.isNil or fn.kind != Function or fn.fnKind != BuiltinFunction or 
           not fn.funcType.namesParams: return

        proc addNames(names: var seq[string], v: Value) =
            if v.isNil: return
            if v.kind == Literal: names.add(v.s)
            elif v.kind == Block:
                for item in v.a:
                    if item.kind in {Word, Literal}: names.add(item.s)

        var params {.cursor.}: Node = nil
        for child in call.children:
            if child.kind == AttributeNode:
                # one more name, e.g. `loop.with:'i`
                if child.children.len > 0 and (let v = child.children[0].value; 
                   not v.isNil and v.kind == Literal):
                    result.add(v.s)
            else:
                params = child

        if not params.isNil and params.kind == ConstantValue:
            result.addNames(params.value)

    proc addArrowBlock(target: var Node, val: Value) =
        # inside the block, its params are just values -
        # even if there is a function with the same name
        var shadowed: seq[(string, int8)]
        for param in target.getBlockParams():
            shadowed.add((param, TmpArities.getOrDefault(param, -2)))
            TmpArities[param] = -1

        var subNode = newRootNode()
        i = subNode.processBlock(val, start=i+1, asDictionary=false, processingArrow=true)

        for j in countdown(shadowed.high, 0):
            let (param, arity) = shadowed[j]
            if arity == -2: TmpArities.del(param)
            else: TmpArities[param] = arity

        let poppedArrowBlock = newCodeBlock(ArrowBlock.pop())
        when processingArrow:
            ArrowBlock[^1].add(poppedArrowBlock)
    
        target.addTerminal(newConstant(poppedArrowBlock))

    proc addThickArrowBlocks(target: var Node) =
        # get next node
        let subnode {.cursor.} = blok.a[i+1]

        # we'll want to create the two blocks, 
        # for functions like loop, map, select, filter
        # so let's get them ready
        var argblock, subblock: ValueArray

        if subnode.kind==Block:
            # replace ampersand symbols, 
            # sequentially, with arguments
            # (also inside nested blocks/inlines - but not
            # inside the block of another `=>`)
            var fnd: int8 = 0
            proc replaceAmpersands(items: ValueArray): ValueArray =
                var idx = 0
                while idx<items.len:
                    let item {.cursor.} = items[idx]
                    if item.isSymbol(ampersand):
                        let arg = newWord("_" & $(fnd))
                        argblock.add(arg)
                        result.add(arg)
                        fnd += 1
                    elif item.kind in {Block, Inline} and 
                         not (idx > 0 and items[idx-1].isSymbol(thickarrowright)):
                        let before = fnd
                        let replaced = replaceAmpersands(item.a)
                        if fnd == before:
                            result.add(item)
                        else:
                            let newItem = 
                                if item.kind == Block: newCodeBlock(replaced)
                                else: newCodeInline(replaced)
                            newItem.ln = item.ln
                            result.add(newItem)
                    else:
                        result.add(item)
                    idx += 1

            subblock = replaceAmpersands(subnode.a)
        else:
            subblock = @[subnode]
            if subnode.kind==Word:
                # check if it's a function
                if (let funcArity = getArity(subnode.s); funcArity != -1):
                    # automatically "push" all its required arguments
                    for j in 0..(funcArity-1):
                        let arg = newWord("_" & $(j))
                        argblock.add(arg)
                        subblock.add(arg)

        if argblock.len == 1:
            when processingArrow:
                ArrowBlock[^1].add(newLiteral(argblock[0].s))
                ArrowBlock[^1].add(newCodeBlock(subblock))
            target.addTerminals([
                newConstant(newLiteral(argblock[0].s)),
                newConstant(newCodeBlock(subblock))
            ])
        else:
            when processingArrow:
                ArrowBlock[^1].add(newCodeBlock(argblock))
                ArrowBlock[^1].add(newCodeBlock(subblock))

            target.addTerminals([
                newConstant(newCodeBlock(argblock)),
                newConstant(newCodeBlock(subblock))
            ])

        i += 1

    #------------------------
    # The Main Loop
    #------------------------

    while i < nLen:
        let item = blok.a[i]

        if item.ln != 0:
            NodeLine = item.ln

        case item.kind:
            of Word:
                when processingArrow: ArrowBlock[^1].add(item)
                
                var funcArity = getArity(item.s)
                if funcArity != -1:
                    current.addCall(item.s, funcArity)
                else:
                    if item.s == "true":
                        current.addTerminal(newConstant(VTRUE))
                    elif item.s == "false":
                        current.addTerminal(newConstant(VFALSE))
                    else:
                        current.addTerminal(newVariable(item))

            of Label:
                when processingArrow: ArrowBlock[^1].add(item)

                current.addStore(item)

            of Attribute:
                when processingArrow: ArrowBlock[^1].add(item)

                current.addAttribute(item)

            of AttributeLabel:
                when processingArrow: ArrowBlock[^1].add(item)

                current.addAttribute(item, isLabel=true)

            of Path:
                when processingArrow: ArrowBlock[^1].add(item)

                current.addPath(item)

            of PathLabel:
                when processingArrow: ArrowBlock[^1].add(item)

                current.addPath(item, isLabel=true)

            of Inline:
                when processingArrow: ArrowBlock[^1].add(item)

                current.addInline(item)

            of Symbol:
                case item.m:
                    of doublecolon      :
                        inc(i)
                        var subblock: ValueArray
                        while i < nLen:
                            subblock.add(blok.a[i])
                            inc(i)
                        
                        current.addTerminal(newConstant(newCodeBlock(subblock)))
                            
                    of arrowright       : 
                        current.addArrowBlock(blok)

                    of thickarrowright  :
                        current.addThickArrowBlocks()

                    of pipe             :
                        current.addPotentialTrailingPipe()

                    of exclamation      :
                        inc(i)
                        var subblock: ValueArray
                        while i < nLen:
                            subblock.add(blok.a[i])
                            inc(i)

                        let doMagic = newCallNode(BuiltinCall, 1, nil, opExec)
                        # (in a dictionary - or a module, or a type - the rest
                        # still goes in there: it's given as an Inline)
                        if asDictionary:
                            doMagic.addChild(newConstant(newCodeInline(subblock)))
                        else:
                            doMagic.addChild(newConstant(newCodeBlock(subblock)))
                        
                        current.addChild(doMagic)

                    else:
                        when processingArrow: ArrowBlock[^1].add(item)

                        let symalias = item.m
                        let aliased = Aliases.getOrDefault(symalias, NoAliasBinding)
                        if likely(aliased != NoAliasBinding):
                            var symfunc {.cursor.} = GetSym(aliased.name.s)
                            if symfunc.kind==Function:
                                current.addCall(aliased.name.s, fun=symfunc)
                            else: 
                                if aliased.name.s == "null":
                                    current.addTerminal(newConstant(VNULL))
                                else:
                                    current.addTerminal(newVariable(newWord(aliased.name.s)))
                        else:
                            current.addTerminal(newConstant(item))

            of Quantity:
                when processingArrow: ArrowBlock[^1].add(item)

                if unlikely(item.q.withUserUnits):
                    # if the quantity contains user-defined units,
                    # they may not be defined yet - remember we are at the AST stage,
                    # that is: pre-runtime - so the calculations will be wrong
                    # For that reason, we substitute the quantity literal with:
                    # `to :quantity [value unit]`
                    current.addPotentialInfixCall()
                    current.addBuiltinCall(opTo, 2)
                    current.addTerminal(newConstant(newType("quantity")))
                    current.addTerminal(newConstant(newBlock(@[
                        newRational(item.q.original),
                        newUnit(item.q.atoms)
                    ])))
                else:
                    # the quantity doesn't contain user-defined units,
                    # so we can simply push it to the tree
                    current.addTerminal(newConstant(item))

            else:
                when processingArrow: ArrowBlock[^1].add(item)

                current.addTerminal(newConstant(item))

        i += 1

        when processingArrow:
            if current.kind == RootNode:
                break

    return i-1
    
#=======================================
# Output
#=======================================

proc dumpNode*(node: Node, level = 0, single: static bool = false): string =
    template indentNode(): untyped =
        result &= "     ".repeat(level)

    case node.kind:
        of RootNode:
            indentNode()
            result &= "ROOT: \n"
            for child in node.children:
                result &= dumpNode(child, level+1)
        of TerminalNode:
            indentNode()
            result &= "Constant: " & $(node.value)

        of CallNode:
            indentNode()
            if node.kind == VariableStore:
                result &= "Store: " & $(node.value) & " <" & $node.arity & ">\n"
            else:
                if node.kind == AttributeNode:
                    result &= "Attribute: "
                else:
                    result &= "Call: "
                if node.value.isNil:
                    var callName = ($node.op).toLowerAscii()
                    callName.removePrefix("op")
                    result &= callName & " <" & $node.arity & ">\n"
                else:
                    if node.value.kind in {Word,Literal,Label,String}:
                        result &= node.value.s & " <" & $node.arity & ">\n"
                    else:
                        result &= "meth? <" & $node.arity & ">\n"

            when not single:
                for child in node.children:
                    result &= dumpNode(child, level+1)

    result &= "\n"

#=======================================
# Main
#=======================================

proc generateAst*(parsed: Value, asDictionary=false, asFunction=false, reuseArities: static bool=false, params: seq[string] = @[]): (Node, bool) =
    var res = newRootNode()

    PipeParent = nil
    CanStore = true

    when not reuseArities:
        FunctionParams = params
        TmpArities.clear()

    NodeLine = 0

    discard res.processBlock(parsed, asDictionary=asDictionary, asFunction=asFunction)
    return (res, CanStore)

    #echo dumpNode(result)
