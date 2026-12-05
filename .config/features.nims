
{. push used .}

proc webConfig() =
    --define:WEB

proc uiConfig() =
    --define:UI

proc ffiConfig() =
    --define:FFI

proc muslConfig() =
    # a fully static binary: no dependencies at all, not even
    # the system's libc - but no loading of shared libraries
    # either (so: no FFI)
    --define:MUSL
    --passL:"-static"

proc bundleConfig() =
    --define:BUNDLE
    #--define:NOERRORLINES

    # only what's actually used gets linked: e.g. whatever
    # only modules a bundle doesn't include would need
    if hostOS == "macosx":
        --passL:"-Wl,-dead_strip"
    else:
        --passC:"-ffunction-sections -fdata-sections"
        --passL:"-Wl,--gc-sections"

{. pop .}