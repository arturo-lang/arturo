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

    import vm/bundle/uses

    import helpers/io

import helpers/jsonobject

import vm/values/[printable, value]
import vm/[exec, errors, globals, parse]

#=======================================
# Constants
#=======================================

const
    # stores are only ever created through Databases' `store`
    # (but for the config one, which is a native store):
    # a bundle without it doesn't need SQLite at all
    # (and Web builds have no SQLite whatsoever)
    SqliteStores = when defined(WEB): false
                   else: bundleUses("Databases")

#=======================================
# Web storage
#=======================================

when defined(WEB):
    # In Web builds, each store is a single localStorage entry
    # (`arturo:store:<path>`) holding exactly what the desktop
    # version would write to its file.
    #
    # Node.js has no localStorage (not without a flag, at least),
    # so there we just use files - as the desktop version does
    {.emit:
    """
    var arturoStoreStorage = (function () {
        var isNode = (typeof Deno === 'undefined') && (typeof process !== 'undefined') && !!(process.versions && process.versions.node);
        var fs = null;
        var local = null;
        if (isNode) {
            try {
                fs = (typeof process.getBuiltinModule === 'function')
                    ? process.getBuiltinModule('fs')
                    : require('fs');
            } catch (_) {}
        } else {
            try { if (typeof localStorage !== 'undefined' && localStorage) local = localStorage; } catch (_) {}
        }
        var key = function (path) { return 'arturo:store:' + path; };
        return {
            available: function () { return !!(fs || local); },
            exists: function (path) {
                if (fs) return fs.existsSync(path);
                return local.getItem(key(path)) !== null;
            },
            read: function (path) {
                if (fs) return fs.readFileSync(path, 'utf8');
                var got = local.getItem(key(path));
                return got === null ? '' : got;
            },
            write: function (path, contents) {
                try {
                    if (fs) {
                        var at = path.lastIndexOf('/');
                        if (at > 0) fs.mkdirSync(path.slice(0, at), { recursive: true });
                        fs.writeFileSync(path, contents);
                    } else {
                        local.setItem(key(path), contents);
                    }
                    return null;
                } catch (e) {
                    return String((e && e.message) || e);
                }
            }
        };
    })();
    """.}

    proc webStorageAvailable(): bool {.importjs: "arturoStoreStorage.available()".}
    proc webStorageExists(path: cstring): bool {.importjs: "arturoStoreStorage.exists(#)".}
    proc webStorageRead(path: cstring): cstring {.importjs: "arturoStoreStorage.read(#)".}
    proc webStorageWrite(path: cstring, contents: cstring): cstring {.importjs: "arturoStoreStorage.write(#, #)".}

    proc readStore(path: string): string =
        $(webStorageRead(path.cstring))

    proc writeStore(path: string, contents: string) =
        let failed = webStorageWrite(path.cstring, contents.cstring)
        if not failed.isNil:
            Error_DatabaseFailed("store", $(failed))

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

    when not defined(WEB):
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

    when defined(WEB):
        let existing = webStorageExists(actualPath.cstring)
    else:
        let existing = actualPath.fileExists()

    return (existing, actualPath, actualKind)

func canStoreKey*(storeKind: StoreKind, valueKind: ValueKind): bool {.inline.} =
    if storeKind == NativeStore: return true

    return valueKind in {Integer, Floating, String, Logical, Block, Dictionary, Null}

proc writeIfChanged(path: string, contents: string) =
    when defined(WEB):
        if not (webStorageExists(path.cstring) and readStore(path) == contents):
            writeStore(path, contents)
    else:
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

                when SqliteStores:
                    if store.kind == SqliteStore:
                        closeSqliteDb(store.db)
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
            when SqliteStores:
                for removed in store.removed:
                    discard store.db.execSqliteDb("DELETE FROM store WHERE key = ?;", @[removed])
                store.removed.setLen(0)

                if one:
                    if store.data.hasKey(key):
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
            discard

proc loadStore*(store: VStore, justCreated=false) = 
    if justCreated:
        store.data = newOrderedTable[string, Value]()
    else:
        case store.kind:
            of NativeStore:
                when defined(WEB):
                    store.data = execDictionary(doParse(readStore(store.path), isFile=false))
                else:
                    store.data = execDictionary(doParse(store.path, isFile=true))
            of JsonStore:
                when defined(WEB):
                    store.data = valueFromJson(readStore(store.path)).d
                else:
                    store.data = valueFromJson(readFile(store.path)).d
            of SqliteStore:
                store.data = newOrderedTable[string, Value]()
                when SqliteStores:
                    for row in store.db.rows(sql("SELECT * FROM store;"), @[]):
                        store.data[row[0]] = valueFromJson(row[2])
            else:
                discard

proc createEmptyStoreOnDisk*(store: VStore) =
    when defined(WEB):
        case store.kind:
            of NativeStore: writeStore(store.path, "")
            of JsonStore:   writeStore(store.path, "{}")
            else:           discard
    else:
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
                when SqliteStores:
                    discard store.db.execManySqliteDb(@[
                        "DROP TABLE IF EXISTS store;",
                        "CREATE TABLE store (key TEXT, kind TEXT, value JSON NOT NULL);",
                        "CREATE UNIQUE INDEX IF NOT EXISTS store_index ON store(key);",
                        "CREATE INDEX IF NOT EXISTS store_kind_index ON store(kind);"
                    ])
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

proc getStoreData*(store: VStore): ValueDict =
    ## get all keys & values of given store
    ensureStoreIsLoaded(store)

    # same as above: some of the values may
    # be changed in-place
    for value in store.data.values:
        if value.kind in {Block, Dictionary, String, Binary, Object}:
            store.pending = true
            break

    store.data

proc setStoreData*(store: VStore, data: ValueDict) =
    ## replace all keys & values of given store
    when SqliteStores:
        if store.kind == SqliteStore:
            for key in store.data.keys:
                if key notin data: store.removed.add(key)

    store.data = data

    if store.autosave:
        saveStore(store, one=true)
    else:
        store.pending = true

#=======================================
# Initialization
#=======================================

when defined(WEB):
    # stores are saved when a script is done running, but
    # a page may still change them afterwards (e.g. via events):
    # so, in browsers, we also save them when the page is left
    proc onPageHide(cb: proc()) {.importjs: "((typeof window !== 'undefined' && typeof window.addEventListener === 'function') && window.addEventListener('pagehide', #))".}

    var hookedPageHide = false

    proc hookPageHide() =
        if not hookedPageHide:
            hookedPageHide = true
            onPageHide(proc() = savePendingStores())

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
    when defined(WEB):
        if not webStorageAvailable():
            Error_UnsupportedFeature("store", "this environment (no localStorage)")

    let (storeExists, storePath, storeKind) = checkStorePath(path, forceExtension, global, kind)

    when defined(WEB):
        if storeKind == SqliteStore:
            Error_UnsupportedFeature("SQLite stores", "Web builds")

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

    when SqliteStores:
        if storeKind == SqliteStore:
            result.db = openSqliteDb(storePath)
    if forceCreate or (createIfNotExists and (not storeExists)):
        result.createEmptyStoreOnDisk()
    
    if doLoad:
        result.loadStore(justCreated=not storeExists)

    # autosaved stores too: in-place changes
    # can only be saved at the end
    Stores.add(result)

    when defined(WEB):
        hookPageHide()