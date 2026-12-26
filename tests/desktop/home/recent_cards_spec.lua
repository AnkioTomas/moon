--[[--
最近阅读封面堆叠 / 立体：最多九本、底边对齐、不出框；箭头 / 滑动循环切焦点只重建自己；
空书架给图书馆入口；暂停下发 HomePause；布局可在堆叠与立体间切换。
@module tests.desktop.pages.home.recent_cards_spec
--]]
local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")
local Themed = require("support.theme_stubs")
Themed.install()
local Widget = require("ui/widget/widget")
Kit.sections.home = {}

local covers = {}
local cover_path ---@type string|nil 封面已在缓存：和真图片内核一样，构建途中就同步回调 on_ready
local sampled = 0 -- 侧封面被画进离屏缓冲（即重新采样）的次数
package.preload["ui.widgets.book"] = function()
    return {
        cover = function(_, _, book, cw, ch, opts)
            local w = Widget:new{ dimen = { w = cw, h = ch }, book = book, shadow = opts.shadow, home = opts.home, on_ready = opts.on_ready }
            function w:onHomePause() self.paused = true end
            function w:paintTo() if opts.on_ready then sampled = sampled + 1 end end
            if cover_path and opts.on_ready then opts.on_ready(cover_path) end
            covers[#covers + 1] = w
            return w
        end,
        author = function(book) return book.authors or "" end,
        pct = function(book) return book.percent or 0 end,
        title = function(book) return book.title end,
        isRead = function(book) return tonumber(book and book.read_state) == 1 end,
    }
end
local recent, reading = nil, {}
package.preload["book.catalog"] = function()
    return { recentShelf = function() return recent, reading, nil end }
end
local opened
package.preload["desktop.open"] = function() return { book = function(_, book) opened = book end } end

local Cards = require("desktop.pages.home.recent_cards")
Assert.eq(Cards:heightRange().height, 220)

local ctx = { desktop = {}, plugin = {}, source = { id = "local" } }
recent = { title = "心挣", authors = "初禾", percent = 25 }

do -- 单本：一张正面封面，无箭头
    local cards = Cards:new()
    local slot = cards:build(ctx, { width = 600, height = 220 })
    Assert.eq(slot:getSize().h, 220)
    Assert.len(covers, 1)
    Assert.is_true(covers[1].shadow)
    Assert.is_true(covers[1].home, "堆叠封面走首页封面策略")
    local texts = Kit.texts(slot)
    Assert.contains(texts, "心挣")
    Assert.contains(texts, "初禾")
    Assert.contains(texts, "已读 25%")
    Assert.len(Kit.taps(slot), 2, "说明区 + 封面")
    cards:destroy()
end

do -- 四本：两侧本数取偶数，左右各一本，第四本不画但仍可轮换
    for i = 1, 3 do reading[i] = { title = "b" .. i } end
    covers = {}
    local cards = Cards:new()
    local slot = cards:build(ctx, { width = 600, height = 220 })
    Assert.len(covers, 3, "中间 + 左右各一")
    Assert.eq(cards._book_n, 4)
    local stack = slot[1][1][1][1][1]
    Assert.is_true(stack[1].overlap_offset[1] < stack[3].overlap_offset[1], "一本在中间左侧")
    Assert.is_true(stack[2].overlap_offset[1] > stack[3].overlap_offset[1], "一本在中间右侧")
    cards:destroy()
    reading = {}
end

do -- 九本：底边对齐、不出框；侧封面在两边
    for i = 1, 10 do reading[i] = { title = "b" .. i } end
    covers = {}
    local cards = Cards:new()
    local slot = cards:build(ctx, { width = 600, height = 220 })
    Assert.len(covers, 9, "最多九本")
    Assert.len(Kit.taps(slot), 12, "说明区 + 九封面 + 两箭头")
    local stack = slot[1][1][1][1][1]
    Assert.len(stack, 11)
    local bottom
    for i = 1, 9 do
        local cell = stack[i]
        local size = cell:getSize()
        local edge = cell.overlap_offset[2] + size.h
        bottom = bottom or edge
        Assert.eq(edge, bottom, "所有封面共用底边")
        Assert.is_true(cell.overlap_offset[1] >= 0)
        Assert.is_true(cell.overlap_offset[1] + size.w <= stack.dimen.w)
    end
    -- 绘制顺序 PAINT 从最外两侧开始：第 1 个是最左槽，第 2 个是最右槽，第 9 个是中间。
    Assert.is_true(stack[1].overlap_offset[1] < stack[9].overlap_offset[1], "最外左封面在中间封面左侧")
    Assert.is_true(stack[2].overlap_offset[1] > stack[9].overlap_offset[1], "最外右封面在中间封面右侧")
    Assert.eq(stack[9][1].book, recent, "中间封面最后画")

    cards:activate()
    slot:paintTo(Kit.canvas(), 0, 50)
    Kit.taps(stack[11])[1]:onTapThemeArea(nil, Kit.tap(1, 1))
    Assert.eq(cards.focus, 2)
    Assert.len(Kit.dirty, 1, "只刷自己的矩形")
    Assert.eq(Kit.dirty[1].region.y, 50)
    local host = slot[1][1]
    host:onSwipeCards({ direction = "east" })
    Assert.eq(cards.focus, 1)
    host:onSwipeCards({ direction = "east" })
    Assert.eq(cards.focus, 9, "左翻循环到最后一本")
    stack = slot[1][1][1][1][1]
    Kit.taps(stack[9])[1]:onTapThemeArea(nil, Kit.tap(1, 1))
    Assert.eq(opened.title, "b8", "点中间封面开当前焦点")

    cards:deactivate()
    Assert.is_true(covers[#covers].paused, "暂停下发 HomePause")
    cards:destroy()
end

do -- 关掉第一本：只在其余在读里轮换；其余也没有时给图书馆入口；设置弹窗切换后通知首页刷新
    reading = { { title = "b1" }, { title = "b2" } }
    local events = {}
    local desktop = { onEvent = function(_, e) events[#events + 1] = e end }
    Assert.eq(Cards.layout(), "stack", "缺省堆叠")
    Cards:showSettings(desktop)
    local page = Themed.last("settings")
    Assert.eq(page.title, "最近阅读卡片")
    local items = page.items(page)
    Assert.eq(items[1].title, "布局")
    Assert.eq(items[1].current, "stack")
    Assert.eq(items[1].items[1].text, "堆叠")
    Assert.eq(items[1].items[2].text, "立体")
    Assert.is_true(items[2].checked, "缺省显示书名")
    Assert.is_true(items[3].checked, "缺省显示作者")
    Assert.is_true(items[4].checked, "缺省显示进度")
    Assert.is_true(items[5].checked, "缺省显示第一本")
    Assert.is_false(items[6].checked, "缺省不隐藏已读完")
    items[1].on_select("stereo")
    Assert.eq(Cards.layout(), "stereo")
    Assert.eq(events[1], "home_refresh")
    items = page.items(page)
    Assert.eq(items[1].current, "stereo", "弹窗就地反映当前布局")
    items[1].on_select("stack")
    Assert.eq(Cards.layout(), "stack")
    Assert.eq(events[2], "home_refresh")
    items[2].callback()
    Assert.is_false(Cards.showTitle())
    items[3].callback()
    Assert.is_false(Cards.showAuthor())
    items[4].callback()
    Assert.is_false(Cards.showProgress())
    items[5].callback()
    Assert.is_false(Cards.showFirst())
    Assert.eq(events[6], "home_refresh")
    items[6].callback()
    Assert.is_true(Cards.hideFinished())
    Assert.eq(events[7], "home_refresh")
    items = page.items(page)
    Assert.is_false(items[2].checked)
    Assert.is_true(items[6].checked)
    Cards.saveHideFinished(false)
    Kit.sections.home.home_recent_cards_show_title = nil
    Kit.sections.home.home_recent_cards_show_author = nil
    Kit.sections.home.home_recent_cards_show_progress = nil

    covers = {}
    local cards = Cards:new()
    cards:build(ctx, { width = 600, height = 220 })
    Assert.eq(cards._book_n, 2)
    Assert.eq(covers[#covers].book.title, "b1", "其余在读的第一本居中")
    cards:destroy()

    reading = {}
    local lib = { library = { reset = function() end }, switchTab = function() end }
    local slot = Cards:new():build({ desktop = lib }, { width = 600, height = 220 })
    Assert.eq(Kit.texts(slot)[1], "去图书馆挑一本 ›")
    Kit.sections.home.home_recent_cards_show_first = nil
end

do -- 立体：两环五本、底边对齐；侧封面更窄；paintTo 走梯形采样
    recent = { title = "心挣", authors = "初禾", percent = 25 }
    for i = 1, 8 do reading[i] = { title = "b" .. i } end
    Cards.saveLayout("stereo")
    Assert.eq(Cards.layout(), "stereo")
    covers = {}
    local cards = Cards:new()
    local slot = cards:build(ctx, { width = 600, height = 220 })
    Assert.len(covers, 5, "立体最多两环：中间 + 左右各二")
    ---@param cell table
    ---@return table|nil
    local function coverBook(cell)
        local node = cell[1]
        while node and not node.book do node = node[1] end
        return node and node.book
    end
    local stack = slot[1][1][1][1][1]
    local bottom, center_cell, side_cell
    local cover_n = 0
    for i = 1, #stack do
        local cell = stack[i]
        local book = coverBook(cell)
        if book then
            cover_n = cover_n + 1
            local size = cell:getSize()
            local edge = cell.overlap_offset[2] + size.h
            bottom = bottom or edge
            Assert.eq(edge, bottom, "立体封面共用底边")
            Assert.is_true(cell.overlap_offset[1] >= 0)
            Assert.is_true(cell.overlap_offset[1] + size.w <= stack.dimen.w)
            if book == recent then center_cell = cell
            elseif not side_cell then side_cell = cell end
        end
    end
    Assert.eq(cover_n, 5)
    Assert.is_true(center_cell ~= nil)
    Assert.is_true(side_cell ~= nil)
    Assert.is_true(side_cell:getSize().w < center_cell:getSize().w, "立体侧封面压扁")
    cards:activate()
    local bb = Kit.canvas()
    slot:paintTo(bb, 0, 0)
    Assert.is_true(bb.pixels > 0, "立体 paintTo 采样写像素")
    Assert.eq(sampled, 4, "四本侧封面各采样一次")
    slot:paintTo(Kit.canvas(), 0, 0)
    Assert.eq(sampled, 4, "重绘不重新采样")
    cards:destroy()
    Cards.clearWarpCache()
    Assert.eq(Cards._warpCacheSize(), 0)
    Assert.eq(Cards._warpCacheBytes(), 0)

    -- 封面已在缓存：每次构建都会同步触发 on_ready，重建仍要命中梯形缓存。
    local file = os.tmpname()
    local function write(text)
        local f = assert(io.open(file, "wb"))
        f:write(text)
        f:close()
    end
    ---@return BookHomeRecentCards cards
    ---@return table slot
    local function show()
        local fresh = Cards:new()
        local built = fresh:build(ctx, { width = 600, height = 220 })
        fresh:activate()
        built:paintTo(Kit.canvas(), 0, 0)
        return fresh, built
    end
    write("cover")
    cover_path, sampled = file, 0
    show():destroy()
    Assert.eq(sampled, 4)
    cards, slot = show()
    Assert.eq(sampled, 4, "关书回桌面重建：封面没变就不重新采样")
    local host = slot[1][1]
    host:onSwipeCards({ direction = "west" })
    host:onSwipeCards({ direction = "east" })
    slot:paintTo(Kit.canvas(), 0, 0)
    Assert.eq(sampled, 4, "滑走再滑回来不重新采样")
    cards:destroy()
    write("new cover")
    show():destroy()
    Assert.eq(sampled, 8, "同路径换了封面要重新采样")
    reading[1].title = "改名"
    show():destroy()
    Assert.eq(sampled, 9, "书名会画进文字封面，改名只重采这一本")
    Kit.display.library_cover_radius = "square"
    show():destroy()
    Assert.eq(sampled, 13, "封面样式设置变了整体作废")
    Kit.display.library_cover_radius = nil

    -- 封面后到：只重采这一本，并按梯形的屏幕位置刷新。
    cover_path, covers, sampled = nil, {}, 0
    Cards.clearWarpCache()
    cards, slot = show()
    local late
    for _idx, cover in ipairs(covers) do late = late or cover.on_ready end
    Kit.dirty = {}
    late(file)
    Assert.len(Kit.dirty, 1)
    Assert.eq(Kit.dirty[1].widget, ctx.desktop)
    Assert.is_true(Kit.dirty[1].region.w < 600, "只刷这一本")
    slot:paintTo(Kit.canvas(), 0, 0)
    Assert.eq(sampled, 5, "占位梯形换成真封面")
    cards:destroy()

    for _i = 1, 5 do -- 每轮都是新封面，条数不能一直涨
        write(string.rep("x", _i))
        cover_path = file
        show():destroy()
    end
    Assert.eq(Cards._warpCacheSize(), 16, "缓存条数有上限")
    cover_path = nil
    os.remove(file)
    Assert.eq(Cards.clearWarpCache(), 16)
    Assert.eq(Cards._warpCacheBytes(), 0)
    Cards.saveLayout("stack")
    reading = {}
end

do -- 隐藏已读完：第一本与其余在读里 read_state=1 的都丢掉
    recent = { title = "done", read_state = 1 }
    reading = {
        { title = "open", read_state = 0 },
        { title = "done2", read_state = 1 },
    }
    Kit.sections.home.home_recent_cards_show_first = true
    Cards.saveHideFinished(true)
    covers = {}
    local cards = Cards:new()
    cards:build(ctx, { width = 600, height = 220 })
    Assert.eq(cards._book_n, 1)
    Assert.eq(covers[#covers].book.title, "open")
    cards:destroy()
    Cards.saveHideFinished(false)
    recent = { title = "心挣", authors = "初禾", percent = 25 }
    reading = {}
end

do -- 说明区三项可关：关掉的行不画；全关不占高度，封面变高
    recent = { title = "心挣", authors = "初禾", percent = 25 }
    reading = {}
    covers = {}
    local full = Cards:new()
    full:build(ctx, { width = 600, height = 220 })
    local full_h = covers[1].dimen.h
    full:destroy()

    local function has(texts, value)
        for _idx, item in ipairs(texts) do
            if item == value then return true end
        end
    end
    local home = Kit.sections.home
    home.home_recent_cards_show_author = false
    covers = {}
    local cards = Cards:new()
    local slot = cards:build(ctx, { width = 600, height = 220 })
    local texts = Kit.texts(slot)
    Assert.contains(texts, "心挣")
    Assert.contains(texts, "已读 25%")
    Assert.is_false(has(texts, "初禾"))
    Assert.len(Kit.taps(slot), 2, "说明区还在")
    cards:destroy()

    home.home_recent_cards_show_title = false
    home.home_recent_cards_show_progress = false
    covers = {}
    cards = Cards:new()
    slot = cards:build(ctx, { width = 600, height = 220 })
    texts = Kit.texts(slot)
    Assert.is_false(has(texts, "心挣"))
    Assert.is_false(has(texts, "初禾"))
    Assert.is_false(has(texts, "已读 25%"))
    Assert.len(Kit.taps(slot), 1, "没有说明区，只剩封面")
    Assert.is_true(covers[1].dimen.h > full_h, "说明区高度还给封面")
    cards:destroy()
    home.home_recent_cards_show_title = nil
    home.home_recent_cards_show_author = nil
    home.home_recent_cards_show_progress = nil
end

do -- 空书架：图书馆入口
    recent = nil
    local desktop = { library = { reset = function() end } }
    function desktop:switchTab(tab) self.switched = tab end
    local slot = Cards:new():build({ desktop = desktop }, { width = 600, height = 220 })
    Assert.eq(Kit.texts(slot)[1], "去图书馆挑一本 ›")
    Kit.taps(slot)[1]:onTapThemeArea(nil, Kit.tap(1, 1))
    Assert.eq(desktop.switched, "library")
end
