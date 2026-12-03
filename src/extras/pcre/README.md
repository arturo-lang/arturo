# PCRE (vendored)

[PCRE](https://www.pcre.org/) **8.45** (the last PCRE1 release), from the official
release tarball `pcre-8.45.tar.bz2`
(sha256 `4dae6fdcd2bb0bb6c37b5f97c33c2be954da743985369cddac3546e3218bffb8`).
BSD (see `LICENCE`).

Only part of it is here, unchanged:

- `pcre_*.c` - the sources of the 8-bit library
- `pcre_chartables.c` - copied from `pcre_chartables.c.dist`
- `pcre.h` & `config.h` - copied from `pcre.h.generic` & `config.h.generic`
- `pcre_internal.h`, `ucp.h`
- `sljit/` - the JIT compiler, only for the 64-bit CPUs we support (x86-64 & arm64)

Everything is compiled through `src/extras/libpcre.nim` (via `{.compile.}`),
with the configuration passed as defines there (UTF-8, Unicode properties
& JIT - but on macOS & Windows arm64), so there is no separate build step.
