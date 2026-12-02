
{. push used .}

proc miniBuildConfig() =
    --define:MINI

proc webBuildConfig() =
    --define:WEB

proc fullBuildConfig(withUI = true) =
    if withUI:
        --define:UI

proc bundleConfig() =
    --define:BUNDLE
    #--define:NOERRORLINES

{. pop .}