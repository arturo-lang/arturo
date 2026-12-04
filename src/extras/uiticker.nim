#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: extras/uiticker.nim
#=======================================================

## A periodic callback, called from the UI's own event loop
## (e.g. while a webview is open) - on the main thread

#=======================================
# Libraries
#=======================================

import os

#=======================================
# Compilation & Linking
#=======================================

{.passC: "-I" & parentDir(currentSourcePath()) .}

when defined(linux) or defined(freebsd):
    {.compile("uiticker/uiticker.c", staticExec("pkg-config --cflags glib-2.0")).}
    {.passL: staticExec("pkg-config --libs glib-2.0") .}
elif defined(macosx):
    {.compile: "uiticker/uiticker.c".}
    {.passL: "-framework CoreFoundation".}
elif defined(windows):
    {.compile: "uiticker/uiticker.c".}
    {.passL: "-luser32".}

#=======================================
# Types
#=======================================

type
    UiTickerCallback* = proc() {.cdecl.}

#=======================================
# Function prototypes
#=======================================

proc startUiTicker*(ms: cint, fn: UiTickerCallback) {.importc: "start_ui_ticker", header: "uiticker/uiticker.h".}
