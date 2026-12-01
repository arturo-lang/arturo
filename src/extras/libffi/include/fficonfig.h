/* fficonfig.h

   Hand-written for Arturo, instead of running `configure`:
   one file for every platform we support (amd64 & arm64,
   on Linux, FreeBSD, macOS & Windows/MinGW), with the values
   `configure` would come up with for each one of them.

   Static trampolines (FFI_EXEC_STATIC_TRAMP) are not enabled:
   on Linux, closures go through libffi's mmap-based allocator
   (as with `configure --disable-exec-static-tramp`). */

#ifndef LIBFFI_CONFIG_H
#define LIBFFI_CONFIG_H

#define PACKAGE "libffi"
#define PACKAGE_BUGREPORT "http://github.com/libffi/libffi/issues"
#define PACKAGE_NAME "libffi"
#define PACKAGE_STRING "libffi 3.8.2"
#define PACKAGE_TARNAME "libffi"
#define PACKAGE_URL ""
#define PACKAGE_VERSION "3.8.2"
#define VERSION "3.8.2"

/* Headers & functions */

#define STDC_HEADERS 1
#define HAVE_MEMCPY 1
#define HAVE_INTTYPES_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDIO_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1

#if !defined(_WIN32)
# define HAVE_DLFCN_H 1
# define HAVE_STRINGS_H 1
# define HAVE_SYS_STAT_H 1
# define HAVE_SYS_TYPES_H 1
# define HAVE_UNISTD_H 1
#endif

#if defined(__linux__) || defined(__APPLE__)
# define HAVE_ALLOCA_H 1
#endif

/* Types */

#define SIZEOF_DOUBLE 8
#define SIZEOF_SIZE_T 8

#if defined(__SIZEOF_LONG_DOUBLE__)
# define SIZEOF_LONG_DOUBLE __SIZEOF_LONG_DOUBLE__
# if __SIZEOF_LONG_DOUBLE__ > 8
#  define HAVE_LONG_DOUBLE 1
# endif
#else
# define SIZEOF_LONG_DOUBLE 8
#endif

#if defined(__SIZEOF_INT128__)
# define HAVE_INT128 1
#endif

/* Assembler */

#if !defined(_WIN32)
# define HAVE_AS_CFI_PSEUDO_OP 1
# define HAVE_HIDDEN_VISIBILITY_ATTRIBUTE 1
#endif

#if defined(__x86_64__)
# define HAVE_AS_X86_PCREL 1
# if defined(__ELF__)
#  define HAVE_AS_X86_64_UNWIND_SECTION_TYPE 1
# endif
#endif

#define EH_FRAME_FLAGS "a"
#define HAVE_RO_EH_FRAME 1

#if defined(__APPLE__)
# define SYMBOL_UNDERSCORE 1
#endif

/* Executable memory for closures */

#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
/* we cannot use PROT_EXEC here: we use the pre-built trampoline table */
# define FFI_EXEC_TRAMPOLINE_TABLE 1
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__DragonFly__) || defined(__OpenBSD__)
/* we cannot use malloc'd memory here: we go through mmap */
# define FFI_MMAP_EXEC_WRIT 1
#endif

/* Visibility (as in fficonfig.h.in) */

#ifdef HAVE_HIDDEN_VISIBILITY_ATTRIBUTE
#ifdef LIBFFI_ASM
#ifdef __APPLE__
#define FFI_HIDDEN(name) .private_extern name
#else
#define FFI_HIDDEN(name) .hidden name
#endif
#else
#define FFI_HIDDEN __attribute__ ((visibility ("hidden")))
#endif
#else
#ifdef LIBFFI_ASM
#define FFI_HIDDEN(name)
#else
#define FFI_HIDDEN
#endif
#endif

#endif /* LIBFFI_CONFIG_H */
