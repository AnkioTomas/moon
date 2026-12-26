/* freestanding 公共小工具：不依赖 libc / libm，调用方提供全部缓冲区。
 * 拷贝 / 清零使用 volatile 指针，禁止编译器把循环替换成 memcpy / memset。
 * 本目录所有头文件只被 codec.c 包含一次。
 */

typedef signed char int8_t;
typedef unsigned char uint8_t;
typedef short int16_t;
typedef unsigned short uint16_t;
typedef int int32_t;
typedef unsigned int uint32_t;
typedef long long int64_t;
typedef unsigned long long uint64_t;

static void mc_copy(uint8_t *dst, const uint8_t *src, int32_t n) {
    volatile uint8_t *d = dst;
    for (int32_t i = 0; i < n; i++) d[i] = src[i];
}

static void mc_zero(uint8_t *dst, int32_t n) {
    volatile uint8_t *d = dst;
    for (int32_t i = 0; i < n; i++) d[i] = 0;
}

static uint16_t mc_load_be16(const uint8_t *p) {
    return (uint16_t)(((uint32_t)p[0] << 8) | (uint32_t)p[1]);
}

static void mc_store_be16(uint8_t *p, uint16_t x) {
    p[0] = (uint8_t)(x >> 8);
    p[1] = (uint8_t)x;
}

static uint32_t mc_load_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint32_t mc_load_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

/* ARMv7 基线没有整数除法指令（Cortex-A8/A9 的老 Kindle / Kobo），编译器会改调 __aeabi_*。
 * 这些符号本在 libgcc，freestanding 链接里没有，得自带；双精度商截断对 32 位整数是精确的。
 * Android 由 NDK 的 compiler-rt 静态提供。
 */
#if defined(__arm__) && !defined(__ANDROID__) && !defined(__ARM_FEATURE_IDIV)
#define MC_AEABI __attribute__((visibility("hidden"), used))

MC_AEABI uint32_t __aeabi_uidiv(uint32_t a, uint32_t b) {
    return (uint32_t)((double)a / (double)b);
}

MC_AEABI int32_t __aeabi_idiv(int32_t a, int32_t b) {
    return (int32_t)((double)a / (double)b);
}

/* AAPCS：商在 r0、余数在 r1，即小端 uint64_t 的低 / 高 32 位。 */
MC_AEABI uint64_t __aeabi_uidivmod(uint32_t a, uint32_t b) {
    uint32_t q = (uint32_t)((double)a / (double)b);
    return (uint64_t)q | ((uint64_t)(a - q * b) << 32);
}

MC_AEABI uint64_t __aeabi_idivmod(int32_t a, int32_t b) {
    int32_t q = (int32_t)((double)a / (double)b);
    return (uint64_t)(uint32_t)q | ((uint64_t)(uint32_t)(a - q * b) << 32);
}
#endif
