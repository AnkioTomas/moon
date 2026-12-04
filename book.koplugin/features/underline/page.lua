--[[-- 正文横线设置项。
@module koplugin.book.features.underline.page
--]]

local UIManager = require("ui/uimanager")
local Row = require("ui.themes.widgets.row")
local MarkStyle = require("reader.mark_style")
local Underline = require("features.underline")
local _ = require("gettext")

local Page = {}

local MODES = {
    { value = "full", text = _("整行") },
    { value = "text", text = _("仅文字") },
}

---@param desktop table
---@return table[]
function Page.sections(desktop)
    local settings = Underline.config()
    local function repaint()
        Underline.save()
        desktop:updateView()
        UIManager:setDirty(desktop, "full")
    end
    local function choice(opts)
        return function(iw)
            opts.width = iw
            opts.on_select = function(value)
                settings[opts.key] = value
                repaint()
            end
            opts.current = settings[opts.key]
            return Row.choice(opts)
        end
    end
    local function toggle(opts)
        return function(iw)
            local on = settings[opts.key]
            return Row.widget({
                width = iw, chevron = false, kind = "toggle", icon = opts.icon,
                title = opts.title, subtitle = opts.subtitle,
                status = on and _("开") or _("关"), status_on = on,
                callback = function()
                    settings[opts.key] = not on
                    repaint()
                end,
            })
        end
    end

    local rows = {
        toggle({ key = "enabled", icon = "format_underlined", title = _("启用正文横线"),
            subtitle = _("每个文字行下画一条线；PDF 等固定版面不支持") }),
    }
    if not settings.enabled then return { { title = _("正文横线"), rows = rows } } end
    -- 线型 / 位置 / 粗细 / 长度与 X-Ray、段评共用同一组设置行
    local shared = MarkStyle.rows(settings, {
        style = "style", offset = "line_position", thick = "line_width_level", length = "line_length_adjust", color = "line_color",
    }, {
        style = _("线型"), color = _("颜色"), position = _("位置"), position_title = _("位置（负数上移）"),
        thick = _("粗细"), length = _("长度微调（负数缩短）"),
    }, repaint)
    for _idx, row in ipairs(shared) do rows[#rows + 1] = row end
    rows[#rows + 1] = choice({ key = "line_mode", icon = "width", title = _("范围"), items = MODES })
    rows[#rows + 1] = function(iw)
        return Row.widget({
            width = iw, chevron = true, kind = "nav", icon = "contrast", title = _("深浅"),
            subtitle = _("负数更浅"), status = tostring(settings.line_darkness),
            callback = function()
                require("ui.themes.widgets.spin"):new{
                    title = _("深浅"),
                    fields = { { value = settings.line_darkness, min = -10, max = 0, step = 1 } },
                    callback = function(n)
                        settings.line_darkness = n
                        repaint()
                    end,
                }:show()
            end,
        })
    end
    rows[#rows + 1] = toggle({ key = "include_headings", icon = "title", title = _("标题也画线") })
    return { { title = _("正文横线"), rows = rows } }
end

return Page
