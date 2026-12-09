#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Databases.nim
#=======================================================

## The main Databases module 
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

import vm/lib

when not defined(WEB):
    import vm/exec
    import sequtils
    
    import helpers/database
    import helpers/postgres
    import vm/errors

    import helpers/stores

#=======================================
# Definitions
#=======================================

# TODO(Databases) Add support for IndexedDB
#  Currently, the only supported database is Sqlite. Obviously, this would be only for Web/JS builds.
#  labels: library,enhancement,web

# TODO(Databases) Add support for MySQL
#  Currently, the only supported database is Sqlite
#  labels: library,enhancement

# TODO(Databases) Add support for MongoDB
#  Currently, the only supported database is Sqlite
#  labels: library,enhancement

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    builtinWhen not defined(WEB), "close",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "close given database",
        args        = {
            "database"  : {Database}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            db: database "my.db"    ; opens an SQLite database named 'my.db'

            print query db "SELECT * FROM users"

            close db            ; and close it
        """:
            #=======================================================
            # closing twice is fine
            if x.dbKind == SqliteDatabase and not x.sqlitedb.isNil:
                closeSqliteDb(x.sqlitedb)
                x.sqlitedb = nil
            elif x.dbKind == PostgresDatabase and not x.pgdb.isNil:
                closePostgresDb(x.pgdb)
                x.pgdb = nil
            # elif x.dbKind == MysqlDatabase:
            #     closeMysqlDb(x.mysqldb)

    builtinWhen not defined(WEB), "database",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "opens a new database connection and returns database",
        args        = {
            "name"  : {String}
        },
        attrs       = {
            "sqlite": ({Logical},"support for SQLite databases"),
            "mysql" : ({Logical},"support for MySQL databases (not available yet)"),
            "postgres": ({Logical},"connect to a PostgreSQL server, given a connection string (needs libpq, looked for only when used)"),
            "readonly": ({Logical},"open it read-only: any write is an error"),
            "existing": ({Logical},"the database has to exist already (instead of being created)"),
            "timeout": ({Integer,Quantity},"how long to wait for a locked database: in milliseconds, or as a time quantity (default: 5 seconds)"),
            "strict": ({Logical},"enforce foreign key constraints")
        },
        returns     = {Database},
        example     = """
            db: database "my.db"    ; opens an SQLite database named 'my.db'
                                    ; (or creates it, if it doesn't exist)
            ..........
            ; open an existing database, only for reading
            db: database.readonly "my.db"
            ..........
            ; wait for up to 10 seconds, if another process
            ; is writing to it - and enforce foreign keys
            db: database.strict .timeout: 10`s "my.db"
            ..........
            ; connect to a PostgreSQL server
            ; (needs libpq: PostgreSQL's client library)
            db: database.postgres "postgres://user:password@localhost/shop"

            ; and use it exactly the same way
            print query db .with: [18] "SELECT * FROM users WHERE age > ?"
        """:
            #=======================================================
            # SQLite is the only one supported for now
            # (`.mysql` used to be accepted, but did nothing at all)
            discard hadAttr("sqlite")
            if hadAttr("mysql"):
                Error_DatabaseFailed("MySQL", "not supported yet")

            var timeout = -1
            if checkAttr("timeout"):
                if aTimeout.kind == Quantity:
                    timeout = toInt((aTimeout.q.convertTo(parseAtoms("ms"))).original)
                else:
                    timeout = aTimeout.i

            if hadAttr("postgres"):
                # libpq is loaded at runtime: impossible in a fully static build
                when not defined(FFI):
                    showUnsupportedFeatureError("database.postgres", "ffi")
                # (.existing & .strict: always the case)
                push(newPostgresDatabase(openPostgresDb(x.s,
                    readonly = hadAttr("readonly"),
                    timeout = timeout
                )))
                return

            if timeout < 0:
                timeout = 5000

            push(newDatabase(openSqliteDb(x.s,
                readonly = hadAttr("readonly"),
                create = not hadAttr("existing"),
                timeout = timeout,
                strict = hadAttr("strict")
            )))

    builtinWhen not defined(WEB), "query",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "execute command in given database and get returned rows",
        args        = {
            "database"  : {Database},
            "command"   : {String}
        },
        attrs       = {
            "id"    : ({Logical},"return last INSERT id"),
            "first" : ({Logical},"return the first row only (or null)"),
            "value" : ({Logical},"return the first column of the first row only (or null)"),
            "dict"  : ({Logical},"return rows as dictionaries, by column name"),
            "changes": ({Logical},"return the number of rows inserted, updated or deleted"),
            "script": ({Logical},"execute many statements at once (e.g. a schema) - without parameters; returns null"),
            "with"  : ({Block,Dictionary},"use arguments for parametrized statement (a dictionary, for named ones)")
        },
        returns     = {Integer,Block,Dictionary,Any,Null},
        example     = """
            db: database "my.db"    ; opens an SQLite database named 'my.db'

            ; create our tables, all at once
            query.script db {!sql
                CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER);
                CREATE INDEX IF NOT EXISTS users_name ON users (name);
            }

            ; perform a simple query
            print query db "SELECT * FROM users"

            ; perform an INSERT query and get back the record's ID
            ; (always pass values as parameters - never paste them into the SQL!)
            lastInsertId: query.id db .with: ["johndoe" 36] {!sql INSERT INTO users (name, age) VALUES (?, ?)}

            ; perform a query with named parameters
            print query db .with: #[name: "johndoe"] {!sql SELECT * FROM users WHERE name = :name}

            ; get the rows as dictionaries
            loop query.dict db "SELECT * FROM users" 'user ->
                print [user\name user\age]
            ..........
            db: database "my.db"

            ; get a single row (or null)
            user: query.first db .with: [1] "SELECT * FROM users WHERE id = ?"

            ; ...or a single value
            total: query.value db "SELECT count(*) FROM users"

            ; and how many rows were affected
            deleted: query.changes db .with: [18] "DELETE FROM users WHERE age < ?"
        """:
            #=======================================================
            if x.dbKind == SqliteDatabase and x.sqlitedb.isNil:
                Error_DatabaseFailed("SQLite", "database is closed")
            elif x.dbKind == PostgresDatabase and x.pgdb.isNil:
                Error_DatabaseFailed("PostgreSQL", "database is closed")

            var with: ValueArray
            var named: ValueDict
            if checkAttr("with"):
                if aWith.kind == Dictionary: named = aWith.d
                else: with = aWith.a

            if hadAttr("script"):
                if with.len > 0 or not named.isNil or hadAttr("id") or hadAttr("changes") or hadAttr("first") or hadAttr("value") or hadAttr("dict"):
                    Error_IncompatibleAttributes(currentBuiltinName, ".script & .with/.id/.changes/.first/.value/.dict")
                if x.dbKind == SqliteDatabase:
                    execScriptSqliteDb(x.sqlitedb, y.s)
                elif x.dbKind == PostgresDatabase:
                    execScriptPostgresDb(x.pgdb, y.s)
                push(VNULL)
                return

            let returnId = hadAttr("id")
            let returnChanges = hadAttr("changes")
            let firstRow = hadAttr("first")
            let firstValue = hadAttr("value")
            let asDict = hadAttr("dict") and not firstValue

            if [returnId, returnChanges, firstRow, firstValue].countIt(it) > 1:
                Error_IncompatibleAttributes(currentBuiltinName, ".id, .changes, .first & .value")

            if x.dbKind == SqliteDatabase:
                # (for many commands at once: `transaction`,
                # or `.script` - if there are no parameters)
                let got = execSqliteDb(x.sqlitedb, y.s, with, named, asDict)

                # with .id, just the id (never the rows too)
                if returnId:
                    push(newInteger(getLastIdSqliteDb(x.sqlitedb)))
                elif returnChanges:
                    push(newInteger(getChangesSqliteDb(x.sqlitedb)))
                elif firstRow:
                    push(if got.len == 0: VNULL else: got[0])
                elif firstValue:
                    push(if got.len == 0: VNULL else: got[0].a[0])
                else:
                    push(newBlock(got))

            elif x.dbKind == PostgresDatabase:
                let (got, changes) = execPostgresDb(x.pgdb, y.s, with, named, asDict)

                if returnId:
                    push(getLastIdPostgresDb(x.pgdb))
                elif returnChanges:
                    push(newInteger(changes))
                elif firstRow:
                    push(if got.len == 0: VNULL else: got[0])
                elif firstValue:
                    push(if got.len == 0 or got[0].a.len == 0: VNULL else: got[0].a[0])
                else:
                    push(newBlock(got))

            # elif x.dbKind == MysqlDatabase:
            #     execMysqlDb(x.mysqldb, y.s)

    builtinWhen not defined(WEB), "transaction",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "perform action as a single transaction in given database: if anything fails, nothing is saved",
        args        = {
            "database"  : {Database},
            "action"    : {Block,Bytecode}
        },
        attrs       = {
            "immediate" : ({Logical},"lock the database for writing right away")
        },
        returns     = {Any,Nothing},
        example     = """
            db: database "my.db"

            ; either both rows are updated, or none of them
            transaction db [
                query db .with: [100 1] "UPDATE accounts SET balance = balance - ? WHERE id = ?"
                query db .with: [100 2] "UPDATE accounts SET balance = balance + ? WHERE id = ?"
            ]
        """:
            #=======================================================
            if x.dbKind == SqliteDatabase and x.sqlitedb.isNil:
                Error_DatabaseFailed("SQLite", "database is closed")
            elif x.dbKind == PostgresDatabase and x.pgdb.isNil:
                Error_DatabaseFailed("PostgreSQL", "database is closed")

            template inTransaction(begin, commit, rollback: untyped) =
                let stop = SP
                begin
                try:
                    execUnscoped(y)
                except ReturnTriggered, BreakTriggered, ContinueTriggered:
                    # leaving the block early is not a failure
                    commit
                    raise
                except CatchableError, Defect:
                    rollback
                    dropUntil(stop)
                    raise
                commit

            if x.dbKind == SqliteDatabase:
                let db = x.sqlitedb
                inTransaction(beginSqliteDb(db, immediate = hadAttr("immediate")), 
                              commitSqliteDb(db), 
                              rollbackSqliteDb(db))
            elif x.dbKind == PostgresDatabase:
                # (.immediate: SQLite-only - PostgreSQL locks rows as needed)
                let db = x.pgdb
                inTransaction(beginPostgresDb(db), 
                              commitPostgresDb(db), 
                              rollbackPostgresDb(db))

    when not defined(WEB):

        builtin "store",
            alias       = unaliased,
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "create or load a persistent store on disk",
            args        = {
                "path"  : {Literal,String}
            },
            attrs       = {
                "deferred"  : ({Logical},"save to disk only on program termination"),
                "global"    : ({Logical},"save as global store"),
                "native"    : ({Logical},"force native/Arturo format"),
                "json"      : ({Logical},"force Json format"),
                "db"        : ({Logical},"force database/SQlite format")
            },
            returns     = {Store},
            example     = """
            ; create a new store with the name `mystore`
            ; it will be automatically live-stored in a file in the same folder
            ; using the native Arturo format
            data: store "mystore"

            ; store some data
            data\name: "John"
            data\surname: "Doe"
            data\age: 36

            ; and let's retrieve our data
            data
            ; => [name:"John" surname:"Doe" age:36]
            ..........
            ; create a new "global" configuration store
            ; that will be saved automatically in ~/.arturo/stores
            globalStore: store.global "configuration"

            ; we are now ready to add or retrieve some persistent data!
            ..........
            ; create a new JSON store with the name `mystore`
            ; it will be automatically live-stored in a file in the same folder
            ; with the name `mystore.json`
            data: store.json "mystore"

            ; store some data
            data\people: []

            ; data can be as complicated as in any normal dictionary
            data\people: data\people ++ #[name: "John" surname: "Doe"]

            ; check some specific store value
            data\people\0\name
            ; => "John"
            ..........
            ; create a new deferred store with the name `mystore`
            ; it will be automatically saved in a file in the same folder
            ; using the native Arturo format
            defStore: store.deferred "mystore"

            ; let's save some data
            defStore\name: "John"
            defStore\surname: "Doe"

            ; and print it
            print defStore
            ; [name:John surname:Doe]

            ; in this case, all data is available at any given moment
            ; but will not be saved to disk for each and every operation;
            ; instead, it will be saved in its totality just before
            ; the program terminates!
            """:
                #=======================================================
                let isGlobal = hadAttr("global")
                let isAutosave = not hadAttr("deferred")

                var storeKind = UndefinedStore

                let isNative = hadAttr("native")
                let isJson = hadAttr("json")
                let isSqlite = hadAttr("db")

                if isNative:
                    storeKind = NativeStore
                elif isJson:
                    storeKind = JsonStore
                elif isSqlite:
                    storeKind = SqliteStore

                let store = initStore(
                    x.s,
                    doLoad = true,
                    forceExtension = true,
                    global = isGlobal,
                    autosave = isAutosave,
                    kind = storeKind
                )

                push newStore(store)
