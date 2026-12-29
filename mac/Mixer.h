#pragma once
#include <CoreAudio/CoreAudio.h>

void * _Nonnull bm_create(float level, uint32_t ramp_frames);
void bm_set(void * _Nonnull state, float level);
uint32_t bm_health(void * _Nonnull state);
void bm_destroy(void * _Nonnull state);
OSStatus bm_render(AudioObjectID device, const AudioTimeStamp * _Nonnull now,
                   const AudioBufferList * _Nonnull input, const AudioTimeStamp * _Nonnull inputTime,
                   AudioBufferList * _Nonnull output, const AudioTimeStamp * _Nonnull outputTime,
                   void * _Nullable state);
uint64_t bm_peaks(void * _Nonnull state);
