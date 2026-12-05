#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/csv.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import parsecsv, streams, tables

import vm/errors
import vm/values/value

#=======================================
# Methods
#=======================================

proc parseCsv(input: string, withHeaders: bool, withDelimiter: char): Value =
    var x: CsvParser
    var s = newStringStream(input)

    var rows: ValueArray

    if not withHeaders:
        open(x, s, "input", separator=withDelimiter)
        while readRow(x):
            var row: ValueArray

            for val in items(x.row):
                row.add(newString(val))

            rows.add(newBlock(row))
    else:
        open(x, s, "input", separator=withDelimiter)
        readHeaderRow(x)
        while readRow(x):
            var row: ValueDict = initOrderedTable[string,Value]()

            for col in items(x.headers):
                row[col] = newString(x.rowEntry(col))

            rows.add(newDictionary(row))

    return newBlock(rows)

proc parseCsvInput*(input: string, withHeaders: bool = false, withDelimiter: char = ','): Value =
    try:
        parseCsv(input, withHeaders, withDelimiter)
    except CsvError as e:
        Error_ParsingFailed("CSV", e.msg); nil
