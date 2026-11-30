--[[--
Book (moon) 数据源门面
  client：HTTP wire（仅异步）
  mapper：wire → 领域对象

书架分页拉全量，先 Shelf.pushDeletes 再 reconcile；没有加书 API，本地新加的书推不上去。
进度、笔记、统计双向；统计 pull 是账户级快照，入库前按 replace 清掉已同步行，避免与本地页记录双计。
服务端按 device_id 分栏。每台设备用自己的标识，不能共用一个固定值，否则后推的注解和统计会盖掉先推的那台。

@module koplugin.book.source.moon
--]]

local Client = require("source.moon.client")
local Mapper = require("source.moon.mapper")
local SourceBase = require("source.base")
local Shelf = require("source.shelf")
local Progress = require("book.progress")
local _ = require("l10n").get("source.moon")
local T = require("ffi/util").template

local Moon = {}

local BOOK_EXTENSIONS = {
    epub = true,
    pdf = true,
    cbz = true,
    cbr = true,
    mobi = true,
    azw = true,
    azw3 = true,
    txt = true,
}

---@type table<string, function[]>
local opening = {}
local progress_hooks = {}

---@param key string
---@param fn fun(bytes: number, total: number|nil)
---@return fun()
local function hookProgress(key, fn)
    local hooks = progress_hooks[key]
    if not hooks then
        hooks = {}
        progress_hooks[key] = hooks
    end
    hooks[#hooks + 1] = fn
    return function()
        for i = #hooks, 1, -1 do
            if hooks[i] == fn then table.remove(hooks, i) end
        end
        if #hooks == 0 then progress_hooks[key] = nil end
    end
end

---@param key string
---@param bytes number
---@param total number|nil
local function emitProgress(key, bytes, total)
    local hooks = progress_hooks[key]
    if not hooks then return end
    for i = 1, #hooks do
        hooks[i](bytes, total)
    end
end

---@param identity BookIdentity
---@return string
local function bookPath(identity)
    local Paths = require("utils.paths")
    local ext = identity.stable_id:match("%.([%w]+)$")
    ext = ext and string.lower(ext) or nil
    Paths.ensureBookWork(identity.stable_id, identity.source_id)
    return Paths.bookWorkDir(identity.stable_id, identity.source_id)
        .. "/book." .. (BOOK_EXTENSIONS[ext] and ext or "epub")
end

---@param path string
---@param format_path string|nil
---@return boolean
local function validBook(path, format_path)
    local attr = require("libs/libkoreader-lfs").attributes(path)
    if not attr or attr.mode ~= "file" or not attr.size or attr.size < 4 then
        return false
    end
    local file = io.open(path, "rb")
    if not file then return false end
    local head = file:read(4) or ""
    file:close()

    local ext = (format_path or path):match("%.([^.]+)$")
    ext = ext and string.lower(ext) or nil
    if ext == "txt" then return true end
    if ext == "mobi" or ext == "azw" or ext == "azw3" then
        if attr.size < 68 then return false end
        file = io.open(path, "rb")
        if not file then return false end
        file:seek("set", 60)
        local palm = file:read(8) or ""
        file:close()
        return palm == "BOOKMOBI" or palm == "TEXtREAd"
    end
    if ext == "epub" or ext == "cbz" then
        return head == "PK\003\004" or head == "PK\005\006"
    end
    if ext == "cbr" then
        return head == "Rar!" or head == "PK\003\004"
    end
    return ext == "pdf" and head == "%PDF"
end

---@param key string
---@param start fun(done: fun(ok: boolean, path: string|nil, err: any))
---@param cb fun(ok: boolean, path: string|nil, err: any)
local function shareOpening(key, start, cb)
    local waiters = opening[key]
    if waiters then
        waiters[#waiters + 1] = cb
        return
    end
    opening[key] = { cb }
    start(function(ok, path, err)
        waiters = opening[key]
        opening[key] = nil
        for i = 1, #waiters do
            waiters[i](ok, path, err)
        end
    end)
end

--- 返回 Moon 源元信息。
---@return BookSourceMeta
function Moon.meta()
    return SourceBase.loadMeta("moon")
end

---@class MoonSource : SourceBase
---@field _client MoonClient
local Source = setmetatable({}, { __index = SourceBase })
Source.__index = Source

--- 构造 Moon 源实例。
---@return MoonSource
function Moon.new()
    local cfg = require("utils.settings").getSource("moon")
    local meta = Moon.meta()
    ---@type MoonSource
    local self = setmetatable({
        id = meta.id,
        name = meta.name,
        type = meta.type,
        _client = Client:new(cfg),
    }, Source)
    return self
end

--- 返回 Moon 源能力集。
---@return SourceCapabilities
function Source:capabilities()
    return {
        scrape = false,
        edit = false,
        stats_pull = true,
    }
end

--- 是否已配置 Moon 源。
---@return boolean
function Source:configured()
    return self._client:configured()
end

--- 打开 Moon 整本书：缓存命中直开，否则下载、校验并登记物理路径。
--- opts.report 由已有任务窗传入（详情页缓存）：不再另弹「正在下载」。
---@param identity BookIdentity
---@param opts { report: fun(text: string|nil, count: number|nil, total: number|nil)|nil }|nil
---@param cb fun(path: string|nil, err: string|nil, meta: { handled?: boolean, cancelled?: boolean }|nil)
---@return { cancel: fun() }
function Source:openBookAsync(identity, opts, cb)
    opts = opts or {}
    local cancelled = false
    local released = false
    local dialog
    local task_finish, task_report, download_job
    local last_bytes, last_total
    local path = bookPath(identity)
    local quiet = type(opts.report) == "function"

    --- 关掉下载进度对话框并置空句柄；重复调用无副作用。
    local function closeDialog()
        if not dialog then return end
        local current = dialog
        dialog = nil
        current:close()
    end

    --- 交给调用方一次。取消键在置 cancelled 之后调用，所以这里不能再看 cancelled。
    local function deliver(local_path, err, meta)
        if released then return end
        released = true
        cb(local_path, err, meta)
    end

    --- 把已就绪的物理文件登记进书库，再把路径交给调用方。
    ---@param local_path string 本地书籍文件路径
    local function register(local_path)
        local ok, err = require("book.store").touch(local_path, identity)
        if task_finish then task_finish({ ok = ok, err = err }) end
        if ok then deliver(local_path) else deliver(nil, err) end
    end

    --- 缓存命中也在下一拍回调：调用方拿到句柄之后才会收到结果。
    ---@param local_path string
    local function registerLater(local_path)
        require("ui/uimanager"):nextTick(function()
            if not cancelled then register(local_path) end
        end)
        return { cancel = function() cancelled = true end }
    end

    local book = identity.book
    if not book or not book.path then
        book = require("book.books_db").get(identity.source_id, identity.stable_id) or book
    end
    local registered_path = book and book.path
    if registered_path and validBook(registered_path, identity.stable_id) then
        return registerLater(registered_path)
    end
    if validBook(path) then
        return registerLater(path)
    end
    os.remove(path)

    if not require("ui/network/manager"):isConnected() then
        require("ui/uimanager"):nextTick(function()
            if not cancelled then cb(nil, _("网络不可用，请先连接 Wi-Fi")) end
        end)
        return { cancel = function() cancelled = true end }
    end

    local title = book and book.title
        or (identity.stable_id:match("([^/\\]+)$") or identity.stable_id)
    local unhook = hookProgress(identity.stable_id, function(bytes, total)
        last_bytes, last_total = bytes, total
        if dialog and total and total > 0 then dialog:bytes(bytes, total) end
        if quiet then
            if total and total > 0 then
                opts.report(T(_("正在下载… %1 / %2 MB"),
                    string.format("%.1f", bytes / 1048576), string.format("%.1f", total / 1048576)))
            else
                opts.report(_("正在下载…"))
            end
        end
        if task_report and total and total > 0 then
            task_report(_("正在下载…"), bytes, total)
        end
    end)

    --- 用户离开进度窗后，顶栏继续显示这次下载。
    local function track()
        require("workers.tasks").enqueue{
            key = "open\0" .. identity.source_id .. "\0" .. identity.stable_id,
            kind = "download",
            passive = true,
            title = title,
            run = function(report, done)
                task_report = report
                task_finish = done
                report(_("正在下载…"), last_bytes, last_total)
                return { cancel = function()
                    cancelled = true
                    if download_job and download_job.cancel then download_job.cancel() end
                end }
            end,
            on_done = function(result)
                require("ui.themes.widgets.toast"):new{
                    text = result.ok and T(_("「%1」已下载，可以打开了"), title)
                        or (result.err or T(_("「%1」下载失败"), title)),
                    timeout = 3,
                }:show()
            end,
        }
        require("ui.themes.widgets.toast"):new{
            text = _("已转到后台，可在顶栏查看进度"), timeout = 2,
        }:show()
    end

    require("ui/uimanager"):nextTick(function()
        if cancelled then
            unhook()
            return
        end
        shareOpening(identity.stable_id, function(done)
            if not quiet then
                -- 返回键即「后台运行」。关窗本身不取消下载。
                dialog = require("ui.themes.widgets.progress_dialog"):new{
                    title = title,
                    on_cancel = function()
                        cancelled = true
                        dialog = nil
                        deliver(nil, nil, { cancelled = true })
                    end,
                    on_background = function()
                        dialog = nil
                        deliver(nil, nil, { handled = true })
                        track()
                    end,
                }
                dialog:show()
                dialog:set(_("正在下载…"))
            end

            -- Request.download 自己写 .part 再原子改名，path 只会是完整文件。
            download_job = self._client:downloadBookAsync(identity.stable_id, path, function(bytes, total)
                emitProgress(identity.stable_id, bytes, total)
            end, function(ok, err)
                closeDialog()
                if not ok then
                    done(false, nil, err)
                    return
                end
                if not validBook(path) then
                    os.remove(path)
                    done(false, nil, _("下载文件校验失败"))
                    return
                end
                done(true, path)
            end)
        end, function(ok, local_path, err)
            unhook()
            if cancelled then return end
            if not ok or type(local_path) ~= "string" then
                local fail = err or _("下载失败")
                if task_finish then task_finish({ ok = false, err = fail }) end
                deliver(nil, fail)
                return
            end
            register(local_path)
        end)
    end)

    return { cancel = function()
            cancelled = true
            closeDialog()
            unhook()
        end }
end

--- 清空 Moon 书库/统计相关 HTTP 缓存。
local function clearCaches()
    local Cache = require("http.cache")
    Cache.clear("/index/book/")
    Cache.clear("/index/stats/")
end

--- 构造 Moon 封面请求。
---@param identity BookIdentity
---@return BookCoverRequest|nil, string|nil
function Source:coverRequest(identity)
    return self._client:coverRequest(identity.stable_id)
end

--- 分页拉取完整 Moon 书架；先推本地待删，再对账。
---@param opts { force?: boolean, dirty_only?: boolean, on_progress?: fun(text: string|nil, done: integer|nil, total: integer|nil) }|nil
---@param cb fun(result: SyncResult|nil, err: any)
---@return { cancel: fun() }
function Source:syncBooksAsync(opts, cb)
    opts = opts or {}
    if opts.force then clearCaches() end
    local report = opts.on_progress or function(...) end
    local function removeOne(stable_id, done)
        return self._client:deleteBooksAsync({ stable_id }, function(res, err)
            if res then return done(res) end
            require("utils.log").warn("book moon delete failed", stable_id, err)
            -- 服务端已经没有这本书：删除目的已达成，撕掉墓碑，免得每次启动都重推。
            local gone = type(err) == "string" and (err:find("不存在", 1, true) or err:find("已删除", 1, true)
                or err:lower():find("not found", 1, true))
            if gone then require("http.cache").clear("/index/book/list") end
            done(gone and true or nil)
        end)
    end

    --- dirty_only：只推待删，不拉书架。
    if opts.dirty_only then
        return Shelf.pushDeletes(self.id, removeOne, report, function(n)
            cb({ pulled = 0, pushed = n, hidden = 0, conflicts = 0, skipped = false })
        end)
    end

    -- 全量拉取不吃 5 分钟列表缓存：旧页与新页混拼会漏书 / 复活已删的书。
    require("http.cache").clear("/index/book/list")
    local cancelled, job, delete_job = false, nil, nil
    local deleted_n = 0
    local page, page_size = 1, 200
    local books = {}
    local function pullPages()
        if cancelled then return end
        local query = { page = page, pageSize = page_size, search = "", series = "", category = "" }
        report(T(_("正在拉取书架（第 %1 页）"), page))
        job = self._client:listBooksAsync(query, function(wire, err)
            job = nil
            if cancelled then return end
            if not wire then cb(nil, err); return end
            local mapped = Mapper.list(wire)
            if not mapped then cb(nil, _("响应无效")); return end
            for _idx, book in ipairs(mapped.data) do books[#books + 1] = book end
            if #books < mapped.count and #wire.data > 0 then
                report(T(_("正在拉取书架（第 %1 页）"), page), #books, mapped.count)
                page = page + 1
                pullPages()
                return
            end
            report(T(_("正在写入书架（%1 本）"), #books))
            local result, rerr = Shelf.reconcile(self.id, books)
            if result then result.pushed = deleted_n end
            cb(result, rerr)
        end)
    end
    delete_job = Shelf.pushDeletes(self.id, removeOne, report, function(n)
        if cancelled then return end
        deleted_n = n
        pullPages()
    end)
    return { cancel = function()
        cancelled = true
        if job then job:cancel() end
        delete_job:cancel()
    end }
end

--- 把领域统计记录转换成 Moon 的上报协议。
--- 设备标识和 books/stats wire 字段属于 Source，不泄漏到 book.stats。
---@param rows table[]
---@param cb fun(data: table|nil, err: string|nil)
---@return table|nil
function Source:pushStatsAsync(rows, cb)
    local books, stats, seen = {}, {}, {}
    for _idx, row in ipairs(rows) do
        if not seen[row.stable_id] then
            seen[row.stable_id] = true
            books[#books + 1] = { filename = row.stable_id }
        end
        stats[#stats + 1] = {
            filename = row.stable_id,
            page = row.page,
            start_time = row.start_time,
            duration = row.duration,
            total_pages = row.total_pages,
        }
    end
    return self._client:syncStatsAsync({
        books = books,
        stats = stats,
        device_id = require("utils.device_id").ensure(),
    }, cb)
end

--- 一次拉取 Moon 账户的完整 page_stat 快照。
---@param cb fun(rows: table[]|nil, err: string|nil)
---@return table|nil
function Source:pullStatsAsync(cb)
    return self._client:getStatsAsync(function(wire, err)
        if not wire then
            cb(nil, err)
            return
        end
        local stats = type(wire.data) == "table" and wire.data.stats
        if type(stats) ~= "table" then cb(nil, _("响应无效")); return end
        local rows = {}
        -- data.stats[] = { book_filename, start_time, duration, page, total_pages }，按书按天聚合
        for _idx, item in ipairs(stats) do
            if type(item) == "table" and type(item.book_filename) == "string" and type(item.duration) == "number"
                and item.duration > 0 then
                rows[#rows + 1] = {
                    source_id = self.id,
                    stable_id = item.book_filename,
                    record_type = "page",
                    page = item.page,
                    start_time = item.start_time,
                    duration = item.duration,
                    total_pages = item.total_pages,
                }
            end
        end
        cb({ rows = rows, replace = { mode = "all_synced" } })
    end)
end

--- 按 stable_id 整体上传某本书的划线/书签。
--- Moon 的注解接口是整本覆盖语义，annotations 必须是该书的完整集合。
---@param identity BookIdentity
---@param annotations table[] KOReader 注解数组
---@param cb fun(data: table|nil, err: string|nil)
---@return table|nil
function Source:pushNotesAsync(identity, annotations, cb)
    return self._client:syncAnnotationsAsync({
        filename = identity.stable_id,
        device_id = require("utils.device_id").ensure(),
        annotations = annotations,
    }, cb)
end

--- 拉取某本书的划线/书签（服务端是该书的完整快照）。
---@param identity BookIdentity
---@param cb fun(annotations: table[]|nil, err: string|nil, meta: table|nil)
---@return table|nil
function Source:pullNotesAsync(identity, cb)
    return self._client:getAnnotationsAsync(identity.stable_id, function(wire, err)
        if not wire then
            cb(nil, err)
            return
        end
        local annotations = type(wire.data) == "table" and wire.data.annotations
        if type(annotations) ~= "table" then cb(nil, _("响应无效")); return end
        cb(annotations, nil, { authoritative = true })
    end)
end

--- 拉取云端阅读进度；云端没有进度时按 meta.empty 回调。
---@param identity BookIdentity
---@param cb fun(pos: ProgressPosition|nil, err: string|nil, meta: table|nil)
---@return table|nil
function Source:getProgressAsync(identity, cb)
    return self._client:getProgressAsync(identity.stable_id, function(wire, err)
        if not wire then
            cb(nil, err)
            return
        end
        local pos, invalid = Mapper.progress(wire)
        if pos then
            cb(pos)
        elseif invalid then
            cb(nil, _("响应无效"))
        else
            cb(nil, nil, { empty = true })
        end
    end)
end

--- 上报阅读进度：百分比、章节序号、页码与 locator 一起发。
---@param identity BookIdentity
---@param pos ProgressPosition|nil 缺省视为空位置（百分比 0）
---@param cb fun(ok: boolean|nil, err: string|nil)
---@return table|nil
function Source:putProgressAsync(identity, pos, cb)
    pos = pos or {}
    local frac = Progress.clampFraction(pos.fraction)
    -- locator 是唯一能跨设备对齐的坐标：百分比会随字号排版漂移。
    -- 不发它的话，mapper 拉回来的 locator 永远是 nil，恢复位置只能靠百分比。
    return self._client:updateProgressAsync({
        filename = identity.stable_id,
        frac = frac,
        spine = pos.chapter_idx or 0,
        page = pos.page or 0,
        offset = pos.extra and pos.extra.offset or 0,
        percent = string.format("%.2f", frac * 100) .. "%",
        locator = pos.locator,
    }, function(wire, err)
        cb(wire and true or nil, err)
    end)
end

return Moon
