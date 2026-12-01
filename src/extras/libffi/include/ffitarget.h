/* ffitarget.h

   Hand-written for Arturo: picks the architecture's own
   ffitarget.h (what `configure` would copy here) */

#if defined(__x86_64__) || defined(_M_X64)
# include "../src/x86/ffitarget.h"
#elif defined(__aarch64__) || defined(__arm64__) || defined(_M_ARM64)
# include "../src/aarch64/ffitarget.h"
#else
# error "This vendored libffi supports only amd64 & arm64 - build with -d:SYSTEM_LIBFFI"
#endif
