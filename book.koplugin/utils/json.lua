--[[--
月读唯一的 JSON 入口，编解码都用 KOReader 自带的 rapidjson（C++）。只收严格 JSON，解不动就抛错。

Lua 侧的约定沿用 KOReader 的 luajson（`require("json")`），第三方书源可以混用：
null 是 `json.util.null`，空数组（解出来的，或 `require("rapidjson").array()`）编码仍是 `[]`。

@module koplugin.book.utils.json
--]]

local rapidjson = require("rapidjson")
local util = require("json.util")

local Json = {}

-- rapidjson 的数组共用这张元表；打上 luajson 认的标记，util.IsArray 才认得。
local ARRAY = getmetatable(rapidjson.array())
ARRAY.__is_luajson_array = true

-- 键排序：LuaJIT 每次启动的遍历顺序都不同，笔记 / 同步靠比较编码文本判断有没有变。
local SORTED = { sort_keys = true }
local INT = "\1moon-int:"

--- 把 rapidjson.null 换成 null（nil 即删掉）。
local function replaceNull(v, null)
    if v == rapidjson.null then return null end
    if type(v) == "table" then
        for k, val in pairs(v) do v[k] = replaceNull(val, null) end
    end
    return v
end

--- 空白文本返回 nil，其余解码失败抛错。
---@param text string
---@param drop_null boolean|nil true 时 null 解成 nil，否则是 json.util.null（真值，非表）
---@return any
function Json.decode(text, drop_null)
    local value, err = rapidjson.decode(text)
    if value == nil and text:find("\\v", 1, true) then
        -- 旧版本用 luajson 落盘，垂直制表符写成了非标准的 \v；不认它，那条笔记就读不出来了。
        value, err = rapidjson.decode((text:gsub("\\(.)", { v = "\\u000B" })))
    end
    if value == nil then
        if text:find("%S") then error(err, 0) end
        return nil
    end
    if not text:find("null", 1, true) then return value end
    return replaceNull(value, not drop_null and util.null or nil)
end

--- 带数组标记，或键恰好是 1..#t。
local function isArray(t)
    local marked = util.IsArray(t)
    if marked ~= nil then return marked end
    local len = #t
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k > len or k % 1 ~= 0 then return false end
    end
    return true
end

--- 拷一份 rapidjson 能无损写出的值。直接喂原表，它会静默丢掉非字符串键（`{ [5] = "x" }` → `{}`）。
local function prepare(v)
    if v == util.null then return rapidjson.null end
    local t = type(v)
    if t == "number" then
        if v - v ~= 0 then return rapidjson.null end -- NaN / Inf，JSON 里没有
        -- 32 位设备上超出 int32 的整数会写成 1735214400000.0，先当字符串写，编码后再去引号。
        if v % 1 == 0 and (v >= 2 ^ 31 or v < -2 ^ 31) and math.abs(v) < 2 ^ 63 then
            return INT .. ("%.0f"):format(v)
        end
        return v
    end
    if t ~= "table" then return v end
    local out = {}
    if isArray(v) then
        for i = 1, #v do out[i] = prepare(v[i]) end
        return setmetatable(out, ARRAY)
    end
    for k, val in pairs(v) do
        local kt = type(k)
        if kt ~= "string" and kt ~= "number" and kt ~= "boolean" then error("invalid JSON key type: " .. kt) end
        out[tostring(k)] = prepare(val)
    end
    return out
end

--- 不能编码的值（函数、cdata）抛错。
---@param value any
---@return string
function Json.encode(value)
    local text = rapidjson.encode(prepare(value), SORTED)
    if not text:find("\\u0001moon-int:", 1, true) then return text end
    return (text:gsub('"\\u0001moon%-int:(%-?%d+)"', "%1"))
end

return Json
