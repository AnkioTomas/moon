--[[--
排版混搭：给排版文档（CREngine）叠加内置 CSS，不改书籍文件、不写 sidecar。

每个维度（段落 / 行距 / 对齐 / 标题 / 引用，见 styles.lua）独立选一项，全局生效（settings/typeset.lua，值 `off` = 不改）。
CSS 经 hook `document.setStyleSheet` 的 appended 参数叠加，排在用户样式微调之前，用户自己的微调优先。
改选择时对开着的书发 ApplyStyleSheet 重排。

@module koplugin.book.features.typeset
--]]

require("l10n").apply()

local _ = require("gettext")
local MoonSettings = require("utils.settings")
local Groups = require("features.typeset.styles")
local Presets = require("features.typeset.presets")

local Typeset = {}

--- 各维度当前选项的 CSS 拼接；一项都没选返回 nil。
---@return string|nil
function Typeset.css()
    local saved = MoonSettings.get("features.typeset")
    local parts = {}
    for _idx, group in ipairs(Groups) do
        for _jdx, dim in ipairs(group.dimensions) do
            for _kdx, option in ipairs(dim.options) do
                if option.css and option.value == saved[dim.key] then parts[#parts + 1] = option.css end
            end
        end
    end
    return #parts > 0 and table.concat(parts) or nil
end

--- 有任何维度被改动。
---@return boolean
function Typeset.active()
    return Typeset.css() ~= nil
end

---@param plugin BookPlugin
function Typeset.onCreate(plugin)
    local ui = plugin.ui
    local document = ui and ui.document
    if not (ui and ui.rolling and document) or ui._book_typeset then return end
    local original = document.setStyleSheet
    local function hook(doc, file, appended)
        local css = Typeset.css()
        if css then appended = css .. "\n" .. (appended or "") end
        return original(doc, file, appended)
    end
    document.setStyleSheet = hook
    ui._book_typeset = { original = original, hook = hook }
end

local dirty = false

--- 改一个维度的选择：只落盘，重排等 `flush`（整本书重排很慢，连改几项只排一次）。
---@param key string
---@param value string
function Typeset.set(key, value)
    MoonSettings.get("features.typeset")[key] = value
    MoonSettings.save("features.typeset")
    dirty = true
end

--- 有未应用的改动就对开着的排版书重排一次。
function Typeset.flush()
    if not dirty then return end
    dirty = false
    Typeset.apply()
end

--- 整套套用预设（先全部还原再设预设值）；`nil` = 全部还原成保持原样。
---@param preset BookTypesetPreset|nil
function Typeset.reset(preset)
    local saved = MoonSettings.get("features.typeset")
    for _idx, group in ipairs(Groups) do
        for _jdx, dim in ipairs(group.dimensions) do
            saved[dim.key] = preset and preset.values[dim.key] or "off"
        end
    end
    MoonSettings.save("features.typeset")
    dirty = true
    Typeset.flush()
end

--- 当前各维度恰好等于某个预设时返回它。
---@return BookTypesetPreset|nil
function Typeset.currentPreset()
    local saved = MoonSettings.get("features.typeset")
    for _idx, preset in ipairs(Presets) do
        local same = true
        for _jdx, group in ipairs(Groups) do
            for _kdx, dim in ipairs(group.dimensions) do
                if (saved[dim.key] or "off") ~= (preset.values[dim.key] or "off") then same = false end
            end
        end
        if same then return preset end
    end
    return nil
end

--- 切到下一个预设（保持原样 → 各预设 → 保持原样；当前是自定义则从第一个预设开始），返回新预设名（nil = 保持原样）。
---@return string|nil name
function Typeset.nextPreset()
    local current = Typeset.currentPreset()
    local nextone = Presets[1]
    if current then
        for idx, preset in ipairs(Presets) do
            if preset == current then nextone = Presets[idx + 1] end
        end
    elseif not Typeset.active() then
        nextone = Presets[1]
    end
    Typeset.reset(nextone)
    return nextone and nextone.name
end

function Typeset.apply()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    if ui and ui._book_typeset and not ui.tearing_down then
        ui:handleEvent(require("ui/event"):new("ApplyStyleSheet"))
    end
end

--- 排版选项列表（预设 + 各分组 + 说明），弹窗和侧栏共用；格式见 ui.themes.widgets.settings。
---@return table[]
function Typeset.items()
    local _ = require("gettext")
    local saved = MoonSettings.get("features.typeset")
    local presets = { { value = "off", text = _("保持原样") } }
    for _idx, preset in ipairs(Presets) do presets[#presets + 1] = { value = preset.id, text = preset.name } end
    local current = Typeset.currentPreset()
    local items = { {
        title = _("预设"), items = presets,
        current = current and current.id or (not Typeset.active() and "off" or nil),
        on_select = function(value)
            for _idx, preset in ipairs(Presets) do
                if preset.id == value then Typeset.reset(preset) return end
            end
            Typeset.reset()
        end,
    } }
    for _idx, group in ipairs(Groups) do
        items[#items + 1] = { group = group.title }
        for _jdx, dim in ipairs(group.dimensions) do
            items[#items + 1] = {
                title = dim.title, items = dim.options, current = saved[dim.key] or "off",
                on_select = function(value) Typeset.set(dim.key, value) end,
            }
        end
    end
    items[#items + 1] = { note = _("只改显示，不改书籍文件；你在样式微调里的设置优先") }
    return items
end

--- 弹窗：分组列表，改完只落盘，关窗时重排一次。
function Typeset.show()
    local _ = require("gettext")
    require("ui.themes.widgets.settings"):new{
        title = _("排版"), anchor = "top", close_callback = Typeset.flush,
        items = Typeset.items,
        buttons = function(page)
            return {
                { text = _("还原"), callback = function() Typeset.reset() page:updateView() end },
                { text = _("完成"), variant = "primary", callback = function() page:close() end },
            }
        end,
    }:show()
end

-- 侧栏页：分组分页的选项列表；只落盘，关侧栏时统一重排一次
require("utils.extension").add("reader.side_pages", {
    id = "typeset", order = 35, text = _("排版"), icon = "format_line_spacing", note = _("排版文档时显示"),
    available = function(ui) return ui.rolling ~= nil end,
    widget = function(ctx)
        local widget, shown = require("ui.themes.widgets.sections").widget({
            width = ctx.width, height = ctx.height, page = ctx.state.page, range = ctx.range,
            on_page = function(p) ctx.state.page = p; ctx.redraw() end,
            sections = require("ui.themes.widgets.settings").sections(Typeset.items(), ctx.redraw),
        })
        ctx.state.page = shown
        return widget
    end,
    on_close = Typeset.flush,
})

Typeset.events = {
    CloseDocument = function(plugin)
        local ui = plugin.ui
        local state = ui and ui._book_typeset
        if not state then return end
        if ui.document.setStyleSheet == state.hook then ui.document.setStyleSheet = state.original end
        ui._book_typeset = nil
    end,
}

return Typeset
