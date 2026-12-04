#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Ui.nim
#=======================================================

## The main Ui module 
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

import vm/lib

when defined(UI):
    import algorithm, hashes, os, sequtils, strutils, tables

    import helpers/objects
    import helpers/webviews
    import helpers/windows

    import vm/[errors, exec, parse, values/custom/verror]

    import helpers/clipboard
    import helpers/dialogs

#=======================================
# Variables
#=======================================

when defined(UI):
    var
        ActiveWindow: Value = VNULL

#=======================================
# Helpers
#=======================================

when defined(UI):
    proc getDialogFilters(filter: Value): string =
        ## convert given `.filter` value to a newline-separated
        ## list of label/pattern pairs, the way pfd wants them
        ## e.g. "Images\n*.png *.jpg\nText\n*.txt"
        proc toPattern(ext: string): string =
            if '*' in ext: ext
            elif ext.startsWith("."): "*" & ext
            else: "*." & ext

        proc toPatterns(v: Value): string =
            if v.kind == Block:
                v.a.mapIt(toPattern(it.s)).join(" ")
            else:
                toPattern(v.s)

        var pairs: seq[string]
        if filter.kind == Dictionary:
            for (label, patterns) in filter.d.pairs:
                pairs.add(label)
                pairs.add(toPatterns(patterns))
        else:
            let patterns = toPatterns(filter)
            pairs.add(patterns)
            pairs.add(patterns)

        pairs.join("\n")

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =

    #----------------------------
    # Functions
    #----------------------------

    builtinWhen defined(UI), "alert",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "show notification with given title and message",
        args        = {
            "title"     : {String},
            "message"   : {String}
        },
        attrs       = {
            "info"      : ({Logical},"show informational notification"),
            "warning"   : ({Logical},"show notification as a warning"),
            "error"     : ({Logical},"show notification as an error")
        },
        returns     = {Nothing},
        example     = """
            alert "Hello!" "This is a notification..."
            ; show an OS notification without any styling

            alert.error "Ooops!" "Something went wrong!"
            ; show an OS notification with an error message
        """:
            #=======================================================
            var alertIcon = InfoIcon

            if (hadAttr("info")):
                alertIcon = InfoIcon
            elif (hadAttr("warning")):
                alertIcon = WarningIcon
            elif (hadAttr("error")):
                alertIcon = ErrorIcon

            showAlertDialog(x.s, y.s, alertIcon)

    builtinWhen defined(UI), "clip",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "set clipboard content to given text",
        args        = {
            "content"   : {String}
        },
        attrs       = NoAttrs,
        returns     = {Nothing},
        example     = """
            clip "this is something to be pasted into the clipboard"
        """:
            #=======================================================
            setClipboard(x.s)

    builtinWhen defined(UI), "dialog",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "show a file selection dialog and return selection",
        args        = {
            "title"     : {String}
        },
        attrs       = {
            "folder"    : ({Logical},"select folders instead of files"),
            "save"      : ({Logical},"show a save dialog, to pick a file to save to"),
            "color"     : ({Logical,Color},"show a color picker and return the selected color - optionally, starting from given color"),
            "multiple"  : ({Logical},"allow selecting multiple files and return them as a block"),
            "filter"    : ({String,Block,Dictionary},"only show files with given extension(s) - optionally, grouped by label"),
            "path"      : ({String},"use given starting path")
        },
        returns     = {String,Block,Color,Null},
        example     = """
            selectedFile: dialog "Select a file to open"
            ; gets full path for selected file, after dialog closes
            ; or null, if the dialog was cancelled
            ..........
            selectedFolder: dialog.folder "Select a folder"
            ; same as above, only for folder selection
            ..........
            target: dialog.save "Save as..."
            ; gets full path of the file to save to
            ..........
            selectedFiles: dialog.multiple "Select some files"
            ; gets a block with the full paths of all selected files
            ..........
            dialog.filter: ["png" "jpg"] "Select an image"
            ; only shows PNG & JPG files
            ..........
            dialog.save.filter: #[
                Markdown: "md"
                Text: ["txt" "text"]
            ] "Save as..."
            ; shows a save dialog with a list of file types to choose from
            ..........
            dialog.color "Pick a color"
            ; => #ff8000 (or null, if the dialog was cancelled)
            ..........
            dialog.color: #orange "Pick a color"
            ; same as above, starting from orange
        """:
            #=======================================================
            if checkAttr("color"):
                var default = "#ffffff"
                if aColor.kind == Color:
                    default = ($aColor.l)[0..6]
                let (ok, value) = showColorDialog(x.s, default)
                push(if ok: newColor(value) else: VNULL)
                return

            var path: string
            if checkAttr("path"):
                path = aPath.s

            var filters: string
            if checkAttr("filter"):
                filters = getDialogFilters(aFilter)

            if hadAttr("folder"):
                let selection = showFolderDialog(x.s, path)
                push(if selection.len > 0: newString(selection) else: VNULL)
            elif hadAttr("save"):
                let selection = showSaveDialog(x.s, path, filters)
                push(if selection.len > 0: newString(selection) else: VNULL)
            else:
                let multiple = hadAttr("multiple")
                let selection = showFileDialog(x.s, path, filters, multiple)
                if selection.len == 0:
                    push(VNULL)
                elif multiple:
                    push(newStringBlock(selection))
                else:
                    push(newString(selection[0]))

    builtinWhen defined(UI), "popup",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "show popup dialog with given title and message and return result",
        args        = {
            "title"     : {String},
            "message"   : {String}
        },
        attrs       = {
            "info"              : ({Logical},"show informational popup"),
            "warning"           : ({Logical},"show popup as a warning"),
            "error"             : ({Logical},"show popup as an error"),
            "question"          : ({Logical},"show popup as a question"),
            "ok"                : ({Logical},"show an OK dialog (default)"),
            "okCancel"          : ({Logical},"show an OK/Cancel dialog"),
            "yesNo"             : ({Logical},"show a Yes/No dialog"),
            "yesNoCancel"       : ({Logical},"show a Yes/No/Cancel dialog"),
            "retryCancel"       : ({Logical},"show a Retry/Cancel dialog"),
            "retryAbortIgnore"  : ({Logical},"show an Abort/Retry/Ignore dialog"),
            "input"             : ({Logical,String},"show an input dialog and return the entered text - optionally, with given default value"),
            "password"          : ({Logical},"show an input dialog for passwords (the entered text is hidden)"),
            "literal"           : ({Logical},"return the literal value of the pressed button")
        },
        returns     = {Logical,Literal,String,Null},
        example     = """
            popup "Hello!" "This is a popup message"
            ; shows a message dialog with an OK button
            ; when the dialog is closed, it returns: true
            ..........
            if popup.yesNo "Hmm..." "Are you sure you want to continue?" [
                ; a Yes/No dialog will appear - if the user clicks YES,
                ; then the function will return true; thus we can do what
                ; we want here

            ]
            ..........
            popup.okCancel.literal "Hello" "Click on a button"
            ; => 'ok (if user clicked OK)
            ; => 'cancel (if user clicked Cancel)
            ..........
            name: popup.input "Hello" "What's your name?"
            ; => "John" (whatever the user typed)
            ; => null (if user clicked Cancel)
            ..........
            popup.input: "Arturo" "Hello" "What's your favorite language?"
            ; same as above, with "Arturo" as the default value
            ..........
            secret: popup.password "Login" "Enter your password:"
            ; => "1234" (or null, if user clicked Cancel)
        """:
            #=======================================================
            if hadAttr("password"):
                let (ok, value) = showInputDialog(x.s, y.s, hidden=true)
                push(if ok: newString(value) else: VNULL)
                return

            if checkAttr("input"):
                let default = if aInput.kind == String: aInput.s else: ""
                let (ok, value) = showInputDialog(x.s, y.s, default)
                push(if ok: newString(value) else: VNULL)
                return

            var popupIcon = InfoIcon
            var popupType = OKDialog

            if (hadAttr("info")):
                popupIcon = InfoIcon
            elif (hadAttr("warning")):
                popupIcon = WarningIcon
            elif (hadAttr("error")):
                popupIcon = ErrorIcon
            elif (hadAttr("question")):
                popupIcon = QuestionIcon

            if (hadAttr("ok")):
                popupType = OKDialog
            elif (hadAttr("okCancel")):
                popupType = OKCancelDialog
            elif (hadAttr("yesNo")):
                popupType = YesNoDialog
            elif (hadAttr("yesNoCancel")):
                popupType = YesNoCancelDialog
            elif (hadAttr("retryCancel")):
                popupType = RetryCancelDialog
            elif (hadAttr("retryAbortIgnore")):
                popupType = RetryAbortIgnoreDialog

            let res = showPopupDialog(x.s, y.s, popupType, popupIcon)


            if (hadAttr("literal")):
                push newLiteral(getLiteralDialogResult(popupType, res))
            else:
                push newLogical(getBooleanDialogResult(popupType, res))

    builtinWhen defined(UI), "unclip",
        alias       = unaliased,
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "get clipboard content",
        args        = NoArgs,
        attrs       = NoAttrs,
        returns     = {String},
        example     = """
            ; paste something into the clipboard (optionally)
            clip "this is something to be pasted into the clipboard"

            ; now, let's fetch whatever there is in the clipboard
            unclip
            ; => "this is something to be pasted into the clipboard"
        """:
            #=======================================================
            push newString(getClipboard())

    builtinWhen defined(UI), "webview",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "show webview window with given url or html source",
        args        = {
            "content"   : {String,Literal}
        },
        attrs       = {
            "title"     : ({String},"set window title"),
            "width"     : ({Integer},"set window width"),
            "height"    : ({Integer},"set window height"),
            "fixed"     : ({Logical},"window shouldn't be resizable"),
            "maximized" : ({Logical},"start in maximized mode"),
            "fullscreen": ({Logical},"start in fullscreen mode"),
            "borderless": ({Logical},"show as borderless window"),
            "topmost"   : ({Logical},"set window as always-on-top"),
            "debug"     : ({Logical},"add inspector console"),
            "on"        : ({Dictionary},"execute code on specific events"),
            "inject"    : ({String},"inject JS code on webview initialization"),
            "menu"      : ({Block,Dictionary},"add a menu bar with given menus & items")
        },
        returns     = {Nothing},
        example     = """
        webview "Hello world!"
        ; (opens a webview windows with "Hello world!")
        ..........
        webview .width:  200 
                .height: 300
                .title:  "My webview app"
        ; (opens a webview with given attributes)
        ---
            <h1>This is my webpage</h1>
            <p>
                This is some content
            </p>
        ..........
        webview.menu: [
            "File" [
                "Open"  [ print "opening..." ]
                "Share" [
                    "Email" [ print "sharing..." ]
                    --
                    "More..." [ print "more..." ]
                ]
                --
                "Quit"  [ window\close ]
            ]
            "Help" [
                "About" [ popup "About" "My app" ]
            ]
        ] "<h1>My app</h1>"
        ; opens a webview with a menu bar:
        ; - each menu or item is a label followed by a block,
        ;   with either the code to run, or the submenu's items
        ; - `--` adds a separator
        """:
            #=======================================================
            var title = "Arturo"
            var width = 640
            var height = 480
            var fixed = (hadAttr("fixed"))
            var maximized = (hadAttr("maximized"))
            var fullscreen = (hadAttr("fullscreen"))
            var borderless = (hadAttr("borderless"))
            var topmost = (hadAttr("topmost"))
            var withDebug = (hadAttr("debug"))
            var inject: string
            var on: ValueDict

            if checkAttr("title"): title = aTitle.s
            if checkAttr("width"): width = aWidth.i
            if checkAttr("height"): height = aHeight.i
            if checkAttr("inject"): inject = aInject.s
            
            if checkAttr("on"): on = aOn.d
            else: on = newOrderedTable[string,Value]()

            var menus: seq[Menu]
            if checkAttr("menu"):
                proc isSeparator(v: Value): bool =
                    v.kind == Symbol and v.m == doubleminus

                # a block made only of label/block pairs (and separators)
                # is a submenu; any other block is the code to run
                proc isSubmenu(blk: Value): bool =
                    if blk.a.len == 0: return false
                    var i = 0
                    while i < blk.a.len:
                        if blk.a[i].isSeparator:
                            i += 1
                        elif blk.a[i].kind == String and i + 1 < blk.a.len and blk.a[i+1].kind == Block:
                            i += 2
                        else:
                            return false
                    true

                proc menuAction(code: Value): MenuAction =
                    result = proc() =
                        let prevSP = SP
                        try:
                            execUnscoped(code)
                        except VError as e:
                            showError(e)
                        except CatchableError, Defect:
                            showError(VError(getCurrentException()))
                        finally:
                            dropUntil(prevSP)

                proc toMenu(title: string, items: Value): Menu =
                    result = newMenu(title)
                    var i = 0
                    while i < items.a.len:
                        let item = items.a[i]
                        if item.isSeparator:
                            discard result.addSeparator()
                            i += 1
                        elif item.kind == String and i + 1 < items.a.len and items.a[i+1].kind == Block:
                            let content = items.a[i+1]
                            if content.isSubmenu:
                                discard result.addSubmenu(item.s, toMenu(item.s, content))
                            else:
                                discard result.addItem(item.s, menuAction(content))
                            i += 2
                        else:
                            showWrongValueAttrTypeError("webview", "menu", item, "a :string label followed by a :block - or -- for a separator")

                if aMenu.kind == Dictionary:
                    for (title, items) in aMenu.d.pairs:
                        if items.kind != Block:
                            showWrongValueAttrTypeError("webview", "menu", items, "a :block of menu items")
                        menus.add(toMenu(title, items))
                else:
                    var i = 0
                    while i < aMenu.a.len:
                        let title = aMenu.a[i]
                        if title.kind != String or i + 1 >= aMenu.a.len or aMenu.a[i+1].kind != Block:
                            showWrongValueAttrTypeError("webview", "menu", title, "a :string menu title followed by a :block of items")
                        menus.add(toMenu(title.s, aMenu.a[i+1]))
                        i += 2

            var content = x.s

            let wv: Webview = newWebview(
                title       = title, 
                content     = content, 
                width       = width, 
                height      = height, 
                resizable   = not fixed, 
                maximized   = maximized,
                fullscreen  = fullscreen,
                borderless  = borderless,
                topmost     = topmost,
                debug       = withDebug,
                initializer = inject,
                callHandler = proc (call: WebviewCallKind, value: Value): Value =
                    result = VNULL
                    if call==FunctionCall:
                        if SymExists(value.d["method"].s) and GetSym(value.d["method"].s).kind==Function:
                            let prevSP = SP

                            let fun = GetSym(value.d["method"].s)
                            for v in value.d["args"].a.reversed:
                                push(v)

                            if fun.fnKind==UserFunction:
                                let fid = hash(value.d["method"].s)
                                execFunction(fun, fid)
                            else:
                                fun.action()()

                            if SP > prevSP:
                                result = stack.pop()

                    elif call==ExecuteCode:
                        let prevSP = SP
                        try:
                            let parsed = doParse(value.s, isFile=false)
                            if not isNil(parsed):
                                execUnscoped(parsed)
                            if SP > prevSP:
                                result = stack.pop()
                        except VError as e:
                            showError(e)
                        except CatchableError, Defect:
                            let e = getCurrentException()
                            showError(VError(e))
                        finally:
                            dropUntil(prevSP)
                        
                    elif call==WebviewEvent:
                        if (let onEvent = on.getOrDefault(value.s, nil); not onEvent.isNil):
                            execUnscoped(onEvent)
                    else:
                        discard
            )

            builtin "eval",
                alias       = unaliased, 
                op          = opNop,
                rule        = PrefixPrecedence,
                description = "Evaluate JavaScript code in active webview",
                args        = {
                    "js": {String}
                },
                attrs       = NoAttrs,
                returns     = {Integer,Nothing},
                example     = """
                """:
                    #=======================================================
                    wv.evaluate(x.s)

            # necessary so that "__webviewWindow" is available
            execInternal("Ui/window")

            let emptyvarr: ValueArray = @[]
            ActiveWindow = generateNewObject(getType("__webviewWindow"),emptyvarr)
            ActiveWindow.o["title"] = newString(title)
            ActiveWindow.o["maximizable?"] = newLogical(true)
            ActiveWindow.o["minimizable?"] = newLogical(true)
            ActiveWindow.o["topmost?"] = newLogical(topmost)

            ActiveWindow.o["_setTitle"] = adhocPrivate({"title": {String}}, NoAttrs):
                push(newLogical(webview_set_title(wv, cstring(x.s)) == OK))

            ActiveWindow.o["_isVisible"] = adhocPrivate(NoArgs, NoAttrs):
                push(newLogical(wv.getWindow().isVisible()))

            ActiveWindow.o["_isFocused"] = adhocPrivate(NoArgs, NoAttrs):
                push(newLogical(wv.getWindow().isFocused()))

            ActiveWindow.o["_isFullscreen"] = adhocPrivate(NoArgs, NoAttrs):
                push(newLogical(wv.getWindow().isFullscreen()))

            ActiveWindow.o["_isMaximized"] = adhocPrivate(NoArgs, NoAttrs):
                push(newLogical(wv.getWindow().isMaximized()))

            ActiveWindow.o["_maximize"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().maximize()
            
            ActiveWindow.o["_unmaximize"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().unmaximize()

            ActiveWindow.o["_isMinimized"] = adhocPrivate(NoArgs, NoAttrs):
                push(newLogical(wv.getWindow().isMinimized()))

            ActiveWindow.o["_minimize"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().minimize()
            
            ActiveWindow.o["_unminimize"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().unminimize()
        
            ActiveWindow.o["_fullscreen"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().fullscreen()
        
            ActiveWindow.o["_unfullscreen"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().unfullscreen()

            ActiveWindow.o["_topmost"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().set_topmost_window()
        
            ActiveWindow.o["_untopmost"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().unset_topmost_window()

            ActiveWindow.o["_getSize"] = adhocPrivate(NoArgs, NoAttrs):
                let sz = wv.getWindow().getSize()
                push(newBlock(@[newInteger(sz.width), newInteger(sz.height)]))

            ActiveWindow.o["_setSize"] = adhocPrivate({"size": {Block}}, NoAttrs):
                wv.getWindow().setSize(WindowSize(width: x.a[0].i, height: x.a[1].i))

            ActiveWindow.o["_getMinSize"] = adhocPrivate(NoArgs, NoAttrs):
                let sz = wv.getWindow().getMinSize()
                push(newBlock(@[newInteger(sz.width), newInteger(sz.height)]))

            ActiveWindow.o["_setMinSize"] = adhocPrivate({"size": {Block}}, NoAttrs):
                wv.getWindow().setMinSize(WindowSize(width: x.a[0].i, height: x.a[1].i))

            ActiveWindow.o["_getMaxSize"] = adhocPrivate(NoArgs, NoAttrs):
                let sz = wv.getWindow().getMaxSize()
                push(newBlock(@[newInteger(sz.width), newInteger(sz.height)]))

            ActiveWindow.o["_setMaxSize"] = adhocPrivate({"size": {Block}}, NoAttrs):
                wv.getWindow().setMaxSize(WindowSize(width: x.a[0].i, height: x.a[1].i))

            ActiveWindow.o["_getPosition"] = adhocPrivate(NoArgs, NoAttrs):
                let pos = wv.getWindow().getPosition()
                push(newBlock(@[newInteger(pos.x), newInteger(pos.y)]))

            ActiveWindow.o["_setPosition"] = adhocPrivate({"pos": {Block}}, NoAttrs):
                wv.getWindow().setPosition(WindowPosition(x: x.a[0].i, y: x.a[1].i))

            ActiveWindow.o["center"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().center()

            ActiveWindow.o["_show"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().show()
                
            ActiveWindow.o["_hide"] = adhocPrivate(NoArgs, NoAttrs):
                wv.getWindow().hide()

            ActiveWindow.o["_setFocused"] = adhocPrivate({"val": {Logical}}, NoAttrs):
                wv.getWindow().setFocused(isTrue(x))

            ActiveWindow.o["_setClosable"] = adhocPrivate({"val": {Logical}}, NoAttrs):
                wv.getWindow().setClosable(isTrue(x))

            ActiveWindow.o["_setMaximizable"] = adhocPrivate({"val": {Logical}}, NoAttrs):
                wv.getWindow().setMaximizable(isTrue(x))

            ActiveWindow.o["_setMinimizable"] = adhocPrivate({"val": {Logical}}, NoAttrs):
                wv.getWindow().setMinimizable(isTrue(x))
            
            ActiveWindow.o["close"] = adhocPrivate(NoArgs, NoAttrs):
                push(newLogical(wv.webview_terminate() == OK))

            ActiveWindow.o["evaluate"] = adhocPrivate({"code": {String}}, NoAttrs):
                wv.evaluate(x.s)

            SetSym("window", ActiveWindow)

            wv.show(menus)

    when defined(UI):

        constant "window",
            alias       = unaliased,
            description = "the main active window":
                ActiveWindow
