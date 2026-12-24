/* SM3 杂凑（GB/T 32905-2016），输出 32 字节。 */

static uint32_t sm3_p0(uint32_t x) { return x ^ mc_rotl32(x, 9) ^ mc_rotl32(x, 17); }
static uint32_t sm3_p1(uint32_t x) { return x ^ mc_rotl32(x, 15) ^ mc_rotl32(x, 23); }

static void sm3_compress(uint32_t iv[8], const uint8_t *block) {
    uint32_t w[68], w1[64];
    for (int32_t i = 0; i < 16; i++) w[i] = mc_load_be32(block + i * 4);
    for (int32_t j = 16; j < 68; j++)
        w[j] = sm3_p1(w[j - 16] ^ w[j - 9] ^ mc_rotl32(w[j - 3], 15)) ^ mc_rotl32(w[j - 13], 7) ^ w[j - 6];
    for (int32_t j = 0; j < 64; j++) w1[j] = w[j] ^ w[j + 4];
    uint32_t a = iv[0], b = iv[1], c = iv[2], d = iv[3], e = iv[4], f = iv[5], g = iv[6], h = iv[7];
    for (int32_t j = 0; j < 64; j++) {
        uint32_t tj = j <= 15 ? 0x79cc4519u : 0x7a879d8au;
        uint32_t tj_rot = (j % 32) == 0 ? tj : mc_rotl32(tj, j % 32);
        uint32_t ss1 = mc_rotl32(mc_rotl32(a, 12) + e + tj_rot, 7);
        uint32_t ss2 = ss1 ^ mc_rotl32(a, 12);
        uint32_t ff = j <= 15 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c));
        uint32_t gg = j <= 15 ? (e ^ f ^ g) : ((e & f) | (~e & g));
        uint32_t tt1 = ff + d + ss2 + w1[j];
        uint32_t tt2 = gg + h + ss1 + w[j];
        d = c;
        c = mc_rotl32(b, 9);
        b = a;
        a = tt1;
        h = g;
        g = mc_rotl32(f, 19);
        f = e;
        e = sm3_p0(tt2);
    }
    iv[0] ^= a; iv[1] ^= b; iv[2] ^= c; iv[3] ^= d;
    iv[4] ^= e; iv[5] ^= f; iv[6] ^= g; iv[7] ^= h;
}

static void sm3_hash(const uint8_t *msg, int32_t len, uint8_t *out) {
    uint32_t iv[8] = {
        0x7380166fu, 0x4914b2b9u, 0x172442d7u, 0xda8a0600u,
        0xa96f30bcu, 0x163138aau, 0xe38dee4du, 0xb0fb0e4eu,
    };
    int32_t off = 0;
    while (len - off >= 64) {
        sm3_compress(iv, msg + off);
        off += 64;
    }
    uint8_t tail[128];
    int32_t rest = len - off;
    mc_zero(tail, 128);
    if (rest > 0) mc_copy(tail, msg + off, rest);
    tail[rest] = 0x80;
    int32_t total = rest + 1 <= 56 ? 64 : 128;
    uint64_t bits = (uint64_t)len * 8;
    for (int32_t i = 0; i < 8; i++) tail[total - 1 - i] = (uint8_t)(bits >> (8 * i));
    sm3_compress(iv, tail);
    if (total == 128) sm3_compress(iv, tail + 64);
    for (int32_t i = 0; i < 8; i++) mc_store_be32(out + i * 4, iv[i]);
}
