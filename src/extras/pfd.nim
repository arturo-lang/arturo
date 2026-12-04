#=======================================================
# nim-portable-dialogs
# Sam Hocevar's Portable File Dialogs wrapper
# for Nim
#
# (c) 2019-2026 Yanis Zafirópulos
# 
# @license: see LICENSE file
# @file: extras/pfd.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import os

#=======================================
# Compilation & Linking
#=======================================

when defined(windows):
    {.compile("pfd/pfd.cc","-std=c++11 -static-libstdc++ -DSTRSAFE_NO_DEPRECATE").}
else:
    {.compile("pfd/pfd.cc","-std=c++11").}

{.passC: "-I" & parentDir(currentSourcePath()) .}

when defined(windows):
    {.passL:"-static-libstdc++ -L -lversion -lole32 -luuid -lshell32 -luser32 -lkernel32 -lgdi32 -lcomctl32 -lcomdlg32 -loleaut32".}
elif not defined(macosx):
    # (on macOS, linking is done by clang++, with libc++ already)
    {.passL:"-lstdc++".}

#=======================================
# Types
#=======================================

type
    DialogIcon* {.size: sizeof(cint).} = enum
        # (same values as pfd's `icon`)
        InfoIcon = 0
        WarningIcon = 1
        ErrorIcon = 2
        QuestionIcon = 3

    DialogType* {.size: sizeof(cint).} = enum
        OKDialog = 0
        OKCancelDialog = 1
        YesNoDialog = 2
        YesNoCancelDialog = 3
        RetryCancelDialog = 4
        RetryAbortIgnoreDialog = 5

    DialogResult* {.size: sizeof(cint).} = enum
        CancelResult = -1
        OKResult = 0
        YesResult = 1
        NoResult = 2
        AbortResult = 3
        RetryResult = 4
        IgnoreResult = 5

#=======================================
# Function prototypes
#=======================================

{.push header: "pfd/pfd.h", cdecl.}

proc pfd_notification*(title: cstring, message: cstring, ic: DialogIcon) {.importc.}
proc pfd_message*(title: cstring, message: cstring, tp: DialogType, ic: DialogIcon):DialogResult {.importc.}
proc pfd_select_folder*(title: cstring, path: cstring): cstring {.importc.}
proc pfd_select_file*(title: cstring, path: cstring, filters: cstring, multiple: cint): cstring {.importc.}
proc pfd_save_file*(title: cstring, path: cstring, filters: cstring): cstring {.importc.}
proc pfd_input*(title: cstring, message: cstring, defaultValue: cstring, hidden: cint, ok: var cint): cstring {.importc.}
proc pfd_color*(title: cstring, defaultColor: cstring, ok: var cint): cstring {.importc.}
proc pfd_free*(str: cstring) {.importc.}

{.pop.}