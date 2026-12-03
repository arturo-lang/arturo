#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: extras/libpcre.nim
#=======================================================

## The vendored PCRE (extras/pcre), compiled in:
## used through Nim's std/pcre (with `--dynlibOverride:pcre`,
## see `configPCRE` in config.nims)

#=======================================
# Libraries
#=======================================

import std/[macros, os]

#=======================================
# Compilation & Linking
#=======================================

const
    pcreDir = currentSourcePath().parentDir() / "pcre"

    pcreSources = [
        "byte_order", "chartables", "compile", "config", "dfa_exec",
        "exec", "fullinfo", "get", "globals", "jit_compile", "maketables",
        "newline", "ord2utf8", "refcount", "string_utils", "study",
        "tables", "ucd", "valid_utf8", "version", "xclass"
    ]

    # JIT everywhere, but on macOS & Windows arm64: PCRE 8.45's
    # JIT doesn't support them (e.g. Apple Silicon's W^X)
    pcreJIT =
        if defined(arm64) and (defined(macosx) or defined(windows)): ""
        else: " -DSUPPORT_JIT"

    pcreFlags =
        "-DHAVE_CONFIG_H -DPCRE_STATIC -DSUPPORT_PCRE8 -DSUPPORT_UTF -DSUPPORT_UCP" &
        " -DHAVE_STDINT_H -DHAVE_INTTYPES_H -DHAVE_LIMITS_H -DHAVE_MEMMOVE" &
        " -DHAVE_STDLIB_H -DHAVE_STRING_H" & pcreJIT

macro compilePcre(): untyped =
    result = newStmtList()
    for src in pcreSources:
        result.add nnkPragma.newTree(
            nnkCall.newTree(
                ident("compile"),
                newLit(pcreDir / ("pcre_" & src & ".c")),
                newLit(pcreFlags)
            )
        )

compilePcre()
