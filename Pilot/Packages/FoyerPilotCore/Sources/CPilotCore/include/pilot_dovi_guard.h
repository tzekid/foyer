#ifndef PILOT_DOVI_GUARD_H
#define PILOT_DOVI_GUARD_H

#include "pilot_bounds.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum PilotDoviStatus : int32_t {
    PILOT_DOVI_OK = 0,
    PILOT_DOVI_ERR_TOO_SHORT = -1,
    PILOT_DOVI_ERR_NOT_RPU_NAL = -2,
    PILOT_DOVI_ERR_BAD_PREFIX = -3,
    PILOT_DOVI_ERR_DST_TOO_SMALL = -4,
    PILOT_DOVI_ERR_BAD_RBSP = -5,
    PILOT_DOVI_ERR_CRC_MISMATCH = -6,
} PilotDoviStatus;

/// Computes IEEE/MPEG-2 CRC32 (poly 0x04C11DB7, init 0xFFFFFFFF, non-reflected, no final XOR)
/// used by ITU-T H.265 / ETSI TS 103 572 Dolby Vision RPU payloads.
uint32_t pilot_dovi_crc32_mpeg2(
    const uint8_t * PILOT_COUNTED_BY(length) data,
    size_t length
);

/// Validates an HEVC NAL type 62 (UNSPEC62) Dolby Vision RPU unit before any external parser touches it:
/// checks NAL header, unescapes RBSP (00 00 03 -> 00 00) into dst, and verifies trailing 4-byte MPEG-2 CRC32.
PilotDoviStatus pilot_dovi_validate_and_unescape_rpu(
    const uint8_t * PILOT_COUNTED_BY(nal_len) nal_data,
    size_t nal_len,
    uint8_t * PILOT_COUNTED_BY(dst_cap) dst_rbsp,
    size_t dst_cap,
    size_t * PILOT_SINGLE out_rbsp_len
);

#ifdef __cplusplus
}
#endif

#endif /* PILOT_DOVI_GUARD_H */
