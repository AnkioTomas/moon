--[[--
Edge 翻译配置键（settings/translate.lua）与设置：挂在阅读分组的「智能」。

@module koplugin.book.features.translate.setting
--]]

local _ = require("gettext")

local Setting = {}

Setting.defaults = {
    edge_translation_enabled = true,
    bilingual_color = "",
    bilingual_scale = 0,
    bilingual_engine = "edge",
    bilingual_unit = "paragraph",
    bilingual_layout = "bilingual",
    translate_languages = { "en", "zh", "ja", "fr", "de", "ko", "es", "ru", "zh_TW" },
}

---@param desktop BookDesktop
---@return BookSettingEntry[]
function Setting.entries(desktop)
    return {
        {
            group = "reader",
            order = 14,
            icon = "translate",
            title = _("翻译"),
            subtitle = _("Edge 翻译与双语对照"),
            page = {
                title = _("翻译"),
                docs = "/manual/reader/smart/translate",
                sections = function()
                    local MoonSettings = require("utils.settings")
                    local Row = require("ui.themes.widgets.row")
                    local translate = MoonSettings.get("features.translate")
                    local on = translate.edge_translation_enabled
                    local rows = {
                        function(iw)
                            return Row.widget({
                                width = iw, chevron = false,
                                kind = "toggle", icon = "translate", title = _("Edge 翻译"),
                                status = on and _("开") or _("关"), status_on = on,
                                callback = function()
                                    translate.edge_translation_enabled = not on
                                    MoonSettings.save("features.translate", translate)
                                    desktop:updateView()
                                end,
                            })
                        end,
                    }
                    if on then
                        rows[#rows + 1] = function(iw)
                            local Languages = require("features.translate.languages")
                            return Row.widget({
                                width = iw, chevron = true,
                                kind = "nav", icon = "translate", title = _("常用翻译语言"),
                                status = require("ffi/util").template(_("%1 种"), #Languages.favoriteCodes()),
                                callback = function()
                                    Languages.openSettingsPicker(require("ui/translator"), desktop)
                                end,
                            })
                        end
                    end
                    local function colorOptions()
                        local options = {
                            { value = "", text = _("跟随原文") },
                            { value = "#333333", text = _("深灰") },
                            { value = "#555555", text = _("灰") },
                            { value = "#777777", text = _("浅灰") },
                        }
                        if require("ui.themes").colorful() then
                            options[#options + 1] = { value = "theme", text = _("主题色") }
                        end
                        return options
                    end
                    local scales = { { value = 0, text = _("跟随原文") } }
                    for _idx, pct in ipairs({ 80, 90, 100, 110 }) do scales[#scales + 1] = { value = pct, text = pct .. "%" } end
                    local function choice(icon, title, key, items)
                        return function(iw)
                            return Row.choice({
                                width = iw, icon = icon, title = title, items = items, current = translate[key],
                                on_select = function(value)
                                    translate[key] = value
                                    MoonSettings.save("features.translate", translate)
                                    desktop:updateView()
                                end,
                            })
                        end
                    end
                    local bilingual = {
                        choice("palette", _("译文颜色"), "bilingual_color", colorOptions()),
                        choice("format_size", _("译文字号"), "bilingual_scale", scales),
                    }
                    return { { title = _("翻译"), rows = rows }, { title = _("对照翻译"), rows = bilingual } }
                end,
            },
        },
    }
end

return Setting
