
{. push used .}

proc miniBuildConfig() =
    --define:MINI

proc webBuildConfig() =
    --define:WEB

proc fullBuildConfig(withUI = true) =
    if withUI:
        --define:UI
        --define:DIALOGS
        --define:WEBVIEW
    else:
        --define:NOUI

proc bundleConfig() =
    --define:BUNDLE
    #--define:NOERRORLINES

{. pop .}