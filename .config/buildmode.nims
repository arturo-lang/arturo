
{. push used .}

proc miniBuildConfig() =
    --define:MINI

proc webBuildConfig() =
    --define:WEB

proc fullBuildConfig(withUI = true) =
    --define:DOCGEN

    --define:PARSERS

    if withUI:
        --define:CLIPBOARD
        --define:DIALOGS
        --define:WEBVIEW
    else:
        --define:NOUI

proc bundleConfig() =
    --define:BUNDLE
    #--define:NOERRORLINES

{. pop .}