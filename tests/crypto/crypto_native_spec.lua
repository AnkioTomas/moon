--[[--
native/crypto 原生密码库：标准测试向量，以及原生路径与纯 Lua 路径的字节级一致性（含 0 字节、非对齐、多块边界）。
纯 Lua 路径通过临时移走原生库、重新加载模块得到，结束后恢复。

@module tests.crypto.crypto_native_spec
--]]

local Assert = require("support.assert")
local bit = require("bit")
local ffi = require("ffi")

local ROOT = assert(_G.BOOK_TEST_ROOT, "BOOK_TEST_ROOT")
local Loader = require("native.load")
local DIR = ROOT .. "/book.koplugin/native/crypto/"
local HOST = DIR .. "libmoon_crypto_" .. Loader.tag() .. "_v1." .. Loader.ext()

local lfs = require("libs/libkoreader-lfs")
if lfs.attributes(HOST, "mode") ~= "file" then
    local only = ffi.os == "OSX" and "osx" or (ffi.os == "Windows" and "windows" or "linux")
    local cmd = string.format("%q --only=%s crypto", ROOT .. "/tools/build_native.sh", only)
    Assert.is_true(os.execute(cmd) == true or os.execute(cmd) == 0, "编译原生密码库")
end

local Hex = require("crypto.hex")
local h = Hex.from_hex
local hx = Hex.to_hex

local MODS = { "crypto.native", "crypto.aes", "crypto.des", "crypto.gcm", "crypto.sm3", "crypto.sm4", "crypto.hash", "native.load" }
local function reload()
    for _i, m in ipairs(MODS) do package.loaded[m] = nil end
    return {
        native = require("crypto.native"),
        aes = require("crypto.aes"),
        des = require("crypto.des"),
        gcm = require("crypto.gcm"),
        sm3 = require("crypto.sm3"),
        sm4 = require("crypto.sm4"),
        hash = require("crypto.hash"),
    }
end

local N = reload()
Assert.is_true(N.native.active(), "宿主有对应库时应启用原生密码库 tag=" .. Loader.tag())

local OFF = HOST .. ".spec-off"
Assert.is_true(os.rename(HOST, OFF), "临时移走原生库")
local L = reload()
local luaActive = L.native.active()
Assert.is_true(os.rename(OFF, HOST), "恢复原生库")
Assert.is_false(luaActive, "移走库后应走纯 Lua")
N = reload()
Assert.is_true(N.native.active(), "恢复后重新启用原生")

local function same(a, b, msg)
    Assert.eq(a ~= nil and hx(a) or tostring(a), b ~= nil and hx(b) or tostring(b), msg)
end

local function pattern(n, seed)
    local t = {}
    for i = 1, n do t[i] = string.char((i * 37 + seed * 11) % 256) end
    return table.concat(t)
end

-- ---- AES ----
local pt = h("00112233445566778899aabbccddeeff")
local keys = {
    h("000102030405060708090a0b0c0d0e0f"),
    h("000102030405060708090a0b0c0d0e0f1011121314151617"),
    h("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"),
}
local ecb = { "69c4e0d86a7b0430d8cdb78070b4c55a", "dda97ca4864cdfe06eaf70a0ec0d7191", "8ea2b7ca516745bfeafc49904b496089" }
for i, k in ipairs(keys) do
    Assert.eq(hx(N.aes.ecb_encrypt(pt, k, false)), ecb[i], "AES ECB FIPS-197 C." .. i)
    Assert.eq(N.aes.ecb_decrypt(h(ecb[i]), k, false), pt, "AES ECB 解密 " .. i)
end
-- SP 800-38A F.2 CBC
local civ = h("000102030405060708090a0b0c0d0e0f")
local cpt = h("6bc1bee22e409f96e93d7e117393172a" .. "ae2d8a571e03ac9c9eb76fac45af8e51"
    .. "30c81c46a35ce411e5fbc1191a0a52ef" .. "f69f2445df4f9b17ad2b417be66c3710")
for i, k in ipairs(keys) do
    local c = N.aes.cbc_encrypt(cpt, k, civ, false)
    same(c, L.aes.cbc_encrypt(cpt, k, civ, false), "AES CBC 多块 " .. i)
    Assert.eq(N.aes.cbc_decrypt(c, k, civ, false), cpt, "AES CBC 解密 " .. i)
end

local lengths = { 0, 1, 7, 15, 16, 17, 31, 32, 33, 64, 100, 255 }
for _ki, k in ipairs(keys) do
    for _li, n in ipairs(lengths) do
        local d = pattern(n, _ki)
        for _pi, pad in ipairs({ true, false }) do
            local p = not pad and false or nil
            if pad or n % 16 == 0 then
                for _mi, fn in ipairs({ "ecb_encrypt", "cbc_encrypt" }) do
                    local a = fn == "cbc_encrypt" and N.aes[fn](d, k, civ, p) or N.aes[fn](d, k, p)
                    local b = fn == "cbc_encrypt" and L.aes[fn](d, k, civ, p) or L.aes[fn](d, k, p)
                    same(a, b, string.format("AES %s k=%d n=%d pad=%s", fn, #k, n, tostring(pad)))
                    local dec = fn == "cbc_encrypt" and "cbc_decrypt" or "ecb_decrypt"
                    local ra = dec == "cbc_decrypt" and N.aes[dec](a, k, civ, p) or N.aes[dec](a, k, p)
                    local rb = dec == "cbc_decrypt" and L.aes[dec](b, k, civ, p) or L.aes[dec](b, k, p)
                    Assert.eq(ra, d, "AES 往返 " .. dec)
                    Assert.eq(rb, d, "AES Lua 往返 " .. dec)
                end
            end
        end
    end
end
Assert.errors(function() N.aes.ecb_encrypt("abc", "short") end, "bad key")
Assert.errors(function() N.aes.cbc_encrypt("abc", keys[1], "short") end, "bad iv")
Assert.errors(function() N.aes.ecb_encrypt("abc", keys[1], false) end, "bad length")

-- ---- AES-GCM / CTR / HKDF ----
-- GCM 规范 Test Case 4
local gk = h("feffe9928665731c6d6a8f9467308308")
local giv = h("cafebabefacedbaddecaf888")
local gp = h("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
local ga = h("feedfacedeadbeeffeedfacedeadbeefabaddad2")
local gct = h("42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091")
local gtag = h("5bc94fbc3221a5db94fae95ae7121a47")
Assert.eq(N.gcm.decrypt(gk, giv, ga, gct .. gtag), gp, "GCM TC4 解密")
Assert.eq(L.gcm.decrypt(gk, giv, ga, gct .. gtag), gp, "GCM TC4 Lua 解密")
local bad = gct .. gtag:sub(1, 15) .. string.char(bit.bxor(gtag:byte(16), 1))
Assert.is_nil(N.gcm.decrypt(gk, giv, ga, bad), "GCM 标签不符")
Assert.is_nil(L.gcm.decrypt(gk, giv, ga, bad), "GCM Lua 标签不符")
Assert.is_nil(N.gcm.decrypt(gk, giv, ga, "short"), "GCM 太短")
local enc, tag = N.native.gcmEncrypt(gk, giv, ga, gp)
same(enc, gct, "GCM C 加密")
same(tag, gtag, "GCM C 标签")
-- AES-256 GCM，AAD 为空、明文为空（TC 13/14 风格）
for _ki, k in ipairs(keys) do
    for _li, n in ipairs(lengths) do
        local d = pattern(n, _li + 3)
        local aad = pattern((_li * 5) % 23, 9)
        local ct, tg = N.native.gcmEncrypt(k, giv, aad, d)
        Assert.eq(N.gcm.decrypt(k, giv, aad, ct .. tg), d, "GCM 原生往返")
        Assert.eq(L.gcm.decrypt(k, giv, aad, ct .. tg), d, "GCM Lua 解原生密文")
        same(N.gcm.ctr(k, giv, ct), d, "CTR 解出明文")
        same(N.gcm.ctr(k, giv, d), L.gcm.ctr(k, giv, d), "CTR 原生 vs Lua")
    end
end

local ikm = string.rep("\11", 22)
local salt = h("000102030405060708090a0b0c")
local info = h("f0f1f2f3f4f5f6f7f8f9")
Assert.eq(hx(N.gcm.hkdf(ikm, salt, info, 32)), "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf")
for _i, n in ipairs({ 0, 1, 16, 31, 32 }) do
    same(N.gcm.hkdf(ikm, salt, info, n), L.gcm.hkdf(ikm, salt, info, n), "HKDF n=" .. n)
end
same(N.native.hkdfSha256(ikm, "", "", 42), h("8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"), "HKDF RFC 5869 用例 3 前 42 字节")
Assert.errors(function() N.gcm.hkdf(ikm, salt, info, 33) end, "one block only")

-- ---- DES ----
local dkey, div = h("133457799bbcdff1"), h("1234567890abcdef")
Assert.eq(hx(N.des.ecb(h("0123456789abcdef"), dkey)), "85e813540f0ab405", "DES ECB NIST")
Assert.eq(hx(L.des.ecb(h("0123456789abcdef"), dkey)), "85e813540f0ab405", "DES ECB Lua")
Assert.eq(hx(N.des.ecb(h("85e813540f0ab405"), dkey, true)), "0123456789abcdef", "DES ECB 解密")
for _li, n in ipairs({ 0, 1, 7, 8, 9, 15, 16, 17, 40 }) do
    local d = pattern(n, _li)
    local a, b = N.des.encrypt(d, dkey, div), L.des.encrypt(d, dkey, div)
    same(a, b, "DES CBC n=" .. n)
    Assert.eq(N.des.decrypt(a, dkey, div), d, "DES 解密")
    Assert.eq(L.des.decrypt(a, dkey, div), d, "DES Lua 解密")
    same(N.des.encryptBase64(d, dkey, div), L.des.encryptBase64(d, dkey, div), "DES base64")
    Assert.eq(N.des.decryptBase64(N.des.encryptBase64(d, dkey, div), dkey, div), d, "DES base64 往返")
    if n % 8 == 0 then
        same(N.des.ecb(d, dkey), L.des.ecb(d, dkey), "DES ECB n=" .. n)
        same(N.des.ecb(d, dkey, true), L.des.ecb(d, dkey, true), "DES ECB 解密 n=" .. n)
    end
end
Assert.is_nil(N.des.decrypt("", dkey, div))
Assert.is_nil(N.des.decrypt("1234567", dkey, div))
local broken = N.des.encrypt("hello", dkey, div)
broken = broken:sub(1, -2) .. string.char(bit.bxor(broken:byte(-1), 0xff))
same(N.des.decrypt(broken, dkey, div), L.des.decrypt(broken, dkey, div), "DES 坏填充一致")

-- ---- SM3 ----
Assert.eq(N.sm3.hex(""), "1ab21d8355cfa17f8e61194831e81a8f22bec8c728fefb747ed035eb5082aa2b")
Assert.eq(N.sm3.hex("abc"), "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0")
Assert.eq(N.sm3.hex(string.rep("abcd", 16)), "debe9ff92275b8a138604889c18e5a4d6fdb70e5387e5765293dcba39c0c5732")
for _i, n in ipairs({ 0, 1, 3, 55, 56, 57, 63, 64, 65, 119, 120, 128, 1000 }) do
    same(N.sm3.hash(pattern(n, 1)), L.sm3.hash(pattern(n, 1)), "SM3 n=" .. n)
end

-- ---- SM4 ----
local skey = h("0123456789abcdeffedcba9876543210")
local siv = h("000102030405060708090a0b0c0d0e0f")
Assert.eq(hx(N.sm4.ecb_encrypt(skey, skey, false)), "681edf34d206965e86b3e94f536e4246", "SM4 标准例 1")
local million = skey
for _i = 1, 1000 do million = N.sm4.ecb_encrypt(million, skey, false) end
-- 1,000,000 次太慢，只对 1000 次做 C / Lua 一致
same(million, (function() local x = skey for _i = 1, 1000 do x = L.sm4.ecb_encrypt(x, skey, false) end return x end)(), "SM4 迭代")
Assert.eq(hx(N.sm4.cbc_encrypt(skey .. skey, skey, siv, false)),
    "a9a268883a336315bac0c9c9ff350ab1b236a4a85616d4aabf0a83555c7d4115", "SM4 CBC")
for _li, n in ipairs(lengths) do
    local d = pattern(n, _li + 5)
    for _pi, pad in ipairs({ true, false }) do
        local p = not pad and false or nil
        if pad or n % 16 == 0 then
            local a, b = N.sm4.ecb_encrypt(d, skey, p), L.sm4.ecb_encrypt(d, skey, p)
            same(a, b, "SM4 ECB n=" .. n)
            Assert.eq(N.sm4.ecb_decrypt(a, skey, p), d)
            local c, e = N.sm4.cbc_encrypt(d, skey, siv, p), L.sm4.cbc_encrypt(d, skey, siv, p)
            same(c, e, "SM4 CBC n=" .. n)
            Assert.eq(N.sm4.cbc_decrypt(c, skey, siv, p), d)
            Assert.eq(L.sm4.cbc_decrypt(c, skey, siv, p), d)
        end
    end
end
Assert.errors(function() N.sm4.ecb_encrypt("abc", "short") end, "bad key")

-- ---- MD5 / SHA-1 / SHA-256 / HMAC-SHA256 ----
Assert.eq(hx(N.hash.md5("")), "d41d8cd98f00b204e9800998ecf8427e")
Assert.eq(hx(N.hash.md5("abc")), "900150983cd24fb0d6963f7d28e17f72")
Assert.eq(hx(N.hash.md5("The quick brown fox jumps over the lazy dog")), "9e107d9d372bb6826bd81d3542a419d6")
Assert.eq(hx(N.hash.sha1("")), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
Assert.eq(hx(N.hash.sha1("abc")), "a9993e364706816aba3e25717850c26c9cd0d89d")
Assert.eq(hx(N.hash.sha256("")), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
Assert.eq(hx(N.hash.sha256("abc")), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
Assert.eq(hx(N.hash.hmac_sha256(string.rep("\11", 20), "Hi There")),
    "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7", "RFC 4231 TC1")
Assert.eq(hx(N.hash.hmac_sha256("Jefe", "what do ya want for nothing?")),
    "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843", "RFC 4231 TC2")
Assert.eq(hx(N.hash.hmac_sha256(string.rep("\170", 131), "Test Using Larger Than Block-Size Key - Hash Key First")),
    "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54", "RFC 4231 TC6")
for _i, n in ipairs({ 0, 1, 3, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 1000 }) do
    local d = pattern(n, 2)
    same(N.hash.md5(d), L.hash.md5(d), "md5 n=" .. n)
    same(N.hash.sha1(d), L.hash.sha1(d), "sha1 n=" .. n)
    same(N.hash.sha256(d), L.hash.sha256(d), "sha256 n=" .. n)
    for _k, kl in ipairs({ 0, 16, 64, 65, 100 }) do
        same(N.hash.hmac_sha256(pattern(kl, 4), d), L.hash.hmac_sha256(pattern(kl, 4), d), "hmac n=" .. n .. " k=" .. kl)
    end
end

Assert.is_true(lfs.attributes(HOST, "mode") == "file", "原生库已恢复")

-- ---- 新增公共原语：HMAC-MD5 / HMAC-SHA1 / CRC32 / Base64 / RSA PKCS#1 v1.5 ----
do
    Assert.eq(hx(N.hash.hmac_md5(string.rep("\11", 16), "Hi There")), "9294727a3638bb1c13f48ef8158bfc9d", "HMAC-MD5 RFC2202 #1")
    Assert.eq(hx(N.hash.hmac_sha1(string.rep("\11", 20), "Hi There")), "b617318655057264e28bc0b6fb378c8ef146be00", "HMAC-SHA1 RFC2202 #1")
    same(N.hash.hmac_md5("secret", "hello moon"), L.hash.hmac_md5("secret", "hello moon"), "HMAC-MD5 native == lua")
    same(N.hash.hmac_md5(string.rep("k", 80), "long key"), L.hash.hmac_md5(string.rep("k", 80), "long key"), "HMAC-MD5 long key")
    same(N.hash.hmac_sha1("secret", "hello moon"), L.hash.hmac_sha1("secret", "hello moon"), "HMAC-SHA1 native == lua")
    same(N.hash.hmac_sha1(string.rep("k", 80), "long key"), L.hash.hmac_sha1(string.rep("k", 80), "long key"), "HMAC-SHA1 long key")

    Assert.eq(N.hash.crc32("123456789"), 0xcbf43926, "CRC32 IEEE standard vector")
    Assert.eq(N.hash.crc32(""), 0, "CRC32 empty")
    local chunked = N.hash.crc32("56789", N.hash.crc32("1234"))
    Assert.eq(chunked, 0xcbf43926, "CRC32 streaming seed")
    for _, n in ipairs({ 0, 1, 15, 64, 1024, 70000 }) do
        local d = pattern(n, 7)
        Assert.eq(N.hash.crc32(d), L.hash.crc32(d), "CRC32 native == lua len=" .. n)
    end

    -- Base64 原生 vs 纯 Lua 逐字节一致（含超过 64KiB scratch 的大包与 URL-safe/空白容错）
    local Text = require("utils.text")
    for _, n in ipairs({ 0, 1, 2, 3, 4, 5, 16, 1000, 70000 }) do
        local d = pattern(n, 13)
        local ne = N.native.base64Encode(d)
        local nd = N.native.base64Decode(ne)
        Assert.eq(nd, d, "Base64 native roundtrip len=" .. n)
        Assert.eq(Text.base64Encode(d), ne, "Text.base64Encode len=" .. n)
        Assert.eq(Text.base64Decode(ne), d, "Text.base64Decode len=" .. n)
    end
    Assert.eq(N.native.base64Decode("Zm9v\nYmFy"), "foobar", "Base64 ignore newline")
    Assert.eq(N.native.base64Decode("-_8"), "\251\255", "Base64 url-safe no pad")

    -- RSA PKCS#1 v1.5 确定性向量 + 随机填充非零 + SPKI PEM 解析
    local Rsa = require("crypto.rsa")
    local rn = h("c220df3566548bbb142905e7cd39fb291aee4b7a4b3cdb02c8bd9f5c20732105")
    local re = h("010001")
    local rpad = h("0102030405060708090a0b0c0d0e0f10111213141516171819")
    local ct = Rsa.encryptRaw("moon", rn, re, rpad)
    Assert.eq(hx(ct), "819554b5066eab68096bd75ff75c9b2d3db7fff6c3fb33b37a18119fbd969a86", "RSA PKCS#1 v1.5 deterministic vector")
    local ct_rand = Rsa.encryptRaw("moon", rn, re)
    Assert.eq(#ct_rand, #rn, "RSA random pad ciphertext length")
    Assert.is_true(ct_rand ~= ct, "RSA random pad differs from fixed pad")
    Assert.is_nil(Rsa.encryptRaw(string.rep("x", #rn - 10), rn, re), "RSA rejects oversized plaintext")
    -- RSA modexp 边界：超长 base（高于 nlen 的非零高位字节）必须拒绝，不可静默截断
    Assert.is_nil(Rsa.modexp("" .. string.rep(" ", #rn), re, rn), "RSA modexp rejects base > n with blen > nlen")
    Assert.is_nil(Rsa.modexp(rn, re, rn), "RSA modexp rejects base == n")
    Assert.is_true(Rsa.modexp("  ", re, rn) ~= nil, "RSA modexp allows leading-zero base < n")
    -- RSA DER / 参数健壮性：零长 INTEGER 与 nil 参数均返回 nil 不抛错
    Assert.is_nil(Rsa.parsePrivateKey("88    "), "RSA parsePrivateKey rejects empty INTEGER")
    Assert.is_nil(Rsa.parsePrivateKey("short"), "RSA parsePrivateKey rejects short DER")
    Assert.is_nil(Rsa.publicDecryptRaw("abc", nil, re), "RSA publicDecryptRaw nil n")
    Assert.is_nil(Rsa.privateDecryptRaw("abc", rn, nil), "RSA privateDecryptRaw nil d")
    Assert.is_nil(Rsa.signRaw("01234567890123456789", nil, re, "sha1"), "RSA signRaw nil n")
end
