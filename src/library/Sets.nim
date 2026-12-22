#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Sets.nim
#=======================================================

## The main Sets module 
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

import sequtils, sugar

when not defined(WEB):
    from vm/faults import checkNesting

import helpers/sets

import vm/lib

#=======================================
# Helpers
#=======================================

proc sameHashIfEqual(items: ValueArray, numbers: var set[ValueKind]): bool =
    ## Check if equal values, among given ones, always have the same hash
    ## (e.g. `1` & `1.0` don't: `numbers` is the kinds of numbers we have seen)
    const plainKinds = {Null, Logical, Char, String, Word, Literal,
                        Label, Attribute, AttributeLabel, Symbol}
    for item in items:
        if item.kind == Block:
            when not defined(WEB): checkNesting()
            if not sameHashIfEqual(item.a, numbers): return false
        elif item.kind == Floating or (item.kind == Integer and item.iKind == NormalInteger):
            numbers.incl(item.kind)
        elif item.kind notin plainKinds:
            return false
    return card(numbers) <= 1

proc asSets(a, b: ValueArray): (OrderedSet[Value], OrderedSet[Value]) =
    ## Get given blocks as sets, that can be used together
    var numbers: set[ValueKind]
    if sameHashIfEqual(a, numbers) and sameHashIfEqual(b, numbers):
        return (toOrderedSet(a), toOrderedSet(b))

    # sets go by hash: so, for all equal values, 
    # use the very same one - the first of them
    var seen: ValueArray
    proc firstEqual(item: Value): Value =
        for value in seen:
            if value == item: return value
        seen.add(item)
        return item

    result[0] = toOrderedSet(a.map(firstEqual))
    result[1] = toOrderedSet(b.map(firstEqual))

template onSets(operation: untyped, a, b: ValueArray): untyped =
    block:
        let (setA, setB) = asSets(a, b)
        operation(setA, setB)

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    builtin "difference",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "return the difference of given sets",
        args        = {
            "setA"  : {Block,Literal, PathLiteral},
            "setB"  : {Block}
        },
        attrs       = {
            "symmetric" : ({Logical},"get the symmetric difference")
        },
        returns     = {Block,Nothing},
        example     = """
            print difference [1 2 3 4] [3 4 5 6]
            ; 1 2
            ..........
            a: [1 2 3 4]
            b: [3 4 5 6]
            difference 'a b
            ; a: [1 2]
            ..........
            print difference.symmetric [1 2 3 4] [3 4 5 6]
            ; 1 2 5 6
        """:
            #=======================================================
            if (hadAttr("symmetric")):
                if xKind in {Literal,PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newBlock(toSeq(onSets(symmetricDifference, InPlaced.a, y.a))))
                else:
                    push(newBlock(toSeq(onSets(symmetricDifference, x.a, y.a))))
            else:
                if xKind in {Literal,PathLiteral}:
                    ensureInPlaceAny()
                    SetInPlaceAny(newBlock(toSeq(onSets(difference, InPlaced.a, y.a))))
                else:
                    push(newBlock(toSeq(onSets(difference, x.a, y.a))))

    builtin "intersection",
        alias       = VSymbol.intersection, 
        op          = opNop,
        rule        = InfixPrecedence,
        description = "return the intersection of given sets",
        args        = {
            "setA"  : {Block,Literal, PathLiteral},
            "setB"  : {Block}
        },
        attrs       = NoAttrs,
        returns     = {Block,Nothing},
        example     = """
            print intersection [1 2 3 4] [3 4 5 6]
            ; 3 4
            ..........
            a: [1 2 3 4]
            b: [3 4 5 6]
            intersection 'a b
            ; a: [3 4]
        """:
            #=======================================================
            if xKind in {Literal,PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newBlock(toSeq(onSets(intersection, InPlaced.a, y.a))))
            else:
                push(newBlock(toSeq(onSets(intersection, x.a, y.a))))

    builtin "powerset",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "return the powerset of given set",
        args        = {
            "set"   : {Block,Literal, PathLiteral}
        },
        attrs       = NoAttrs,
        returns     = {Block,Nothing},
        example     = """
            powerset [1 2 3]
            ;  [[] [1] [2] [1 3] [3] [1 2] [2 3] [1 2 3]]
        """:
            #=======================================================
            if xKind in {Literal,PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newBlock(toSeq(powerset(asSets(InPlaced.a, @[])[0])).map((hs) => newBlock(toSeq(hs)))))
            else:
                push(newBlock(toSeq(powerset(asSets(x.a, @[])[0]).map((hs) => newBlock(toSeq(hs))))))

    builtin "union",
        alias       = VSymbol.union, 
        op          = opNop,
        rule        = InfixPrecedence,
        description = "return the union of given sets",
        args        = {
            "setA"  : {Block,Literal, PathLiteral},
            "setB"  : {Block}
        },
        attrs       = NoAttrs,
        returns     = {Block,Nothing},
        example     = """
            print union [1 2 3 4] [3 4 5 6]
            ; 1 2 3 4 5 6
            ..........
            a: [1 2 3 4]
            b: [3 4 5 6]
            union 'a b
            ; a: [1 2 3 4 5 6]
        """:
            #=======================================================
            if xKind in {Literal,PathLiteral}:
                ensureInPlaceAny()
                SetInPlaceAny(newBlock(toSeq(onSets(union, InPlaced.a, y.a))))
            else:
                push(newBlock(toSeq(onSets(union, x.a, y.a))))

    #----------------------------
    # Predicates
    #----------------------------

    builtin "disjoint?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given sets are disjoint (they have no common elements)",
        args        = {
            "setA"  : {Block},
            "setB"  : {Block}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            disjoint? [1 2 3 4] [3 4 5 6]
            ; => false

            disjoint? [1 2 3 4] [5 6 7 8]
            ; => true
        """:
            #=======================================================
            push(newLogical(onSets(disjoint, x.a, y.a)))

    builtin "intersect?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "check if given sets intersect (they have at least one common element)",
        args        = {
            "setA"  : {Block},
            "setB"  : {Block}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            intersect? @1..10 @8..12
            ; => true

            intersect? ["one" "two" "three"] ["three" "four" "five"]
            ; => true

            intersect? ["one" "two" "three"] ["four" "five" "six"]
            ; => false
        """:
            #=======================================================
            let res = onSets(intersection, x.a, y.a)
            if len(res) > 0:
                push(VTRUE)
            else:
                push(VFALSE)

    builtin "subset?",
        alias       = subsetorequal, 
        op          = opNop,
        rule        = InfixPrecedence,
        description = "check if given set is a subset of second set",
        args        = {
            "setA"  : {Block},
            "setB"  : {Block}
        },
        attrs       = {
            "proper": ({Logical},"check if proper subset")
        },
        returns     = {Logical},
        example     = """
            subset? [1 3] [1 2 3 4]
            ; => true

            subset?.proper [1 3] [1 2 3 4]
            ; => true

            subset? [1 3] [3 5 6]
            ; => false

            subset? [1 3] [1 3]
            ; => true

            subset?.proper [1 3] [1 3]
            ; => false
        """:
            #=======================================================
            if (hadAttr("proper")):
                if x == y: 
                    push(newLogical(false))
                else:
                    var contains = true
                    let xblk = x.a
                    let yblk = y.a
                    for item in xblk:
                        if item notin yblk:
                            contains = false
                            break

                    push(newLogical(contains))
            else:
                if x == y:
                    push(newLogical(true))
                else:
                    var contains = true
                    let xblk = x.a
                    let yblk = y.a
                    for item in xblk:
                        if item notin yblk:
                            contains = false
                            break

                    push(newLogical(contains))

    builtin "superset?",
        alias       = supersetorequal, 
        op          = opNop,
        rule        = InfixPrecedence,
        description = "check if given set is a superset of second set",
        args        = {
            "setA"  : {Block},
            "setB"  : {Block}
        },
        attrs       = {
            "proper": ({Logical},"check if proper superset")
        },
        returns     = {Logical},
        example     = """
            superset? [1 2 3 4] [1 3]
            ; => true

            superset?.proper [1 2 3 4] [1 3]
            ; => true

            superset? [3 5 6] [1 3]
            ; => false

            superset? [1 3] [1 3]
            ; => true

            superset?.proper [1 3] [1 3]
            ; => false
        """:
            #=======================================================
            if (hadAttr("proper")):
                if x == y: 
                    push(newLogical(false))
                else:
                    var contains = true
                    let xblk = x.a
                    let yblk = y.a
                    for item in yblk:
                        if item notin xblk:
                            contains = false
                            break

                    push(newLogical(contains))
            else:
                if x == y:
                    push(newLogical(true))
                else:
                    var contains = true
                    let xblk = x.a
                    let yblk = y.a
                    for item in yblk:
                        if item notin xblk:
                            contains = false
                            break

                    push(newLogical(contains))
