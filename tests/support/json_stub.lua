--[[--
最小 JSON 编解码（测试用，零依赖），也是默认 rapidjson 替身的底子（见 stubs.lua）。

要改写编解码结果的 spec 顶替 `utils.json`：

  package.preload["utils.json"] = function()
      return { decode = require("support.json_stub").decode }
  end

支持对象/数组/字符串（含常见转义）/数字/true/false/null。
@module tests.support.json_stub
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local JsonStub = {
    null = newproxy(), -- 与 rapidjson.null 一样是 userdata；只用于编码，解码时 null 就是 nil
    array_mt = { __jsontype = "array" },
}

local function parse(s)
    local pos = 1
    local function skipWs()
        local _, e = s:find("^[ \t\n\r]*", pos)
        pos = (e or pos - 1) + 1
    end
    local parseValue
    local function parseString()
        -- 断言 s:sub(pos, pos) == '"'
        pos = pos + 1
        local buf = {}
        while pos <= #s do
            local c = s:sub(pos, pos)
            if c == '"' then
                pos = pos + 1
                return table.concat(buf)
            elseif c == "\\" then
                local esc = s:sub(pos + 1, pos + 1)
                local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
                if esc == "u" then
                    local code = tonumber(s:sub(pos + 2, pos + 5), 16) or 0xFFFD
                    -- 只处理 BMP，够用
                    if code < 0x80 then
                        buf[#buf + 1] = string.char(code)
                    elseif code < 0x800 then
                        buf[#buf + 1] = string.char(0xC0 + math.floor(code / 64), 0x80 + code % 64)
                    else
                        buf[#buf + 1] = string.char(0xE0 + math.floor(code / 4096), 0x80 + math.floor(code / 64) % 64, 0x80 + code % 64)
                    end
                    pos = pos + 6
                else
                    buf[#buf + 1] = map[esc] or esc
                    pos = pos + 2
                end
            else
                buf[#buf + 1] = c
                pos = pos + 1
            end
        end
        error("unterminated string")
    end
    local function parseObject()
        pos = pos + 1
        local obj = {}
        skipWs()
        if s:sub(pos, pos) == "}" then pos = pos + 1 return obj end
        while true do
            skipWs()
            local key = parseString()
            skipWs()
            if s:sub(pos, pos) ~= ":" then error("expected :") end
            pos = pos + 1
            obj[key] = parseValue()
            skipWs()
            local c = s:sub(pos, pos)
            if c == "," then pos = pos + 1
            elseif c == "}" then pos = pos + 1 return obj
            else error("expected , or }") end
        end
    end
    local function parseArray()
        pos = pos + 1
        local arr = {}
        skipWs()
        if s:sub(pos, pos) == "]" then pos = pos + 1 return arr end
        while true do
            arr[#arr + 1] = parseValue()
            skipWs()
            local c = s:sub(pos, pos)
            if c == "," then pos = pos + 1
            elseif c == "]" then pos = pos + 1 return arr
            else error("expected , or ]") end
        end
    end
    function parseValue()
        skipWs()
        local c = s:sub(pos, pos)
        if c == '"' then return parseString()
        elseif c == "{" then return parseObject()
        elseif c == "[" then return parseArray()
        elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4 return true
        elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5 return false
        elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4 return nil
        else
            local num = s:match("^%-?%d+%.?%d*[eE]?[+%-]?%d*", pos)
            if not num or num == "" then error("invalid value at " .. pos) end
            pos = pos + #num
            return tonumber(num)
        end
    end
    skipWs()
    return parseValue()
end

---@param body any
---@return table
function JsonStub.decode(body)
    if type(body) ~= "string" then error("invalid json") end
    return parse(body)
end

local ESCAPES = { ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function encodeValue(value, buf)
    local t = type(value)
    if value == nil or value == JsonStub.null then
        buf[#buf + 1] = "null"
    elseif t == "boolean" then
        buf[#buf + 1] = value and "true" or "false"
    elseif t == "number" then
        buf[#buf + 1] = tostring(value)
    elseif t == "string" then
        local escaped = value:gsub('[\\"]', "\\%0"):gsub("[%z\1-\31]", function(c)
            return ESCAPES[c] or ("\\u%04X"):format(c:byte())
        end)
        buf[#buf + 1] = '"' .. escaped .. '"'
    elseif t == "table" then
        local is_array = #value > 0 or getmetatable(value) == JsonStub.array_mt
        if is_array then
            buf[#buf + 1] = "["
            for i, item in ipairs(value) do
                if i > 1 then buf[#buf + 1] = "," end
                encodeValue(item, buf)
            end
            buf[#buf + 1] = "]"
        else
            buf[#buf + 1] = "{"
            local first = true
            for k, v in pairs(value) do
                if type(k) == "string" then
                    if not first then buf[#buf + 1] = "," end
                    first = false
                    encodeValue(k, buf)
                    buf[#buf + 1] = ":"
                    encodeValue(v, buf)
                end
            end
            buf[#buf + 1] = "}"
        end
    else
        error("cannot encode " .. t)
    end
end

---@param value any
---@return string
function JsonStub.encode(value)
    local buf = {}
    encodeValue(value, buf)
    return table.concat(buf)
end

return JsonStub
