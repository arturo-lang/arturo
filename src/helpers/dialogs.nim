#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/dialogs.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import strutils

import extras/pfd

export pfd

#=======================================
# Helpers
#=======================================

proc getLiteralDialogResult*(dialog: DialogType, res: DialogResult): string =
    case dialog:
        of OKDialog: result = "ok"
        of OKCancelDialog: result = if res == OKResult: "ok" else: "cancel"
        of YesNoDialog: result = if res == YesResult: "yes" else: "no"
        of YesNoCancelDialog:
            if res == YesResult: result = "yes"
            elif res == NoResult: result = "no"
            else: result = "cancel"
        of RetryCancelDialog: result = if res == RetryResult: "retry" else: "cancel"
        of RetryAbortIgnoreDialog:
            if res == RetryResult: result = "retry"
            elif res == AbortResult: result = "abort"
            else: result = "ignore"

proc getBooleanDialogResult*(dialog: DialogType, res: DialogResult): bool =
    case dialog:
        of OKDialog: result = true
        of OKCancelDialog: result = res == OKResult
        of YesNoDialog: result = res == YesResult
        of YesNoCancelDialog: result = res == YesResult
        of RetryCancelDialog: result = res == RetryResult
        of RetryAbortIgnoreDialog: result = res == RetryResult

#=======================================
# Methods
#=======================================

proc showAlertDialog*(title: string, msg: string, icon: DialogIcon = InfoIcon) =
    pfd_notification(title.cstring, msg.cstring, icon)

proc showPopupDialog*(title: string, msg: string, dialog: DialogType, icon: DialogIcon = InfoIcon): DialogResult =
    pfd_message(title.cstring, msg.cstring, dialog, icon)

proc fromDialogResult(cresult: cstring): string =
    result = $cresult
    pfd_free(cresult)

proc showFileDialog*(title: string, path: string, filters: string = "", multiple = false): seq[string] =
    let selection = fromDialogResult(pfd_select_file(title.cstring, path.cstring, filters.cstring, multiple.cint))
    if selection.len > 0:
        result = selection.splitLines()

proc showFolderDialog*(title: string, path: string): string =
    fromDialogResult(pfd_select_folder(title.cstring, path.cstring))

proc showSaveDialog*(title: string, path: string, filters: string = ""): string =
    fromDialogResult(pfd_save_file(title.cstring, path.cstring, filters.cstring))

proc showInputDialog*(title: string, msg: string, default: string = "", hidden = false): (bool, string) =
    var ok: cint
    let value = fromDialogResult(pfd_input(title.cstring, msg.cstring, default.cstring, hidden.cint, ok))
    (ok != 0, value)

proc showColorDialog*(title: string, default: string = "#ffffff"): (bool, string) =
    ## colors come and go as "#rrggbb"
    var ok: cint
    let value = fromDialogResult(pfd_color(title.cstring, default.cstring, ok))
    (ok != 0, value)
