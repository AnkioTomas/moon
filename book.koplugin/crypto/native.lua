--[[--
crypto 原生库（native/crypto/）的 LuaJIT 封装。

各 crypto/*.lua 先按原有顺序做参数校验与 PKCS#7 填充，再把已对齐的原始数据交给这里；
原生库缺失、加载失败或标准测试向量自检不过时返回 nil，调用方继续走原来的纯 Lua 实现。
C 侧不做填充，返回负数表示参数非法，这里同样当作不可用、回退 Lua。

性能与内存约定：
- 模块级缓存已加载的 lib 与 C 函数指针，避免每次调用做 require / 字符串拼接 / FFI 符号查找。
- 固定长度输出（摘要 32B、GCM 标签 16B）与 <= 64 KiB 的加解密/编解码输出复用模块级 scratch 缓冲，
  零 ffi.new 分配；超过 64 KiB 走一次性分配，避免大包常驻内存。
  所有 C 调用均为同步、无 coroutine.yield，且返回前立即 ffi.string 拷贝，重入安全。

@module koplugin.book.crypto.native
--]]

local ffi = require("ffi")
local bxor = require("bit").bxor

local Native = {}

local CDEF = [[
    int32_t moon_crypto_aes_ecb_encrypt(const uint8_t *key, int32_t klen, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_aes_ecb_decrypt(const uint8_t *key, int32_t klen, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_aes_cbc_encrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_aes_cbc_decrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_aes_ctr(const uint8_t *key, int32_t klen, const uint8_t *ctr, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_aes_gcm_encrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, int32_t ivlen, const uint8_t *aad, int32_t aadlen, const uint8_t *in, int32_t len, uint8_t *out, uint8_t *tag, int32_t taglen);
    int32_t moon_crypto_aes_gcm_decrypt(const uint8_t *key, int32_t klen, const uint8_t *iv, int32_t ivlen, const uint8_t *aad, int32_t aadlen, const uint8_t *ct, int32_t len, const uint8_t *tag, int32_t taglen, uint8_t *out);
    int32_t moon_crypto_des_ecb_encrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_des_ecb_decrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_des_cbc_encrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_des_cbc_decrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_sm4_ecb_encrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_sm4_ecb_decrypt(const uint8_t *key, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_sm4_cbc_encrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_sm4_cbc_decrypt(const uint8_t *key, const uint8_t *iv, const uint8_t *in, int32_t len, uint8_t *out);
    void moon_crypto_sm3(const uint8_t *msg, int32_t len, uint8_t *out);
    void moon_crypto_md5(const uint8_t *msg, int32_t len, uint8_t *out);
    void moon_crypto_md5_blocks(uint32_t *state, const uint8_t *data, int32_t blocks);
    void moon_crypto_sha1(const uint8_t *msg, int32_t len, uint8_t *out);
    void moon_crypto_sha256(const uint8_t *msg, int32_t len, uint8_t *out);
    void moon_crypto_hmac_md5(const uint8_t *key, int32_t klen, const uint8_t *msg, int32_t len, uint8_t *out);
    void moon_crypto_hmac_sha1(const uint8_t *key, int32_t klen, const uint8_t *msg, int32_t len, uint8_t *out);
    void moon_crypto_hmac_sha256(const uint8_t *key, int32_t klen, const uint8_t *msg, int32_t len, uint8_t *out);
    int32_t moon_crypto_hkdf_sha256(const uint8_t *ikm, int32_t ikmlen, const uint8_t *salt, int32_t saltlen, const uint8_t *info, int32_t infolen, uint8_t *out, int32_t length);
    uint32_t moon_crypto_crc32(uint32_t seed, const uint8_t *data, int32_t len);
    int32_t moon_crypto_base64_encode(const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_base64_decode(const uint8_t *in, int32_t len, uint8_t *out);
    int32_t moon_crypto_rsa_pkcs1_encrypt(const uint8_t *n, int32_t nlen, const uint8_t *e, int32_t elen, const uint8_t *msg, int32_t mlen, const uint8_t *pad, int32_t padlen, uint8_t *out);
    int32_t moon_crypto_rsa_modexp(const uint8_t *base, int32_t blen, const uint8_t *e, int32_t elen, const uint8_t *n, int32_t nlen, uint8_t *out);
]]

local function fromHex(hex)
    return (hex:gsub("%x%x", function(hh) return string.char(tonumber(hh, 16)) end))
end

-- 复用缓冲：<= 64 KiB 零分配；大包按需一次性分配，不抬高常驻内存。
local SCRATCH_CAP = 65536
local SCRATCH = ffi.new("uint8_t[?]", SCRATCH_CAP)
local OUT32 = ffi.new("uint8_t[32]")
local TAG16 = ffi.new("uint8_t[16]")

local function outBuf(n)
    if n <= SCRATCH_CAP then return SCRATCH end
    return ffi.new("uint8_t[?]", n)
end

--- 启动自检：每类算法各对一组标准答案（FIPS-197 / SP 800-38A / GCM 规范 / NIST DES / GB SM3 / SM4 / RFC 1321 / 2202 / 3174 / 4231 / 4648 / 5869 / IEEE CRC32 / PKCS#1 v1.5）。
local function selfTest(lib)
    local out = ffi.new("uint8_t[64]")
    local tag = ffi.new("uint8_t[16]")
    local pt = fromHex("00112233445566778899aabbccddeeff")
    local k128 = fromHex("000102030405060708090a0b0c0d0e0f")
    local k256 = fromHex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    local iv = fromHex("000102030405060708090a0b0c0d0e0f")
    if lib.moon_crypto_aes_ecb_encrypt(k128, 16, pt, 16, out) ~= 0 then return false end
    if ffi.string(out, 16) ~= fromHex("69c4e0d86a7b0430d8cdb78070b4c55a") then return false end
    if lib.moon_crypto_aes_cbc_encrypt(k128, 16, iv, pt, 16, out) ~= 0 then return false end
    if ffi.string(out, 16) ~= fromHex("76d0627da1d290436e21a4af7fca94b7") then return false end
    if lib.moon_crypto_aes_ecb_decrypt(k256, 32, fromHex("8ea2b7ca516745bfeafc49904b496089"), 16, out) ~= 0 then return false end
    if ffi.string(out, 16) ~= pt then return false end

    -- GCM 规范 Test Case 4（AES-128，带 AAD）
    local gk = fromHex("feffe9928665731c6d6a8f9467308308")
    local giv = fromHex("cafebabefacedbaddecaf888")
    local gp = fromHex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
    local ga = fromHex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
    if lib.moon_crypto_aes_gcm_encrypt(gk, 16, giv, 12, ga, #ga, gp, #gp, out, tag, 16) ~= 0 then return false end
    if ffi.string(out, #gp) ~= fromHex("42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091") then return false end
    if ffi.string(tag, 16) ~= fromHex("5bc94fbc3221a5db94fae95ae7121a47") then return false end
    if lib.moon_crypto_aes_gcm_decrypt(gk, 16, giv, 12, ga, #ga, out, #gp, tag, 16, out + 0) ~= 0 then return false end
    tag[0] = bxor(tag[0], 1)
    if lib.moon_crypto_aes_gcm_decrypt(gk, 16, giv, 12, ga, #ga, gp, 0, tag, 16, out) ~= -3 then return false end

    local dk = fromHex("133457799bbcdff1")
    if lib.moon_crypto_des_ecb_encrypt(dk, fromHex("0123456789abcdef"), 8, out) ~= 0 then return false end
    if ffi.string(out, 8) ~= fromHex("85e813540f0ab405") then return false end

    lib.moon_crypto_sm3("abc", 3, out)
    if ffi.string(out, 32) ~= fromHex("66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0") then return false end

    local sk = fromHex("0123456789abcdeffedcba9876543210")
    if lib.moon_crypto_sm4_ecb_encrypt(sk, sk, 16, out) ~= 0 then return false end
    if ffi.string(out, 16) ~= fromHex("681edf34d206965e86b3e94f536e4246") then return false end

    lib.moon_crypto_md5("abc", 3, out)
    if ffi.string(out, 16) ~= fromHex("900150983cd24fb0d6963f7d28e17f72") then return false end
    lib.moon_crypto_sha1("abc", 3, out)
    if ffi.string(out, 20) ~= fromHex("a9993e364706816aba3e25717850c26c9cd0d89d") then return false end
    lib.moon_crypto_sha256("abc", 3, out)
    if ffi.string(out, 32) ~= fromHex("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") then return false end
    lib.moon_crypto_hmac_md5(string.rep("\11", 16), 16, "Hi There", 8, out)
    if ffi.string(out, 16) ~= fromHex("9294727a3638bb1c13f48ef8158bfc9d") then return false end
    lib.moon_crypto_hmac_sha1(string.rep("\11", 20), 20, "Hi There", 8, out)
    if ffi.string(out, 20) ~= fromHex("b617318655057264e28bc0b6fb378c8ef146be00") then return false end
    lib.moon_crypto_hmac_sha256(string.rep("\11", 20), 20, "Hi There", 8, out)
    if ffi.string(out, 32) ~= fromHex("b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7") then return false end
    local salt = fromHex("000102030405060708090a0b0c")
    local info = fromHex("f0f1f2f3f4f5f6f7f8f9")
    if lib.moon_crypto_hkdf_sha256(string.rep("\11", 22), 22, salt, #salt, info, #info, out, 42) ~= 0 then return false end
    if ffi.string(out, 42) ~= fromHex("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865") then return false end

    if tonumber(lib.moon_crypto_crc32(0, "123456789", 9)) ~= 0xcbf43926 then return false end

    local b64n = lib.moon_crypto_base64_encode("foobar", 6, out)
    if b64n ~= 8 or ffi.string(out, 8) ~= "Zm9vYmFy" then return false end
    local decn = lib.moon_crypto_base64_decode("Zm9vYmFy", 8, out)
    if decn ~= 6 or ffi.string(out, 6) ~= "foobar" then return false end

    local rn = fromHex("c220df3566548bbb142905e7cd39fb291aee4b7a4b3cdb02c8bd9f5c20732105")
    local re = fromHex("010001")
    local rpad = fromHex("0102030405060708090a0b0c0d0e0f10111213141516171819")
    if lib.moon_crypto_rsa_pkcs1_encrypt(rn, #rn, re, #re, "moon", 4, rpad, #rpad, out) ~= 0 then return false end
    if ffi.string(out, #rn) ~= fromHex("819554b5066eab68096bd75ff75c9b2d3db7fff6c3fb33b37a18119fbd969a86") then return false end
    return true
end

-- 分组模式：mode → { iv = bool, aes = bool }
local MODES = {
    aes_ecb_encrypt = { iv = false, aes = true },
    aes_ecb_decrypt = { iv = false, aes = true },
    aes_cbc_encrypt = { iv = true,  aes = true },
    aes_cbc_decrypt = { iv = true,  aes = true },
    des_ecb_encrypt = { iv = false, aes = false },
    des_ecb_decrypt = { iv = false, aes = false },
    des_cbc_encrypt = { iv = true,  aes = false },
    des_cbc_decrypt = { iv = true,  aes = false },
    sm4_ecb_encrypt = { iv = false, aes = false },
    sm4_ecb_decrypt = { iv = false, aes = false },
    sm4_cbc_encrypt = { iv = true,  aes = false },
    sm4_cbc_decrypt = { iv = true,  aes = false },
}

local DIGEST = { sm3 = 32, md5 = 16, sha1 = 20, sha256 = 32 }

local cached_lib -- nil = 未加载；false = 不可用；cdata = 已加载
local CIPHER_FN = {}
local DIGEST_FN = {}
local RSA_MODEXP_FN = nil

local function initLib()
    if cached_lib ~= nil then return cached_lib or nil end
    local lib = require("native.load").open("crypto", CDEF, selfTest)
    if not lib then
        cached_lib = false
        return nil
    end
    for mode in pairs(MODES) do
        CIPHER_FN[mode] = lib["moon_crypto_" .. mode]
    end
    for algo in pairs(DIGEST) do
        DIGEST_FN[algo] = lib["moon_crypto_" .. algo]
    end
    local ok_m, mfn = pcall(function() return lib.moon_crypto_rsa_modexp end)
    RSA_MODEXP_FN = ok_m and mfn or nil
    cached_lib = lib
    return lib
end

--- 原生库；不可用时 nil。
---@return ffi.cdata*|nil
function Native.lib()
    return initLib()
end

---@return boolean
function Native.active()
    return initLib() ~= nil
end

--- 已对齐数据的分组加解密。不可用或失败返回 nil。
---@param mode string 如 "aes_cbc_encrypt"
---@param key string
---@param iv string|nil
---@param data string
---@return string|nil
function Native.cipher(mode, key, iv, data)
    local lib = initLib()
    local spec = MODES[mode]
    if not lib or not spec then return nil end
    local len = #data
    local out = outBuf(len)
    local fn = CIPHER_FN[mode]
    local rc
    if spec.aes then
        if spec.iv then rc = fn(key, #key, iv, data, len, out)
        else rc = fn(key, #key, data, len, out) end
    else
        if spec.iv then rc = fn(key, iv, data, len, out)
        else rc = fn(key, data, len, out) end
    end
    if rc ~= 0 then return nil end
    return ffi.string(out, len)
end

--- GCM 计数器流：从 ctr（16 字节）的下一个计数起异或。
---@return string|nil
function Native.ctr(key, ctr, data)
    local lib = initLib()
    if not lib then return nil end
    local len = #data
    local out = outBuf(len)
    if lib.moon_crypto_aes_ctr(key, #key, ctr, data, len, out) ~= 0 then return nil end
    return ffi.string(out, len)
end

--- AES-GCM 解密并校验标签。
---@return string|nil plain 不可用时 nil
---@return boolean|nil checked 原生已处理为 true；标签不符时 plain 为 nil 且 checked 为 true
function Native.gcmDecrypt(key, iv, aad, ct, tag)
    local lib = initLib()
    if not lib then return nil, false end
    local len = #ct
    local out = outBuf(len)
    local rc = lib.moon_crypto_aes_gcm_decrypt(key, #key, iv, #iv, aad, #aad, ct, len, tag, #tag, out)
    if rc == -3 then return nil, true end
    if rc ~= 0 then return nil, false end
    return ffi.string(out, len), true
end

--- AES-GCM 加密。
---@return string|nil ct
---@return string|nil tag 16 字节
function Native.gcmEncrypt(key, iv, aad, plain)
    local lib = initLib()
    if not lib then return nil end
    local len = #plain
    local out = outBuf(len)
    if lib.moon_crypto_aes_gcm_encrypt(key, #key, iv, #iv, aad, #aad, plain, len, out, TAG16, 16) ~= 0 then return nil end
    return ffi.string(out, len), ffi.string(TAG16, 16)
end

--- 摘要，原始字节。
---@param algo string sm3 / md5 / sha1 / sha256
---@return string|nil
function Native.digest(algo, msg)
    local lib = initLib()
    local n = DIGEST[algo]
    if not lib or not n then return nil end
    DIGEST_FN[algo](msg, #msg, OUT32)
    return ffi.string(OUT32, n)
end

--- 流式 MD5，用法同 `ffi/sha2` 的 `md5()`：feed(chunk) 逐块喂，feed() 取十六进制结果。
--- 除最后一块外，每块长度须是 64 的倍数。
---@return nil|fun(chunk: string|nil): string|nil
function Native.md5Stream()
    local lib = initLib()
    if not lib then return nil end
    local state = ffi.new("uint32_t[4]", 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476)
    local total, tail = 0, ""
    return function(chunk)
        if chunk then
            local blocks = math.floor(#chunk / 64)
            lib.moon_crypto_md5_blocks(state, chunk, blocks)
            total = total + #chunk
            tail = chunk:sub(blocks * 64 + 1)
            return nil
        end
        local bits = total * 8
        local last = { tail, "\128", string.rep("\0", (-9 - total) % 64) }
        for i = 4, 11 do
            last[i] = string.char(bits % 256)
            bits = math.floor(bits / 256)
        end
        local padded = table.concat(last)
        lib.moon_crypto_md5_blocks(state, padded, #padded / 64)
        return require("crypto.hex").to_hex(ffi.string(state, 16))
    end
end

---@return string|nil 16 字节
function Native.hmacMd5(key, msg)
    local lib = initLib()
    if not lib then return nil end
    lib.moon_crypto_hmac_md5(key, #key, msg, #msg, OUT32)
    return ffi.string(OUT32, 16)
end

---@return string|nil 20 字节
function Native.hmacSha1(key, msg)
    local lib = initLib()
    if not lib then return nil end
    lib.moon_crypto_hmac_sha1(key, #key, msg, #msg, OUT32)
    return ffi.string(OUT32, 20)
end

---@return string|nil 32 字节
function Native.hmacSha256(key, msg)
    local lib = initLib()
    if not lib then return nil end
    lib.moon_crypto_hmac_sha256(key, #key, msg, #msg, OUT32)
    return ffi.string(OUT32, 32)
end

---@return string|nil
function Native.hkdfSha256(ikm, salt, info, length)
    local lib = initLib()
    if not lib or length < 0 then return nil end
    local out = outBuf(length)
    if lib.moon_crypto_hkdf_sha256(ikm, #ikm, salt, #salt, info, #info, out, length) ~= 0 then return nil end
    return ffi.string(out, length)
end

--- IEEE 802.3 CRC32（返回无符号 32 位整数）。
---@param data string
---@param seed integer|nil 初始值，缺省 0
---@return integer|nil
function Native.crc32(data, seed)
    local lib = initLib()
    if not lib then return nil end
    return tonumber(lib.moon_crypto_crc32(seed or 0, data, #data))
end

--- 标准 Base64 编码。
---@param data string
---@return string|nil
function Native.base64Encode(data)
    local lib = initLib()
    if not lib then return nil end
    local len = #data
    if len == 0 then return "" end
    local outlen = math.floor((len + 2) / 3) * 4
    local out = outBuf(outlen)
    local n = lib.moon_crypto_base64_encode(data, len, out)
    if n < 0 then return nil end
    return ffi.string(out, n)
end

--- Base64 解码（容忍 URL-safe -/_、缺失填充与空白/非字母表字节）。
---@param data string
---@return string|nil
function Native.base64Decode(data)
    local lib = initLib()
    if not lib then return nil end
    local len = #data
    if len == 0 then return "" end
    local cap = math.floor((len * 3) / 4) + 4
    local out = outBuf(cap)
    local n = lib.moon_crypto_base64_decode(data, len, out)
    if n < 0 then return nil end
    return ffi.string(out, n)
end

--- RSA PKCS#1 v1.5 公钥加密。pad 须为调用方生成的非零随机字节，长度 >= #n - 3 - #msg。
---@param n string 大端模数（无前导 0 或自动去前导 0）
---@param e string 大端公钥指数
---@param msg string 明文
---@param pad string 非零随机填充字节
---@return string|nil
function Native.rsaPkcs1Encrypt(n, e, msg, pad)
    if type(n) ~= "string" or type(e) ~= "string" or type(msg) ~= "string" or type(pad) ~= "string" then return nil end
    local lib = initLib()
    if not lib then return nil end
    -- 计算去掉前导 0 后的模数字节长
    local i = 1
    while i <= #n and n:byte(i) == 0 do i = i + 1 end
    local nlen = #n - i + 1
    if nlen < 11 or nlen > 512 then return nil end
    local out = outBuf(nlen)
    if lib.moon_crypto_rsa_pkcs1_encrypt(n, #n, e, #e, msg, #msg, pad, #pad, out) ~= 0 then return nil end
    return ffi.string(out, nlen)
end

--- RSA 原始模幂：out = base^exp mod n，返回与 n（去前导 0）等长的大端字节串。
--- 原生库缺失或旧版库无此符号时返回 nil。
---@param base string 大端
---@param exp string 大端指数
---@param n string 大端模数
---@return string|nil
function Native.rsaModexp(base, exp, n)
    if type(base) ~= "string" or type(exp) ~= "string" or type(n) ~= "string" then return nil end
    local lib = initLib()
    if not lib or not RSA_MODEXP_FN then return nil end
    local i = 1
    while i <= #n and n:byte(i) == 0 do i = i + 1 end
    local nlen = #n - i + 1
    if nlen < 11 or nlen > 512 then return nil end
    local out = outBuf(nlen)
    if RSA_MODEXP_FN(base, #base, exp, #exp, n, #n, out) ~= 0 then return nil end
    return ffi.string(out, nlen)
end

return Native
