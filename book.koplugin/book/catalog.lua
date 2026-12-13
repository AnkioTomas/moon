--[[--
本地目录唯一读入口：books 提供书库列表，pending_progress 提供最近阅读，
reading_stats 提供统计。

约定：
  - UI 查询经 SourceBase 的本地方法到达此处
  - 远端源只负责 sync* 把变更写入本地库；读路径与源协议解耦
  - library_mixed 打开时，列表/筛选/最近/洞察跨已启用源聚合；
    每本书仍带真实 source_id，阅读打开走属主源

@module koplugin.book.book.catalog
--]]

--- 图书馆筛选项与分类索引。
---@class BookFiltersResult
---@field data { category_counts: { category: string, count: integer }[]|nil, series_counts: { series: string, count: integer }[]|nil, author_counts: { authors: string, count: integer }[]|nil, read_counts: { status: string, count: integer }[]|nil, downloaded_count: integer|nil, hidden_count: integer|nil, source_counts: { source_id: string, name: string, count: integer }[]|nil }|nil

--- 图书馆 / 书城列表查询参数。
--- 未使用的筛选项传 nil 或空串；源不支持的项可忽略。
---@class BookListOpts
---@field root string|nil 本地目录查询根
---@field page number|nil 页码，从 1 起
---@field page_size number|nil 每页条数（须与网格容量一致）
---@field search string|nil 关键词搜索
---@field scope number|nil 书城搜索范围（wechat：0 全部 / 10 电子书 / 16 网文 / 14 听书 等）
---@field series string|nil 按系列筛选
---@field category string|nil 按分类筛选
---@field uncategorized boolean|nil 只查询 category 为 NULL/空串的未分类桶
---@field unseries boolean|nil 只查询 series 为 NULL/空串的无系列桶
---@field author string|nil 按作者筛选（authors 整串精确匹配）
---@field unauthor boolean|nil 只查询 authors 为 NULL/空串的未知作者桶
---@field read_status "read"|"unread"|nil 按独立阅读状态筛选
---@field hidden boolean|nil 只查软删除的书；缺省只查未软删除的
---@field downloaded boolean|nil 只查询已下载到本地的书（口径同 BookDB.isDownloaded）
---@field offline_only boolean|nil 离线书架：只列能离线读的行（源书架缓存 ∪ 已下载 ∪ 卷行），只作用于声明 shelf_cache 的源（05 A4）
---@field source_id string|nil 混合模式下按书行所属源筛选
---@field force boolean|nil 强制重扫、忽略扫描缓存（本地源手动刷新）
---@field sort "title"|"author"|"recent_read"|"recent_added"|nil 排序字段
---@field sort_desc boolean|nil 是否降序

--- 日历某一天的阅读摘要。
---@class StatsCalendarDay
---@field duration_seconds number|nil 当日阅读秒数（>0 则日历格高亮）
---@field duration_text string|nil 当日时长文案（日详情标题）
---@field pages number|nil 当日翻页数
---@field hours number[]|nil 本机记录按小时的秒数（24 格，[1] 为 0 点）；只有云端时长的日子为 nil
---@field books Book[]|nil 日详情书单（含云端单书按日时长）

--- 阅读日历（insight 页月历）。
---@class StatsCalendar
---@field initial_ym string 初始年月，格式 YYYY-MM
---@field days table<string, StatsCalendarDay> 键为 YYYY-MM-DD

--- 阅读统计总览 KPI（insight 页英雄区 + 次级指标）。
---@class StatsTotal
---@field has_data boolean 是否有可展示的统计数据
---@field total_pages number|nil 累计阅读页数
---@field total_seconds number|nil 总阅读秒数
---@field total_text string|nil 总阅读时长文案（英雄区大字）
---@field last7_text string|nil 近 7 天阅读时长文案
---@field longest_day_text string|nil 单日最长阅读时长文案

--- 阅读洞察整页数据（总览 KPI + 日历），由 Catalog.toInsight 从 reading_stats 聚合产出。
---@class StatsInsight
---@field has_data boolean 是否有统计；false 时 insight 页显示空态
---@field total StatsTotal 总览 KPI
---@field calendar StatsCalendar 月历与日书单
---@field sessions table[] 近一年本机阅读段（Calc.sessions）
---@field finished table[] 读完的书（StatsDB.progressBooks）
---@field reading table[] 在读的书，最近阅读在前

--- readingInsight 返回包装；失败走第二返回值 err。
---@class BookInsightResult
---@field data StatsInsight|nil

--- 列表响应（图书馆 / 书城 / 最近阅读）。
---@class BookListResult
---@field count number|nil 符合条件的总条数（分页用）
---@field data Book[]|nil 本页书籍；无数据时为空表

require("l10n").apply()

local _ = require("gettext")

local Catalog = {}

--- 构造标准 BookListResult。
---@param books Book[]|nil
---@param count number|nil
---@return BookListResult
function Catalog.listResult(books, count)
    local data = books or {}
    return {
        data = data,
        count = tonumber(count) or #data,
    }
end

--- 简易模板替换（离线测试的 LuaJIT 无 table.pack，不能依赖 ffi/util.template）。
---@param fmt string
---@return string
local function T(fmt, a1, a2)
    local s = tostring(fmt)
    if a1 ~= nil then s = s:gsub("%%1", tostring(a1), 1) end
    if a2 ~= nil then s = s:gsub("%%2", tostring(a2), 1) end
    return s
end

--- 时长格式化（秒 → 「N小时N分钟」/「N分钟」）。
---@param seconds number|nil
---@return string
function Catalog.formatDuration(seconds)
    local sec = math.floor(tonumber(seconds) or 0)
    if sec <= 0 then
        return T(_("%1分钟"), 0)
    end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h > 0 then
        return T(_("%1小时%2分钟"), h, m)
    end
    return T(_("%1分钟"), math.max(1, m))
end

--- 累计总量格式化：100 小时起省略分钟，1 万小时起写「X.X万小时」，窄卡放得下。
---@param seconds number|nil
---@return string
function Catalog.formatTotal(seconds)
    local h = math.floor((tonumber(seconds) or 0) / 3600)
    if h < 100 then
        return Catalog.formatDuration(seconds)
    end
    if h < 10000 then
        return T(_("%1小时"), h)
    end
    return T(_("%1万小时"), string.format("%.1f", math.floor(h / 1000) / 10))
end

--- 展示查询范围：混合 → 已启用源 id 列表；否则原样返回 preferred_id。
--- 单元素列表收成字符串，SQL 走 `=` 而不是 `IN`。
---@param preferred_id string|string[]|nil
---@return string|string[]|nil
function Catalog.libraryScope(preferred_id)
    if not require("utils.settings").get("source").library_mixed then
        return preferred_id
    end
    local ids = {}
    for _idx, meta in ipairs(require("source.registry").listEnabled()) do
        ids[#ids + 1] = meta.id
    end
    if #ids == 1 then
        return ids[1]
    end
    return ids
end

--- books 表行 → Book。
---@param row table|nil
---@param source_id string|nil 行内缺 source_id 时使用
---@return Book|nil
local function toBook(row, source_id)
    if type(row) ~= "table" or type(row.stable_id) ~= "string" or row.stable_id == "" then
        return nil
    end
    return {
        source_id = row.source_id or source_id,
        stable_id = row.stable_id,
        title = row.title,
        authors = row.authors,
        intro = row.intro,
        category = row.category,
        series = row.series,
        percent = tonumber(row.percent) or 0,
        read_state = tonumber(row.read_state) or 0,
        path = row.path,
        inserted_at = row.inserted_at,
        downloaded = row.downloaded,
        -- 书架缓存标记由源的书架投影给出（查询期算出的展示字段，不是 books 列）。
        cache_mark = row.cache_mark == true,
        chapter_idx = row.chapter_idx,
        chapter_title = row.chapter_title,
        page = row.page,
        total_pages = row.total_pages,
    }
end

--- books 表行 → BookListResult。
---@param rows table[]|nil
---@param count number|nil
---@param source_id string|nil 行内缺 source_id 时使用
---@return BookListResult
function Catalog.toList(rows, count, source_id)
    local books = {}
    for _idx, row in ipairs(rows or {}) do
        local book = toBook(row, source_id)
        if book then
            books[#books + 1] = book
        end
    end
    return Catalog.listResult(books, tonumber(count) or #books)
end

--- 阅读统计聚合 → StatsInsight。
---@param source_id string|string[] 单源字符串或多源列表
---@param summary table|nil
---@param daily table[]|nil
---@param daily_books table[]|nil
---@param hourly table<string, number[]>|nil StatsDB.hourlyBySource
---@param extra table|nil { session_rows, finished, reading }
---@return StatsInsight
function Catalog.toInsight(source_id, summary, daily, daily_books, hourly, extra)
    extra = extra or {}
    local has_data = (tonumber(summary and summary.total_seconds) or 0) > 0
    local days = {}
    for _idx, d in ipairs(daily or {}) do
        if type(d.ymd) == "string" then
            days[d.ymd] = {
                duration_seconds = tonumber(d.seconds) or 0,
                duration_text = Catalog.formatDuration(d.seconds),
                pages = tonumber(d.pages) or 0,
                hours = hourly and hourly[d.ymd],
                books = {},
            }
        end
    end
    local BookDB = require("book.books_db")
    -- 全部历史的（天，书）可达上千行，书却只有几十本：按书查一次，否则 UI 线程上逐行查库。
    local metas, fractions = {}, {}
    local function appendBook(day, b)
        if day and type(b.stable_id) == "string" and b.stable_id ~= "" then
            local sid = b.source_id or source_id
            local key = tostring(sid) .. "\0" .. b.stable_id
            if metas[key] == nil then
                metas[key] = type(sid) == "string" and BookDB.get(sid, b.stable_id) or false
            end
            local meta = metas[key] or nil
            local max_total = tonumber(b.max_total_pages) or 0
            local percent = 0
            if max_total > 0 then
                percent = math.floor((tonumber(b.max_page) or 0) * 100 / max_total + 0.5)
                if percent > 100 then
                    percent = 100
                end
            elseif type(sid) == "string" then
                -- 只有云端时长的那天没有页坐标，退回当前阅读进度
                if fractions[key] == nil then
                    local progress = require("book.progress_db").get(sid, b.stable_id)
                    fractions[key] = progress and tonumber(progress.fraction) or false
                end
                if fractions[key] then
                    percent = math.floor(fractions[key] * 100 + 0.5)
                end
            end
            local title = meta and meta.title or nil
            if not title or title == "" then
                title = (b.stable_id:match("([^/]+)$") or b.stable_id):gsub("%.[^.]+$", "")
            end
            day.books[#day.books + 1] = {
                source_id = sid,
                stable_id = b.stable_id,
                title = title,
                authors = meta and meta.authors or nil,
                percent = percent,
                duration_seconds = tonumber(b.seconds) or 0,
                duration_text = Catalog.formatDuration(b.seconds),
            }
        end
    end
    for _idx, b in ipairs(daily_books or {}) do
        appendBook(type(b.ymd) == "string" and days[b.ymd] or nil, b)
    end
    local total_seconds = tonumber(summary and summary.total_seconds) or 0
    return {
        has_data = has_data,
        total = {
            has_data = has_data,
            total_pages = tonumber(summary and summary.total_pages) or 0,
            total_seconds = total_seconds,
            total_text = Catalog.formatDuration(total_seconds),
            last7_text = Catalog.formatDuration(summary and summary.last7_seconds),
            longest_day_text = Catalog.formatDuration(summary and summary.longest_day_seconds),
        },
        calendar = {
            initial_ym = os.date("%Y-%m"),
            days = days,
        },
        sessions = require("book.insight_calc").sessions(extra.session_rows or {}),
        finished = extra.finished or {},
        reading = extra.reading or {},
    }
end

---@param scope string|string[]|nil
---@return boolean
local function validScope(scope)
    return type(scope) == "string" and scope ~= ""
        or type(scope) == "table" and #scope > 0
end

--- 下一 tick 解析展示范围再查询：范围无效时 cb(nil, "invalid source_id")，否则 fn(scope)。
---@param source_id string
---@param cb fun(data: any, err: string|nil)
---@param fn fun(scope: string|string[])
---@return { cancel: fun() }
local function deferScoped(source_id, cb, fn)
    local cancelled = false
    require("ui/uimanager"):nextTick(require("ui.guard").wrap("catalog defer", function()
        if cancelled then
            return
        end
        local scope = Catalog.libraryScope(source_id)
        if not validScope(scope) then
            cb(nil, "invalid source_id")
            return
        end
        ---@cast scope string|string[]
        fn(scope)
    end))
    return { cancel = function()
            cancelled = true
        end }
end

--- 章节型源 id（已下载要按章节登齐判定）。
---@return string[]
local function chapterSources()
    local ids = {}
    for _idx, meta in ipairs(require("source.registry").list()) do
        if meta.type == "chapter" then ids[#ids + 1] = meta.id end
    end
    return ids
end

--- 本次查询真正覆盖的源 id：source_id 筛选再收窄一层（混合模式时 scope 是多源列表）。
---@param scope string|string[]
---@param filter string|nil opts.source_id
---@return string[]
local function scopedIds(scope, filter)
    if type(filter) == "string" and filter ~= "" then return { filter } end
    if type(scope) == "table" then return scope end
    if type(scope) == "string" and scope ~= "" then return { scope } end
    return {}
end

--- 解析不出实例的源（未知 id、禁用中、第三方初始化失败）按「没声明 shelf_cache」处理，
--- 只记一次警告，书库照常出列；源实现抛错则一路冒到入口。
---@type table<string, boolean>
local resolve_warned = {}
---@param id string
---@return BookSource|nil
local function resolveSource(id)
    local source = require("source.registry").resolve(id)
    if source then return source end
    if not resolve_warned[id] then
        resolve_warned[id] = true
        require("utils.log").warn("catalog shelf cache: source " .. tostring(id) .. " unavailable")
    end
    return nil
end

--- 声明了 shelf_cache 且实现了 shelfCache 的源 id（只看能力，不构建投影）。
--- 「源声明了能力」与「实现了方法」两个条件都要满足；未声明 / 未实现的源直接跳过。
--- 投影要拉缓存索引，hasShelfCache 这种每次查询都跑的判断不能为它全量构建（05 A4 / 10）。
---@param ids string[]
---@return table<string, boolean>
function Catalog.shelfCacheSources(ids)
    local out = {}
    for _idx, id in ipairs(ids or {}) do
        if type(id) == "string" and id ~= "" and out[id] == nil then
            local source = resolveSource(id)
            local caps = source and type(source.capabilities) == "function" and source:capabilities()
            if caps and caps.shelf_cache == true and type(source.shelfCache) == "function" then
                out[id] = true
            end
        end
    end
    return out
end

--- 声明了 shelf_cache 的源的书架投影（同步、只读本地记忆，缺省不触网）。
--- 投影不可用（未配置 / 缓存插件缺失 / 索引取不到）时该源不出现在结果里；
--- 调用方要用声明集合（shelfCacheSources）区分「没声明」与「声明了但这次没投影」。
---@param ids string[]
---@return table<string, ShelfCacheProjection> source_id → 投影
function Catalog.shelfCaches(ids)
    local out = {}
    for id in pairs(Catalog.shelfCacheSources(ids)) do
        local source = resolveSource(id)
        local projection = source and source:shelfCache()
        if type(projection) == "table" then out[id] = projection end
    end
    return out
end

--- 范围内是否有源声明了书架缓存（离线书架的触发条件之一，见 desktop.pages.library）。
--- 只看能力声明，不看这一次有没有投影：投影为 nil 时离线过滤仍要生效（05 A4）。
---@param scope string|string[]
---@return boolean
function Catalog.hasShelfCache(scope)
    return next(Catalog.shelfCacheSources(scopedIds(scope, nil))) ~= nil
end

--- 行是否在源的书架投影里；值是查询期算出的展示字段，不是 books 列。
---@param shelves table<string, ShelfCacheProjection>
---@param source_id string|nil
---@param stable_id string|nil
---@return boolean|nil
local function cachedMark(shelves, source_id, stable_id)
    local projection = source_id and shelves[source_id]
    if not projection or type(stable_id) ~= "string" then return nil end
    return (projection.mark or {})[stable_id] == true or nil
end

--- 单条 IN 的参数个数：SQLite 默认上限 999 个绑定参数，别的筛选与下载子句也要占位。
local CACHE_IN_CHUNK = 500

--- 离线可见集 where 片段：已缓存 series ∪ 已下载 ∪ 卷行（stable_id 含 ':'）。
--- 只约束声明了 shelf_cache 的源；同范围里其它源的行原样放行（05 A4）。
--- 投影为 nil / 空集合时只去掉 IN 部分，已下载与卷行仍然放行：不能因为这次没拿到
--- 缓存索引就把整架书都列出来（点开即死路）或不加过滤。
---@param BookDB table book.books_db
---@param ids string[] 本次查询覆盖的源
---@param shelves table<string, ShelfCacheProjection> 源 id → 投影（可能缺）
---@param declaring table<string, boolean> 声明了 shelf_cache 的源（决定收不收窄）
---@param chapter_sources string[]|nil
---@param args table where 绑定参数（追加）
---@return string|nil 没有声明 shelf_cache 的源时返回 nil（一行不改）
local function offlineClause(BookDB, ids, shelves, declaring, chapter_sources, args)
    chapter_sources = chapter_sources or {}
    local declaring_ids, series, all = {}, {}, true
    for _idx, id in ipairs(ids) do
        if declaring[id] then
            declaring_ids[#declaring_ids + 1] = id
            local projection = shelves[id]
            for stable_id in pairs(projection and projection.series_ids or {}) do
                series[#series + 1] = tostring(stable_id)
            end
        else
            all = false
        end
    end
    if #declaring_ids == 0 then return nil end
    table.sort(series)
    local head = ""
    if not all then
        table.sort(declaring_ids)
        local marks = {}
        for _idx, id in ipairs(declaring_ids) do
            marks[#marks + 1] = "?"
            args[#args + 1] = id
        end
        head = "b.source_id NOT IN (" .. table.concat(marks, ",") .. ") OR "
    end
    -- series 可能上千条：按块拆成多个 OR 组，绑定参数总数就不会撞上 SQLite 的上限。
    local chunks = {}
    for start = 1, #series, CACHE_IN_CHUNK do
        local marks = {}
        for i = start, math.min(start + CACHE_IN_CHUNK - 1, #series) do
            marks[#marks + 1] = "?"
            args[#args + 1] = series[i]
        end
        chunks[#chunks + 1] = "b.stable_id IN (" .. table.concat(marks, ",") .. ")"
    end
    if #chunks == 0 then chunks[1] = "0" end
    local downloaded = BookDB.downloadedClause(chapter_sources, args)
    return "(" .. head .. "(" .. table.concat(chunks, " OR ") .. ")"
        .. " OR " .. downloaded
        .. " OR instr(b.stable_id, ':') > 0)"
end

--- 一条查询结果 → 书架行（random 与分页共用同一字段映射，避免两处漂移）。
---@param result table DB.query 的结果集
---@param index integer 行号
---@param shelves table<string, ShelfCacheProjection>
---@return Book
local function listRow(result, index, shelves)
    return {
        source_id = result[1][index],
        stable_id = result[2][index],
        title = result[3][index],
        authors = result[4][index],
        percent = tonumber(result[5][index]) or 0,
        category = result[6][index],
        series = result[7][index],
        intro = result[8][index],
        cover = result[9][index],
        inserted_at = tonumber(result[10][index]) or 0,
        read_state = tonumber(result[11][index]) or 0,
        path = result[12][index],
        top = tonumber(result[13][index]) or 0,
        downloaded = tonumber(result[14][index]) == 1,
        cache_mark = cachedMark(shelves, result[1][index], result[2][index]),
        deleted = 0,
    }
end

--- 书库分页查询：books 筛选 + LEFT JOIN pending_progress 取进度与最近阅读排序；每行带 downloaded。
---@param source_id string|string[]
---@param opts table|nil limit/offset/sort/sort_desc/chapter_sources 及 BookListOpts 的筛选项
---@return table[] rows, number count, string|nil err 查询出错时 rows 为空表、err 非空（区别于真的 0 本）
function Catalog.listBooks(source_id, opts)
    opts = opts or {}
    local DB = require("utils.db")
    local BookDB = require("book.books_db")
    require("book.progress_db")
    local where, args = DB.sourceClause("b.source_id", source_id)
    -- 书架缓存投影：在线用来标「已缓存」，离线用来收窄可见集；两者都只问声明了 shelf_cache 的源。
    local ids = scopedIds(source_id, opts.source_id)
    local declaring = Catalog.shelfCacheSources(ids)
    local shelves = Catalog.shelfCaches(ids)
    -- 所有排序都只列在架书。「最近阅读」只是排序，不是「有进度的都算」：
    -- 卷行（Kavita seriesId:chapterId）是进度身份、不是书架成员，它的最近阅读时间由
    -- 源写在容器行上（Kavita 系列行），列表里出现的是系列（点开再选卷）。
    if opts.hidden then
        -- 软删除筛选：连同可恢复的书源墓碑（deleted=1）一起列出，删掉的书能从详情恢复（#206）；
        -- local / webdav 的墓碑归各自同步流程管，不在这里列。
        where = where .. " AND (b.hidden=1 OR (b.deleted=1 AND b.source_id<>'local'))"
    else
        where = where .. " AND b.deleted=0 AND b.hidden=0"
    end
    if type(opts.source_id) == "string" and opts.source_id ~= "" then
        where = where .. " AND b.source_id=?"
        args[#args + 1] = opts.source_id
    end
    if opts.uncategorized then
        where = where .. " AND (b.category IS NULL OR b.category='')"
    elseif opts.category and opts.category ~= "" then
        where = where .. " AND b.category=?"
        args[#args + 1] = opts.category
    end
    if opts.unseries then
        where = where .. " AND (b.series IS NULL OR b.series='')"
    elseif opts.series and opts.series ~= "" then
        where = where .. " AND b.series=?"
        args[#args + 1] = opts.series
    end
    if type(opts.dir) == "string" and opts.dir ~= "" then
        -- 只取该目录下直接放的书；substr 按字符计，前缀长度也要按字符数。
        local prefix = opts.dir .. "/"
        local chars = select(2, prefix:gsub("[^\128-\191]", ""))
        local expr, root_args = Catalog.folderPathExpr("b", opts.root)
        where = where .. " AND substr(" .. expr .. ", 1, ?)=? AND instr(substr(" .. expr .. ", ?), '/')=0"
        for i = 1, 2 do
            for _idx, a in ipairs(root_args) do args[#args + 1] = a end
            if i == 1 then
                args[#args + 1] = chars
                args[#args + 1] = prefix
            else
                args[#args + 1] = chars + 1
            end
        end
    end
    if opts.unauthor then
        where = where .. " AND (b.authors IS NULL OR b.authors='')"
    elseif opts.author and opts.author ~= "" then
        where = where .. " AND b.authors=?"
        args[#args + 1] = opts.author
    end
    if opts.search and opts.search ~= "" then
        where = where .. [[ AND (b.title LIKE ? ESCAPE '\' OR b.authors LIKE ? ESCAPE '\' OR b.stable_id LIKE ? ESCAPE '\')]]
        local like = "%" .. opts.search:gsub("([%%_\\])", "\\%1") .. "%"
        args[#args + 1] = like
        args[#args + 1] = like
        args[#args + 1] = like
    end
    if opts.read_status == "read" then
        where = where .. " AND b.read_state=1"
    elseif opts.read_status == "unread" then
        where = where .. " AND b.read_state<>1"
    elseif opts.read_status == "new" then
        where = where .. " AND b.read_state<>1 AND COALESCE(p.fraction, 0)<=0"
    end
    if opts.downloaded then
        where = where .. " AND " .. BookDB.downloadedClause(opts.chapter_sources, args)
    end
    if opts.offline_only then
        -- 放在 where 里（不是 SELECT）：count 与 select 共用，分页与总数自动一致。
        local clause = offlineClause(BookDB, ids, shelves, declaring, opts.chapter_sources, args)
        if clause then where = where .. " AND " .. clause end
    end
    -- 一律 LEFT JOIN：「最近阅读」按 max(本机进度时间, 云端最近阅读时间 b.read_at) 倒序，
    -- 都没有的书排在后面按加入时间倒序。首页「最近阅读 / 当前阅读」走 ProgressDB.recent，仍只列有进度的书。
    local join = " LEFT JOIN pending_progress p ON p.source_id=b.source_id AND p.stable_id=b.stable_id"
    local limit = tonumber(opts.limit) or 0
    local offset = tonumber(opts.offset) or 0
    -- random：跳过 COUNT（total 回 0）、ORDER BY RANDOM()；首页抽书专用，勿给分页列表。
    local total = 0
    if not opts.random then
        local count_raw = DB.rowexec("SELECT COUNT(*) FROM books b" .. join .. " WHERE " .. where .. ";", unpack(args))
        if count_raw == nil then
            return {}, 0, "query failed"
        end
        total = tonumber(count_raw) or 0
        if total == 0 then
            return {}, 0
        end
    end
    -- 置顶的书永远排最前（b.top DESC 打头），其余按所选排序。
    local sort_sql = {
        title = "b.top DESC, COALESCE(b.title, '') COLLATE NOCASE %s, b.stable_id ASC",
        author = "b.top DESC, COALESCE(b.authors, '') COLLATE NOCASE %s, COALESCE(b.title, '') COLLATE NOCASE %s, b.stable_id ASC",
        recent_read = "b.top DESC, MAX(COALESCE(p.updated_at, 0), b.read_at) DESC, b.inserted_at DESC, b.stable_id ASC",
        recent_added = "b.top DESC, b.inserted_at DESC, b.stable_id ASC",
    }
    local order = opts.random and "RANDOM()" or (sort_sql[opts.sort] or sort_sql.recent_added)
        :gsub("%%s", opts.sort_desc and "DESC" or "ASC")
    -- SELECT 里的占位符排在 WHERE 之前，绑定参数也要按这个顺序拼。
    local sel_args = {}
    local downloaded = BookDB.downloadedClause(opts.chapter_sources or {}, sel_args)
    local sel = [[SELECT b.source_id, b.stable_id, b.title, b.authors,
                        COALESCE(p.fraction * 100, 0),
                        b.category, b.series, b.intro, b.cover, b.inserted_at,
                        b.read_state, b.path, b.top, ]] .. downloaded .. [[
                   FROM books b]] .. join .. [[
                   WHERE ]] .. where .. " ORDER BY " .. order
    for _idx, v in ipairs(args) do sel_args[#sel_args + 1] = v end
    if limit > 0 then
        sel = sel .. " LIMIT ? OFFSET ?"
        sel_args[#sel_args + 1] = limit
        sel_args[#sel_args + 1] = math.max(0, offset)
    end
    local result, nrows = DB.query(sel .. ";", unpack(sel_args))
    if not result then
        return {}, 0, "query failed"
    end
    local rows = {}
    for i = 1, nrows do
        rows[i] = listRow(result, i, shelves)
    end
    return rows, total
end

--- 图书馆分页 / 搜索 / 筛选。
---@param source_id string
---@param opts BookListOpts|nil
---@param cb fun(data: BookListResult|nil, err: string|nil)
---@return { cancel: fun() }
function Catalog.listLibraryAsync(source_id, opts, cb)
    opts = opts or {}
    local page = math.max(1, tonumber(opts.page) or 1)
    local page_size = math.max(1, tonumber(opts.page_size) or 24)
    return deferScoped(source_id, cb, function(scope)
        local rows, count, err = Catalog.listBooks(scope, {
            category = opts.category,
            uncategorized = opts.uncategorized,
            series = opts.series,
            unseries = opts.unseries,
            author = opts.author,
            unauthor = opts.unauthor,
            search = opts.search,
            read_status = opts.read_status,
            downloaded = opts.downloaded,
            offline_only = opts.offline_only,
            hidden = opts.hidden,
            chapter_sources = chapterSources(),
            source_id = opts.source_id,
            sort = opts.sort,
            sort_desc = opts.sort_desc,
            limit = page_size,
            offset = (page - 1) * page_size,
        })
        if err then
            -- 库查询出错不能显示成「0 本」：交给图书馆页显示「加载失败」。
            cb(nil, _("加载失败"))
            return
        end
        cb(Catalog.toList(rows, count, type(scope) == "string" and scope or nil))
    end)
end

local FOLDER_COVERS = { "cover.jpg", "cover.jpeg", "cover.png" }

--- 文件夹约定封面：目录里的 cover.jpg / cover.png。
---@param dir string
---@return string|nil
local function folderCover(dir)
    local lfs = require("libs/libkoreader-lfs")
    for _idx, name in ipairs(FOLDER_COVERS) do
        local path = dir .. "/" .. name
        if lfs.attributes(path, "mode") == "file" then return path end
    end
end

--- 夹内某本书可当文件夹封面的路径：本地缓存优先，其次库里的 cover URL。
---@param stable_id string|nil
---@param cover_url string|nil
---@return string|nil
local function folderBookCover(stable_id, cover_url)
    if type(stable_id) == "string" and stable_id ~= "" then
        local cached = require("utils.paths").coverPath(stable_id, "local")
        if require("libs/libkoreader-lfs").attributes(cached, "mode") == "file" then
            return cached
        end
    end
    if type(cover_url) == "string" and cover_url ~= "" then return cover_url end
end

--- 文件夹视图用的书路径：已落盘的取 path，WebDAV 远端未下载的书（path 为空）取下载后会在的 root/相对路径。
---@param alias string
---@param root string|nil
---@return string expr, any[] args
function Catalog.folderPathExpr(alias, root)
    if not root or root == "" then return alias .. ".path", {} end
    return "COALESCE(" .. alias .. ".path, CASE WHEN " .. alias .. ".stable_id LIKE 'webdav://%' THEN ? || '/' || substr("
        .. alias .. ".stable_id, 10) END)", { root }
end

--- 本地书库的文件夹视图一页：先列 dir 下的子文件夹（按名称），再列目录里直接放的书。
--- 子文件夹以 { is_folder = true, title, dir, cover } 条目返回：约定 cover.jpg/png 优先，
--- 否则用夹内（含子目录）最近阅读那本有封面的书。
---@param source_id string
---@param opts { dir: string, root?: string, page: number|nil, page_size: number|nil, sort: string|nil }
---@param cb fun(data: BookListResult|nil, err: string|nil)
---@return { cancel: fun() }
function Catalog.folderPageAsync(source_id, opts, cb)
    local page = math.max(1, tonumber(opts.page) or 1)
    local page_size = math.max(1, tonumber(opts.page_size) or 24)
    local dir = opts.dir
    return deferScoped(source_id, cb, function(scope)
        local DB = require("utils.db")
        local where, args = DB.sourceClause("books.source_id", scope)
        local prefix = dir .. "/"
        -- 范围比较取出前缀下的全部路径（\255 大于任何 UTF-8 字节）。
        local expr, root_args = Catalog.folderPathExpr("books", opts.root)
        local qargs = {}
        local function push(list) for _idx, a in ipairs(list) do qargs[#qargs + 1] = a end end
        push(root_args)
        push(args)
        push(root_args)
        qargs[#qargs + 1] = prefix
        push(root_args)
        qargs[#qargs + 1] = prefix .. "\255"
        -- 顺带取 stable_id / cover / 最近阅读时间，给没约定封面的文件夹挑最近读过的书封面。
        local result, nrows = DB.query(
            "SELECT " .. expr .. ", books.stable_id, books.cover,"
                .. " MAX(COALESCE(p.updated_at, 0), books.read_at)"
                .. " FROM books LEFT JOIN pending_progress p"
                .. " ON p.source_id=books.source_id AND p.stable_id=books.stable_id"
                .. " WHERE " .. where
                .. " AND books.source_id='local' AND books.deleted=0 AND books.hidden=0"
                .. " AND " .. expr .. ">=? AND " .. expr .. "<?;",
            unpack(qargs)
        )
        local counts, names, recent = {}, {}, {}
        for i = 1, nrows or 0 do
            local name = tostring(result[1][i] or ""):sub(#prefix + 1):match("^([^/]+)/")
            if name then
                if not counts[name] then names[#names + 1] = name end
                counts[name] = (counts[name] or 0) + 1
                local cover = folderBookCover(result[2][i], result[3][i])
                if cover then
                    local at = tonumber(result[4][i]) or 0
                    local cur = recent[name]
                    if not cur or at > cur.at then
                        recent[name] = { at = at, cover = cover }
                    end
                end
            end
        end
        table.sort(names, function(a, b)
            local la, lb = a:lower(), b:lower()
            if la ~= lb then return la < lb end
            return a < b
        end)
        local start = (page - 1) * page_size
        local entries = {}
        for i = start + 1, math.min(#names, start + page_size) do
            local full = prefix .. names[i]
            local picked = recent[names[i]]
            entries[#entries + 1] = {
                is_folder = true, title = names[i], dir = full,
                cover = folderCover(full) or (picked and picked.cover) or nil,
                count = counts[names[i]],
            }
        end
        local need = page_size - #entries
        local rows, total, err = Catalog.listBooks(scope, {
            dir = dir,
            root = opts.root,
            source_id = "local",
            sort = opts.sort,
            limit = need > 0 and need or 1,
            offset = need > 0 and math.max(0, start - #names) or 0,
        })
        if err then
            cb(nil, _("加载失败"))
            return
        end
        if need > 0 then
            for _idx, book in ipairs(Catalog.toList(rows, total, type(scope) == "string" and scope or nil).data) do
                entries[#entries + 1] = book
            end
        end
        cb(Catalog.listResult(entries, #names + (tonumber(total) or 0)))
    end)
end

--- 一列的分组计数（图书馆作者 / 系列 / 分类页签）；只算这一列，切页签不连带算全部筛选聚合。
--- with_covers 时每行再带 books：该组最多 3 本，给文件夹里的封面。封面查询失败时 books 为空，计数照旧。
---@param source_id string
---@param column "authors"|"series"|"category"
---@param cb fun(rows: table[]|nil, err: string|nil) 行带 [column] 与 count；with_covers 时还有 books
---@param with_covers boolean|nil
---@return { cancel: fun() }
function Catalog.groupCountsAsync(source_id, column, cb, with_covers)
    return deferScoped(source_id, cb, function(scope)
        local BookDB = require("book.books_db")
        local rows = BookDB.countsBy(column, scope)
        if with_covers then
            local samples = BookDB.samplesBy(column, scope, 3)
            for i = 1, #rows do
                rows[i].books = samples[rows[i][column] or ""] or {}
            end
        end
        cb(rows)
    end)
end

--- 状态筛选下拉用的计数（阅读状态 / 已下载 / 隐藏 / 混合时各源）。
--- 分类 / 系列 / 作者分组走 groupCountsAsync，打开状态菜单时不要拖三条全库 GROUP BY。
---@param source_id string
---@param cb fun(data: BookFiltersResult|nil, err: string|nil)
---@return { cancel: fun() }
function Catalog.filtersAsync(source_id, cb)
    return deferScoped(source_id, cb, function(scope)
        local BookDB = require("book.books_db")
        local data = {
            read_counts = BookDB.readStatusCountsBySource(scope),
            downloaded_count = BookDB.downloadedCountBySource(scope, chapterSources()),
            hidden_count = BookDB.hiddenCountBySource(scope),
        }
        -- 仅多源混合时给出源分组；顺序跟已启用列表，册数来自聚合。
        if type(scope) == "table" then
            local by_id = {}
            for _idx, row in ipairs(BookDB.sourceCountsBySource(scope)) do
                by_id[row.source_id] = row.count
            end
            local Registry = require("source.registry")
            local source_counts = {}
            for _idx, meta in ipairs(Registry.listEnabled()) do
                local name = meta.name
                if type(name) ~= "string" or name == "" then
                    name = meta.id
                end
                source_counts[#source_counts + 1] = {
                    source_id = meta.id,
                    name = name,
                    count = by_id[meta.id] or 0,
                }
            end
            data.source_counts = source_counts
        end
        cb({ data = data })
    end)
end

--- 首页书架：第一本当前阅读，其余在读；source 无效时带错误文案。
---@param source_id string|nil
---@param limit number|nil
---@return Book|nil
---@return Book[]
---@return string|nil
function Catalog.recentShelf(source_id, limit)
    if not validScope(Catalog.libraryScope(source_id)) then
        return nil, {}, _("当前数据源不可用")
    end
    local rows = Catalog.recentRows(source_id, limit or 24)
    if #rows == 0 then return nil, {}, nil end
    -- 「当前阅读」= 最近读的那一卷（分卷封面）：最近一条本身就是卷就用它；
    -- 最近一条是系列行（服务端只给系列级聚合）时，退到该系列最新的一卷，
    -- 但只认还没读完的卷：读完的卷不能冒充「正在读」（另一台设备读到新卷时尤其明显）。
    local first = rows[1]
    local first_parent = Catalog.volumeParent(first.source_id, first.stable_id)
    local first_key = first_parent or first.stable_id
    local hero = first
    if not first_parent then
        for _idx, book in ipairs(rows) do
            if Catalog.volumeParent(book.source_id, book.stable_id) == first_key
                and (tonumber(book.percent) or 0) < 100 then
                hero = book
                break
            end
        end
    end
    -- 「最近阅读」= 系列行（系列封面），点开再由源给出选卷；当前阅读的那一部不重复列。
    local cards = {}
    for _idx, book in ipairs(Catalog.collapseVolumes(rows)) do
        local key = Catalog.volumeParent(book.source_id, book.stable_id) or book.stable_id
        if key ~= first_key then cards[#cards + 1] = book end
    end
    return hero, cards, nil
end

--- 卷身份 → 所属系列 id；源用可选方法 `volumeParent` 声明（Kavita：seriesId:chapterId）。
---@param source_id string|nil
---@param stable_id string|nil
---@return string|nil
function Catalog.volumeParent(source_id, stable_id)
    if type(source_id) ~= "string" or source_id == "" or type(stable_id) ~= "string" then
        return nil
    end
    local source = require("source.registry").resolve(source_id)
    if not source or type(source.volumeParent) ~= "function" then return nil end
    local parent = source:volumeParent(stable_id)
    if type(parent) == "string" and parent ~= "" and parent ~= stable_id then return parent end
    return nil
end

--- 卷行归并成它的系列行：同一系列只留最近一条；系列行缺进度时沿用卷行的百分比。
---@param books Book[]
---@return Book[]
function Catalog.collapseVolumes(books)
    local BookDB = require("book.books_db")
    local ProgressDB = require("book.progress_db")
    local out, seen = {}, {}
    for _idx, book in ipairs(books) do
        local parent = Catalog.volumeParent(book.source_id, book.stable_id)
        local key = book.source_id .. "\31" .. (parent or book.stable_id)
        if not seen[key] then
            seen[key] = true
            local series = parent and toBook(BookDB.get(book.source_id, parent), book.source_id)
            if series then
                -- 系列行有聚合进度就用它；没有（还没同步过）才沿用卷行的百分比。
                local progress = ProgressDB.get(book.source_id, parent)
                local fraction = progress and tonumber(progress.fraction)
                if fraction == nil then fraction = (tonumber(book.percent) or 0) / 100 end
                series.percent = math.floor(fraction * 100 + 0.5)
                series.chapter_idx = progress and progress.chapter_idx
                series.chapter_title = progress and progress.chapter_title
                series.downloaded = book.downloaded
                out[#out + 1] = series
            else
                out[#out + 1] = book
            end
        end
    end
    return out
end

--- 最近阅读的原始行（可能同时含卷行与系列行，顺序 = 最近的阅读事件）。
---@param source_id string|string[]|nil
---@param limit number|nil
---@return Book[]
function Catalog.recentRows(source_id, limit)
    local scope = Catalog.libraryScope(source_id)
    if not validScope(scope) then
        return {}
    end
    ---@cast scope string|string[]
    local progress_rows = require("book.progress_db").recent(scope, limit)
    local books = {}
    local BookDB = require("book.books_db")
    local chapter = {}
    for _idx, id in ipairs(chapterSources()) do chapter[id] = true end
    for _idx, progress in ipairs(progress_rows) do
        -- 按 (source_id, stable_id) 取元数据，避免跨源 stable_id 碰撞。
        local meta = BookDB.get(progress.source_id, progress.stable_id)
        local book = toBook(meta, progress.source_id)
        if book then
            book.downloaded = BookDB.isDownloaded(book.source_id, book.stable_id, chapter[book.source_id] == true)
            book.percent = math.floor((tonumber(progress.fraction) or 0) * 100 + 0.5)
            book.chapter_idx = progress.chapter_idx
            book.chapter_title = progress.chapter_title
            book.page = progress.page
            book.total_pages = progress.total_pages
            books[#books + 1] = book
        end
    end
    return books
end

--- 最近阅读同步快照：进度决定准入、顺序和阅读位置，books 只补书库元数据。
--- 卷行按系列归并（封面 / 标题用系列行），列表里一部漫画只有一条。
---@param source_id string|string[]|nil
---@param limit number|nil
---@return Book[]
function Catalog.recentBooks(source_id, limit)
    return Catalog.collapseVolumes(Catalog.recentRows(source_id, limit))
end

--- 洞察结果缓存：按展示范围 + activityStamp；桌面统计页与锁屏共用，避免同内容连算两遍。
local insight_cache = { key = nil, data = nil }

---@param scope string|string[]
---@return string
local function insightCacheKey(scope)
    local stamp = require("book.stats_db").activityStamp(scope)
    if type(scope) == "table" then
        return table.concat(scope, "\0") .. "\31" .. tostring(stamp)
    end
    return tostring(scope) .. "\31" .. tostring(stamp)
end

--- 算一套洞察并写入缓存（key 中途变了就不缓存，免得塞脏数据）。
---@param scope string|string[]
---@param key string
---@return StatsInsight
local function buildInsight(scope, key)
    local StatsDB = require("book.stats_db")
    local daily = StatsDB.dailyBySource(scope)
    local data = Catalog.toInsight(
        scope,
        StatsDB.summaryBySource(scope, daily),
        daily,
        StatsDB.dailyBooksBySource(scope),
        StatsDB.hourlyBySource(scope),
        {
            session_rows = StatsDB.sessionRows(scope, os.time() - 400 * 86400),
            finished = StatsDB.progressBooks(scope, true),
            reading = StatsDB.progressBooks(scope, false, 5),
        }
    )
    if insightCacheKey(scope) == key then
        insight_cache.key, insight_cache.data = key, data
    end
    return data
end

--- 阅读洞察（reading_stats 聚合）。分三拍查库，中间可取消；命中缓存当拍回调。
---@param source_id string
---@param cb fun(data: BookInsightResult|nil, err: string|nil)
---@return { cancel: fun() }
function Catalog.readingInsightAsync(source_id, cb)
    local cancelled = false
    local UIManager = require("ui/uimanager")
    local Guard = require("ui.guard")
    ---@param label string
    ---@param fn fun()
    local function tick(label, fn)
        UIManager:nextTick(Guard.wrap(label, function()
            if not cancelled then fn() end
        end))
    end
    tick("catalog insight scope", function()
        local scope = Catalog.libraryScope(source_id)
        if not validScope(scope) then
            cb(nil, "invalid source_id")
            return
        end
        ---@cast scope string|string[]
        local key = insightCacheKey(scope)
        if insight_cache.key == key and insight_cache.data then
            cb({ data = insight_cache.data })
            return
        end
        local StatsDB = require("book.stats_db")
        local daily = StatsDB.dailyBySource(scope)
        local summary = StatsDB.summaryBySource(scope, daily)
        tick("catalog insight books", function()
            local daily_books = StatsDB.dailyBooksBySource(scope)
            local hourly = StatsDB.hourlyBySource(scope)
            tick("catalog insight sessions", function()
                local data = Catalog.toInsight(scope, summary, daily, daily_books, hourly, {
                    session_rows = StatsDB.sessionRows(scope, os.time() - 400 * 86400),
                    finished = StatsDB.progressBooks(scope, true),
                    reading = StatsDB.progressBooks(scope, false, 5),
                })
                if insightCacheKey(scope) == key then
                    insight_cache.key, insight_cache.data = key, data
                end
                cb({ data = data })
            end)
        end)
    end)
    return { cancel = function()
            cancelled = true
        end }
end

--- 同步读本地洞察（锁屏合成等不能分拍的路径）；与 Async 共用缓存。
---@param scope string|string[] Catalog.libraryScope 的结果
---@return StatsInsight
function Catalog.readingInsight(scope)
    local key = insightCacheKey(scope)
    if insight_cache.key == key and insight_cache.data then
        return insight_cache.data
    end
    return buildInsight(scope, key)
end

return Catalog
