--[[--
主体：阅读统计三卡。

@module koplugin.book.desktop.pages.home.stats
--]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local Common = require("desktop.detail.common")
local MoonSettings = require("utils.settings")
local Theme = require("ui.themes")
local _ = require("gettext")
local T = require("ffi/util").template

---@class BookHomeStats : BookHomeComponent
local M = {
    id = "stats",
    label = _("阅读统计"),
    icon = "insights",
    category = "stats",
    hint = _("今日页数与阅读时长"),
}
setmetatable(M, require("desktop.pages.home.base"))
M.__index = M


local Catalog = require("book.catalog")
local StatsData = require("desktop.pages.home.stats_data")

--- 按展示范围汇总首页三卡指标（混合模式跨已启用源；日表走 stats_data memo）。
---@param ctx table
---@return table
local function summarize(ctx)
    local summary, daily = StatsData.summary(ctx)
    local today_ymd = os.date("%Y-%m-%d")
    local today_seconds, today_pages = 0, 0
    for i, row in ipairs(daily) do
        if row.ymd == today_ymd then
            today_seconds = tonumber(row.seconds) or 0
            today_pages = tonumber(row.pages) or 0
            break
        end
    end
    return {
        today_pages_text = T(_("%1页"), today_pages),
        total_text = Catalog.formatTotal(summary.total_seconds),
        today_text = Catalog.formatDuration(today_seconds),
    }
end


--- 三张卡的文案（数值、说明）。
---@param ctx table
---@return string[][]
local function cards(ctx)
    local stats = StatsData.scope(ctx) and summarize(ctx) or {}
    return {
        { stats.today_pages_text or "—", _("今日阅读页") },
        { stats.today_text or "—", _("今日阅读分钟") },
        { stats.total_text or "—", _("总阅读分钟") },
    }
end

---@return number
local function opacity()
    return MoonSettings.get("desktop.pages.home").home_stats_opacity
end
M.opacity = opacity

--- 编辑态设置表单：卡片底色不透明度。
---@param desktop BookDesktop
function M:showSettings(desktop)
    require("ui.themes.widgets.settings"):new{
        title = M.label,
        items = function(page)
            return { {
                title = _("卡片底色不透明度"), icon = "opacity", chevron = true, status = opacity() .. "%",
                callback = function()
                    require("ui.themes.widgets.spin"):new{
                        title = _("卡片底色不透明度（%）"),
                        fields = { { value = opacity(), min = 0, max = 100, step = 10 } },
                        callback = function(value)
                            local home = MoonSettings.get("desktop.pages.home")
                            home.home_stats_opacity = value
                            MoonSettings.save("desktop.pages.home", home)
                            desktop:onEvent("home_refresh")
                            page:updateView()
                        end,
                    }:show()
                    return false
                end,
            } }
        end,
    }:show()
end

--- 三张卡里最长的那张（「99小时59分钟」）在真实卡宽下的高度。窄探针会少算换行。
---@param _ctx table|nil
---@param opts table|nil
---@return BookHomeHeightSpec
function M:heightRange(_ctx, opts)
    local w = opts and opts.width or Theme.px(300)
    local gap = Theme.px(Theme.current().space.sm)
    local card_w = math.max(1, math.floor((w - gap * 2) / 3))
    local _card, h = Common.kpiCard(card_w, "99小时59分钟", "总阅读分钟")
    return { height = h }
end

--- 从所属源的本地阅读统计构建今日页数、今日时长和总时长卡片。
---@return table
function M:createWidget()
    local w, h = self.opts.width, self.opts.height
    local gap = Theme.px(Theme.current().space.sm)
    local items = cards(self.ctx)
    local card_w = math.floor((w - gap * (#items - 1)) / #items)
    local row = HorizontalGroup:new{ align = "center" }
    local key = {}
    for i, item in ipairs(items) do
        if i > 1 then row[#row + 1] = HorizontalSpan:new{ width = gap } end
        row[#row + 1] = (Common.kpiCard(card_w, item[1], item[2], opacity()))
        key[i] = item[1]
    end
    self.key = table.concat(key, "\31")
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, row }
end

--- 统计同步落库后重读；数值全未变时不重建（墨水屏每次 dirty 都是一次真实刷新）。
---@param event string|table 父组件转发的事件名称或事件对象
function M:onEvent(event)
    if event ~= "stats_changed" or not self.slot then return end
    local key = {}
    for i, item in ipairs(cards(self.ctx)) do key[i] = item[1] end
    if table.concat(key, "\31") ~= self.key then self:refresh() end
end

return M
