/* Freestanding RSA 公钥 PKCS#1 v1.5 加密（最大支持 4096 位模数）。
 * 使用 32 位 limb + Montgomery CIOS 模乘，无 64 位除法、无堆分配、无 libc 依赖。
 * 随机数由调用方传入非零 pad 字节，保证 C 层纯确定性。
 */

#define RSA_MAX_BYTES 512
#define RSA_MAX_LIMBS 128

static void rsa_zero_limbs(uint32_t *a, int32_t k) {
    volatile uint32_t *p = a;
    for (int32_t i = 0; i < k; i++) p[i] = 0;
}

static void rsa_copy_limbs(uint32_t *dst, const uint32_t *src, int32_t k) {
    volatile uint32_t *d = dst;
    for (int32_t i = 0; i < k; i++) d[i] = src[i];
}

static int32_t rsa_cmp(const uint32_t *a, const uint32_t *b, int32_t k) {
    for (int32_t i = k - 1; i >= 0; i--) {
        if (a[i] != b[i]) return a[i] > b[i] ? 1 : -1;
    }
    return 0;
}

static uint32_t rsa_sub(uint32_t *a, const uint32_t *b, int32_t k) {
    uint64_t borrow = 0;
    for (int32_t i = 0; i < k; i++) {
        uint64_t diff = (uint64_t)a[i] - (uint64_t)b[i] - borrow;
        a[i] = (uint32_t)diff;
        borrow = (diff >> 63) & 1u;
    }
    return (uint32_t)borrow;
}

/* 大端字节串 → 小端 32-bit limbs（长度 k）。 */
static void rsa_from_be(uint32_t *limbs, int32_t k, const uint8_t *buf, int32_t len) {
    rsa_zero_limbs(limbs, k);
    for (int32_t i = 0; i < len; i++) {
        int32_t byte_pos = len - 1 - i;
        int32_t limb_idx = i >> 2;
        int32_t shift = (i & 3) << 3;
        if (limb_idx < k) limbs[limb_idx] |= ((uint32_t)buf[byte_pos]) << shift;
    }
}

/* 小端 32-bit limbs → 固定 outlen 字节大端输出。 */
static void rsa_to_be(uint8_t *out, int32_t outlen, const uint32_t *limbs, int32_t k) {
    for (int32_t i = 0; i < outlen; i++) {
        int32_t limb_idx = i >> 2;
        int32_t shift = (i & 3) << 3;
        uint32_t v = limb_idx < k ? (limbs[limb_idx] >> shift) : 0u;
        out[outlen - 1 - i] = (uint8_t)(v & 0xFFu);
    }
}

/* 计算 -n0^{-1} mod 2^32（n0 必须为奇数）。 */
static uint32_t rsa_n0_inv(uint32_t n0) {
    uint32_t inv = 1u;
    for (int32_t i = 0; i < 5; i++) {
        inv = inv * (uint32_t)(2u - n0 * inv);
    }
    return (uint32_t)(0u - inv);
}

/* Montgomery 乘：out = a * b * R^{-1} mod n（CIOS，支持 out 与 a/b 重叠）。 */
static void rsa_mont_mul(uint32_t *out, const uint32_t *a, const uint32_t *b,
                         const uint32_t *n, uint32_t n0_inv, int32_t k) {
    uint32_t t[RSA_MAX_LIMBS + 2];
    rsa_zero_limbs(t, k + 2);
    for (int32_t i = 0; i < k; i++) {
        uint64_t carry = 0;
        uint64_t ai = a[i];
        for (int32_t j = 0; j < k; j++) {
            uint64_t prod = (uint64_t)t[j] + ai * (uint64_t)b[j] + carry;
            t[j] = (uint32_t)prod;
            carry = prod >> 32;
        }
        uint64_t sum = (uint64_t)t[k] + carry;
        t[k] = (uint32_t)sum;
        t[k + 1] = (uint32_t)(sum >> 32);

        uint32_t m = t[0] * n0_inv;
        carry = ((uint64_t)t[0] + (uint64_t)m * (uint64_t)n[0]) >> 32;
        for (int32_t j = 1; j < k; j++) {
            uint64_t prod = (uint64_t)t[j] + (uint64_t)m * (uint64_t)n[j] + carry;
            t[j - 1] = (uint32_t)prod;
            carry = prod >> 32;
        }
        sum = (uint64_t)t[k] + carry;
        t[k - 1] = (uint32_t)sum;
        t[k] = t[k + 1] + (uint32_t)(sum >> 32);
        t[k + 1] = 0;
    }
    if (t[k] != 0 || rsa_cmp(t, n, k) >= 0) {
        rsa_sub(t, n, k);
    }
    rsa_copy_limbs(out, t, k);
}

/* 计算 R^2 mod n（R = 2^(32*k)），只用加倍与条件减法，零除法。 */
static void rsa_r2_mod_n(uint32_t *r2, const uint32_t *n, int32_t k) {
    rsa_zero_limbs(r2, k);
    r2[0] = 1u;
    int32_t total_bits = k * 64;
    for (int32_t b = 0; b < total_bits; b++) {
        uint32_t carry = 0;
        for (int32_t i = 0; i < k; i++) {
            uint32_t next = r2[i] >> 31;
            r2[i] = (r2[i] << 1) | carry;
            carry = next;
        }
        if (carry || rsa_cmp(r2, n, k) >= 0) {
            rsa_sub(r2, n, k);
        }
    }
}

/* PKCS#1 v1.5 公钥加密：
 *   n/nlen: 大端模数（去掉前导 0 后至少 11 字节、至多 512 字节，须为奇数）
 *   e/elen: 大端公钥指数（非零）
 *   msg/mlen: 明文（0 <= mlen <= nlen - 11）
 *   pad/padlen: 调用方提供的非零随机填充字节，长度至少 nlen - 3 - mlen
 *   out: 密文缓冲区，长度至少 nlen 字节
 * 返回 0 成功，-1 参数/填充非法，-2 密钥非法。
 */
static int32_t mc_rsa_pkcs1_encrypt(const uint8_t *n_be, int32_t nlen,
                                    const uint8_t *e_be, int32_t elen,
                                    const uint8_t *msg, int32_t mlen,
                                    const uint8_t *pad, int32_t padlen,
                                    uint8_t *out) {
    if (!n_be || !e_be || !out || (mlen > 0 && !msg) || !pad) return -1;
    while (nlen > 0 && n_be[0] == 0) { n_be++; nlen--; }
    while (elen > 0 && e_be[0] == 0) { e_be++; elen--; }
    if (nlen < 11 || nlen > RSA_MAX_BYTES || elen <= 0 || elen > RSA_MAX_BYTES) return -2;
    if ((n_be[nlen - 1] & 1u) == 0) return -2;
    int32_t ps_len = nlen - 3 - mlen;
    if (mlen < 0 || ps_len < 8 || padlen < ps_len) return -1;

    uint8_t em[RSA_MAX_BYTES];
    em[0] = 0x00;
    em[1] = 0x02;
    for (int32_t i = 0; i < ps_len; i++) {
        if (pad[i] == 0) return -1;
        em[2 + i] = pad[i];
    }
    em[2 + ps_len] = 0x00;
    if (mlen > 0) mc_copy(em + 3 + ps_len, msg, mlen);

    int32_t k = (nlen + 3) >> 2;
    uint32_t n[RSA_MAX_LIMBS], base[RSA_MAX_LIMBS], acc[RSA_MAX_LIMBS], r2[RSA_MAX_LIMBS], one[RSA_MAX_LIMBS];
    rsa_from_be(n, k, n_be, nlen);
    rsa_from_be(base, k, em, nlen);
    uint32_t n0_inv = rsa_n0_inv(n[0]);
    rsa_r2_mod_n(r2, n, k);

    /* base = em * R mod n; acc = 1 * R mod n */
    rsa_zero_limbs(one, k);
    one[0] = 1u;
    rsa_mont_mul(base, base, r2, n, n0_inv, k);
    rsa_mont_mul(acc, one, r2, n, n0_inv, k);

    /* 从 e 最高有效位开始二进制平方-乘 */
    int32_t started = 0;
    for (int32_t i = 0; i < elen; i++) {
        uint8_t byte = e_be[i];
        for (int32_t bit = 7; bit >= 0; bit--) {
            if (started) rsa_mont_mul(acc, acc, acc, n, n0_inv, k);
            if ((byte >> bit) & 1u) {
                if (!started) {
                    rsa_copy_limbs(acc, base, k);
                    started = 1;
                } else {
                    rsa_mont_mul(acc, acc, base, n, n0_inv, k);
                }
            }
        }
    }
    /* 转回常规表示：acc = acc * 1 * R^{-1} mod n */
    rsa_mont_mul(acc, acc, one, n, n0_inv, k);
    rsa_to_be(out, nlen, acc, k);

    mc_zero(em, nlen);
    return 0;
}

/* 原始模幂 out = base^exp mod n（大端；out 固定 nlen 字节，左补 0）。
 * 供 RSA 公钥解密（块类型 1）、私钥解密 / 签名（块类型 1）在 Lua 层做填充处理。
 * 返回 0 成功；-1 参数非法；-2 模数非法（偶数 / 长度越界）；-3 base >= n。
 */
static int32_t mc_rsa_modexp(const uint8_t *base_be, int32_t blen,
                             const uint8_t *e_be, int32_t elen,
                             const uint8_t *n_be, int32_t nlen,
                             uint8_t *out) {
    if (!base_be || !e_be || !n_be || !out) return -1;
    while (nlen > 0 && n_be[0] == 0) { n_be++; nlen--; }
    while (elen > 0 && e_be[0] == 0) { e_be++; elen--; }
    if (nlen < 11 || nlen > RSA_MAX_BYTES || elen <= 0 || elen > RSA_MAX_BYTES) return -2;
    if (blen < 0 || blen > RSA_MAX_BYTES) return -1;
    if ((n_be[nlen - 1] & 1u) == 0) return -2;
    while (blen > 0 && base_be[0] == 0) { base_be++; blen--; }
    if (blen > nlen) return -3;

    int32_t k = (nlen + 3) >> 2;
    uint32_t n[RSA_MAX_LIMBS], base[RSA_MAX_LIMBS], acc[RSA_MAX_LIMBS], r2[RSA_MAX_LIMBS], one[RSA_MAX_LIMBS];
    rsa_from_be(n, k, n_be, nlen);
    rsa_from_be(base, k, base_be, blen);
    if (rsa_cmp(base, n, k) >= 0) return -3;
    uint32_t n0_inv = rsa_n0_inv(n[0]);
    rsa_r2_mod_n(r2, n, k);
    rsa_zero_limbs(one, k);
    one[0] = 1u;
    rsa_mont_mul(base, base, r2, n, n0_inv, k);
    rsa_mont_mul(acc, one, r2, n, n0_inv, k);

    int32_t started = 0;
    for (int32_t i = 0; i < elen; i++) {
        uint8_t byte = e_be[i];
        for (int32_t bit = 7; bit >= 0; bit--) {
            if (started) rsa_mont_mul(acc, acc, acc, n, n0_inv, k);
            if ((byte >> bit) & 1u) {
                if (!started) {
                    rsa_copy_limbs(acc, base, k);
                    started = 1;
                } else {
                    rsa_mont_mul(acc, acc, base, n, n0_inv, k);
                }
            }
        }
    }
    /* exp == 0：结果为 1 */
    if (!started) rsa_copy_limbs(acc, one, k);
    else rsa_mont_mul(acc, acc, one, n, n0_inv, k);
    rsa_to_be(out, nlen, acc, k);
    rsa_zero_limbs(acc, k);
    rsa_zero_limbs(base, k);
    return 0;
}
