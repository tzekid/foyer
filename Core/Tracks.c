#include "Foyer.h"

// IDs in a player can be unrelated to the server's ordinal or file stream ID.
// Keep forced captions separate. A missing commentary or SDH tag in a container
// needs supporting evidence from the demux index or an unambiguous ordinal.
int32_t foyer_track(FoyerTrack wanted, size_t count,
                    const FoyerTrack * __counted_by(count) actual) {
    int best = 0;
    int32_t result = -1;
    for (size_t i = 0; i < count; i++) {
        const FoyerTrack t = actual[i];
        if (wanted.language && t.language && wanted.language != t.language) continue;
        if (wanted.codec && t.codec && wanted.codec != t.codec) continue;
        const int difference = wanted.roles ^ t.roles;
        if (difference & 1) continue;
        const bool same_order = wanted.order >= 0 && wanted.order == t.order;
        const bool same_stream = wanted.source >= 0 && wanted.source == t.source;
        if (difference && !same_order && !same_stream) continue;
        int score = difference ? -1 : 0;
        if (wanted.roles && !difference) score += 5;
        if (wanted.language && wanted.language == t.language) score += 4;
        if (wanted.codec && wanted.codec == t.codec) score += 2;
        if (same_order) score += 3;
        if (same_stream) score += 2;
        if (score > best) { best = score; result = t.player; }
        else if (score == best) result = -1;
    }
    return result;
}
