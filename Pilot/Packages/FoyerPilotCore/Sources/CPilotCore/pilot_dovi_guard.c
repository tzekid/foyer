#include "pilot_dovi_guard.h"

uint32_t pilot_dovi_crc32_mpeg2(
    const uint8_t * PILOT_COUNTED_BY(length) data,
    size_t length
) {
    uint32_t crc = 0xFFFFFFFFu;
    if (!data) {
        return crc;
    }
    for (size_t i = 0; i < length; i++) {
        crc ^= ((uint32_t)data[i]) << 24;
        for (int bit = 0; bit < 8; bit++) {
            if ((crc & 0x80000000u) != 0) {
                crc = (crc << 1) ^ 0x04C11DB7u;
            } else {
                crc <<= 1;
            }
        }
    }
    return crc;
}

PilotDoviStatus pilot_dovi_validate_and_unescape_rpu(
    const uint8_t * PILOT_COUNTED_BY(nal_len) nal_data,
    size_t nal_len,
    uint8_t * PILOT_COUNTED_BY(dst_cap) dst_rbsp,
    size_t dst_cap,
    size_t * PILOT_SINGLE out_rbsp_len
) {
    if (out_rbsp_len) {
        *out_rbsp_len = 0;
    }
    // Minimum HEVC RPU NAL: 2-byte NAL header + 1-byte 0x19 prefix + >=1 payload byte + 4-byte CRC32 + 1-byte 0x80 end
    if (!nal_data || !dst_rbsp || nal_len < 9) {
        return PILOT_DOVI_ERR_TOO_SHORT;
    }

    // HEVC NAL unit type is bits [6..1] of first byte: (nal_data[0] >> 1) & 0x3F
    uint8_t nal_type = (uint8_t)((nal_data[0] >> 1) & 0x3Fu);
    if (nal_type != 62u) {
        return PILOT_DOVI_ERR_NOT_RPU_NAL;
    }

    // Standard ITU-T T.35 / ETSI Dolby Vision RPU prefix byte after 2-byte HEVC NAL header is 0x19.
    if (nal_data[2] != 0x19u) {
        return PILOT_DOVI_ERR_BAD_PREFIX;
    }

    // Bounds-safe RBSP unescape starting at offset 2 (keeps 0x19 prefix byte for downstream parsers).
    size_t w = 0;
    size_t zeros = 0;
    for (size_t i = 2; i < nal_len; i++) {
        uint8_t b = nal_data[i];
        if (zeros == 2 && b == 0x03u) {
            // Emulation prevention byte must precede 0x00..0x03 (valid RBSP).
            if (i + 1 >= nal_len || nal_data[i + 1] > 0x03u) {
                return PILOT_DOVI_ERR_BAD_RBSP;
            }
            zeros = 0;
            continue;
        }
        if (w >= dst_cap) {
            return PILOT_DOVI_ERR_DST_TOO_SMALL;
        }
        dst_rbsp[w++] = b;
        zeros = (b == 0x00u) ? (zeros + 1) : 0;
    }

    // Trim trailing zero padding bytes after trailing 0x80 RBSP stop byte if present.
    size_t eff_len = w;
    while (eff_len > 0 && dst_rbsp[eff_len - 1] == 0x00u) {
        eff_len--;
    }
    if (eff_len < 7 || dst_rbsp[eff_len - 1] != 0x80u) {
        return PILOT_DOVI_ERR_BAD_RBSP;
    }

    // Strip trailing 0x80 stop byte; last 4 bytes before 0x80 are MPEG-2 CRC32 over bytes [1 .. crc_start).
    size_t crc_pos = eff_len - 5;
    if (crc_pos <= 1) {
        return PILOT_DOVI_ERR_TOO_SHORT;
    }

    uint32_t expected_crc =
        ((uint32_t)dst_rbsp[crc_pos] << 24) |
        ((uint32_t)dst_rbsp[crc_pos + 1] << 16) |
        ((uint32_t)dst_rbsp[crc_pos + 2] << 8) |
        ((uint32_t)dst_rbsp[crc_pos + 3]);

    // CRC covers payload after 0x19 prefix byte up to crc_pos.
    size_t crc_payload_len = crc_pos - 1;
    uint32_t computed_crc = pilot_dovi_crc32_mpeg2(&dst_rbsp[1], crc_payload_len);
    if (computed_crc != expected_crc) {
        return PILOT_DOVI_ERR_CRC_MISMATCH;
    }

    if (out_rbsp_len) {
        *out_rbsp_len = eff_len;
    }
    return PILOT_DOVI_OK;
}
