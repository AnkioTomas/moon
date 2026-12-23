--[[--
数据源选择：6 个书源 + 置顶的混合模式。
@module tests.desktop.pages.setting.source_spec
--]]

local Assert = require("support.assert")

local source_cfg = { library_mixed = false }
local store_cfg = { zlib_enabled = false, opds_enabled = false }
local active = "wechat"
local saved = {}
local set_active
local enabled = {
    { id = "local", name = "本地" },
    { id = "moon", name = "Moon" },
    { id = "wechat", name = "微信读书" },
    { id = "jdread", name = "京东读书" },
    { id = "copymanga", name = "拷贝漫画" },
    { id = "fanqie", name = "番茄小说" },
}
local enabled_map = {}
for _idx, meta in ipairs(enabled) do enabled_map[meta.id] = true end
local set_enabled_calls = {}
package.preload["utils.settings"] = function()
    return {
        get = function(owner) return owner == "source" and source_cfg or store_cfg end,
        save = function(owner) saved[#saved + 1] = owner end,
        getSource = function() return {} end,
    }
end
local notified = 0
package.preload["source.registry"] = function()
    return {
        activeId = function() return active end,
        listEnabled = function()
            local out = {}
            for _idx, meta in ipairs(enabled) do
                if enabled_map[meta.id] then out[#out + 1] = meta end
            end
            return out
        end,
        list = function() return enabled end,
        isEnabled = function(id) return enabled_map[id] == true end,
        setEnabled = function(id, on)
            if not on and id == active then return false, "不能禁用当前使用的数据源" end
            enabled_map[id] = on
            set_enabled_calls[#set_enabled_calls + 1] = { id, on }
            return true
        end,
        setActive = function(id)
            if id == "copymanga" then return nil, "数据源初始化失败: copymanga" end
            set_active = id; active = id
            return {}
        end,
        meta = function(id)
            for _idx, meta in ipairs(enabled) do
                if meta.id == id then return meta end
            end
            return { id = id, name = id }
        end,
        external = function(id)
            if id == "ext.demo" then
                return { setting = { rows = function() return { function() return { id = "ext-row" } end } end } }
            end
        end,
        notifyChanged = function() notified = notified + 1 end,
    }
end
for _, id in ipairs({ "moon", "wechat", "jdread", "copymanga", "fanqie" }) do
    package.preload["source." .. id .. ".setting"] = function()
        return { rows = function() return { function() return { id = id .. "-row" } end } end }
    end
end
package.preload["source.local.setting"] = function()
    return {
        rowStatus = function() return "ok", true end,
        rows = function() return { function() return { id = "local-dir" } end } end,
    }
end
package.preload["ui/widget/infomessage"] = function() return { new = function(_, o) return o end } end
local broadcasts = {}
package.preload["ui/uimanager"] = function()
    return { show = function() end, broadcastEvent = function(_self, ev) broadcasts[#broadcasts + 1] = ev.name end }
end
package.preload["ui/event"] = function() return { new = function(_self, name) return { name = name } end } end
local Themed = require("support.theme_stubs")
Themed.install()
package.preload["ui.themes.widgets.row"] = function()
    return { widget = function(opts) return opts end }
end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["l10n"] = function() return { apply = function() end } end
package.preload["ffi/util"] = function()
    return { template = function(fmt, a, b) return fmt:gsub("%%1", tostring(a)):gsub("%%2", tostring(b or "")) end }
end
package.preload["store.zlib.setting"] = function() return {} end

package.loaded["desktop.pages.setting.source"] = nil
local Source = require("desktop.pages.setting.source")
local src = Source
local desktop = { updateView = function() end, onEvent = function() end }

Assert.eq(Source.displayName("微信读书"), "微信读书")
source_cfg.library_mixed = true
Assert.eq(Source.displayName("微信读书"), "混合模式")
source_cfg.library_mixed = false

src:pickActive()
local sheet = Themed.last("list")
Assert.eq(sheet.items[1].value, "__mixed__", "混合模式置顶")
Assert.eq(sheet.items[2].value, "local", "本地排第二")
Assert.eq(#sheet.items, 7, "6 源 + 1 混合")
Assert.eq(sheet.items[4].text, "微信读书")
Assert.eq(sheet.current, "wechat")

sheet.on_select("__mixed__")
Assert.eq(saved[#saved], "source")
Assert.is_true(source_cfg.library_mixed)
Assert.eq(notified, 1, "切混合模式广播 SourceChanged")

src:pickActive()
sheet = Themed.last("list")
Assert.eq(sheet.current, "__mixed__", "混合开启时只勾混合")

-- 源建不出来（第三方 new() 抛错）：不关混合、不广播，提示失败原因而不是「已切换」。
local before_notified = notified
sheet.on_select("copymanga")
Assert.is_true(source_cfg.library_mixed, "切换失败不动混合模式")
Assert.eq(notified, before_notified, "切换失败不广播 SourceChanged")
Assert.eq(Themed.last("toast").text, "切换数据源失败：数据源初始化失败: copymanga")

set_active = nil
sheet.on_select("moon")
Assert.eq(saved[#saved], "source")
Assert.eq(set_active, "moon")
Assert.is_false(source_cfg.library_mixed)

package.loaded["desktop.pages.setting.overlay"] = {
    push = function(d, spec)
        d.settings_overlay = { spec = spec, updateView = function() end }
    end,
}
local config = src:configSections{
    desktop = desktop,
    plugin = nil,
}
-- 书库组顶部：多选启用书源；当前活跃源置灰不可关。
Source.pickEnabled(desktop)
local multi = Themed.last("list")
Assert.is_true(multi.multi)
Assert.eq(multi.title, "启用的书源")
Assert.len(multi.items, 6)
local active_item, other_item
for _idx, item in ipairs(multi.items) do
    if item.value == active then active_item = item
    elseif item.value == "fanqie" then other_item = item end
end
Assert.is_true(active_item.checked)
Assert.is_false(active_item.enabled, "当前源不能关")
Assert.eq(active_item.mandatory, "当前")
Assert.is_true(other_item.enabled)
multi.on_toggle("fanqie", false)
Assert.eq(set_enabled_calls[#set_enabled_calls][1], "fanqie")
Assert.is_false(set_enabled_calls[#set_enabled_calls][2])
Assert.is_false(enabled_map.fanqie)

-- 账号页：只剩书源入口；启用改到书库组顶部多选框；书城在桌面分组。
Assert.len(config, 1)
Assert.eq(config[1].title, "书籍来源")
Assert.eq(config[1].rows[1]().title, "本地书籍")
Assert.eq(config[1].rows[1]().icon, "folder", "本地书籍用文件夹图标")
do
    local by_title = {}
    for _idx, row in ipairs(config[1].rows) do
        local w = row()
        by_title[w.title] = w.icon
    end
    Assert.eq(by_title["拷贝漫画"], "photo_library")
    Assert.is_true(by_title["Moon"] ~= "dns", "内置源不能掉回默认 dns")
    Assert.eq(by_title["Moon"], "nightlight")
end

local store = src:storeSections{ desktop = desktop, plugin = nil }
Assert.len(store, 1)
Assert.eq(store[1].title, "书城")
local store_rows = store[1].rows
Assert.eq(store_rows[1]().title, "书城")
Assert.eq(store_rows[2]().title, "跟随当前书源")
Assert.is_true(store_rows[2]().toggle, "默认开启")
Assert.eq(store_rows[2]().subtitle, "非混合时与当前书源一致，混合模式保持上次选择")
Assert.eq(store_rows[#store_rows - 1]().title, "Z-Library")
Assert.eq(store_rows[#store_rows]().title, "OPDS")
-- OPDS：未开启；二级页面里先只有开关一行，开启后才出现目录配置入口。
Assert.eq(store_rows[#store_rows]().status, "未开启")
store_rows[#store_rows]().callback()
local page = desktop.settings_overlay.spec
Assert.eq(page.title, "OPDS")
local opds_rows = page.sections()[1].rows
Assert.len(opds_rows, 1)
Assert.is_false(opds_rows[1]().toggle)
opds_rows[1]().callback()
Assert.eq(saved[#saved], "store")
Assert.is_true(store_cfg.opds_enabled)
Assert.eq(broadcasts[#broadcasts], "StoreChanged")
opds_rows = page.sections()[1].rows
Assert.len(opds_rows, 2)
Assert.is_true(opds_rows[1]().toggle)
Assert.eq(opds_rows[2]().title, "OPDS 目录")
Assert.eq(opds_rows[2]().status, "未配置")
store_cfg.opds_enabled = false

-- 跟随当前书源：关掉只记开关；打开且选择变了才复位书城页。
local applied, reset_n, updates = 0, 0, 0
desktop.store = {
    applyFollow = function() applied = applied + 1; return true end,
    reset = function() reset_n = reset_n + 1 end,
}
local prev_update = desktop.updateView
desktop.updateView = function() updates = updates + 1 end
store_rows[2]().callback()
Assert.is_false(store_cfg.follow_source)
Assert.eq(applied, 0, "关掉不改当前选择")
store_rows[2]().callback()
Assert.is_true(store_cfg.follow_source)
Assert.eq(applied, 1)
Assert.eq(reset_n, 1)
Assert.eq(updates, 1)
desktop.updateView = prev_update
desktop.store = nil

-- 书库组的快捷入口和书城页进的是同一层：开关 + 配置。
local zlib_row = src.storeShortcut(desktop, nil, "zlib")
Assert.eq(zlib_row().title, "Z-Library")
Assert.eq(zlib_row().status, "未开启")
zlib_row().callback()
Assert.eq(desktop.settings_overlay.spec.title, "Z-Library")
Assert.eq(src.storeShortcut(desktop, nil, "opds")().title, "OPDS")

-- 源设置模块：没有文件即没有；模块自身抛错必须冒出来。
Assert.is_nil(src.loadSetting("nosuch"))
package.preload["source.broken.setting"] = function() error("boom") end
Assert.errors(function() src.loadSetting("broken") end, "boom")

-- 第三方源的设置模块来自描述表，不按 source.<id>.setting 找文件。
Assert.eq(src.loadSetting("ext.demo").rows()[1]().id, "ext-row")
enabled[#enabled + 1] = { id = "ext.demo", name = "Demo" }
enabled_map["ext.demo"] = true
local with_ext = src:configSections{ desktop = desktop, plugin = nil }
local found
for _idx, row in ipairs(with_ext[1].rows) do
    if row().title == "Demo" then found = true end
end
Assert.is_true(found)
enabled[#enabled] = nil
enabled_map["ext.demo"] = nil

-- 账号二级页「清理本源全部缓存」（#210）：本地书之外的源有，本地书没有。
local account_rows = src:configSections{ desktop = desktop, plugin = nil }[1].rows
local wechat_row, local_row
for _idx, row_fn in ipairs(account_rows) do
    local opts = row_fn(300)
    if opts.title == "微信读书" then wechat_row = opts
    elseif opts.title == "本地书籍" then local_row = opts end
end
Assert.not_nil(wechat_row)
wechat_row.callback()
local cache_sec
for _idx, sec in ipairs(desktop.settings_overlay.spec.sections()) do
    if sec.title == "缓存" then cache_sec = sec end
end
Assert.not_nil(cache_sec, "非本地源的二级页有缓存分节")
Assert.len(cache_sec.rows, 1)
local cache_opts = cache_sec.rows[1](300)
Assert.eq(cache_opts.title, "清理本源全部缓存")
if local_row then
    local_row.callback()
    for _idx, sec in ipairs(desktop.settings_overlay.spec.sections()) do
        Assert.is_true(sec.title ~= "缓存", "本地书就是文件本身，不附缓存分节")
    end
end

-- 清理流程：逐本走 Store、toast、通知书库刷新。
local cleared, events = {}, {}
desktop.onEvent = function(_self, ev) events[#events + 1] = ev end
local old_db, old_store = package.loaded["book.books_db"], package.loaded["book.store"]
package.loaded["book.books_db"] = {
    stableIdsBySource = function(source_id)
        Assert.eq(source_id, "wechat")
        return { "w1", "w2" }
    end,
}
package.loaded["book.store"] = {
    clearCache = function(source_id, stable_id)
        cleared[#cleared + 1] = source_id .. ":" .. stable_id
        return true
    end,
}
cache_opts.callback()
Assert.eq(Themed.last("confirm").text, "清理《微信读书》的全部缓存？书籍信息、进度与划线保留。")
Themed.last("confirm").ok_callback()
Assert.eq(table.concat(cleared, ","), "wechat:w1,wechat:w2")
Assert.eq(Themed.last("toast").text, "已清理本源缓存")
Assert.eq(events[1], "shelf_changed")

-- 清理结果：按每本 Store.clearCache 的 ok / leftover 汇总，失败不能提示成功。
local ids = { "w1", "w2" }
local results = {}
package.loaded["book.books_db"] = { stableIdsBySource = function() return ids end }
package.loaded["book.store"] = {
    clearCache = function(_source_id, stable_id)
        cleared[#cleared + 1] = stable_id
        local r = results[stable_id] or { true }
        return r[1], r[2]
    end,
}
local function runClear()
    cleared, events = {}, {}
    Source.clearSourceCache("wechat", desktop)
    Assert.eq(#cleared, #ids, "失败也继续清后面的书")
    Assert.eq(events[1], "shelf_changed")
    return Themed.last("toast").text
end
results = { w1 = { true }, w2 = { true } }
Assert.eq(runClear(), "已清理本源缓存", "全部成功")
results = { w1 = { true }, w2 = { true, "partial" } }
Assert.eq(runClear(), "部分缓存文件未能删除", "单本有残留")
results = { w1 = { true }, w2 = { false } }
Assert.eq(runClear(), "部分缓存文件未能删除", "有成有败")
results = { w1 = { false }, w2 = { false } }
Assert.eq(runClear(), "清理缓存失败", "全部失败")
results = { w1 = { false, "partial" }, w2 = { false } }
Assert.eq(runClear(), "清理缓存失败", "全部失败且有残留仍算失败")
ids = { "w1" }
results = { w1 = { false } }
Assert.eq(runClear(), "清理缓存失败", "只有一本且失败")
ids = {}
results = {}
Assert.eq(runClear(), "已清理本源缓存", "本源没有书：边界行为不变")
package.loaded["book.books_db"], package.loaded["book.store"] = old_db, old_store

return true
