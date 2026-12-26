--[[--
本地阅读进度（一书一条），阅读进度真源。sync_status=0 表示待上传，1 表示已同步。
表名带 pending_，但行同时表示已同步状态。

不变量：
  - upsertRemote 的 keep_dirty 必须在落库前判定，本地脏行整行跳过；冲突交给开书时用户选择，禁止静默抹平。
  - markSynced 靠 updated_at 乐观锁，推送期间又更新过的行不会被误标已同步。
  - synced 是最近一次与云端一致的位置（推送成功 / 远端落库时写入，本地保存不动）：
    开书拉到的云端位置和它一致，说明云端没被别的设备改过，不算冲突。
  - decision_pending=1 表示用户尚未选择冲突进度；本地保存保留它，关书/重启后仍不得自动上推。
  - account_pending=1 是换账号后的待迁移进度；完整书架确认缺席后只保留本地，不反复推给无权访问的账号。
  - 进度写到 100% 调 BookDB.markReadAutomatically（books 自动标已读）；建表时对已读完的行回填一次。
books_db 调用：markFinished（手动已读补 100% 待上传进度）、moveIdentity（迁身份）。

@module koplugin.book.book.progress_db
--]]

--- 对应表 pending_progress：待上传进度（一书一条）
---@class PendingProgress : ProgressPosition
---@field source_id string PRIMARY KEY 与 stable_id 复合主键
---@field stable_id string PRIMARY KEY 与 source_id 复合主键
---@field fraction number 全书比例
---@field chapter_idx integer|nil 章节序号；部分源没有
---@field chapter_title string|nil 当前章节标题
---@field chapter_fraction number|nil 章内比例
---@field page integer|nil 当前文档页码（1-based）
---@field total_pages integer|nil 当前文档总页数
---@field locator string|nil XPointer/CFI 等精确定位
---@field extra table|nil 源私有定位字段（JSON 落库），如微信 chapter_uid
---@field updated_at integer 更新时间戳
---@field sync_status integer 0=待同步，1=已同步
---@field synced ProgressPosition|nil 最近一次与云端一致的位置；旧行为 nil
---@field decision_pending integer 1=冲突未决，0=允许同步
---@field account_pending boolean|nil 待迁移到新账号；用户重新阅读 / 选进度或同步确认后清除

local DB = require("utils.db")
local JSON = require("utils.json")
local logger = require("utils.log")
local BookDB = require("book.books_db")

local ProgressDB = {}

DB.schema("pending_progress", function()
    if not DB.exec([[
CREATE TABLE IF NOT EXISTS pending_progress (
  source_id TEXT NOT NULL, stable_id TEXT NOT NULL, fraction REAL NOT NULL,
  chapter_idx INTEGER, chapter_title TEXT, chapter_fraction REAL,
  page INTEGER, total_pages INTEGER, locator TEXT, extra TEXT,
  updated_at INTEGER NOT NULL, sync_status INTEGER NOT NULL DEFAULT 0, synced TEXT,
  decision_pending INTEGER NOT NULL DEFAULT 0,
  account_pending INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (source_id, stable_id)
);
CREATE INDEX IF NOT EXISTS idx_pending_progress_recent
  ON pending_progress(source_id, updated_at DESC);
]]) then return false end
    local columns, ncols = DB.query("PRAGMA table_info(pending_progress);")
    local has_synced, has_decision_pending, has_account_pending = false, false, false
    for i = 1, ncols do
        if columns[2][i] == "synced" then has_synced = true end
        if columns[2][i] == "decision_pending" then has_decision_pending = true end
        if columns[2][i] == "account_pending" then has_account_pending = true end
    end
    if not has_synced and not DB.exec("ALTER TABLE pending_progress ADD COLUMN synced TEXT;") then
        return false
    end
    if not has_decision_pending
        and not DB.exec("ALTER TABLE pending_progress ADD COLUMN decision_pending INTEGER NOT NULL DEFAULT 0;") then
        return false
    end
    if not has_account_pending
        and not DB.exec("ALTER TABLE pending_progress ADD COLUMN account_pending INTEGER NOT NULL DEFAULT 0;") then
        return false
    end
    -- 旧库回填：read_state 列加入前已读完的书。
    local result, nrows = DB.query("SELECT source_id, stable_id FROM pending_progress WHERE fraction>=1;")
    for i = 1, nrows do
        if not BookDB.markReadAutomatically(result[1][i], result[2][i]) then return false end
    end
    return true
end)

local COLUMNS = "source_id, stable_id, fraction, chapter_idx, chapter_title, chapter_fraction, page, total_pages, locator, extra, updated_at, sync_status, synced, decision_pending, account_pending"

---@return integer|nil
local function positiveInt(value)
    local n = tonumber(value)
    if not n or n < 1 then
        return nil
    end
    return math.floor(n)
end

--- 源私有定位字段序列化为 JSON；空表与非表一律存 NULL。
---@param extra table|nil
---@return string|nil payload, any err 编码失败时 payload 为 nil、err 非空
local function encodeExtra(extra)
    if not extra or next(extra) == nil then
        return nil
    end
    local ok, payload = pcall(JSON.encode, extra)
    if not ok then
        logger.warn("book.db progress extra encode failed", payload)
        return nil, payload
    end
    return payload
end

---@return table|nil
local function decodeJson(payload)
    local ok, value = pcall(JSON.decode, payload)
    if not ok then
        return nil
    end
    return value
end

--- 冲突判断只用得到的坐标，存进 synced 列。
--- 章内字符是占位 0 百分比下唯一的位置，必须一起记下，否则每次拉回来都像云端动过。
---@param pos ProgressPosition
---@return string
local function encodeSynced(pos)
    -- book.progress 顶层 require 本模块，只能在这里延迟加载。
    local offset = require("book.progress").offsetOnly(pos)
    return JSON.encode({
        fraction = tonumber(pos.fraction),
        chapter_idx = pos.chapter_idx,
        chapter_fraction = pos.chapter_fraction,
        locator = pos.locator,
        extra = offset and { offset = offset, chapter_idx = pos.chapter_idx } or nil,
    })
end

--- 三种写入只差同步状态与「是否允许覆盖脏版本」，SQL 其余部分完全相同。
---@param source_id string
---@param stable_id string
---@param pos ProgressPosition
---@param status integer 落库后的 sync_status
---@param keep_dirty boolean|nil 为真时不覆盖 sync_status=0 的本地脏版本
---@param opts { reset_updated_at?: boolean }|nil reset_updated_at：允许本次写入把 updated_at 显式清零。
---        只给漫画容器行用：容器行固定 updated_at=0 才不进最近阅读（06 A1）；
---        但普通写入仍靠 MAX 保修订号单调（markSynced 的乐观锁）。
---@return boolean
local function write(source_id, stable_id, pos, status, keep_dirty, opts)
    local fraction = tonumber(pos.fraction)
    -- keep_dirty：本地脏行整行跳过，避免远端覆盖。
    if keep_dirty and tonumber(DB.rowexec(
            "SELECT sync_status FROM pending_progress WHERE source_id=? AND stable_id=?;",
            source_id, stable_id)) == 0 then
        return true
    end
    -- extra 是源私有定位，丢了会让下次恢复落到错误位置，不能静默写 NULL 当成功。
    local extra, extra_err = encodeExtra(pos.extra)
    if extra_err then
        return false
    end
    local updated_at = opts and opts.reset_updated_at
        and "updated_at=excluded.updated_at"
        or "updated_at=MAX(excluded.updated_at, pending_progress.updated_at)"
    if not DB.exec(
        [[INSERT INTO pending_progress
            (source_id, stable_id, fraction, chapter_idx, chapter_title, chapter_fraction,
             page, total_pages, locator, extra, updated_at, sync_status, synced)
          VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
          ON CONFLICT(source_id, stable_id) DO UPDATE SET
            fraction=excluded.fraction,
            chapter_idx=excluded.chapter_idx,
            chapter_title=excluded.chapter_title,
            chapter_fraction=excluded.chapter_fraction,
            page=excluded.page,
            total_pages=excluded.total_pages,
            locator=excluded.locator,
            extra=excluded.extra,
            ]] .. updated_at .. [[,
            sync_status=excluded.sync_status,
            account_pending=0,
            synced=COALESCE(excluded.synced, pending_progress.synced);]],
        source_id, stable_id, fraction, pos.chapter_idx, pos.chapter_title, pos.chapter_fraction,
        positiveInt(pos.page), positiveInt(pos.total_pages),
        pos.locator, extra,
        tonumber(pos.updated_at) or (status == 0 and os.time() or 0), status,
        status == 1 and encodeSynced(pos) or nil
    ) then
        return false
    end
    -- 进度真源在本表；books.read_state 失败不影响进度落库。
    if (fraction or 0) >= 1 then BookDB.markReadAutomatically(source_id, stable_id) end
    return true
end

--- 换账号保留坐标与未决选择，旧账号确认位置不再作为同步基线。
---@param source_id string
---@param stable_prefix string|nil
---@param source BookSource|nil
---@return boolean
function ProgressDB.prepareAccountSync(source_id, stable_prefix, source)
    if not DB.exec([[UPDATE pending_progress SET
        sync_status=CASE WHEN updated_at>0 OR fraction>0 OR chapter_fraction>0 OR chapter_idx>1 OR page>1
            OR sync_status=0 OR decision_pending=1 THEN 0 ELSE 1 END,
        account_pending=CASE WHEN EXISTS (SELECT 1 FROM books b
            WHERE b.source_id=pending_progress.source_id AND b.stable_id=pending_progress.stable_id
                AND b.deleted=0) THEN 1 ELSE 0 END, synced=NULL
        WHERE source_id=? AND instr(stable_id, ?)=1;]], source_id, stable_prefix or "") then return false end
    if source and type(source.volumeParent) == "function" then
        local result, nrows = DB.query([[SELECT stable_id FROM pending_progress
            WHERE source_id=? AND instr(stable_id, ?)=1 AND account_pending=0;]],
            source_id, stable_prefix or "")
        for i = 1, nrows do
            local book = BookDB.shelfBook(source, result[1][i])
            if book and book.deleted == 0 and not DB.exec([[UPDATE pending_progress SET account_pending=1
                WHERE source_id=? AND stable_id=?;]], source_id, result[1][i]) then return false end
        end
    end
    return true
end

--- 保存本地阅读进度，标记为待同步。
---@param source_id string
---@param stable_id string
---@param pos ProgressPosition
---@return boolean
function ProgressDB.upsert(source_id, stable_id, pos)
    return write(source_id, stable_id, pos, 0)
end

--- 保存远端进度。未同步的本地版本不允许被远端覆盖。
---@param source_id string
---@param stable_id string
---@param pos ProgressPosition
---@param opts { reset_updated_at?: boolean }|nil reset_updated_at：允许显式把时间戳清零（漫画容器行，见 write）
---@return boolean
function ProgressDB.upsertRemote(source_id, stable_id, pos, opts)
    return write(source_id, stable_id, pos, 1, true, opts)
end

--- 用户确认采用远端进度：无条件覆盖本地（含 sync_status=0 的脏版本）。
---@param source_id string
---@param stable_id string
---@param pos ProgressPosition
---@return boolean
function ProgressDB.adoptRemote(source_id, stable_id, pos)
    return write(source_id, stable_id, pos, 1)
end

---@param source_id string
---@param stable_id string
---@param pending boolean
---@return boolean
function ProgressDB.setDecisionPending(source_id, stable_id, pending)
    return DB.exec("UPDATE pending_progress SET decision_pending=? WHERE source_id=? AND stable_id=?;",
        pending and 1 or 0, source_id, stable_id) ~= nil
end

--- COLUMNS 顺序的位置参数 → PendingProgress
---@return PendingProgress|nil
local function toProgress(source, stable, fraction, chapter_idx, chapter_title, chapter_fraction,
                          page, total_pages, locator, extra, updated_at, sync_status, synced, decision_pending, account_pending)
    if not source then
        return nil
    end
    return {
        source_id = source,
        stable_id = stable,
        fraction = tonumber(fraction) or 0,
        chapter_idx = tonumber(chapter_idx),
        chapter_title = chapter_title ~= "" and chapter_title or nil,
        chapter_fraction = tonumber(chapter_fraction),
        page = tonumber(page),
        total_pages = tonumber(total_pages),
        locator = locator,
        extra = decodeJson(extra),
        updated_at = tonumber(updated_at) or 0,
        sync_status = tonumber(sync_status) or 0,
        synced = decodeJson(synced),
        decision_pending = tonumber(decision_pending) or 0,
        account_pending = tonumber(account_pending) == 1,
    }
end

---@param source_id string
---@param stable_id string
---@return PendingProgress|nil
function ProgressDB.get(source_id, stable_id)
    return toProgress(DB.rowexec(
        "SELECT " .. COLUMNS .. " FROM pending_progress WHERE source_id=? AND stable_id=? LIMIT 1;",
        source_id,
        stable_id
    ))
end

---@param result table|nil
---@param nrows integer
---@return PendingProgress[]
local function rows(result, nrows)
    local out = {}
    for i = 1, nrows do
        local row = {}
        for c = 1, 15 do row[c] = result[c][i] end
        out[i] = toProgress(unpack(row, 1, 15))
    end
    return out
end

--- 本系列的卷进度行（一次查询；key = stable_id）。没有行返回空表。
---@param source_id string
---@param series_id string|number
---@return table<string, PendingProgress>
function ProgressDB.list(source_id, series_id)
    local out = {}
    local result, nrows = DB.query(
        "SELECT " .. COLUMNS .. " FROM pending_progress WHERE source_id=? AND stable_id LIKE ?;",
        source_id, tostring(series_id) .. ":%")
    for _idx, row in ipairs(rows(result, nrows)) do
        out[row.stable_id] = row
    end
    return out
end

---@param source_id string
---@return PendingProgress[]
function ProgressDB.unsynced(source_id)
    return rows(DB.query(
        "SELECT " .. COLUMNS .. " FROM pending_progress WHERE sync_status=0 AND source_id=? ORDER BY updated_at ASC;",
        source_id
    ))
end

--- 是否有待上传进度：只查存在性，不把行读出来。
---@param source_id string
---@return boolean
function ProgressDB.hasUnsynced(source_id)
    return DB.rowexec("SELECT 1 FROM pending_progress WHERE sync_status=0 AND source_id=? LIMIT 1;", source_id) ~= nil
end

--- 有阅读进度的书，按进度更新时间倒序。
--- books 只负责身份有效性：在架书，以及 Kavita 卷行这种「非书架成员但仍是有效身份」的行
--- （读书进度就记在卷行上）；墓碑不算。准入与排序完全由 pending_progress 决定。
--- source_id 可为单源字符串，或已启用源 id 列表（混合模式）。
---@param source_id string|string[]
---@param limit number|nil
---@return PendingProgress[]
function ProgressDB.recent(source_id, limit)
    local where, args = DB.sourceClause("p.source_id", source_id)
    args[#args + 1] = math.max(1, tonumber(limit) or 24)
    return rows(DB.query(
        [[SELECT ]] .. COLUMNS .. [[ FROM pending_progress p
          WHERE ]] .. where .. [[ AND p.updated_at>0
            AND EXISTS (
              SELECT 1 FROM books b
               WHERE b.source_id=p.source_id AND b.stable_id=p.stable_id
                 AND ]] .. require("book.books_db").readableClause("b") .. [[ AND b.hidden=0
            )
          ORDER BY p.updated_at DESC, p.stable_id ASC LIMIT ?;]],
        unpack(args)
    ))
end

---@param source_id string
---@param stable_id string
---@param updated_at number
---@param pos ProgressPosition 推上去的位置，记为与云端一致的位置
---@return boolean 命中该修订号的行才算确认；期间被改写过返回 false
function ProgressDB.markSynced(source_id, stable_id, updated_at, pos)
    -- extra 写成这次推上去的坐标。没有就 NULL，不能把旧的 chapter_offset 留在列里。
    local extra, extra_err = encodeExtra(pos.extra)
    if extra_err then return false end
    return DB.exec(
        [[UPDATE pending_progress SET sync_status=1, synced=?, extra=?, account_pending=0
          WHERE source_id=? AND stable_id=? AND updated_at=?;]],
        encodeSynced(pos),
        extra,
        source_id,
        stable_id,
        updated_at
    ) ~= nil and (tonumber(DB.rowexec("SELECT changes();")) or 0) > 0
end

--- 远端时间口径纠正：源意识到自已把远端时间解析错了（例如把服务器本地时间当成了 UTC）时，
--- 把已经写进库的「未来时间」显式拉回。
--- 其它写入口的 updated_at 都用 MAX 保修订号单调（markSynced 靠它做乐观锁），
--- 所以这里只能显式覆盖，并且**只降不升、只动干净行**（脏行的时间归本地 revision）。
---@param source_id string
---@param stable_id string
---@param updated_at integer 纠正后的时间（小于库里存的才生效）
---@return boolean
function ProgressDB.fixRemoteTime(source_id, stable_id, updated_at)
    return DB.exec([[UPDATE pending_progress SET updated_at=?
        WHERE source_id=? AND stable_id=? AND sync_status=1 AND updated_at>?;]],
        updated_at, source_id, stable_id, updated_at) ~= nil
end

--- 手动标已读（BookDB.setRead）：补一条 100% 的待上传进度。
---@param source_id string
---@param stable_id string
---@return boolean
function ProgressDB.markFinished(source_id, stable_id)
    return DB.exec([[
INSERT INTO pending_progress
  (source_id, stable_id, fraction, updated_at, sync_status)
VALUES (?,?,1,?,0)
ON CONFLICT(source_id, stable_id) DO UPDATE SET
  fraction=1,
  sync_status=0,
  updated_at=MAX(excluded.updated_at, pending_progress.updated_at + 1);]],
        -- 修订号是 markSynced 的乐观锁，撞上在飞推送的那一版会被误标已同步。
        -- book.progress 顶层 require 本模块，只能在这里延迟加载。
        source_id, stable_id, require("book.progress").nextRevision()) ~= nil
end

--- 书改名 / 收编时由 books_db 调用。
--- 收编保留旧身份的脏进度，或比新身份已同步副本更新的进度；迁入的新身份重新上行。
function ProgressDB.moveIdentity(source_id, old_stable_id, new_stable_id, merge)
    if merge and (not DB.exec(
        [[DELETE FROM pending_progress WHERE source_id=? AND stable_id=? AND EXISTS (
            SELECT 1 FROM pending_progress AS old WHERE old.source_id=? AND old.stable_id=?
            AND (old.sync_status=0 OR (pending_progress.sync_status=1
                AND old.updated_at>pending_progress.updated_at)));]],
        source_id, new_stable_id, source_id, old_stable_id)
        or not DB.exec(
            [[UPDATE pending_progress SET sync_status=0, synced=NULL
              WHERE source_id=? AND stable_id=? AND NOT EXISTS (
                SELECT 1 FROM pending_progress WHERE source_id=? AND stable_id=?);]],
            source_id, old_stable_id, source_id, new_stable_id)) then return false end
    return DB.moveIdentity("pending_progress", source_id, old_stable_id, new_stable_id, merge)
end

--- 书被删（墓碑撕掉）时由 books_db 调用。
function ProgressDB.removeIdentity(source_id, stable_id)
    return DB.removeIdentity("pending_progress", source_id, stable_id)
end

--- 退出登录：删掉这个源的全部阅读进度。
function ProgressDB.removeSource(source_id, stable_prefix, exclude)
    return DB.removeSource("pending_progress", source_id, stable_prefix, exclude)
end

return ProgressDB
