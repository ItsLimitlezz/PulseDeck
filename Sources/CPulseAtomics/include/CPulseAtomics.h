#ifndef CPULSEATOMICS_H
#define CPULSEATOMICS_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <CoreAudio/CoreAudioTypes.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---------------------------------------------------------------------------
// Plain atomics on uint64_t storage (caller owns the memory).
// ---------------------------------------------------------------------------
uint64_t pd_atomic_load_u64(const uint64_t *p);
void     pd_atomic_store_u64(uint64_t *p, uint64_t v);
uint64_t pd_atomic_add_u64(uint64_t *p, uint64_t v);       // returns previous
uint64_t pd_atomic_exchange_u64(uint64_t *p, uint64_t v);  // returns previous
bool     pd_atomic_cas_u64(uint64_t *p, uint64_t expected, uint64_t desired);

// ---------------------------------------------------------------------------
// Single-producer / single-consumer lock-free ring buffer of Float32 samples.
// Create/destroy off the real-time thread. write* is real-time safe (no locks,
// no allocation). If the ring is full, the excess samples are dropped and
// counted in `dropped`.
// ---------------------------------------------------------------------------
typedef struct pd_ring pd_ring;

pd_ring *pd_ring_create(uint64_t min_capacity);   // rounded up to a power of two
void     pd_ring_destroy(pd_ring *r);
uint64_t pd_ring_capacity(const pd_ring *r);

// Producer side
uint64_t pd_ring_write(pd_ring *r, const float *src, uint64_t n);
// Downmix an AudioBufferList of Float32 (interleaved or planar, any channel
// count) to mono and write `frames` samples.
uint64_t pd_ring_write_downmix_abl(pd_ring *r, const AudioBufferList *abl, uint64_t frames);
// Downmix interleaved Float32 with `channels` channels.
uint64_t pd_ring_write_downmix_interleaved(pd_ring *r, const float *src, uint64_t frames, uint32_t channels);
// Downmix interleaved Int16 with `channels` channels (scaled to [-1, 1]).
uint64_t pd_ring_write_downmix_interleaved_i16(pd_ring *r, const int16_t *src, uint64_t frames, uint32_t channels);

// Consumer side
uint64_t pd_ring_available(const pd_ring *r);
uint64_t pd_ring_read(pd_ring *r, float *dst, uint64_t n);
uint64_t pd_ring_skip(pd_ring *r, uint64_t n);

// Monotonic counters (sample indices since creation/reset).
uint64_t pd_ring_total_written(const pd_ring *r);
uint64_t pd_ring_total_read(const pd_ring *r);
uint64_t pd_ring_dropped(const pd_ring *r);

// Only call when neither producer nor consumer is active.
void     pd_ring_reset(pd_ring *r);

// ---------------------------------------------------------------------------
// Seqlock for publishing a POD value from ONE writer to MANY readers.
// Writer never blocks; readers retry until they get a consistent copy.
// ---------------------------------------------------------------------------
typedef struct pd_seqlock pd_seqlock;

pd_seqlock *pd_seqlock_create(size_t size);
void        pd_seqlock_destroy(pd_seqlock *s);
void        pd_seqlock_write(pd_seqlock *s, const void *src);
void        pd_seqlock_read(const pd_seqlock *s, void *dst);
uint64_t    pd_seqlock_version(const pd_seqlock *s);   // even number, bumps by 2 per write

#ifdef __cplusplus
}
#endif

#endif
