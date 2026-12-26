--[[-- utils.json：只用 rapidjson；严格解码，编码前把 rapidjson 会丢 / 会抛 / 会写歪的值整理好。 --]]

local Assert = require("support.assert")

local rapidjson = require("rapidjson")
local util = require("json.util")
package.loaded["utils.json"] = nil
local Json = require("utils.json")

-- ── 解码 ──
local real_decode = rapidjson.decode
local canned = {}
rapidjson.decode = function(text)
    if canned[text] ~= nil then return canned[text] end
    return real_decode(text)
end

canned["{plain}"] = { a = 1 }
Assert.eq(Json.decode("{plain}"), canned["{plain}"], "没有 null 不遍历、不拷贝")
canned["false"] = false
Assert.is_false(Json.decode("false"), "顶层 false 不是失败")

local function withNull()
    return { a = rapidjson.null, list = { 1, rapidjson.null, 3 }, deep = { { x = rapidjson.null } }, s = "null" }
end
canned["{null}"] = withNull()
local v = Json.decode("{null}")
Assert.eq(v.a, util.null)
Assert.eq(v.list[2], util.null)
Assert.eq(v.deep[1].x, util.null)
Assert.eq(v.s, "null")
canned["{null}"] = withNull()
v = Json.decode("{null}", true)
Assert.is_nil(v.a, "drop_null：键消失")
Assert.is_nil(v.list[2])
Assert.eq(v.list[3], 3)
canned["null"] = rapidjson.null
Assert.eq(Json.decode("null"), util.null)
Assert.is_nil(Json.decode("null", true))

Assert.is_nil(Json.decode(""), "空文本不是错误")
Assert.is_nil(Json.decode(" \n"))
Assert.is_false((pcall(Json.decode, '{"a":1,}')), "尾逗号：抛错，不退回宽松解析器")
Assert.is_false((pcall(Json.decode, "<html>")))

-- 旧库里 luajson 写出的 \v（非标准）：rapidjson 拒收，改写成 \u000B 再解；转义过的反斜杠后面的 v 不动
rapidjson.decode = function(text)
    if text:gsub("\\\\", ""):find("\\v", 1, true) then return nil, "Invalid escape" end
    return real_decode(text)
end
Assert.eq(Json.decode([[{"t":"a\vb\\v\\\v"}]]).t, "a\11b\\v\\\11")
rapidjson.decode = real_decode

-- ── 编码 ──
local options
local real_encode = rapidjson.encode
rapidjson.encode = function(value, opts)
    options = opts
    return real_encode(value)
end

Assert.eq(Json.encode({ [5] = "x" }), '{"5":"x"}', "数字键不丢")
Assert.is_true(options.sort_keys, "键序固定，编码文本才能拿来比较")
v = Json.decode(Json.encode({ 1, 2, a = 3 }))
Assert.eq(v["1"], 1, "混合表按对象写，字符串键不丢")
Assert.eq(v["2"], 2)
Assert.eq(v.a, 3)
Assert.eq(Json.encode({ 1, "b", false }), '[1,"b",false]')

Assert.eq(Json.encode({}), "{}")
Assert.eq(Json.encode(rapidjson.array()), "[]")
Assert.eq(Json.encode(setmetatable({}, { __is_luajson_array = true })), "[]", "第三方用 luajson InitArray 标的空数组")

Assert.eq(Json.encode({ util.null, rapidjson.null, 0 / 0, math.huge, -math.huge }), "[null,null,null,null,null]")

-- 超出 int32 的整数：rapidjson 在 32 位设备上会写成 .0 结尾，这里不能交给它写
Assert.eq(Json.encode({ 1735214400000, -3000000000, 2147483648 }), "[1735214400000,-3000000000,2147483648]")
local seen
rapidjson.encode = function(value) seen = value return "[]" end
Json.encode({ 1735214400000, 2147483647, -2147483648, 0.5 })
Assert.eq(type(seen[1]), "string")
Assert.eq(seen[2], 2147483647)
Assert.eq(seen[3], -2147483648)
Assert.eq(seen[4], 0.5)
rapidjson.encode = real_encode

local input = { n = 1735214400000, list = { util.null } }
Json.encode(input)
Assert.eq(input.n, 1735214400000, "不改调用方的表")
Assert.eq(input.list[1], util.null)
Assert.is_nil(getmetatable(input.list))

Assert.is_false((pcall(Json.encode, { print })), "函数不能编码")
Assert.is_false((pcall(Json.encode, { [{}] = 1 })), "表不能当键")
