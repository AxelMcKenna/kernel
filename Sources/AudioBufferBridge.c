#include "AudioBufferBridge.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct RecorderRing {
    _Atomic uint64_t consumed;
    _Atomic uint64_t produced;
    _Atomic bool failed;
    uint32_t capacity;
    float samples[];
};

RecorderRing *recorder_ring_create(uint32_t capacity) {
    if (capacity == 0 || (capacity & (capacity - 1)) != 0) {
        return NULL;
    }
    RecorderRing *ring = calloc(1, sizeof(RecorderRing) + capacity * 2 * sizeof(float));
    if (ring != NULL) {
        ring->capacity = capacity;
        atomic_init(&ring->consumed, 0);
        atomic_init(&ring->produced, 0);
        atomic_init(&ring->failed, false);
        // Touch each page outside the Core Audio callback.
        memset(ring->samples, 0, capacity * 2 * sizeof(float));
    }
    return ring;
}

void recorder_ring_destroy(RecorderRing *ring) {
    free(ring);
}

void recorder_ring_push(RecorderRing *ring, const AudioBufferList *input) {
    if (atomic_load_explicit(&ring->failed, memory_order_relaxed) || input->mNumberBuffers == 0) {
        return;
    }

    const AudioBuffer *buffers = input->mBuffers;
    bool interleaved = input->mNumberBuffers == 1 && buffers[0].mNumberChannels == 2;
    bool planar = input->mNumberBuffers == 2 && buffers[0].mNumberChannels == 1
        && buffers[1].mNumberChannels == 1 && buffers[0].mDataByteSize == buffers[1].mDataByteSize;
    size_t stride = interleaved ? 2 * sizeof(float) : sizeof(float);
    if (buffers[0].mDataByteSize == 0) {
        return;
    }
    if ((!interleaved && !planar) || buffers[0].mData == NULL
        || (planar && buffers[1].mData == NULL) || buffers[0].mDataByteSize % stride != 0) {
        atomic_store_explicit(&ring->failed, true, memory_order_release);
        return;
    }

    uint32_t frames = (uint32_t)(buffers[0].mDataByteSize / stride);
    uint64_t produced = atomic_load_explicit(&ring->produced, memory_order_relaxed);
    uint64_t consumed = atomic_load_explicit(&ring->consumed, memory_order_acquire);
    if (frames > ring->capacity - (produced - consumed)) {
        atomic_store_explicit(&ring->failed, true, memory_order_release);
        return;
    }

    const float *left = buffers[0].mData;
    const float *right = planar ? buffers[1].mData : left + 1;
    size_t sampleStride = interleaved ? 2 : 1;
    for (uint32_t frame = 0; frame < frames; frame++) {
        size_t target = ((produced + frame) & (ring->capacity - 1)) * 2;
        ring->samples[target] = left[frame * sampleStride];
        ring->samples[target + 1] = right[frame * sampleStride];
    }
    atomic_store_explicit(&ring->produced, produced + frames, memory_order_release);
}

uint32_t recorder_ring_read(RecorderRing *ring, float *output, uint32_t maxFrames) {
    uint64_t consumed = atomic_load_explicit(&ring->consumed, memory_order_relaxed);
    uint64_t available = atomic_load_explicit(&ring->produced, memory_order_acquire) - consumed;
    uint32_t frames = available < maxFrames ? (uint32_t)available : maxFrames;
    size_t start = consumed & (ring->capacity - 1);
    size_t first = ring->capacity - start;
    if (first > frames) {
        first = frames;
    }
    memcpy(output, ring->samples + start * 2, first * 2 * sizeof(float));
    memcpy(output + first * 2, ring->samples, (frames - first) * 2 * sizeof(float));
    atomic_store_explicit(&ring->consumed, consumed + frames, memory_order_release);
    return frames;
}

bool recorder_ring_failed(RecorderRing *ring) {
    return atomic_load_explicit(&ring->failed, memory_order_acquire);
}

RecorderPeaks recorder_encode_pcm24(const float *samples, uint8_t *bytes, uint32_t frames) {
    RecorderPeaks peaks = {0};
    for (size_t index = 0; index < (size_t)frames * 2; index++) {
        float sample = isfinite(samples[index]) ? samples[index] : 0;
        float scaled = fmaxf(-8388608.0f, fminf(8388607.0f, sample * 8388608.0f));
        int32_t quantized = (int32_t)lrintf(scaled);
        uint32_t bits = (uint32_t)quantized;
        bytes[index * 3] = (uint8_t)bits;
        bytes[index * 3 + 1] = (uint8_t)(bits >> 8);
        bytes[index * 3 + 2] = (uint8_t)(bits >> 16);
        float *peak = index % 2 == 0 ? &peaks.left : &peaks.right;
        if (quantized != 0) {
            *peak = fmaxf(*peak, fabsf(sample));
        }
    }
    return peaks;
}
