
#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: library/Exceptions.nim
#=======================================================

## The main Exceptions module 
## (part of the standard library)

#=======================================
# Pragmas
#=======================================

{.used.}

#=======================================
# Libraries
#=======================================

import vm/lib
import vm/exec
import vm/errors
import vm/values/custom/verror

#=======================================
# Helpers
#=======================================

template execCatchable(action: Value) =
    ## Execute given action, so that whatever goes wrong
    ## can be caught
    when defined(WEB):
        # (what JavaScript itself throws is not one of our errors
        # - e.g. when it runs out of stack: so, turn it into one)
        try:
            execUnscoped(action)
        except Exception:
            raise
        except:
            raise VError(kind: VMErr, msg: getCurrentExceptionMsg())
    else:
        execUnscoped(action)

#=======================================
# Definitions
#=======================================

proc defineModule*(moduleName: string) =

    # TODO(Exceptions) revisit and review the whole module
    #  also: we have an "Exceptions" module but the values we are talking
    #  about here are... Errors. Another thing I don't particularly 
    #  like is the `ErrorKind` type - perhaps the naming? its very existence?
    #  the fact that it sounds as if it was taken directly from the Nim source?
    #  labels: error handling, :error, :errorKind, library, enhancement, open discussion

    #----------------------------
    # Functions
    #----------------------------

    builtin "throw",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "throw an error with given message",
        args        = {
            "message": {String, ErrorKind, Error}
        },
        attrs       = {
            "as": ({ErrorKind}, "consider the error as one of given subtype")
        },
        returns     = {Nothing},
        example     = """
            err: try -> throw "Page not found"
            err\kind
            ; => Runtime Error
            err\message
            ; => Page not found

            ; or you can alternatively use custom errorKind

            pageNotFound: to :errorKind "404: Page not Found"

            err: try -> throw.as: pageNotFound "Seems that the page does not exist"
            err\kind
            ; => 404: Page not Found
            err\message
            ; => Seems that the page does not exist

            ; Or even use the :errorKind's label as the message itself

            err: try -> throw pageNotFound
            err\kind
            ; => 404: Page not Found
            err\message
            ; => 404: Page not Found
            ..........
            ; throw an error we've caught, once again
            ; (it still points to where it originally came from)
            err: try -> riskyAction
            cleanUp
            if error? err -> throw err
        """:
            #=======================================================
            let kind: VErrorKind = if checkAttr "as":
                aAs.errKind
            elif xkind == ErrorKind:
                x.errKind
            elif xKind == Error:
                x.err.kind
            else:
                RuntimeErr

            var error = verror.VError(kind: kind)
            if xkind == String:
                error.msg = x.s
            elif xkind == ErrorKind:
                error.msg = x.errkind.label
            else:
                # an error we've already caught: keep
                # pointing to where it initially came from
                error.msg = x.err.msg
                error.hint = x.err.hint
                error.context = x.err.context

            captureContext(error)
            raise error 

    # TODO(Exceptions/throws?) rename function?
    #  if not though it appears a natural name, every time I look
    #  at this function I think it does sth different than what it 
    #  actually does, and - in connection with `throw` - in the end
    #  there may be something confusing... No real suggestion from me
    #  here, just stating it - so that I don't end up forgetting about
    #  it myself... lol
    #  labels: open discussion, error handling, library
    builtin "throws?",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "perform action, and return true if errors were thrown",
        args        = {
            "action": {Block,Bytecode}
        },
        attrs       = NoAttrs,
        returns     = {Logical},
        example     = """
            throws? [
                1 + 2
            ] 
            ; => false

            throws? -> 1/0
            ; => true
        """:
            #=======================================================
            let callerLine = CurrentLine
            let stop = SP
            try:
                execCatchable(x)
                # (whatever the action gave is not our result)
                dropUntil(stop)
                push(VFALSE)
            except ReturnTriggered, BreakTriggered, ContinueTriggered:
                raise
            except CatchableError, Defect, VError:
                CurrentLine = callerLine
                dropUntil(stop)
                # (the action may have also taken something that was there
                # before it: whoever called us, counts on finding one value more)
                while SP < stop: push(VNULL)
                push(VTRUE)

    builtin "try",
        alias       = unaliased, 
        op          = opNop,
        rule        = PrefixPrecedence,
        description = "perform action and return its result, or the error it threw",
        args        = {
            "action": {Block,Bytecode}
        },
        attrs       = {
            "verbose"   : ({Logical},"print all error messages as usual")
        },
        returns     = {Any},
        example     = """
            err: try [
                ; let's try something dangerous
                print 10 / 0
            ]

            type err
            ; => :error

            try -> 1 + 2
            ; => 3

            ; Tips: mixing errors and returned values
            
            f: $[][ throw "some error" ]
            g: $[][ return "hi" ]
            
            (error? err: <= try -> val: f)?
                -> print err\message
                -> print val
            ; some error

            (error? err: <= try -> val: g)?
                -> print err\message
                -> print err
                -> print val
            ; => hi
        """:
            #=======================================================
            let verbose = hadAttr "verbose" 
            let callerLine = CurrentLine
            let stop = SP
            try:
                execCatchable(x)
                # (our result is the last thing the action gave
                # - or null, if it gave nothing at all)
                if SP > stop:
                    let res = pop()
                    dropUntil(stop)
                    push(res)
                else:
                    push(VNULL)
            except ReturnTriggered, BreakTriggered, ContinueTriggered:
                raise
            except VError as e:
                CurrentLine = callerLine
                dropUntil(stop)
                push newError(e)
                if verbose:
                    showError(e)
            except CatchableError, Defect:
                let e = toVError(getCurrentException())
                CurrentLine = callerLine
                dropUntil(stop)
                push newError(e)
                if verbose:
                    showError(e)

    #----------------------------
    # Constants
    #----------------------------

    constant "arithmeticError",
        alias       = unaliased,
        description = "an arithmetic error":
            newErrorKind(ArithmeticErr)

    constant "assertionError",
        alias       = unaliased,
        description = "an assertion error":
            newErrorKind(AssertionErr)

    constant "conversionError",
        alias       = unaliased,
        description = "a conversion error":
            newErrorKind(ConversionErr)
    
    constant "databaseError",
        alias       = unaliased,
        description = "a database error":
            newErrorKind(DatabaseErr)

    constant "indexError",
        alias       = unaliased,
        description = "an index error":
            newErrorKind(IndexErr)

    constant "libraryError",
        alias       = unaliased,
        description = "a library error":
            newErrorKind(LibraryErr)

    constant "nameError",
        alias       = unaliased,
        description = "a name error":
            newErrorKind(NameErr)

    constant "networkError",
        alias       = unaliased,
        description = "a network error":
            newErrorKind(NetworkErr)

    constant "packageError",
        alias       = unaliased,
        description = "a package error":
            newErrorKind(PackageErr)

    constant "parseError",
        alias       = unaliased,
        description = "a parse error":
            newErrorKind(ParseErr)
    
    constant "runtimeError",
        alias       = unaliased,
        description = "a generic runtime error":
            newErrorKind(RuntimeErr)

    constant "syntaxError",
        alias       = unaliased,
        description = "a syntax error":
            newErrorKind(SyntaxErr)

    constant "systemError",
        alias       = unaliased,
        description = "a system error":
            newErrorKind(SystemErr)

    constant "typeError",
        alias       = unaliased,
        description = "a type error":
            newErrorKind(TypeErr)

    constant "uiError",
        alias       = unaliased,
        description = "a UI error":
            newErrorKind(UIErr)
    
    constant "valueError",
        alias       = unaliased,
        description = "a value error":
            newErrorKind(ValueErr)

    constant "vmError",
        alias       = unaliased,
        description = "a VM error":
            newErrorKind(VMErr)
