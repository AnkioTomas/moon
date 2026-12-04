--[[--
X-Ray 配置键（settings/xray.lua）与设置：挂在阅读分组的「智能」。

@module koplugin.book.features.xray.setting
--]]

local MarkStyle = require("reader.mark_style")
local _ = require("gettext")

local Setting = {}

-- book_xray_quality：save 节约 / standard 标准 / high 高质量。
-- 画线六项（样式 / 灰度 / 透明度 / 位置 / 粗细 / 长度）含义见 reader/mark_style.lua。
Setting.KEYS = {
    style = "book_xray_mark_style", gray = "book_xray_mark_gray",
    opacity = "book_xray_mark_opacity", offset = "book_xray_mark_offset",
    thick = "book_xray_mark_thick", length = "book_xray_mark_length", color = "book_xray_mark_color",
}
Setting.defaults = {
    book_xray_enabled = true,
    book_xray_show_marks = false,
    book_xray_auto = false,
    book_xray_events = false,
    book_xray_quality = "standard",
    book_xray_mark_style = "dashed",
    book_xray_mark_gray = 73,
    book_xray_mark_color = "off",
    book_xray_mark_opacity = 100,
    book_xray_mark_offset = 0,
    book_xray_mark_thick = 1,
    book_xray_mark_length = 0,
}

--- 事件（情节线）是否开启：默认关，关闭时不识别、不入库、不显示事件页签。
---@return boolean
function Setting.eventsEnabled()
    local xray = require("utils.settings").get("features.xray")
    return xray.book_xray_enabled and xray.book_xray_events == true
end

local QUALITY_ITEMS = {
    { value = "save", text = _("节约") },
    { value = "standard", text = _("标准") },
    { value = "high", text = _("高质量") },
}

--- 画线开关变了：作废标注缓存并重画打开中的阅读页。
local function refreshMarks()
    require("features.xray.marks").invalidate()
    local ui = require("apps/reader/readerui").instance
    if ui and ui.dialog then require("ui/uimanager"):setDirty(ui.dialog, "ui") end
end

---@param desktop BookDesktop
---@return BookSettingEntry[]
function Setting.entries(desktop)
    return {
        {
            group = "reader",
            order = 13,
            icon = "person_search",
            title = _("X-Ray"),
            subtitle = _("人物、地点与专有名词的识别"),
            page = {
                title = _("X-Ray"),
                docs = "/manual/reader/smart/xray",
                sections = function()
                    local MoonSettings = require("utils.settings")
                    local Row = require("ui.themes.widgets.row")
                    local xray = MoonSettings.get("features.xray")
                    local on, marks_on = xray.book_xray_enabled, xray.book_xray_show_marks
                    local function save()
                        MoonSettings.save("features.xray", xray)
                        desktop:updateView()
                    end
                    local rows = {
                        function(iw)
                            return Row.widget({
                                width = iw, chevron = false,
                                kind = "toggle", icon = "person_search", title = _("X-Ray 功能"),
                                status = on and _("开") or _("关"), status_on = on,
                                callback = function()
                                    xray.book_xray_enabled = not on
                                    require("features.xray.marks").invalidate()
                                    save()
                                end,
                            })
                        end,
                        function(iw)
                            local auto = xray.book_xray_auto
                            return Row.widget({
                                width = iw, chevron = false,
                                kind = "toggle", icon = "auto_mode", title = _("X-Ray 自动识别"),
                                subtitle = _("翻到新章自动识别本章人物，读过大半再带上下一章；有网才跑，会消耗 AI 额度"),
                                status = (on and auto) and _("开") or _("关"),
                                status_on = on and auto,
                                callback = function()
                                    if not on then return end
                                    xray.book_xray_auto = not auto
                                    save()
                                end,
                            })
                        end,
                        function(iw)
                            local ev = xray.book_xray_events
                            return Row.widget({
                                width = iw, chevron = false,
                                kind = "toggle", icon = "timeline", title = _("X-Ray 事件"),
                                subtitle = _("默认关闭；开启后识别时一并梳理情节线并支持自动更新，会多消耗 AI 额度；事件不画线"),
                                status = (on and ev) and _("开") or _("关"),
                                status_on = on and ev,
                                callback = function()
                                    if not on then return end
                                    xray.book_xray_events = not ev
                                    save()
                                end,
                            })
                        end,
                        function(iw)
                            local quality = xray.book_xray_quality
                            if quality ~= "save" and quality ~= "high" then quality = "standard" end
                            return Row.choice({
                                width = iw, icon = "savings", title = _("X-Ray 识别档位"),
                                subtitle = _("节约：只看当前页；标准：带本章前文与前 5 章摘要；高质量：前 10 章摘要，实体更多"),
                                items = QUALITY_ITEMS, current = quality,
                                on_select = function(value)
                                    xray.book_xray_quality = value
                                    save()
                                end,
                            })
                        end,
                    }
                    local mark_rows = {
                        function(iw)
                            return Row.widget({
                                width = iw, chevron = false,
                                kind = "toggle", icon = "format_underlined", title = _("X-Ray 实体画线"),
                                subtitle = _("默认关闭；也可在阅读快捷面板里随时开关，点标记查看详情"),
                                status = (on and marks_on) and _("开") or _("关"),
                                status_on = on and marks_on,
                                callback = function()
                                    if not on then return end
                                    xray.book_xray_show_marks = not marks_on
                                    refreshMarks()
                                    save()
                                end,
                            })
                        end,
                    }
                    for _idx, row in ipairs(MarkStyle.rows(xray, Setting.KEYS, {
                        style = _("X-Ray 下划线样式"),
                        position = _("X-Ray 下划线位置"),
                        position_title = _("X-Ray 下划线位置（负数靠近文字）"),
                        gray = _("X-Ray 下划线灰度"),
                        color = _("X-Ray 下划线颜色"),
                        opacity = _("X-Ray 下划线透明度"),
                        thick = _("X-Ray 下划线粗细"),
                        length = _("X-Ray 下划线长度微调（负数缩短）"),
                    }, function()
                        local ui = require("apps/reader/readerui").instance
                        if ui and ui.dialog then require("ui/uimanager"):setDirty(ui.dialog, "ui") end
                        save()
                    end)) do
                        mark_rows[#mark_rows + 1] = row
                    end
                    local sections = {
                        { title = _("识别"), rows = rows },
                        { title = _("画线"), rows = mark_rows },
                    }
                    -- 根上的「智能」跟着 AI 阅读助手走。助手停用后，接口设置留在这里。
                    if not require("desktop.pages.setting.ai").assistantOn() then
                        sections[#sections + 1] = {
                            title = _("AI"),
                            rows = require("desktop.pages.setting.ai"):rows(desktop),
                        }
                    end
                    return sections
                end,
            },
        },
    }
end

return Setting
