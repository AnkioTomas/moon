--[[--
哈希 / MAC / KDF / CRC32：优先走 native/crypto/，不可用时回退 KOReader ffi/sha2 或纯 Lua。

返回原始字节（与 crypto.sm3 保持一致；十六进制由 crypto.hex.to_hex 转）。

@module koplugin.book.crypto.hash
--]]

local bit = require("bit")
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local Native = require("crypto.native")

local Hash = {}

local sha2_mod
local function sha2()
    if not sha2_mod then sha2_mod = require("ffi/sha2") end
    return sha2_mod
end

local function digest(algo, msg)
    assert(type(msg) == "string", "hash: message must be string")
    local out = Native.digest(algo, msg)
    if out then return out end
    local s = sha2()
    return s.hex_to_bin(s[algo](msg))
end

---@param msg string
---@return string 16 字节
function Hash.md5(msg) return digest("md5", msg) end

--- 文件 MD5：分块读，不把整份文件读进内存（字体可达几十 MB）。
---@param path string
---@return string|nil 32 位小写十六进制；打不开时 nil
function Hash.md5File(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local feed = Native.md5Stream() or sha2().md5()
    for chunk in function() return file:read(65536) end do feed(chunk) end
    file:close()
    return feed() --[[@as string]]
end

---@param msg string
---@return string 20 字节
function Hash.sha1(msg) return digest("sha1", msg) end

---@param msg string
---@return string 32 字节
function Hash.sha256(msg) return digest("sha256", msg) end

local function hmacFallback(algo, key, msg)
    local s = sha2()
    if #key > 64 then key = s.hex_to_bin(s[algo](key)) end
    local ipad, opad = {}, {}
    for i = 1, 64 do
        local b = key:byte(i) or 0
        ipad[i] = string.char(bxor(b, 0x36))
        opad[i] = string.char(bxor(b, 0x5c))
    end
    local inner = s.hex_to_bin(s[algo](table.concat(ipad) .. msg))
    return s.hex_to_bin(s[algo](table.concat(opad) .. inner))
end

---@param key string
---@param msg string
---@return string 16 字节
function Hash.hmac_md5(key, msg)
    assert(type(key) == "string" and type(msg) == "string", "hmac: key and message must be strings")
    local out = Native.hmacMd5(key, msg)
    if out then return out end
    return hmacFallback("md5", key, msg)
end

---@param key string
---@param msg string
---@return string 20 字节
function Hash.hmac_sha1(key, msg)
    assert(type(key) == "string" and type(msg) == "string", "hmac: key and message must be strings")
    local out = Native.hmacSha1(key, msg)
    if out then return out end
    return hmacFallback("sha1", key, msg)
end

---@param key string
---@param msg string
---@return string 32 字节
function Hash.hmac_sha256(key, msg)
    assert(type(key) == "string" and type(msg) == "string", "hmac: key and message must be strings")
    local out = Native.hmacSha256(key, msg)
    if out then return out end
    local s = sha2()
    return s.hex_to_bin(s.hmac(s.sha256, key, msg))
end

---@param ikm string
---@param salt string
---@param info string
---@param length integer
---@return string
function Hash.hkdf_sha256(ikm, salt, info, length)
    assert(type(ikm) == "string" and type(salt) == "string" and type(info) == "string", "hkdf: inputs must be strings")
    assert(type(length) == "number" and length >= 0 and length <= 255 * 32, "hkdf: invalid length")
    local out = Native.hkdfSha256(ikm, salt, info, length)
    if out then return out end
    local prk = Hash.hmac_sha256(salt, ikm)
    local chunks, prev, total, i = {}, "", 0, 1
    while total < length do
        prev = Hash.hmac_sha256(prk, prev .. info .. string.char(i))
        chunks[i] = prev
        total = total + #prev
        i = i + 1
    end
    return table.concat(chunks):sub(1, length)
end

local crc_tab
local function crc32Fallback(data, seed)
    if not crc_tab then
        crc_tab = {}
        for n = 0, 255 do
            local c = n
            for _b = 1, 8 do
                if band(c, 1) == 1 then c = bxor(0xEDB88320, rshift(c, 1))
                else c = rshift(c, 1) end
            end
            crc_tab[n] = c
        end
    end
    local c = bxor(seed or 0, 0xFFFFFFFF)
    for i = 1, #data do
        c = bxor(rshift(c, 8), crc_tab[band(bxor(c, data:byte(i)), 0xFF)])
    end
    local res = bxor(c, 0xFFFFFFFF)
    if res < 0 then res = res + 4294967296 end
    return res
end

--- IEEE 802.3 CRC32（返回无符号 32 位整数）。
---@param data string
---@param seed integer|nil 初始值，缺省 0
---@return integer
function Hash.crc32(data, seed)
    assert(type(data) == "string", "crc32: data must be string")
    local out = Native.crc32(data, seed)
    if out then return out end
    return crc32Fallback(data, seed)
end

return Hash
