#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: extras/web/times.nim
#=======================================================

# `std/times` for Web builds: the very same module (copied 
# from the stdlib by config.nims), only compiled with range 
# & overflow checks on - without them, Nim's JS backend 
# produces broken code for it

# (the stdlib's own warnings - deprecations & co. - are not ours)
{.push rangeChecks: on, overflowChecks: on.}
{.push warning[Deprecated]: off, warning[ImplicitDefaultValue]: off.}
include "../../../.cache/web/stdtimes"
{.pop.}
{.pop.}
