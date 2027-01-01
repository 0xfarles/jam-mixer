#ifndef JAM_ATOMICS_H
#define JAM_ATOMICS_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    _Atomic size_t value;
} JamAtomicSize;

typedef struct {
    _Atomic uint64_t value;
} JamAtomicU64;

typedef struct {
    _Atomic uint32_t value;
} JamAtomicU32;

static inline void jam_atomic_size_init(JamAtomicSize *ptr, size_t initial) {
    atomic_init(&ptr->value, initial);
}

static inline size_t jam_atomic_size_load_acquire(const JamAtomicSize *ptr) {
    return atomic_load_explicit(&ptr->value, memory_order_acquire);
}

static inline size_t jam_atomic_size_load_relaxed(const JamAtomicSize *ptr) {
    return atomic_load_explicit(&ptr->value, memory_order_relaxed);
}

static inline void jam_atomic_size_store_release(JamAtomicSize *ptr, size_t val) {
    atomic_store_explicit(&ptr->value, val, memory_order_release);
}

static inline void jam_atomic_u64_init(JamAtomicU64 *ptr, uint64_t initial) {
    atomic_init(&ptr->value, initial);
}

static inline uint64_t jam_atomic_u64_load_acquire(const JamAtomicU64 *ptr) {
    return atomic_load_explicit(&ptr->value, memory_order_acquire);
}

static inline uint64_t jam_atomic_u64_load_relaxed(const JamAtomicU64 *ptr) {
    return atomic_load_explicit(&ptr->value, memory_order_relaxed);
}

static inline void jam_atomic_u64_store_release(JamAtomicU64 *ptr, uint64_t val) {
    atomic_store_explicit(&ptr->value, val, memory_order_release);
}

static inline void jam_atomic_fence_acquire(void) {
    atomic_thread_fence(memory_order_acquire);
}

static inline void jam_atomic_fence_release(void) {
    atomic_thread_fence(memory_order_release);
}

#endif /* JAM_ATOMICS_H */
