#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/stores.nim
#=======================================================

# TODO(Helpers/stores) Add support for RocksDB or LMDB - or both?
#  this could also work for normal Database values
#  labels: new feature, values, open discussion

#=======================================
# Libraries
#=======================================

import os, strutils, tables

when not defined(WEB):
    import extras/db_connector/db_sqlite as sqlite
    import helpers/database

import helpers/io
import helpers/jsonobject

import vm/values/[printable, value]
import vm/[exec, errors, globals, parse]

#=======================================
# Helpers
#=======================================

proc checkStorePath*(
    path: string, 
    forceExtension: bool = false,
    global: bool = false, 
    kind: StoreKind = UndefinedStore
): (bool, string, StoreKind) =
    var actualPath: string = path
    var actualKind: StoreKind = kind

    if global:
        actualPath = getHomeDir().joinPath(".arturo").joinPath("stores").joinPath(actualPath)

    var (_, _, ext) = splitFile(actualPath)

    if actualKind == UndefinedStore:
        case ext:
            of ".art", ".store":
                actualKind = NativeStore
            of ".json":
                actualKind = JsonStore
            of ".db", ".sqlite", ".sqlite3":
                actualKind = SqliteStore
            else:
                actualKind = NativeStore
    else:
        if forceExtension:
            case actualKind:
                of NativeStore:
                    if ext notin [".art", ".store"]:
                        actualPath = actualPath.changeFileExt(".art")
                of JsonStore:
                    if ext != ".json":
                        actualPath = actualPath.changeFileExt(".json")
                of SqliteStore:
                    if ext notin [".db", ".sqlite", ".sqlite3"]:
                        actualPath = actualPath.changeFileExt(".db")
                else:
                    discard

    let existing = actualPath.fileExists()

    return (existing, actualPath, actualKind)

func canStoreKey*(storeKind: StoreKind, valueKind: ValueKind): bool {.inline.} =
    if storeKind == NativeStore: return true

    return valueKind in {Integer, Floating, String, Logical, Block, Dictionary, Null}

proc writeIfChanged(path: string, contents: string) =
    if not (path.fileExists() and readFile(path) == contents):
        writeToFile(path, contents)

#=======================================
# Templates
#=======================================

template savePendingStores*(): untyped =
    if Stores.len > 0:
        for store in Stores:
            if store.pending:
                store.saveStore()

                if store.kind == SqliteStore:
                    when not defined(WEB):
                        closeSqliteDb(store.db)
                    else:
                        Error_UnsupportedFeature("SQLite stores", "Web builds")

template ensureLoaded*(store: VStore): untyped =
    if not store.loaded:
        store.loadStore()
        store.loaded = true

#=======================================
# Methods
#=======================================

proc saveStore*(store: VStore, one = false, key: string = "") =
    case store.kind:
        of NativeStore:
            store.path.writeIfChanged(
                codify(newDictionary(store.data),pretty=true, unwrapped=true).strip()
            )
        of JsonStore:
            store.path.writeIfChanged(jsonFromValueDict(store.data, pretty=true))
        of SqliteStore:
            when not defined(WEB):
                if one:
                    let value = store.data[key]
                    let kind = $(value.kind)
                    let json = jsonFromValue(value)
                    let sql = "INSERT OR REPLACE INTO store (key, kind, value) VALUES (?, ?, ?);"
                    discard store.db.execSqliteDb(sql, @[key, kind, json])
                else:
                    for k, value in store.data:
                        let kind = $(value.kind)
                        let json = jsonFromValue(value)
                        let sql = "INSERT OR REPLACE INTO store (key, kind, value) VALUES (?, ?, ?);"
                        discard store.db.execSqliteDb(sql, @[k, kind, json])
            else:
                Error_UnsupportedFeature("SQLite stores", "Web builds")
        else:
            discard

proc loadStore*(store: VStore, justCreated=false) = 
    if justCreated:
        store.data = newOrderedTable[string, Value]()
    else:
        case store.kind:
            of NativeStore:
                store.data = execDictionary(doParse(store.path, isFile=true))
            of JsonStore:
                store.data = valueFromJson(readFile(store.path)).d
            of SqliteStore:
                when not defined(WEB):
                    store.data = newOrderedTable[string, Value]()
                    for row in store.db.rows(sql("SELECT * FROM store;"), @[]):
                        store.data[row[0]] = valueFromJson(row[2])
                else:
                    Error_UnsupportedFeature("SQLite stores", "Web builds")
            else:
                discard

proc createEmptyStoreOnDisk*(store: VStore) =
    case store.kind:
        of NativeStore:
            # create path's directory if not exists
            let dir = splitFile(store.path).dir
            if not dir.dirExists():
                createDir(dir)
            writeToFile(store.path, "")
        of JsonStore:
            let dir = splitFile(store.path).dir
            if not dir.dirExists():
                createDir(dir)
            writeToFile(store.path, "{}")
        of SqliteStore:
            when not defined(WEB):
                discard store.db.execManySqliteDb(@[
                    "DROP TABLE IF EXISTS store;",
                    "CREATE TABLE store (key TEXT, kind TEXT, value JSON NOT NULL);",
                    "CREATE UNIQUE INDEX IF NOT EXISTS store_index ON store(key);",
                    "CREATE INDEX IF NOT EXISTS store_kind_index ON store(kind);"
                ])
            else:
                Error_UnsupportedFeature("SQLite stores", "Web builds")
        else:
            discard

proc getStoreKey*(store: VStore, key: string, unsafe: static bool=false): Value =
    ensureStoreIsLoaded(store)
    
    when unsafe:
        # don't throw an error in case the key doesn't exist
        # return nil instead
        store.data.getOrDefault(key, nil)
    else:
        result = GetKey(store.data, key)

        # a value that can be changed in-place
        # (e.g. `d\inner\k: 2`) has to be saved again
        # - just in case
        if result.kind in {Block, Dictionary, String, Binary, Object}:
            store.pending = true

proc setStoreKey*(store: VStore, key: string, value: Value) =
    if unlikely(not canStoreKey(store.kind, value.kind)):
        Error_CannotStoreKey(key, ":" & ($(value.kind)).toLowerAscii(), ($(store.kind)).replace("Store",""))

    ensureStoreIsLoaded(store)
    
    store.data[key] = value
    
    if store.autosave:
        saveStore(store, one=true, key=key)
    else:
        store.pending = true

#=======================================
# Initialization
#=======================================

proc initStore*(
    path: string, 
    doLoad: bool,
    forceExtension: bool = false,
    createIfNotExists: bool = true,
    forceCreate: bool = false,
    global: bool = false, 
    autosave: bool = false, 
    kind: StoreKind = UndefinedStore
): VStore =
    let (storeExists, storePath, storeKind) = checkStorePath(path, forceExtension, global, kind)

    result = VStore(
        path        : storePath,
        global      : global,
        loaded      : doLoad,
        autosave    : autosave,
        pending     : false,
        kind        : storeKind,
        forceLoad   : proc(store:VStore) =
            if not store.loaded:
                store.loadStore()
                store.loaded = true
    )

    if storeKind == SqliteStore:
        when not defined(WEB):
            result.db = openSqliteDb(storePath)
        else:
            Error_UnsupportedFeature("SQLite stores", "Web builds")

    if forceCreate or (createIfNotExists and (not storeExists)):
        result.createEmptyStoreOnDisk()
    
    if doLoad:
        result.loadStore(justCreated=not storeExists)

    # autosaved stores too: in-place changes
    # can only be saved at the end
    Stores.add(result)