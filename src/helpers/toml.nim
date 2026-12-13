#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/toml.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import sequtils, strformat, sugar, tables, times
import extras/parsetoml

import vm/errors
import vm/values/value

#=======================================
# Methods
#=======================================

# TODO(Helpers/toml) Verify it's working properly & add missing types, if any
#  labels: helpers, enhancement, unit-test

proc tomlDate(date: TomlDate, time: TomlTime, zone = local()): DateTime =
    if date.day > getDaysInMonth(Month(date.month), date.year):
        Error_ParsingFailed("TOML", &"invalid date: {date.year:04}-{date.month:02}-{date.day:02}")

    dateTime(
        date.year, Month(date.month), MonthdayRange(date.day),
        time.hour, time.minute, time.second, time.subsecond,
        zone
    )

proc tomlDate(dt: TomlDateTime): DateTime =
    # without an offset, it's just our local time
    if not dt.shift: return tomlDate(dt.date, dt.time)

    let offset = initDuration(hours = dt.zoneHourShift, minutes = dt.zoneMinuteShift)
    let atUtc = tomlDate(dt.date, dt.time, utc())
    (if dt.isShiftPositive: atUtc - offset else: atUtc + offset).local()

proc tomlTime(time: TomlTime): string =
    result = &"{time.hour:02}:{time.minute:02}:{time.second:02}"
    if time.subsecond > 0:
        result &= &".{time.subsecond:09}"

proc parseTomlNode*(n: TomlValueRef): Value =
    case n.kind
        of TomlValueKind.String  : result = newString(n.stringVal)
        of TomlValueKind.Int     : result = newInteger(n.intVal)
        of TomlValueKind.Float   : result = newFloating(n.floatVal)
        of TomlValueKind.Bool    : result = newLogical(n.boolVal)
        of TomlValueKind.Datetime: result = newDate(tomlDate(n.dateTimeVal))
        of TomlValueKind.Date    : result = newDate(tomlDate(n.dateVal, TomlTime()))
        of TomlValueKind.Time    : result = newString(tomlTime(n.timeVal))
        of TomlValueKind.None    : result = VNULL
        of TomlValueKind.Array   : result = newBlock(n.arrayVal.map((x) => parseTomlNode(x)))
        of TomlValueKind.Table   : 
            var ret: ValueDict = initOrderedTable[string,Value]()
            for k,v in n.tableVal:
                ret[k] = parseTomlNode(v)

            result = newDictionary(ret)

proc parseTomlString*(src: string): Value =
    let node =
        try: parsetoml.parseString(src)
        except TomlError as e: Error_ParsingFailed("TOML", e.msg); nil
    parseTomlNode(node)

    