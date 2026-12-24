/* DES（ECB / CBC），64 位块，8 字节密钥（忽略奇偶校验位）。不做填充。
 * 置换按位实现，表与 FIPS 46-3 一致（1 起的位序号，最高位在前）。
 */

static const uint8_t DES_IP[64] = {
    58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
    62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
    57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
    61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7,
};
static const uint8_t DES_FP[64] = {
    40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
    38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
    36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
    34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25,
};
static const uint8_t DES_E[48] = {
    32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, 8, 9, 10, 11,
    12, 13, 12, 13, 14, 15, 16, 17, 16, 17, 18, 19, 20, 21, 20, 21,
    22, 23, 24, 25, 24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1,
};
static const uint8_t DES_P[32] = {
    16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
    2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25,
};
static const uint8_t DES_PC1[56] = {
    57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18,
    10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
    63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
    14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4,
};
static const uint8_t DES_PC2[48] = {
    14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10,
    23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
    41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48,
    44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32,
};
static const uint8_t DES_SHIFTS[16] = { 1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1 };
static const uint8_t DES_SBOX[8][64] = {
    { 14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
      0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
      4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
      15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13 },
    { 15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
      3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
      0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
      13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9 },
    { 10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
      13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
      13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
      1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12 },
    { 7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
      13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
      10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
      3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14 },
    { 2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
      14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
      4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
      11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3 },
    { 12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
      10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
      9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
      4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13 },
    { 4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
      13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
      1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
      6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12 },
    { 13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
      1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
      7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
      2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11 },
};

static void des_bytes_to_bits(const uint8_t *src, uint8_t *bits, int32_t nbytes) {
    for (int32_t i = 0; i < nbytes; i++)
        for (int32_t b = 0; b < 8; b++) bits[i * 8 + b] = (uint8_t)((src[i] >> (7 - b)) & 1);
}

static void des_bits_to_bytes(const uint8_t *bits, uint8_t *dst, int32_t nbytes) {
    for (int32_t i = 0; i < nbytes; i++) {
        uint8_t v = 0;
        for (int32_t b = 0; b < 8; b++) v = (uint8_t)((v << 1) | bits[i * 8 + b]);
        dst[i] = v;
    }
}

static void des_permute(const uint8_t *src, const uint8_t *map, int32_t n, uint8_t *out) {
    for (int32_t i = 0; i < n; i++) out[i] = src[map[i] - 1];
}

static void des_schedule(const uint8_t *key, uint8_t ks[16][48]) {
    uint8_t kb[64], kp[56], cd[56];
    des_bytes_to_bits(key, kb, 8);
    des_permute(kb, DES_PC1, 56, kp);
    for (int32_t round = 0; round < 16; round++) {
        for (int32_t s = 0; s < DES_SHIFTS[round]; s++) {
            uint8_t c0 = kp[0], d0 = kp[28];
            for (int32_t i = 0; i < 27; i++) {
                kp[i] = kp[i + 1];
                kp[28 + i] = kp[29 + i];
            }
            kp[27] = c0;
            kp[55] = d0;
        }
        mc_copy(cd, kp, 56);
        des_permute(cd, DES_PC2, 48, ks[round]);
    }
}

static void des_crypt_block(const uint8_t ks[16][48], int32_t decrypt, const uint8_t *in, uint8_t *out) {
    uint8_t bb[64], ip[64], l[32], r[32], er[48], f[32], fp_in[64], ob[64];
    des_bytes_to_bits(in, bb, 8);
    des_permute(bb, DES_IP, 64, ip);
    mc_copy(l, ip, 32);
    mc_copy(r, ip + 32, 32);
    for (int32_t round = 0; round < 16; round++) {
        const uint8_t *k = ks[decrypt ? 15 - round : round];
        des_permute(r, DES_E, 48, er);
        uint8_t sb[32];
        for (int32_t box = 0; box < 8; box++) {
            int32_t base = box * 6;
            int32_t x[6];
            for (int32_t i = 0; i < 6; i++) x[i] = er[base + i] ^ k[base + i];
            int32_t row = x[0] * 2 + x[5];
            int32_t col = x[1] * 8 + x[2] * 4 + x[3] * 2 + x[4];
            uint8_t v = DES_SBOX[box][row * 16 + col];
            for (int32_t i = 0; i < 4; i++) sb[box * 4 + i] = (uint8_t)((v >> (3 - i)) & 1);
        }
        des_permute(sb, DES_P, 32, f);
        for (int32_t i = 0; i < 32; i++) {
            uint8_t nr = (uint8_t)(l[i] ^ f[i]);
            l[i] = r[i];
            r[i] = nr;
        }
    }
    mc_copy(fp_in, r, 32);
    mc_copy(fp_in + 32, l, 32);
    des_permute(fp_in, DES_FP, 64, ob);
    des_bits_to_bytes(ob, out, 8);
}

/* mode 同 aes_mode。 */
static int32_t des_mode(int32_t mode, const uint8_t *key, const uint8_t *iv, const uint8_t *in,
                        int32_t len, uint8_t *out) {
    if (len < 0 || len % 8 != 0) return -1;
    uint8_t ks[16][48], prev[8], block[8], tmp[8];
    des_schedule(key, ks);
    if (mode >= 2) mc_copy(prev, iv, 8);
    for (int32_t off = 0; off < len; off += 8) {
        mc_copy(block, in + off, 8);
        if (mode == 0) {
            des_crypt_block(ks, 0, block, out + off);
        } else if (mode == 1) {
            des_crypt_block(ks, 1, block, out + off);
        } else if (mode == 2) {
            mc_xor(tmp, block, prev, 8);
            des_crypt_block(ks, 0, tmp, out + off);
            mc_copy(prev, out + off, 8);
        } else {
            des_crypt_block(ks, 1, block, tmp);
            mc_xor(out + off, tmp, prev, 8);
            mc_copy(prev, block, 8);
        }
    }
    return 0;
}
