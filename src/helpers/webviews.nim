#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/webview.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import os, osproc, strutils
import vm/errors

when defined(UI):
    import asyncdispatch, std/json

    import extras/[uiticker, webview]
    when defined(macosx):
        import extras/menubar
    import helpers/jsonobject
    import helpers/parallelism
    import helpers/url
    import helpers/windows
    import vm/checks
    import vm/values/value
    import vm/values/custom/[verror, vsymbol]

    export webview

#=======================================
# Types
#=======================================

when defined(UI):
    type
        WebviewCallKind* = enum
            FunctionCall,
            ExecuteCode,
            WebviewEvent,
            UnrecognizedCall

        WebviewCallHandler* = proc (call: WebviewCallKind, value: Value): Value

#=======================================
# Variables
#=======================================

when defined(UI):
    var
        mainWebview* {.global.}      : Webview
        mainCallHandler* {.global.}  : WebviewCallHandler

#=======================================
# Forward declarations
#=======================================

when defined(UI):
    proc getWindow*(w: Webview): Window 

#=======================================
# Methods
#=======================================

proc openChromeWindow*(port: int, flags: seq[string] = @[]) =
    var args = @[
        "--app=http://localhost:" & port.intToStr & "/ ",
        "--disable-http-cache",
        "--disable-background-networking",
        "--disable-background-timer-throttling", 
        "--disable-backgrounding-occluded-windows", 
        "--disable-breakpad", 
        "--disable-client-side-phishing-detection", 
        "--disable-default-apps", 
        "--disable-dev-shm-usage", 
        "--disable-infobars", 
        "--disable-extensions", 
        "--disable-features=site-per-process", 
        "--disable-hang-monitor", 
        "--disable-ipc-flooding-protection", 
        "--disable-popup-blocking", 
        "--disable-prompt-on-repost", 
        "--disable-renderer-backgrounding", 
        "--disable-sync", 
        "--disable-translate", 
        "--disable-windows10-custom-titlebar", 
        "--metrics-recording-only", 
        "--no-first-run", 
        "--no-default-browser-check", 
        "--safebrowsing-disable-auto-update", 
        "--enable-automation", 
        "--password-store=basic", 
        "--use-mock-keychain"
    ]

    for flag in flags:
        args &= flag.strip

    var chromeBinaries: seq[string]
    var chromePath: string

    when hostOS == "macosx":
        chromeBinaries = @[
            r"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            r"/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary",
            r"/Applications/Chromium.app/Contents/MacOS/Chromium",
            r"/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
            r"/usr/bin/google-chrome-stable",
            r"/usr/bin/google-chrome",
            r"/usr/bin/chromium",
            r"/usr/bin/chromium-browser"
        ]
    elif hostOS == "windows":
        chromeBinaries = @[
            getEnv("LocalAppData") & r"/Google/Chrome/Application/chrome.exe",
            getEnv("ProgramFiles") & r"/Google/Chrome/Application/chrome.exe",
            getEnv("ProgramFiles(x86)") & r"/Google/Chrome/Application/chrome.exe",
            getEnv("LocalAppData") & r"/Chromium/Application/chrome.exe",
            getEnv("ProgramFiles") & r"/Chromium/Application/chrome.exe",
            getEnv("ProgramFiles(x86)") & r"/Chromium/Application/chrome.exe",
            getEnv("ProgramFiles(x86)") & r"/Microsoft/Edge/Application/msedge.exe",
            getEnv("ProgramFiles") & r"/Microsoft/Edge/Application/msedge.exe"
        ]
    elif hostOS == "linux":
        chromeBinaries = @[
            r"/usr/bin/google-chrome-stable",
            r"/usr/bin/google-chrome",
            r"/usr/bin/chromium",
            r"/usr/bin/chromium-browser",
            r"/snap/bin/chromium"
        ]

    for bin in chromeBinaries:
        if fileExists(bin):
            chromePath = bin
            break

    if chromePath == "":
        Error_CompatibleBrowserNotFound()
    else:
        let command = chromePath.replace(" ", r"\ ") & " " & args.join(" ")
        if execCmd(command) != 0:
            Error_CompatibleBrowserCouldNotOpenWindow()

when defined(UI):

    # proc startWebView*(content: string): Webview =
    #     result = webview_create(1)
    #     result.webview_set_title("This is a - successful - test".cstring)
    #     result.webview_set_size(320.cint, 480.cint, Default)
    #     result.webview_set_html(content.cstring)
    #     result.webview_run()
    #     result.webview_destroy()

    proc newWebView*(title       : string                = "Arturo", 
                     content     : string                = "", 
                     width       : int                   = 640, 
                     height      : int                   = 480, 
                     resizable   : bool                  = true, 
                     maximized   : bool                  = false,
                     fullscreen  : bool                  = false,
                     borderless  : bool                  = false,
                     topmost     : bool                  = false,
                     debug       : bool                  = false, 
                     initializer : string                = "",
                     callHandler : WebviewCallHandler    = nil): Webview =

        result = webview_create(debug.cint)
        discard webview_set_title(result, title=title.cstring)
        discard webview_set_size(result, width.cint, height.cint, if resizable: Constraints.Default else: Constraints.Fixed)
        discard webview_init(result,(
            (static readFile(parentDir(currentSourcePath()) & "/webviews.js")) & 
            "\n" & 
            initializer
        ).cstring)

        if maximized:
            result.getWindow().maximize()

        if fullscreen:
            result.getWindow().fullscreen()

        if borderless:
            result.getWindow().makeBorderless()
            result.getWindow().show()

        if topmost or borderless:
            result.getWindow().topmost()

        let handler = proc (seq: ccstring, req: ccstring, arg: pointer) {.cdecl.} =
            var request = parseJson($(cast[cstring](req)))

            let mode = request.elems[0].str
            let value = valueFromJson(request.elems[1].str)

            var res = 0
            var callKind: WebviewCallKind
            var returned: cstring = "{}"

            case mode:
                of "call"   : callKind = FunctionCall
                of "exec"   : callKind = ExecuteCode
                of "event"  : callKind = WebviewEvent
                else        : 
                    res = 1
                    callKind = UnrecognizedCall


            if callKind != UnrecognizedCall:
                returned = jsonFromValue(mainCallHandler(callKind, value), pretty=false).cstring

            discard webview_return(mainWebview, cast[cstring](seq), res.cint, returned)

        mainWebview = result
        mainCallHandler = callHandler
        discard result.webview_bind("callback", handler, cast[pointer](0))

        # (only now: on Windows, a page that is already loading
        # wouldn't get the above - not before it's reloaded)
        if content.isUrl():
            discard webview_navigate(result, content.cstring)
        else:
            discard webview_set_html(result, content.cstring)

    var pumpingScheduler {.global.} = false

    proc uiTick() {.cdecl.} =
        # keeps Arturo's async machinery (tasks, events, timers...)
        # going, while the webview's event loop is running - since
        # otherwise, nothing would run it until the window is closed
        if pumpingScheduler or not onMainFiber():
            return
        if readyLen() == 0 and not hasPendingOperations():
            return

        pumpingScheduler = true
        try:
            pumpScheduler(0)
        except VError as e:
            showError(e)
        except CatchableError, Defect:
            showError(VError(getCurrentException()))
        finally:
            pumpingScheduler = false

    proc show*(w: Webview, menus: seq[Menu] = @[]) =
        if menus.len > 0:
            w.getWindow().setMenus(menus)
        else:
            when defined(macosx):
                # the standard macOS menus (app, Edit, View, Window, Help)
                # - without an Edit menu, e.g. copy/paste don't work
                generateDefaultMainMenu()

        startUiTicker(10, uiTick)

        discard webview_run(w)
        discard webview_destroy(w)

    proc evaluate*(w: Webview, js: string) =
        discard webview_eval(w, js.cstring)

    proc getWindow*(w: Webview): Window =
        webview_get_window(w)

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

    proc toMenu*(title: string, items: Value, action: proc (code: Value): MenuAction): Menu =
        ## a menu out of given block of items: label/block pairs - with each
        ## block being either a submenu or the code to run (through `action`)
        ## - and `--` for separators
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
                    discard result.addSubmenu(item.s, toMenu(item.s, content, action))
                else:
                    discard result.addItem(item.s, action(content))
                i += 2
            else:
                showWrongValueAttrTypeError("webview", "menu", item, "a :string label followed by a :block - or -- for a separator")
