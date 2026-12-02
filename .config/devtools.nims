
{. push used .}

proc debugConfig() =
    --debugger:on
    --debuginfo
    --linedir:on

proc profileConfig() =
    --define:PROFILE 
    --profiler:on 
    --stackTrace:on
    
proc nativeProfileConfig() =
    --debugger:native
    
{. pop .}