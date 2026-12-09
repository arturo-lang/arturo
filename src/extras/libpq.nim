#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: extras/libpq.nim
#=======================================================

## A thin wrapper around libpq (PostgreSQL's client library):
## just what we need of it
##
## Nothing is linked: the functions are taken from an
## already-loaded library (see: `bindLibpq`)

#=======================================
# Libraries
#=======================================

import dynlib

#=======================================
# Types
#=======================================

type
    PGconn* = pointer
    PGresult* = pointer
    Oid* = uint32

    NoticeProcessor* = proc (arg: pointer, message: cstring) {.cdecl.}

    Libpq* = object
        connectdb*          : proc (conninfo: cstring): PGconn {.cdecl, gcsafe.}
        status*             : proc (conn: PGconn): cint {.cdecl, gcsafe.}
        errorMessage*       : proc (conn: PGconn): cstring {.cdecl, gcsafe.}
        finish*             : proc (conn: PGconn) {.cdecl, gcsafe.}
        exec*               : proc (conn: PGconn, command: cstring): PGresult {.cdecl, gcsafe.}
        execParams*         : proc (conn: PGconn, command: cstring, nParams: cint, paramTypes: ptr Oid,
                                    paramValues: ptr cstring, paramLengths: ptr cint, paramFormats: ptr cint,
                                    resultFormat: cint): PGresult {.cdecl, gcsafe.}
        resultStatus*       : proc (res: PGresult): cint {.cdecl, gcsafe.}
        resultErrorMessage* : proc (res: PGresult): cstring {.cdecl, gcsafe.}
        ntuples*            : proc (res: PGresult): cint {.cdecl, gcsafe.}
        nfields*            : proc (res: PGresult): cint {.cdecl, gcsafe.}
        fname*              : proc (res: PGresult, col: cint): cstring {.cdecl, gcsafe.}
        ftype*              : proc (res: PGresult, col: cint): Oid {.cdecl, gcsafe.}
        getvalue*           : proc (res: PGresult, row, col: cint): cstring {.cdecl, gcsafe.}
        getisnull*          : proc (res: PGresult, row, col: cint): cint {.cdecl, gcsafe.}
        cmdTuples*          : proc (res: PGresult): cstring {.cdecl, gcsafe.}
        clear*              : proc (res: PGresult) {.cdecl, gcsafe.}
        transactionStatus*  : proc (conn: PGconn): cint {.cdecl, gcsafe.}
        unescapeBytea*      : proc (strtext: cstring, retbuflen: ptr csize_t): ptr UncheckedArray[uint8] {.cdecl, gcsafe.}
        freemem*            : proc (p: pointer) {.cdecl, gcsafe.}
        setNoticeProcessor* : proc (conn: PGconn, processor: NoticeProcessor, arg: pointer): NoticeProcessor {.cdecl, gcsafe.}

#=======================================
# Constants
#=======================================

const
    CONNECTION_OK*      = cint(0)

    PGRES_EMPTY_QUERY*  = cint(0)
    PGRES_COMMAND_OK*   = cint(1)
    PGRES_TUPLES_OK*    = cint(2)

    PQTRANS_IDLE*       = cint(0)
    PQTRANS_INERROR*    = cint(3)

    # type OIDs (see: pg_type)
    BOOLOID*            = Oid(16)
    BYTEAOID*           = Oid(17)
    INT8OID*            = Oid(20)
    INT2OID*            = Oid(21)
    INT4OID*            = Oid(23)
    OIDOID*             = Oid(26)
    FLOAT4OID*          = Oid(700)
    FLOAT8OID*          = Oid(701)
    NUMERICOID*         = Oid(1700)

#=======================================
# Methods
#=======================================

proc bindLibpq*(pq: var Libpq, lib: LibHandle): string =
    ## take every function we need from given (loaded) library;
    ## returns the name of the first one missing - if any
    template load(field: untyped, name: string) =
        let address = lib.symAddr(name)
        if address.isNil: return name
        pq.field = cast[typeof(pq.field)](address)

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

    return ""
