
{. push used .}

proc debugConfig() =
    --debugger:on
    --debuginfo
    --linedir:on

proc nativeProfileConfig() =
    --debugger:native
    
{. pop .}