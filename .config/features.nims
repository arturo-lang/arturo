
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

{. pop .}