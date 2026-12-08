#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/database.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import sequtils, tables, times

#import db_mysql as mysql
import extras/db_connector/sqlite3
import extras/db_connector/db_sqlite as sqlite

import vm/errors
import vm/values/[printable, value]
import vm/values/custom/[vbinary, vlogical]

#=======================================
# Methods
#=======================================

# TODO(Helpers/database) Re-add MySQL-related helper functions
#  Apparently, we already have MySQL support for the core helper function - as with Sqlite. Why are they not in? Was it because of the extra dependencies?
#  This has to be resolved at some point.
#  labels: helpers, 3rd-party, enhancement, cleanup

#-----------------------
# MySQL
#-----------------------

# func openMysqlDb*(name: string, 
#                   server: string = "localhost", 
#                   username: string = "", 
#                   password: string = ""): mysql.DbConn =
#     mysql.open(server, username, password, name)

# func execMysqlDb*(db: mysql.DbConn, command: string) =
#     db.exec(sql(command))

# func closeMysqlDb*(dbObj: mysql.DbConn) =
#     mysql.close(dbObj)

#-----------------------
# SQLite
#-----------------------

proc openSqliteDb*(name: string, readonly = false, create = true, timeout = 5000, strict = false): sqlite.DbConn =
    var flags = if readonly: SQLITE_OPEN_READONLY else: SQLITE_OPEN_READWRITE
    if create and not readonly:
        flags = flags or SQLITE_OPEN_CREATE

    if open_v2(name.cstring, result, int32(flags), nil) != SQLITE_OK:
        let reason = $(errmsg(result))
        discard sqlite3.close(result)
        Error_DatabaseFailed("SQLite", reason)

    # wait for a locked database (e.g. another process writing to it),
    # instead of failing right away with "database is locked"
    discard busy_timeout(result, int32(timeout))

    # enforce FOREIGN KEY constraints (SQLite ignores them by default)
    if strict:
        var failure: cstring
        if exec(result, "PRAGMA foreign_keys = ON", nil, nil, failure) != SQLITE_OK:
            if not failure.isNil: free(failure)
            let reason = $(errmsg(result))
            discard sqlite3.close(result)
            Error_DatabaseFailed("SQLite", reason)

proc bindSqliteParam(ps: SqlPrepared, idx: int, v: Value) =
    # bind each value with its actual type - not as text
    # (otherwise, e.g. `5 > 9` would be true: text > numbers)
    case v.kind:
        of Null:
            ps.bindNull(idx)
        of Logical:
            if v.b == True: ps.bindParam(idx, 1)
            elif v.b == False: ps.bindParam(idx, 0)
            else: ps.bindNull(idx)
        of Integer:
            if v.iKind == NormalInteger: ps.bindParam(idx, v.i)
            else: ps.bindParam(idx, $(v))
        of Floating:
            ps.bindParam(idx, v.f)
        of Binary:
            ps.bindParam(idx, v.n)
        of Date:
            # ISO-8601: what SQLite's date & time functions understand
            ps.bindParam(idx, v.eobj[].format("yyyy-MM-dd'T'HH:mm:sszzz"))
        else:
            ps.bindParam(idx, $(v))

proc sqliteColumn(stmt: PStmt, col: int32): Value =
    # each value with its actual type - not as text
    case column_type(stmt, col):
        of SQLITE_INTEGER:
            newInteger(column_int64(stmt, col))
        of SQLITE_FLOAT:
            newFloating(column_double(stmt, col))
        of SQLITE_BLOB:
            var bytes = newSeq[Byte](column_bytes(stmt, col))
            if bytes.len > 0:
                copyMem(addr bytes[0], column_blob(stmt, col), bytes.len)
            newBinary(bytes)
        of SQLITE_NULL:
            VNULL
        else:
            newString($(column_text(stmt, col)))

proc prepareSqliteStmt(db: sqlite.DbConn, command: string): PStmt =
    var tail: cstring
    if prepare_v2(db, command.cstring, command.len.cint, result, addr tail) != SQLITE_OK:
        discard finalize(result)
        dbError(db)

    # one statement at a time: anything after it (other than
    # whitespace or comments) would be silently ignored
    if not tail.isNil and tail[0] != '\0':
        var next: PStmt
        let rc = prepare_v2(db, tail, -1, next, nil)
        discard finalize(next)
        if rc != SQLITE_OK or not next.isNil:
            discard finalize(result)
            raise newException(DbError, "Only one statement at a time (for many, use .script)")

proc execSqliteDb*(db: sqlite.DbConn, command: string, with: ValueArray = @[], named: ValueDict = nil, asDict = false): ValueArray =
    var ret: ValueArray

    try:
        # always let SQLite parse the statement & bind the parameters
        # (never paste them into the text: a `?` in a string literal
        # isn't a parameter)
        let ps = SqlPrepared(prepareSqliteStmt(db, command))
        try:
            # exactly as many parameters as the statement takes:
            # neither missing nor extra ones (both are most likely mistakes)
            let count = int(bind_parameter_count(ps.PStmt))
            let given = if named.isNil: with.len else: named.len
            if given != count:
                raise newException(DbError, "Expected " & $(count) & " parameter(s), got " & $(given))
            if named.isNil:
                for i in 0..<count:
                    bindSqliteParam(ps, i+1, with[i])
            else:
                # named parameters (:name, @name or $name), from a dictionary
                for i in 1..count:
                    let name = bind_parameter_name(ps.PStmt, int32(i))
                    if name.isNil:
                        raise newException(DbError, "Unnamed parameter (?) - use a block for these, not a dictionary")
                    let key = ($(name))[1..^1]
                    if not named.hasKey(key):
                        raise newException(DbError, "Missing parameter: " & key)
                    bindSqliteParam(ps, i, named[key])
            let stmt = ps.PStmt
            let cols = column_count(stmt)
            while step(stmt) == SQLITE_ROW:
                if asDict:
                    # rows as dictionaries, by column name
                    var row = newOrderedTable[string,Value]()
                    for col in 0..<cols:
                        row[$(column_name(stmt, col))] = sqliteColumn(stmt, col)
                    ret.add(newDictionary(row))
                else:
                    var row: ValueArray
                    for col in 0..<cols:
                        row.add(sqliteColumn(stmt, col))
                    ret.add(newBlock(row))
        finally:
            if finalize(ps.PStmt) != SQLITE_OK:
                dbError(db)
    except DbError as e:
        Error_DatabaseFailed("SQLite", e.msg)

    # always the rows - even if there are none
    # (or if the statement doesn't return any)
    result = ret

proc execSqliteDb*(db: sqlite.DbConn, command: string, with: seq[string]): ValueArray =
    execSqliteDb(db, command, with.map(proc (s: string): Value = newString(s)))

proc execScriptSqliteDb*(db: sqlite.DbConn, script: string) =
    # many statements at once (e.g. a schema), without parameters
    var failure: cstring
    if exec(db, script.cstring, nil, nil, failure) != SQLITE_OK:
        let reason = if failure.isNil: $(errmsg(db)) else: $(failure)
        if not failure.isNil: free(failure)
        Error_DatabaseFailed("SQLite", reason)

proc execManySqliteDb*(db: sqlite.DbConn, commands: seq[string], with: ValueArray = @[], named: ValueDict = nil): ValueArray =
    var ret: ValueArray

    db.exec(sql"BEGIN")

    try:
        for command in commands:
            ret = concat(ret, execSqliteDb(db, command, with, named))
    except CatchableError:
        # don't leave the transaction open: everything after it
        # would end up in it - & never be committed
        discard db.tryExec(sql"ROLLBACK")
        raise

    db.exec(sql"COMMIT")

    result = ret

proc runSqliteDb(db: sqlite.DbConn, command: string) =
    var failure: cstring
    if exec(db, command.cstring, nil, nil, failure) != SQLITE_OK:
        let reason = if failure.isNil: $(errmsg(db)) else: $(failure)
        if not failure.isNil: free(failure)
        Error_DatabaseFailed("SQLite", reason)

proc beginSqliteDb*(db: sqlite.DbConn, immediate = false) =
    # no nested transactions: an inner COMMIT would commit the outer one too
    if get_autocommit(db) == 0:
        Error_DatabaseFailed("SQLite", "already in a transaction")
    runSqliteDb(db, if immediate: "BEGIN IMMEDIATE" else: "BEGIN")

proc commitSqliteDb*(db: sqlite.DbConn) =
    if get_autocommit(db) == 0:
        try:
            runSqliteDb(db, "COMMIT")
        except CatchableError:
            # never leave it open (e.g. a deferred foreign key violation)
            discard db.tryExec(sql"ROLLBACK")
            raise

proc rollbackSqliteDb*(db: sqlite.DbConn) =
    if get_autocommit(db) == 0:
        discard db.tryExec(sql"ROLLBACK")

func getLastIdSqliteDb*(db: sqlite.DbConn): int64 = 
    last_insert_rowid(db)

func getChangesSqliteDb*(db: sqlite.DbConn): int =
    int(changes(db))

func closeSqliteDb*(db: sqlite.DbConn) =
    sqlite.close(db)
