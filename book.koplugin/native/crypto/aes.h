/* AES-128/192/256：ECB / CBC / CTR（GCM 计数器，只递增末 32 位）/ GHASH / GCM 加解密。
 * 与 book.koplugin/crypto/aes.lua、gcm.lua 的字节语义一致：不做填充，长度由调用方保证对齐。
 * 状态按列存放 s[4*c + r]，与 FIPS-197 一致。
 */

static const uint8_t AES_SBOX[256] = {
    0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
    0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
    0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
    0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
    0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
    0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
    0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
    0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
    0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
    0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
    0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
    0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
    0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
    0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
    0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
    0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
};

static const uint8_t AES_RCON[10] = { 0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1b,0x36 };

typedef struct {
    uint8_t rk[240]; /* (nr + 1) * 16，最多 15 轮 */
    uint8_t inv[256];
    int32_t nr;
} aes_ctx;

static uint8_t aes_xtime(uint8_t a) {
    return (uint8_t)((a << 1) ^ ((a & 0x80) ? 0x1b : 0));
}

static uint8_t aes_mul(uint8_t a, uint8_t b) {
    uint8_t r = 0;
    for (int32_t i = 0; i < 8; i++) {
        if (b & 1) r = (uint8_t)(r ^ a);
        a = aes_xtime(a);
        b = (uint8_t)(b >> 1);
    }
    return r;
}

/* 返回轮数；密钥长度非法返回 0。 */
static int32_t aes_init(aes_ctx *c, const uint8_t *key, int32_t klen) {
    int32_t nk;
    if (klen == 16) nk = 4;
    else if (klen == 24) nk = 6;
    else if (klen == 32) nk = 8;
    else return 0;
    c->nr = nk + 6;
    for (int32_t i = 0; i < 256; i++) c->inv[AES_SBOX[i]] = (uint8_t)i;
    mc_copy(c->rk, key, klen);
    int32_t nwords = 4 * (c->nr + 1);
    int32_t rcon = 0, sub = 0; /* sub = i % nk，nk 不是 2 的幂，避免 __aeabi_uidivmod */
    for (int32_t i = nk; i < nwords; i++) {
        uint8_t t0 = c->rk[(i - 1) * 4], t1 = c->rk[(i - 1) * 4 + 1];
        uint8_t t2 = c->rk[(i - 1) * 4 + 2], t3 = c->rk[(i - 1) * 4 + 3];
        if (sub == 0) {
            uint8_t a = (uint8_t)(AES_SBOX[t1] ^ AES_RCON[rcon++]);
            uint8_t b = AES_SBOX[t2], d = AES_SBOX[t3], e = AES_SBOX[t0];
            t0 = a; t1 = b; t2 = d; t3 = e;
        } else if (nk > 6 && sub == 4) {
            t0 = AES_SBOX[t0]; t1 = AES_SBOX[t1]; t2 = AES_SBOX[t2]; t3 = AES_SBOX[t3];
        }
        int32_t p = (i - nk) * 4;
        c->rk[i * 4] = (uint8_t)(c->rk[p] ^ t0);
        c->rk[i * 4 + 1] = (uint8_t)(c->rk[p + 1] ^ t1);
        c->rk[i * 4 + 2] = (uint8_t)(c->rk[p + 2] ^ t2);
        c->rk[i * 4 + 3] = (uint8_t)(c->rk[p + 3] ^ t3);
        if (++sub == nk) sub = 0;
    }
    return c->nr;
}

static void aes_add_round_key(uint8_t *s, const uint8_t *rk, int32_t round) {
    for (int32_t i = 0; i < 16; i++) s[i] = (uint8_t)(s[i] ^ rk[round * 16 + i]);
}

static void aes_encrypt_block(const aes_ctx *c, const uint8_t *in, uint8_t *out) {
    uint8_t s[16], t[16];
    mc_copy(s, in, 16);
    aes_add_round_key(s, c->rk, 0);
    for (int32_t round = 1; round <= c->nr; round++) {
        for (int32_t i = 0; i < 16; i++) s[i] = AES_SBOX[s[i]];
        /* ShiftRows：第 r 行左移 r */
        for (int32_t r = 0; r < 4; r++)
            for (int32_t col = 0; col < 4; col++)
                t[4 * col + r] = s[4 * ((col + r) & 3) + r];
        mc_copy(s, t, 16);
        if (round != c->nr) {
            for (int32_t col = 0; col < 4; col++) {
                uint8_t *p = s + 4 * col;
                uint8_t a = p[0], b = p[1], d = p[2], e = p[3];
                p[0] = (uint8_t)(aes_mul(a, 2) ^ aes_mul(b, 3) ^ d ^ e);
                p[1] = (uint8_t)(a ^ aes_mul(b, 2) ^ aes_mul(d, 3) ^ e);
                p[2] = (uint8_t)(a ^ b ^ aes_mul(d, 2) ^ aes_mul(e, 3));
                p[3] = (uint8_t)(aes_mul(a, 3) ^ b ^ d ^ aes_mul(e, 2));
            }
        }
        aes_add_round_key(s, c->rk, round);
    }
    mc_copy(out, s, 16);
}

static void aes_decrypt_block(const aes_ctx *c, const uint8_t *in, uint8_t *out) {
    uint8_t s[16], t[16];
    mc_copy(s, in, 16);
    aes_add_round_key(s, c->rk, c->nr);
    for (int32_t round = c->nr - 1; round >= 0; round--) {
        /* InvShiftRows：第 r 行右移 r */
        for (int32_t r = 0; r < 4; r++)
            for (int32_t col = 0; col < 4; col++)
                t[4 * col + r] = s[4 * ((col - r) & 3) + r];
        for (int32_t i = 0; i < 16; i++) s[i] = c->inv[t[i]];
        aes_add_round_key(s, c->rk, round);
        if (round != 0) {
            for (int32_t col = 0; col < 4; col++) {
                uint8_t *p = s + 4 * col;
                uint8_t a = p[0], b = p[1], d = p[2], e = p[3];
                p[0] = (uint8_t)(aes_mul(a, 0x0e) ^ aes_mul(b, 0x0b) ^ aes_mul(d, 0x0d) ^ aes_mul(e, 0x09));
                p[1] = (uint8_t)(aes_mul(a, 0x09) ^ aes_mul(b, 0x0e) ^ aes_mul(d, 0x0b) ^ aes_mul(e, 0x0d));
                p[2] = (uint8_t)(aes_mul(a, 0x0d) ^ aes_mul(b, 0x09) ^ aes_mul(d, 0x0e) ^ aes_mul(e, 0x0b));
                p[3] = (uint8_t)(aes_mul(a, 0x0b) ^ aes_mul(b, 0x0d) ^ aes_mul(d, 0x09) ^ aes_mul(e, 0x0e));
            }
        }
    }
    mc_copy(out, s, 16);
}

/* mode: 0 ECB 加密，1 ECB 解密，2 CBC 加密，3 CBC 解密。len 须为 16 的倍数。 */
static int32_t aes_mode(int32_t mode, const uint8_t *key, int32_t klen, const uint8_t *iv,
                        const uint8_t *in, int32_t len, uint8_t *out) {
    aes_ctx c;
    if (len < 0 || len % 16 != 0) return -1;
    if (!aes_init(&c, key, klen)) return -2;
    uint8_t prev[16], block[16], tmp[16];
    if (mode >= 2) mc_copy(prev, iv, 16);
    for (int32_t off = 0; off < len; off += 16) {
        mc_copy(block, in + off, 16);
        if (mode == 0) {
            aes_encrypt_block(&c, block, out + off);
        } else if (mode == 1) {
            aes_decrypt_block(&c, block, out + off);
        } else if (mode == 2) {
            mc_xor(tmp, block, prev, 16);
            aes_encrypt_block(&c, tmp, out + off);
            mc_copy(prev, out + off, 16);
        } else {
            aes_decrypt_block(&c, block, tmp);
            mc_xor(out + off, tmp, prev, 16);
            mc_copy(prev, block, 16);
        }
    }
    return 0;
}

/* GCM 计数器：末 32 位加一（mod 2^32）。 */
static void gcm_inc32(uint8_t *ctr) {
    for (int32_t i = 15; i >= 12; i--) {
        ctr[i] = (uint8_t)(ctr[i] + 1);
        if (ctr[i] != 0) break;
    }
}

/* 4-bit Shoup 预计算表 GHASH（GF(2^128)）：每个 16 字节块仅 32 次查表与 64 位移位。 */
typedef struct {
    uint64_t hh[16];
    uint64_t hl[16];
} ghash_ctx;

static const uint16_t GHASH_LAST4[16] = {
    0x0000, 0x1c20, 0x3840, 0x2460, 0x7080, 0x6ca0, 0x48c0, 0x54e0,
    0xe100, 0xfd20, 0xd940, 0xc560, 0x9180, 0x8da0, 0xa9c0, 0xb5e0,
};

static uint64_t mc_load_be64(const uint8_t *p) {
    return ((uint64_t)mc_load_be32(p) << 32) | (uint64_t)mc_load_be32(p + 4);
}

static void mc_store_be64(uint8_t *p, uint64_t x) {
    mc_store_be32(p, (uint32_t)(x >> 32));
    mc_store_be32(p + 4, (uint32_t)x);
}

static void ghash_init(ghash_ctx *g, const uint8_t *h) {
    uint64_t vh = mc_load_be64(h);
    uint64_t vl = mc_load_be64(h + 8);
    g->hh[0] = 0;
    g->hl[0] = 0;
    g->hh[8] = vh;
    g->hl[8] = vl;
    for (int32_t i = 4; i > 0; i >>= 1) {
        uint64_t lsb = vl & 1;
        vl = (vl >> 1) | (vh << 63);
        vh = (vh >> 1) ^ (lsb ? 0xe100000000000000ULL : 0ULL);
        g->hh[i] = vh;
        g->hl[i] = vl;
    }
    for (int32_t i = 2; i < 16; i <<= 1) {
        for (int32_t j = 1; j < i; j++) {
            g->hh[i + j] = g->hh[i] ^ g->hh[j];
            g->hl[i + j] = g->hl[i] ^ g->hl[j];
        }
    }
}

static void ghash_mul_block(const ghash_ctx *g, uint8_t *y) {
    uint32_t lo = y[15] & 0x0f;
    uint64_t zh = g->hh[lo];
    uint64_t zl = g->hl[lo];
    uint32_t hi = (uint32_t)(y[15] >> 4);
    uint32_t rem = (uint32_t)(zl & 0x0f);
    zl = (zl >> 4) | (zh << 60);
    zh = (zh >> 4) ^ ((uint64_t)GHASH_LAST4[rem] << 48) ^ g->hh[hi];
    zl ^= g->hl[hi];
    for (int32_t i = 14; i >= 0; i--) {
        lo = y[i] & 0x0f;
        rem = (uint32_t)(zl & 0x0f);
        zl = (zl >> 4) | (zh << 60);
        zh = (zh >> 4) ^ ((uint64_t)GHASH_LAST4[rem] << 48) ^ g->hh[lo];
        zl ^= g->hl[lo];
        hi = (uint32_t)(y[i] >> 4);
        rem = (uint32_t)(zl & 0x0f);
        zl = (zl >> 4) | (zh << 60);
        zh = (zh >> 4) ^ ((uint64_t)GHASH_LAST4[rem] << 48) ^ g->hh[hi];
        zl ^= g->hl[hi];
    }
    mc_store_be64(y, zh);
    mc_store_be64(y + 8, zl);
}

/* GHASH 吸收一段数据，末块补零。y 为 16 字节。 */
static void ghash_absorb(uint8_t *y, const ghash_ctx *g, const uint8_t *data, int32_t len) {
    int32_t off = 0;
    for (; off + 16 <= len; off += 16) {
        for (int32_t i = 0; i < 16; i++) y[i] = (uint8_t)(y[i] ^ data[off + i]);
        ghash_mul_block(g, y);
    }
    if (off < len) {
        int32_t rem = len - off;
        for (int32_t i = 0; i < rem; i++) y[i] = (uint8_t)(y[i] ^ data[off + i]);
        ghash_mul_block(g, y);
    }
}

/* 计算 H 表与 J0。iv 长 12 时 J0 = iv || 0^31 || 1，否则按规范 GHASH(iv)。 */
static void gcm_init_j0(const aes_ctx *c, ghash_ctx *g, const uint8_t *iv, int32_t ivlen, uint8_t *j0) {
    uint8_t h[16], zero[16], lb[16];
    mc_zero(zero, 16);
    aes_encrypt_block(c, zero, h);
    ghash_init(g, h);
    if (ivlen == 12) {
        mc_copy(j0, iv, 12);
        j0[12] = 0; j0[13] = 0; j0[14] = 0; j0[15] = 1;
    } else {
        mc_zero(j0, 16);
        ghash_absorb(j0, g, iv, ivlen);
        mc_zero(lb, 16);
        mc_store_be64(lb + 8, (uint64_t)ivlen * 8);
        ghash_absorb(j0, g, lb, 16);
    }
}

/* 计算未加掩码的 GHASH 标签 S = GHASH(H, AAD, data)。 */
static void gcm_ghash_tag(const ghash_ctx *g, const uint8_t *aad, int32_t aadlen,
                          const uint8_t *data, int32_t len, uint8_t *s) {
    uint8_t lb[16];
    mc_zero(s, 16);
    ghash_absorb(s, g, aad, aadlen);
    ghash_absorb(s, g, data, len);
    mc_store_be64(lb, (uint64_t)aadlen * 8);
    mc_store_be64(lb + 8, (uint64_t)len * 8);
    ghash_absorb(s, g, lb, 16);
}

/* CTR：从计数块 ctr 的下一个值开始异或（GCM 数据从 inc32(J0) 起）。ctr 会被改写。 */
static void gcm_ctr(const aes_ctx *c, uint8_t *ctr, const uint8_t *in, int32_t len, uint8_t *out) {
    uint8_t ks[16];
    for (int32_t off = 0; off < len; off += 16) {
        gcm_inc32(ctr);
        aes_encrypt_block(c, ctr, ks);
        int32_t n = len - off < 16 ? len - off : 16;
        for (int32_t i = 0; i < n; i++) out[off + i] = (uint8_t)(in[off + i] ^ ks[i]);
    }
}
