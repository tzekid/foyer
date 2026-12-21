#ifndef PILOT_BOUNDS_H
#define PILOT_BOUNDS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__has_feature)
#if __has_feature(bounds_safety)
#define PILOT_HAS_BOUNDS_SAFETY 1
#else
#define PILOT_HAS_BOUNDS_SAFETY 0
#endif
#else
#define PILOT_HAS_BOUNDS_SAFETY 0
#endif

#if !defined(__OBJC__) && !defined(__cplusplus) && defined(__has_include)
#if __has_include(<ptrcheck.h>)
#include <ptrcheck.h>
#endif
#endif

#if PILOT_HAS_BOUNDS_SAFETY
#define PILOT_COUNTED_BY(N) __counted_by(N)
#define PILOT_SIZED_BY(N) __sized_by(N)
#define PILOT_SINGLE __single
#define PILOT_BIDI_INDEXABLE __bidi_indexable
#define PILOT_UNSAFE_INDEXABLE __unsafe_indexable
#define PILOT_FORGE_SINGLE(T, P) __unsafe_forge_single(T, P)
#define PILOT_FORGE_BIDI(T, P, SZ) __unsafe_forge_bidi_indexable(T, P, SZ)
#define PILOT_ASSUME_UNSAFE_BEGIN __ptrcheck_abi_assume_unsafe_indexable()
#define PILOT_ASSUME_SINGLE_END __ptrcheck_abi_assume_single()
#else
#if defined(__has_attribute) && __has_attribute(__counted_by__)
#define PILOT_COUNTED_BY(N) __attribute__((__counted_by__(N)))
#else
#define PILOT_COUNTED_BY(N)
#endif
#if defined(__has_attribute) && __has_attribute(__sized_by__)
#define PILOT_SIZED_BY(N) __attribute__((__sized_by__(N)))
#else
#define PILOT_SIZED_BY(N)
#endif
#define PILOT_SINGLE
#define PILOT_BIDI_INDEXABLE
#define PILOT_UNSAFE_INDEXABLE
#define PILOT_FORGE_SINGLE(T, P) ((T)(P))
#define PILOT_FORGE_BIDI(T, P, SZ) ((T)(P))
#define PILOT_ASSUME_UNSAFE_BEGIN
#define PILOT_ASSUME_SINGLE_END
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// Runtime verification that CPilotCore C translation units were compiled with -fbounds-safety.
bool pilot_is_bounds_safety_enabled(void);

/// Compile-time C standard version reported by the C translation units (expect >= 202311L for C23).
long pilot_c_standard_version(void);

#ifdef __cplusplus
}
#endif

#endif /* PILOT_BOUNDS_H */
