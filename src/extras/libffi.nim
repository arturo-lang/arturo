#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: extras/libffi.nim
#=======================================================

## A thin wrapper around libffi:
## just what we need to call - and be called by - C functions

#=======================================
# Compilation & Linking
#=======================================

# By default, we use our own copy of libffi (3.8.2):
# the C sources, along with the assembly for amd64 & arm64,
# and hand-written `ffi.h`, `ffitarget.h` & `fficonfig.h` 
# instead of `configure`.
#
# With `-d:SYSTEM_LIBFFI` - or on any other architecture - 
# we link to the system's one instead.

when defined(SYSTEM_LIBFFI) or not (defined(amd64) or defined(arm64)):
    when defined(macosx):
        const ffiHeader = "<ffi/ffi.h>"
    else:
        const ffiHeader = "<ffi.h>"

    {.passL: "-lffi".}
else:
    import std/os

    const
        libffiDir = parentDir(currentSourcePath()) / "libffi"
        ffiHeader = "ffi.h"

    {.passC: "-I" & libffiDir / "include".}

    {.compile: "libffi/src/prep_cif.c".}
    {.compile: "libffi/src/types.c".}
    {.compile: "libffi/src/closures.c".}
    {.compile: "libffi/src/tramp.c".}

    when defined(amd64):
        when defined(windows):
            {.compile: "libffi/src/x86/ffiw64.c".}
            {.compile: "libffi/src/x86/win64.S".}
        else:
            {.compile: "libffi/src/x86/ffi64.c".}
            {.compile: "libffi/src/x86/unix64.S".}
            {.compile: "libffi/src/x86/ffiw64.c".}
            {.compile: "libffi/src/x86/win64.S".}
    else:
        {.compile: "libffi/src/aarch64/ffi.c".}
        {.compile: "libffi/src/aarch64/sysv.S".}

#=======================================
# Types
#=======================================

type
    FfiType* {.importc: "ffi_type", header: ffiHeader, bycopy.} = object
        size*       : csize_t
        alignment*  : cushort
        `type`*     : cushort
        elements*   : ptr ptr FfiType

    FfiCif* {.importc: "ffi_cif", header: ffiHeader, bycopy.} = object
        nargs*      : cuint
        rtype*      : ptr FfiType
        bytes*      : cuint

    FfiFunction* = proc () {.cdecl.}

    FfiClosureHandler* = proc (cif: ptr FfiCif, ret: pointer, args: ptr pointer, userData: pointer) {.cdecl.}

#=======================================
# Constants
#=======================================

const
    FFI_OK*             = cint(0)
    FFI_TYPE_STRUCT*    = cushort(13)

var
    FFI_DEFAULT_ABI* {.importc: "FFI_DEFAULT_ABI", header: ffiHeader, nodecl.}: cint
    FFI_CLOSURE_SIZE* {.importc: "sizeof(ffi_closure)", header: ffiHeader, nodecl.}: csize_t

    ffi_type_void*      {.importc, header: ffiHeader.}: FfiType
    ffi_type_uint8*     {.importc, header: ffiHeader.}: FfiType
    ffi_type_sint8*     {.importc, header: ffiHeader.}: FfiType
    ffi_type_uint16*    {.importc, header: ffiHeader.}: FfiType
    ffi_type_sint16*    {.importc, header: ffiHeader.}: FfiType
    ffi_type_uint32*    {.importc, header: ffiHeader.}: FfiType
    ffi_type_sint32*    {.importc, header: ffiHeader.}: FfiType
    ffi_type_uint64*    {.importc, header: ffiHeader.}: FfiType
    ffi_type_sint64*    {.importc, header: ffiHeader.}: FfiType
    ffi_type_float*     {.importc, header: ffiHeader.}: FfiType
    ffi_type_double*    {.importc, header: ffiHeader.}: FfiType
    ffi_type_pointer*   {.importc, header: ffiHeader.}: FfiType

#=======================================
# Functions
#=======================================

proc ffi_prep_cif*(cif: ptr FfiCif, abi: cint, nargs: cuint, rtype: ptr FfiType, atypes: ptr ptr FfiType): cint
    {.importc, header: ffiHeader.}

proc ffi_prep_cif_var*(cif: ptr FfiCif, abi: cint, nfixedargs: cuint, ntotalargs: cuint, rtype: ptr FfiType, atypes: ptr ptr FfiType): cint
    {.importc, header: ffiHeader.}

proc ffi_call*(cif: ptr FfiCif, fn: FfiFunction, rvalue: pointer, avalue: ptr pointer)
    {.importc, header: ffiHeader.}

proc ffi_closure_alloc*(size: csize_t, code: ptr pointer): pointer
    {.importc, header: ffiHeader.}

proc ffi_closure_free*(closure: pointer)
    {.importc, header: ffiHeader.}

proc ffi_prep_closure_loc*(closure: pointer, cif: ptr FfiCif, fun: FfiClosureHandler, userData: pointer, codeloc: pointer): cint
    {.importc, header: ffiHeader.}
