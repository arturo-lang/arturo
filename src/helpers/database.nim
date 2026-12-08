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

import sequtils, strutils

#import db_mysql as mysql
import extras/db_connector/sqlite3
import extras/db_connector/db_sqlite as sqlite

import vm/errors
import vm/values/[printable, value]
import vm/values/custom/[vbinary, vlogical]

#=======================================
# Types
#=======================================

type
    QueryResultKind* = enum
        EmptyQueryResult,
        ValidQueryResult

    QueryResult* = (QueryResultKind, ValueArray)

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

func openSqliteDb*(name: string): sqlite.DbConn =
    try:
        sqlite.open(name, "", "", "")
    except DbError as e:
        Error_DatabaseFailed("SQLite", e.msg); nil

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

proc execSqliteDb*(db: sqlite.DbConn, command: string, with: ValueArray = @[]): QueryResult =
    var ret: ValueArray

    try:
        # always let SQLite parse the statement & bind the parameters
        # (never paste them into the text: a `?` in a string literal
        # isn't a parameter)
        let ps = db.prepare(command)
        try:
            # exactly as many parameters as the statement takes:
            # neither missing nor extra ones (both are most likely mistakes)
            let count = int(bind_parameter_count(ps.PStmt))
            if with.len != count:
                raise newException(DbError, "Expected " & $(count) & " parameter(s), got " & $(with.len))
            for i in 0..<count:
                bindSqliteParam(ps, i+1, with[i])
            let stmt = ps.PStmt
            let cols = column_count(stmt)
            while step(stmt) == SQLITE_ROW:
                var row: ValueArray
                for col in 0..<cols:
                    row.add(sqliteColumn(stmt, col))
                ret.add(newBlock(row))
        finally:
            if finalize(ps.PStmt) != SQLITE_OK:
                dbError(db)
    except DbError as e:
        Error_DatabaseFailed("SQLite", e.msg)

    if ret.len>0 or command.toLowerAscii.contains("select"):
        result = (ValidQueryResult, ret)
    else:
        result = (EmptyQueryResult, ret)

proc execSqliteDb*(db: sqlite.DbConn, command: string, with: seq[string]): QueryResult =
    execSqliteDb(db, command, with.map(proc (s: string): Value = newString(s)))

proc execManySqliteDb*(db: sqlite.DbConn, commands: seq[string], with: ValueArray = @[]): QueryResult =
    var ret: ValueArray

    db.exec(sql"BEGIN")

    try:
        for command in commands:
            ret = concat(ret, execSqliteDb(db, command, with)[1])
    except CatchableError:
        # don't leave the transaction open: everything after it
        # would end up in it - & never be committed
        discard db.tryExec(sql"ROLLBACK")
        raise

    db.exec(sql"COMMIT")

    result = (EmptyQueryResult, ret)

func getLastIdSqliteDb*(db: sqlite.DbConn): int64 = 
    last_insert_rowid(db)

func closeSqliteDb*(db: sqlite.DbConn) =
    sqlite.close(db)
