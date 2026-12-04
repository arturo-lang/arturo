//=======================================================
// Arturo
// Programming Language + Bytecode VM compiler
// (c) 2019-2026 Yanis Zafirópulos
//
// @file: extras/uiticker/uiticker.h
//=======================================================

#ifndef __UITICKER_H
#define __UITICKER_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*ui_ticker_fn)(void);

// Calls `fn` every `ms` milliseconds, from the UI's own event loop
// (on the main thread), for as long as that loop is running.
// Only the first call does anything.
void start_ui_ticker(int ms, ui_ticker_fn fn);

#ifdef __cplusplus
}
#endif

#endif
