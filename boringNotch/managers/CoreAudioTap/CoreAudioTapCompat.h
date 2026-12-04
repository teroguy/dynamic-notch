/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Atomic gain helper for the CoreAudio Process Tap realtime IOProc.
 * The tap engine is adapted from the Process Tap mixer approach in
 * Vorssaint's vorssaint-utils (https://github.com/vorssaint/vorssaint-utils).
 *
 * The IOProc must not allocate, lock, or touch Objective-C/Swift state. C11
 * atomics keep the gain read lock-free while the UI thread writes it.
 * OSAtomic* is deprecated (and unavailable to Swift 6), so avoid it entirely.
 */

#ifndef BORING_NOTCH_COREAUDIO_TAP_COMPAT_H
#define BORING_NOTCH_COREAUDIO_TAP_COMPAT_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Storage must be at least 8 bytes, 8-byte aligned (allocate as UInt64).
_Static_assert(sizeof(_Atomic float) <= 8, "unexpected _Atomic float size");
_Static_assert(_Alignof(_Atomic float) <= 8, "unexpected _Atomic float alignment");

/// Initializes the atomic before the first use. Storing to uninitialized atomic
/// storage is undefined behaviour (caught by ThreadSanitizer on some SDKs).
static inline void BNAtomicFloatInit(void *storage, float value) {
    atomic_init((_Atomic float *)storage, value);
}

static inline void BNAtomicFloatStore(void *storage, float value) {
    atomic_store_explicit((_Atomic float *)storage, value, memory_order_relaxed);
}

static inline float BNAtomicFloatLoad(const void *storage) {
    return atomic_load_explicit((const _Atomic float *)storage, memory_order_relaxed);
}

#ifdef __cplusplus
}
#endif

#endif /* BORING_NOTCH_COREAUDIO_TAP_COMPAT_H */
