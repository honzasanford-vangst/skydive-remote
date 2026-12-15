// Loopback ring buffer for the Phone Mic device.
//
// Audio written to the device's output at sample time T is read back by its input when the
// input reaches sample time T. Frames are indexed by absolute sample time modulo the ring size,
// so no read/write pointers are needed. Each frame is cleared after it is read, so when the Mac
// helper stops playing, Skydive hears silence instead of the last audio repeating.
//
// Single-threaded by design: Core Audio calls both operations from the device's IO thread.

#ifndef LOOPBACK_RING_H
#define LOOPBACK_RING_H

#include <stdint.h>
#include <string.h>

#define LOOPBACK_RING_FRAMES 16384u  // ~340 ms at 48 kHz; also the zero-timestamp period
#define LOOPBACK_CHANNELS 1u

typedef struct {
    float samples[LOOPBACK_RING_FRAMES * LOOPBACK_CHANNELS];
} LoopbackRing;

static inline uint64_t LoopbackRing_Index(double sampleTime) {
    int64_t t = (int64_t)sampleTime;
    if (t < 0) t = 0;
    return (uint64_t)t % LOOPBACK_RING_FRAMES;
}

static inline void LoopbackRing_Clear(LoopbackRing *ring) {
    memset(ring->samples, 0, sizeof(ring->samples));
}

// Stores frames in the ring, replacing what was there. Core Audio hands the driver the final mix
// of all output clients, so there is nothing to add to; overwriting also means audio left over
// when nothing was reading can't pile up.
static inline void LoopbackRing_Write(LoopbackRing *ring, double sampleTime, const float *in, uint32_t frames) {
    uint64_t index = LoopbackRing_Index(sampleTime);
    for (uint32_t f = 0; f < frames; f++) {
        for (uint32_t c = 0; c < LOOPBACK_CHANNELS; c++) {
            ring->samples[index * LOOPBACK_CHANNELS + c] = in[f * LOOPBACK_CHANNELS + c];
        }
        index = (index + 1) % LOOPBACK_RING_FRAMES;
    }
}

// Copies frames out of the ring, then clears them.
static inline void LoopbackRing_Read(LoopbackRing *ring, double sampleTime, float *out, uint32_t frames) {
    uint64_t index = LoopbackRing_Index(sampleTime);
    for (uint32_t f = 0; f < frames; f++) {
        for (uint32_t c = 0; c < LOOPBACK_CHANNELS; c++) {
            out[f * LOOPBACK_CHANNELS + c] = ring->samples[index * LOOPBACK_CHANNELS + c];
            ring->samples[index * LOOPBACK_CHANNELS + c] = 0.0f;
        }
        index = (index + 1) % LOOPBACK_RING_FRAMES;
    }
}

#endif
