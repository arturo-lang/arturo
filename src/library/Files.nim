#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Files.nim
#=======================================================

## The main Files module 
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

when not defined(WEB):

    import os, sequtils, sugar, times

    import extras/miniz
 
    import helpers/html
    import helpers/markdown
    import helpers/toml
    import helpers/xml
    import helpers/yaml

    import helpers/csv
    import helpers/datasource
    import helpers/[bcode, io]
    import helpers/jsonobject
    import helpers/parallelism
    import helpers/url

    import vm/lib
    import vm/[bytecode, errors]

when defined(BUNDLE):
    import vm/bundle/resources

#=======================================
# Helpers
#=======================================

when not defined(WEB):

    proc asFileContents(v: Value): string =
        # strings (& bytes) go as they are;
        # any other value is written as code
        case v.kind:
            of String, Word, Literal, Label, Attribute, AttributeLabel:
                v.s
            of Binary:
                var s = newString(v.n.len)
                if v.n.len > 0: copyMem(addr s[0], unsafeAddr v.n[0], v.n.len)
                s
            else:
                codify(v, pretty=true)

#=======================================
# Definitions
#=======================================

# TODO(Files) more potential built-in function candidates?
#  labels: library, enhancement, open discussion

# TODO(Files) add function to enable writing/reading to/from binary files
#  this should obviously support writing a 16-bit int, and all this
#  labels: library, enhancement, new feature, open discussion
 
proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    when not defined(WEB):

        builtin "copy",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "copy file at path to given destination",
            args        = {
                "file"          : {String},
                "destination"   : {String}
            },
            attrs       = {
                "directory" : ({Logical},"path is a directory")
            },
            returns     = {Nothing},
            example     = """
            copy "testscript.art" normalize.tilde "~/Desktop/testscript.art"
            ; copied file
            ..........
            copy "testfolder" normalize.tilde "~/Desktop/testfolder"
            ; copied whole folder
            """:
                #=======================================================
                var target = y.s
                if (hadAttr("directory")): 
                    if not dirExists(x.s):
                        Error_DirectoryNotFound(x.s)
                    try:
                        copyDirWithPermissions(x.s, move target)
                    except OSError as e:
                        Error_FileOperationFailed("copy", x.s, e.msg)
                else: 
                    try:
                        copyFileWithPermissions(x.s, move target)
                    except OSError as e:
                        Error_FileOperationFailed("copy", x.s, e.msg)

        builtin "delete",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "delete file at given path",
            args        = {
                "file"  : {String}
            },
            attrs       = {
                "directory" : ({Logical},"path is a directory")
            },
            returns     = {Nothing},
            example     = """
            delete "testscript.art"
            ; file deleted
            """:
                #=======================================================
                try:
                    if (hadAttr("directory")): 
                        removeDir(x.s)
                    else: 
                        removeFile(x.s)
                except OSError as e:
                    Error_FileOperationFailed("delete", x.s, e.msg)

        builtin "move",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "move file at path to given destination",
            args        = {
                "file"          : {String},
                "destination"   : {String}
            },
            attrs       = {
                "directory" : ({Logical},"path is a directory")
            },
            returns     = {Nothing},
            example     = """
            move "testscript.art" normalize.tilde "~/Desktop/testscript.art"
            ; moved file
            ..........
            move "testfolder" normalize.tilde "~/Desktop/testfolder"
            ; moved whole folder
            """:
                #=======================================================
                var target = y.s
                try:
                    if (hadAttr("directory")): 
                        moveDir(x.s, move target)
                    else: 
                        moveFile(x.s, move target)
                except OSError as e:
                    Error_FileOperationFailed("move", x.s, e.msg)

        builtin "permissions",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check permissions of given file",
            args        = {
                "file"  : {String}
            },
            attrs       = {
                "set"   : ({Dictionary},"set using given file permissions")
            },
            returns     = {Dictionary,Null},
            example     = """
            inspect permissions "bin/arturo"
            ; [ :dictionary
            ;     user    :	[ :dictionary
            ;         read     :		true :boolean
            ;         write    :		true :boolean
            ;         execute  :		true :boolean
            ;     ]
            ;     group   :	[ :dictionary
            ;         read     :		true :boolean
            ;         write    :		false :boolean
            ;         execute  :		true :boolean
            ;     ]
            ;     others  :	[ :dictionary
            ;         read     :		true :boolean
            ;         write    :		false :boolean
            ;         execute  :		true :boolean
            ;     ]
            ; ]
            ..........
            permissions.set:#[others:#[write:true]] "bin/arturo"
            ; gave write permission to 'others'
            """:
                #=======================================================
                try:
                    if (checkAttr("set")):
                        var source = x.s
                        var perms = getFilePermissions(source)

                        for (who, flags) in [
                            ("user",   [fpUserRead,   fpUserWrite,   fpUserExec]),
                            ("group",  [fpGroupRead,  fpGroupWrite,  fpGroupExec]),
                            ("others", [fpOthersRead, fpOthersWrite, fpOthersExec])
                        ]:
                            if aSet.d.hasKey(who) and aSet.d[who].kind == Dictionary:
                                let entry {.cursor.} = aSet.d[who].d
                                for i, what in ["read", "write", "execute"]:
                                    if entry.hasKey(what):
                                        let v {.cursor.} = entry[what]
                                        if v.kind == Null or isFalse(v):
                                            perms.excl(flags[i])
                                        else:
                                            perms.incl(flags[i])

                        setFilePermissions(move source, move perms)
                    else:
                        let perms = getFilePermissions(x.s)
                        var permsDict: ValueDict = {
                            "user": newDictionary({
                                "read"      : newLogical(fpUserRead in perms),
                                "write"     : newLogical(fpUserWrite in perms),
                                "execute"   : newLogical(fpUserExec in perms)
                            }.toOrderedTable),
                            "group": newDictionary({
                                "read"      : newLogical(fpGroupRead in perms),
                                "write"     : newLogical(fpGroupWrite in perms),
                                "execute"   : newLogical(fpGroupExec in perms)
                            }.toOrderedTable),
                            "others": newDictionary({
                                "read"      : newLogical(fpOthersRead in perms),
                                "write"     : newLogical(fpOthersWrite in perms),
                                "execute"   : newLogical(fpOthersExec in perms)
                            }.toOrderedTable)
                        }.toOrderedTable

                        push(newDictionary(permsDict))

                except OSError:
                    push(VNULL)

        # TODO(Files\read) add support for different delimiters when in `.csv` mode
        #  this could be something as simple as `.with:` or `.delimiter:`, or `.delimited:`
        #  also see: https://github.com/arturo-lang/arturo/pull/1008#issuecomment-1450571702
        #  labels:library,enhancement

        builtin "read",
            alias       = doublearrowleft, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "read file from given path",
            args        = {
                "file"  : {String}
            },
            attrs       = {
                "lines"         : ({Logical},"read file lines into block"),
                "json"          : ({Logical},"read Json into value"),
                "csv"           : ({Logical},"read CSV file into a block of rows"),
                "delimiter"     : ({Char},   "read CSV file with a specific delimiter"),
                "withHeaders"   : ({Logical},"read CSV headers"),
                "html"          : ({Logical},"read HTML into node dictionary"),
                "xml"           : ({Logical},"read XML into node dictionary"),
                "markdown"      : ({Logical},"read Markdown and convert to HTML"),
                "toml"          : ({Logical},"read TOML into value"),
                "yaml"          : ({Logical},"read YAML into value"),
                "bytecode"      : ({Logical},"read file as Arturo bytecode"),
                "binary"        : ({Logical},"read as binary"),
                "file"          : ({Logical},"read as file (throws an error if not valid)"),
                "async"         : ({Logical},"read asynchronously and return a `:task`")
            },
            returns     = {String,Block,Binary,Task},
            example     = """
            ; reading a simple local file
            str: read "somefile.txt"
            ..........
            ; also works with remote urls
            page: read "http://www.somewebsite.com/page.html"
            ..........
            ; we can also "read" JSON data as an object
            data: read.json "mydata.json"
            ..........
            ; or YAML
            config: read.yaml "config.yaml"
            ..........
            ; or even convert Markdown to HTML on-the-fly
            html: read.markdown "## Hello"     ; "<h2>Hello</h2>"
            """:
                #=======================================================
                let explicitAsync = hadAttr("async")
                if explicitAsync and hadAttr("bytecode"):
                    var attrSuffix = ""
                    if hadAttr("lines"):       attrSuffix &= ".lines"
                    if hadAttr("json"):        attrSuffix &= ".json"
                    if hadAttr("csv"):         attrSuffix &= ".csv"
                    if hadAttr("withHeaders"): attrSuffix &= ".withHeaders"
                    if hadAttr("bytecode"):    attrSuffix &= ".bytecode"
                    if hadAttr("binary"):      attrSuffix &= ".binary"
                    if hadAttr("file"):        attrSuffix &= ".file"
                    if hadAttr("html"):     attrSuffix &= ".html"
                    if hadAttr("xml"):      attrSuffix &= ".xml"
                    if hadAttr("markdown"): attrSuffix &= ".markdown"
                    if hadAttr("toml"):     attrSuffix &= ".toml"
                    if hadAttr("yaml"):     attrSuffix &= ".yaml"
                    if checkAttr("delimiter"): attrSuffix &= ".delimiter:" & codify(aDelimiter)
                    push spawnAsTask("read" & attrSuffix & " " & codify(x))
                    return

                if (explicitAsync or not onMainFiber()) and not hadAttr("bytecode"):
                    let asLines       = hadAttr("lines")
                    let asJson        = hadAttr("json")
                    let asCsv         = hadAttr("csv")
                    let asWithHeaders = hadAttr("withHeaders")
                    let asBinary      = hadAttr("binary")
                    let hasDelim      = checkAttr("delimiter")
                    let delim         = if hasDelim: aDelimiter.c.char() else: ','
                    let asHtml     = hadAttr("html")
                    let asXml      = hadAttr("xml")
                    let asMarkdown = hadAttr("markdown")
                    let asToml     = hadAttr("toml")
                    let asYaml     = hadAttr("yaml")
                    let post = proc(src: string): Value =
                        if asBinary:
                            var bs: seq[byte] = newSeq[byte](src.len)
                            if src.len > 0: copyMem(addr bs[0], unsafeAddr src[0], src.len)
                            return newBinary(bs)
                        if asLines: return newStringBlock(src.splitLines())
                        if asJson: return valueFromJson(src)
                        if asCsv:
                            if hasDelim:
                                return parseCsvInput(src, withHeaders=asWithHeaders, withDelimiter=delim)
                            else:
                                return parseCsvInput(src, asWithHeaders)
                        if asToml: return parseTomlString(src)
                        if asYaml: return valueFromYaml(src)
                        if asMarkdown: return parseMarkdownInput(src)
                        if asHtml: return parseHtmlInput(src)
                        if asXml: return parseXMLInput(src)
                        return newString(src)
                    let asyncTask =
                        if x.s.isUrl(): spawnAsyncReadUrl(x.s, post)
                        else:           spawnAsyncRead(x.s, post)
                    if explicitAsync:
                        push asyncTask
                    else:
                        push coopWait(asyncTask.tsk.future)
                    return

                if (hadAttr("binary")):
                    var f: File
                    if not f.open(x.s):
                        Error_FileNotFound(x.s)
                    var b: seq[byte] = newSeq[byte](f.getFileSize())
                    discard f.readBytes(b, 0, f.getFileSize())

                    f.close()

                    push(newBinary(b))
                else:
                    when defined(BUNDLE):
                        let (src, tp) = getBundledOrSource(x.s)
                    else:
                        let (src, tp) = getSource(x.s)

                    if (hadAttr("file") and tp != FileData):
                        Error_FileNotFound(src)

                    if (hadAttr("lines")):
                        push(newStringBlock(src.splitLines()))
                    elif (hadAttr("json")):
                        push(valueFromJson(src))
                    elif (hadAttr("csv")):
                        if checkAttr("delimiter"):
                            let delimiter = aDelimiter.c.char()
                            push(parseCsvInput(src, withHeaders=hadAttr("withHeaders"), withDelimiter=delimiter))
                        else:
                            push(parseCsvInput(src, (hadAttr("withHeaders"))))
                    elif (hadAttr("bytecode")):
                        var dataS: string
                        var codeS: seq[byte]
                        if not fileExists(x.s):
                            Error_FileNotFound(x.s)
                        if not readBytecode(x.s, dataS, codeS):
                            Error_FileOperationFailed("read bytecode from", x.s, "not a valid bytecode file")
                        push(newBytecode(Translation(constants: deserializeConstants(dataS), instructions: codeS)))
                    else:
                        if (hadAttr("toml")):
                            push(parseTomlString(src))
                        elif (hadAttr("yaml")):
                            push(valueFromYaml(src))
                        elif (hadAttr("markdown")):
                            push(parseMarkdownInput(src))
                        elif (hadAttr("html")):
                            push(parseHtmlInput(src))
                        elif (hadAttr("xml")):
                            push(parseXMLInput(src))
                        else:
                            push(newString(src))
                            
                    # elif attrs.hasKey("xml"):
                    #     push(parseXmlNode(parseXml(action(x.s))))

        builtin "rename",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "rename file at path using given new path name",
            args        = {
                "file"  : {String},
                "name"  : {String}
            },
            attrs       = {
                "directory" : ({Logical},"path is a directory")
            },
            returns     = {Nothing},
            example     = """
            rename "README.md" "READIT.md"
            ; file renamed
            """:
                #=======================================================
                var target = y.s
                try:
                    if (hadAttr("directory")): 
                        moveDir(x.s, move target)
                    else: 
                        moveFile(x.s, move target)
                except OSError as e:
                    Error_FileOperationFailed("rename", x.s, e.msg)

        builtin "symlink",
            alias       = unaliased,
            op          = opNop, 
            rule        = PrefixPrecedence,
            description = "create symbolic link of file to given destination",
            args        = {
                "file"          : {String},
                "destination"   : {String}
            },
            attrs       = {
                "hard"  : ({Logical},"create a hard link")
            },
            returns     = {Nothing},
            example     = """
            symlink relative "arturo/README.md" 
                    "/Users/drkameleon/Desktop/gotoREADME.md"
            ; creates a symbolic link to our readme file
            ; in our desktop
            ..........
            symlink.hard relative "arturo/README.md" 
                    "/Users/drkameleon/Desktop/gotoREADME.md"
            ; hard-links (effectively copies) our readme file
            ; to our desktop
            """:
                #=======================================================
                var target = y.s
                try:
                    if (hadAttr("hard")):
                        createHardlink(x.s, move target)
                    else:
                        createSymlink(x.s, move target)
                except OSError as e:
                    Error_FileOperationFailed("create link to", x.s, e.msg)
        
        builtin "timestamp",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "get file timestamps",
            args        = {
                "file"  : {String}
            },
            attrs       = NoAttrs,
            returns     = {Dictionary,Null},
            example     = """
            timestamp "README.md"
            ; =>  [created:2022-09-21T12:35:04+02:00 accessed:2022-09-21T12:35:04+02:00 modified:2022-09-21T12:35:04+02:00]

            timestamp "some-file-that-does-not-exist.txt"
            ; => null
            """:
                #=======================================================
                try:
                    push newDictionary({
                        "created": newDate(local(getCreationTime(x.s))),
                        "accessed": newDate(local(getLastAccessTime(x.s))),
                        "modified": newDate(local(getLastModificationTime(x.s)))
                    }.toOrderedTable)
                except CatchableError:
                    push VNULL
                        
        builtin "unzip",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "unzip given archive to destination",
            args        = {
                "destination"   : {String},
                "original"      : {String}
            },
            attrs       = NoAttrs,
            returns     = {Nothing},
            example     = """
            unzip "folder" "archive.zip"
            """:
                #=======================================================
                miniz.unzip(y.s, x.s)

        builtin "volume",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "get file size for given path",
            args        = {
                "file"      : {String}
            },
            attrs       = NoAttrs,
            returns     = {Quantity},
            example     = """
            volume "README.md"
            ; => 13704B 
            ; (size in bytes)
            """:
                #=======================================================
                push newQuantity(toQuantity(int(getFileSize(x.s)), parseAtoms("B")))

        builtin "write",
            alias       = doublearrowright, 
            op          = opNop,
            rule        = InfixPrecedence,
            description = "write content to file at given path",
            args        = {
                "content"   : {Any},
                "file"      : {String,Null}
            },
            attrs       = {
                "append"        : ({Logical},"append to given file"),
                "directory"     : ({Logical},"create directory at path"),
                "json"          : ({Logical},"write value as Json"),
                "yaml"          : ({Logical},"write value as YAML"),
                "compact"       : ({Logical},"produce compact, non-prettified Json code (or flow-style YAML)"),
                "binary"        : ({Logical},"write as binary"),
                "async"         : ({Logical},"write in a child process and return a `:task`")
            },
            returns     = {Nothing,Task},
            example     = """
            ; write some string data to given file path
            write "Hello world!" "somefile.txt"
            ..........
            ; we can also write any type of data as JSON
            write.json myData "data.json"
            ..........
            ; or YAML
            write.yaml myData "data.yaml"
            ..........
            ; append to an existing file
            write.append "Yes, Hello again!" "somefile.txt"
            ..........
            ; any other value is written as code
            write #[name: "John" age: 34] "data.art"
            print do read "data.art"        ; [name:John age:34]
            """:
                #=======================================================
                template requireBytes() =
                    if xKind notin {Binary, String}:
                        Error_IncompatibleValueType("write .binary", valueKind(x), ":binary or :string")

                let explicitAsync = hadAttr("async")
                let asDirectory = hadAttr("directory")
                if explicitAsync and (xKind == Bytecode or asDirectory or y.kind == Null):
                    var attrSuffix = ""
                    if hadAttr("append"):    attrSuffix &= ".append"
                    if asDirectory:          attrSuffix &= ".directory"
                    if hadAttr("json"):      attrSuffix &= ".json"
                    if hadAttr("yaml"):      attrSuffix &= ".yaml"
                    if hadAttr("compact"):   attrSuffix &= ".compact"
                    if hadAttr("binary"):    attrSuffix &= ".binary"
                    let pathSrc = if y.kind == Null: "null" else: codify(y)
                    push spawnAsTask("write" & attrSuffix & " " & codify(x) & " " & pathSrc)
                    return

                if (explicitAsync or not onMainFiber()) and
                   xKind != Bytecode and not asDirectory and y.kind != Null:
                    let path = y.s
                    let append = hadAttr("append")
                    let payload =
                        if hadAttr("binary"):
                            requireBytes()
                            asFileContents(x)
                        elif hadAttr("json"):
                            jsonFromValue(x, pretty=(not hadAttr("compact")))
                        elif hadAttr("yaml"):
                            yamlFromValue(x, pretty=(not hadAttr("compact")))
                        else:
                            asFileContents(x)
                    let asyncTask = spawnAsyncWrite(path, payload, append)
                    if explicitAsync:
                        push asyncTask
                    else:
                        push coopWait(asyncTask.tsk.future)
                    return

                if xKind==Bytecode:
                    let dataS = serializeConstants(x.trans.constants)
                    let codeS = x.trans.instructions
                    if not writeBytecode(dataS, codeS, y.s):
                        Error_FileOperationFailed("write to", y.s, lastFileError())
                else:
                    if asDirectory:
                        try:
                            createDir(y.s)
                        except OSError as e:
                            Error_FileOperationFailed("create directory", y.s, e.msg)
                    else:
                        try:
                            if (hadAttr("binary")):
                                requireBytes()
                                writeToFile(y.s, asFileContents(x), append = (hadAttr("append")))
                            else:
                                let asJson = hadAttr("json")
                                let asYaml = hadAttr("yaml")
                                if asJson or asYaml:
                                    let pretty = not hadAttr("compact")
                                    let rez =
                                        if asJson: jsonFromValue(x, pretty=pretty)
                                        else:      yamlFromValue(x, pretty=pretty)
                                    if y.kind==String:
                                        writeToFile(y.s, rez, append = (hadAttr("append")))
                                    else:
                                        push(newString(rez))
                                elif y.kind == Null:
                                    Error_IncompatibleValueType(currentBuiltinName, valueKind(y), ":string (or .json/.yaml)")
                                else:
                                    writeToFile(y.s, asFileContents(x), append = (hadAttr("append")))
                        except IOError as e:
                            Error_FileOperationFailed("write to", y.s, e.msg)

        builtin "zip",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "zip given files to file at destination",
            args        = {
                "destination"   : {String},
                "files"         : {Block}
            },
            attrs       = NoAttrs,
            returns     = {Nothing},
            example     = """
            zip "dest.zip" ["file1.txt" "img.png"]
            """:
                #=======================================================
                let files: seq[string] = y.a.map((z)=>z.s)
                miniz.zip(files, x.s)

    #----------------------------
    # Predicates
    #----------------------------

        builtin "directory?",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if given path exists and corresponds to a directory",
            args        = {
                "path"  : {String}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            if directory? "src" [ 
                print "directory exists!" 
            ]
            """:
                #=======================================================
                push newLogical(dirExists(x.s))

        builtin "exists?",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if file/directory at given path exists",
            args        = {
                "path"  : {String}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            if exists? "somefile.txt" [ 
                print "path exists!" 
            ]
            """:
                #=======================================================
                push newLogical(fileExists(x.s) or dirExists(x.s) or symlinkExists(x.s))

        builtin "file?",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if given path exists and corresponds to a file",
            args        = {
                "path"  : {String}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            if file? "somefile.txt" [ 
                print "file exists!" 
            ]
            """:
                #=======================================================
                push newLogical(fileExists(x.s))

        builtin "hidden?",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if file/folder at given path is hidden",
            args        = {
                "file"      : {String}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            hidden? "README.md"     ; => false
            hidden? ".git"          ; => true
            """:
                #=======================================================
                push newLogical(isHidden(x.s))

        builtin "symlink?",
            alias       = unaliased, 
            op          = opNop,
            rule        = PrefixPrecedence,
            description = "check if given path exists and corresponds to a symlink",
            args        = {
                "path"  : {String}
            },
            attrs       = NoAttrs,
            returns     = {Logical},
            example     = """
            if symlink? "somefile" [ 
                print "symlink exists!" 
            ]
            """:
                #=======================================================
                push newLogical(symlinkExists(x.s))
