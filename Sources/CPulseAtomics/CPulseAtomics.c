#include "CPulseAtomics.h"
#include <stdlib.h>
#include <string.h>

uint64_t pd_atomic_load_u64(const uint64_t *p) { return __atomic_load_n(p, __ATOMIC_ACQUIRE); }
void pd_atomic_store_u64(uint64_t *p, uint64_t v) { __atomic_store_n(p, v, __ATOMIC_RELEASE); }
uint64_t pd_atomic_add_u64(uint64_t *p, uint64_t v) { return __atomic_fetch_add(p, v, __ATOMIC_ACQ_REL); }
uint64_t pd_atomic_exchange_u64(uint64_t *p, uint64_t v) { return __atomic_exchange_n(p, v, __ATOMIC_ACQ_REL); }
bool pd_atomic_cas_u64(uint64_t *p, uint64_t expected, uint64_t desired) {
    return __atomic_compare_exchange_n(p, &expected, desired, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

// ---------------------------------------------------------------------------
// Ring buffer
// ---------------------------------------------------------------------------
struct pd_ring {
    float   *buffer;
    uint64_t capacity;
    uint64_t mask;
    char     _pad0[64];
    uint64_t head;      // total written (producer-owned)
    char     _pad1[64];
    uint64_t tail;      // total read (consumer-owned)
    char     _pad2[64];
    uint64_t dropped;
};

pd_ring *pd_ring_create(uint64_t min_capacity) {
    uint64_t cap = 1024;
    while (cap < min_capacity) cap <<= 1;
    pd_ring *r = (pd_ring *)calloc(1, sizeof(pd_ring));
    if (!r) return NULL;
    r->buffer = (float *)calloc(cap, sizeof(float));
    if (!r->buffer) { free(r); return NULL; }
    r->capacity = cap;
    r->mask = cap - 1;
    return r;
}

void pd_ring_destroy(pd_ring *r) {
    if (!r) return;
    free(r->buffer);
    free(r);
}

uint64_t pd_ring_capacity(const pd_ring *r) { return r->capacity; }

static inline uint64_t ring_free_space(pd_ring *r, uint64_t *head_out) {
    uint64_t head = __atomic_load_n(&r->head, __ATOMIC_RELAXED);
    uint64_t tail = __atomic_load_n(&r->tail, __ATOMIC_ACQUIRE);
    *head_out = head;
    return r->capacity - (head - tail);
}

uint64_t pd_ring_write(pd_ring *r, const float *src, uint64_t n) {
    uint64_t head;
    uint64_t space = ring_free_space(r, &head);
    uint64_t todo = n < space ? n : space;
    for (uint64_t i = 0; i < todo; i++) r->buffer[(head + i) & r->mask] = src[i];
    __atomic_store_n(&r->head, head + todo, __ATOMIC_RELEASE);
    if (todo < n) __atomic_fetch_add(&r->dropped, n - todo, __ATOMIC_RELAXED);
    return todo;
}

uint64_t pd_ring_write_downmix_abl(pd_ring *r, const AudioBufferList *abl, uint64_t frames) {
    if (!abl || abl->mNumberBuffers == 0) return 0;
    uint64_t head;
    uint64_t space = ring_free_space(r, &head);
    uint64_t todo = frames < space ? frames : space;
    uint32_t total_channels = 0;
    for (uint32_t b = 0; b < abl->mNumberBuffers; b++) {
        uint32_t ch = abl->mBuffers[b].mNumberChannels;
        total_channels += ch ? ch : 1;
    }
    float scale = total_channels ? 1.0f / (float)total_channels : 1.0f;
    for (uint64_t i = 0; i < todo; i++) {
        float acc = 0.0f;
        for (uint32_t b = 0; b < abl->mNumberBuffers; b++) {
            const AudioBuffer *buf = &abl->mBuffers[b];
            uint32_t ch = buf->mNumberChannels ? buf->mNumberChannels : 1;
            const float *d = (const float *)buf->mData;
            if (!d) continue;
            uint64_t avail_frames = buf->mDataByteSize / (sizeof(float) * ch);
            if (i >= avail_frames) continue;
            for (uint32_t c = 0; c < ch; c++) acc += d[i * ch + c];
        }
        r->buffer[(head + i) & r->mask] = acc * scale;
    }
    __atomic_store_n(&r->head, head + todo, __ATOMIC_RELEASE);
    if (todo < frames) __atomic_fetch_add(&r->dropped, frames - todo, __ATOMIC_RELAXED);
    return todo;
}

uint64_t pd_ring_write_downmix_interleaved(pd_ring *r, const float *src, uint64_t frames, uint32_t channels) {
    if (channels == 0) channels = 1;
    uint64_t head;
    uint64_t space = ring_free_space(r, &head);
    uint64_t todo = frames < space ? frames : space;
    float scale = 1.0f / (float)channels;
    for (uint64_t i = 0; i < todo; i++) {
        float acc = 0.0f;
        for (uint32_t c = 0; c < channels; c++) acc += src[i * channels + c];
        r->buffer[(head + i) & r->mask] = acc * scale;
    }
    __atomic_store_n(&r->head, head + todo, __ATOMIC_RELEASE);
    if (todo < frames) __atomic_fetch_add(&r->dropped, frames - todo, __ATOMIC_RELAXED);
    return todo;
}

uint64_t pd_ring_write_downmix_interleaved_i16(pd_ring *r, const int16_t *src, uint64_t frames, uint32_t channels) {
    if (channels == 0) channels = 1;
    uint64_t head;
    uint64_t space = ring_free_space(r, &head);
    uint64_t todo = frames < space ? frames : space;
    float scale = 1.0f / (32768.0f * (float)channels);
    for (uint64_t i = 0; i < todo; i++) {
        float acc = 0.0f;
        for (uint32_t c = 0; c < channels; c++) acc += (float)src[i * channels + c];
        r->buffer[(head + i) & r->mask] = acc * scale;
    }
    __atomic_store_n(&r->head, head + todo, __ATOMIC_RELEASE);
    if (todo < frames) __atomic_fetch_add(&r->dropped, frames - todo, __ATOMIC_RELAXED);
    return todo;
}

uint64_t pd_ring_available(const pd_ring *r) {
    uint64_t head = __atomic_load_n(&r->head, __ATOMIC_ACQUIRE);
    uint64_t tail = __atomic_load_n(&r->tail, __ATOMIC_RELAXED);
    return head - tail;
}

uint64_t pd_ring_read(pd_ring *r, float *dst, uint64_t n) {
    uint64_t head = __atomic_load_n(&r->head, __ATOMIC_ACQUIRE);
    uint64_t tail = __atomic_load_n(&r->tail, __ATOMIC_RELAXED);
    uint64_t avail = head - tail;
    uint64_t todo = n < avail ? n : avail;
    for (uint64_t i = 0; i < todo; i++) dst[i] = r->buffer[(tail + i) & r->mask];
    __atomic_store_n(&r->tail, tail + todo, __ATOMIC_RELEASE);
    return todo;
}

uint64_t pd_ring_skip(pd_ring *r, uint64_t n) {
    uint64_t head = __atomic_load_n(&r->head, __ATOMIC_ACQUIRE);
    uint64_t tail = __atomic_load_n(&r->tail, __ATOMIC_RELAXED);
    uint64_t avail = head - tail;
    uint64_t todo = n < avail ? n : avail;
    __atomic_store_n(&r->tail, tail + todo, __ATOMIC_RELEASE);
    return todo;
}

uint64_t pd_ring_total_written(const pd_ring *r) { return __atomic_load_n(&r->head, __ATOMIC_ACQUIRE); }
uint64_t pd_ring_total_read(const pd_ring *r) { return __atomic_load_n(&r->tail, __ATOMIC_ACQUIRE); }
uint64_t pd_ring_dropped(const pd_ring *r) { return __atomic_load_n(&r->dropped, __ATOMIC_RELAXED); }

void pd_ring_reset(pd_ring *r) {
    __atomic_store_n(&r->head, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&r->tail, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&r->dropped, 0, __ATOMIC_RELEASE);
}

// ---------------------------------------------------------------------------
// Seqlock
// ---------------------------------------------------------------------------
struct pd_seqlock {
    uint64_t seq;
    size_t   size;
    unsigned char *data;
};

pd_seqlock *pd_seqlock_create(size_t size) {
    pd_seqlock *s = (pd_seqlock *)calloc(1, sizeof(pd_seqlock));
    if (!s) return NULL;
    s->data = (unsigned char *)calloc(1, size ? size : 1);
    s->size = size;
    return s;
}

void pd_seqlock_destroy(pd_seqlock *s) {
    if (!s) return;
    free(s->data);
    free(s);
}

void pd_seqlock_write(pd_seqlock *s, const void *src) {
    uint64_t seq = __atomic_load_n(&s->seq, __ATOMIC_RELAXED);
    __atomic_store_n(&s->seq, seq + 1, __ATOMIC_RELAXED);
    __atomic_thread_fence(__ATOMIC_RELEASE);
    memcpy(s->data, src, s->size);
    __atomic_store_n(&s->seq, seq + 2, __ATOMIC_RELEASE);
}

void pd_seqlock_read(const pd_seqlock *s, void *dst) {
    for (;;) {
        uint64_t s1 = __atomic_load_n(&s->seq, __ATOMIC_ACQUIRE);
        if (s1 & 1) continue;
        memcpy(dst, s->data, s->size);
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        uint64_t s2 = __atomic_load_n(&s->seq, __ATOMIC_RELAXED);
        if (s1 == s2) return;
    }
}

uint64_t pd_seqlock_version(const pd_seqlock *s) { return __atomic_load_n(&s->seq, __ATOMIC_ACQUIRE); }
