--[[--
阅读侧栏的「目录」「阅读字体」页：经 `reader.side_pages` 挂点登记，侧栏不认识快捷面板。
目录借用快捷面板同一个入口弹出的列表；字体页共用一次目录加载，按中文 / 西文借用各自的字体选择器。

@module koplugin.book.features.panel.side_pages
--]]

require("l10n").apply()

local _ = require("gettext")
local Ext = require("utils.extension")

Ext.add("reader.side_pages", {
    id = "toc", order = 20, text = _("目录"), icon = "menu_book",
    available = function() return true end,
    open = function(ui) require("features.panel.actions.reader.toc").run({ ui = ui }) end,
})

--- 字体目录异步加载；回调可能同步（缓存命中），重画推迟到下一 tick。
---@param ctx table
local function load(ctx)
    local state = ctx.state
    local job = require("ui.fonts.catalog").listAsync(function(items)
        state.job, state.items, state.failed = nil, items, items == nil
        require("ui/uimanager"):nextTick(require("ui.guard").wrap("sidebar font", function()
            if ctx.active() then ctx.redraw() end
        end))
    end)
    if not state.items and not state.failed then state.job = job end
end

Ext.add("reader.side_pages", {
    id = "font", order = 30, text = _("阅读字体"), icon = "text_fields", note = _("文档支持时显示"),
    available = function(ui) return require("ui.fonts.reader").supports(ui) end,
    widget = function(ctx)
        local Tabbar = require("ui.themes.widgets.tabbar")
        local Box = require("ui.themes.widgets.box")
        local Text = require("ui.themes.widgets.text")
        local Theme = require("ui.themes")
        local VerticalGroup = require("ui/widget/verticalgroup")
        local state = ctx.state
        state.kind = state.kind or "chinese"
        local mixed = require("utils.settings").get("reader").mixed_fonts == true
        local menu_h = mixed and ctx.height - Tabbar.plainHeight() or ctx.height
        if not state.items and not state.job and not state.failed then load(ctx) end
        local menu
        if state.items then
            menu = ctx.borrow("font_" .. state.kind, function()
                local opts = state.kind == "western"
                    and require("ui.fonts.reader").westernPickerOpts(ctx.ui)
                    or require("features.panel.actions.reader.font").pickerOpts(ctx.ui)
                require("ui.widgets.fontpicker").show(opts, state.items)
            end, menu_h)
        end
        local t = Theme.current()
        local body = menu or Box:new{
            style = { bg = t.color.page }, width = ctx.width, height = menu_h,
            Text.line("body", state.job and _("正在加载字体列表…") or _("字体列表加载失败"), {
                width = ctx.width - Theme.px(t.space.lg) * 2, color = t.color.muted,
            }),
        }
        if not mixed then return body end
        return VerticalGroup:new{
            align = "left",
            Tabbar.plain({
                width = ctx.width,
                active = state.kind,
                tabs = {
                    { id = "chinese", text = _("中文字体"), icon = "text_fields" },
                    { id = "western", text = _("西文字体"), icon = "font_download" },
                },
                on_tab = function(kind)
                    state.kind = kind
                    ctx.redraw()
                end,
            }),
            body,
        }
    end,
    on_close = function(ctx)
        if ctx.state.job then
            ctx.state.job.cancel()
            ctx.state.job = nil
        end
    end,
})
