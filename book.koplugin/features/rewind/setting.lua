--[[--
年度回顾设置：
1. 根页「设备」组入口：默认仅在每年 12 月 15 日至次年 1 月 15 日显示；
2. 「统计」设置页开关：可切换始终显示年度回顾入口。

@module koplugin.book.features.rewind.setting
--]]

require("l10n").apply()

local Settings = require("utils.settings")
local _ = require("gettext")

local Setting = {}

Setting.keys = { "always_show" }
Setting.defaults = { always_show = false }

--- 是否在每年 12 月 15 日至次年 1 月 15 日窗口内（含两端）。
---@param now number|nil
---@return boolean
function Setting.inWindow(now)
    local dt = os.date("*t", tonumber(now) or os.time())
    if not dt then return false end
    return (dt.month == 12 and dt.day >= 15) or (dt.month == 1 and dt.day <= 15)
end

--- 当前是否应显示年度回顾入口。
---@param now number|nil
---@return boolean
function Setting.visible(now)
    return Settings.get("features.rewind").always_show == true or Setting.inWindow(now)
end

---@param desktop BookDesktop
---@return BookSettingEntry[]
function Setting.entries(desktop)
    local out = {
        {
            parent = "insight",
            order = 30,
            sections = function()
                local Row = require("ui.themes.widgets.row")
                return { {
                    title = _("年度回顾"),
                    rows = {
                        function(iw)
                            local cfg = Settings.get("features.rewind")
                            local on = cfg.always_show == true
                            return Row.widget({
                                width = iw,
                                icon = "query_stats",
                                title = _("始终显示年度回顾"),
                                subtitle = _("关闭时仅在 12 月 15 日至次年 1 月 15 日显示入口"),
                                toggle = on,
                                callback = function()
                                    cfg.always_show = not on
                                    Settings.save("features.rewind", cfg)
                                    if desktop.settings_overlay then
                                        desktop.settings_overlay:updateView()
                                    end
                                    desktop:updateView()
                                end,
                            })
                        end,
                    },
                } }
            end,
        },
    }

    if Setting.visible() then
        out[#out + 1] = {
            group = "device",
            order = 26,
            id = "rewind",
            row = function(iw)
                return require("ui.themes.widgets.row").widget({
                    width = iw,
                    chevron = true,
                    kind = "action",
                    icon = "query_stats",
                    title = _("年度回顾"),
                    subtitle = _("一年阅读故事卡，可生成分享海报"),
                    callback = function()
                        require("features.rewind").open()
                    end,
                })
            end,
        }
    end

    return out
end

return Setting
