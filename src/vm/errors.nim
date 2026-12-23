#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/errors.nim
#=======================================================

## Error handling for the VM.

# TODO(VM/errors) cleanup & re-enable error-related unittests
#  they have all been temporarily disabled due to the error system rewrite
#  labels: error handling, unit-test, critical

# TODO(VM/errors) make sure we catch/template all system errors
#  for example, there are regex-related errors or other that
#  can trigger uncatchable errors (but I don't remember right now
#  how to reproduce). We should treat them all uniformly and with a nice
#  message, etc ;-)
#  labels: error handling, enhancement

# TODO(VM/errors) add proper color "coding" in error templates
#  for example, types could be annotated in a specific way.
#  pretty much like function names (in calls) are shown in white-bold,
#  but I'm not even sure this works consistently. So, that has to be
#  fixed too...
#  labels: error handling, enhancement

# TODO(VM/errors) general cleanup needed
#  labels: error handling,cleanup

#=======================================
# Libraries
#=======================================

when not defined(WEB):
    import os, terminal
    import std/with
import sequtils, sets, strformat, strutils, sugar

import helpers/strings
import helpers/terminal

import vm/runtime
import vm/values/custom/verror

#=======================================
# Types
#=======================================

type
    ReturnTriggered*    = ref object of Defect
    BreakTriggered*     = ref object of Defect
    ContinueTriggered*  = ref object of Defect

#=======================================
# Constants
#=======================================

const
    MaxIntSupported     = $(sizeof(int) * 8)

    UseUnicodeChars     = true

    HorizLine           = when UseUnicodeChars: "\u2550" else: "="
    VertLine {.used.}   = when UseUnicodeChars: "\u2503" else: "|"
    VertLineD {.used.}  = when UseUnicodeChars: "\u2551" else: "|"
    ArrowRight {.used.} = when UseUnicodeChars: "\u25ba" else: ">"
    LeftBracket         = when UseUnicodeChars: "\u2561" else: "["
    RightBracket        = when UseUnicodeChars: "\u255E" else: "]"
    WarningSign         = when UseUnicodeChars: "\u25b2" else: "!"
    ThinVertLine        = when UseUnicodeChars: "\u2502" else: "|"

#=======================================
# Variables
#=======================================

var
    CurrentLine*    : int       = 0

    IsRepl*         : bool = false
    Interrupted*    : bool = false      ## set on Ctrl+C in the REPL, checked by the VM

    NoWarnings*     : bool = false      ## set with `--rogue`
    Warned          : HashSet[string]   ## the warnings already shown (each one, only once)

#=======================================
# Web-runtime environment
#=======================================

when defined(WEB):
    type WebEnvKind* = enum
        WebBrowser, WebNodeJS, WebDeno, WebUnknown

    {.emit:
    """
    // Nim's `quit` emits a bare `exit(code)`; shim it so it works in every JS host.
    if (typeof globalThis.exit === 'undefined') {
        globalThis.exit = function (code) {
            if (typeof Deno !== 'undefined') { try { Deno.exit(code | 0); } catch (_) {} return; }
            if (typeof process !== 'undefined' && typeof process.exit === 'function') {
                process.exit(code | 0); return;
            }
            // browser: nothing to exit
        };
    }
    """.}

    proc jsIsDeno(): bool      {.importjs: "(typeof Deno !== 'undefined')".}
    proc jsIsNodeJS(): bool    {.importjs: "(typeof process !== 'undefined' && !!(process.versions && process.versions.node))".}
    proc jsIsBrowser(): bool   {.importjs: "(typeof window !== 'undefined' && typeof window.document !== 'undefined')".}

    proc detectWebEnv(): WebEnvKind =
        if jsIsDeno(): WebDeno
        elif jsIsNodeJS(): WebNodeJS
        elif jsIsBrowser(): WebBrowser
        else: WebUnknown

    let WebEnv* = detectWebEnv()

    proc consoleError*(s: cstring) {.importjs: "console.error(#)".}
    proc consoleWarn*(s: cstring) {.importjs: "console.warn(#)".}

#=======================================
# Helpers
#=======================================

# Check environment

proc getCurrentContext(e: VError): string =
    if e.kind == CmdlineErr: return ""
    if IsRepl: return " <repl> "
    return " <script> "

proc getMaxWidth(): int =
    when not defined(WEB):
        terminalWidth()
    else:
        80

# General formatting

func applyEmphasis(s: string, before, after: string): string =
    ## Replace `_text_` markers with `before`/`after`, but only
    ## around whole words - so that underscores inside identifiers,
    ## paths, keys, user messages, etc are left alone
    func isWordChar(c: char): bool {.inline.} =
        c.isAlphaNumeric or c == '_' or ord(c) >= 128

    result = newStringOfCap(s.len)
    var i = 0
    while i < s.len:
        if s[i] == '_' and (i == 0 or not s[i-1].isWordChar) and
           i+1 < s.len and s[i+1] notin {' ', '\t', '\n', '\r', '_'}:
            # look for the closing marker, on the same line
            var closing = -1
            var j = i + 2
            while j < s.len and s[j] != '\n':
                if s[j] == '_' and s[j-1] notin {' ', '\t', '_'} and
                   (j+1 == s.len or not s[j+1].isWordChar):
                    closing = j
                    break
                inc j

            if closing != -1:
                result.add before
                result.add s[i+1 ..< closing]
                result.add after
                i = closing + 1
                continue

        result.add s[i]
        inc i

proc processPseudomarkdown(s: string): string =
    result =
        when not defined(WEB):
            s.applyEmphasis(bold(), resetColor())
        else:
            s

proc formatMessage(s: string): string =
    var ret = s.processPseudomarkdown()
               #.replacef(re":([a-z]+)",fmt("{fg(magentaColor)}:$1{resetColor}"))

    ret = indent(strip(dedent(ret)), 2)

    return ret

when not defined(WEB):
    func lineTrunc(s: string, padding: int): string =
        let lines = s.splitLines()
        if lines.len > 5:
            result = lines[0..4].join("\n")
            result &= "\n" & "..."
            result = strip(result)
        else:
            result = s

        result = indent(result, padding)

func `~~`*(s: string, inputs: seq[string]): string =
    var replacements: seq[string]
    var finalS = s
    when not defined(WEB):
        for line in s.splitLines():
            var i = 0
            while i < line.len - 1:
                if line[i] == '$' and line[i + 1] in {'$', '#'}:
                    if line[i + 1] == '$':
                        let ind = line.realFind("$$")
                        replacements.add(strip(lineTrunc(strip(inputs[replacements.len]),ind)))
                    else:
                        replacements.add(inputs[replacements.len])
                    i += 2
                else:
                    inc i
    else:
        replacements = inputs

    finalS = finalS.replace("$$", "$#")
    return finalS % replacements

# Error messages

# Line markers also say which file they come from:
# the upper bits are an index into SourceFiles, with 0 being
# the entry script. Frames alone can't tell: a block runs
# wherever it's passed to, not where it was written

const
    LineBits = 20
    LineMask = (1 shl LineBits) - 1
    UnknownFile = 4095

var SourceFiles: seq[string] = @[""]

proc sourceFileId*(path: string): int =
    ## Get id of given source file, registering it if needed
    if FSP == 0 or path == entryFrame().path:
        return 0

    result = SourceFiles.find(path)
    if result == -1:
        if SourceFiles.len >= UnknownFile:
            return UnknownFile
        SourceFiles.add(path)
        result = SourceFiles.len - 1

func lineMarker*(line: int, fileId: int): int {.inline.} =
    (fileId shl LineBits) or min(line, LineMask)

func notThereYet*(marker: int): int {.inline.} =
    ## The same line - but from before we entered a function: none of its own
    ## lines has run yet. (And none may ever do: code that's compiled, or
    ## from a string, has no lines at all)
    -abs(marker)

func markerLine*(marker: int): int {.inline.} =
    abs(marker) and LineMask

proc markerFile*(marker: int): lent string =
    ## Get source file of given line marker.
    ## No copies: this is also used from the fault handler
    let id = abs(marker) shr LineBits
    if marker == 0 or id == UnknownFile:
        return currentFrame().path
    if id == 0:
        return entryFrame().path
    return SourceFiles[id]

when not defined(WEB):
    proc currentSourceFolder*(): string =
        ## The folder of the file the running code was written in. That's
        ## not always the one that runs it: e.g. a block we pass to
        ## a function from another file, is still a block of ours
        let id = CurrentLine shr LineBits
        if CurrentLine <= 0 or id == UnknownFile: currentFrame().folder
        elif id == 0: entryFrame().folder
        else: splitFile(SourceFiles[id]).dir

proc captureContext*(e: VError) =
    ## Record the current file & line in given error.
    ## To be called when the error is raised: by the time it reaches
    ## any handler, the frames it was raised in will be long gone
    if e.context.file == "" and FSP > 0:
        e.context.line = markerLine(CurrentLine)
        e.context.file = markerFile(CurrentLine)

proc toVError*(e: ref Exception): VError =
    ## Make whatever reached the top level printable:
    ## not everything that gets there is an actual VError
    if e of VError:
        return VError(e)

    let msg =
        if e of BreakTriggered: "`break` outside of a loop"
        elif e of ContinueTriggered: "`continue` outside of a loop"
        elif e of ReturnTriggered: "`return` outside of a function"
        else: e.msg

    # (at least, let's get the kind right)
    let kind =
        if e of KeyError or e of IndexDefect: IndexErr
        elif e of ValueError or e of RangeDefect: ValueErr
        elif e of ArithmeticDefect or e of FloatingPointDefect: ArithmeticErr
        elif e of IOError or e of OSError: SystemErr
        else: RuntimeErr

    result = toError(kind, msg)
    result.captureContext()

proc printError(s: string) =
    when not defined(WEB):
        # (whatever has been printed so far comes first)
        stdout.flushFile()
        if NoErrorColors:
            # (any colors already in there, e.g. from the
            # message itself, have to go too)
            stderr.writeLine s.stripColors()
        else:
            stderr.writeLine s
    else:
        echo s

proc printErrorHeader(e: VError) {.used.} =
    let preHeader =
        fg(redColor) & "{HorizLine}{HorizLine}{LeftBracket} ".fmt &
        bold(redColor) & (e.kind.label) &
        fg(redColor) & " {RightBracket}".fmt

    let postHeader =
        getCurrentContext(e) &
        "{HorizLine}{HorizLine}".fmt &
        resetColor()

    let middleStretch = getMaxWidth() - preHeader.realLen() - postHeader.realLen()

    printError ""
    printError preHeader & repeat(HorizLine, middleStretch) & postHeader

proc printErrorKindDescription(e: VError) {.used.} =
    if e.kind.description != "":
        printError ""
        printError indent(e.kind.description, 2) & resetColor

proc printErrorMessage(e: VError) {.used.} =
    printError ""
    printError strip(indent(dedent(formatMessage(e.msg)), 2), chars={'\n'})

proc printCodePreview(e: VError) {.used.} =
    when (not defined(NOERRORLINES)) and (not defined(BUNDLE)) and (not defined(WEB)):
        if (not IsRepl) and (e.kind != CmdlineErr) and (e.kind != ProgramErr) :
            captureContext(e)

            if e.context.file == "":
                return

            printError ""
            printError "  " & fg(grayColor) & "{VertLine} ".fmt & bold(grayColor) & "File: " & fg(grayColor) & e.context.file
            printError "  " & fg(grayColor) & "{VertLine} ".fmt & bold(grayColor) & "Line: " & fg(grayColor) & $(e.context.line)

            # nothing to show, if the source isn't around
            # (e.g. bytecode on its own)
            if not fileExists(e.context.file):
                return

            let fileContent = readFile(e.context.file)
            let codeLines = fileContent.splitLines()
            const linesBeforeAfter = 2
            let lineFrom = max(0, e.context.line - (linesBeforeAfter+1))
            let lineTo = min(len(codeLines)-1, e.context.line + (linesBeforeAfter-1))
            printError "  " & fg(grayColor) & "{VertLine} ".fmt & resetColor
            for lineNo in lineFrom..lineTo:
                var line = codeLines[lineNo]
                var pointerArrow = "{VertLineD} ".fmt
                var lineNum = $(lineNo+1)
                var lineNumPre = ""
                var lineNumPost = ""
                if lineNo == e.context.line-1:
                    pointerArrow = "{VertLineD}".fmt & fg(redColor) & "{ArrowRight}".fmt & fg(grayColor)
                    line = bold(grayColor) & line & fg(grayColor)
                    lineNumPre = bold(grayColor)
                    lineNumPost = fg(grayColor)
                printError "  " & fg(grayColor) & "{VertLine} ".fmt & lineNumPre & align(lineNum,4) & lineNumPost & " {pointerArrow} ".fmt & line & resetColor

proc printHint(e: VError) {.used.} =
    if e.hint != "":
        let wrappingWidth = min(100, int(0.8 * float(getMaxWidth() - 2 - 6)))
        let hinter = "  " & underline() & "Hint" & resetColor() & ": "
        printError ""
        if e.hint.contains("\n"):
            printError (hinter & "$$") ~~ @[e.hint.processPseudomarkdown()]
        else:
            printError hinter & wrapped(strip(dedent(e.hint.processPseudomarkdown())).splitLines().join(" "), wrappingWidth, delim="\n        ")

#=======================================
# Methods
#=======================================

when defined(WEB):
    proc stripFormatting(s: string): string =
        # drop both pseudo-markdown `_..._` markers and any ANSI escape sequences
        let s = s.applyEmphasis("", "")
        result = newStringOfCap(s.len)
        var i = 0
        while i < s.len:
            let c = s[i]
            if c == '\x1b' and i+1 < s.len and s[i+1] == '[':
                i += 2
                while i < s.len and s[i] != 'm':
                    inc i
                if i < s.len: inc i
            else:
                result.add c
                inc i

    proc showErrorWeb(e: VError) =
        var msg = $(e.kind.label)
        if e.kind.description != "":
            msg.add "\n\n" & e.kind.description
        msg.add "\n\n" & strip(dedent(stripFormatting(formatMessage(e.msg))))
        if e.hint != "":
            msg.add "\n\nHint: " & strip(dedent(stripFormatting(e.hint)))
        consoleError(cstring(msg))

proc showError*(e: VError) =
    when defined(WEB):
        showErrorWeb(e)
    else:
        # errors go to stderr, which may be a terminal or not,
        # regardless of stdout (e.g. `> out.txt` or `2> errors.txt`)
        let noColors = NoColors
        NoColors = NoErrorColors
        defer: NoColors = noColors

        with e:
            printErrorHeader()
            printErrorKindDescription()
            printErrorMessage()
            printCodePreview()
            printHint()

        if (not IsRepl) or e.hint=="":
            printError ""

func panic(error: VError) =
    {.cast(noSideEffect).}:
        captureContext(error)
    raise error

proc panic(throw: bool, error: VError) =
    if throw:
        panic(error)
    else:
        showError(error)
        quit(1)

#=======================================
# Constructors
#=======================================

# Warnings

proc showWarning*(msg: string) =
    ## Like an error, only it doesn't stop anything -
    ## and it's just two lines: what & where
    when defined(WEB):
        consoleWarn(cstring(WarningSign & " " & msg.applyEmphasis("", "")))
    else:
        let noColors = NoColors
        NoColors = NoErrorColors
        defer: NoColors = noColors

        printError bold(yellowColor) & WarningSign & resetColor() & " " &
                   msg.applyEmphasis(fg(yellowColor), resetColor())

        when (not defined(NOERRORLINES)) and (not defined(BUNDLE)):
            if IsRepl or FSP == 0: return

            let file = markerFile(CurrentLine)
            let lineAt = markerLine(CurrentLine)
            if file == "" or not fileExists(file): return

            let codeLines = readFile(file).splitLines()
            if lineAt < 1 or lineAt > codeLines.len: return

            let code = "  " & align($lineAt, 4) & " " & ThinVertLine & " " & strip(codeLines[lineAt-1])
            let padding = max(3, min(getMaxWidth(), 80) - code.realLen() - file.realLen())
            printError fg(grayColor) & code & repeat(' ', padding) & file & resetColor()

proc warn(msg: string) =
    ## Show given warning - unless warnings are off,
    ## or it has already been shown (e.g. in a loop)
    if NoWarnings: return
    if Warned.containsOrIncl($CurrentLine & ":" & msg): return

    showWarning(msg)

# Hints

func suggestions(alter: seq[string]): string =
    ## "Perhaps you meant..." hint, with every
    ## alternative aligned under the first one
    const intro = "Perhaps you meant... "
    if alter.len == 0: return ""
    intro & alter.map((x) => "_" & x & "_ ?").join("\n" & align("or... ", intro.len))

#------------------------
# Value Errors
#------------------------

proc Error_InvalidRegex*(pattern: string, reason: string) =
    panic:
        toError ParseErr, """
            Invalid regular expression:
                _$#_

            Reason:
                $#
        """ ~~ @[pattern, reason]

#------------------------
# Command-line Errors
#------------------------

proc Error_ScriptNotExists*(name: string) =
    panic(false):
        toError CmdlineErr, """
            Given script doesn't exist:
                _$#_
        """ ~~ @[name]

proc Error_InvalidBytecode*(name: string) =
    panic(false):
        toError CmdlineErr, """
            Given file is not valid bytecode:
                _$#_
        """ ~~ @[name]

proc Error_CannotWriteBytecode*(name: string, reason: string) =
    panic(false):
        toError CmdlineErr, """
            Cannot write bytecode to:
                _$#_

            Reason:
                $#
        """ ~~ @[name, reason]

proc Error_UnrecognizedOption*(name: string) =
    panic(false):
        toError CmdlineErr, """
            Unrecognized command-line option:
                _$#_
        """ ~~ @[name]

proc Error_UnrecognizedPackageCommand*(name: string) =
    panic(false):
        toError CmdlineErr, """
            Unrecognized package command:
                _$#_
        """ ~~ @[name]

proc Error_NoPackageCommand*() =
    panic(false):
        toError CmdlineErr, """
            No package command given
        """, "Type `--help` to see all the available options"

proc Error_ExtraneousParameter*(subcmd: string, name: string) =
    panic(false):
        toError CmdlineErr, """
            Extraneous parameter for _$#_:
                $#
        """ ~~ @[subcmd, name]

proc Error_NotEnoughParameters*(name: string) =
    panic(false):
        toError CmdlineErr, """
            Not enough parameters for:
                _$#_
        """ ~~ @[name], "Consult the help screen below"

#------------------------
# Package Errors
#------------------------

proc Error_CircularImport*(path: string) =
    panic:
        toError PackageErr, """
            Circular import:
                _$#_
        """ ~~ @[path], "This one is already being imported"

func Error_PackageNotFound*(pkg: string) =
    panic:
        toError PackageErr, """
            Package not found:
                _$#_
        """ ~~ @[pkg]

func Error_PackageRepoNotCorrect*(repo: string) =
    panic:
        toError PackageErr, """
            Package repository url not correct:
                $#
        """ ~~ @[repo]

func Error_PackageRepoNotFound*(repo: string) =
    panic:
        toError PackageErr, """
            Package repository not found:
                $#
        """ ~~ @[repo]

func Error_CorruptRemoteSpec*(pkg: string) =
    panic:
        toError PackageErr, """
            Corrupt spec file for remote package:
                _$#_
        """ ~~ @[pkg]

func Error_PackageNotValid*(pkg: string) =
    panic:
        toError PackageErr, """
            Invalid package:
                _$#_
        """ ~~ @[pkg]

func Error_PackagePartNotFound*(pkg: string, part: string, provided: seq[string]) =
    panic:
        toError PackageErr, """
            Package doesn't provide:
                _$#_

            It provides:
                $#
        """ ~~ @[pkg & "/" & part, (if provided.len > 0: provided.join(", ") else: "just the package itself")]

func Error_PackageUnknownError*(pkg: string) =
    panic:
        toError PackageErr, """
            Unexpected error while installing package:
                _$#_
        """ ~~ @[pkg]

func Error_PackageInvalidVersion*(vers: string) =
    panic:
        toError PackageErr, """
            Error parsing package version:
                _$#_
        """ ~~ @[vers]

func Error_PackageRequiresArturo*(pkg: string, requirement: string, current: string) =
    panic:
        toError PackageErr, """
            Cannot use package:
                _$#_

            Requires Arturo:
                $#

            Current version:
                $#
        """ ~~ @[pkg, requirement, current]

func Error_PackageNeedsFeatures*(pkg: string, missing: string) =
    panic:
        toError PackageErr, """
            Cannot use package:
                _$#_

            Missing features:
                $#
        """ ~~ @[pkg, missing], "`sys\\features` shows what this build has"

#------------------------
# Conversion Errors
#------------------------

func Error_CannotConvert*(arg,toType: string, hint: string="") =
    panic:
        toError ConversionErr, """
            Cannot convert:
                $$

            To:
                :$#
        """ ~~ @[arg, toType.toLowerAscii()], hint

func Error_CannotConvertDifferentDimensions*(convFrom, convTo: string) =
    panic:
        toError ConversionErr, """
            Cannot convert:
                $#

            To:
                $#
        """ ~~ @[convFrom, convTo], "Quantities of different dimensions cannot be converted to one another"

func Error_ParsingFailed*(format: string, reason: string) =
    # Nim's own parsers report errors as `file(line, column) Error: msg`
    # (or, TOML: `file(line:column) msg`) - so, let's make it a bit more readable
    var reason = reason
    let opening = reason.find('(')
    let closing = reason.find(')', max(opening, 0))
    if opening != -1 and closing != -1:
        let pos = reason[opening+1 ..< closing].split({',', ':'})
        if pos.len == 2 and pos.allIt(it.strip().len > 0 and it.strip().allCharsInSet(Digits)):
            var msg = reason[closing+1..^1].strip()
            msg.removePrefix("Error:")
            reason = "$# (line $#, column $#)" ~~ @[msg.strip(), pos[0].strip(), pos[1].strip()]
    panic:
        toError ParseErr, """
            Cannot parse:
                $#

            Reason:
                $#
        """ ~~ @[format, reason]

#------------------------
# Syntax Errors
#------------------------

func Error_MissingClosingSquareBracket*() =
    panic:
        toError SyntaxErr, """
            Cannot parse:
                Block

            Missing:
                closing square bracket (`]`)
        """ ~~ @[]

func Error_MissingClosingParenthesis*() =
    panic:
        toError SyntaxErr, """
            Cannot parse:
                Inline

            Missing:
                closing parenthesis (`)`)
        """ ~~ @[]

func Error_StrayClosingSquareBracket*() =
    panic:
        toError SyntaxErr, """
            Cannot parse:
                Code

            Unexpected:
                closing square bracket (`]`)
        """ ~~ @[]

func Error_StrayClosingCurlyBracket*() =
    panic:
        toError SyntaxErr, """
            Cannot parse:
                Code

            Unexpected:
                closing curly bracket (`}`)
        """ ~~ @[]

func Error_StrayClosingParenthesis*() =
    panic:
        toError SyntaxErr, """
            Cannot parse:
                Code

            Unexpected:
                closing parenthesis (`)`)
        """ ~~ @[]

func Error_UnterminatedString*(strtype: string) =
    var strt = strtype
    if strt!="": strt &= " "
    var missing: string
    if strt=="":
        missing = "closing double quote (`\"`)"
    elif strt=="verbatim":
        missing = "closing color-bracket (`:}`)"
    else:
        missing = "closing curly bracket (`}`)"
    panic:
        toError SyntaxErr, """
            Cannot parse:
                String

            Missing:
                $$
        """ ~~ @[missing]

func Error_NewlineInQuotedString*() =
    panic:
        toError SyntaxErr, """
            Cannot parse:
                String

            Unexpected:
                newline (`\n`)
        """ ~~ @[], "For multiline strings, you could use either: curly blocks `{..}` or triple `-` templates"

func Error_EmptyCharacter*() =
    panic:
        toError SyntaxErr, """
            Cannot parse:
                Char

            Missing:
                character, between the quotes (`''`)
        """ ~~ @[], "For an empty string, use `\"\"`"

func Error_InvalidNumberLiteral*(kind: string, digit: char) =
    var problem = "Unexpected"
    var what = "invalid digit (`" & $(digit) & "`)"
    if digit == '\0':
        problem = "Missing"
        what = "digits"
    panic:
        toError SyntaxErr, """
            Cannot parse:
                $$ Integer

            $#:
                $$
        """ ~~ @[kind, problem, what]

#------------------------
# Assertion Errors
#------------------------

func Error_AssertionFailed*(context: string) =
    panic:
        toError AssertionErr, """
            Tried:
                $$
        """ ~~ @[context]

func Error_AssertionFailed*(context: string, message: string) =
    panic:
        toError AssertionErr, """
            Unable to ensure:
                $$

            Tried:
                $$
        """ ~~ @[message, context]

#------------------------
# Arithmetic Errors
#------------------------

func Error_IntegerOperationOverflow*(operation: string, args: seq[string], hint: string = "") =
    let hint =
        if hint != "": hint
        else: "Up to $#-bit integers supported" ~~ @[MaxIntSupported]
    panic:
        toError ArithmeticErr, """
            Cannot perform:
                _$#_

            Number overflow with:
                $$
        """ ~~ @[operation, args.join("\n")], hint

func Error_DivisionByZero*(dividend: string) =
    panic:
        toError ArithmeticErr, """
            Division by zero

            Tried to divide:
                $$
        """ ~~ @[dividend]

func Error_ZeroDenominator*() =
    panic:
        toError(ArithmeticErr, """
            Cannot create Rational value

            Invalid denominator:
                0
        """ ~~ @[])

#------------------------
# Index Errors
#------------------------

func Error_OutOfBounds*(indx: int, value: string, maxRange: int, what: string = "Block", size: int = -1, hint: string = "") =
    let size =
        if size < 0: maxRange + 1
        else: size
    var items =
        if what=="String": "character"
        else: "item"
    if size != 1: items &= "s"

    let hint =
        if hint != "": hint
        elif maxRange < 0: "Given $# is empty" ~~ @[what]
        else: """Given $# contains $# $#; so, a valid index should fall within 0..$#""" ~~ @[what, $(size), items, $(maxRange)]
    panic:
        toError IndexErr, """
            Index out of bounds:
                $$

            For value:
                $$
        """ ~~ @[$indx, value], hint

func Error_KeyNotFound*(sym: string, collection: string, alter: seq[string] = @[], hint: string = "") =
    let hint =
        if hint != "": hint
        else: suggestions(alter)
    panic:
        toError IndexErr, """
            Key not found:
                $#

            For value:
                $$
        """ ~~ @[sym, collection], hint

func Error_UnsupportedKeyType*(keyType: string, value: string, expectedTypes: seq[string]) =
    let expected = expectedTypes.join(", ")
    let plural =
        if expectedTypes.len > 1: "s"
        else: ""
    panic:
        toError IndexErr, """
            Unsupported key:
                $$

            For value:
                $$

            Expected type$#:
                $$
        """ ~~ @[keyType, value, plural, expected]
#------------------------
# System Errors
#------------------------

func Error_FileNotFound*(path: string) =
    panic:
        toError SystemErr, """
            File not found:
                $#
        """ ~~ @[path], errCode=ENOENT

func Error_DirectoryNotFound*(path: string) =
    panic:
        toError SystemErr, """
            Directory not found:
                $#
        """ ~~ @[path], errCode=ENOENT

func Error_FileOperationFailed*(operation: string, path: string, reason: string) =
    # Nim's OS errors come as `<reason>\nAdditional info: <path>`
    # and the path, we already show it
    panic:
        toError SystemErr, """
            Cannot $#:
                $#

            Reason:
                $#
        """ ~~ @[operation, path, reason.strip().splitLines()[0]]

func Error_CannotChangeDirectory*(path: string, reason: string) =
    panic:
        toError SystemErr, """
            Cannot change directory to:
                $#

            Reason:
                $#
        """ ~~ @[path, reason.splitLines()[0]], errCode=EACCES

#------------------------
# VM Errors
#------------------------

func Error_StackUnderflow*() =
    panic:
        toError VMErr, """
            Stack underflow
        """

func Error_NotInsideTask*(functionName: string) =
    panic:
        toError RuntimeErr, """
            Cannot perform:
                _$#_

            Inside a task: it would be waiting for itself
        """ ~~ @[functionName], "Call it from the main program, or `wait` for given tasks"

proc Error_Interrupted*() =
    Interrupted = false
    panic:
        toError RuntimeErr, """
            Interrupted
        """

proc Error_StackOverflow*() =
    panic:
        toError VMErr, """
            Stack overflow (maximum recursion depth exceeded)
        """

proc Error_StackFull*() =
    panic:
        toError VMErr, """
            Stack overflow (too many values left on the stack)
        """

func Error_ConfigNotFound*(gkey: string, akey: string) =
    panic:
        toError VMErr, """
            Configuration not found for:
                _$#_
        """ ~~ @[gkey], "You can either supply it globally via `config`, or using the option: `.$#`" ~~ @[akey]

func Error_UnsupportedFeature*(feature: string, context: string) =
    panic:
        toError VMErr, """
            Cannot perform:
                _$#_

            Not available in:
                $#
        """ ~~ @[feature, context]

func Error_MissingFeature*(fName: string, feature: string) =
    let needed =
        case feature
            of "ui": "an Arturo build with UI"
            of "ffi": "any Arturo build but the fully static (musl) one"
            else: "an Arturo build with it"
    let hint = "This one needs $#: download the appropriate one first (`sys\\features` shows what yours has) - see: https://arturo-lang.io/documentation/getting-started#build-variants" ~~ @[needed]
    panic:
        toError VMErr, """
            Cannot use:
                _$#_

            Missing feature:
                _$#_
        """ ~~ @[fName, feature], hint

#------------------------
# Database Errors
#------------------------

func Error_DatabaseFailed*(engine: string, reason: string) =
    panic:
        toError DatabaseErr, """
            Database operation failed:
                _$#_

            Reason:
                $#
        """ ~~ @[engine, reason]

#------------------------
# Network Errors
#------------------------

func Error_NetworkFailed*(url: string, reason: string) =
    # Nim's OS errors look like: `<errno message>\nAdditional info: <reason>`
    # and the errno part may well be a stale one (e.g. on Linux) - so,
    # whenever there's an "additional" reason, that's the one we want
    var reason = reason
    let info = reason.find("Additional info: ")
    if info != -1: reason = reason[info + "Additional info: ".len..^1]
    reason = reason.strip().splitLines()[0]
    panic:
        toError NetworkErr, """
            Network operation failed:
                $#

            Reason:
                $#
        """ ~~ @[url, reason]

#------------------------
# UI Errors
#------------------------

func Error_CompatibleBrowserNotFound*() =
    panic:
        toError UIErr, """
            Could not find any Chrome-compatible browser installed
        """

func Error_CompatibleBrowserCouldNotOpenWindow*() =
    panic:
        toError UIErr, """
            Could not open a Chrome-compatible browser window
        """

#------------------------
# Name Errors
#------------------------

func Error_SymbolNotFound*(sym: string, alter: seq[string]) =
    let hint = suggestions(alter)
    panic:
        toError NameErr, """
            Identifier not found:
                _$#_
        """ ~~ @[sym], hint

func Error_AliasNotFound*(sym: string) =
    panic:
        toError NameErr, """
            Alias not found:
                _$#_
        """ ~~ @[sym]

func Error_SymbolsAlreadySet*(syms: seq[string]) =
    let hint = "Use `.as: #[newName: 'name]` (or `:name`, for a type) to set them under different names, or `.force` to overwrite them"
    panic:
        toError NameErr, """
            Cannot overwrite existing symbol(s):
                _$#_
        """ ~~ @[syms.join(", ")], hint

func Error_ColorNameNotFound*(color: string, alter: seq[string]) =
    let hint = suggestions(alter)
    panic:
        toError NameErr, """
            Color name not recognized:
                _$#_
        """ ~~ @[color], hint

#------------------------
# Value Errors
#------------------------

func Error_CannotModifyConstant*(sym: string) =
    panic:
        toError ValueErr, """
            Readonly constants cannot be modified in-place

            Received:
                $#

        """ ~~ @[sym]

proc Error_CircularReference*() =
    panic:
        toError ValueErr, """
            Cannot process a value
            that contains itself
        """

func Error_PathLiteralModifyingString*() =
    panic:
        toError ValueErr, """
            In-place modification of strings
            through PathLiteral values is not supported
        """

func Error_IncompatibleBlockSize*(functionName: string, got: int, expected: string) =
    panic:
        toError ValueErr, """
            Cannot perform:
                _$#_

            Incompatible block size:
                $#

            Expected:
                $#
        """ ~~ @[functionName, $got, expected]

func Error_NotEnoughArguments*(functionName:string, got: int, functionArity: int) =
    panic:
        toError RuntimeErr, """
            Cannot perform:
                _$#_

            Not enough arguments:
                $#

            Expected:
                $#
        """ ~~ @[functionName, $got, $functionArity]

func Error_RangeWithZeroStep*() =
    panic:
        toError ValueErr, """
            Cannot create Range value

            Invalid step:
                0
        """

func Error_IncorrectNumberOfArgumentsForInitializer*(typeName: string, got: int, expected: seq[string]) =
    panic:
        toError ValueErr, """
            Cannot initialize object of type:
                _:$#_

            Wrong number of arguments:
                $#

            Expected:
                $# ($#)
        """ ~~ @[typeName, $got, $(expected.len), expected.join(", ")]

func Error_MissingArgumentForInitializer*(typeName: string, missing: string) =
    panic:
        toError ValueErr, """
            Cannot initialize object of type:
                _:$#_

            Missing field:
                $#
        """ ~~ @[typeName, missing]

func Error_IncompatibleQuantityOperation*(operation: string, argA, argB, kindA, kindB: string) =
    panic:
        toError ValueErr, """
            Incompatible quantities for operation:
                _$#_

            Between:
                $# ($#)

            And:
                $# ($#)
        """ ~~ @[operation, argA, kindA, argB, kindB]

func Error_InvalidValue*(functionName: string, what: string, val: string, expected: string) =
    let what = if what == "": "" else: " " & what
    panic:
        toError ValueErr, """
            Cannot perform:
                _$#_$#

            Invalid value:
                $$

            Expected:
                $#
        """ ~~ @[functionName, what, val, expected]

func Error_IncompatibleAttributes*(functionName: string, attrs: string) =
    panic:
        toError ValueErr, """
            Cannot perform:
                _$#_

            Attributes that cannot be used together:
                $#
        """ ~~ @[functionName, attrs]

func Error_CannotUnpack*(target: string, reason: string) =
    panic:
        toError ValueErr, """
            Cannot unpack values into:
                $$

            $#
        """ ~~ @[target, reason]

func Error_InvalidByte*(value: string) =
    panic:
        toError ValueErr, """
            Not a valid byte

            Got:
                $$
        """ ~~ @[value], "A :binary value can only hold integers within 0..255"

func Error_UnitExponentOutOfRange*(unit: string, exponent: int) =
    panic:
        toError ValueErr, """
            Unit exponent out of range

            Got:
                $# (with exponent: $#)

            Supported:
                from -5 to 5
        """ ~~ @[unit, $(exponent)]

#------------------------
# Type Errors
#------------------------

func Error_IncompatibleValueType*(functionName: string, tp: string, expected: string) =
    panic:
        toError TypeErr, """
            Cannot perform:
                _$#_

            Incompatible value type for:
                $#

            Expected:
                $#
        """ ~~ @[functionName, tp, expected]

func Error_IncompatibleBlockValue*(functionName: string, val: string, expected: string) =
    panic:
        toError TypeErr, """
            Cannot perform:
                _$#_

            Incompatible value inside block parameter:
                $#

            Expected:
                $#
        """ ~~ @[functionName, val, expected]

func Error_IncompatibleBlockValueAttribute*(functionName: string, attributeName: string, val: string, expected: string) =
    panic:
        toError TypeErr, """
            Cannot perform:
                _$#_ _$#_

            Incompatible value inside block:
                $#

            Expected:
                $#
        """ ~~ @[functionName, attributeName, val, expected]

func Error_UsingUndefinedType*(typeName: string) =
    panic:
        toError TypeErr, """
            Undefined or unknown type:
                _:$#_
        """ ~~ @[typeName], "Before using it, you should make sure it has been properly initialized using `define`"

func Error_UnsupportedParentType*(typeName: string) =
    panic:
        toError TypeErr, """
            Cannot define a subtype of:
                _:$#_
        """ ~~ @[typeName], "Only user-defined types can be extended"

func Error_InvalidTypeSpecification*(spec: string) =
    panic:
        toError TypeErr, """
            Invalid type specification:
                $#
        """ ~~ @[spec], "Use `:T` - `[:T]` for a block of them, or `[N :T]` for a block of exactly N of them"

func Error_WrongArgumentType*(functionName: string, actual: string, val: string, paramPos: string, accepted: string) =
    panic:
        toError TypeErr, """
            Cannot perform:
                _$#_ $$

            Wrong argument (at position $#):
                $$

            Expected:
                $#
        """ ~~ @[functionName, actual, paramPos, val, accepted]

func Error_WrongAttributeType*(functionName: string, attributeName: string, val: string, accepted: string) =
    panic:
        toError TypeErr, """
            Cannot perform:
                _$#_ $$

            Wrong attribute value:
                $$

            Expected:
                $#
        """ ~~ @[functionName, attributeName, val, accepted]

func Error_CannotStoreKey*(key: string, valueKind: string, storeKind: string) =
    panic:
        toError DatabaseErr, """
            Cannot store key:
                $#

            Unsupported value type:
                $#

            For store of type:
                $#
        """ ~~ @[key, valueKind, storeKind]

func Error_InvalidOperation*(operation: string, argA, argB: string) =
    if argB != "":
        panic:
            toError TypeErr, """
                Invalid operation:
                    _$#_

                Between:
                    $#

                And:
                    $#
            """ ~~ @[operation, argA, argB]
    else:
        panic:
            toError TypeErr, """
                Invalid operation:
                    _$#_

                With:
                    $#
            """ ~~ @[operation, argA]

#------------------------
# Library Errors
#------------------------

func Error_LibraryNotLoaded*(path: string) =
    panic:
        toError LibraryErr, """
            Dynamic library could not be loaded:
                $#
        """ ~~ @[path]

func Error_LibraryNotCompiled*(path: string, output: string) =
    panic:
        toError LibraryErr, """
            C file could not be compiled:
                $#

            Compiler said:
                $$
        """ ~~ @[path, output]

func Error_NoCompilerFound*(path: string) =
    panic:
        toError LibraryErr, """
            C file could not be compiled:
                $#
        """ ~~ @[path], "Make sure there is a C compiler (gcc or clang) in your path - or set the `CC` environment variable"

func Error_LibrarySymbolNotFound*(path: string, sym: string) =
    panic:
        toError LibraryErr, """
            Symbol not found:
                $#

            In library:
                $#
        """ ~~ @[sym, path]

func Error_InvalidNativeDeclaration*(name: string, hint: string) =
    panic:
        toError LibraryErr, """
            Invalid native function declaration:
                $#
        """ ~~ @[name], hint

func Error_InvalidNativeType*(tp: string, hint: string = "") =
    panic:
        toError LibraryErr, """
            Not a valid native type:
                :$#
        """ ~~ @[tp], hint

func Error_InvalidNativeArgument*(fn: string, param: string, expected: string, got: string, hint: string = "") =
    panic:
        toError LibraryErr, """
            Cannot call native function:
                _$#_

            Wrong argument:
                $#

            Expected:
                $#

            Got:
                $#
        """ ~~ @[fn, param, expected, got], hint

func Error_InvalidNativeValue*(what: string, expected: string, got: string, hint: string = "") =
    if what.len == 0:
        panic:
            toError ConversionErr, """
                Cannot store value as native type

                Expected:
                    $#

                Got:
                    $#
            """ ~~ @[expected, got], hint
    else:
        panic:
            toError ConversionErr, """
                Cannot store value as native type

                Wrong value:
                    $#

                Expected:
                    $#

                Got:
                    $#
            """ ~~ @[what, expected, got], hint

func Error_NotEnoughBytes*(tp: string, needed: int, got: int, hint: string = "") =
    panic:
        toError ConversionErr, """
            Not enough bytes for:
                $#

            Needed:
                $#

            Got:
                $#
        """ ~~ @[tp, $needed, $got], hint

func Error_InvalidNativeCallback*(hint: string) =
    panic:
        toError LibraryErr, """
            Invalid native callback
        """, hint

func Error_InvalidPointerOperation*(hint: string) =
    panic:
        toError LibraryErr, """
            Invalid :pointer operation
        """, hint

# Program errors

func ProgramError_panic*(message: string, code: int) =
    panic:
        toError ProgramErr, message, errCode=code

#------------------------
# Warnings
#------------------------

proc Warning_UnusedAttribute*(functionName: string, attributeName: string, alternatives: seq[string]) =
    let options = alternatives.filterIt(it != "").map((x) => "_." & x & "_")
    let tail =
        case options.len:
            of 0: "not one of its options"
            of 1: "did you mean " & options[0] & "?"
            else: "did you mean " & options[0..^2].join(", ") & " or " & options[^1] & "?"

    warn "$# ignores _.$#_ — $#" ~~ @[functionName, attributeName, tail]

proc Warning_DuplicateAttribute*(functionName: string, attributeName: string) =
    warn "$# gets _.$#_ twice — only the first one counts" ~~ @[functionName, attributeName]

proc Warning_TrailingAttribute*(attributeName: string) =
    warn "_.$#_ is after the last argument — attributes go before it" ~~ @[attributeName]

# TODO Re-establish stack trace debug reports
#  labels: vm, error handling

# var
#     OpStack*    : array[5,OpCode]
#     ConstStack* : ValueArray
# proc getOpStack*(): string =
#     try:
#         var ret = ";;"
#         ret &= (fg(grayColor)).replace(";","%&") & "\b------------------------------;" & resetColor
#         ret &= (fg(grayColor)).replace(";","%&") & "bytecode stack trace:;" & resetColor
#         ret &= (fg(grayColor)).replace(";","%&") & "\b------------------------------;" & resetColor
#         for i in countdown(4,0):
#             let op = (OpCode)(OpStack[i])
#             if op!=opNop :
#                 ret &= (fg(grayColor)).replace(";","%&") & "\b>T@B" & ($(op)).replace("op","").toUpperAscii()
#                 case op:
#                     of opConstI0..opConstI10:
#                         let indx = (int)(op)-(int)opConstI0
#                         if indx>=0 and indx<ConstStack.len:
#                             ret &= " (" & $(ConstStack[indx]) & ")"
#                     of opPush0..opPush30:
#                         let indx = (int)(op)-(int)opPush0
#                         if indx>=0 and indx<ConstStack.len:
#                             ret &= " (" & $(ConstStack[indx]) & ")"
#                     of opStore0..opStore30:
#                         let indx = (int)(op)-(int)opStore0
#                         if indx>=0 and indx<ConstStack.len:
#                             ret &= " (" & $(ConstStack[indx]) & ")"
#                     of opLoad0..opLoad30:
#                         let indx = (int)(op)-(int)opLoad0
#                         if indx>=0 and indx<ConstStack.len:
#                             ret &= " (" & $(ConstStack[indx]) & ")"
#                     of opCall0..opCall30:
#                         let indx = (int)(op)-(int)opCall0
#                         if indx>=0 and indx<ConstStack.len:
#                             ret &= " (" & $(ConstStack[indx]) & ")"
#                     else:
#                         discard

#                 ret &= resetColor

#             if i!=0:
#                 ret &= ";"

#         ret
#     except CatchableError:
#         ""


# proc showVMErrors*(e: ref Exception) =
#     ## show error message
#     var header: string
#     var errorKind: VErrorKind = RuntimeErr
#     try:
#         header = $(e.name)

#         # try:
#         #     # try checking if it's a valid error context
#         #     errorKind = parseEnum[VMErrorKind](header)
#         # except ValueError:
#         #     # if not, show it as an uncaught runtime exception
#         #     e.msg = getLineError() & "uncaught system exception:;" & e.msg
#         #     header = $(RuntimeError)


#         # if $(header) notin [RuntimeErr, AssertionErr, SyntaxErr, ProgramError, CompilerErr]:
#         #     e.msg = getLineError() & "uncaught system exception:;" & e.msg
#         #     header = RuntimeErr
#     except CatchableError:
#         header = "HEADER"

#     let marker = ">>"
#     let separator = "|"
#     let indent = repeat(" ", header.len + marker.len + 2)

#     when not defined(WEB):
#         var message: string

#         if errorKind==ProgramErr:
#             let liner = e.msg.split("<:>")[0].split("\n\n")[0]
#             let msg = e.msg.split("<:>")[1]
#             message = liner & "\n\n" & msg.replacef(re"_([^_]+)_",fmt("{bold()}$1{resetColor}"))
#         else:
#             message = e.msg.replacef(re"_([^_]+)_",fmt("{bold()}$1{resetColor}"))
#     else:
#         var message = "MESSAGE"

#     let errMsgParts = message.strip().splitLines().map((x)=>(strutils.strip(x)).replace("~%"," ").replace("%&",";").replace("T@B","\t"))
#     let alignedError = align("error", header.len)

#     var errMsg = errMsgParts[0] & fmt("\n{bold(redColor)}{repeat(' ',marker.len)} {alignedError} {separator}{resetColor} ")

#     if errMsgParts.len > 1:
#         errMsg &= errMsgParts[1..^1].join(fmt("\n{indent}{bold(redColor)}{separator}{resetColor} "))
#     printError fmt("{bold(redColor)}{marker} {header} {separator}{resetColor} {errMsg}")
