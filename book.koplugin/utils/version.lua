--[[--
语义化版本比较（X.Y / X.Y.Z，可选 -prerelease 与 +build）。
排除四段年份日期型（如 2026.05.01），那是 KOReader 月发号，不是月读版本。

@module koplugin.book.utils.version
--]]

local Version = {}

---@param tag any
---@return string
function Version.stripV(tag)
    return (tostring(tag or ""):gsub("^[vV]", ""))
end

--- 解析失败返回 nil。
---@param value string|nil
---@return number|nil, number|nil, number|nil, string|nil pre
function Version.parse(value)
    if type(value) ~= "string" or value == "" or value:match("^%d%d%d%d%.") then return nil end
    local core = value:match("^([^+]+)")
    if not core then return nil end
    local nums, pre = core:match("^(%d+%.%d+%.?%d*)%-([%w%.%-]+)$")
    nums = nums or core
    local a, b, c = nums:match("^(%d+)%.(%d+)%.(%d+)$")
    if not a then
        a, b = nums:match("^(%d+)%.(%d+)$")
        c = "0"
    end
    if not a then return nil end
    return tonumber(a), tonumber(b), tonumber(c), pre
end

local function comparePrerelease(a, b)
    if a == b then return 0 end
    if a == nil then return 1 end
    if b == nil then return -1 end
    local pa, pb = {}, {}
    for seg in a:gmatch("[^.]+") do pa[#pa + 1] = seg end
    for seg in b:gmatch("[^.]+") do pb[#pb + 1] = seg end
    for i = 1, math.min(#pa, #pb) do
        local sa, sb = pa[i], pb[i]
        if sa ~= sb then
            local na, nb = sa:match("^%d+$") and tonumber(sa), sb:match("^%d+$") and tonumber(sb)
            if na and nb then return na > nb and 1 or -1 end
            if na or nb then return na and -1 or 1 end
            return sa > sb and 1 or -1
        end
    end
    return #pa == #pb and 0 or (#pa > #pb and 1 or -1)
end

--- a 相对 b：1 更新、0 相同、-1 更旧；任一侧无法解析为 nil。
---@param a string|nil
---@param b string|nil
---@return number|nil
function Version.compare(a, b)
    local a1, a2, a3, ap = Version.parse(Version.stripV(a))
    local b1, b2, b3, bp = Version.parse(Version.stripV(b))
    if not a1 or not b1 then return nil end
    if a1 ~= b1 then return a1 > b1 and 1 or -1 end
    if a2 ~= b2 then return a2 > b2 and 1 or -1 end
    if a3 ~= b3 then return a3 > b3 and 1 or -1 end
    return comparePrerelease(ap, bp)
end

--- 当前版本是否满足最低要求（have >= need）。
--- 开发树 `0.0.0-dev` 不拦，方便本机未注入版本号时跑扩展。
---@param have string|nil
---@param need string|nil
---@return boolean
function Version.atLeast(have, need)
    if type(need) ~= "string" or need == "" then return true end
    if have == "0.0.0-dev" or have == "@VERSION@" then return true end
    local cmp = Version.compare(have, need)
    return cmp ~= nil and cmp >= 0
end

--- 从 moon_source.lua 正文里抠顶层 `moon = "x.y.z"`（安装子进程用，避免 dofile 拉依赖）。
---@param text string|nil
---@return string|nil
function Version.moonRequirement(text)
    if type(text) ~= "string" or text == "" then return nil end
    return text:match("[%s,{]moon%s*=%s*[\"'](%d+%.%d+[%w%.%-]*)[\"']")
        or text:match("^moon%s*=%s*[\"'](%d+%.%d+[%w%.%-]*)[\"']")
end

return Version
