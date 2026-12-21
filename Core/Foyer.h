#ifndef FOYER_H
#define FOYER_H
#include <stddef.h>
#include <stdint.h>
#include <ptrcheck.h>

typedef struct {
    int32_t player;
    int32_t source;
    int32_t order;
    int32_t language;
    int32_t codec;
    int32_t roles;
} FoyerTrack;

int32_t foyer_track(FoyerTrack wanted, size_t count,
                    const FoyerTrack * __counted_by(count) actual);

#endif
