--[[-- 书城：来源切换、默认不加载、搜索与分页离线用例。 @module tests.desktop.pages.store_spec --]]

local Assert = require("support.assert")

local build_opts
local search_apply
local remembered
package.preload["desktop.pages.library"] = function()
    local Library = {}
    Library.__index = Library
    function Library:new(opts)
        opts = opts or {}
        return setmetatable({
            desktop = opts.desktop or opts[1],
            page_size = 2,
        }, Library)
    end
    function Library:build(_ctx, _state, opts)
        build_opts = opts
        return { books = _state.books, opts = opts }
    end
    function Library:showSearch(apply)
        search_apply = apply
    end
    function Library.chipHeight() return 0 end
    function Library.gridMetrics()
        return { page_size = 2 }
    end
    return Library
end
package.preload["book.store"] = function()
    return { rememberMany = function(books) remembered = books end }
end
package.preload["ui/uimanager"] = function()
    return { nextTick = function() end }
end
package.preload["device"] = function()
    return {
        screen = {
            getWidth = function() return 600 end,
            getHeight = function() return 800 end,
        },
    }
end
package.preload["gettext"] = function()
    return function(value) return value end
end

local saved = 0
local store_settings = { enabled = true, zlib_enabled = true, opds_enabled = false, provider = "" }
local source_settings = { library_mixed = false }
package.preload["utils.settings"] = function()
    return {
        get = function(name)
            if name == "source" then return source_settings end
            return store_settings
        end,
        save = function() saved = saved + 1 end,
    }
end
local source_searches = {}
local searchable = {
    id = "wechat",
    searchAsync = function(_, keyword, cb)
        source_searches[#source_searches + 1] = keyword
        cb({ data = { { source_id = "wechat", stable_id = "w1", title = "书" } } })
        return { cancel = function() end }
    end,
}
local active_id = nil
local browse_only
package.preload["source.registry"] = function()
    return {
        listEnabled = function()
            local list = { { id = "local", name = "本地" }, { id = "wechat", name = "微信读书" } }
            if browse_only then list[#list + 1] = { id = "18ta", name = "爱看书" } end
            return list
        end,
        resolve = function(id)
            if id == "wechat" then return searchable end
            return id == "18ta" and browse_only or {}
        end,
        activeId = function() return active_id end,
    }
end
local picker
package.preload["ui.themes.widgets.list"] = function()
    return { new = function(_, opts) picker = opts; return { show = function() end } end }
end
package.preload["ui.themes"] = function() return { px = function(n) return n end } end

local requests = 0
local request_opts
package.preload["store.zlib"] = function()
    return {
        listStoreAsync = function(_, opts, cb)
            requests = requests + 1
            request_opts = opts
            local books = {}
            for i = 1, 205 do books[i] = { stable_id = tostring(i), source_id = "zlib" } end
            cb({ data = books, count = 999 })
            return { cancel = function() end }
        end,
    }
end

-- 数据获取层缓存用透传假实现顶掉：本文件只验书城页的调用与状态，缓存本体在 store_cache_spec 覆盖。
package.preload["source.store_cache"] = function()
    return {
        browse = function(_source_id, browser, opts, cb) return browser:browseAsync(opts, cb) end,
        search = function(_source_id, searcher, keyword, cb) return searcher:searchAsync(keyword, cb) end,
    }
end

local Store = require("desktop.pages.store")
local view_updates = 0
local desktop = {
    filter = { category = "历史" },
    tab = "store",
    dimen = { w = 600, h = 800 },
    contentHeight = function() return 716 end,
    updateView = function() view_updates = view_updates + 1 end,
    ctx = function(self) return { desktop = self } end,
}
desktop.library = require("desktop.pages.library"):new{ desktop = desktop }
local store = Store:new{ desktop = desktop, name = "store" }
Assert.eq(store.name, "store")
Assert.eq(store.desktop, desktop)
desktop.store = store

-- 复用图书馆网格，工具栏只允许搜索。
store:build({ desktop = desktop }, {}, {})
Assert.is_true(build_opts.search_only)
Assert.is_false(build_opts.show_status)
Assert.is_true(type(build_opts.on_search) == "function")
Assert.is_nil(build_opts.on_clear)
Assert.eq(build_opts.empty_text, "点击搜索按钮查找书籍")
Assert.eq(build_opts.provider.text, "Z站")

-- 来源 = 启用的书城后端 + 带 searchAsync 的启用书源（local 没有就不列）。
local providers = Store.providers()
Assert.len(providers, 2)
Assert.eq(providers[1].id, "zlib")
Assert.eq(providers[2].id, "wechat")

-- 非混合：当前活跃源可搜时排到最前，默认也选它。
active_id = "wechat"
providers = Store.providers()
Assert.eq(providers[1].id, "wechat")
Assert.eq(providers[2].id, "zlib")
store.provider_id = nil
Assert.eq(store:provider().id, "wechat")
active_id = nil
store.provider_id = store_settings.provider

-- 只浏览的源也要进入书城，切过去清掉不支持的搜索，不能显示死搜索按钮。
local browse_opts
browse_only = {
    browseAsync = function(_self, opts, cb)
        browse_opts = opts
        cb({ data = { { source_id = "18ta", stable_id = "1" } }, groups = {} })
        return { cancel = function() end }
    end,
}
Assert.len(Store.providers(), 3)
active_id = "18ta"
Assert.eq(Store.providers()[1].id, "18ta")
active_id = nil
store:build({ desktop = desktop }, {}, {})
store.search = "旧关键词"
build_opts.provider.on_pick({})
picker.items[3].callback()
Assert.eq(store.provider_id, "18ta")
Assert.is_nil(store.search)
store:build({ desktop = desktop }, {}, {})
Assert.is_nil(build_opts.on_search)
store:fetch()
Assert.eq(browse_opts.limit, 60)
Assert.eq(store.books[1].source_id, "18ta")
browse_only = nil
store.provider_id, store_settings.provider = "", ""
store:reset()
saved, view_updates = 0, 0
store:build({ desktop = desktop }, {}, {})

-- 混合：记住的优先，否则 Z站，再否则第一个。
source_settings.library_mixed = true
store.provider_id = nil
Assert.eq(store:provider().id, "zlib")
store.provider_id = "wechat"
Assert.eq(store:provider().id, "wechat")
source_settings.library_mixed = false
store.provider_id = store_settings.provider

-- 总开关关闭：没有任何来源，底栏不显示书城。
store_settings.enabled = false
Assert.len(Store.providers(), 0)
store_settings.enabled = true

-- 只能搜索的来源：没搜索词不发请求，只给空页。
store.provider_id = "wechat"
store:updateView()
Assert.eq(requests, 0)
Assert.len(source_searches, 0)
Assert.len(store.state.books, 0)
store.provider_id = store_settings.provider
store.state = nil

-- 搜索由本页接管：留在 store tab、回第一页并丢弃旧结果。
build_opts.on_search()
Assert.is_true(type(search_apply) == "function")
search_apply("Lua")
Assert.eq(store.search, "Lua")
Assert.eq(desktop.filter.category, "历史")
Assert.eq(store.page, 1)
Assert.is_nil(store.state)
Assert.eq(view_updates, 1)

search_apply("")
Assert.is_nil(store.search)
Assert.eq(view_updates, 2)

-- 切来源：记住选择、保留搜索词、对新来源重搜。
store.search = "Lua"
build_opts.provider.on_pick({})
picker.items[2].callback()
Assert.eq(store.provider_id, "wechat")
Assert.eq(store_settings.provider, "wechat")
Assert.eq(saved, 1)
Assert.eq(store.search, "Lua")
Assert.is_nil(store.state)
store:fetch()
Assert.eq(source_searches[1], "Lua")
Assert.eq(store.books[1].stable_id, "w1")
Assert.eq(requests, 0)
picker.items[1].callback()
store.search = nil

-- 后端固定只请求第一页最多 200 本，后续页在内存中切片；不依赖当前源。
desktop.source = { id = "wechat" }
desktop.source_generation = 1
desktop.tab = "store"
store.page = 1
store:fetch()
Assert.eq(request_opts.page, 1)
Assert.eq(request_opts.page_size, 200)
Assert.eq(requests, 1)
Assert.len(store.books, 200)
Assert.len(remembered, 200)
Assert.eq(store.total, 200)
Assert.len(store.state.books, 2)
Assert.eq(store.state.books[1].stable_id, "1")

store:gotoPage(2)
Assert.eq(requests, 1)
Assert.eq(store.page, 2)
Assert.len(store.state.books, 2)
Assert.eq(store.state.books[1].stable_id, "3")
store:onEvent("swipe", { direction = "east" })
Assert.eq(store.page, 1)
store:onEvent("swipe", { direction = "west" })
Assert.eq(store.page, 2)

store.state = nil
local page = store:updateView()
Assert.eq(requests, 1)
Assert.eq(page.books[1].stable_id, "3")

Assert.eq(store:syncPageSize(), 2)
Assert.eq(store.page_size, 2)

store:applySearch("Lua")
store:fetch()
Assert.eq(requests, 2)
Assert.eq(request_opts.search, "Lua")
store:applySearch("")
Assert.is_nil(store.search)
store:build({ desktop = desktop }, {}, {})
-- zlib 没有导航项，不出现「上级」。
Assert.is_nil(build_opts.on_back)

-- OPDS：同一页类换后端；导航项下钻压栈、书进详情、「上级」出栈，请求带栈顶 feed。
local opds_requests = {}
package.preload["store.opds"] = function()
    return {
        listStoreAsync = function(_, opts, cb)
            opds_requests[#opds_requests + 1] = opts
            cb({ data = {
                { title = "新书", feed = "http://nas/opds/new" },
                { source_id = "opds", stable_id = "b1", title = "书" },
            }, count = 2 })
            return { cancel = function() end }
        end,
    }
end
local detail_opened
package.preload["desktop.detail"] = function()
    return { open = function(_, origin, book) detail_opened = { origin, book } end }
end
store_settings.opds_enabled = true
local opds = Store:new{ desktop = desktop, name = "store" }
opds.provider_id = "opds"
desktop.tab = "store"
-- 经 updateView 守卫：OPDS 无搜索、空 trail、无预载状态时必须拉根目录，不能停在空页。
Assert.not_nil(opds:listable())
Assert.is_nil(opds:browsable())
package.loaded["ui.guard"] = { wrap = function(_label, fn) return fn end }
local UIManager = require("ui/uimanager")
local old_nextTick = UIManager.nextTick
UIManager.nextTick = function(_, fn) fn() end
opds:updateView()
UIManager.nextTick = old_nextTick
Assert.is_nil(opds_requests[1].feed)
Assert.eq(opds_requests[1].search, "")
Assert.len(opds.books, 2)
Assert.eq(opds.books[1].title, "新书")
opds:build({ desktop = desktop }, {}, {})
Assert.is_nil(build_opts.on_back)

build_opts.on_open(opds.books[2])
Assert.eq(detail_opened[1], "store")
Assert.eq(detail_opened[2].stable_id, "b1")

opds.search = "旧搜索"
build_opts.on_open(opds.books[1])
Assert.len(opds.trail, 1)
Assert.is_nil(opds.search)
Assert.is_nil(opds.books)
opds:fetch()
Assert.eq(opds_requests[2].feed, "http://nas/opds/new")

opds:build({ desktop = desktop }, {}, {})
Assert.is_true(type(build_opts.on_back) == "function")
build_opts.on_back()
Assert.len(opds.trail, 0)
opds:fetch()
Assert.is_nil(opds_requests[3].feed)

-- 工具栏翻页与手势共用游标。末页不满时先补齐；切换搜索后忽略迟到的回调。
local pending, calls, cancelled = nil, 0, false
local backend = require("store.opds")
local old_list = backend.listStoreAsync
backend.listStoreAsync = function(_, opts, cb)
    calls = calls + 1
    if opts.continuation then
        pending = cb
    else
        cb({ data = { { title = "1" }, { title = "2" }, { title = "3" } }, continuation = {} })
    end
    return { cancel = function() cancelled = true end }
end
opds:fetch()
opds:updateView()
Assert.is_true(build_opts.has_more)
store_settings.pager_cycle = true
opds:onEvent("swipe", { direction = "east" })
Assert.eq(opds.page, 1)
Assert.eq(calls, 1)
build_opts.on_page(2)
opds:onEvent("swipe", { direction = "west" })
opds:onEvent("swipe", { direction = "west" })
Assert.eq(calls, 2)
pending({ data = { { title = "4" }, { title = "5" } } })
Assert.eq(opds.state.books[2].title, "4")
opds:onEvent("swipe", { direction = "west" })
Assert.eq(opds.state.books[1].title, "5")
opds:updateView()
Assert.is_false(build_opts.has_more)
opds:onEvent("swipe", { direction = "west" })
Assert.eq(opds.page, 1)
store_settings.pager_cycle = false
opds:fetch()
opds:gotoPage(3)
opds:applySearch("new")
Assert.is_true(cancelled)
pending({ data = { { title = "stale" } } })
Assert.is_nil(opds.books)
backend.listStoreAsync = old_list

-- 搜索回到目录根；换源复位清空 trail。
opds.trail = { { title = "x", feed = "http://nas/x" } }
opds:applySearch("lua")
Assert.len(opds.trail, 0)
opds.trail = { { title = "x", feed = "http://nas/x" } }
opds:onEvent("source_changed")
Assert.len(opds.trail, 0)

-- 回到书城：activate 一律丢弃已加载结果重问数据层（新鲜度归 source.store_cache，本页不计时）。
store:fetch()
Assert.not_nil(store.state)
store:activate(true)
Assert.is_nil(store.state)
Assert.is_nil(store.books)

-- 跟随当前书源（默认开）：非混合换源改选择并记住；混合和关掉都保持上一个。
store_settings.follow_source = true
store_settings.provider = "zlib"
store.provider_id = "zlib"
active_id = "wechat"
source_settings.library_mixed = false
local saved_before = saved
store.trail = { { title = "x", feed = "f" } }
store:onEvent("source_changed")
Assert.eq(store.provider_id, "wechat")
Assert.eq(store_settings.provider, "wechat")
Assert.eq(saved, saved_before + 1)
Assert.len(store.trail, 0, "换源仍然复位")

active_id = "local"
store:onEvent("source_changed")
Assert.eq(store.provider_id, "wechat", "当前源不在书城列表里就保持上一个")

source_settings.library_mixed = true
active_id = "wechat"
store.provider_id = "zlib"
store_settings.provider = "zlib"
saved_before = saved
store:onEvent("source_changed")
Assert.eq(store.provider_id, "zlib", "混合保持上一个")
Assert.eq(saved, saved_before)

store_settings.follow_source = false
source_settings.library_mixed = false
store:onEvent("source_changed")
Assert.eq(store.provider_id, "zlib", "关掉后不跟随")

store_settings.follow_source = true
store_settings.provider = "zlib"
active_id = "wechat"
local followed = Store:new{ desktop = desktop, name = "store" }
Assert.eq(followed.provider_id, "wechat", "打开书城时跟随当前书源")
Assert.eq(store_settings.provider, "wechat")

source_settings.library_mixed = true
store_settings.provider = "zlib"
local kept = Store:new{ desktop = desktop, name = "store" }
Assert.eq(kept.provider_id, "zlib", "混合打开时保持记住的选择")
source_settings.library_mixed = false
active_id = nil
