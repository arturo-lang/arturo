#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/processes.nim
#=======================================================

## Helpers for child processes.

#=======================================
# Libraries
#=======================================

import osproc

when defined(posix):
    import posix, strutils

when defined(linux):
    import os

#=======================================
# Helpers
#=======================================

when defined(posix):
    iterator processes(): tuple[pid, parent: int] =
        ## All running processes, with the one that started each
        when defined(linux):
            # (there may be no `ps`, e.g. in a container)
            for kind, path in walkDir("/proc"):
                let name = path.lastPathPart
                if kind == pcDir and name.allCharsInSet(Digits):
                    try:
                        # pid (name) state parent ... (the name may have anything in it)
                        let stat = readFile(path / "stat")
                        yield (parseInt(name), parseInt(stat[stat.rfind(')')+1..^1].splitWhitespace()[1]))
                    except CatchableError:
                        discard         # it's just finished
        else:
            for line in execProcess("ps -ax -o pid= -o ppid=").splitLines():
                let parts = line.splitWhitespace()
                if parts.len == 2:
                    yield (parseInt(parts[0]), parseInt(parts[1]))

    proc startedBy(pid: int): seq[int] =
        ## Everything given process has started, directly or not
        var all: seq[tuple[pid, parent: int]]
        for process in processes(): all.add(process)

        var pending = @[pid]
        while pending.len > 0:
            let current = pending.pop()
            for (child, parent) in all:
                if parent == current and child notin result:
                    result.add(child)
                    pending.add(child)

#=======================================
# Methods
#=======================================

proc terminateAll*(p: Process) =
    ## Terminate given process, along with whatever it has started:
    ## e.g. for a command, not just the shell that runs it
    when defined(posix):
        var started: seq[int]
        try: started = startedBy(p.processID)
        except CatchableError: discard

        p.terminate()
        for pid in started:
            discard posix.kill(Pid(pid), SIGTERM)
    else:
        p.terminate()
