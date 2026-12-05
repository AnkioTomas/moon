--[[-- 首页设置：是否在底栏显示首页、组件并排组合。组合规则在 desktop/pages/home/layout.lua（Layout.cleanGroups）。
@module koplugin.book.desktop.pages.setting.home
--]]

local Row = require("ui.themes.widgets.row")
local Settings = require("utils.settings")
local Layout = require("desktop.pages.home.layout")
local Registry = require("desktop.pages.home.registry")
local _ = require("gettext")

---@class BookSettingsHome
local HomeSettings = {}

local function labels()
    local out = {}
    for _idx, comp in ipairs(Registry.list()) do out[comp.id] = comp.label or comp.id end
    return out
end

local function groups()
    local home = Settings.get("desktop.pages.home")
    home.home_rows = Layout.cleanGroups(home.home_rows)
    return home.home_rows
end

--- 勾选 ≥2 个尚未组合的组件，关窗时存成一组。
---@param desktop table
local function create(desktop)
    local list = groups()
    local used = {}
    for _idx, group in ipairs(list) do
        for _j, id in ipairs(group) do used[id] = true end
    end
    local names, picked, items = labels(), {}, {}
    for _idx, comp in ipairs(Registry.list()) do
        if not used[comp.id] then
            items[#items + 1] = {
                id = comp.id, text = names[comp.id], checked = false,
                callback = function(checked) picked[comp.id] = checked or nil end,
            }
        end
    end
    require("ui.themes.widgets.list"):new{
        title = _("选择要并排的组件"), centered = true, multi = true, items = items,
        close_callback = function()
            local ids = {}
            for _idx, item in ipairs(items) do
                if picked[item.id] then ids[#ids + 1] = item.id end
            end
            if #ids >= 2 then
                list[#list + 1] = ids
                Settings.save("desktop.pages.home")
            elseif #ids == 1 then
                require("ui.themes.widgets.toast"):new{ text = _("至少选两个组件"), timeout = 2 }:show()
            end
            desktop:updateView()
        end,
    }:show()
end

---@param desktop table
---@return table[]
function HomeSettings:sections(desktop)
    local rows = {
        function(iw)
            local desk = Settings.get("desktop")
            local enabled = desk.home_enabled ~= false
            return Row.widget({
                width = iw, icon = "home", title = _("显示首页"),
                subtitle = _("关闭后底栏不再显示首页，启动进入图书馆"),
                toggle = enabled,
                callback = function()
                    desk.home_enabled = not enabled
                    Settings.save("desktop")
                    desktop:updateView()
                end,
            })
        end,
    }
    local combos = {}
    local names = labels()
    for i, group in ipairs(groups()) do
        local parts = {}
        for _idx, id in ipairs(group) do parts[#parts + 1] = names[id] or id end
        combos[#combos + 1] = function(iw)
            return Row.widget({
                width = iw, title = table.concat(parts, " ＋ "), subtitle = _("点按解散这一组"),
                callback = function()
                    require("ui.themes.widgets.confirm"):new{
                        text = _("解散这个并排组合？"), ok_text = _("解散"),
                        ok_callback = function()
                            local list = groups()
                            table.remove(list, i)
                            Settings.save("desktop.pages.home")
                            desktop:updateView()
                        end,
                    }:show()
                end,
            })
        end
    end
    combos[#combos + 1] = function(iw)
        return Row.widget({
            width = iw, title = _("新建并排组合…"),
            subtitle = _("同一页的组件合成一行，宽度均分"),
            chevron = true,
            callback = function() create(desktop) end,
        })
    end
    return {
        { title = _("首页"), rows = rows },
        { title = _("并排组合"), rows = combos },
    }
end

return HomeSettings
