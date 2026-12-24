--[[--
RSA 公钥 PKCS#1 v1.5 加密（走 native/crypto/ freestanding C 实现，不依赖 OpenSSL libcrypto）。

支持标准 X.509 SubjectPublicKeyInfo（BEGIN PUBLIC KEY）与
PKCS#1 RSAPublicKey（BEGIN RSA PUBLIC KEY）PEM 或原始 DER 字节。

@module koplugin.book.crypto.rsa
--]]

local Native = require("crypto.native")
local Random = require("utils.random")
local Text = require("utils.text")

local Rsa = {}

local function readTlv(der, pos)
    if pos > #der then return nil end
    local tag = der:byte(pos)
    local b = der:byte(pos + 1)
    if not b then return nil end
    local len, vstart
    if b < 0x80 then
        len, vstart = b, pos + 2
    else
        local nbytes = b - 0x80
        if nbytes == 0 or nbytes > 4 or pos + 1 + nbytes > #der then return nil end
        len = 0
        for i = 1, nbytes do
            len = len * 256 + der:byte(pos + 1 + i)
        end
        vstart = pos + 2 + nbytes
    end
    local vend = vstart + len - 1
    if vend > #der then return nil end
    return tag, vstart, vend, vend + 1
end

local function parsePkcs1(der, pos, limit)
    local tag, vs, ve = readTlv(der, pos)
    if tag ~= 0x30 or ve > limit then return nil end
    local t1, ns, ne, p2 = readTlv(der, vs)
    if t1 ~= 0x02 then return nil end
    local t2, es, ee = readTlv(der, p2)
    if t2 ~= 0x02 or ee > ve then return nil end
    local n = der:sub(ns, ne):gsub('^%z+', '')
    local e = der:sub(es, ee):gsub('^%z+', '')
    if #n < 11 or #e == 0 then return nil end
    return n, e
end

--- 解析 PEM 或 DER 公钥，返回大端模数 n 与指数 e。
---@param pem_or_der string
---@return string|nil n
---@return string|nil e
function Rsa.parsePublicKey(pem_or_der)
    if type(pem_or_der) ~= "string" or pem_or_der == "" then return nil end
    local der = pem_or_der
    if der:find("-----BEGIN", 1, true) then
        local body = der:gsub("%-%-%-%-%-BEGIN [^%-]+%-%-%-%-%-", ""):gsub("%-%-%-%-%-END [^%-]+%-%-%-%-%-", "")
        der = Text.base64Decode(body)
    end
    if #der < 16 then return nil end
    local tag, vs, ve = readTlv(der, 1)
    if tag ~= 0x30 then return nil end
    local t1, _s1, _e1, p2 = readTlv(der, vs)
    if t1 == 0x30 then
        local t2, bs, be = readTlv(der, p2)
        if t2 == 0x03 and be <= ve and bs < be and der:byte(bs) == 0x00 then
            return parsePkcs1(der, bs + 1, be)
        end
    end
    return parsePkcs1(der, 1, #der)
end

local function nonZeroRandom(count)
    local out = {}
    local got = 0
    while got < count do
        local chunk = Random.bytes(count - got + 16)
        assert(type(chunk) == "string" and #chunk > 0, "rsa: random source returned empty")
        for i = 1, #chunk do
            local b = chunk:byte(i)
            if b ~= 0 then
                got = got + 1
                out[got] = string.char(b)
                if got == count then break end
            end
        end
    end
    return table.concat(out)
end

--- 使用原始大端 (n, e) 执行 RSA PKCS#1 v1.5 公钥加密。
---@param plain string
---@param n string
---@param e string
---@param pad string|nil 可选（仅测试确定性向量用；缺省使用 CSPRNG 生成非零填充）
---@return string|nil
function Rsa.encryptRaw(plain, n, e, pad)
    assert(type(plain) == "string" and type(n) == "string" and type(e) == "string", "rsa: invalid arguments")
    n = n:gsub('^%z+', '')
    local ps_len = #n - 3 - #plain
    if ps_len < 8 then return nil end
    local ps = pad or nonZeroRandom(ps_len)
    return Native.rsaPkcs1Encrypt(n, e, plain, ps)
end

--- 使用 PEM 或 DER 公钥执行 RSA PKCS#1 v1.5 公钥加密。
---@param plain string
---@param pem_or_der string
---@return string|nil
function Rsa.encrypt(plain, pem_or_der)
    local n, e = Rsa.parsePublicKey(pem_or_der)
    if not n or not e then return nil end
    return Rsa.encryptRaw(plain, n, e)
end

-- ---------------------------------------------------------------------------
-- 私钥运算与 PKCS#1 v1.5 去填充（模幂走 native/crypto 的 moon_crypto_rsa_modexp）。
-- 用于替代书源里直接 ffi 调 OpenSSL libcrypto 的 RSA_public_decrypt /
-- RSA_private_decrypt / RSA_sign。原生库不可用时返回 nil，由调用方决定回退。
-- ---------------------------------------------------------------------------

local function tlv(der, pos)
    local tag, vs, ve, nxt = readTlv(der, pos)
    if not tag then return nil end
    return tag, vs, ve, nxt
end

local function derBody(pem_or_der)
    local der = pem_or_der
    if der:find("-----BEGIN", 1, true) then
        local body = der:gsub("%-%-%-%-%-BEGIN [^%-]+%-%-%-%-%-", ""):gsub("%-%-%-%-%-END [^%-]+%-%-%-%-%-", "")
        der = Text.base64Decode(body)
    end
    return der
end

--- 解析 PKCS#8 或 PKCS#1 RSA 私钥，返回大端 n, e, d。
---@param pem_or_der string
---@return string|nil n
---@return string|nil e
---@return string|nil d
function Rsa.parsePrivateKey(pem_or_der)
    if type(pem_or_der) ~= "string" or pem_or_der == "" then return nil end
    local der = derBody(pem_or_der)
    if #der < 16 then return nil end
    local tag, vs, ve = tlv(der, 1)
    if tag ~= 0x30 then return nil end
    local t1, _s1, _e1, p2 = tlv(der, vs)
    if not t1 then return nil end
    local inner_start, inner_end
    local t_next = p2 and tlv(der, p2)
    if t1 == 0x02 and t_next == 0x02 then
        -- PKCS#1：version, n, e, d
        inner_start, inner_end = vs, ve
    elseif t1 == 0x02 and t_next == 0x30 then
        -- PKCS#8：version, AlgorithmIdentifier, OCTET STRING(RSAPrivateKey)
        local ta, _, _, p3 = tlv(der, p2)
        if ta ~= 0x30 or not p3 then return nil end
        local t2, s2, e2 = tlv(der, p3)
        if t2 ~= 0x04 or e2 > ve then return nil end
        local t3, s3, e3 = tlv(der, s2)
        if t3 ~= 0x30 or e3 > e2 then return nil end
        inner_start, inner_end = s3, e3
    else
        return nil
    end
    local tv, _, _, q = tlv(der, inner_start)
    if tv ~= 0x02 or not q then return nil end
    local tn, ns, ne, q2 = tlv(der, q)
    if tn ~= 0x02 or not q2 or ne > inner_end then return nil end
    local te, es, ee, q3 = tlv(der, q2)
    if te ~= 0x02 or not q3 or ee > inner_end then return nil end
    local td, ds, de = tlv(der, q3)
    if td ~= 0x02 or de > inner_end then return nil end
    local n = der:sub(ns, ne):gsub("^%z+", "")
    local e = der:sub(es, ee):gsub("^%z+", "")
    local d = der:sub(ds, de):gsub("^%z+", "")
    if #n < 11 or #e == 0 or #d == 0 then return nil end
    return n, e, d
end

--- 原始模幂 base^exp mod n（大端字节串）。
function Rsa.modexp(base, exp, n)
    return Native.rsaModexp(base, exp, n)
end

--- 去掉 PKCS#1 v1.5 填充：block_type 1（公钥解密 / 验签）或 2（私钥解密）。
local function unpad(em, block_type)
    if not em or #em < 11 or em:byte(1) ~= 0 or em:byte(2) ~= block_type then return nil end
    local i = 3
    while i <= #em and em:byte(i) ~= 0 do
        if block_type == 1 and em:byte(i) ~= 0xff then return nil end
        i = i + 1
    end
    if i > #em or i < 11 then return nil end
    return em:sub(i + 1)
end

--- RSA 公钥「解密」（服务端用私钥做块类型 1 加密的数据）：返回明文或 nil。
---@param cipher string 原始密文字节
---@param n string
---@param e string
function Rsa.publicDecryptRaw(cipher, n, e)
    if type(cipher) ~= "string" or #cipher == 0 or type(n) ~= "string" or type(e) ~= "string" then return nil end
    n = n:gsub("^%z+", "")
    if #n < 11 or #cipher > #n then return nil end
    return unpad(Native.rsaModexp(cipher, e, n), 1)
end

--- RSA 私钥解密（块类型 2）。
function Rsa.privateDecryptRaw(cipher, n, d)
    if type(cipher) ~= "string" or #cipher == 0 or type(n) ~= "string" or type(d) ~= "string" then return nil end
    n = n:gsub("^%z+", "")
    if #n < 11 or #cipher > #n then return nil end
    return unpad(Native.rsaModexp(cipher, d, n), 2)
end

local DIGEST_INFO = {
    sha1 = "\48\33\48\9\6\5\43\14\3\2\26\5\0\4\20",
    sha256 = "\48\49\48\13\6\9\96\134\72\1\101\3\4\2\1\5\0\4\32",
    md5 = "\48\32\48\12\6\8\42\134\72\134\247\13\2\5\5\0\4\16",
}

--- PKCS#1 v1.5 私钥签名（块类型 1 + DigestInfo）。algo: "sha1" / "sha256" / "md5"。
---@param digest string 原始摘要字节
---@return string|nil 签名（与 n 等长）
function Rsa.signRaw(digest, n, d, algo)
    local prefix = DIGEST_INFO[algo or "sha1"]
    if not prefix or type(digest) ~= "string" or type(n) ~= "string" or type(d) ~= "string" then return nil end
    n = n:gsub("^%z+", "")
    local t = prefix .. digest
    local ps_len = #n - 3 - #t
    if ps_len < 8 then return nil end
    local em = "\0\1" .. string.rep("\255", ps_len) .. "\0" .. t
    return Native.rsaModexp(em, d, n)
end

return Rsa
