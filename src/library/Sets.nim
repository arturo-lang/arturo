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

import hashes, sequtils, sugar, tables

when defined(WEB):
    import helpers/jsbignums
else:
    import helpers/bignums
    from vm/faults import checkNesting

import helpers/sets

import vm/lib

#=======================================
# Types
#=======================================

type
    Finding = enum
        ## What matters, when looking for equal values
        Integers, BigIntegers, Floatings, Rationals, BigRationals, Quantities,
        Anything, OtherValues

#=======================================
# Constants
#=======================================

const
    # equal values of these kinds always have the same hash
    PlainKinds = {Null, Logical, Char, String, Word, Literal, Label,
                  Attribute, AttributeLabel, Symbol, Color}

#=======================================
# Helpers
#=======================================

proc explore(item: Value, found: var set[Finding]) =
    ## Take note of what given value is, or contains
    case item.kind:
        of PlainKinds: discard
        of Integer:
            found.incl(if item.iKind == NormalInteger: Integers else: BigIntegers)
        of Floating: found.incl(Floatings)
        of Rational:
            found.incl(if item.rat.rKind == NormalRational: Rationals else: BigRationals)
        of Quantity: found.incl(Quantities)
        of Any: found.incl(Anything)
        of Block:
            when not defined(WEB): checkNesting()
            for child in item.a: explore(child, found)
        of Dictionary:
            when not defined(WEB): checkNesting()
            found.incl(OtherValues)
            for child in values(item.d): explore(child, found)
        else: found.incl(OtherValues)

proc numberHash(item: Value, found: set[Finding]): Hash =
    ## Get a hash that is the same for all equal numbers,
    ## given the kinds of numbers there are around
    if Quantities in found or BigRationals in found: return 0
    if Rationals in found:
        # (a Floating is only roughly equal to a Rational)
        if Floatings in found or BigIntegers in found: return 0
        return hash(if item.kind == Integer: toRational(item.i) else: item.rat)

    if item.kind == Floating: hash(item.f)
    elif item.iKind == NormalInteger: hash(float(item.i))
    elif fitsSignedInt(item.bi): hash(float(getSignedInt(item.bi)))
    else: hash(float(toCDouble(item.bi)))

proc looseHash(item: Value, found: set[Finding]): Hash =
    ## Get a hash that is the same for all equal values
    ## (but, not necessarily, different for different ones)
    if Anything in found: return 0
    case item.kind:
        of PlainKinds: result = hash(item)
        of Integer, Floating, Rational, Quantity:
            result = numberHash(item, found)
        of Error, ErrorKind: result = hash(Error)
        of Block:
            when not defined(WEB): checkNesting()
            result = hash(Block)
            for child in item.a: result = result !& looseHash(child, found)
            result = !$result
        of Dictionary:
            when not defined(WEB): checkNesting()
            # (whatever the order of the keys)
            for key, child in pairs(item.d):
                result = result xor !$(hash(key) !& looseHash(child, found))
        else: result = hash(item.kind)

proc asSets(a, b: ValueArray): (OrderedSet[Value], OrderedSet[Value]) =
    ## Get given blocks as sets, that can be used together
    var found: set[Finding]
    for item in a: explore(item, found)
    for item in b: explore(item, found)

    # just one kind of numbers: equal values have the same hash already
    if found in [{}, {Integers}, {Floatings}]:
        return (toOrderedSet(a), toOrderedSet(b))

    # sets go by hash: so, for all equal values, 
    # use the very same one - the first of them
    var groups: Table[Hash, int]
    var seen: seq[ValueArray]
    proc firstEqual(item: Value): Value =
        let group = groups.mgetOrPut(looseHash(item, found), seen.len)
        if group == seen.len: seen.add(@[])
        for value in seen[group]:
            if value == item: return value
        seen[group].add(item)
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
