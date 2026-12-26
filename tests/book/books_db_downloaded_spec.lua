--[[--
book.books_db 已下载口径：章节源从当前阅读章（无进度则第 1 章）起往后连续无缺口（不看目录），其余源有 path；单书查询与列表列同一口径，真实 sqlite 执行。

@module tests.book.books_db_downloaded_spec
--]]

local Assert = require("support.assert")
local Config = require("support.config")

local sqlite_ok = pcall(require, "lua-ljsqlite3/init")
if not sqlite_ok then
    Assert.skip("当前离线环境没有 ljsqlite3 Lua 模块")
end

local db_path = Config.dir() .. "/book_downloaded_spec.sqlite3"
for _idx, suffix in ipairs({ "", "-wal", "-shm" }) do os.remove(db_path .. suffix) end
package.loaded["utils.paths"] = nil
package.preload["utils.paths"] = function()
    return {
        dbPath = function() return db_path end,
        ensureSettings = function() end,
        sanitizeSourceId = function(id) return id end,
    }
end
for _idx, name in ipairs({ "utils.db", "utils.event", "book.books_db", "book.chapters_db", "book.progress_db", "book.catalog" }) do package.loaded[name] = nil end

-- 已同步的进度行会把位置编码进 synced 列（sync_status=1）；本 spec 只关心进度列，
-- 给 json 一个最小实现，解码仍用 support 里的最小解析器。
package.loaded["utils.json"] = nil
package.preload["utils.json"] = function()
    local stub = require("support.json_stub")
    return { decode = stub.decode, encode = function() return "{}" end }
end

-- 列表会解析各源实例查书架缓存能力；这里的源都不声明，解析为 nil 即可。
package.loaded["source.registry"] = {
    list = function() return {} end,
    listEnabled = function() return {} end,
    resolve = function() return nil end,
}

local Base = require("utils.db")
local BookDB = require("book.books_db")
local ChapterDB = require("book.chapters_db")
local Catalog = require("book.catalog")
local ProgressDB = require("book.progress_db")
Assert.not_nil(Base.open())

local function chapterFile(stable_id, idx)
    Assert.is_true(ChapterDB.upsert({
        path = "/cache/" .. stable_id .. "/" .. idx .. ".html",
        source_id = "wechat", stable_id = stable_id, chapter_idx = idx,
    }))
end

-- 章节源：一章都没登记不算下载。
Assert.is_false(BookDB.isDownloaded("wechat", "missing", true), "无书行")
Assert.is_true(BookDB.upsert({ source_id = "wechat", stable_id = "none", title = "T", deleted = 0 }))
Assert.is_false(BookDB.isDownloaded("wechat", "none", true), "没有章节")

-- 章节源：无进度时从第 1 章起连续无缺口才算，不看目录长度。
Assert.is_true(BookDB.upsert({ source_id = "wechat", stable_id = "gap", title = "G", deleted = 0 }))
chapterFile("gap", 2)
Assert.is_false(BookDB.isDownloaded("wechat", "gap", true), "缺第 1 章")
chapterFile("gap", 4)
chapterFile("gap", 1)
Assert.is_false(BookDB.isDownloaded("wechat", "gap", true), "中间缺第 3 章")
chapterFile("gap", 3)
Assert.is_true(BookDB.isDownloaded("wechat", "gap", true), "补齐缺口")

Assert.is_true(BookDB.upsert({ source_id = "wechat", stable_id = "b", title = "B", deleted = 0 }))
chapterFile("b", 1)
Assert.is_true(BookDB.isDownloaded("wechat", "b", true), "只有第 1 章也连续")
chapterFile("b", 2)
Assert.is_true(BookDB.setToc("wechat", "b", '[{"idx":1},{"idx":2},{"idx":3},{"idx":4}]'))
Assert.is_true(BookDB.isDownloaded("wechat", "b", true), "连载更新目录变长，已缓存部分仍算已下载")
Assert.is_true(BookDB.setToc("wechat", "b", "not json"))
Assert.is_true(BookDB.isDownloaded("wechat", "b", true), "目录缓存坏了也不影响")
Assert.is_false(BookDB.isDownloaded("jdread", "b", true), "按源隔离")

-- 有阅读进度：从当前章起往后连续即可，之前的章不管。
Assert.is_true(BookDB.upsert({ source_id = "wechat", stable_id = "tail", title = "R", deleted = 0 }))
Assert.is_true(ProgressDB.upsert("wechat", "tail", { fraction = 0.5, chapter_idx = 5 }))
chapterFile("tail", 2)
chapterFile("tail", 6)
Assert.is_false(BookDB.isDownloaded("wechat", "tail", true), "当前章没缓存")
chapterFile("tail", 5)
Assert.is_true(BookDB.isDownloaded("wechat", "tail", true), "当前章起连续，前面缺 1/3/4 不管")
chapterFile("tail", 8)
Assert.is_false(BookDB.isDownloaded("wechat", "tail", true), "当前章之后缺第 7 章")
Assert.is_true(ProgressDB.upsert("wechat", "tail", { fraction = 0.9, chapter_idx = 8 }))
Assert.is_true(BookDB.isDownloaded("wechat", "tail", true), "读过缺口后又算已下载")
Assert.is_true(ProgressDB.upsert("wechat", "gap", { fraction = 0.1 }))
Assert.is_true(BookDB.isDownloaded("wechat", "gap", true), "进度无章号按第 1 章起算")

-- 整本源：只看 path。
Assert.is_true(BookDB.upsert({ source_id = "moon", stable_id = "m1", title = "M1", deleted = 0 }))
Assert.is_false(BookDB.isDownloaded("moon", "m1", false))
Assert.is_true(BookDB.touchPath("moon", "m1", "/cache/m1.epub"))
Assert.is_true(BookDB.isDownloaded("moon", "m1", false))

-- 列表列与单书同口径；SELECT 与 WHERE 的绑定参数顺序不能错位（带搜索与已下载筛选）。
local rows = Catalog.listBooks({ "wechat", "moon" }, { chapter_sources = { "wechat" }, limit = 50 })
local got = {}
for _idx, row in ipairs(rows) do got[row.source_id .. "/" .. row.stable_id] = row.downloaded end
Assert.is_true(got["wechat/b"])
Assert.is_false(got["wechat/none"])
Assert.is_true(got["wechat/gap"])
Assert.is_true(got["wechat/tail"])
Assert.is_true(got["moon/m1"])
rows = Catalog.listBooks({ "wechat", "moon" }, {
    chapter_sources = { "wechat" }, downloaded = true, search = "B", limit = 50,
})
Assert.len(rows, 1)
Assert.eq(rows[1].stable_id, "b")
Assert.is_true(rows[1].downloaded)

-- 下载校验范围：纯本地书（path 即 stable_id）归扫盘，不校验；WebDAV 书的 path 是下载副本，要校验。
Assert.is_true(BookDB.touchPath("local", "/lib/a.epub", "/lib/a.epub"))
Assert.is_true(BookDB.touchPath("local", "webdav://b.epub", "/old/b.epub"))
local checked = {}
for _idx, row in ipairs(BookDB.pathsBySource("local")) do checked[row.stable_id] = row.path end
Assert.is_nil(checked["/lib/a.epub"], "纯本地书不校验")
Assert.eq(checked["webdav://b.epub"], "/old/b.epub", "WebDAV 下载副本要校验")
Assert.is_true(BookDB.clearPaths({ { source_id = "local", stable_id = "webdav://b.epub", path = "/old/b.epub" } }))
Assert.is_false(BookDB.isDownloaded("local", "webdav://b.epub", false), "副本没了撤掉已下载标记")

-- 离线书架（05 A4）：已缓存 series ∪ 已下载 ∪ 卷行；count 与分页共用同一 where。
do
    local shelf_ids = { ["700"] = true }
    package.loaded["source.registry"] = {
        resolve = function(id)
            if id ~= "kavita" then return nil end
            return {
                id = "kavita",
                capabilities = function() return { shelf_cache = true } end,
                shelfCache = function()
                    local mark = {}
                    for stable_id in pairs(shelf_ids) do mark[stable_id] = true end
                    return { series_ids = mark, mark = mark, cover = {} }
                end,
            }
        end,
    }
    Assert.is_true(BookDB.upsert({ source_id = "kavita", stable_id = "700", title = "已缓存系列", deleted = 0 }))
    Assert.is_true(BookDB.upsert({ source_id = "kavita", stable_id = "701", title = "没缓存没下载", deleted = 0 }))
    Assert.is_true(BookDB.upsert({ source_id = "kavita", stable_id = "702", title = "历史 cbz",
        path = "/cache/702.cbz", deleted = 0 }))
    -- 卷行：非书架成员身份行（deleted=1 + sync_status=1），最近阅读列它的系列行，不列卷行本身。
    Assert.is_true(BookDB.upsertRemote({ source_id = "kavita", stable_id = "700:7001", title = "第七百卷" }))
    Assert.is_true(ProgressDB.upsert("kavita", "700:7001", { fraction = 0.5, updated_at = os.time() }))
    Assert.is_true(BookDB.upsert({ source_id = "local", stable_id = "/lib/x.epub", title = "本地书",
        path = "/lib/x.epub", deleted = 0 }))

    local offline_rows, offline_count = Catalog.listBooks("kavita", {
        sort = "recent_read", offline_only = true, chapter_sources = {}, limit = 50,
    })
    local got_offline = {}
    for _idx, row in ipairs(offline_rows) do got_offline[row.stable_id] = row end
    Assert.is_true(got_offline["700"] ~= nil, "已缓存 series 可见")
    Assert.is_true(got_offline["700"].cache_mark, "离线行也带 cache_mark")
    Assert.is_nil(got_offline["701"], "没缓存没下载：离线隐藏")
    Assert.is_true(got_offline["702"] ~= nil, "已下载的历史 cbz 仍可离线读")
    Assert.is_nil(got_offline["700:7001"], "卷行不是书架成员：离线列表也只列系列行")
    Assert.eq(offline_count, 2, "count 与 where 一致")

    -- 分页与总数：翻页只改取出范围，不改 count；翻过最后一页是空页，不是「加载失败」。
    local page1, count1 = Catalog.listBooks("kavita", {
        sort = "recent_read", offline_only = true, chapter_sources = {}, limit = 2, offset = 0,
    })
    local page2, count2 = Catalog.listBooks("kavita", {
        sort = "recent_read", offline_only = true, chapter_sources = {}, limit = 2, offset = 2,
    })
    Assert.len(page1, 2)
    Assert.len(page2, 0)
    Assert.eq(count1, 2)
    Assert.eq(count2, count1, "分页总数不受页码影响")

    -- 在线（不传 offline_only）：没缓存的照旧列出，只是没有标记。
    local online_rows, online_count = Catalog.listBooks("kavita", { limit = 50 })
    Assert.eq(online_count, 3, "在线列出全部在架书")
    local got_online = {}
    for _idx, row in ipairs(online_rows) do got_online[row.stable_id] = row end
    Assert.is_true(got_online["701"] ~= nil)
    Assert.is_nil(got_online["701"].cache_mark)
    Assert.is_nil(got_online["700:7001"], "默认排序不列卷行")

    -- 混合源：没声明 shelf_cache 的源原样放行。
    local mixed_rows, mixed_count = Catalog.listBooks({ "kavita", "local" }, {
        sort = "recent_read", offline_only = true, chapter_sources = {}, limit = 50,
    })
    local got_mixed = {}
    for _idx, row in ipairs(mixed_rows) do got_mixed[row.source_id .. "/" .. row.stable_id] = true end
    Assert.is_true(got_mixed["local//lib/x.epub"], "别的源不受离线过滤")
    Assert.is_nil(got_mixed["kavita/701"])
    Assert.eq(mixed_count, 3, "本地的行加上可离线的 Kavita 系列行（卷行不列）")

    package.loaded["source.registry"] = nil
end

-- 容器行时间戳：旧版本写过的 series 时间戳必须能被漫画容器写清零（06 A1 / US 24），
-- 普通进度写入仍然只进不退（markSynced 的乐观锁依赖修订号单调）。
do
    Assert.is_true(BookDB.upsertRemote({ source_id = "kavita", stable_id = "800", title = "容器" }))
    Assert.is_true(ProgressDB.upsertRemote("kavita", "800", { fraction = 0.2, updated_at = 1000 }))
    Assert.eq(ProgressDB.get("kavita", "800").updated_at, 1000)
    Assert.is_true(ProgressDB.upsertRemote("kavita", "800", { fraction = 0.3, updated_at = 500 }))
    Assert.eq(ProgressDB.get("kavita", "800").updated_at, 1000, "普通写入不能把时间往回拨")
    Assert.is_true(ProgressDB.upsertRemote("kavita", "800", { fraction = 0.4, updated_at = 0 },
        { reset_updated_at = true }))
    local series = ProgressDB.get("kavita", "800")
    Assert.eq(series.updated_at, 0, "reset_updated_at 能把旧时间戳归零（纠正用）")
    Assert.eq(series.fraction, 0.4)
end

-- 同一镜像文件留下两种身份：选在架身份，并把旧身份的数据完整收编。
do
    local path, id = "/library/identity.epub", "webdav://identity.epub"
    local NoteDB = require("book.note_db")
    require("book.stats_db")
    Assert.is_true(BookDB.upsertRemote({ source_id = "local", stable_id = path, title = "旧身份", path = path, deleted = 0 }))
    Assert.is_true(BookDB.upsertRemote({ source_id = "local", stable_id = id, title = "云端身份", path = path, deleted = 0 }))
    Assert.is_true(BookDB.setLibraryMembership("local", path, false))
    Assert.eq(BookDB.getByPath(path).stable_id, id, "同路径的旧墓碑不能接走阅读数据")
    Assert.is_true(ProgressDB.upsertRemote("local", path, { fraction = 1, updated_at = 200 }))
    Assert.is_true(ProgressDB.upsertRemote("local", id, { fraction = 0.75, updated_at = 100 }))
    Assert.is_true(NoteDB.upsert("local", path, 0, '[{"text":"new"}]', 200, true))
    Assert.is_true(NoteDB.upsert("local", id, 0, '[{"text":"old"}]', 100, true))
    Assert.is_true(NoteDB.upsert("local", id, 1, '[{"text":"other chapter"}]', 100, true))
    Assert.not_nil(Base.exec([[INSERT INTO reading_stats
        (source_id, stable_id, record_type, page, start_time, duration, sync_status)
        VALUES (?,?,?,?,?,?,?);]], "local", path, "page", 1, 100, 30, 1))
    Assert.not_nil(Base.exec([[INSERT INTO reading_stats
        (source_id, stable_id, record_type, page, start_time, duration, sync_status)
        VALUES (?,?,?,?,?,?,?);]], "local", path, "page", 2, 130, 20, 2))
    Assert.is_true(BookDB.adoptStableId("local", path, id, path))
    Assert.is_nil(BookDB.get("local", path))
    Assert.eq(BookDB.getByPath(path).stable_id, id)
    Assert.eq(tonumber(Base.rowexec("SELECT COUNT(*) FROM books WHERE path=?;", path)), 1)
    Assert.is_nil(ProgressDB.get("local", path))
    local progress = ProgressDB.get("local", id)
    Assert.eq(progress.fraction, 1, "已同步但更新的旧进度不能被丢掉")
    Assert.eq(progress.sync_status, 0, "换了远端身份，旧进度必须重新上行")
    Assert.is_nil(progress.synced, "旧身份的同步基线不能冒充新身份的基线")
    Assert.eq(NoteDB.get("local", id, 0).payload, '[{"text":"new"}]')
    Assert.eq(NoteDB.get("local", id, 0).sync_status, 0)
    Assert.eq(NoteDB.get("local", id, 1).payload, '[{"text":"other chapter"}]')
    Assert.is_nil(NoteDB.get("local", path, 0))
    Assert.eq(tonumber(Base.rowexec(
        "SELECT sync_status FROM reading_stats WHERE source_id=? AND stable_id=? AND record_type='page' AND page=1;",
        "local", id)), 0)
    Assert.eq(tonumber(Base.rowexec(
        "SELECT sync_status FROM reading_stats WHERE source_id=? AND stable_id=? AND page=2;",
        "local", id)), 2, "原生导入统计仍不上传")
    Assert.is_nil(Base.rowexec("SELECT 1 FROM reading_stats WHERE stable_id=?;", path))

    -- 新身份的未上传改动不能被旧身份的已同步快照覆盖。
    Assert.is_true(ProgressDB.upsertRemote("local", path, { fraction = 0.9, updated_at = 300 }))
    Assert.is_true(ProgressDB.upsert("local", id, { fraction = 0.5, updated_at = 250 }))
    Assert.is_true(NoteDB.upsert("local", path, 0, "clean old", 300, true))
    Assert.is_true(NoteDB.upsert("local", id, 0, "dirty new", 250))
    Assert.is_true(BookDB.adoptStableId("local", path, id, path))
    Assert.eq(ProgressDB.get("local", id).fraction, 0.5)
    Assert.eq(NoteDB.get("local", id, 0).payload, "dirty new")

    -- 旧身份只有某章待上传，不得清掉新身份其它章的笔记。
    Assert.is_true(NoteDB.upsert("local", path, 0, "dirty old", 400))
    Assert.is_true(BookDB.adoptStableId("local", path, id, path))
    Assert.eq(NoteDB.get("local", id, 0).payload, "dirty old")
    Assert.not_nil(NoteDB.get("local", id, 1))

    Assert.is_true(ProgressDB.upsertRemote("local", path, { fraction = 0.9, updated_at = 500 }))
    Assert.is_true(ProgressDB.markSynced("local", id, 250, ProgressDB.get("local", id)))
    Assert.is_true(ProgressDB.upsertRemote("local", id, { fraction = 0.2, updated_at = 600 }))
    Assert.is_true(BookDB.adoptStableId("local", path, id, path))
    Assert.eq(ProgressDB.get("local", id).fraction, 0.2, "两边已同步时保留较新进度，不取最大百分比")
    Assert.eq(ProgressDB.get("local", id).sync_status, 1)

    -- 依附表已改、数据事件失败：书行、笔记和统计必须一起回滚。
    Assert.is_true(BookDB.upsertRemote({
        source_id = "local", stable_id = path, path = path, deleted = 0, title = "回滚旧身份",
    }))
    Assert.is_true(NoteDB.upsert("local", path, 0, "rollback note", 700))
    Assert.not_nil(Base.exec([[INSERT INTO reading_stats
        (source_id, stable_id, record_type, page, start_time, duration, sync_status)
        VALUES (?,?,?,?,?,?,?);]], "local", path, "page", 3, 700, 10, 1))
    local Event = require("utils.event")
    local emit = Event.emit
    Event.emit = function() return false end
    local adopted = BookDB.adoptStableId("local", path, id, path)
    Event.emit = emit
    Assert.is_false(adopted)
    Assert.not_nil(BookDB.get("local", path))
    Assert.eq(BookDB.get("local", id).title, "云端身份")
    Assert.eq(NoteDB.get("local", path, 0).payload, "rollback note")
    Assert.eq(NoteDB.get("local", id, 0).payload, "dirty old")
    Assert.eq(tonumber(Base.rowexec(
        "SELECT sync_status FROM reading_stats WHERE source_id=? AND stable_id=? AND page=3;",
        "local", path)), 1)
    Assert.is_nil(Base.rowexec(
        "SELECT 1 FROM reading_stats WHERE source_id=? AND stable_id=? AND page=3;", "local", id))
end

-- 分组封面：每组最多 3 本，最近上架的在前；空分类进 ''。
-- 更新的那本被软删、另一本隐藏、别的源有同名分类，都不能冒到前面。
Assert.is_true(BookDB.upsert({
    source_id = "pile", stable_id = "old", title = "旧", category = "古言", cover = "old.jpg", inserted_at = 1,
}))
Assert.is_true(BookDB.upsert({
    source_id = "pile", stable_id = "mid", title = "中", category = "古言", cover = "mid.jpg", inserted_at = 2,
}))
Assert.is_true(BookDB.upsert({
    source_id = "pile", stable_id = "new", title = "新", category = "古言", cover = "new.jpg", inserted_at = 3,
}))
Assert.is_true(BookDB.upsert({
    source_id = "pile", stable_id = "gone", title = "删", category = "古言", inserted_at = 10,
}))
Assert.is_true(BookDB.upsert({
    source_id = "pile", stable_id = "empty", title = "无类", category = "", inserted_at = 5,
}))
Assert.is_true(BookDB.upsert({
    source_id = "pile", stable_id = "hide", title = "藏", category = "古言", inserted_at = 9,
}))
Assert.is_true(BookDB.upsert({
    source_id = "other", stable_id = "x", title = "别源", category = "古言", inserted_at = 8,
}))
Assert.is_true(BookDB.markDeleted("pile", "gone"))
Assert.is_true(Base.exec("UPDATE books SET hidden=1 WHERE source_id=? AND stable_id=?;", "pile", "hide"))
local samples = BookDB.samplesBy("category", "pile", 3)
Assert.eq(samples["古言"][1].stable_id, "new")
Assert.eq(samples["古言"][1].cover, "new.jpg")
Assert.eq(samples["古言"][2].stable_id, "mid")
Assert.eq(samples["古言"][3].stable_id, "old")
Assert.is_nil(samples["古言"][4])
Assert.eq(samples[""][1].stable_id, "empty")

Base.close()
for _idx, suffix in ipairs({ "", "-wal", "-shm" }) do os.remove(db_path .. suffix) end

return true
