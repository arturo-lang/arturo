#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: arturo.nim
#=======================================================

## This is the main entry point where 
## the whole magic begins.
## 
## The purpose of this module is to parse the 
## command-line arguments and pass the control 
## to the VM.

#=======================================
# Libraries
#=======================================

when not defined(WEB):
    import segFaults
else:
    import jsffi

when defined(BUNDLE):
    import os

when not defined(WEB):
    import helpers/terminal

when not defined(WEB) and not defined(BUNDLE):
    import os, parseopt, re, sequtils, strutils
    import vm/[bytecode, env, errors, version]
    import helpers/[bcode, io]

import vm/vm

when not defined(WEB):
    import vm/[parse, values/value, values/printable]
    import vm/[packager]

when defined(BUNDLE):
    import vm/bundle/resources
else:
    when not defined(WEB):
        import vm/bundle/generator

when not defined(WEB) and not defined(BUNDLE):

    #=======================================
    # Types
    #=======================================

    type
        CmdAction = enum
            execFile
            evalCode
            readBcode
            writeBcode
            generateBundle
            packagerMode
            showHelp
            showVersion

            noAction

    #=======================================
    # Constants
    #=======================================

    const helpTxtHeader = """

Arturo 
Programming Language + Bytecode VM compiler

"""

    const helpTxt = """
Usage:
    arturo [options] <path>

Arguments:
    <path>
        Path to the source code file to execute -
        usually with an .art extension

Commands:
    -p, --package               
            list                            List all available packages
            remote                          List all available remote packages
            install <package> [version]     Install given remote package
            uninstall <package> [version]   Uninstall given local package
            update                          Update all local packages

    -e, --evaluate                          Evaluate given code string

    -c, --compile                           Compile script and write bytecode
    -x, --execute                           Execute script from bytecode

    -b, --bundle                            Bundle script as an executable
            --as <name>                     Rename executable to...
            --implicit[:<names>]            Include these too, used or not:
                                            built-ins & Modules (e.g. shuffle,Strings)
                                            - or everything, if none given

    -r, --repl                              Show repl / interactive console
    -u, --update                            Update Arturo to its latest version

    -h, --help                              Show this help screen
    -v, --version                           Show current version

Options:
    --colorless                             Mute all colors from output
    --rogue                                 Don't show any warnings
"""
    #=======================================
    # Templates
    #=======================================

    template guard(condition: bool, action: untyped): untyped =
        if (condition):
            action
            echo ""
            printHelp(withHeader=false)
            quit(1)

    #=======================================
    # Helpers
    #=======================================

    proc printHelp(withHeader=true) =
        var txt = helpTxt

        if withHeader:
            txt = helpTxtHeader & txt

        echo txt.replacef(re"(\-\-?[\w\-]+)", fg(magentaColor) & "$1" & resetColor())
                .replacef(re"    <path>", fg(magentaColor) & "    <path>" & resetColor())
                .replacef(re"(\w+:)", bold(cyanColor) & "$1" & resetColor())
                .replacef(re"Arturo", bold(greenColor) & "Arturo" & resetColor())
                .replacef(re"(\n            [\w]+(?:\s[\w<>]+)?)",bold(whiteColor) & "$1" & resetColor())

    proc packagerMode(command: string, args: seq[string]) =
        VerbosePackager = true
        CmdlinePackager = true
        case command:
            of "list":
                guard(args.len != 0): Error_ExtraneousParameter(command, args[0])
                run(proc()=
                    packageListLocal()
                )
            of "remote":
                guard(args.len != 0): Error_ExtraneousParameter(command, args[0])
                run(proc()=
                    packageListRemote()
                )
            of "install":
                guard(args.len == 0): Error_NotEnoughParameters(command)
                guard(args.len > 2): Error_ExtraneousParameter(command, args[2])
                run(proc()=
                    packageInstall(args[0], (if args.len==2: args[1] else: ""))
                )
            of "uninstall":
                guard(args.len == 0): Error_NotEnoughParameters(command)
                guard(args.len > 2): Error_ExtraneousParameter(command, args[2])
                run(proc()=
                    packageUninstall(args[0], (if args.len==2: args[1] else: ""))
                )
            of "update":
                guard(args.len != 0): Error_ExtraneousParameter(command, args[1])
                run(proc()=
                    packageUpdateAll()
                )
            of "":
                guard(true): Error_NoPackageCommand()
            else:
                guard(true): Error_UnrecognizedPackageCommand(command)

#=======================================
# Main entry
#=======================================

when isMainModule and not defined(WEB):

    var code: string
    var arguments: seq[string]

    when not defined(BUNDLE):
        var token = initOptParser()

        var action: CmdAction = noAction
        var runConsole  = static readFile("src/scripts/console.art")
        var runUpdate   = static readFile("src/scripts/update.art")
        var muted: bool = not isColorFriendlyTerminal()
        var mutedErrors: bool = not isColorFriendlyTerminal(toStderr=true)
        var bundleName: string = ""
        var bundleImplicit: seq[string] = @[]
        var bundleEverything: bool = false

        var unrecognizedOption = ""

        while true:
            token.next()
            case token.kind:
                of cmdArgument: 
                    if code=="":
                        code = token.key
                        break
                of cmdShortOption, cmdLongOption:
                    case token.key:
                        # commands
                        of "r","repl":
                            action = evalCode
                            code = runConsole
                        of "e","evaluate":
                            action = evalCode
                        of "u","update":
                            action = evalCode
                            code = runUpdate
                        of "p", "package":
                            action = packagerMode
                            #break
                        of "h","help":
                            action = showHelp
                        of "v","version":
                            action = showVersion
                        
                        # options
                        of "colorless",
                           "no-color":      # (old name: still works, just not shown)
                            muted = true
                            mutedErrors = true
                        of "rogue":
                            NoWarnings = true

                        # bytecode & bundling
                        of "c","compile":
                            action = writeBcode
                        of "x","execute":
                            action = readBcode
                        of "b","bundle":
                            action = generateBundle
                        of "as":
                            bundleName = token.val
                            # `--as <name>` (not just `--as:<name>`)
                            if bundleName == "":
                                token.next()
                                if token.kind == cmdArgument:
                                    bundleName = token.key
                        of "implicit":
                            # `--implicit`: everything
                            # `--implicit:shuffle,Strings`: just those
                            if token.val == "":
                                bundleEverything = true
                            else:
                                bundleImplicit &= token.val.split({',', ' '}).filterIt(it != "")
                        
                        else:
                            unrecognizedOption = token.key
                of cmdEnd: break

        arguments = token.remainingArgs()

        setColors(muted = muted)
        NoErrorColors = mutedErrors

        if action == noAction:
            if code == "":
                action = evalCode
                code = runConsole
            else:
                action = execFile

        if unrecognizedOption!="" and ((action==evalCode and code=="") or (action notin {execFile, evalCode})):
            guard(true): Error_UnrecognizedOption(unrecognizedOption)

        case action:
            of execFile, evalCode:

                discard run(code, arguments, action==execFile)
                    
            of writeBcode:
                var target = code & ".bcode"

                let evaled = newBytecode(run(code, arguments, isFile=true, doExecute=false))
                var dataS: string
                run(proc () = dataS = serializeConstants(evaled.trans.constants))
                let codeS = evaled.trans.instructions

                if not writeBytecode(dataS, codeS, target, compressed=true):
                    Error_CannotWriteBytecode(target, lastFileError())

            of readBcode:
                let filename = if code.endsWith(".bcode"): code[0..^7] else: code
                if not fileExists(code):
                    Error_ScriptNotExists(code)
                var dataS: string
                var codeS: seq[byte]
                if not readBytecode(code, dataS, codeS):
                    Error_InvalidBytecode(code)
                runBytecode(Translation(constants: deserializeConstants(dataS), instructions: codeS), filename, arguments)
            
            of generateBundle:
                generateBundle(code, bundleName, bundleImplicit, bundleEverything)

            of packagerMode:
                packagerMode(code, arguments)

            of showHelp:
                printHelp()
            of showVersion:
                echo ArturoVersionText
            of noAction:
                discard

        # exit explicitly (as `exit` does), so that whatever
        # still runs at exit (e.g. pending event handlers)
        # finds the VM intact
        quit(QuitSuccess)
    else:
        arguments = commandLineParams()
        NoColors = not isColorFriendlyTerminal()
        NoErrorColors = not isColorFriendlyTerminal(toStderr=true)
        var bundleMain = static BundleMain
        discard run(bundleMain, arguments, isFile=false)#, withData=portable)
        quit(QuitSuccess)
else:
    proc main*(txt: cstring, params: JsObject = jsUndefined): JsObject {.exportc:"A$", varargs.}=
        var str = $(txt)
        return run(str, params)