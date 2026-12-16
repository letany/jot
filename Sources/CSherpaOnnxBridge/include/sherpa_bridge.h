#ifndef SHERPA_BRIDGE_H
#define SHERPA_BRIDGE_H

#include <stdint.h>

typedef struct SherpaOnnxSpeakerEmbeddingExtractorConfig {
  const char *model;
  int32_t num_threads;
  int32_t debug;
  const char *provider;
} SherpaOnnxSpeakerEmbeddingExtractorConfig;

#endif
