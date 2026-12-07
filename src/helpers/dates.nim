#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/dates.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import std/[math, times]

import vm/errors

import vm/values/custom/[vquantity, vrational]

import vm/values/printable
import vm/values/value

#=======================================
# Methods
#=======================================

proc dateDiff*(x: Value, y: Value): Value =
    ## the time between given dates, as a :quantity (in seconds)
    let diff = x.eobj[] - y.eobj[]
    let secs = diff.inSeconds
    let nsecs = (diff - initDuration(seconds=secs)).inNanoseconds
    if nsecs == 0:
        newQuantity(newInteger(secs), "s")
    else:
        newQuantity(newRational(toRational(int(secs)) + toRational(int(nsecs), 1_000_000_000)), "s")

proc dateShift*(x: Value, y: Value, op: string, sign: int): Value =
    ## given date, shifted by a time :quantity
    ## (days, weeks, months & years are calendar-aware,
    ## as with `after` & `before`)
    if unlikely(not (y.q =~ parseAtoms("s"))):
        Error_InvalidOperation(op, valueKind(x, withBigInfo=true), valueKind(y, withBigInfo=true))

    let amount = toFloat(y.q.original) * float(sign)
    if amount == trunc(amount):
        let n = int(amount)
        case $(y.q.atoms):
            of "day": return newDate(x.eobj[] + initTimeInterval(days=n))
            of "wk" : return newDate(x.eobj[] + initTimeInterval(weeks=n))
            of "mo" : return newDate(x.eobj[] + initTimeInterval(months=n))
            of "yr" : return newDate(x.eobj[] + initTimeInterval(years=n))
            else: discard

    let secs = toFloat(y.q.value) * float(sign)
    let whole = floor(secs)
    newDate(x.eobj[] + initDuration(seconds=int(whole), nanoseconds=int(round((secs - whole) * 1e9))))
