#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>

typedef struct RecorderRing RecorderRing;

RecorderRing *recorder_ring_create(uint32_t capacity);
void recorder_ring_destroy(RecorderRing *ring);
void recorder_ring_push(RecorderRing *ring, const AudioBufferList *input);
uint32_t recorder_ring_read(RecorderRing *ring, float *output, uint32_t maxFrames);
bool recorder_ring_failed(RecorderRing *ring);

typedef struct {
    float left;
    float right;
} RecorderPeaks;

RecorderPeaks recorder_encode_pcm24(const float *samples, uint8_t *bytes, uint32_t frames);
