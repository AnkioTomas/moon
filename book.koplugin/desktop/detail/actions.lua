--[[-- 书籍详情子模块。 @module desktop.detail --]]

local Book = require("ui.widgets.book")
local Confirm = require("ui.themes.widgets.confirm")
local Sheet = require("ui.themes.widgets.sheet")
local Toast = require("ui.themes.widgets.toast")
local Store = require("book.store")
local _ = require("gettext")
local T = require("ffi/util").template


local Common = require("desktop.detail.common")
local Cache = require("desktop.detail.cache")
local storeBackend = Common.storeBackend
local bookOwnerSource = Common.bookOwnerSource
local bookSupportsScrape = Common.bookSupportsScrape
local bookSupportsEdit = Common.bookSupportsEdit
local cacheKey = Cache.key

return function(Detail)
--- 书城详情：已在架可开读的书（书源在架行，或本页刚装进本地书库的书）。
---@return table|nil
function Detail:storeReadableBook()
    if self._installed then return self._installed end
    local book = self.book
    if storeBackend(book) or not (book.source_id and book.stable_id) then return nil end
    local row = require("book.books_db").get(book.source_id, book.stable_id)
    -- 软删除（hidden=1）的书不在书架上：书城仍给「加入书库」，点按经 upsertLocal 清 hidden 重新可见。
    if not row or tonumber(row.deleted) ~= 0 or tonumber(row.hidden) == 1 then return nil end
    if book.percent == nil then
        local prog = require("book.progress_db").get(book.source_id, book.stable_id)
        if prog then book.percent = math.floor((tonumber(prog.fraction) or 0) * 100 + 0.5) end
    end
    return book
end

--- 书城详情主按钮：未入库「加入书库」；已在架 / 刚加入成功则「开始阅读」。
---@return table
function Detail:storePrimary()
    local readable = self:storeReadableBook()
    if readable then
        local pct = Book.pct(readable)
        return {
            id = "open",
            icon = "play_arrow",
            text = pct > 0 and pct < 100 and _("继续阅读") or _("开始阅读"),
            callback = function() self:openBook() end,
        }
    end
    return {
        id = "install",
        icon = "add",
        text = _("加入书库"),
        callback = function() self:installStoreBook() end,
    }
end

--- 续读目标按详情页缓存：updateView 与 openBook 复用，一次打开只算一次。
--- `false` 表示算过、没有目标（继续走原开书流程），避免每帧重试。
---@return BookReadingTarget|nil
function Detail:readingTarget()
    if self._reading_target == nil then
        local owner = bookOwnerSource(self.book, self.source)
        local target = owner and owner.readingTarget and owner:readingTarget(self.book)
        self._reading_target = target or false
    end
    return self._reading_target or nil
end

--- 主按钮：源提供了阅读目标就直接开，否则保持原开书流程。
function Detail:openBook()
    local plugin = self.plugin
    local b = self:storeReadableBook() or self.book
    local target
    if b == self.book then
        target = self:readingTarget()
    else
        local owner = bookOwnerSource(b, self.source)
        target = owner and owner.readingTarget and owner:readingTarget(b)
    end
    self:close()
    if not plugin then return end
    require("desktop.open").book(plugin, target and target.book or b)
end

--- 「选择卷」：不直接开目标卷，走原来的选卷列表。
function Detail:chooseVolume()
    local plugin = self.plugin
    local b = self.book
    self:close()
    if plugin then require("desktop.open").book(plugin, b) end
end

--- 选择缓存范围：全本 / 当前进度到结尾 / 当前进度往后 N 章（当前章取本地进度，无进度即第 1 章）。
--- 源支持段评时多一个开关：同时缓存段评（每句只缓存前 10 条评论，请求频繁有封号风险）。
function Detail:chooseCacheRange(with_reviews)
    if self.closed then return end
    Cache.chooseRange(self.book, self.source, with_reviews)
end

--- 缓存章节正文（可带段评）：入队并前台显示进度（同一本书已在缓存时拒绝并提示）。
---@param range ChapterCacheRange|nil 缺省全本
---@param with_reviews boolean|nil 正文缓存完后接着缓存段评
function Detail:cacheAllChapters(range, with_reviews)
    if self.closed then return end
    Cache.cacheAll(self.book, self.source, range, with_reviews)
end

--- 整本书源的未下载书（WebDAV、moon）：入队只落盘不开书，openBookAsync 负责下载并登记路径。
function Detail:downloadBook()
    if self.closed then return end
    if not require("ui/network/manager"):isConnected() then
        Toast:new{ text = _("网络不可用，请先连接 Wi-Fi"), timeout = 3 }:show()
        return
    end
    local book = self.book
    local source = bookOwnerSource(book, self.source)
    if not source then return end
    local identity = { source_id = book.source_id, stable_id = book.stable_id, source = source, book = book }
    require("workers.ui.task_dialog").start{
        key = cacheKey(book),
        kind = "cache",
        title = book.title or book.stable_id,
        on_done = function(result)
            Toast:new{ text = result.ok and _("下载完成") or (result.err or _("下载失败")), timeout = 3 }:show()
            if not result.ok then return end
            if self.desktop then self.desktop:onEvent("shelf_changed") end
            if not self.closed then self:reload() end
        end,
        run = function(report, done)
            -- 进度交给任务窗。源自己再弹「正在下载」会盖住「后台运行」。
            return source:openBookAsync(identity, { report = report }, function(path, err)
                done({ ok = path ~= nil, err = err })
            end)
        end,
    }
end

--- 书城书（Z-Library / OPDS）：进后台下载任务，下载后导入本地书库；详情页关了也继续。
function Detail:installStoreBook()
    local book = self.book
    local store = storeBackend(book)
    if not store then
        self:addToShelf()
        return
    end
    if store.hasCredentials and not store.hasCredentials() then
        require("store." .. book.source_id .. ".setting").open(self.plugin)
        return
    end
    local local_src = require("source.registry").resolve("local")
    if local_src and not local_src:configured() then
        require("source.local.setting").open(function() self:installStoreBook() end)
        return
    end
    if not local_src or type(local_src.importBookAsync) ~= "function" then
        Toast:new{ text = _("当前数据源不支持导入书籍") }:show()
        return
    end
    local desk = self.desktop
    local total = tonumber(book.filesize)
    require("workers.ui.task_dialog").start{
        key = "install\0" .. tostring(book.source_id) .. "\0" .. tostring(book.stable_id),
        kind = "download",
        title = book.title,
        restartable = true,
        run = function(report, done)
            return store.installAsync(local_src, book, function(bytes)
                report(nil, bytes, total)
            end, function(ok, err, filename, path)
                done({ ok = ok, err = err, filename = filename, path = path })
            end)
        end,
        on_done = function(result)
            if not result.ok then
                Toast:new{ text = result.err or _("下载失败") }:show()
                return
            end
            Toast:new{
                text = _("已加入书库：") .. tostring(result.filename or book.title),
                timeout = 3,
            }:show()
            if desk and not desk.closed then
                desk:onEvent("shelf_changed")
                if desk.tab == "library" then desk:updateView() end
            end
            -- 本页还开着：记住刚导入的本地书，主按钮立刻改成「开始阅读」。
            if not self.closed and result.path then
                self._installed = {
                    source_id = "local",
                    stable_id = result.path,
                    path = result.path,
                    title = book.title,
                }
                self:refresh()
            end
        end,
    }
end

--- 书源搜索结果：本地先入库（脏行），在线且源已配置时顺手推上云端书架；离线不弹联网，等下次 pushDirty。
function Detail:addToShelf()
    local book = self.book
    Store.rememberMany({ book })
    if not require("book.books_db").upsertLocal(book) then
        Toast:new{ text = _("加入书库失败") }:show()
        return
    end
    Toast:new{ text = T(_("已加入书库：%1"), Book.title(book)), timeout = 3 }:show()
    local source = bookOwnerSource(book, nil)
    if source and source:configured() and require("ui/network/manager"):isConnected() then
        source:pushDirty()
    end
    local desk = self.desktop
    if desk and not desk.closed then desk:onEvent("shelf_changed") end
    if not self.closed then self:refresh() end
end

--- 手动切换已读 / 未读（语义与图书馆长按菜单相同）。
function Detail:toggleRead()
    local book = self.book
    local is_read = tonumber(book.read_state) == 1
    if not require("book.books_db").setRead(book.source_id, book.stable_id, not is_read) then
        Toast:new{ text = _("更新阅读状态失败"), timeout = 2 }:show()
        return
    end
    -- 标已读会写一条 100% 待上传进度：在线就当场推，不等下一次推脏行。
    local source = bookOwnerSource(book, self.source)
    if source and require("ui/network/manager"):isConnected() then
        source:syncProgressAsync({
            identity = { source_id = book.source_id, stable_id = book.stable_id, book = book, source = source },
            dirty_only = true,
        }, function() end)
    end
    self:reload()
end

--- 置顶 / 取消置顶：本地先落地（本地优先）；书源实现了 shelfTopAsync 且在线时当场同步平台，平台失败回滚。
function Detail:toggleTop()
    local book = self.book
    local is_top = tonumber(book.top) == 1
    if not require("book.books_db").setTop(book.source_id, book.stable_id, not is_top) then
        Toast:new{ text = _("更新置顶失败"), timeout = 2 }:show()
        return
    end
    self:reload()
    local source = bookOwnerSource(book, self.source)
    -- 源没实现 shelfTopAsync 就只做本地置顶，不能因此报错或回滚。
    if source and type(source.shelfTopAsync) == "function"
        and source:configured() and require("ui/network/manager"):isConnected() then
        source:shelfTopAsync(book, not is_top, function(ok, err)
            if ok then return end
            require("book.books_db").setTop(book.source_id, book.stable_id, is_top)
            Toast:new{ text = err or _("置顶失败"), timeout = 2 }:show()
            self:reload()
        end)
    end
end

--- 删除本书：先选软删除（清正文、进度划线可恢复）还是彻底删除。
function Detail:deleteBook()
    Sheet:new{
        title = _("删除"),
        items = {
            { text = _("软删除（清本地正文，进度划线可恢复）"), callback = function() self:softDelete() end },
            { text = _("彻底删除（进度、划线与书架一并清除）"), callback = function() self:hardDelete() end },
        },
    }:show()
end

--- 彻底删除：确认后走属主源 deleteBookAsync，成功则关详情并刷新桌面。
function Detail:hardDelete()
    local book = self.book
    Confirm:new{
        text = T(_("彻底删除《%1》？\n\n会清理：本地文件与缓存、书架条目、阅读进度、划线与笔记、统计\n有云端时下次同步也会从远端删除，无法从「软删除」筛选恢复。"), Book.title(book)),
        ok_text = _("删除"),
        ok_callback = function()
            local source = bookOwnerSource(book, self.source)
            if not source then
                Toast:new{ text = _("当前数据源不支持删除本书") }:show()
                return
            end
            source:deleteBookAsync({
                source_id = book.source_id,
                stable_id = book.stable_id,
                book = book,
                source = source,
            }, function(ok, err)
                if not ok then
                    Toast:new{ text = err or _("删除本书失败") }:show()
                    return
                end
                -- 书已删：书架缓存无论详情页是否还开着都要失效。
                if self.desktop then self.desktop:onEvent("shelf_changed") end
                if self.closed then return end
                self._dirty = true
                self:close()
            end)
        end,
    }:show()
end

--- 清理本书本地文件：keep_cover 为真保留封面；书籍元数据与进度保留。
--- 本书在后台缓存队列里时拒绝，避免边写边删。
---@param self table
---@param keep_cover boolean
---@param text string 确认文案
---@param ok_text string
---@param done_text string
local function purgeLocal(self, keep_cover, text, ok_text, done_text)
    local book = self.book
    Confirm:new{
        text = T(text, Book.title(book)),
        ok_text = ok_text,
        ok_callback = function()
            if require("workers.tasks").get(cacheKey(book)) then
                Toast:new{ text = _("本书正在后台缓存，请稍后再试"), timeout = 3 }:show()
                return
            end
            local ok, leftover = Store.clearCache(book.source_id, book.stable_id, keep_cover)
            local result = done_text
            if not ok then
                result = _("清理缓存失败")
            elseif leftover then
                result = _("部分缓存文件未能删除")
            end
            Toast:new{ text = result, timeout = 3 }:show()
            self:reload()
        end,
    }:show()
end

--- 清理本书本地缓存：正文、章节、图片、封面需重新下载；书籍元数据与进度保留。
function Detail:clearCache()
    purgeLocal(self, false, _("清理《%1》的本地缓存？\n正文、章节与图片需重新下载。"), _("清理"), _("缓存已清理"))
end

--- 软删除：清掉本地正文（封面留着），书留在库里（元数据、进度、标注都在），默认不在书架显示，
--- 在书架筛选「软删除」里能找到并恢复。纯本地操作，不动远端。
function Detail:softDelete()
    local book = self.book
    Confirm:new{
        text = T(_("软删除《%1》？\n\n会清理：本地正文与章节缓存\n会保留：书目、封面、阅读进度、划线与笔记\n书从书架隐藏，筛选「软删除」可恢复；不影响云端。"), Book.title(book)),
        ok_text = _("软删除"),
        ok_callback = function()
            if require("workers.tasks").get(cacheKey(book)) then
                Toast:new{ text = _("本书正在后台缓存，请稍后再试"), timeout = 3 }:show()
                return
            end
            if not Store.softDelete(book.source_id, book.stable_id) then
                Toast:new{ text = _("软删除失败"), timeout = 3 }:show()
                return
            end
            Toast:new{ text = _("已软删除"), timeout = 2 }:show()
            if self.desktop then self.desktop:onEvent("shelf_changed") end
            if self.closed then return end
            self._dirty = true
            self:close()
        end,
    }:show()
end

--- 恢复：软删除的书直接取消隐藏；书源墓碑（deleted=1）恢复在架，重新上架由源的同步推送收口。
function Detail:restore()
    local BookDB = require("book.books_db")
    local ok
    if tonumber(self.book.deleted) == 1 then
        ok = BookDB.setLibraryMembership(self.book.source_id, self.book.stable_id, true)
    else
        ok = BookDB.setHidden(self.book.source_id, self.book.stable_id, false)
    end
    if not ok then
        Toast:new{ text = _("恢复失败"), timeout = 2 }:show()
        return
    end
    Toast:new{ text = _("已恢复到书架"), timeout = 2 }:show()
    self:reload()
end

--- 库内书底栏动作：工具行 + 最后一行阅读主按钮。
--- 编辑/刮削/下载/清理缓存按属主源能力出现；已读切换与删除只要身份完整就给。
---@param book table 当前书籍
---@param owner table|nil 属主源
---@param target BookReadingTarget|nil|false 已算好的续读目标（详情页复用）；nil 时现算
---@return table tools, table|nil primary
function Detail.actionPlan(book, owner, target)
    local tools = {}
    if bookSupportsEdit(book, owner) then
        tools[#tools + 1] = { id = "edit", icon = "edit", text = _("编辑") }
    end
    if bookSupportsScrape(book, owner) then
        tools[#tools + 1] = { id = "scrape", icon = "search", text = _("刮削") }
    end
    local can_read = owner ~= nil and (owner.type == "book" or owner.type == "chapter")
    -- 章节源能缓存就一直给下载（「已下载」只看当前章起连续，缓存一段后后面仍可能要缓存），
    -- 已离线到 cache 再给清理；整本书源下载与清理互斥；本地原书（path 即文件本身）两者都没有
    local cached = can_read and Store.isCached(book)
    if can_read and owner.type == "chapter" and type(owner.cacheAllChaptersAsync) == "function" then
        tools[#tools + 1] = { id = "download", icon = "download", text = _("下载") }
    elseif can_read and not cached and owner.type == "book" and book.source_id and book.stable_id
        and not require("book.books_db").isDownloaded(book.source_id, book.stable_id, false) then
        tools[#tools + 1] = { id = "download_book", icon = "download", text = _("下载") }
    end
    if cached then
        tools[#tools + 1] = { id = "clear_cache", icon = "cleaning_services", text = _("清理缓存") }
    end
    if owner and type(owner.bookReviewsAsync) == "function" then
        tools[#tools + 1] = { id = "reviews", icon = "forum", text = _("书评") }
    end
    -- 置顶是本地态（books.top，图书馆排序永远置顶优先），身份完整就给，不依赖书源是否能同步平台。
    if book.source_id and book.stable_id then
        tools[#tools + 1] = { id = "top", icon = "push_pin",
            text = tonumber(book.top) == 1 and _("取消置顶") or _("置顶") }
    end
    if book.source_id and book.stable_id then
        if tonumber(book.read_state) == 1 then
            tools[#tools + 1] = { id = "unread", icon = "undo", text = _("未读") }
        else
            tools[#tools + 1] = { id = "read", icon = "done_all", text = _("已读") }
        end
        if tonumber(book.hidden) == 1 or tonumber(book.deleted) == 1 then
            tools[#tools + 1] = { id = "restore", icon = "restore_from_trash", text = _("恢复") }
        end
        tools[#tools + 1] = { id = "delete", icon = "delete", text = _("删除") }
    end
    local primary
    if target == nil and can_read and owner.readingTarget then
        target = owner:readingTarget(book)
    end
    if can_read then
        local text
        if target and target.text then
            text = target.text
        else
            local pct = Book.pct(book)
            text = pct > 0 and pct < 100 and _("继续阅读") or _("开始阅读")
        end
        primary = { id = "open", icon = "play_arrow", text = text,
            caption = target and target.caption or nil }
    end
    if target and target.select_text then
        tools[#tools + 1] = { id = "volumes", icon = "list", text = target.select_text }
    end
    return tools, primary
end

function Detail:showReviews()
    local owner = bookOwnerSource(self.book, self.source)
    if not owner or type(owner.bookReviewsAsync) ~= "function" then return end
    require("ui/network/manager"):runWhenConnected(function()
        local cancelled, job = false, nil
        local waiting = require("ui.themes.widgets.progress_dialog"):new{
            title = _("书评"), text = _("正在加载书评…"), dismissable = false,
            on_cancel = function()
                cancelled = true
                if job and job.cancel then job.cancel() end
            end,
        }
        job = waiting:showWhile(owner.bookReviewsAsync, owner, self.book, function(page, err)
            waiting:close()
            if cancelled or self.closed then return end
            if not page then
                Toast:new{ text = err or _("请求失败"), timeout = 3 }:show()
                return
            end
            local items = page.items or {}
            if #items == 0 then
                Toast:new{ text = _("暂无书评"), timeout = 2 }:show()
                return
            end
            local show = require("utils.extension").last("desktop.comments")
            if show then
                show(self.book, page)
                return
            end
            local lines = {}
            for _idx, item in ipairs(items) do
                local head = item.author or ""
                if item.time and item.time ~= "" then head = head .. "  " .. item.time end
                lines[#lines + 1] = head
                if item.grade and not item.reply_to then
                    lines[#lines + 1] = _("评分") .. " " .. tostring(item.grade)
                end
                local body = item.text or ""
                if item.reply_to and item.reply_to ~= "" then
                    body = T(_("回复 %1：%2"), item.reply_to, body)
                end
                lines[#lines + 1] = body
                lines[#lines + 1] = ""
            end
            if page.pages and page.pages > 1 then
                lines[#lines + 1] = _("还有更多书评")
            end
            require("ui.themes.widgets.text_viewer"):new{
                title = page.title or _("书评"), text = table.concat(lines, "\n"),
            }:show()
        end)
    end)
end

function Detail:startScrape()
    local book = self.book
    if not bookSupportsScrape(book, self.source) then
        Toast:new{ text = _("当前数据源不支持刮削"), timeout = 2 }:show()
        return
    end
    require("desktop.detail.scrape.ui").start(book, book.title, function()
        if not self.closed then self:reload() end
    end, self)
end



end
