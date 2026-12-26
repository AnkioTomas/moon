/* 月读公共密码原语原生库（libmoon_crypto_<tag>_v1）。
 *
 * 导出 moon_crypto_* C ABI，供 book.koplugin/crypto/ 下各 .lua 经 native/load.lua 调用；
 * 加载失败或自检不过时 Lua 层回退纯 Lua 实现，语义以 Lua 实现为准。
 * 算法分文件：common.h（freestanding 工具）、aes.h、des.h、sm3.h、sm4.h、hash.h。
 *
 * 约定：
 *   - 不分配内存，输出缓冲区由调用方提供，长度不小于输入长度（摘要为固定长度）。
 *   - 分组模式不做填充，长度须为分组整数倍；填充 / 去填充仍由 Lua 层负责。
 *   - 返回 0 成功；负数参数非法（-1 长度，-2 密钥长度）；GCM 解密标签不符返回 -3。
 *   - 长度参数均为字节数，非负。
 * 不依赖 libc / libm，编译加 -fno-builtin，产物应无未定义外部符号。
 */

#include "common.h"
#include "aes.h"
#include "des.h"
#include "sm3.h"
#include "sm4.h"
#include "hash.h"
#include "base64.h"
#include "rsa.h"

/* ---- AES ---- */

int32_t moon_crypto_aes_ecb_encrypt(const uint8_t *key, int32_t klen, const uint8_t *in, int32_t len, uint8_t *out) {
    return aes_mode(0, key, klen, 0, in, len, out);
}

int32_t moon_crypto_aes_ecb_decrypt(const uint8_t *key, int32_t klen, const uint8_t *in, int32_t len, uint8_t *out) {
    return aes_mode(1, key, klen, 0, in, len, out);
}

int32_t moon_crypto_aes_cbc_encrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, const uint8_t *in,
                                   int32_t len, uint8_t *out) {
    return aes_mode(2, key, klen, iv, in, len, out);
}

int32_t moon_crypto_aes_cbc_decrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, const uint8_t *in,
                                   int32_t len, uint8_t *out) {
    return aes_mode(3, key, klen, iv, in, len, out);
}

/* GCM 计数器模式：ctr 为 16 字节初始计数块，从其下一个值（末 32 位加一）起生成密钥流。
 * crypto/gcm.lua 的 ctr 传 iv || 1，decrypt 内部从 2 起，语义一致。 */
int32_t moon_crypto_aes_ctr(const uint8_t *key, int32_t klen, const uint8_t *ctr, const uint8_t *in, int32_t len,
                           uint8_t *out) {
    aes_ctx c;
    uint8_t cb[16];
    if (len < 0) return -1;
    if (!aes_init(&c, key, klen)) return -2;
    mc_copy(cb, ctr, 16);
    gcm_ctr(&c, cb, in, len, out);
    return 0;
}

/* out 写密文 len 字节，tag 写 taglen（1..16）字节。ivlen > 0。 */
int32_t moon_crypto_aes_gcm_encrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, int32_t ivlen,
                                   const uint8_t *aad, int32_t aadlen, const uint8_t *in, int32_t len,
                                   uint8_t *out, uint8_t *tag, int32_t taglen) {
    aes_ctx c;
    ghash_ctx g;
    uint8_t j0[16], cb[16], s[16], mask[16];
    if (len < 0 || aadlen < 0 || ivlen <= 0 || taglen < 1 || taglen > 16) return -1;
    if (!aes_init(&c, key, klen)) return -2;
    gcm_init_j0(&c, &g, iv, ivlen, j0);
    mc_copy(cb, j0, 16);
    gcm_ctr(&c, cb, in, len, out);
    gcm_ghash_tag(&g, aad, aadlen, out, len, s);
    aes_encrypt_block(&c, j0, mask);
    for (int32_t i = 0; i < taglen; i++) tag[i] = (uint8_t)(s[i] ^ mask[i]);
    return 0;
}

/* ct 为密文（不含标签）。标签不符返回 -3，此时 out 内容不可用。 */
int32_t moon_crypto_aes_gcm_decrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, int32_t ivlen,
                                   const uint8_t *aad, int32_t aadlen, const uint8_t *ct, int32_t len,
                                   const uint8_t *tag, int32_t taglen, uint8_t *out) {
    aes_ctx c;
    ghash_ctx g;
    uint8_t j0[16], cb[16], s[16], mask[16], expect[16];
    if (len < 0 || aadlen < 0 || ivlen <= 0 || taglen < 1 || taglen > 16) return -1;
    if (!aes_init(&c, key, klen)) return -2;
    gcm_init_j0(&c, &g, iv, ivlen, j0);
    gcm_ghash_tag(&g, aad, aadlen, ct, len, s);
    aes_encrypt_block(&c, j0, mask);
    mc_xor(expect, s, mask, 16);
    if (mc_diff(expect, tag, taglen) != 0) return -3;
    mc_copy(cb, j0, 16);
    gcm_ctr(&c, cb, ct, len, out);
    return 0;
}

/* ---- DES ---- */

int32_t moon_crypto_des_ecb_encrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out) {
    return des_mode(0, key, 0, in, len, out);
}

int32_t moon_crypto_des_ecb_decrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out) {
    return des_mode(1, key, 0, in, len, out);
}

int32_t moon_crypto_des_cbc_encrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len,
                                   uint8_t *out) {
    return des_mode(2, key, iv, in, len, out);
}

int32_t moon_crypto_des_cbc_decrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len,
                                   uint8_t *out) {
    return des_mode(3, key, iv, in, len, out);
}

/* ---- SM4 ---- */

int32_t moon_crypto_sm4_ecb_encrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out) {
    return sm4_mode(0, key, 0, in, len, out);
}

int32_t moon_crypto_sm4_ecb_decrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out) {
    return sm4_mode(1, key, 0, in, len, out);
}

int32_t moon_crypto_sm4_cbc_encrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len,
                                   uint8_t *out) {
    return sm4_mode(2, key, iv, in, len, out);
}

int32_t moon_crypto_sm4_cbc_decrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len,
                                   uint8_t *out) {
    return sm4_mode(3, key, iv, in, len, out);
}

/* ---- 摘要 ---- */

void moon_crypto_sm3(const uint8_t *msg, int32_t len, uint8_t *out) { sm3_hash(msg, len < 0 ? 0 : len, out); }
void moon_crypto_md5(const uint8_t *msg, int32_t len, uint8_t *out) { mc_digest(md5_init, msg, len, out); }
/* 流式 MD5：只压缩整分组，state 与收尾填充由调用方管。 */
void moon_crypto_md5_blocks(uint32_t *state, const uint8_t *data, int32_t blocks) {
    for (int32_t i = 0; i < blocks; i++) md5_compress(state, data + i * 64);
}
void moon_crypto_sha1(const uint8_t *msg, int32_t len, uint8_t *out) { mc_digest(sha1_init, msg, len, out); }
void moon_crypto_sha256(const uint8_t *msg, int32_t len, uint8_t *out) { mc_digest(sha256_init, msg, len, out); }

void moon_crypto_hmac_sha256(const uint8_t *key, int32_t klen, const uint8_t *msg, int32_t len, uint8_t *out) {
    mc_hmac(sha256_init, 32, key, klen, msg, len, out);
}

int32_t moon_crypto_hkdf_sha256(const uint8_t *ikm, int32_t ikmlen, const uint8_t *salt, int32_t saltlen,
                               const uint8_t *info, int32_t infolen, uint8_t *out, int32_t length) {
    return hkdf_sha256(ikm, ikmlen, salt, saltlen, info, infolen, out, length);
}

void moon_crypto_hmac_md5(const uint8_t *key, int32_t klen, const uint8_t *msg, int32_t len, uint8_t *out) {
    mc_hmac(md5_init, 16, key, klen, msg, len, out);
}

void moon_crypto_hmac_sha1(const uint8_t *key, int32_t klen, const uint8_t *msg, int32_t len, uint8_t *out) {
    mc_hmac(sha1_init, 20, key, klen, msg, len, out);
}

uint32_t moon_crypto_crc32(uint32_t seed, const uint8_t *data, int32_t len) {
    return mc_crc32(seed, data, len);
}

/* ---- Base64 ---- */

int32_t moon_crypto_base64_encode(const uint8_t *in, int32_t len, uint8_t *out) {
    return mc_base64_encode(in, len, out);
}

int32_t moon_crypto_base64_decode(const uint8_t *in, int32_t len, uint8_t *out) {
    return mc_base64_decode(in, len, out);
}

/* ---- RSA 公钥 PKCS#1 v1.5 加密 ---- */

int32_t moon_crypto_rsa_pkcs1_encrypt(const uint8_t *n, int32_t nlen,
                                      const uint8_t *e, int32_t elen,
                                      const uint8_t *msg, int32_t mlen,
                                      const uint8_t *pad, int32_t padlen,
                                      uint8_t *out) {
    return mc_rsa_pkcs1_encrypt(n, nlen, e, elen, msg, mlen, pad, padlen, out);
}

/* ---- RSA 原始模幂（公钥解密 / 私钥运算） ---- */

int32_t moon_crypto_rsa_modexp(const uint8_t *base, int32_t blen,
                                 const uint8_t *e, int32_t elen,
                                 const uint8_t *n, int32_t nlen,
                                 uint8_t *out) {
    return mc_rsa_modexp(base, blen, e, elen, n, nlen, out);
}
