#ifndef FOYER_PLAYBACK_H
#define FOYER_PLAYBACK_H
#include <stdint.h>
#include <stdbool.h>

typedef struct { uint8_t phase, report; } FoyerStep;
FoyerStep foyer_advance(uint8_t phase, uint8_t event, bool current);
uint8_t foyer_back(uint8_t surface);
#endif
