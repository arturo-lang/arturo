#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/arrays.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import algorithm, hashes, sequtils, strutils, tables, unicode

import helpers/sets

import vm/[checks, globals]
when not defined(WEB):
    import vm/[errors, faults]
import vm/values/comparison
import vm/values/[printable, value]
import vm/values/custom/vbinary

#=======================================
# Methods
#=======================================

proc sortedByKey*(arr: ValueArray, key: string, order: SortOrder): ValueArray =
    ## Sort given Dictionaries/Objects by the value of given key
    ## 
    ## Empowers `Collections/sort.by`
    # every item: a Dictionary or Object with that key
    # (fetched just once, and not for every comparison)
    var keyed = newSeqOfCap[(Value, Value)](arr.len)
    for item in arr:
        case item.kind:
            of Dictionary: keyed.add((GetDictionaryKey(item, key), item))
            of Object: keyed.add((GetObjectKey(item, key), item))
            else: showWrongValueAttrTypeError("sort", "by", item, {Dictionary, Object})

    keyed.sort(proc (p1, p2: (Value, Value)): int = cmp(p1[0], p2[0]),
                order = order)

    result = newSeqOfCap[Value](keyed.len)
    for p in keyed: result.add(p[1])

proc flattened*(v: Value,once = false,level = 0): Value =
    when not defined(WEB): checkNesting()

    result = newBlock()

    for item in v.a:
        if item.kind==Block and ((not once) or (once and level==0)):
            for subitem in flattened(item,once,level+1).a:
                result.a.add(subitem)
        else:
            result.a.add(item)

func removeFirst*(str: string, what: string): string =
    let rng = str.find(what)
    if rng != -1:
        result = str[0..rng-1] & str[(rng+what.len)..^1]
    else:
        result = str

# removing a block of strings/chars from a string
func removeFirst*(str: string, what: ValueArray): string =
    result = str
    for item in what:
        if item.kind == String:
            result = result.removeFirst(item.s)
        elif item.kind == Char:
            result = result.removeFirst($(item.c))

func removePrefix*(str: var string, what: ValueArray) =
    # (only the first one that matches)
    for item in what:
        if item.kind == String:
            if str.startsWith(item.s):
                str.removePrefix(item.s)
                return
        elif item.kind == Char:
            let c = $(item.c)
            if str.startsWith(c):
                str.removePrefix(c)
                return

func removeSuffix*(str: var string, what: ValueArray) =
    # (only the first one that matches)
    for item in what:
        if item.kind == String:
            if str.endsWith(item.s):
                str.removeSuffix(item.s)
                return
        elif item.kind == Char:
            let c = $(item.c)
            if str.endsWith(c):
                str.removeSuffix(c)
                return

proc removeFirst*(arr: ValueArray, what: Value): ValueArray =
    if what.kind==Block:
        var to_remove = toHashSet(what.a)
        for v in arr:
            if to_remove.contains(v):
                to_remove.excl(v)
            else:
                result.add(v)
    else:
        var searching = true
        for v in arr:
            if searching and v==what:
                searching = false
            else:
                result.add(v)

proc removeFirstInstance*(arr: ValueArray, what: Value): ValueArray =
    var searching = true
    for v in arr:
        if searching and v==what:
            searching = false
        else:
            result.add(v)

proc removeAll*(arr: ValueArray, what: Value): ValueArray =
    if what.kind==Block:
        for v in arr:
            if not (v in what.a):
                result.add(v)
    else:
        for v in arr:
            if v!=what:
                result.add(v)

func removeByIndex*(arr: ValueArray, index: int): ValueArray =
    for i,v in arr:
        if i!=index:
            result.add(v)

func removeByIndex*(str: string, index: int): string =
    var runes = str.toRunes()
    if index >= 0 and index < runes.len:
        runes.delete(index)
    return $runes

proc keyOf(what: Value): string =
    ## the dictionary key given value corresponds to
    ## (just like with `get` & `set`)
    if what.kind in {String, Word, Literal}: what.s
    else: $(what)

proc removeFirst*(dict: ValueDict, what: Value, key: bool): ValueDict =
    let name = if key: keyOf(what) else: ""
    result = initOrderedTable[string,Value]()
    var searching = true
    for k,v in pairs(dict):
        if key:
            if searching and k==name:
                searching = false
            else:
                result[k] = v
        else:
            if searching and v==what:
                searching = false
            else:
                result[k] = v

proc removeAll*(dict: ValueDict, what: Value, key: bool): ValueDict =
    let name = if key: keyOf(what) else: ""
    result = initOrderedTable[string,Value]()
    for k,v in pairs(dict):
        if key:
            if k!=name:
                result[k] = v
        else:
            if v!=what:
                result[k] = v

func removeAll*(str: string, what: Value): string =
    if what.kind in {String, Literal, Word}:
        return str.replace(what.s)
    elif what.kind == Char:
        return str.replace($(what.c))
    else:
        result = str

        for item in what.a:
            if item.kind == String:
                result = result.replace(item.s)
            elif item.kind == Char:
                result = result.replace($(item.c))

## Remove all instances of some `instance` in `arr`
##
## Instead of removing items in A from every item in B,
## it removes blocks in A that are equal to B
## Pseudo-code example: `[1 2 3 [1 2] 4], [1 2]` -> `[1 2 3 4]`
## 
## Empowers `Collections/remove.instance` default behavior
proc removeAllInstances*(arr: ValueArray, instance: Value): ValueArray =
    if instance.kind == Block:
        for v in arr:
            if v != instance:
                result.add(v)

proc safeRepeat*(v: Value, times: int): ValueArray =
    result = newSeq[Value](times)
    for i in 0 ..< times:
        result[i] = copyValue(v)

proc safeCycle*(va: ValueArray, times: int): ValueArray =
    result = newSeq[Value](times * va.len)
    var o = 0
    for i in 0 ..< times:
        for e in va:
            result[o] = copyValue(e)
            inc o

proc isSorted*(s: ValueArray, ascending: bool = true): bool =
    if s.len == 0: return true
    var last = s[0]
    if ascending:
        for c in s:
            if c < last:
                return false
            last = c
    else:
        for c in s:
            if c > last:
                return false
            last = c
    return true

proc deduplicated*[T](s: openArray[T], isSorted: bool = false): seq[T] =
  if s.len > 0:
    if isSorted:
      var prev = s[0]
      result.add(prev)
      for i in 1..s.high:
        if s[i] != prev:
          prev = s[i]
          result.add(prev)
    else:
      when T is Value:
        # if all values are of kinds where equality simply means
        # "same kind & same content", we can use a hash table, instead
        # of comparing every item against all the ones we've already kept
        const hashableKinds = {Null, Logical, Char, String, Word, Literal,
                               Label, Attribute, AttributeLabel, Symbol}
        var hashable = true
        for itm in items(s):
          if itm.kind notin hashableKinds and not (itm.kind == Integer and itm.iKind == NormalInteger):
            hashable = false
            break
        if hashable:
          var seen = initTable[Value, bool](s.len)
          for itm in items(s):
            if not seen.hasKeyOrPut(itm, true): result.add(itm)
          return
      for itm in items(s):
        if not result.contains(itm): result.add(itm)

func prepend*(s: Value, t: Value, singleValue: static bool = false): ValueArray {.inline.} =
    ## Prepends `t` to `s`, and returning a `ValueArray`
    ##
    ## Note:
    ## - Use if `x.kind != Literal` in `builtin` functions
    ## - `s` and `t` must be a Block value

    let L1 = len(s.a)
    when not singleValue:
        let L2 = len(t.a)
        result = newSeq[Value](L1 + L2)
    else:
        result = newSeq[Value](L1 + 1)

    var cnt = 0
    when not singleValue:
        for i in t.a:
            result[cnt] = i
            inc cnt
    else:
        result[cnt] = t
        inc cnt

    for i in s.a:
        result[cnt] = i
        inc cnt

    setLen(result, cnt)

proc prependInPlace*(s: var Value, t: Value) {.inline.} =
    ## Prepends `t` to `s`, and changing `s` in-place
    ##
    ## Note:
    ## - Use if `x.kind == Literal`, in `builtin` functions
    ## - `s` and `t` values must be a Block value,
    ## - It doesn't return a new value, it modifies `s`

    var cnt = 0
    for i in t.a:
        s.a.insert(i, cnt)
        cnt += 1


proc inNestedBlock*(container: ValueArray, target: Value): bool =
    when not defined(WEB): checkNesting()

    for element in container:
        if element == target:
            return true
        if element.kind == Block:
            if element.a.inNestedBlock(target):
                return true
        
    return false
        

func asBytes*(v: Value, res: var VBinary): bool =
    ## get a byte (an :integer within 0..255) or a :binary,
    ## as something to look for in a :binary
    case v.kind:
        of Integer:
            if v.iKind == NormalInteger and v.i in 0..255:
                res = @[byte(v.i)]
                return true
        of Binary:
            res = v.n
            return true
        else:
            discard
    return false
