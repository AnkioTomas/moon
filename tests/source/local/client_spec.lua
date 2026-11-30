---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

--[[-- source.local.client：扫描写库 / 清失效 / 单本入库 / 导入 / 移动 / 替换 / 自动扫描节流 / 封面 --]]

local Assert = require("support.assert")
local Stubs = require("support.stubs")

-- 虚拟目录树：.moon（插件配置/缓存）与 .hidden 都不该被扫进书库
-- sub 是第 2 层（分类）；sub/deep 是第 3 层（系列）；x4 是第 4 层，按约定不识别；bad.epub 模拟引擎解析失败
-- a.sdr 模拟 KOReader 边车目录（a.epub → a.sdr）：扫盘不当下钻；moveBook 时的迁移见 book.sidecar 桩
local DENIED_DIRS = {}
local COVERS = {}
local PROPS = {} -- 路径 → getProps 返回值；缺省用 T:/A:/D: 前缀
local MTIMES = {} -- 路径 → 修改时间（默认 0）：模拟文件被改过
local TREE = {
    ["/books"] = { "a.epub", "a.sdr", ".moon", ".hidden", "sub", "note.md", "old.cbr", "x.lit" },
    ["/books/a.sdr"] = { "metadata.epub.lua" },
    ["/books/.moon"] = { "cache" },
    ["/books/.moon/cache"] = { "cached.epub" },
    ["/books/.hidden"] = { "b.epub" },
    ["/books/sub"] = { "c.pdf", "d.djvu", "deep", "bad.epub" },
    ["/books/sub/deep"] = { "e.epub", "x4" },
    ["/books/sub/deep/x4"] = { "f.epub" },
}
local DIRS = {
    ["/books"] = true,
    ["/books/a.sdr"] = true,
    ["/books/.moon"] = true,
    ["/books/.moon/cache"] = true,
    ["/books/.hidden"] = true,
    ["/books/sub"] = true,
    ["/books/sub/deep"] = true,
    ["/books/sub/deep/x4"] = true,
}

local dirs_scanned = {}
package.preload["libs/libkoreader-lfs"] = function()
    return {
        dir = function(path)
            dirs_scanned[#dirs_scanned + 1] = path
            if DENIED_DIRS[path] then error("cannot open " .. path .. ": Permission denied") end
            local entries = TREE[path] or {}
            local i = 0
            return function()
                i = i + 1
                return entries[i]
            end, {}
        end,
        attributes = function(path, request)
            local attr
            if COVERS[path] then
                attr = { mode = "file", size = 10, modification = 0 }
            elseif DIRS[path] then
                attr = { mode = "directory", size = 0, modification = 0 }
            else
                for dir, entries in pairs(TREE) do
                    for _, name in ipairs(entries) do
                        if dir .. "/" .. name == path then
                            attr = { mode = "file", size = 10, modification = MTIMES[path] or 0 }
                            break
                        end
                    end
                    if attr then
                        break
                    end
                end
            end
            -- 与真实 lfs 一致：第二参为字段名时只回该字段
            if attr and type(request) == "string" then
                return attr[request]
            end
            -- 封面缓存等其它路径一律不存在
            return attr
        end,
        mkdir = function()
            return true
        end,
        symlinkattributes = function(path, request)
            return require("libs/libkoreader-lfs").attributes(path, request)
        end,
    }
end

-- KOReader 按路径记的状态（.sdr / 阅读历史 / 收藏）由 book.sidecar 负责，这里只记调用；sidecar_fail 模拟 .sdr 搬不动
local sidecar_moves, sidecar_fail = {}, nil
package.preload["book.sidecar"] = function()
    return {
        move = function(old_path, new_path)
            sidecar_moves[#sidecar_moves + 1] = { old_path, new_path }
            if sidecar_fail then return false, sidecar_fail end
            return true
        end,
    }
end

package.preload["utils.paths"] = function()
    return {
        ensureDir = function() return true end,
        root = function()
            return "/data/.moon"
        end,
        imageDir = function(id)
            return "/data/.moon/cache/" .. tostring(id) .. "/image"
        end,
        coverPath = function(stable_id, id)
            return "/data/.moon/cache/" .. tostring(id) .. "/image/" .. tostring(stable_id) .. ".png"
        end,
    }
end

-- local_scan 表：内存假实现，跨 Client 实例保留（= 重启后库还在）；partial 与真表一致
local scan_rows = {}
package.preload["source.local.scan_db"] = function()
    return {
        all = function()
            local out = {}
            for path, row in pairs(scan_rows) do
                out[path] = { fp = row.fp, md5 = row.md5, cover = row.cover, props = row.props }
            end
            return out
        end,
        save = function(old, files, partial)
            local seen = {}
            for _, f in ipairs(files) do
                seen[f.path] = true
                local was = scan_rows[f.path]
                local cover = f.cover_tried == true
                local props = f.props_tried
                if props == nil then props = was and was.props or false else props = props == true end
                scan_rows[f.path] = { fp = f.fp, md5 = f.md5, cover = cover, props = props }
                if old then old[f.path] = { fp = f.fp, md5 = f.md5, cover = cover, props = props } end
            end
            if not partial then
                for path in pairs(scan_rows) do
                    if not seen[path] then scan_rows[path] = nil end
                end
            end
            return true
        end,
        resetCovers = function()
            for _path, row in pairs(scan_rows) do row.cover = false end
            return true
        end,
    }
end

-- util.partialMD5 读文件内容算摘要：测试环境里没有真实文件，io.open 一律失败 → digest 恒为 nil，
-- 等同于关闭改名识别分支，测试可专注在其它路径上（改名识别单独在下方测试块覆盖）。

local opened = {}
local covers_saved = {}
local props_read = 0
package.preload["document/documentregistry"] = function()
    return {
        hasProvider = function(_, path)
            return path ~= "/books/sub/bad.epub"
        end,
        -- 注意：冒号调用，首参是 self（曾因此 stub 写成 function(path) 导致断言全炸）
        openDocument = function(_, path)
            opened[#opened + 1] = path
            return {
                getProps = function()
                    props_read = props_read + 1
                    if PROPS[path] then return PROPS[path] end
                    return { title = "T:" .. path, authors = "A:" .. path, description = "D:" .. path }
                end,
                getCoverPageImage = function()
                    return {
                        getWidth = function() return 100 end,
                        getHeight = function() return 150 end,
                        writePNG = function(_, tmp)
                            covers_saved[#covers_saved + 1] = tmp
                            return true
                        end,
                        free = function() end,
                    }
                end,
                close = function() end,
            }
        end,
    }
end

--- 测试内用复合键 "source_id\1stable_id" 模拟 (source_id, stable_id) 主键。
---@param source_id string
---@param stable_id string
---@return string
local function rowKey(source_id, stable_id)
    return tostring(source_id) .. "\1" .. tostring(stable_id)
end

local db_rows = {}
local upserts = {}
local removed = {}
local renames = {}

-- 扫描走子进程（workers.job）：离线测试不 fork，worker 就地同步跑，
-- progress 直接转给 on_progress，结果经 nextTick 交 on_done 保持异步语义。
-- 子进程不碰 sqlite 的约束由 utils.db 在真机上强制，这里的 book.books_db 全是内存假实现。
-- CRASH_AT 里的书一开打就模拟引擎段错误：子进程死亡，父进程只收到 "job exited without result"。
local CRASH_AT = {}
local job_runs = 0
package.preload["workers.job"] = function()
    return {
        run = function(worker, opts)
            opts = opts or {}
            job_runs = job_runs + 1
            local settled = false
            local handle = {
                cancel = function()
                    if settled then return end
                    settled = true
                    if opts.on_cancelled then
                        require("ui/uimanager"):nextTick(function() opts.on_cancelled() end)
                    end
                end,
            }
            local ok, result = pcall(worker, function(value)
                if opts.on_progress then opts.on_progress(value) end
                if value and CRASH_AT[value] then error("job exited without result") end
            end)
            require("ui/uimanager"):nextTick(function()
                if settled then return end
                settled = true
                if ok then
                    if opts.on_done then opts.on_done(result) end
                elseif opts.on_failed then
                    opts.on_failed(result)
                end
            end)
            return handle
        end,
    }
end
package.preload["book.books_db"] = function()
    return {
        get = function(source_id, stable_id)
            return db_rows[rowKey(source_id, stable_id)]
        end,
        getMany = function(source_id, stable_ids)
            local out = {}
            for _, stable_id in ipairs(stable_ids) do
                local row = db_rows[rowKey(source_id, stable_id)]
                if row then out[stable_id] = row end
            end
            return out
        end,
        getByPath = function(path)
            for _key, row in pairs(db_rows) do
                if row.path == path then return row end
            end
        end,
        moveCandidatesByMd5 = function(source_id, md5)
            local out = {}
            for _, row in pairs(db_rows) do
                local relocating = (row.deleted or 0) == 1 and row.path
                    and tostring(row.stable_id):sub(1, 9) ~= "webdav://"
                if row.source_id == source_id and row.md5 == md5
                    and ((row.deleted or 0) == 0 or relocating) then
                    out[#out + 1] = row.stable_id
                end
            end
            table.sort(out)
            return out
        end,
        renameStableId = function(source_id, old_stable_id, new_stable_id, category, series)
            renames[#renames + 1] = { source_id, old_stable_id, new_stable_id }
            -- 与真实 sqlite 一致：新 stable_id 已有行（含墓碑）时主键冲突，整笔回滚
            if db_rows[rowKey(source_id, new_stable_id)] then return false end
            local row = db_rows[rowKey(source_id, old_stable_id)]
            if row then
                db_rows[rowKey(source_id, old_stable_id)] = nil
                if (row.deleted or 0) == 1 and row.path then
                    row.deleted = 0
                end
                row.stable_id = new_stable_id
                row.category = category
                row.series = series
                row.path = new_stable_id
                db_rows[rowKey(source_id, new_stable_id)] = row
            end
            return true
        end,
        stashSyncedOutsideRoot = function(source_id, root)
            root = (root or ""):gsub("/+$", "")
            if root == "" then return true end
            for _, row in pairs(db_rows) do
                local id = row.stable_id
                if row.source_id == source_id and (row.deleted or 0) == 0 and row.sync_status == 1
                    and tostring(id):sub(1, 9) ~= "webdav://"
                    and id ~= root and id:sub(1, #root + 1) ~= root .. "/" then
                    row.deleted = 1
                end
            end
            return true
        end,
        relocatingIds = function(source_id)
            local out = {}
            for _, row in pairs(db_rows) do
                if row.source_id == source_id and (row.deleted or 0) == 1 and row.path
                    and tostring(row.stable_id):sub(1, 9) ~= "webdav://" then
                    out[#out + 1] = row.stable_id
                end
            end
            table.sort(out)
            return out
        end,
        forgetMany = function(source_id, ids)
            local forgotten = {}
            for _, stable_id in ipairs(ids) do
                db_rows[rowKey(source_id, stable_id)] = nil
                removed[#removed + 1] = stable_id
                forgotten[#forgotten + 1] = stable_id
            end
            return true, forgotten
        end,
        upsert = function(row)
            upserts[#upserts + 1] = row
            local key = rowKey(row.source_id, row.stable_id)
            local old = db_rows[key] or {}
            for k, v in pairs(row) do old[k] = v end
            old.deleted = 0
            db_rows[key] = old
            return true
        end,
        upsertLocal = function(row)
            local key = rowKey(row.source_id, row.stable_id)
            local old = db_rows[key] or { source_id = row.source_id, stable_id = row.stable_id }
            old.title, old.authors, old.intro = row.title, row.authors, row.intro
            if row.category ~= nil then old.category = row.category end
            if row.series ~= nil then old.series = row.series end
            old.deleted = 0
            db_rows[key] = old
            return true
        end,
        stableIdsBySource = function(source_id)
            local out = {}
            for _, row in pairs(db_rows) do
                if row.source_id == source_id then
                    out[#out + 1] = row.stable_id
                end
            end
            table.sort(out)
            return out
        end,
        remove = function(source_id, stable_id)
            removed[#removed + 1] = stable_id
            db_rows[rowKey(source_id, stable_id)] = nil
            return true
        end,
        setLibraryMembership = function(source_id, stable_id, on_shelf, clear_path)
            local row = db_rows[rowKey(source_id, stable_id)]
            if row then
                row.deleted = on_shelf and 0 or 1
                if clear_path and not on_shelf then row.path = nil end
            end
            if not on_shelf then removed[#removed + 1] = stable_id end
            return true
        end,
        reconcile = function(source_id, rows, opts)
            local keep = {}
            for _, row in ipairs(rows) do
                keep[row.stable_id] = true
                local old = db_rows[rowKey(source_id, row.stable_id)] or {}
                for key, value in pairs(row) do old[key] = value end
                old.source_id = source_id
                old.deleted = 0
                db_rows[rowKey(source_id, row.stable_id)] = old
                upserts[#upserts + 1] = row
            end
            -- 与真实 reconcile 一致：只下架已同步的在架行；待重匹配（已 deleted=1）不动 path。
            for _, row in pairs(db_rows) do
                if row.source_id == source_id and not keep[row.stable_id]
                    and (row.deleted or 0) == 0 and row.sync_status == 1 then
                    row.deleted = 1
                    if opts and opts.clear_missing_paths then row.path = nil end
                    removed[#removed + 1] = row.stable_id
                end
            end
            return true
        end,
        markSyncedMany = function(source_id, stable_ids)
            for _, stable_id in ipairs(stable_ids) do
                db_rows[rowKey(source_id, stable_id)].sync_status = 1
            end
            return true
        end,
    }
end
package.preload["book.store"] = function()
    return {
        forgetUnmatchedRelocated = function()
            local BookDB = require("book.books_db")
            local lfs = require("libs/libkoreader-lfs")
            local gone = {}
            for _, stable_id in ipairs(BookDB.relocatingIds("local")) do
                local row = BookDB.get("local", stable_id)
                local path = row and (row.path or row.stable_id)
                if not path or not lfs.attributes(path, "mode") then
                    gone[#gone + 1] = stable_id
                end
            end
            return BookDB.forgetMany("local", gone)
        end,
    }
end
for _, name in ipairs({
    "libs/libkoreader-lfs",
    "utils.paths",
    "document/documentregistry",
    "utils.task",
    "book.books_db",
    "book.store",
    "source.local.scan_db",
    "source.local.client",
}) do
    package.loaded[name] = nil
end

local Client = require("source.local.client")
-- books 表是内存假实现，事务只需直通
require("utils.db").transaction = function(fn) return fn() end

-- 可控时钟：自动扫描节流断言用
local real_time = os.time
local real_remove = os.remove
local now = 1000
os.time = function()
    return now
end

local removed_files = {}
os.remove = function(path)
    removed_files[#removed_files + 1] = path
    COVERS[path] = nil
    return true
end

local function hasValue(t, v)
    for _, x in ipairs(t) do
        if x == v then
            return true
        end
    end
    return false
end

local function reset()
    db_rows = {}
    upserts = {}
    removed = {}
    renames = {}
    opened = {}
    covers_saved = {}
    props_read = 0
    dirs_scanned = {}
    removed_files = {}
    CRASH_AT = {}
    job_runs = 0
    scan_rows = {}
    PROPS = {}
end

-- 已下载的 WebDAV 镜像：关闭 WebDAV 后扫盘 / 单本导入不能重新创建绝对路径身份。
do
    reset()
    local path, id = "/books/a.epub", "webdav://a.epub"
    db_rows[rowKey("local", id)] = {
        source_id = "local", stable_id = id, path = path,
        title = "云端书", deleted = 0, sync_status = 1,
    }
    local c = Client.new({ path = "/books" })
    local ok
    c:indexOneAsync(path, function(value) ok = value end)
    Stubs.flush()
    Assert.is_true(ok)
    Assert.is_nil(db_rows[rowKey("local", path)], "镜像已归云端身份，不另建本地书")
    Assert.eq(db_rows[rowKey("local", id)].path, path)
    Assert.eq(db_rows[rowKey("local", id)].title, "云端书", "未采集本地 md5 不能覆盖既有云端书名")
    c:scanAsync(function(value) ok = value end)
    Stubs.flush()
    Assert.is_true(ok)
    Assert.is_nil(db_rows[rowKey("local", path)], "全量扫盘也复用物理路径的既有身份")
    Assert.eq(db_rows[rowKey("local", id)].deleted, 0)
    Assert.eq(db_rows[rowKey("local", id)].title, "云端书")
end

-- 相同内容的另一份实体文件是独立本地书，不能把 WebDAV URI 当成“已丢失的旧路径”来改名。
do
    reset()
    local util = require("util")
    local partial_md5 = util.partialMD5
    util.partialMD5 = function() return "same-content" end
    local id = "webdav://a.epub"
    db_rows[rowKey("local", id)] = {
        source_id = "local", stable_id = id, path = "/books/a.epub",
        title = "云端书", md5 = "same-content", deleted = 0, sync_status = 1,
    }
    local ok
    Client.new({ path = "/books" }):indexOneAsync("/books/sub/c.pdf", function(value) ok = value end)
    Stubs.flush()
    util.partialMD5 = partial_md5
    Assert.is_true(ok)
    Assert.not_nil(db_rows[rowKey("local", id)])
    Assert.not_nil(db_rows[rowKey("local", "/books/sub/c.pdf")])
    Assert.len(renames, 0)
end

--- 扫盘 on_done 后再跑补齐 Job：两次 flush。
local function flushScan()
    Stubs.flush()
    Stubs.flush()
end

-- ── 子目录列不出来：记日志跳过，扫盘照常成功；其下原有的书当“未知”保留，不软删 ──────
do
    reset()
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", title = "c", path = "/books/sub/c.pdf",
        deleted = 0, sync_status = 1,
    }
    db_rows[rowKey("local", "/books/gone.epub")] = {
        source_id = "local", stable_id = "/books/gone.epub", title = "gone", path = "/books/gone.epub",
        deleted = 0, sync_status = 1,
    }
    local log, warns = require("utils.log"), {}
    local realWarn = log.warn
    log.warn = function(...) warns[#warns + 1] = table.concat({ ... }, " ") end
    DENIED_DIRS["/books/sub"] = true
    local ok, err
    Client.new({ path = "/books" }):scanAsync(function(o, e) ok, err = o, e end)
    Stubs.flush()
    DENIED_DIRS["/books/sub"] = nil
    log.warn = realWarn
    Assert.is_true(ok)
    Assert.is_nil(err)
    Assert.matches(table.concat(warns, "\n"), "book local scan skip unreadable dir /books/sub")
    Assert.matches(table.concat(warns, "\n"), "Permission denied")
    -- 读不了的目录里的书原样在架
    local c = db_rows[rowKey("local", "/books/sub/c.pdf")]
    Assert.eq(c.deleted, 0)
    Assert.eq(c.path, "/books/sub/c.pdf")
    Assert.is_false(hasValue(removed, "/books/sub/c.pdf"))
    -- 可读的兄弟照扫，真没了的照下架
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].deleted, 0)
    Assert.is_true(hasValue(removed, "/books/gone.epub"))
end

-- ── 扫盘 → 解析写库（失败回退文件名）→ 清失效 ──────
do
    reset()
    db_rows[rowKey("local", "/books/gone.epub")] = {
        source_id = "local", stable_id = "/books/gone.epub", title = "gone",
        path = "/books/gone.epub", deleted = 0, sync_status = 1,
    }

    local ok, err
    Client.new({ path = "/books" }):scanAsync(function(o, e)
        ok, err = o, e
    end)
    flushScan()
    Assert.is_true(ok)
    Assert.is_nil(err)
    -- 白名单内 6 本进完整快照：a.epub / note.md / c.pdf / d.djvu / bad.epub / e.epub（第 3 层）
    Assert.is_true(#upserts >= 6)
    Assert.is_true(#dirs_scanned > 0)
    -- 第 4 层不识别
    Assert.is_nil(db_rows[rowKey("local", "/books/sub/deep/x4/f.epub")])
    Assert.is_false(hasValue(dirs_scanned, "/books/sub/deep/x4"))
    -- KOReader .sdr 边车目录不下钻、不入库
    Assert.is_false(hasValue(dirs_scanned, "/books/a.sdr"))
    Assert.is_nil(db_rows[rowKey("local", "/books/a.sdr/metadata.epub.lua")])
    -- 白名单外与隐藏项不入库
    Assert.is_nil(db_rows[rowKey("local", "/books/old.cbr")])
    Assert.is_nil(db_rows[rowKey("local", "/books/.hidden/b.epub")])
    -- 解析成功的 5 本带元数据；第 1 层无分类，第 2 层分类 = 一级子目录名
    local a = db_rows[rowKey("local", "/books/a.epub")]
    Assert.eq(a.title, "T:/books/a.epub")
    Assert.eq(a.authors, "A:/books/a.epub")
    Assert.eq(a.path, "/books/a.epub")
    Assert.is_nil(a.category)
    Assert.is_nil(a.series)
    Assert.eq(a.sync_status, 1, "扫到即确认，文件被外部删掉后下轮才会下架")
    local cpdf = db_rows[rowKey("local", "/books/sub/c.pdf")]
    Assert.eq(cpdf.category, "sub")
    Assert.is_nil(cpdf.series)
    -- 第 3 层：category 继承一级目录，series = 二级子目录名
    local e = db_rows[rowKey("local", "/books/sub/deep/e.epub")]
    Assert.not_nil(e)
    Assert.eq(e.category, "sub")
    Assert.eq(e.series, "deep")
    -- 引擎解析失败（bad.epub）回退文件名入库，不丢书
    local bad = db_rows[rowKey("local", "/books/sub/bad.epub")]
    Assert.not_nil(bad)
    Assert.eq(bad.title, "bad")
    -- 失效书只退出书架，身份与历史仍保留；存活书不动
    Assert.is_true(hasValue(removed, "/books/gone.epub"))
    Assert.not_nil(db_rows[rowKey("local", "/books/gone.epub")])
    Assert.eq(db_rows[rowKey("local", "/books/gone.epub")].deleted, 1)
    Assert.is_nil(db_rows[rowKey("local", "/books/gone.epub")].path)
    Assert.is_false(hasValue(removed_files, "/data/.moon/cache/local/image//books/gone.epub.png"))
    Assert.not_nil(db_rows[rowKey("local", "/books/a.epub")])
    -- 封面：解析成功的 5 本都尝试提取（bad.epub 无引擎不提取）
    Assert.len(covers_saved, 5)

    -- 换书库根到子目录：还在旧位置的书下架但保留 path / 记录，不立刻撕掉
    removed, upserts = {}, {}
    Client.new({ path = "/books/sub" }):scanAsync(function(o, e) ok, err = o, e end)
    flushScan()
    Assert.is_true(ok)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].deleted, 1, "旧根书下架待重匹配")
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].path, "/books/a.epub")
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].deleted, 0, "新根内保留")
    Assert.is_false(hasValue(removed, "/books/a.epub"), "文件还在旧位置，不能忘掉")
end

-- ── 换书库根后按 md5 迁身份：先改目录再搬家、文件已在新根、删掉未匹配、同内容副本 ──
do
    local util = require("util")
    local real_md5 = util.partialMD5
    local function scan(path)
        local ok, err
        Client.new({ path = path }):scanAsync(function(o, e) ok, err = o, e end)
        flushScan()
        return ok, err
    end
    local function addFile(dir, name)
        local entries = TREE[dir]
        if not entries then
            TREE[dir], DIRS[dir] = { name }, true
            return
        end
        for _, existing in ipairs(entries) do
            if existing == name then return end
        end
        entries[#entries + 1] = name
    end
    local function removeFile(dir, name)
        local entries = TREE[dir]
        if not entries then return end
        for i, existing in ipairs(entries) do
            if existing == name then
                table.remove(entries, i)
                return
            end
        end
    end
    local function restoreTree()
        removeFile("/books/sub", "a.epub")
        addFile("/books", "a.epub")
    end

    -- 换根时文件已经在新目录里：当次扫描按 md5 迁走身份，不当新书
    reset()
    util.partialMD5 = function(path) return path:find("a%.epub") and "digest-a" or "other:" .. path end
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "digest-a", title = "旧身份",
        path = "/books/a.epub", deleted = 0, sync_status = 1, inserted_at = 11,
    }
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", md5 = "other:/books/sub/c.pdf",
        title = "c", path = "/books/sub/c.pdf", deleted = 0, sync_status = 1,
    }
    removeFile("/books", "a.epub")
    addFile("/books/sub", "a.epub")
    Assert.is_true(scan("/books/sub"))
    Assert.len(renames, 1)
    Assert.eq(renames[1][2], "/books/a.epub")
    Assert.eq(renames[1][3], "/books/sub/a.epub")
    Assert.is_nil(db_rows[rowKey("local", "/books/a.epub")])
    local already = db_rows[rowKey("local", "/books/sub/a.epub")]
    Assert.eq(already.md5, "digest-a")
    Assert.eq(already.inserted_at, 11)
    Assert.eq(already.deleted, 0)
    Assert.is_nil(already.category, "新根就是 /books/sub，书在根层没有分类")
    Assert.eq(sidecar_moves[#sidecar_moves][1], "/books/a.epub")
    Assert.eq(sidecar_moves[#sidecar_moves][2], "/books/sub/a.epub")
    restoreTree()

    -- 先换根、后在文件管理器搬书再扫：第一次留下待重匹配，第二次迁走记录
    reset()
    util.partialMD5 = function(path) return path:find("a%.epub") and "digest-a" or "other:" .. path end
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "digest-a", title = "稍后搬",
        path = "/books/a.epub", deleted = 0, sync_status = 1, inserted_at = 22,
    }
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", md5 = "other:/books/sub/c.pdf",
        title = "c", path = "/books/sub/c.pdf", deleted = 0, sync_status = 1,
    }
    Assert.is_true(scan("/books/sub"))
    Assert.len(renames, 0)
    local pending = db_rows[rowKey("local", "/books/a.epub")]
    Assert.eq(pending.deleted, 1)
    Assert.eq(pending.path, "/books/a.epub")
    Assert.eq(pending.inserted_at, 22)
    removeFile("/books", "a.epub")
    addFile("/books/sub", "a.epub")
    Assert.is_true(scan("/books/sub"))
    Assert.len(renames, 1)
    Assert.eq(renames[1][2], "/books/a.epub")
    Assert.eq(renames[1][3], "/books/sub/a.epub")
    Assert.is_nil(db_rows[rowKey("local", "/books/a.epub")])
    local later = db_rows[rowKey("local", "/books/sub/a.epub")]
    Assert.eq(later.md5, "digest-a")
    Assert.eq(later.inserted_at, 22)
    Assert.eq(later.deleted, 0)
    Assert.eq(sidecar_moves[#sidecar_moves][1], "/books/a.epub")
    Assert.eq(sidecar_moves[#sidecar_moves][2], "/books/sub/a.epub")
    restoreTree()

    -- 文件已经不在、新根里也没有同 md5：整本忘掉，不能留在书架/最近阅读
    reset()
    util.partialMD5 = function(path) return "other:" .. path end
    db_rows[rowKey("local", "/books/missing.epub")] = {
        source_id = "local", stable_id = "/books/missing.epub", md5 = "gone", title = "已删",
        path = "/books/missing.epub", deleted = 0, sync_status = 1, inserted_at = 33,
    }
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", md5 = "other:/books/sub/c.pdf",
        title = "c", path = "/books/sub/c.pdf", deleted = 0, sync_status = 1,
    }
    Assert.is_true(scan("/books/sub"))
    Assert.is_nil(db_rows[rowKey("local", "/books/missing.epub")])
    Assert.is_true(hasValue(removed, "/books/missing.epub"))
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].deleted, 0)

    -- 同内容两份都还在：各是一本书，换根后仍在新根内的那本不动，旧根那本待重匹配
    reset()
    util.partialMD5 = function() return "dup" end
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "dup", title = "根上",
        path = "/books/a.epub", deleted = 0, sync_status = 1, inserted_at = 1,
    }
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", md5 = "dup", title = "目录里",
        path = "/books/sub/c.pdf", deleted = 0, sync_status = 1, inserted_at = 2,
    }
    Assert.is_true(scan("/books/sub"))
    Assert.len(renames, 0)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].deleted, 1)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].title, "根上")
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].deleted, 0)
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].title, "目录里")

    util.partialMD5 = real_md5
end

-- ── 已有行缺少作者/简介时，扫描必须补齐元数据，不能被 title 命中永久冻结 ──
do
    reset()
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", title = "旧书名",
    }
    Client.new({ path = "/books" }):scanAsync(function() end)
    flushScan()
    local a = db_rows[rowKey("local", "/books/a.epub")]
    Assert.eq(a.title, "T:/books/a.epub")
    Assert.eq(a.authors, "A:/books/a.epub")
    Assert.eq(a.intro, "D:/books/a.epub")
end

-- ── 改名识别：新路径按内容 md5 命中旧行时原地改 stable_id，不当新书插入 ──────
do
    reset()
    db_rows[rowKey("local", "/books/old_name.epub")] = {
        source_id = "local", stable_id = "/books/old_name.epub", md5 = "digest-a", title = "已有元数据",
    }
    local BookDB = require("book.books_db")
    -- 文件移进 sub/deep：category/series 由新位置派生，随 stable_id 一并刷新
    BookDB.renameStableId("local", "/books/old_name.epub", "/books/sub/deep/new_name.epub", "sub", "deep")
    Assert.is_nil(db_rows[rowKey("local", "/books/old_name.epub")])
    local renamed = db_rows[rowKey("local", "/books/sub/deep/new_name.epub")]
    Assert.not_nil(renamed)
    Assert.eq(renamed.title, "已有元数据")
    Assert.eq(renamed.md5, "digest-a")
    Assert.eq(renamed.category, "sub")
    Assert.eq(renamed.series, "deep")
    Assert.eq(#renames, 1)
end

-- ── 扫盘内的 md5 改名识别：只有旧文件已消失且新路径无任何行才改名 ──────
do
    local util = require("util")
    local real_md5 = util.partialMD5
    local digests = {}
    util.partialMD5 = function(path) return digests[path] end

    --- 跑一次全量扫描（含补齐），返回 ok, err
    local function scan()
        local ok, err
        Client.new({ path = "/books" }):scanAsync(function(o, e) ok, err = o, e end)
        flushScan()
        return ok, err
    end

    -- 真移动：旧路径已不在盘上，新路径无行 → 原地改名，继承旧行
    reset()
    digests = { ["/books/a.epub"] = "m" }
    db_rows[rowKey("local", "/books/gone.epub")] = {
        source_id = "local", stable_id = "/books/gone.epub", md5 = "m", title = "旧", inserted_at = 7,
    }
    Assert.is_true(scan())
    Assert.len(renames, 1)
    Assert.is_nil(db_rows[rowKey("local", "/books/gone.epub")])
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].inserted_at, 7)

    -- 同内容副本并存且其一元数据残缺（不在 known）：不能把另一本改名过来撞主键
    reset()
    digests = { ["/books/a.epub"] = "dup", ["/books/sub/c.pdf"] = "dup" }
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "dup",
        title = "a", authors = "x", intro = "y", deleted = 0,
    }
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", md5 = "dup", title = "c", deleted = 0,
    }
    local ok, err = scan()
    Assert.is_true(ok)
    Assert.is_nil(err)
    Assert.len(renames, 0)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].deleted, 0)
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].deleted, 0)

    -- 同内容副本还在盘上时移走另一本：收编被移走的那本（排序靠前的在盘副本不能挡住它），副本不动
    reset()
    digests = { ["/books/a.epub"] = "m", ["/books/sub/c.pdf"] = "m" }
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", md5 = "m", title = "副本", deleted = 0,
    }
    db_rows[rowKey("local", "/books/zz_gone.epub")] = {
        source_id = "local", stable_id = "/books/zz_gone.epub", md5 = "m", title = "被移走", deleted = 0,
        inserted_at = 7,
    }
    Assert.is_true(scan())
    Assert.len(renames, 1)
    Assert.eq(renames[1][2], "/books/zz_gone.epub")
    Assert.eq(renames[1][3], "/books/a.epub")
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].inserted_at, 7)
    Assert.is_nil(db_rows[rowKey("local", "/books/zz_gone.epub")])
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].title, "副本")
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].deleted, 0)

    -- 新路径是墓碑：旧文件虽已消失，也不改名，墓碑由快照复活
    reset()
    digests = { ["/books/a.epub"] = "m" }
    db_rows[rowKey("local", "/books/gone.epub")] = {
        source_id = "local", stable_id = "/books/gone.epub", md5 = "m", title = "旧",
    }
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "m", title = "a", deleted = 1,
    }
    Assert.is_true(scan())
    Assert.len(renames, 0)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].deleted, 0)

    -- 旧行是墓碑（用户删过的书）：同内容新文件当新书入库，不收编墓碑复活旧书的进度笔记
    reset()
    digests = { ["/books/a.epub"] = "m" }
    db_rows[rowKey("local", "/books/deleted.epub")] = {
        source_id = "local", stable_id = "/books/deleted.epub", md5 = "m", title = "删过", deleted = 1,
    }
    Assert.is_true(scan())
    Assert.len(renames, 0)
    Assert.eq(db_rows[rowKey("local", "/books/deleted.epub")].deleted, 1)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].deleted, 0)

    util.partialMD5 = real_md5
end

-- ── 增量扫盘：扫盘不开文档；补齐另开；指纹未变不重算 md5；cover_tried 后续跳过 ──────
do
    local util = require("util")
    local real_md5 = util.partialMD5
    local hashed = {}
    util.partialMD5 = function(path)
        hashed[#hashed + 1] = path
        return "md5:" .. path
    end

    reset()
    local c = Client.new({ path = "/books" })
    c:scanAsync(function() end)
    flushScan()
    Assert.len(opened, 5, "补齐开引擎，扫盘本身不开")
    Assert.eq(props_read, 5)
    Assert.len(hashed, 6)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].title, "T:/books/a.epub")
    db_rows[rowKey("local", "/books/a.epub")].percent = 42

    -- 同一会话再扫：不算 md5、不开文档、不写库；补齐无待办
    opened, upserts, removed, hashed, dirs_scanned = {}, {}, {}, {}, {}
    local ok
    c:scanAsync(function(v) ok = v end)
    flushScan()
    Assert.is_true(ok)
    Assert.is_true(#dirs_scanned > 0)
    Assert.len(hashed, 0)
    Assert.len(opened, 0)
    Assert.eq(props_read, 5)
    Assert.len(upserts, 0, "盘与库一致：不 reconcile")
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].percent, 42)

    -- 重启（新实例读回索引）：已 cover_tried 不再开，md5 不重算
    c = Client.new({ path = "/books" })
    c:scanAsync(function() end)
    flushScan()
    Assert.len(opened, 0)
    Assert.len(hashed, 0)

    -- 清封面标记后下一轮补齐再试；扫盘参数不再有 retry_covers
    require("source.local.scan_db").resetCovers()
    opened = {}
    c:scanAsync(function() end)
    flushScan()
    Assert.is_true(#opened > 0)
    Assert.len(hashed, 0)
    opened = {}
    c:scanAsync(function() end)
    flushScan()
    Assert.len(opened, 0, "补齐后仍认 cover_tried")

    -- 改过一本（修改时间变了）：只重算它的 md5；内容没变就仍不开文档
    MTIMES["/books/sub/c.pdf"] = 99
    c:scanAsync(function() end)
    flushScan()
    Assert.eq(table.concat(hashed, ","), "/books/sub/c.pdf")
    Assert.len(opened, 0)
    MTIMES = {}

    -- 库里的书被外部下架：批内 commit 恢复在架（指纹未变不重开）
    db_rows[rowKey("local", "/books/a.epub")].deleted = 1
    c:scanAsync(function() end)
    flushScan()
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].deleted, 0)

    -- 索引丢了：重算 md5；已有封面的只记 tried 不开；缺封面的补齐开一次
    scan_rows = {}
    COVERS["/data/.moon/cache/local/image//books/a.epub.png"] = true
    c = Client.new({ path = "/books" })
    opened, covers_saved, hashed = {}, {}, {}
    local props_before = props_read
    c:scanAsync(function() end)
    flushScan()
    Assert.len(hashed, 6)
    Assert.len(opened, 4)
    Assert.is_false(hasValue(opened, "/books/a.epub"))
    Assert.eq(props_read - props_before, 4)
    Assert.len(covers_saved, 4)

    opened = {}
    c:scanAsync(function() end)
    flushScan()
    COVERS = {}
    Assert.len(opened, 0)

    -- 解析过（有 md5）但书本身没有作者/简介：不因缺字段每轮重解析
    reset()
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "md5:/books/a.epub", title = "只有书名",
        deleted = 0, sync_status = 1, path = "/books/a.epub",
    }
    scan_rows["/books/a.epub"] = { fp = "10:0", md5 = "md5:/books/a.epub", cover = true }
    COVERS["/data/.moon/cache/local/image//books/a.epub.png"] = true
    -- 其余书也要有索引否则补齐会开
    for _, path in ipairs({
        "/books/note.md", "/books/sub/c.pdf", "/books/sub/d.djvu",
        "/books/sub/bad.epub", "/books/sub/deep/e.epub",
    }) do
        scan_rows[path] = { fp = "10:0", md5 = "md5:" .. path, cover = true }
        db_rows[rowKey("local", path)] = {
            source_id = "local", stable_id = path, md5 = "md5:" .. path, title = path,
            deleted = 0, sync_status = 1, path = path,
        }
        COVERS["/data/.moon/cache/local/image/" .. path .. ".png"] = true
    end
    Client.new({ path = "/books" }):scanAsync(function() end)
    flushScan()
    COVERS = {}
    Assert.is_false(hasValue(opened, "/books/a.epub"))
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].title, "只有书名")

    util.partialMD5 = real_md5
end

-- ── 关闭「按文件夹分类」：不由目录派生分类 / 系列（手动编辑保留），第 4 层也收；再打开时按目录重算 ──────
do
    reset()
    db_rows[rowKey("local", "/books/sub/c.pdf")] = {
        source_id = "local", stable_id = "/books/sub/c.pdf", title = "c", path = "/books/sub/c.pdf",
        md5 = "md5", category = "手动", deleted = 0, sync_status = 1,
    }
    Client.new({ path = "/books", folder_category = false }):scanAsync(function() end)
    Stubs.flush()
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].category, "手动", "关闭时扫盘不覆盖手动分类")
    Assert.is_nil(db_rows[rowKey("local", "/books/sub/deep/e.epub")].series)
    Assert.not_nil(db_rows[rowKey("local", "/books/sub/deep/x4/f.epub")])
    upserts = {}
    Client.new({ path = "/books" }):scanAsync(function() end)
    Stubs.flush()
    Assert.is_true(#upserts > 0, "分类与目录不一致不走 upToDate 快路径")
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].category, "sub")
end

-- ── 同路径换了文件（删书后拷入同名新书）：删旧封面重提、刷新元数据、绕过位图缓存 ──────
do
    local util = require("util")
    local real_md5 = util.partialMD5
    local invalidated = {}
    package.loaded["ui.themes.widgets.image"] = {
        invalidate = function(path) invalidated[#invalidated + 1] = path end,
    }
    local cover = "/data/.moon/cache/local/image//books/a.epub.png"

    -- 内容没变：封面已缓存照旧跳过
    reset()
    util.partialMD5 = function() return "old" end
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "old", deleted = 1, sync_status = 0,
        title = "旧书", authors = "旧作者", intro = "旧简介", inserted_at = 7,
    }
    COVERS[cover] = true
    Client.new({ path = "/books" }):scanAsync(function() end)
    flushScan()
    Assert.is_false(hasValue(opened, "/books/a.epub"))
    Assert.is_false(hasValue(removed_files, cover))
    Assert.len(invalidated, 0)

    -- 内容变了：扫盘清旧封面入库，补齐再开引擎
    reset()
    util.partialMD5 = function(path) return path == "/books/a.epub" and "new" or nil end
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "old", deleted = 1, sync_status = 0,
        title = "旧书", authors = "旧作者", intro = "旧简介", inserted_at = 7,
    }
    COVERS[cover] = true
    Client.new({ path = "/books" }):scanAsync(function() end)
    flushScan()
    Assert.is_true(hasValue(removed_files, cover))
    Assert.is_true(hasValue(opened, "/books/a.epub"))
    Assert.is_true(hasValue(covers_saved, cover .. ".part"))
    local a = db_rows[rowKey("local", "/books/a.epub")]
    Assert.eq(a.md5, "new")
    Assert.eq(a.title, "T:/books/a.epub")
    Assert.eq(a.deleted, 0)
    Assert.eq(invalidated[1], cover)
    Assert.len(renames, 0)

    -- 内容变了：单本入库（导入同名文件）同样重提
    reset()
    invalidated = {}
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local", stable_id = "/books/a.epub", md5 = "old", deleted = 1,
        title = "旧书", authors = "旧作者", intro = "旧简介",
    }
    COVERS[cover] = true
    local ok
    Client.new({ path = "/books" }):indexOneAsync("/books/a.epub", function(o) ok = o end)
    Stubs.flush()
    Assert.is_true(ok)
    Assert.is_true(hasValue(removed_files, cover))
    Assert.eq(opened[1], "/books/a.epub")
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].title, "T:/books/a.epub")
    Assert.eq(invalidated[1], cover)

    COVERS = {}
    package.loaded["ui.themes.widgets.image"] = nil
    util.partialMD5 = real_md5
end

-- ── 补齐时引擎崩：跳过该书继续，扫盘已用文件名入库；同一会话不再打开坏书 ──────
do
    reset()
    CRASH_AT["/books/sub/c.pdf"] = true
    local ok, err
    local c = Client.new({ path = "/books" })
    c:scanAsync(function(o, e) ok, err = o, e end)
    flushScan()
    Assert.is_true(ok)
    Assert.is_nil(err)
    Assert.is_true(job_runs >= 2, "扫盘 1 + 补齐至少 1（崩了会再开）")
    Assert.eq(db_rows[rowKey("local", "/books/sub/c.pdf")].title, "c")
    Assert.eq(db_rows[rowKey("local", "/books/sub/deep/e.epub")].title, "T:/books/sub/deep/e.epub")
    Assert.is_true(scan_rows["/books/sub/c.pdf"].cover, "崩过的书落 cover_tried，续跑跳过")

    -- 同一会话再扫：不再打开坏书
    job_runs, opened = 0, {}
    c:scanAsync(function(o, e) ok, err = o, e end)
    flushScan()
    Assert.is_true(ok)
    Assert.is_false(hasValue(opened, "/books/sub/c.pdf"))

    -- 两本坏书：逐本跳过，最终收敛
    reset()
    CRASH_AT["/books/a.epub"] = true
    CRASH_AT["/books/sub/deep/e.epub"] = true
    Client.new({ path = "/books" }):scanAsync(function(o, e) ok, err = o, e end)
    flushScan()
    Assert.is_true(ok)
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].title, "a")
    Assert.is_true(scan_rows["/books/a.epub"].cover)
    Assert.is_true(scan_rows["/books/sub/deep/e.epub"].cover)

    -- 扫盘阶段失败（书库根列不出来）：不重试，照常报错
    reset()
    DENIED_DIRS["/books"] = true
    Client.new({ path = "/books" }):scanAsync(function(o, e) ok, err = o, e end)
    flushScan()
    DENIED_DIRS["/books"] = nil
    Assert.is_false(ok)
    Assert.eq(job_runs, 1)
end

-- ── 断开续扫：扫盘取消后批内指纹/书目已落盘；on_cancelled 仍补齐已入库的；再扫不重算 md5 ──────
do
    local util = require("util")
    local real_md5 = util.partialMD5
    local hashed = {}
    util.partialMD5 = function(path)
        hashed[#hashed + 1] = path
        return "md5:" .. path
    end
    reset()
    local c = Client.new({ path = "/books" })
    local handle = c:scanAsync(function() end)
    -- 扫盘 worker 已同步跑完并批落盘；取消跳过 reconcile，on_cancelled 仍 ensureEnrich
    handle:cancel()
    Stubs.flush()
    Assert.is_true(#hashed >= 6)
    Assert.not_nil(scan_rows["/books/a.epub"])
    Assert.not_nil(db_rows[rowKey("local", "/books/a.epub")])
    Assert.is_true(#opened >= 1, "取消扫盘后仍补齐已入库的书")
    Assert.eq(db_rows[rowKey("local", "/books/a.epub")].title, "T:/books/a.epub")

    hashed, opened = {}, {}
    c:scanAsync(function() end)
    flushScan()
    Assert.len(hashed, 0, "续扫复用指纹，不重算 md5")
    Assert.len(opened, 0, "补齐已完成，无待办")
    util.partialMD5 = real_md5
end

-- ── 单本入库：只解析目标文件，不扫盘、不清失效 ──────
do
    reset()
    db_rows[rowKey("local", "/books/gone.epub")] = {
        source_id = "local", stable_id = "/books/gone.epub", title = "gone",
    }
    local ok, err
    Client.new({ path = "/books" }):indexOneAsync("/books/a.epub", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    Assert.is_true(ok)
    Assert.is_nil(err)
    Assert.len(dirs_scanned, 0)
    Assert.len(opened, 1)
    Assert.eq(opened[1], "/books/a.epub")
    local a = db_rows[rowKey("local", "/books/a.epub")]
    Assert.not_nil(a)
    Assert.eq(a.title, "T:/books/a.epub")
    Assert.eq(a.path, "/books/a.epub")
    Assert.is_nil(a.category)
    Assert.is_nil(a.series)
    -- 其它库内行不受影响（无 prune）
    Assert.not_nil(db_rows[rowKey("local", "/books/gone.epub")])
    Assert.len(removed, 0)

    -- 开文档时子进程被杀：书仍入库，书名取自文件名
    CRASH_AT["/books/boom.epub"] = true
    ok, err = nil, nil
    Client.new({ path = "/books" }):indexOneAsync("/books/boom.epub", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    CRASH_AT["/books/boom.epub"] = nil
    Assert.is_true(ok)
    Assert.is_nil(err)
    Assert.not_nil(db_rows[rowKey("local", "/books/boom.epub")])
    Assert.eq(db_rows[rowKey("local", "/books/boom.epub")].title, "boom")

    -- 非法扩展名 / 空路径
    ok, err = true, nil
    Client.new({ path = "/books" }):indexOneAsync("/books/old.cbr", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    Assert.is_nil(ok)
    Assert.not_nil(err)

    ok, err = true, nil
    Client.new({ path = "/books" }):indexOneAsync("", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    Assert.is_nil(ok)
    Assert.not_nil(err)
end

-- ── importAsync：文件名消毒 + 重名避让 + 入库；rename 由 os.rename 打桩 ──────
do
    reset()
    local real_rename = os.rename
    local renamed = {}
    os.rename = function(from, to)
        -- 只记书籍落位（封面 PNG 的 .part→.png 改名也在此钩子上，滤掉）
        if tostring(to):match("%.epub$") then
            renamed[#renamed + 1] = { from, to }
        end
        return true
    end

    -- 文件名含路径分隔符 → 消毒下划线
    local ok, err
    Client.new({ path = "/books" }):importAsync("/tmp/dl.epub", "sub/a.epub", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    Assert.is_true(ok)
    Assert.is_nil(err)
    Assert.eq(#renamed, 1)
    Assert.eq(renamed[1][1], "/tmp/dl.epub")
    Assert.eq(renamed[1][2], "/books/sub_a.epub")
    local row = db_rows[rowKey("local", "/books/sub_a.epub")]
    Assert.not_nil(row)
    Assert.eq(row.path, "/books/sub_a.epub")
    Assert.is_nil(row.category)
    Assert.is_nil(row.series)

    -- 与库内已有文件重名 → 加 " (2)"
    ok, err = nil, nil
    Client.new({ path = "/books" }):importAsync("/tmp/dl2.epub", "a.epub", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    Assert.is_true(ok)
    Assert.eq(#renamed, 2)
    Assert.eq(renamed[2][2], "/books/a (2).epub")
    Assert.not_nil(db_rows[rowKey("local", "/books/a (2).epub")])

    -- 未配置路径：报错（下一帧回调），不碰文件
    ok, err = true, nil
    Client.new({}):importAsync("/tmp/dl.epub", "x.epub", function(o, e)
        ok, err = o, e
    end)
    Assert.is_true(ok, "失败也不得同步回调")
    Stubs.flush()
    Assert.is_nil(ok)
    Assert.not_nil(err)
    Assert.eq(#renamed, 2)

    -- 空文件名：消毒前即为空，报错
    ok, err = true, nil
    Client.new({ path = "/books" }):importAsync("/tmp/dl.epub", "", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    Assert.is_nil(ok)
    Assert.eq(err, "无效文件名")

    -- 无扩展名文件名：落位后由 indexOneAsync 拒绝（异步）
    ok, err = true, nil
    Client.new({ path = "/books" }):importAsync("/tmp/dl.epub", "  ", function(o, e)
        ok, err = o, e
    end)
    Stubs.flush()
    Assert.is_nil(ok)
    Assert.eq(err, "不支持的文件格式")

    os.rename = real_rename
end

-- ── importAsync 跨设备复制：close 刷盘失败（磁盘满）要报错并删掉半截文件，不入库 ──
do
    reset()
    local real_rename, real_open, real_remove = os.rename, io.open, os.remove
    local removed = {}
    os.rename = function() return nil, "cross-device" end
    os.remove = function(p) removed[#removed + 1] = p; return true end
    io.open = function(path, mode)
        if path == "/tmp/full.epub" then
            local sent = false
            return { read = function() if sent then return nil end sent = true; return "data" end,
                close = function() return true end }
        end
        if path == "/books/full.epub" and mode == "wb" then
            return { write = function(self) return self end,
                close = function() return nil, "No space left on device" end }
        end
        return real_open(path, mode)
    end
    local ok, err = true, nil
    Client.new({ path = "/books" }):importAsync("/tmp/full.epub", "full.epub", function(o, e) ok, err = o, e end)
    Stubs.flush()
    io.open, os.rename, os.remove = real_open, real_rename, real_remove
    Assert.is_nil(ok)
    Assert.eq(err, "No space left on device")
    Assert.contains(removed, "/books/full.epub")
    Assert.is_nil(db_rows[rowKey("local", "/books/full.epub")])
end

-- ── moveBook：改分类/系列 = 移动文件；四表迁移 + 重名/非法目录名拒绝 ──────
do
    reset()
    db_rows[rowKey("local", "/books/a.epub")] = {
        source_id = "local",
        stable_id = "/books/a.epub",
        title = "A",
    }
    local real_rename = os.rename
    local renamed = {}
    os.rename = function(from, to)
        renamed[#renamed + 1] = { from, to }
        return true
    end

    -- 根目录的书给分类+系列 → 移到 root/分类/系列/ 下，身份迁移；.sdr 边车目录跟随
    local c = Client.new({ path = "/books" })
    local new_id, err = c:moveBook("/books/a.epub", "科幻", "三部曲")
    Assert.is_nil(err)
    Assert.eq(new_id, "/books/科幻/三部曲/a.epub")
    Assert.eq(#renamed, 1)
    Assert.eq(renamed[1][1], "/books/a.epub")
    Assert.eq(renamed[1][2], "/books/科幻/三部曲/a.epub")
    Assert.eq(sidecar_moves[#sidecar_moves][1], "/books/a.epub")
    Assert.eq(sidecar_moves[#sidecar_moves][2], "/books/科幻/三部曲/a.epub")
    Assert.eq(#renames, 1)
    Assert.eq(renames[1][2], "/books/a.epub")
    Assert.eq(renames[1][3], "/books/科幻/三部曲/a.epub")
    Assert.is_nil(db_rows[rowKey("local", "/books/a.epub")])
    local row = db_rows[rowKey("local", "/books/科幻/三部曲/a.epub")]
    Assert.not_nil(row)
    Assert.eq(row.category, "科幻")
    Assert.eq(row.series, "三部曲")

    -- 位置没变（分类即现目录）：原样返回，不动文件不动库
    local before_files, before_renames = #renamed, #renames
    new_id, err = c:moveBook("/books/sub/c.pdf", "sub", nil)
    Assert.eq(new_id, "/books/sub/c.pdf")

    -- 关闭「按文件夹分类」：编辑分类 / 系列只改库，不移动文件、不建目录
    local flat_files, flat_renames = #renamed, #renames
    new_id, err = Client.new({ path = "/books", folder_category = false }):moveBook("/books/sub/c.pdf", "新分类", "新系列")
    Assert.is_nil(err)
    Assert.eq(new_id, "/books/sub/c.pdf")
    Assert.eq(#renamed, flat_files)
    Assert.eq(#renames, flat_renames)
    Assert.is_nil(err)
    Assert.eq(#renamed, before_files)
    Assert.eq(#renames, before_renames)

    -- 只有系列没有分类：系列丢弃（扫盘模型里系列必须挂在分类下），落根目录
    new_id, err = c:moveBook("/books/sub/c.pdf", nil, "孤立系列")
    Assert.is_nil(err)
    Assert.eq(new_id, "/books/c.pdf")
    Assert.eq(renamed[#renamed][2], "/books/c.pdf")

    -- 非法目录名（路径分隔符 / 点开头）：拒绝，不碰文件
    before_files = #renamed
    new_id, err = c:moveBook("/books/a.epub", "科/幻", nil)
    Assert.is_nil(new_id)
    Assert.not_nil(err)
    new_id, err = c:moveBook("/books/a.epub", ".hidden", nil)
    Assert.is_nil(new_id)
    Assert.not_nil(err)
    Assert.eq(#renamed, before_files)

    -- 目标位置已有同名文件：拒绝（虚拟目录树里临时塞一个冲突文件）
    table.insert(TREE["/books/sub"], "a.epub")
    new_id, err = c:moveBook("/books/a.epub", "sub", nil)
    Assert.is_nil(new_id)
    Assert.not_nil(err)
    Assert.eq(#renamed, before_files)
    TREE["/books/sub"][#TREE["/books/sub"]] = nil

    -- 未配置路径：直接报错
    new_id, err = Client.new({}):moveBook("/books/a.epub", "科幻", nil)
    Assert.is_nil(new_id)
    Assert.not_nil(err)

    -- 身份迁移失败：书移回原处，报错而不是返回新路径
    local BookDB = require("book.books_db")
    local real_rename_id = BookDB.renameStableId
    BookDB.renameStableId = function() return false end
    new_id, err = c:moveBook("/books/a.epub", "科幻", nil)
    Assert.is_nil(new_id)
    Assert.eq(err, "更新书籍身份失败")
    Assert.eq(renamed[#renamed][1], "/books/科幻/a.epub")
    Assert.eq(renamed[#renamed][2], "/books/a.epub")
    BookDB.renameStableId = real_rename_id

    -- .sdr 移动失败：书移回原处，不改库
    local before_renames_id = #renames
    before_files = #renamed
    sidecar_fail = "busy"
    new_id, err = c:moveBook("/books/a.epub", "科幻", nil)
    sidecar_fail = nil
    Assert.is_nil(new_id)
    Assert.matches(err, "busy")
    Assert.eq(#renames, before_renames_id)
    Assert.eq(renamed[#renamed][1], "/books/科幻/a.epub")
    Assert.eq(renamed[#renamed][2], "/books/a.epub")

    os.rename = real_rename
end

-- ── cachedCoverPath：冒号调用约定（源门面以 self._client:cachedCoverPath 调用）──
do
    reset()
    local c = Client.new({ path = "/books" })
    -- stub lfs 对封面路径一律返回 nil → 不存在
    Assert.is_nil(c:cachedCoverPath("whatever"))
end

-- ── 书库目录不得落在插件数据目录内 ────────────────────
do
    reset()
    local ok, err = Client.new({ path = "/data/.moon" }):validatePath()
    Assert.is_false(ok)
    Assert.eq(err, "书库目录不能是插件数据目录")

    ok, err = Client.new({ path = "/data/.moon/cache" }):validatePath()
    Assert.is_false(ok)
    Assert.eq(err, "书库目录不能是插件数据目录")
end

-- 文件名「书名 - 作者」不拆、不对调。文档元数据才是书名和作者。
-- 封面已经在（阅读时先存了封面）或旧版把两半拆反并记过 tried，下一轮仍然核对一次。
do
    local fname = "毛泽东传(共6册) - 中央文献研究室.epub"
    local path = "/books/" .. fname
    local stem = "毛泽东传(共6册) - 中央文献研究室"
    local cover = "/data/.moon/cache/local/image/" .. path .. ".png"
    table.insert(TREE["/books"], fname)
    local doc = { title = "毛泽东传(共6册)", authors = "中央文献研究室", description = "" }

    local function scan()
        local ok, err
        Client.new({ path = "/books" }):scanAsync(function(o, e) ok, err = o, e end)
        flushScan()
        return ok, err
    end

    reset()
    PROPS[path] = doc
    Assert.is_true(scan())
    local guessed
    for _, row in ipairs(upserts) do
        if row.path == path or row.stable_id == path then
            guessed = row.title
            Assert.eq(row.title, stem, "扫盘不把「书名 - 作者」拆反")
            Assert.is_nil(row.authors)
        end
    end
    Assert.eq(guessed, stem)
    local row = db_rows[rowKey("local", path)]
    Assert.eq(row.title, "毛泽东传(共6册)")
    Assert.eq(row.authors, "中央文献研究室")

    -- 封面已在、索引还没记 tried：书名仍是整段文件名，必须开文档用元数据盖掉
    reset()
    PROPS[path] = doc
    db_rows[rowKey("local", path)] = {
        source_id = "local", stable_id = path, path = path, md5 = "keep",
        title = stem, deleted = 0, sync_status = 1,
    }
    scan_rows[path] = { fp = "10:0", md5 = "keep", cover = false }
    COVERS[cover] = true
    opened = {}
    Assert.is_true(scan())
    Assert.is_true(hasValue(opened, path), "有封面但书名还是文件名，要读元数据")
    row = db_rows[rowKey("local", path)]
    Assert.eq(row.title, "毛泽东传(共6册)")
    Assert.eq(row.authors, "中央文献研究室")

    -- 旧兜底：书名=右半、作者=左半，封面和 tried 都在。再扫用文档元数据改回来，下一轮不开。
    reset()
    PROPS[path] = doc
    db_rows[rowKey("local", path)] = {
        source_id = "local", stable_id = path, path = path, md5 = "keep",
        title = "中央文献研究室", authors = "毛泽东传", deleted = 0, sync_status = 1,
    }
    scan_rows[path] = { fp = "10:0", md5 = "keep", cover = true }
    COVERS[cover] = true
    opened = {}
    Assert.is_true(scan())
    Assert.is_true(hasValue(opened, path), "拆反的旧行即使 tried 也再核对")
    row = db_rows[rowKey("local", path)]
    Assert.eq(row.title, "毛泽东传(共6册)")
    Assert.eq(row.authors, "中央文献研究室")
    opened = {}
    Assert.is_true(scan())
    Assert.is_false(hasValue(opened, path), "核对过后不再打开")

    -- 文档没有书名：拆反的旧值留着，但只试这一次
    reset()
    PROPS[path] = { title = "", authors = "", description = "" }
    db_rows[rowKey("local", path)] = {
        source_id = "local", stable_id = path, path = path, md5 = "keep",
        title = "中央文献研究室", authors = "毛泽东传", deleted = 0, sync_status = 1,
    }
    scan_rows[path] = { fp = "10:0", md5 = "keep", cover = true }
    COVERS[cover] = true
    opened = {}
    Assert.is_true(scan())
    Assert.is_true(hasValue(opened, path))
    row = db_rows[rowKey("local", path)]
    Assert.eq(row.title, "中央文献研究室", "没有文档书名时不瞎改")
    Assert.eq(row.authors, "毛泽东传")
    opened = {}
    Assert.is_true(scan())
    Assert.is_false(hasValue(opened, path), "没有元数据也只核对一次")

    -- 用户改过的书名不是文件名的两半：有封面就不开
    reset()
    PROPS[path] = doc
    db_rows[rowKey("local", path)] = {
        source_id = "local", stable_id = path, path = path, md5 = "keep",
        title = "自定义书名", authors = "自定义作者", deleted = 0, sync_status = 1,
    }
    scan_rows[path] = { fp = "10:0", md5 = "keep", cover = true, props = true }
    COVERS[cover] = true
    opened = {}
    Assert.is_true(scan())
    Assert.is_false(hasValue(opened, path))
    Assert.eq(db_rows[rowKey("local", path)].title, "自定义书名")
    Assert.eq(db_rows[rowKey("local", path)].authors, "自定义作者")

    for i, name in ipairs(TREE["/books"]) do
        if name == fname then table.remove(TREE["/books"], i) break end
    end
    PROPS[path] = nil
    COVERS[cover] = nil
end

-- ── 换设备：已配置路径在本机失效 ────────────────────
do
    reset()
    Assert.is_false(Client.new({ path = "/books" }):localRootMissing())
    Assert.is_true(Client.new({ path = "/mnt/us/books" }):localRootMissing())
    Assert.is_false(Client.new({ path = "" }):localRootMissing(), "空路径算未配置")
    Assert.is_false(Client.new({ path = "/mnt/us/books" }, {
        webdav_url = "https://dav.example/books",
    }):localRootMissing(), "WebDAV 模式不看本地目录")
end

os.time = real_time
os.remove = real_remove

for _, name in ipairs({
    "libs/libkoreader-lfs",
    "utils.paths",
    "document/documentregistry",
    "utils.task",
    "book.books_db",
    "source.local.scan_db",
    "source.local.client",
}) do
    package.preload[name] = nil
    package.loaded[name] = nil
end

-- ── AZW3 只探文件头（引擎没载文档，格式恒为 Unknown format）：仍取元数据和封面；引擎真加载失败才放弃 ──────
do
    local real_registry = package.loaded["document/documentregistry"]
    local Registry = { hasProvider = function() return true end }
    package.loaded["document/documentregistry"] = Registry
    local real_cover = package.loaded["book.cover"]
    local saved = 0
    package.loaded["book.cover"] = { save = function() saved = saved + 1 end }
    local function fakeDoc(loaded)
        return {
            _loaded = loaded,
            loadDocument = function() return true end,
            getDocumentFormat = function() return "Unknown format" end,
            getProps = function() return { title = "鬼", description = "" } end,
            close = function() end,
        }
    end
    local Common = require("source.local.common")
    Registry.openDocument = function() return fakeDoc(nil) end
    local props = Common.parseBookProps("/books/z.azw3", "/books/z-probe.azw3")
    Assert.eq(props and props.title, "鬼")
    Assert.eq(saved, 1)
    Registry.openDocument = function() return fakeDoc(true) end
    Assert.is_nil(Common.parseBookProps("/books/z.azw3", "/books/z-err.azw3"))
    Assert.eq(saved, 1)
    package.loaded["document/documentregistry"] = real_registry
    package.loaded["book.cover"] = real_cover
end

-- ── 取元数据中途抛错：文档照样关闭（crengine 不关会一直占内存） ──────
do
    local real_registry = package.loaded["document/documentregistry"]
    local closed = 0
    package.loaded["document/documentregistry"] = {
        hasProvider = function() return true end,
        openDocument = function()
            return { getProps = function() error("boom") end, close = function() closed = closed + 1 end }
        end,
    }
    local Common = require("source.local.common")
    Assert.is_nil(Common.parseBookProps("/books/bad.epub"))
    Assert.eq(closed, 1)
    package.loaded["document/documentregistry"] = real_registry
end

-- ── KOReader 自定义封面（sidecar cover.*）优先于书内封面；没设过就照常取书内封面 ──────
do
    local real_registry = package.loaded["document/documentregistry"]
    local real_cover = package.loaded["book.cover"]
    local real_ds = package.loaded["docsettings"]
    local from, closed = {}, 0
    package.loaded["book.cover"] = { save = function(d, target)
        from[#from + 1] = d.name
        return d.name == "custom"
    end }
    local custom
    package.loaded["docsettings"] = { findCustomCoverFile = function(_, p) return custom and p .. ".sdr/cover.jpg" end }
    package.loaded["document/documentregistry"] = {
        hasProvider = function() return true end,
        openDocument = function(_, p)
            local name = p:match("cover%.jpg$") and "custom" or "book"
            return { name = name, getProps = function() return { title = "t" } end,
                close = function() closed = closed + 1 end }
        end,
    }
    local Common = require("source.local.common")
    Common.parseBookProps("/books/c1.mobi")
    Assert.eq(table.concat(from, ","), "book")
    from, custom = {}, true
    Common.parseBookProps("/books/c2.mobi")
    Assert.eq(table.concat(from, ","), "custom", "自定义封面落盘后不再取书内封面")
    Assert.eq(closed, 3, "封面图文档与书都关闭")
    package.loaded["document/documentregistry"] = real_registry
    package.loaded["book.cover"] = real_cover
    package.loaded["docsettings"] = real_ds
end
