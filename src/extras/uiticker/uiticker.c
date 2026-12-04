//=======================================================
// Arturo
// Programming Language + Bytecode VM compiler
// (c) 2019-2026 Yanis Zafirópulos
//
// @file: extras/uiticker/uiticker.c
//=======================================================

#include "uiticker.h"

#if defined(__APPLE__)

#include <CoreFoundation/CoreFoundation.h>

static void ticker_callback(CFRunLoopTimerRef timer, void* info) {
    (void)timer;
    ((ui_ticker_fn)info)();
}

void start_ui_ticker(int ms, ui_ticker_fn fn) {
    static CFRunLoopTimerRef timer = NULL;
    if (timer) return;

    CFRunLoopTimerContext context = { 0, (void*)fn, NULL, NULL, NULL };
    double interval = ms / 1000.0;
    timer = CFRunLoopTimerCreate(kCFAllocatorDefault,
                                 CFAbsoluteTimeGetCurrent() + interval,
                                 interval, 0, 0, ticker_callback, &context);

    // (common modes: so that it keeps going e.g.
    // while a menu is open, or the window is being resized)
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
}

#elif defined(_WIN32)

#include <windows.h>

static ui_ticker_fn ticker_fn = NULL;

static void CALLBACK ticker_callback(HWND hwnd, UINT msg, UINT_PTR id, DWORD time) {
    (void)hwnd; (void)msg; (void)id; (void)time;
    if (ticker_fn) ticker_fn();
}

void start_ui_ticker(int ms, ui_ticker_fn fn) {
    if (ticker_fn) return;

    ticker_fn = fn;
    // (a thread timer: fired by the thread's message loop)
    SetTimer(NULL, 0, (UINT)ms, ticker_callback);
}

#else

#include <glib.h>

static gboolean ticker_callback(gpointer data) {
    ((ui_ticker_fn)data)();
    return G_SOURCE_CONTINUE;
}

void start_ui_ticker(int ms, ui_ticker_fn fn) {
    static int started = 0;
    if (started) return;

    started = 1;
    g_timeout_add((guint)ms, ticker_callback, (gpointer)fn);
}

#endif
