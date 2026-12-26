--[[--
本地源：WebDAV 书库。按需下载正文、删除、单本上行与连通性测试。
目录、书目、进度编码都在 source.local.layout，这里不出现风格名字。
函数首参即 LocalClient，由 source.local.client 装配为方法。

@module koplugin.book.source.local.webdav
--]]

local lfs = require("libs/libkoreader-lfs")
local Text = require("utils.text")
local _ = require("l10n").get("source.local")
local T = require("ffi/util").template
local Job = require("workers.job")
local Common = require("source.local.common")

local SOURCE_ID = Common.SOURCE_ID
local defer, isBookFile, localRoot, ensureParent = Common.defer, Common.isBookFile, Common.localRoot, Common.ensureParent
local fetchText, putText = Common.fetchText, Common.putText
local remoteStableId, remoteRelativePath = Common.remoteStableId, Common.remoteRelativePath
local sidecarKey, stem, readFile, writeFile, field = Common.sidecarKey, Common.stem, Common.readFile, Common.writeFile, Common.field
local eachAsync, coverPath = Common.eachAsync, Common.coverPath
local safeRel = Common.safeRel
local parseBookProps, scanFiles = Common.parseBookProps, Common.scanFiles
local moonPath, coverRemotePath = Common.moonPath, Common.coverRemotePath

local Webdav = {}

-- 上传失败的书多久内不再自动重传（秒）；每轮同步都重传整个失败批次会拖垮网络
local UPLOAD_COOLDOWN = 3600

--- books.sync 的 category 首部系列前缀：`<系列>\n#编号#\n`。
local SERIES_PREFIX = "^<(.-)>%s*\n%s*#(.-)#%s*\n"

--- books.sync 条目 → books 行。契约与静读天下 / book 服务端一致：
--- favorite 才是分类；category 是换行分隔的标签集，首部可能带系列前缀。
---@param entry table
---@param rel string
---@return table
local function entryRow(entry, rel)
    local tags = type(entry.category) == "string" and entry.category or ""
    return {
        source_id = SOURCE_ID, stable_id = remoteStableId(rel),
        title = field(entry.bookName), authors = field(entry.author),
        intro = field(entry.description), category = field(entry.favorite),
        series = field(entry.series) or field(tags:match(SERIES_PREFIX)),
    }
end

--- books 行 → books.sync 条目。在远端原条目上改，评分、分组、添加时间等本插件不管的字段原样保留。
---@param self LocalClient
---@param row Book
---@param rel string
---@param base table|nil 远端原条目
---@return table
local function rowEntry(self, row, rel, base)
    local entry = {}
    for k, v in pairs(base or {}) do entry[k] = v end
    if not base then
        entry.addTime = os.time() * 1000
        entry.deviceId = require("utils.device_id").ensure()
        entry.downloadUrl = "[WebDav]/" .. self:webdavPath() .. "/" .. rel
        entry.coverUrl, entry.rate, entry.groupName = "", "0", ""
        entry.groupBooks = require("rapidjson").array()
    end
    local category = type(entry.category) == "string" and entry.category or ""
    local _series, prefix_num = category:match(SERIES_PREFIX)
    local tags = Text.trim((category:gsub(SERIES_PREFIX, "")))
    local series = row.series or ""
    local num = math.floor(tonumber(entry.seriesNum) or tonumber(prefix_num) or 0)
    entry.filename = rel
    entry.bookName = row.title or stem(rel)
    entry.author = row.authors or ""
    entry.description = row.intro or ""
    entry.favorite = row.category or ""
    entry.series, entry.seriesNum = series, num
    entry.category = series ~= "" and string.format("<%s>\n#%d#\n%s", series, num, tags) or tags
    return entry
end

local ENTRY_FIELDS = { "filename", "bookName", "author", "description", "favorite", "category", "series", "seriesNum" }

---@return boolean
local function sameEntry(a, b)
    for _idx, key in ipairs(ENTRY_FIELDS) do
        if tostring(a[key] or "") ~= tostring(b[key] or "") then return false end
    end
    return true
end

--- 解析 .Moon+/books.sync：明文 JSON，或 zlib 压缩的 JSON（解压尺寸未知，逐级试缓冲区）。
---@param raw string
---@return any|nil
local function decodeBooksSync(raw)
    local JSON = require("utils.json")
    local ok_json, decoded = pcall(JSON.decode, raw)
    if ok_json then
        return decoded
    end
    local Zlib = require("ffi/zlib")
    for _idx, size in ipairs({ 65536, 262144, 1048576, 4194304, 16777216 }) do
        local inflated_ok, inflated = pcall(Zlib.zlib_uncompress, raw, size)
        if inflated_ok then
            ok_json, decoded = pcall(JSON.decode, inflated)
            if ok_json then
                return decoded
            end
        end
    end
    return nil
end

--- 书目版本谱系：每次写回把所有条目盖上 syncVersion = max(远端版本, 本地记录) + 1、syncDevice = 本机，
--- 本地记下最后见到 / 写出的「版本 + 写入者」。拉到的书目比记录新、或同版本同写入者，才认「别的设备删了」
--- 而删本地文件（见 pullBooksSync）。放在条目上而不是外层：books.sync 对静读天下 / book 服务端仍是条目数组；
--- 它们重写时字段原样保留就还是同一谱系，丢了就回到无版本号（按今天的行为处理）。
---@param decoded table[] books.sync 条目
---@return integer|nil version
---@return string|nil device
local function listVersion(decoded)
    local version, device
    for _idx, entry in ipairs(decoded) do
        local v = type(entry) == "table" and tonumber(entry.syncVersion)
        if v and (not version or v > version) then
            version, device = v, type(entry.syncDevice) == "string" and entry.syncDevice or nil
        end
    end
    return version, device
end

---@param self LocalClient
---@return string
local function versionPath(self)
    return self:webdavCacheRoot() .. "/books_sync_version"
end

--- 本地记录的书目版本与写入者（没记过为 nil）。
---@param self LocalClient
---@return integer|nil version
---@return string|nil device
local function knownVersion(self)
    local raw = readFile(versionPath(self)) or ""
    local version, device = raw:match("^(%d+)\n?(.*)$")
    return tonumber(version), device ~= "" and device or nil
end

---@param self LocalClient
---@param version integer
---@param device string|nil
local function rememberVersion(self, version, device)
    writeFile(versionPath(self), version .. "\n" .. (device or ""))
end

--- WebDAV 同步的一轮状态；串行步骤用 run.active，并发列目录用 run.list_jobs。
---@class WebdavRun
---@field upload_pending boolean|nil 是否还有待上传的本地书
---@field files string[] 本轮书架成员（相对路径）：books.sync 条目 + 未推的本地新增；刷新时再并入扫描结果
---@field entries table<string, table> books.sync 条目，按 filename
---@field version integer|nil 拉到的书目版本号（条目上没有则 nil）
---@field version_device string|nil 该版本的写入者
---@field remote table<string, boolean>|nil 刷新时列出的远端书文件（失败目录保留原成员）；日常同步为 nil
---@field local_files table<string, table>|nil 扫出的本地书库目录文件（相对路径 → scanFiles 条目；推脏不扫，为 nil）
---@field meta_failed boolean|nil books.sync 存在但读不出：本轮不能回写，否则会覆盖别的设备的书目
---@field reconcile_skipped boolean|nil 书目与远端列表都为空，本轮 pullBooksSync 没有 reconcile
---@field covers table<string, boolean> 远端已有封面的 sidecar 键
---@field report fun(text: string, done: integer|nil, total: integer|nil) 真实步骤上报
---@field active table|nil
---@field list_jobs table<table, boolean>|nil 在飞的子目录请求，完成即移除
---@field list_failed string[]|nil 本轮无法核对的子目录，相对书库根的路径
---@field cancelled boolean
---@field deleted integer|nil 本轮推删成功（墓碑已撕）的本数
---@field push_error string|nil 本地改动没推上去的第一条原因（脏标记保留，本轮其余步骤照跑）

--- 书文件相对路径最多 3 段：根 / 分类 / 系列（与本地 scanFiles、旧版逐层下钻一致），更深忽略。
local BOOK_PATH_MAX_DEPTH = 3
--- 硬刷新逐文件夹检查的并发路数（与 dav 列目录池一致）。
local LIST_CONCURRENCY = 4
local LARGE_LIBRARY_ENTRIES = 1000

---@param rel string
---@return integer
local function pathDepth(rel)
    local n = 1
    for _slash in rel:gmatch("/") do n = n + 1 end
    return n
end

---@param folder_path string
---@param entry WebdavEntry
---@return string
local function entryRel(folder_path, entry)
    local path = entry.path or entry.name
    if folder_path ~= "" then
        local prefix = folder_path .. "/"
        if path:sub(1, #prefix) == prefix then return path:sub(#prefix + 1) end
    end
    return path
end

--- 书架上已有的 WebDAV 书（相对路径），列目录失败时保留，不能误当成远端删除。
---@return table<string, boolean>
local function knownRemoteFiles()
    local BookDB = require("book.books_db")
    local out = {}
    for _idx, stable_id in ipairs(BookDB.libraryStableIdsBySource(SOURCE_ID)) do
        local rel = remoteRelativePath(stable_id)
        if rel then out[rel] = true end
    end
    return out
end

---@param known table<string, boolean>
---@param dir_rel string
---@return string[]
local function knownUnder(known, dir_rel)
    local prefix = dir_rel .. "/"
    local found = {}
    for rel in pairs(known) do
        if rel:sub(1, #prefix) == prefix then found[#found + 1] = rel end
    end
    return found
end

--- 刷新步骤：列远端书文件（跳过 . 前缀项，含 .Moon+）。根目录列不出来就中止整轮：
--- 合并时把“无法确认”当成“不存在”会误删书目条目。单本 / 单文件夹超时或失败只跳过该目录。
--- 每个目录用 Depth:1 核对，不信任目录 mtime，也不依赖服务器是否完整实现 Depth:infinity。
--- 日常同步以 books.sync 为准；硬刷新必须列目录。books.sync 404 是尚未写过书目（常见于首次
--- 或 Calibre 式书库），不是退回全量遍历的额外故障——列完并成功后 pushBooksSync 会写上。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function listBooks(self, run, done)
    local Timeout = require("http.timeout")
    -- 列目录跟用户的「网络超时」走，不写死比设置更短的秒数。
    -- 单文件夹：整包 net(1)，连接 net(CONNECT_RATIO)。
    -- 书库根一次可能列上万条，整包和连接都用 net(10)，
    -- 避免慢服务器的首包被默认连接超时（30×2/3=20 秒）掐掉。
    local folder_timeout = Timeout.net(1)
    local folder_connect = Timeout.net(Timeout.CONNECT_RATIO)
    local tree_timeout = Timeout.net(10)
    local root = self:bookRemoteRoot()
    local known = knownRemoteFiles()
    local list_jobs = {}
    run.list_jobs = list_jobs
    run.list_failed = {}
    local checked = 0

    local function adoptKnown(dir_rel)
        for _idx, rel in ipairs(knownUnder(known, dir_rel)) do
            if pathDepth(rel) <= BOOK_PATH_MAX_DEPTH then run.remote[rel] = true end
        end
    end

    local function collect(folder_path, prefix, entries, depth)
        local dirs = {}
        for _idx, entry in ipairs(entries) do
            if entry.name:sub(1, 1) ~= "." then
                checked = checked + 1
                if checked == LARGE_LIBRARY_ENTRIES then
                    local Settings = require("utils.settings")
                    local cfg = Settings.getSource(SOURCE_ID)
                    if not cfg.webdav_large_library_warned then
                        require("ui.themes.widgets.toast"):new{
                            text = _("WebDAV 中的文件和文件夹较多，逐项检查会较慢。建议自行部署月读服务：\nhttps://github.com/AnkioTomas/book"),
                            timeout = 8,
                        }:show()
                        cfg.webdav_large_library_warned = true
                        Settings.saveSource(SOURCE_ID)
                    end
                end
                local rel = prefix ~= "" and prefix .. "/" .. entryRel(folder_path, entry) or entryRel(folder_path, entry)
                if entry.is_dir then
                    if depth < BOOK_PATH_MAX_DEPTH then
                        dirs[#dirs + 1] = { path = entry.path, rel = rel }
                    end
                elseif isBookFile(entry.name) and pathDepth(rel) <= BOOK_PATH_MAX_DEPTH then
                    run.remote[rel] = true
                end
            end
        end
        return dirs
    end

    local function walkEntries(path, prefix, depth, entries, finish)
        local dirs = collect(path, prefix, entries, depth)
        eachAsync(dirs, function(dir, next_dir, index)
            if run.cancelled then return end
            run.report(T(_("正在列出远端目录 %1"), dir.path), index, #dirs)
            local job, completed
            job = self.dav:listAsync(dir.path, function(child, err)
                completed = true
                if job then list_jobs[job] = nil end
                if run.cancelled then return end
                if not child then
                    -- 单本 / 单文件夹失败不中止整轮：记下、跳过，已列入的书仍保留。
                    require("utils.log").warn("book webdav list folder failed", dir.rel, err)
                    run.list_failed[#run.list_failed + 1] = dir.rel
                    adoptKnown(dir.rel)
                    return next_dir()
                end
                walkEntries(dir.path, dir.rel, depth + 1, child, next_dir)
            end, { timeout = folder_timeout, connect_timeout = folder_connect })
            if job and not completed then list_jobs[job] = true end
        end, finish, LIST_CONCURRENCY)
    end

    local function finishList(err)
        run.list_jobs = nil
        done(err)
    end

    -- 布局声明的目录不存在就建，已存在时 MKCOL 返回 405 视为成功。
    local function beginList()
        run.report(T(_("正在列出远端目录 %1"), root))
        run.active = self.dav:listAsync(root, function(entries, list_err)
            if run.cancelled then return end
            if not entries then return finishList(list_err or "WebDAV list failed") end
            walkEntries(root, "", 1, entries, function() finishList() end)
        end, { depth = "1", timeout = tree_timeout, connect_timeout = tree_timeout })
    end
    local function ensureDirs(dirs, index)
        local dir = dirs[index]
        if not dir then return beginList() end
        run.active = self.dav:ensurePathAsync(dir, function(ok, err)
            if run.cancelled then return end
            if not ok then return done(err) end
            ensureDirs(dirs, index + 1)
        end)
    end
    run.report(_("正在检查远端目录…"))
    ensureDirs(self:layout():dirs(self), 1)
end

--- 同步步骤：扫本地书库目录。扫不全就中止整轮：合并时会把“本地也没有”的条目删掉。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function scanLocal(self, run, done)
    run.local_files = {}
    local root = localRoot(self)
    if not root then return done() end
    run.report(_("正在扫描本地书库…"))
    run.active = Job.run(function()
        -- 同步合并会把“本地没有”的条目删掉：有子目录读不了就整轮中止
        local files, skipped = scanFiles(root)
        if skipped[1] then error("cannot open " .. skipped[1], 0) end
        return files
    end, {
        name = "local.webdav.scan",
        kind = "medium",
        on_done = function(files)
            if run.cancelled then return end
            for _idx, item in ipairs(files) do run.local_files[item.path:sub(#root + 2)] = item end
            done()
        end,
        on_failed = function(err)
            if not run.cancelled then done(err or "local scan failed") end
        end,
    })
end

--- 给这本书打墓碑（已下架且已同步），书架立即消失。
---@param stable_id string
local function tombstone(stable_id)
    local BookDB = require("book.books_db")
    BookDB.markDeleted(SOURCE_ID, stable_id)
    BookDB.markSynced(SOURCE_ID, stable_id)
end

---@param path string
---@return boolean
local function isOpenInReader(path)
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    return ui and ui.document and ui.document.file == path or false
end

--- 设置「上传本地书到 WebDAV」（默认开）；关了本地书不上传、不因远端删书而删本地文件，也不会被当成待上传。
local function uploadEnabled()
    return require("utils.settings").getSource(SOURCE_ID).webdav_upload_local ~= false
end

--- 保留本地文件并转回纯本地身份（关闭上传后远端删书、或本地仍有文件但云端已是墓碑时），
--- 避免文件留在盘上却因 webdav:// 被下架而从书架消失。阅读中暂不迁移身份，只恢复在架状态。
---@param stable_id string
---@param local_path string
---@return boolean
local function keepLocal(stable_id, local_path)
    local BookDB = require("book.books_db")
    if isOpenInReader(local_path) then
        return BookDB.upsertRemote({ source_id = SOURCE_ID, stable_id = stable_id, deleted = 0 })
    end
    if lfs.attributes(coverPath(local_path), "mode") ~= "file" then
        local cover = readFile(coverPath(stable_id))
        if cover then writeFile(coverPath(local_path), cover) end
    end
    if not BookDB.adoptStableId(SOURCE_ID, stable_id, local_path, local_path) then
        require("utils.log").warn("book webdav keep local failed", stable_id, local_path)
        return false
    end
    return BookDB.upsertRemote({ source_id = SOURCE_ID, stable_id = local_path, deleted = 0 })
end

--- 远端书目少了书且本地存在原文件时，弹窗列出缺少的书籍让用户确认是否删除本地文件。
--- 关闭弹窗 / 点外部 / 点保留一律不删（Fail Safe）。
---@param pending { stable_id: string, rel: string, path: string, title: string|nil }[]
---@param on_choice fun(confirmed: boolean)
---@return { cancel: fun() }
local function confirmLocalDeletes(pending, on_choice, on_cancel)
    local settled, dialog = false, nil
    local function settle(confirm)
        if settled then return end
        settled = true
        on_choice(confirm)
    end
    local lines = {
        T(_("以下 %1 本书在 WebDAV 中已不存在，是否同步删除本地文件？"), #pending),
        "",
    }
    for i, item in ipairs(pending) do
        local label = item.title and item.title ~= "" and item.title ~= stem(item.rel)
            and string.format("%d. %s (%s)", i, item.title, item.rel)
            or string.format("%d. %s", i, item.rel)
        lines[#lines + 1] = label
    end
    dialog = require("ui.themes.widgets.text_viewer"):new{
        title = _("确认删除本地书籍"),
        text = table.concat(lines, "\n"),
        fullscreen = false,
        buttons = {
            {
                text = _("保留本地书"),
                callback = function()
                    dialog:close()
                    settle(false)
                end,
            },
            {
                text = _("确认删除"),
                variant = "primary",
                callback = function()
                    dialog:close()
                    settle(true)
                end,
            },
        },
        on_close = function()
            settle(false)
        end,
    }
    dialog:show()
    return {
        cancel = function()
            if settled then return end
            settled = true
            if dialog and dialog.close then dialog:close() end
            if on_cancel then on_cancel() end
        end,
    }
end

--- 本轮书架成员：books.sync 条目 + 还没推上去的本地新增（脏行）。
--- 刷新时再按扫描结果合并：条目的文件远端、本地都没有就剔除；远端有文件却不在书目里的补进来。
---@param run WebdavRun
---@return string[]
local function memberFiles(run)
    local function alive(rel)
        return not run.remote or run.remote[rel] or run.local_files[rel] ~= nil
    end
    local out, seen = {}, {}
    local function add(rel)
        if not seen[rel] then seen[rel] = true; out[#out + 1] = rel end
    end
    for rel in pairs(run.entries) do
        if alive(rel) then add(rel) end
    end
    for _idx, row in ipairs(require("book.books_db").unsynced(SOURCE_ID)) do
        local rel = remoteRelativePath(row.stable_id)
        -- 脏墓碑（删了还没推）也算：pushBooksSync 要靠它剔条目、清脏。
        if rel and (row.deleted == 1 or alive(rel)) then add(rel) end
    end
    for rel in pairs(run.remote or {}) do add(rel) end
    table.sort(out)
    return out
end

--- 拉 books.sync，按书目 reconcile 书架（云端的书只靠 books.sync 存活）。
--- 远端元数据覆盖本地已同步行；本地脏行（用户编辑、删除）由 upsertRemote 保留，等 pushBooksSync 推上去。
--- 书目里没了的书（别的设备删了）：本地书库目录里已下载的那份跟着删——但只在书目比本地记录新、
--- 或同版本同写入者（同一谱系，含静读天下原样保留字段的重写）时。版本更低（旧书目覆盖）或同版本不同写入者
--- （两台设备从同一版本各写一份）说明这份书目没看到我们最后见过的内容，它缺的书不一定是被删的：
--- 只下架（可恢复），文件留着，下次刷新本地还有就补回书目。没有版本号的书目照旧删。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function pullBooksSync(self, run, done)
    local fetched_called = false
    local function fetched(raw, err, missing)
        fetched_called = true
        if run.cancelled then return end
        -- 连不上、认证 / 权限错误：后面每一步都会同样失败，中止整轮把原因报给用户。
        if not raw and not missing then return done(err) end
        local decoded = raw and decodeBooksSync(raw)
        if type(decoded) == "table" then
            run.version, run.version_device = listVersion(decoded)
            for _idx, entry in ipairs(decoded) do
                if type(entry) == "table" and type(entry.filename) == "string" then
                    if safeRel(entry.filename) then
                        run.entries[entry.filename] = entry
                    else
                        require("utils.log").warn("book webdav books.sync unsafe filename", entry.filename)
                    end
                end
            end
        elseif raw then
            -- 书目读不出来就不知道谁还活着：不 reconcile、不回写，只跑其余步骤。
            require("utils.log").warn("book webdav books.sync unreadable", "decode failed")
            run.meta_failed = true
            run.files = {}
            return done()
        end

        -- 失败目录中的书目条目即使尚未拉到本地，也不能因为这次没列出来就删除。
        for _idx, dir_rel in ipairs(run.list_failed or {}) do
            local prefix = dir_rel .. "/"
            for rel in pairs(run.entries) do
                if rel:sub(1, #prefix) == prefix then run.remote[rel] = true end
            end
        end
        local BookDB = require("book.books_db")
        run.files = memberFiles(run)
        -- 书目与远端列表都为空而本地书架非空：首次同步，或目录填错 / 服务端异常。本轮不下架任何书，
        -- 但照常上传本地书、写书目（meta_failed 只表示书目读不出、不能回写）。
        -- 只看远端：run.files 还含本地脏行，靠它判断会让一条未推的编辑把整个书架下架。
        local live = {}
        -- 本地入库的绝对路径身份不是云端的书，不算“本地书架非空”
        for _idx, stable_id in ipairs(BookDB.libraryStableIdsBySource(SOURCE_ID)) do
            if remoteRelativePath(stable_id) then live[#live + 1] = stable_id end
        end
        if next(run.entries) == nil and next(run.remote or {}) == nil and #live > 0 then
            require("utils.log").warn("book webdav remote library empty; skip reconcile")
            run.reconcile_skipped = true
            return done()
        end
        local before = BookDB.getMany(SOURCE_ID, live)
        local ids = {}
        for i, rel in ipairs(run.files) do ids[i] = remoteStableId(rel) end
        local known = BookDB.getMany(SOURCE_ID, ids)
        local rows = {}
        for i, rel in ipairs(run.files) do
            local entry = run.entries[rel]
            local row = entry and entryRow(entry, rel) or { source_id = SOURCE_ID, stable_id = ids[i] }
            -- 裸文件（书目里没有）用文件名兜底，但不能拿文件名覆盖已解析出的书名。
            if not row.title and not (known[ids[i]] and known[ids[i]].title) then
                row.title = stem(rel)
            end
            rows[i] = row
        end
        run.report(T(_("正在写入书架（%1 本）"), #rows))
        -- 书目只管 webdav:// 身份；按绝对路径登记的本地书（没上传的）不在书目里，不能被它下架。
        if not BookDB.reconcile(SOURCE_ID, rows, { prefix = remoteStableId("") }) then
            return done("failed to save WebDAV book metadata")
        end
        local known, known_device = knownVersion(self)
        local trusted = not run.version or not known or run.version > known
            or (run.version == known and run.version_device == known_device)
        if not trusted then
            require("utils.log").warn("book webdav books.sync stale version; keep local files",
                run.version, run.version_device, known, known_device)
        elseif run.version and run.version ~= known then
            rememberVersion(self, run.version, run.version_device)
        end
        local root, member = localRoot(self), {}
        for _idx, rel in ipairs(run.files) do member[rel] = true end
        local can_delete = uploadEnabled()
        local pending_deletes = {}
        for stable_id, row in pairs(before) do
            local rel = remoteRelativePath(stable_id)
            if rel and not member[rel] and row.sync_status == 1 then
                -- 遇到 webdav:// 先检查本地是否真的存在该文件，不存在则无需弹窗也不必删盘。
                local local_path = root and (root .. "/" .. rel) or nil
                local has_local = local_path ~= nil and lfs.attributes(local_path, "mode") == "file"
                if has_local then
                    if not can_delete then
                        keepLocal(stable_id, local_path)
                    elseif trusted then
                        pending_deletes[#pending_deletes + 1] = {
                            stable_id = stable_id,
                            rel = rel,
                            path = local_path,
                            title = row.title,
                        }
                    end
                elseif trusted and row.path and row.path ~= "" then
                    tombstone(stable_id)
                end
            end
        end
        if #pending_deletes == 0 then return done() end
        table.sort(pending_deletes, function(a, b) return a.rel < b.rel end)
        local function restorePending()
            for _idx, item in ipairs(pending_deletes) do
                BookDB.upsertRemote({ source_id = SOURCE_ID, stable_id = item.stable_id, deleted = 0 })
            end
        end
        run.active = confirmLocalDeletes(pending_deletes, function(confirmed)
            if run.cancelled then
                -- 弹窗期间同步被取消：用户没确认过删除，Fail Safe 恢复在架，别把书留在已删状态。
                restorePending()
                return
            end
            if confirmed then
                for _idx, item in ipairs(pending_deletes) do
                    require("utils.log").warn("book webdav remote delete confirmed; remove local file",
                        item.path, item.stable_id)
                    os.remove(item.path)
                    tombstone(item.stable_id)
                end
            else
                require("utils.log").info("book webdav remote delete cancelled; keep local files", #pending_deletes)
                restorePending()
            end
            done()
        end, restorePending)
    end
    -- 没有书目文件时，书架就是列出来的书。没列过目录不能把空书目当成「远端没有书」。
    local layout = self:layout()
    run.report(_("正在下载书目…"))
    if not layout.catalog then
        if not run.remote then return done() end
        for rel in pairs(run.remote) do
            if safeRel(rel) then run.entries[rel] = { filename = rel } end
        end
        return fetched(nil, nil, true)
    end
    local job = fetchText(self, layout:catalog(self), self:webdavCacheRoot() .. "/.books.sync", fetched)
    if not fetched_called then run.active = job end
end

--- 同步步骤：拉进度。文件名和目录由布局给出，mtime 比本地新才下；本地脏行由 upsertRemote 保留。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function pullProgress(self, run, done)
    local ProgressDB = require("book.progress_db")
    local layout = self:layout()
    run.report(_("正在检查阅读进度…"))
    local by_key = {}
    for _idx, rel in ipairs(run.files) do by_key[layout:progress_file(self, rel)] = rel end
    run.active = self.dav:listAsync(layout:progress_dir(self), function(entries, err)
        if run.cancelled then return end
        if not entries then
            require("utils.log").warn("book webdav progress list failed", err)
            return done()
        end
        local pending = {}
        for _idx, entry in ipairs(entries) do
            local rel = by_key[entry.name]
            local pos = rel and ProgressDB.get(SOURCE_ID, remoteStableId(rel))
            if rel and entry.mtime and (not pos or pos.sync_status ~= 0
                and entry.mtime > (tonumber(pos.updated_at) or 0)) then
                pending[#pending + 1] = { rel = rel, mtime = entry.mtime }
            end
        end
        eachAsync(pending, function(item, next_item, i)
            run.report(T(_("正在下载进度 %1"), item.rel), i, #pending)
            run.active = self:getProgressAsync(remoteStableId(item.rel), function(pos, err)
                if run.cancelled then return end
                if pos then
                    pos.updated_at = item.mtime
                    ProgressDB.upsertRemote(SOURCE_ID, remoteStableId(item.rel), pos)
                elseif err then
                    require("utils.log").warn("book webdav progress failed", item.rel, err)
                end
                next_item()
            end)
        end, done)
    end)
end

--- 同步步骤：列远端封面，本地缺的下载下来。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function pullCovers(self, run, done)
    if not self:layout().covers then return done() end
    run.report(_("正在检查封面…"))
    run.active = self.dav:listAsync(moonPath(self, "Cover"), function(entries, err)
        if run.cancelled then return end
        if not entries then
            require("utils.log").warn("book webdav cover list failed", err)
            -- 远端封面状态未知：当作全都有，避免步骤 7 重复上传。
            for _idx, rel in ipairs(run.files) do run.covers[sidecarKey(rel)] = true end
            return done()
        end
        for _idx, entry in ipairs(entries) do
            local key = entry.name:match("^(.+)_2%.png$")
            if key then run.covers[key] = true end
        end
        local pending = {}
        for _idx, rel in ipairs(run.files) do
            if run.covers[sidecarKey(rel)]
                and lfs.attributes(coverPath(remoteStableId(rel)), "mode") ~= "file" then
                pending[#pending + 1] = rel
            end
        end
        eachAsync(pending, function(rel, next_item, i)
            run.report(T(_("正在下载封面 %1"), rel), i, #pending)
            local target = coverPath(remoteStableId(rel))
            ensureParent(target)
            run.active = self.dav:getAsync(coverRemotePath(self, rel), target .. ".part",
                { timeout = require("http.timeout").net(1) }, function(ok)
                if run.cancelled then return end
                if ok then
                    -- 同盘 rename 直接原子覆盖，不先删旧封面：改名失败时旧封面还在。
                    local renamed, rerr = os.rename(target .. ".part", target)
                    if not renamed then
                        os.remove(target .. ".part")
                        require("utils.log").warn("book webdav cover persist failed", target, rerr)
                    end
                else
                    os.remove(target .. ".part")
                end
                next_item()
            end)
        end, done)
    end)
end

--- 同步步骤：已下载到本地、却还没封面或书名还只是文件名的书，解析一次元数据和封面（子进程）。
--- （阅读时会话会先从已打开的文档补封面，所以不能只拿“缺封面”当没解析过。）
--- 解析结果只补空字段，已有值（远端书目或用户编辑）优先；每本书每个会话只试一次，
--- 本身没有封面的书不会每轮都重新打开。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function enrichCached(self, run, done)
    self._enriched = self._enriched or {}
    local ids = {}
    for i, rel in ipairs(run.files) do ids[i] = remoteStableId(rel) end
    local rows = require("book.books_db").getMany(SOURCE_ID, ids)
    local pending = {}
    for i, rel in ipairs(run.files) do
        local stable_id, row = ids[i], rows[ids[i]]
        local path = self:webdavBookRoot() .. "/" .. rel
        local bare = not (row and row.title) or row.title == stem(rel)
        if not self._enriched[stable_id] and lfs.attributes(path, "mode") == "file"
            and (bare or lfs.attributes(coverPath(stable_id), "mode") ~= "file") then
            self._enriched[stable_id] = true
            pending[#pending + 1] = { rel = rel, stable_id = stable_id, path = path }
        end
    end
    if #pending == 0 then return done() end
    run.report(T(_("正在解析 %1 本书的信息"), #pending))
    run.active = Job.run(function()
        local out = {}
        for i, item in ipairs(pending) do out[i] = parseBookProps(item.path, item.stable_id) or {} end
        return out
    end, {
        name = "local.webdav.enrich",
        kind = "medium",
        on_done = function(props)
            if run.cancelled then return end
            local BookDB = require("book.books_db")
            for i, item in ipairs(pending) do
                local row, p = BookDB.get(SOURCE_ID, item.stable_id), props[i]
                if row then
                    local title = (not row.title or row.title == stem(item.rel)) and p.title or row.title
                    BookDB.upsertLocal({
                        source_id = SOURCE_ID, stable_id = item.stable_id,
                        title = title, authors = row.authors or p.authors, intro = row.intro or p.intro,
                        category = row.category, series = row.series, meta = { language = p.language },
                    })
                end
            end
            done()
        end,
        on_failed = function(err)
            require("utils.log").warn("book webdav enrich failed", err)
            if not run.cancelled then done() end
        end,
    })
end

--- 本地目录里的文件收编为 webdav 身份：之前按绝对路径登记过（扫盘/从文件管理器打开）就整体并过来，
--- 进度、笔记、统计跟着走；否则只登记物理路径。
---@param item table scanFiles 条目
---@param stable_id string
local function adoptLocal(item, stable_id)
    local BookDB = require("book.books_db")
    if not BookDB.get(SOURCE_ID, item.path) then
        return BookDB.touchPath(SOURCE_ID, stable_id, item.path)
    end
    -- 关书仍会写旧身份；所有收编入口都等到阅读结束后再迁移。
    if isOpenInReader(item.path) then return true end
    if lfs.attributes(coverPath(stable_id), "mode") ~= "file" then
        local cover = readFile(coverPath(item.path))
        if cover then writeFile(coverPath(stable_id), cover) end
    end
    local ok = BookDB.adoptStableId(SOURCE_ID, item.path, stable_id, item.path)
    if not ok then require("utils.log").warn("book webdav identity adoption failed", item.path, stable_id) end
    return ok
end

--- 同步步骤：合并本地书库目录。远端已有的收编身份；远端没有的先在本地入库（按绝对路径登记，用户立刻能读），
--- 并标记 run.upload_pending，整轮同步结束后由后台上传（见 backgroundUpload），传成功再并成 WebDAV 书。
--- 入库是纯本地操作：远端书目读不出 / 远端为空被跳过时照常做，只是不收编、不上传（远端信息不可信）。
--- 本地已有行（含用户在 KOReader 删过的）不再重复解析。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function indexLocal(self, run, done)
    local remote = run.remote or run.entries
    local trusted = not (run.meta_failed or (run.reconcile_skipped and not run.remote))
    local BookDB = require("book.books_db")
    local rels = {}
    for rel in pairs(run.local_files) do rels[#rels + 1] = rel end
    table.sort(rels)
    local ids, paths = {}, {}
    for i, rel in ipairs(rels) do
        ids[i] = remoteStableId(rel)
        paths[i] = run.local_files[rel].path
    end
    local rows, local_rows = BookDB.getMany(SOURCE_ID, ids), BookDB.getMany(SOURCE_ID, paths)
    local pending = {}
    for i, rel in ipairs(rels) do
        local item, row, local_row = run.local_files[rel], rows[ids[i]], local_rows[paths[i]]
        if remote[rel] then
            if trusted and not (row and row.deleted == 1 and row.sync_status == 0)
                and (not row or row.path ~= item.path or local_row)
                and not adoptLocal(item, ids[i]) then return done(_("更新书籍身份失败")) end
        elseif not row and not local_row then
            pending[#pending + 1] = item
        elseif local_row and local_row.deleted == 1 and local_row.sync_status == 1 then
            -- 书还在书库目录里却已下架（早先版本的书目对账误下架过纯本地书）：同扫盘，在盘上就重新上架。
            if not BookDB.upsertRemote({ source_id = SOURCE_ID, stable_id = paths[i], deleted = 0 }) then
                return done(_("更新书籍身份失败"))
            end
        elseif not uploadEnabled() and row and row.deleted == 1 and row.sync_status == 1 and not local_row then
            -- 关闭上传后，远端已删但本地盘上仍有文件：转回纯本地身份重新上架，不再被云端墓碑藏起。
            if not keepLocal(ids[i], paths[i]) then
                return done(_("更新书籍身份失败"))
            end
        end
        if trusted and uploadEnabled() and not remote[rel] and not (row and row.deleted == 1 and row.sync_status == 0)
            and os.time() - (self.upload_failed[rel] or 0) > UPLOAD_COOLDOWN then
            run.upload_pending = true
        end
    end
    local first_err
    eachAsync(pending, function(item, next_item, i)
        run.report(T(_("正在入库 %1"), item.name), i, #pending)
        run.active = self:indexOneAsync(item.path, function(ok, err)
            if run.cancelled then return end
            if not ok then
                first_err = first_err or err
                require("utils.log").warn("book webdav local index failed", item.path, err)
            end
            next_item()
        end)
    end, function()
        if first_err then run.push_error = T(_("本地书入库失败：%1"), tostring(first_err)) end
        done()
    end)
end

--- 后台上传步骤（设置关了则跳过）：本地书库里远端没有的书上传到同一相对路径；成功后绝对路径身份并成 WebDAV 身份，进书目。
--- 书在入库（indexLocal）时已可阅读，这里只负责上云，不阻塞用户。
--- 刷新时「远端已有」以列出的远端文件为准（书目有条目、文件却丢了也补传）；日常同步不列目录，以书目为准。
--- 用户在 KOReader 删过、删除还没推上去的（脏墓碑）不传。
--- 日常同步遇到远端书库为空而本地书架非空（reconcile 被跳过）不传：此时写出的书目只含本地书，
--- 下一轮会把云端其余的书当成被删；留给会列远端目录的刷新处理。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function uploadLocal(self, run, done)
    if run.meta_failed or (run.reconcile_skipped and not run.remote) or not uploadEnabled() then return done() end
    local remote = run.remote or run.entries
    local BookDB = require("book.books_db")
    local rels = {}
    for rel in pairs(run.local_files) do rels[#rels + 1] = rel end
    table.sort(rels)
    local ids, paths = {}, {}
    for i, rel in ipairs(rels) do
        ids[i] = remoteStableId(rel)
        paths[i] = run.local_files[rel].path
    end
    local rows, local_rows = BookDB.getMany(SOURCE_ID, ids), BookDB.getMany(SOURCE_ID, paths)
    local pending = {}
    for i, rel in ipairs(rels) do
        local item, row = run.local_files[rel], rows[ids[i]]
        if remote[rel] then
            if not (row and row.deleted == 1 and row.sync_status == 0)
                and (not row or row.path ~= item.path or local_rows[item.path])
                and not adoptLocal(item, ids[i]) then return done(_("更新书籍身份失败")) end
        elseif not (row and row.deleted == 1 and row.sync_status == 0)
            and os.time() - (self.upload_failed[rel] or 0) > UPLOAD_COOLDOWN then
            pending[#pending + 1] = rel
        end
    end
    local member = {}
    for _idx, rel in ipairs(run.files) do member[rel] = true end
    local failed, first_err = 0, nil
    local stopped = false
    -- 传输层失败（超时 / 断网）说明后面的书也传不上去，本轮停手，别把 Wi-Fi 拖垮
    local function fail(rel, err, transport)
        failed = failed + 1
        first_err = first_err or err
        self.upload_failed[rel] = os.time()
        if transport then stopped = true end
    end
    eachAsync(pending, function(rel, next_item, i)
        if stopped then return next_item() end
        run.report(T(_("正在上传 %1"), rel), i, #pending)
        local item, stable_id = run.local_files[rel], remoteStableId(rel)
        local parent = rel:match("^(.+)/[^/]+$")
        local remote_root = self:bookRemoteRoot()
        run.active = self.dav:ensurePathAsync(remote_root .. (parent and "/" .. parent or ""),
            function(ok_dir, dir_err)
                if run.cancelled then return end
                if not ok_dir then
                    require("utils.log").warn("book webdav upload mkdir failed", rel, dir_err)
                    fail(rel, dir_err, true)
                    return next_item()
                end
                run.active = self.dav:putFileAsync(remote_root .. "/" .. rel, item.path, function(ok, err, code)
                    if run.cancelled then return end
                    if not ok then
                        require("utils.log").warn("book webdav upload failed", rel, err)
                        fail(rel, err, code == nil)
                        return next_item()
                    end
                    if not adoptLocal(item, stable_id) then
                        fail(rel, _("更新书籍身份失败"), false)
                        return next_item()
                    end
                    local row = BookDB.get(SOURCE_ID, stable_id)
                    BookDB.upsertRemote({
                        source_id = SOURCE_ID, stable_id = stable_id,
                        title = not (row and row.title) and stem(rel) or nil,
                    })
                    -- 文件上去了、书目还没写：标脏，书目写成才由 pushBooksSync 清脏。
                    -- 已同步而书目里没有的行会被下一轮当成别的设备删了，连本地原书一起删掉。
                    -- 没有书目文件时，这个文件本身就是书目，传完把它算进本轮远端。
                    if not self:layout().catalog then
                        run.remote = run.remote or {}
                        run.remote[rel] = true
                    end
                    BookDB.setLibraryMembership(SOURCE_ID, stable_id, true)
                    if not member[rel] then
                        member[rel] = true
                        run.files[#run.files + 1] = rel
                    end
                    next_item()
                end, nil, { background = true })
            end)
    end, function()
        if failed > 0 then
            run.push_error = T(_("%1 本书上传失败：%2"), failed, tostring(first_err))
        end
        done()
    end)
end

--- 同步步骤：远端缺封面、本地有的，补传。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function uploadCovers(self, run, done)
    if not self:layout().covers or not uploadEnabled() then return done() end
    local pending = {}
    for _idx, rel in ipairs(run.files) do
        if not run.covers[sidecarKey(rel)]
            and lfs.attributes(coverPath(remoteStableId(rel)), "mode") == "file" then
            pending[#pending + 1] = rel
        end
    end
    eachAsync(pending, function(rel, next_item, i)
        run.report(T(_("正在上传封面 %1"), rel), i, #pending)
        run.active = self.dav:putFileAsync(coverRemotePath(self, rel), coverPath(remoteStableId(rel)), function(ok, err)
            if run.cancelled then return end
            if not ok then require("utils.log").warn("book webdav cover upload failed", rel, err) end
            next_item()
        end, require("http.timeout").net(1))
    end, done)
end

--- 书目整份写回：所有条目盖上新版本 max(远端, 本地记录) + 1 与本机写入者，zlib 压缩 JSON；写成才记下版本。
--- putText 先建 .Moon+（日常同步不列目录，远端可能还没有它）。
---@param self LocalClient
---@param list table[]
---@param remote_version integer|nil 读到的远端书目版本
---@param cb fun(ok: boolean|nil, err: string|nil)
---@return { cancel: fun() }
local function writeBooksSync(self, list, remote_version, cb)
    local JSON = require("utils.json")
    local version = math.max(remote_version or 0, knownVersion(self) or 0) + 1
    local device = require("utils.device_id").ensure()
    for _idx, entry in ipairs(list) do entry.syncVersion, entry.syncDevice = version, device end
    local data = require("ffi/zlib").zlib_compress(JSON.encode(#list > 0 and list or require("rapidjson").array()))
    if not data then return defer(cb, false, _("无法生成 WebDAV 书目文件")) end
    return putText(self, self:layout():catalog(self), self:webdavCacheRoot() .. "/.books.sync.upload", data,
        function(ok, err)
            if ok then rememberVersion(self, version, device) end
            cb(ok, err)
        end)
end

--- 按本轮书架成员重建 books.sync，只在内容有变化时回写。
--- 条目在远端原条目上改（保留评分/分组等字段）；成员以外的条目、本地删过还没推的（脏墓碑）剔除；
--- 确认上传后清脏。上传失败保留脏标记，下一轮重试。脏墓碑不清脏：远端文件还没删掉，留给 pushDeletes 重试。
--- 远端书库为空而跳过了 reconcile 的日常同步 / 推脏不写：这时写出的书目只含本地脏行，
--- 下一轮会把其余的书当成别的设备删了，连本地下载一起删；留给会列远端目录的刷新。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function pushBooksSync(self, run, done)
    if not self:layout().catalog then
        -- 没有书目文件。只有远端已经有文件的脏行才能清掉；
        -- 还没传上去的书留着脏标记，否则下一轮会把它当成别的设备删了。
        if run.reconcile_skipped or not run.remote then return done() end
        local BookDB = require("book.books_db")
        local ids = {}
        for i, rel in ipairs(run.files) do ids[i] = remoteStableId(rel) end
        local rows = BookDB.getMany(SOURCE_ID, ids)
        for i, rel in ipairs(run.files) do
            local row = rows[ids[i]]
            if row and row.sync_status == 0 and row.deleted ~= 1 and run.remote[rel] then
                BookDB.markSynced(SOURCE_ID, ids[i])
            end
        end
        return done()
    end
    if run.meta_failed or (run.reconcile_skipped and not run.remote) then return done() end
    local BookDB = require("book.books_db")
    local ids = {}
    for i, rel in ipairs(run.files) do ids[i] = remoteStableId(rel) end
    local rows = BookDB.getMany(SOURCE_ID, ids)
    local list, listed, dirty_ids = {}, {}, {}
    local changed = false
    for i, rel in ipairs(run.files) do
        local row, base = rows[ids[i]], run.entries[rel]
        if row and row.deleted == 1 and row.sync_status == 0 then
            changed = changed or base ~= nil
        elseif row then
            if row.sync_status == 0 then dirty_ids[#dirty_ids + 1] = ids[i] end
            local entry = rowEntry(self, row, rel, base)
            changed = changed or not base or not sameEntry(entry, base)
            listed[rel] = true
            list[#list + 1] = entry
        elseif base then
            listed[rel] = true
            list[#list + 1] = base
        end
    end
    for rel in pairs(run.entries) do
        if not listed[rel] then changed = true end
    end
    local function confirm()
        for _idx, stable_id in ipairs(dirty_ids) do BookDB.markSynced(SOURCE_ID, stable_id) end
        done()
    end
    if not changed then return confirm() end
    run.report(T(_("正在更新书目（%1 本）"), #list))
    run.active = writeBooksSync(self, list, run.version, function(ok, err)
        if run.cancelled then return end
        if not ok then
            require("utils.log").warn("book webdav books.sync upload failed", err)
            run.push_error = run.push_error or err
            return done()
        end
        confirm()
    end)
end

--- 删远端书文件，再顺手删它的封面、进度和笔记边车。
--- 边车删不掉（多半是本来就没有，404）不影响结果：书文件没了，边车就再也不会被引用。
--- 书文件已经不在（404）照样算删成功。
---@param self LocalClient
---@param rel string
---@param cb fun(ok: boolean, err: string|nil)
---@return { cancel: fun() }
local function deleteRemoteBook(self, rel, cb)
    local cancelled, active = false, nil
    active = self.dav:deleteAsync(self:bookRemoteRoot() .. "/" .. rel, function(ok, err, code)
        if cancelled then return end
        if not ok and code ~= 404 then return cb(false, err) end
        local sidecars = self:layout():sidecars(self, rel)
        eachAsync(sidecars, function(path, next_item)
            active = self.dav:deleteAsync(path, function()
                if not cancelled then next_item() end
            end)
        end, function() cb(true) end)
    end)
    return { cancel = function()
        cancelled = true
        if active and active.cancel then active:cancel() end
    end }
end

--- 读改写 books.sync 里 filename=rel 的条目：edit(原条目|nil) 返回新条目（原位替换，原来没有则追加），
--- 返回 nil 即删除；原来没有且 edit 也不给时不回写。书目不存在（404）按空书目处理。
--- cb(false, err) 表示书目没写成（读不出 / 写失败）。
---@param self LocalClient
---@param rel string
---@param edit fun(entry: table|nil): table|nil
---@param cb fun(listed: boolean, err: string|nil)
---@return { cancel: fun() }
local function editBooksSync(self, rel, edit, cb)
    local cancelled, active = false, nil
    active = fetchText(self, self:layout():catalog(self), self:webdavCacheRoot() .. "/.books.sync.edit",
        function(raw, get_err, missing)
        if cancelled then return end
        if not raw and not missing then return cb(false, get_err) end
        local decoded = {}
        if raw then decoded = decodeBooksSync(raw) end
        if type(decoded) ~= "table" then return cb(false, _("WebDAV 书目文件损坏，无法更新")) end
        local list, old, at = {}, nil, nil
        for _idx, entry in ipairs(decoded) do
            if type(entry) == "table" and entry.filename == rel then
                old, at = old or entry, at or #list + 1
            else
                list[#list + 1] = entry
            end
        end
        local entry = edit(old)
        if not old and not entry then return cb(true) end
        if entry then table.insert(list, at or #list + 1, entry) end
        active = writeBooksSync(self, list, listVersion(decoded), function(written, write_err)
            if not cancelled then cb(written, write_err) end
        end)
    end)
    return { cancel = function()
        cancelled = true
        if active and active.cancel then active:cancel() end
    end }
end

--- 推本地删除：逐本删远端书文件与边车、把条目剔出 books.sync，两样都成了才撕墓碑。
--- 云端的书只靠 books.sync 存活，远端文件已经不在也照样删书目条目。失败的留脏墓碑等下一轮。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function pushDeletes(self, run, done)
    local BookDB = require("book.books_db")
    local pending = {}
    for _idx, stable_id in ipairs(BookDB.pendingDeleteIds(SOURCE_ID)) do
        if remoteRelativePath(stable_id) then pending[#pending + 1] = stable_id end
    end
    run.deleted = run.deleted or 0
    eachAsync(pending, function(stable_id, next_item, i)
        local rel = remoteRelativePath(stable_id)
        run.report(_("正在同步删除的书"), i, #pending)
        run.active = deleteRemoteBook(self, rel, function(ok, err)
            if run.cancelled then return end
            if not ok then
                require("utils.log").warn("book webdav delete failed", rel, err)
                run.push_error = run.push_error or err
                return next_item()
            end
            if not self:layout().catalog then
                if BookDB.remove(SOURCE_ID, stable_id) then run.deleted = run.deleted + 1 end
                return next_item()
            end
            run.active = editBooksSync(self, rel, function() return nil end, function(listed, edit_err)
                if run.cancelled then return end
                if not listed then run.push_error = run.push_error or edit_err end
                if listed and BookDB.remove(SOURCE_ID, stable_id) then run.deleted = run.deleted + 1 end
                next_item()
            end)
        end)
    end, done)
end

--- 刷新收尾：远端原本为空而跳过了 reconcile 时，按刚写出的书目再 reconcile 一次（服务端被清空后一轮收敛）。
---@param self LocalClient
---@param run WebdavRun
---@param done fun(err: string|nil)
local function reconcileSkipped(self, run, done)
    if not run.reconcile_skipped then return done() end
    run.reconcile_skipped = nil
    pullBooksSync(self, run, done)
end

--- 一轮要跑哪些步，只看布局上的两个事实：书架是不是目录、有没有封面。
--- 有书目文件的推脏要先读再写；没有书目文件的推脏只删文件。
---@param layout table
---@param opts { refresh?: boolean, dirty_only?: boolean }
---@return function[] steps
---@return boolean list 这一轮会列书目录（run.remote 必须是表）
local function roundSteps(layout, opts)
    local dirty = opts.dirty_only
    local list = not dirty and (opts.refresh or layout.shelf_is_dir)
    local steps = { pushDeletes }
    if dirty then
        -- 有书目文件才先读再写；没有书目文件的推脏只删远端文件。
        if layout.catalog then steps[#steps + 1] = pullBooksSync end
        steps[#steps + 1] = pushBooksSync
        return steps, false
    end
    if list then steps[#steps + 1] = listBooks end
    -- 列过目录就先扫本地再对书目。没列目录先按书目删掉别的设备删了的书，
    -- 再扫，否则那份本地文件会被当成新书传回去。
    if list then
        steps[#steps + 1] = scanLocal
        steps[#steps + 1] = pullBooksSync
    else
        steps[#steps + 1] = pullBooksSync
        steps[#steps + 1] = scanLocal
    end
    steps[#steps + 1] = pullProgress
    if layout.covers then steps[#steps + 1] = pullCovers end
    steps[#steps + 1] = indexLocal
    steps[#steps + 1] = enrichCached
    if layout.covers then steps[#steps + 1] = uploadCovers end
    steps[#steps + 1] = pushBooksSync
    if list and layout.catalog then steps[#steps + 1] = reconcileSkipped end
    return steps, list
end

--- 后台上传：重读书目再上传，不复用前台那一轮的快照（排队期间 books.sync 可能已被别的写入改过）。
local UPLOAD_STEPS = { scanLocal, pullBooksSync, uploadLocal, uploadCovers, pushBooksSync, reconcileSkipped }

--- books.sync 是整份读改写：两轮交错时后写的那份会盖掉先写的改动（删掉的书复活、新传的书丢条目）。
--- 锁跟着远端书目文件走、不跟源实例走：换源 / 重载配置后旧实例的同步可能还在飞。
---@type table<string, function[]> 书目 URL → 排队的启动函数，[1] 是正在跑的
local queues = {}

--- 同一书目文件上的读改写排队串行：轮到时调 start(release)，做完（含失败）必须调 release()。
--- 取消时没轮到的直接出队；已开始的先取消在飞操作再放行下一个。
---@param self LocalClient
---@param start fun(release: fun()): table|nil 返回可取消句柄
---@return { cancel: fun() }
local function serial(self, start)
    local layout = self:layout()
    local catalog = layout.catalog and layout:catalog(self) or layout:book_root(self)
    local key = self:connection().webdav_url .. "\0" .. catalog
    local queue = queues[key] or {}
    queues[key] = queue
    local handle, released, begin = nil, false, nil
    local function release()
        if released then return end
        released = true
        local at
        for i = 1, #queue do if queue[i] == begin then at = i; break end end
        table.remove(queue, at)
        if #queue == 0 then
            if queues[key] == queue then queues[key] = nil end
        elseif at == 1 then
            queue[1]()
        end
    end
    begin = function() handle = start(release) end
    queue[#queue + 1] = begin
    if #queue == 1 then begin() end
    return { cancel = function()
        if handle and handle.cancel then handle:cancel() end
        release()
    end }
end

--- 前台同步结束后把本地新书传上云：与前台同经 serial 排队，同一时间只跑一个；用户不用等。
--- 失败的书进冷却期，传输层失败本轮停手，下一次同步再试。
---@param self LocalClient
---@param remote table|nil 前台刷新列出的远端文件，传上来避免把远端已有的书重传
---@param report fun(text: string|nil, done: integer|nil, total: integer|nil) 进度
---@param done fun(err: string|nil) 整轮结束（含失败）
---@return { cancel: fun() }|nil
local function backgroundUpload(self, remote, report, done)
    if self._uploading then done(); return end
    self._uploading = true
    return serial(self, function(release)
        local run = { files = {}, entries = {}, covers = {}, cancelled = false, remote = remote, report = report }
        local index = 0
        local function finish(err)
            self._uploading = false
            release()
            err = err or run.push_error
            if err then require("utils.log").warn("book webdav background upload", err) end
            done(err)
        end
        local function nextStep(step_err)
            if run.cancelled then return end
            if step_err then return finish(step_err) end
            index = index + 1
            local step = UPLOAD_STEPS[index]
            if not step then return finish() end
            step(self, run, nextStep)
        end
        nextStep()
        return { cancel = function()
            run.cancelled = true
            self._uploading = false
            if run.active and run.active.cancel then run.active:cancel() end
        end }
    end)
end

--- WebDAV 书库同步。目录、书目、进度在 source.local.layout。
--- 笔记和统计仍在 .Moon+/，布局不认它们。正文不下载，打开时按需拉。
--- 与单本上行同经 serial 排队：桌面同步、推脏、编辑上行不会交错读改写书目。
---@param cb fun(ok: boolean, err: string|nil, push_error: string|nil) push_error=整轮跑完但有本地改动没推上去
---@param opts { refresh?: boolean, dirty_only?: boolean, on_progress?: fun(text: string, done: integer|nil, total: integer|nil), on_background?: fun(start: fun(report: function, done: fun(err: string|nil)): { cancel: fun() }|nil) }|nil on_background=有本地新书要上传时把后台上传交给调用方排队并展示进度；refresh=用户点刷新：另列远端文件合并；dirty_only=只推本地改动
---@return { cancel: fun() }|nil
---@param self LocalClient
function Webdav.scanWebdavAsync(self, cb, opts)
    local ok, err = self:validatePath()
    if not ok then
        return defer(cb, false, err)
    end
    opts = opts or {}
    local steps, list = roundSteps(self:layout(), opts)
    return serial(self, function(release)
        ---@type WebdavRun
        local run = { files = {}, entries = {}, covers = {}, cancelled = false,
            remote = list and {} or nil,
            report = opts.on_progress or function() end }
        local index = 0
        local function nextStep(step_err)
            if run.cancelled then return end
            if step_err then release(); return cb(false, step_err) end
            index = index + 1
            local step = steps[index]
            if not step then
                release()
                cb(true, nil, run.push_error)
                if run.upload_pending and not run.cancelled then
                    local function start(report, done) return backgroundUpload(self, run.remote, report, done) end
                    if opts.on_background then
                        opts.on_background(start)
                    else
                        start(function() end, function() end)
                    end
                end
                return
            end
            step(self, run, nextStep)
        end
        nextStep()
        return { cancel = function()
            run.cancelled = true
            if run.active and run.active.cancel then run.active:cancel() end
            for job in pairs(run.list_jobs or {}) do job:cancel() end
        end }
    end)
end

---@param stable_id string
---@param cb fun(path: string|nil, err: string|nil)
---@return { cancel: fun() }|nil
---@param self LocalClient
function Webdav.openWebdavAsync(self, stable_id, cb)
    local rel = remoteRelativePath(stable_id)
    if not rel then return defer(cb, nil, _("无效的 WebDAV 书籍路径")) end
    local target = self:webdavBookRoot() .. "/" .. rel
    if lfs.attributes(target, "mode") == "file" then return defer(cb, target) end
    if not self:isWebdav() then return defer(cb, nil, _("未配置 WebDAV，无法下载云端书籍")) end
    ensureParent(target)
    local part = target .. ".part"
    local cancelled = false
    local job = self.dav:getAsync(self:bookRemoteRoot() .. "/" .. rel, part, { background = true }, function(ok, get_err)
        if cancelled then return end
        if not ok then
            os.remove(part)
            cb(nil, get_err or _("WebDAV 下载失败"))
            return
        end
        os.remove(target)
        if not os.rename(part, target) then
            cb(nil, _("无法保存 WebDAV 书籍"))
            return
        end
        cb(target)
    end)
    return { cancel = function()
        cancelled = true
        if job and job.cancel then job:cancel() end
        -- 不删 .part：子进程可能在 cancel 之后才落完改名，先删会留孤儿；
        -- 残留的 .part 无害，下次下载同一本书时覆盖。
    end }
end

--- 单本书元数据立即上行（编辑 / 刮削后）：cover=true 时先把本地封面传上去，本地没封面就删远端封面
--- （否则下一轮 pullCovers 会把旧封面拉回来）；再把这本书的条目写进 books.sync，写成才清脏。
--- 非 webdav:// 身份没有远端，直接成功。书目没写成保留脏标记，下一轮 pushBooksSync 重试。
---@param stable_id string
---@param cover boolean 封面是否换过
---@param cb fun(ok: boolean, err: string|nil)
---@return { cancel: fun() }|nil
---@param self LocalClient
function Webdav.pushBookAsync(self, stable_id, cover, cb)
    local rel = remoteRelativePath(stable_id)
    if not rel then return defer(cb, true) end
    local BookDB = require("book.books_db")
    local layout = self:layout()
    local function mark()
        -- 墓碑留给删除。没有书目文件时书名写在进度文件名里，下次推进度带上。
        local row = BookDB.get(SOURCE_ID, stable_id)
        if row and row.deleted ~= 1 then BookDB.markSynced(SOURCE_ID, stable_id) end
    end
    if not layout.catalog and not (cover and layout.covers) then
        mark()
        return defer(cb, true)
    end
    -- upsertLocal 不标脏已有行；不标的话推送失败后下一轮 reconcile 会用远端书目把改动盖回去。
    if layout.catalog then BookDB.setLibraryMembership(SOURCE_ID, stable_id, true) end
    return serial(self, function(release)
        local cancelled, active = false, nil
        local function pushEntry()
            if not layout.catalog then
                mark()
                release()
                return cb(true)
            end
            active = editBooksSync(self, rel, function(base)
                local row = BookDB.get(SOURCE_ID, stable_id)
                return row and rowEntry(self, row, rel, base) or base
            end, function(listed, edit_err)
                if cancelled then return end
                if listed then BookDB.markSynced(SOURCE_ID, stable_id) end
                release()
                cb(listed, edit_err)
            end)
        end
        if not cover or not layout.covers then
            pushEntry()
        else
            local remote, path = coverRemotePath(self, rel), coverPath(stable_id)
            local function afterCover(ok, err)
                if cancelled then return end
                if not ok then require("utils.log").warn("book webdav cover push failed", rel, err) end
                pushEntry()
            end
            if lfs.attributes(path, "mode") ~= "file" then
                active = self.dav:deleteAsync(remote, function(ok, err, code)
                    afterCover(ok or code == 404, err)
                end)
            else
                active = self.dav:ensurePathAsync(moonPath(self, "Cover"), function(ok_dir, dir_err)
                    if cancelled then return end
                    if not ok_dir then return afterCover(false, dir_err) end
                    active = self.dav:putFileAsync(remote, path, afterCover, require("http.timeout").net(1))
                end)
            end
        end
        return { cancel = function()
            cancelled = true
            if active and active.cancel then active:cancel() end
        end }
    end)
end

--- 书城导入：传到书库根目录（远端或书库已有同名就加 " (n)"），登记进书架并写书目条目。
--- 书目没写成保留脏行，下一轮 pushBooksSync 补上；正文不留本地，打开时按需下载。
---@param temp_path string
---@param filename string
---@param cb fun(ok: boolean|nil, err: string|nil, stable_id: string|nil)
---@return { cancel: fun() }|nil
---@param self LocalClient
function Webdav.importWebdavAsync(self, temp_path, filename, cb)
    filename = filename:gsub("[/\\]", "_")
    if filename == "" then return defer(cb, nil, _("无效文件名")) end
    local BookDB = require("book.books_db")
    local cancelled, active = false, nil
    local root = self:bookRemoteRoot()
    active = self.dav:listAsync(root, function(entries, list_err)
        if cancelled then return end
        -- 根目录还不存在（首次使用）按空目录处理，上传前会建。
        local remote = {}
        for _idx, entry in ipairs(entries or {}) do remote[entry.name] = true end
        local stem_name, ext = filename:match("^(.*)(%.[^.]*)$")
        stem_name, ext = stem_name or filename, ext or ""
        local name, n = filename, 2
        while remote[name] or BookDB.get(SOURCE_ID, remoteStableId(name))
            or lfs.attributes(self:webdavBookRoot() .. "/" .. name) do
            name = string.format("%s (%d)%s", stem_name, n, ext)
            n = n + 1
        end
        if not entries then require("utils.log").dbg("book webdav import list failed", list_err) end
        active = self.dav:ensurePathAsync(root, function(ok_dir, dir_err)
            if cancelled then return end
            if not ok_dir then return cb(nil, dir_err) end
            active = self.dav:putFileAsync(root .. "/" .. name, temp_path, function(ok, put_err)
                if cancelled then return end
                if not ok then return cb(nil, put_err) end
                local stable_id = remoteStableId(name)
                BookDB.upsertRemote({ source_id = SOURCE_ID, stable_id = stable_id, deleted = 0, title = stem(name) })
                active = Webdav.pushBookAsync(self, stable_id, false, function(listed, err)
                    if not listed then require("utils.log").warn("book webdav import entry failed", name, err) end
                    if not cancelled then cb(true, nil, stable_id) end
                end)
            end, nil, { background = true })
        end)
    end)
    return { cancel = function()
        cancelled = true
        if active and active.cancel then active:cancel() end
    end }
end

return Webdav
