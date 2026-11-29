--[[--
月读同步里可以单独勾选的设置文件（settings/<id>.lua）。

跟屏幕、本机路径、本机身份绑在一起的默认关，避免换一台设备后界面错乱。
其余偏好默认开。用户改过的记在 moon_sync.sync_configs[id]；没记过的用这里的默认。
登录凭证不在这张表里，走单独的开关。moon_sync.lua 自己始终同步，不在表里。

@module koplugin.book.moon_sync.configs
--]]

local _ = require("gettext")

local Configs = {}

--- 出现在选择列表里的项。device 为真：默认不同步。
local CATALOG = {
    { id = "ui", title = _("界面"), device = true },
    { id = "desktop", title = _("桌面"), device = true },
    { id = "home", title = _("首页"), device = true },
    { id = "bars", title = _("阅读状态栏"), device = true },
    { id = "sidebar", title = _("阅读侧栏"), device = true },
    { id = "nightmode", title = _("自动夜间与亮度"), device = true },
    { id = "lockscreen", title = _("锁屏显示"), device = true },
    { id = "wallpaper", title = _("壁纸"), device = true },
    { id = "panel", title = _("快捷面板"), device = true },
    { id = "insight", title = _("统计"), device = true },
    { id = "utils", title = _("设备名称"), device = true },
    { id = "remote", title = _("远程管理"), device = true },
    { id = "passcode", title = _("锁屏密码"), device = true },
    { id = "http", title = _("网络"), device = true },
    { id = "local", title = _("本地书库"), device = true },
    { id = "kindle", title = _("Kindle 书库"), device = true },
    { id = "battery", title = _("电池"), device = true },
    { id = "manage", title = _("功能开关"), device = true },
    { id = "extensions", title = _("拓展页签"), device = true },
    { id = "clock", title = _("时间与日期"), device = true },
    { id = "reader", title = _("阅读") },
    { id = "source", title = _("书源") },
    { id = "store", title = _("书城") },
    { id = "ai", title = _("智能") },
    { id = "ime", title = _("中文输入法") },
    { id = "dictionary", title = _("月读词典") },
    { id = "translate", title = _("翻译") },
    { id = "subscribe", title = _("订阅") },
    { id = "xray", title = _("X-Ray") },
    { id = "baike", title = _("百科") },
    { id = "rare", title = _("行间标注") },
    { id = "share", title = _("书摘") },
    { id = "reviews", title = _("他人段评") },
    { id = "fontmap", title = _("书内字体映射") },
    { id = "marketplace", title = _("插件市场") },
    { id = "update", title = _("插件更新") },
}

local BY_ID = {}
for _idx, item in ipairs(CATALOG) do BY_ID[item.id] = item end

--- 没被用户改过时，这项同步与否。不在表里的文件默认关。
---@param saved table|nil sync_configs
---@param id string
---@return boolean
function Configs.syncs(saved, id)
    if type(saved) == "table" and saved[id] ~= nil then return saved[id] == true end
    local item = BY_ID[id]
    return item ~= nil and item.device ~= true
end

--- 选择列表：目录里的项，加上磁盘上多出来的 settings/<id>.lua（默认关）。
--- 登录凭证文件不列，它们走单独的开关。
---@param saved table|nil
---@param credential_ids table<string, true>
---@param extra_ids string[]|nil 磁盘上的设置文件名（不含 .lua）
---@return { id: string, title: string, device: boolean, on: boolean }[]
function Configs.items(saved, credential_ids, extra_ids)
    local out = {}
    local function add(id, title, device)
        if credential_ids[id] or id == "moon_sync" then return end
        out[#out + 1] = {
            id = id, title = title, device = device == true, on = Configs.syncs(saved, id),
        }
    end
    for _idx, item in ipairs(CATALOG) do
        add(item.id, item.title, item.device)
    end
    for _idx, id in ipairs(extra_ids or {}) do
        if not BY_ID[id] then add(id, id, true) end
    end
    table.sort(out, function(a, b)
        if a.device ~= b.device then return a.device end
        return a.title < b.title
    end)
    return out
end

return Configs
