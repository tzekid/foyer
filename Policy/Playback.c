#include "Playback.h"
#include "Cells.inc"

#define COUNT(array) (sizeof(array) / sizeof((array)[0]))
static_assert(COUNT(steps) == 5 && COUNT(steps[0]) == 7 && COUNT(previous) == 9);

FoyerStep foyer_advance(uint8_t phase, uint8_t event, bool current) {
    if (phase >= COUNT(steps) || event >= COUNT(steps[0])) {
        return (FoyerStep){4, 0};
    }
    return steps[phase][event][current ? 1 : 0];
}

uint8_t foyer_back(uint8_t surface) {
    return surface < COUNT(previous) ? previous[surface] : 0;
}
