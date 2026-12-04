--[[--
页内下划线标记的样式配置：段评与 X-Ray 共用同一套六项（样式 / 位置 / 灰度 / 透明度 / 粗细 / 长度）。

配置值存在各自 feature 的分区里，键名由调用方用 `keys` 传入：
`{ style, gray, opacity, offset, thick, length, color }`（thick / length / gray / opacity / color 可缺省，缺省不出对应行；resolve 仍要求 gray / opacity 在），含义与取值范围：
- style：dashed 虚线 / solid 实线 / dotted 点状 / wavy 波浪 / double_solid 双实线 / double_dashed 双虚线；
- thick：粗细档位（1–6，1 = 默认粗细）；length：线两端各伸缩的像素（-20–20，负数缩短）；
- offset：相对默认位置的上下微调（像素，-10–10，负数靠近文字）；
- gray：灰度（深浅，0 白–100 黑）；opacity：不透明度（10–100），与底色混合。
- color：线色（`off` 或 COLORS 里的值），只在开启彩色显示时出现、生效，`off` 仍用灰度。

@module koplugin.book.reader.mark_style
--]]

local _ = require("gettext")

local MarkStyle = {}

local STYLES = {
    { value = "dashed", text = _("虚线") },
    { value = "solid", text = _("实线") },
    { value = "dotted", text = _("点状") },
    { value = "wavy", text = _("波浪线") },
    { value = "double_solid", text = _("双实线") },
    { value = "double_dashed", text = _("双虚线") },
}

local COLORS = {
    { value = "off", text = _("跟随灰度") },
    { value = "red", text = _("红"), rgb = 0xC62828 },
    { value = "orange", text = _("橙"), rgb = 0xE65100 },
    { value = "green", text = _("绿"), rgb = 0x2E7D32 },
    { value = "blue", text = _("蓝"), rgb = 0x1565C0 },
    { value = "purple", text = _("紫"), rgb = 0x6A1B9A },
}

--- 彩色显示是否开启（线色只在彩色下可选、生效）。
---@return boolean
local function colorOn()
    local Screen = require("device").screen
    return Screen.isColorEnabled and Screen:isColorEnabled() or false
end

--- 粗细 / 长度的缺省值（键缺省或没存过时用）。
MarkStyle.DEFAULT_THICK = 1
MarkStyle.DEFAULT_LENGTH = 0

---@param conf table
---@param keys table
---@return integer thick 粗细档位
---@return integer length 两端各伸缩像素
function MarkStyle.extras(conf, keys)
    return (keys.thick and conf[keys.thick]) or MarkStyle.DEFAULT_THICK,
        (keys.length and conf[keys.length]) or MarkStyle.DEFAULT_LENGTH
end

--- 线色：选了颜色且开着彩色显示才有值。
---@param conf table
---@param keys table
---@return integer|nil rgb 0xRRGGBB
function MarkStyle.color(conf, keys)
    if not (keys.color and colorOn()) then return nil end
    for _idx, item in ipairs(COLORS) do
        if item.rgb and item.value == conf[keys.color] then return item.rgb end
    end
    return nil
end

--- 把配置换算成 `PageMark` 的 style / gray / alpha / offset / color 五个字段值。
---@param conf table
---@param keys table
---@return string style
---@return integer gray 0（黑）–255（白）
---@return integer alpha 0–255
---@return integer offset
---@return integer|nil color 0xRRGGBB，没选或灰度屏为 nil
function MarkStyle.resolve(conf, keys)
    local gray = math.floor((100 - conf[keys.gray]) * 255 / 100 + 0.5)
    local alpha = math.floor(conf[keys.opacity] * 255 / 100 + 0.5)
    return conf[keys.style], gray, alpha, conf[keys.offset], MarkStyle.color(conf, keys)
end

--- 设置页的行：样式 / 位置 / 灰度 / 透明度，keys 带 thick / length 时再加粗细、长度。
---@param conf table 就地改的配置表
---@param keys table
---@param labels table `{ style, position, position_title, gray, color, opacity, thick, length }`，已翻译的标题（thick / length 只在 keys 带对应键时用）
---@param changed fun() 任一项改完后：落盘并重画
---@return (fun(iw: integer): table)[]
function MarkStyle.rows(conf, keys, labels, changed)
    local Row = require("ui.themes.widgets.row")
    local function percentRow(icon, title, key, min)
        return function(iw)
            return Row.widget({
                width = iw, chevron = true, kind = "nav", icon = icon, title = title,
                status = conf[key] .. "%",
                callback = function()
                    require("ui.themes.widgets.spin"):new{
                        title = title,
                        fields = { { value = conf[key], min = min, max = 100, step = 5,
                            format = function(v) return v .. "%" end } },
                        callback = function(pct)
                            conf[key] = pct
                            changed()
                        end,
                    }:show()
                end,
            })
        end
    end
    local function numberRow(icon, title, key, default, min, max, fmt, spin_title)
        return function(iw)
            local value = conf[key] or default
            return Row.widget({
                width = iw, chevron = true, kind = "nav", icon = icon, title = title,
                status = fmt(value),
                callback = function()
                    require("ui.themes.widgets.spin"):new{
                        title = spin_title or title,
                        fields = { { value = value, min = min, max = max, step = 1, format = fmt } },
                        callback = function(n)
                            conf[key] = n
                            changed()
                        end,
                    }:show()
                end,
            })
        end
    end
    local function plain(v) return tostring(v) end
    local rows = {
        function(iw)
            return Row.choice({
                width = iw, icon = "border_style", title = labels.style,
                items = STYLES, current = conf[keys.style],
                on_select = function(value)
                    conf[keys.style] = value
                    changed()
                end,
            })
        end,
        numberRow("vertical_align_center", labels.position, keys.offset, 0, -10, 10,
            function(v) return string.format("%+d px", v) end, labels.position_title),
    }
    if keys.gray then rows[#rows + 1] = percentRow("contrast", labels.gray, keys.gray, 0) end
    if keys.color and colorOn() then
        rows[#rows + 1] = function(iw)
            return Row.choice({
                width = iw, icon = "palette", title = labels.color,
                items = COLORS, current = conf[keys.color] or "off",
                on_select = function(value)
                    conf[keys.color] = value
                    changed()
                end,
            })
        end
    end
    if keys.opacity then rows[#rows + 1] = percentRow("opacity", labels.opacity, keys.opacity, 10) end
    if keys.thick then
        rows[#rows + 1] = numberRow("line_weight", labels.thick, keys.thick, MarkStyle.DEFAULT_THICK, 1, 6, plain)
    end
    if keys.length then
        rows[#rows + 1] = numberRow("straighten", labels.length, keys.length, MarkStyle.DEFAULT_LENGTH, -20, 20,
            function(v) return string.format("%+d px", v) end)
    end
    return rows
end

return MarkStyle
