#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/postgres.nim
#=======================================================

## PostgreSQL support, through libpq.
##
## libpq is *not* linked: it's looked for (& loaded) only the
## first time a PostgreSQL database is opened - so that Arturo
## itself doesn't depend on it.

#=======================================
# Libraries
#=======================================

import dynlib, math, os, strutils, tables, times

import helpers/ffi

import vm/errors
import vm/values/[printable, value]
import vm/values/custom/[vbinary, vlogical]

#=======================================
# Types
#=======================================

type
    PGconn = pointer
    PGresult = pointer
    Oid = uint32

    NoticeProcessor = proc (arg: pointer, message: cstring) {.cdecl.}

    Libpq = object
        connectdb           : proc (conninfo: cstring): PGconn {.cdecl, gcsafe.}
        status              : proc (conn: PGconn): cint {.cdecl, gcsafe.}
        errorMessage        : proc (conn: PGconn): cstring {.cdecl, gcsafe.}
        finish              : proc (conn: PGconn) {.cdecl, gcsafe.}
        exec                : proc (conn: PGconn, command: cstring): PGresult {.cdecl, gcsafe.}
        execParams          : proc (conn: PGconn, command: cstring, nParams: cint, paramTypes: ptr Oid,
                                    paramValues: ptr cstring, paramLengths: ptr cint, paramFormats: ptr cint,
                                    resultFormat: cint): PGresult {.cdecl, gcsafe.}
        resultStatus        : proc (res: PGresult): cint {.cdecl, gcsafe.}
        resultErrorMessage  : proc (res: PGresult): cstring {.cdecl, gcsafe.}
        ntuples             : proc (res: PGresult): cint {.cdecl, gcsafe.}
        nfields             : proc (res: PGresult): cint {.cdecl, gcsafe.}
        fname               : proc (res: PGresult, col: cint): cstring {.cdecl, gcsafe.}
        ftype               : proc (res: PGresult, col: cint): Oid {.cdecl, gcsafe.}
        getvalue            : proc (res: PGresult, row, col: cint): cstring {.cdecl, gcsafe.}
        getisnull           : proc (res: PGresult, row, col: cint): cint {.cdecl, gcsafe.}
        cmdTuples           : proc (res: PGresult): cstring {.cdecl, gcsafe.}
        clear               : proc (res: PGresult) {.cdecl, gcsafe.}
        transactionStatus   : proc (conn: PGconn): cint {.cdecl, gcsafe.}
        unescapeBytea       : proc (strtext: cstring, retbuflen: ptr csize_t): ptr UncheckedArray[uint8] {.cdecl, gcsafe.}
        freemem             : proc (p: pointer) {.cdecl, gcsafe.}
        setNoticeProcessor  : proc (conn: PGconn, processor: NoticeProcessor, arg: pointer): NoticeProcessor {.cdecl, gcsafe.}

#=======================================
# Constants
#=======================================

const
    Engine = "PostgreSQL"

    CONNECTION_OK       = cint(0)

    PGRES_EMPTY_QUERY   = cint(0)
    PGRES_COMMAND_OK    = cint(1)
    PGRES_TUPLES_OK     = cint(2)

    PQTRANS_IDLE        = cint(0)
    PQTRANS_INERROR     = cint(3)

    # type OIDs (see: pg_type)
    BOOLOID             = Oid(16)
    BYTEAOID            = Oid(17)
    INT8OID             = Oid(20)
    INT2OID             = Oid(21)
    INT4OID             = Oid(23)
    OIDOID              = Oid(26)
    FLOAT4OID           = Oid(700)
    FLOAT8OID           = Oid(701)
    NUMERICOID          = Oid(1700)

#=======================================
# Variables
#=======================================

var
    pq: Libpq
    pqLoaded = false

#=======================================
# Helpers
#=======================================

proc libpqCandidates(): seq[string] =
    # a specific one, if given
    if (let custom = getEnv("ARTURO_LIBPQ"); custom != ""):
        result.add(custom)

    # the system's (libpq.so.5, libpq.dylib, libpq.dll, ...)
    result.add("pq")

    # ...or where the usual installations put it
    when defined(macosx):
        for prefix in ["/opt/homebrew", "/usr/local"]:
            result.add(prefix & "/opt/libpq/lib/libpq.dylib")
            for version in countdown(18, 14):
                result.add(prefix & "/opt/postgresql@" & $version & "/lib/libpq.dylib")
                result.add(prefix & "/opt/postgresql@" & $version & "/lib/postgresql/libpq.dylib")
        result.add("/Applications/Postgres.app/Contents/Versions/latest/lib/libpq.dylib")
    elif defined(windows):
        for version in countdown(18, 14):
            result.add("C:/Program Files/PostgreSQL/" & $version & "/bin/libpq.dll")

proc ignoreNotice(arg: pointer, message: cstring) {.cdecl.} =
    # notices (e.g. "table already exists, skipping")
    # are not errors: don't print them
    discard

proc loadLibpq() =
    if pqLoaded: return

    var lib: (string, LibHandle)
    try:
        lib = loadNativeLibrary(libpqCandidates())
    except CatchableError:
        Error_DatabaseFailed(Engine, "libpq (PostgreSQL's client library) not found - please install it" &
                                     " (or set ARTURO_LIBPQ to its path)")

    template load(field: untyped, name: string) =
        pq.field = cast[typeof(pq.field)](nativeSymbol(lib, name))

    load(connectdb, "PQconnectdb")
    load(status, "PQstatus")
    load(errorMessage, "PQerrorMessage")
    load(finish, "PQfinish")
    load(exec, "PQexec")
    load(execParams, "PQexecParams")
    load(resultStatus, "PQresultStatus")
    load(resultErrorMessage, "PQresultErrorMessage")
    load(ntuples, "PQntuples")
    load(nfields, "PQnfields")
    load(fname, "PQfname")
    load(ftype, "PQftype")
    load(getvalue, "PQgetvalue")
    load(getisnull, "PQgetisnull")
    load(cmdTuples, "PQcmdTuples")
    load(clear, "PQclear")
    load(transactionStatus, "PQtransactionStatus")
    load(unescapeBytea, "PQunescapeBytea")
    load(freemem, "PQfreemem")
    load(setNoticeProcessor, "PQsetNoticeProcessor")

    pqLoaded = true

proc cleanMessage(msg: cstring): string =
    result = strip($(msg))
    if result.startsWith("ERROR:"):
        result = strip(result[6..^1])

proc failWith(res: PGresult, db: PGconn) =
    let reason = if res.isNil: cleanMessage(pq.errorMessage(db))
                 else: cleanMessage(pq.resultErrorMessage(res))
    if not res.isNil: pq.clear(res)
    Error_DatabaseFailed(Engine, reason)

proc runPostgresDb(db: PGconn, command: string) =
    # one or more commands, without parameters - or results
    let res = pq.exec(db, command.cstring)
    if res.isNil or pq.resultStatus(res) notin [PGRES_COMMAND_OK, PGRES_TUPLES_OK, PGRES_EMPTY_QUERY]:
        failWith(res, db)
    pq.clear(res)

proc isIdentStart(c: char): bool {.inline.} = c in {'a'..'z', 'A'..'Z', '_'}
proc isIdentChar(c: char): bool {.inline.} = c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc rewriteParams*(command: string, named: bool): tuple[sql: string, names: seq[string], native: bool] =
    ## turn Arturo-style parameters (`?`, or `:name` - when `named`)
    ## into PostgreSQL ones ($1, $2, ...) - leaving everything in
    ## string literals, quoted identifiers & comments as it is
    ## (a statement that already uses $1, $2, ... is left alone)
    var i = 0
    let n = command.len
    var sql = newStringOfCap(n + 8)
    var names: seq[string]
    var positional = 0

    proc dollarTag(at: int): int =
        # the end of a $tag$ (or $$) starting at `at` - or 0
        var j = at + 1
        if j < n and not isIdentStart(command[j]) and command[j] != '$':
            return 0
        while j < n and isIdentChar(command[j]):
            j += 1
        if j < n and command[j] == '$': j else: 0

    template copyUntil(stop: string) =
        let found = command.find(stop, i)
        let upto = if found < 0: n else: found + stop.len
        sql.add(command[i..<upto])
        i = upto

    while i < n:
        let c = command[i]
        if c == '\'':
            # string literal - E'...' ones with backslash escapes
            let escapes = i > 0 and command[i-1] in {'E', 'e'} and (i < 2 or not isIdentChar(command[i-2]))
            var j = i + 1
            while j < n:
                if escapes and command[j] == '\\':
                    j += 2
                elif command[j] == '\'' and j + 1 < n and command[j+1] == '\'':
                    j += 2
                elif command[j] == '\'':
                    break
                else:
                    j += 1
            let upto = min(j + 1, n)
            sql.add(command[i..<upto])
            i = upto
        elif c == '"':
            # quoted identifier
            let found = command.find('"', i + 1)
            let upto = if found < 0: n else: found + 1
            sql.add(command[i..<upto])
            i = upto
        elif c == '-' and i + 1 < n and command[i+1] == '-':
            copyUntil("\n")
        elif c == '/' and i + 1 < n and command[i+1] == '*':
            copyUntil("*/")
        elif c == '$' and i + 1 < n and command[i+1] in {'0'..'9'}:
            # native parameters: nothing to rewrite
            return (command, newSeq[string](), true)
        elif c == '$' and dollarTag(i) > 0:
            # dollar-quoted string: $$...$$ or $tag$...$tag$
            let tag = command[i..dollarTag(i)]
            let found = command.find(tag, i + tag.len)
            let upto = if found < 0: n else: found + tag.len
            sql.add(command[i..<upto])
            i = upto
        elif c == ':' and i + 1 < n and command[i+1] == ':':
            # a cast: x::int
            sql.add("::")
            i += 2
        elif c == ':' and named and i + 1 < n and isIdentStart(command[i+1]):
            var j = i + 1
            while j < n and isIdentChar(command[j]):
                j += 1
            let name = command[i+1..<j]
            var idx = names.find(name)
            if idx < 0:
                names.add(name)
                idx = names.len - 1
            sql.add("$" & $(idx + 1))
            i = j
        elif c == '?' and not named:
            positional += 1
            sql.add("$" & $positional)
            i += 1
        else:
            sql.add(c)
            i += 1

    if not named:
        names = newSeq[string](positional)

    (sql, names, false)

proc pgParam(v: Value, binary: var bool, typ: var Oid): string =
    # everything as text, except for binary data - with its type 
    # for numbers, logicals & binary data (for strings, dates, etc
    # PostgreSQL figures out the type, from where they're used)
    binary = false
    typ = Oid(0)
    case v.kind:
        of Logical:
            typ = BOOLOID
            if v.b == True: "t" else: "f"
        of Integer:
            typ = if v.iKind == NormalInteger: INT8OID else: NUMERICOID
            $(v)
        of Floating:
            typ = FLOAT8OID
            if v.f.isNaN: "NaN"
            elif v.f == Inf: "Infinity"
            elif v.f == NegInf: "-Infinity"
            else: $(v.f)
        of Binary:
            binary = true
            typ = BYTEAOID
            var s = newString(v.n.len)
            if v.n.len > 0: copyMem(addr s[0], unsafeAddr v.n[0], v.n.len)
            s
        of Date:
            v.eobj[].format("yyyy-MM-dd'T'HH:mm:sszzz")
        of String:
            v.s
        else:
            $(v)

proc isNullParam(v: Value): bool {.inline.} =
    v.kind == Null or (v.kind == Logical and v.b == Maybe)

proc pgColumn(res: PGresult, row, col: cint, typ: Oid): Value =
    # each value with its actual type - not as text
    if pq.getisnull(res, row, col) != 0:
        return VNULL

    let s = $(pq.getvalue(res, row, col))
    case typ:
        of BOOLOID:
            newLogical(s == "t")
        of INT2OID, INT4OID, INT8OID, OIDOID:
            newInteger(s)
        of FLOAT4OID, FLOAT8OID:
            case s:
                of "NaN": newFloating(NaN)
                of "Infinity": newFloating(Inf)
                of "-Infinity": newFloating(NegInf)
                else: newFloating(parseFloat(s))
        of NUMERICOID:
            if s.contains({'.', 'e', 'E', 'N', 'I'}):
                try: newFloating(parseFloat(s))
                except ValueError: newString(s)
            else:
                newInteger(s)
        of BYTEAOID:
            var length: csize_t
            let bytes = pq.unescapeBytea(s.cstring, addr length)
            if bytes.isNil:
                Error_DatabaseFailed(Engine, "invalid binary data")
            var data = newSeq[Byte](int(length))
            if length > 0:
                copyMem(addr data[0], bytes, int(length))
            pq.freemem(bytes)
            newBinary(data)
        else:
            newString(s)

#=======================================
# Methods
#=======================================

proc openPostgresDb*(conninfo: string, readonly = false, timeout = -1): pointer =
    ## connect to a PostgreSQL server, given a connection string:
    ## either a URI (postgres://user:pass@host:port/db?...) or
    ## "key=value ..." pairs (host=... dbname=...)
    loadLibpq()

    let db = pq.connectdb(conninfo.cstring)
    if db.isNil:
        Error_DatabaseFailed(Engine, "couldn't connect (out of memory)")
    if pq.status(db) != CONNECTION_OK:
        let reason = cleanMessage(pq.errorMessage(db))
        pq.finish(db)
        Error_DatabaseFailed(Engine, reason)

    discard pq.setNoticeProcessor(db, ignoreNotice, nil)

    try:
        # any write is an error
        if readonly:
            runPostgresDb(db, "SET default_transaction_read_only = on")
        # don't wait forever for a locked row/table
        if timeout >= 0:
            runPostgresDb(db, "SET lock_timeout = " & $(timeout))
    except CatchableError:
        pq.finish(db)
        raise

    db

proc execPostgresDb*(db: pointer, command: string, with: ValueArray = @[], named: ValueDict = nil, asDict = false): tuple[rows: ValueArray, changes: int, returnsRows: bool] =
    ## execute one statement - with the given parameters (if any) -
    ## and return the rows, along with the number of rows changed
    ## (& whether the statement returns any rows at all, e.g. a SELECT,
    ## or not, e.g. an INSERT)
    var sql = command
    var args: ValueArray

    if with.len > 0 or not named.isNil:
        let (rewritten, names, native) = rewriteParams(command, not named.isNil)
        sql = rewritten
        if native:
            # $1, $2, ...: PostgreSQL itself checks them
            if named.isNil: args = with
            else: Error_DatabaseFailed(Engine, "$1, $2, ... parameters take a block, not a dictionary")
        elif named.isNil:
            if names.len != with.len:
                Error_DatabaseFailed(Engine, "Expected " & $(names.len) & " parameter(s), got " & $(with.len))
            args = with
        else:
            if names.len != named.len:
                Error_DatabaseFailed(Engine, "Expected " & $(names.len) & " parameter(s), got " & $(named.len))
            for name in names:
                if not named.hasKey(name):
                    Error_DatabaseFailed(Engine, "Missing parameter: " & name)
                args.add(named[name])

    # parameters: as text, except for binary data
    var texts = newSeq[string](args.len)
    var values = newSeq[cstring](args.len)
    var lengths = newSeq[cint](args.len)
    var formats = newSeq[cint](args.len)
    var types = newSeq[Oid](args.len)
    for i, arg in args:
        if isNullParam(arg):
            values[i] = nil
        else:
            var binary: bool
            texts[i] = pgParam(arg, binary, types[i])
            values[i] = if texts[i].len == 0: cstring("") else: cast[cstring](addr texts[i][0])
            lengths[i] = cint(texts[i].len)
            formats[i] = if binary: 1 else: 0

    let res = pq.execParams(db, sql.cstring, cint(args.len), 
                            (if args.len > 0: addr types[0] else: nil),
                            (if args.len > 0: addr values[0] else: nil),
                            (if args.len > 0: addr lengths[0] else: nil),
                            (if args.len > 0: addr formats[0] else: nil),
                            0)

    if res.isNil:
        failWith(res, db)

    case pq.resultStatus(res):
        of PGRES_TUPLES_OK:
            result.returnsRows = true
            let rows = pq.ntuples(res)
            let cols = pq.nfields(res)
            var colTypes = newSeq[Oid](cols)
            var names = newSeq[string](cols)
            for col in 0..<cols:
                colTypes[col] = pq.ftype(res, col)
                names[col] = $(pq.fname(res, col))
            for row in 0..<rows:
                if asDict:
                    var d = newOrderedTable[string,Value]()
                    for col in 0..<cols:
                        d[names[col]] = pgColumn(res, row, col, colTypes[col])
                    result.rows.add(newDictionary(d))
                else:
                    var r: ValueArray
                    for col in 0..<cols:
                        r.add(pgColumn(res, row, col, colTypes[col]))
                    result.rows.add(newBlock(r))
        of PGRES_COMMAND_OK, PGRES_EMPTY_QUERY:
            discard
        else:
            failWith(res, db)

    # e.g. "3" for an UPDATE of 3 rows - or "" (for anything else)
    let changed = $(pq.cmdTuples(res))
    result.changes = if changed.len > 0: parseInt(changed) else: 0

    pq.clear(res)

proc execScriptPostgresDb*(db: pointer, script: string) =
    ## many statements at once (e.g. a schema), without parameters
    runPostgresDb(db, script)

proc getLastIdPostgresDb*(db: pointer): Value =
    ## the id of the last row inserted - in this session
    ## (i.e. the last value of a SERIAL/IDENTITY column)
    let res = pq.exec(db, "SELECT lastval()")
    if res.isNil or pq.resultStatus(res) != PGRES_TUPLES_OK:
        if not res.isNil: pq.clear(res)
        Error_DatabaseFailed(Engine, "no id generated yet - for tables without a SERIAL/IDENTITY column, use: INSERT ... RETURNING")
    result = pgColumn(res, 0, 0, pq.ftype(res, 0))
    pq.clear(res)

proc beginPostgresDb*(db: pointer) =
    # no nested transactions: an inner COMMIT would commit the outer one too
    if pq.transactionStatus(db) != PQTRANS_IDLE:
        Error_DatabaseFailed(Engine, "already in a transaction")
    runPostgresDb(db, "BEGIN")

proc rollbackPostgresDb*(db: pointer) =
    if pq.transactionStatus(db) != PQTRANS_IDLE:
        let res = pq.exec(db, "ROLLBACK")
        if not res.isNil: pq.clear(res)

proc commitPostgresDb*(db: pointer) =
    case pq.transactionStatus(db):
        of PQTRANS_IDLE:
            # e.g. a manual COMMIT/ROLLBACK, inside it
            discard
        of PQTRANS_INERROR:
            # a statement already failed (& the error was caught):
            # COMMIT would silently roll everything back
            rollbackPostgresDb(db)
            Error_DatabaseFailed(Engine, "transaction rolled back: a statement in it failed")
        else:
            try:
                runPostgresDb(db, "COMMIT")
            except CatchableError:
                rollbackPostgresDb(db)
                raise

proc closePostgresDb*(db: pointer) =
    pq.finish(db)
