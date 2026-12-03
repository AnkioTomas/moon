--[[--
阅读进度数据：ProgressPosition 形态、钳制、修订号与 pending_progress 上行同步。
阅读器侧的采样、开书拉取与冲突处理在 ``reader.session.progress``。

关书 / 休眠只推 dirty，禁止立刻回拉（远端收敛延迟会盖新值）；pull 只在开书，位置不同才让用户选一次。有坐标按坐标，只剩百分比时按显示的一位小数。
updated_at 用 nextRevision()（max(os.time(), last+1)）防同秒撞号。syncAsync 以源 + 书 + 章 + 模式为键合并并发请求。
markFinished（手动标已读）插入的行可能没有章节：源能按末章上报就上报（如微信先拉目录报最后一章读完），
源判定永远推不上的行标为已同步丢弃、不再重试；全量同步单条失败不中止整批。

@module koplugin.book.book.progress
--]]

--- 统一阅读位置（拉/推进度唯一形态）。
---@class ProgressPosition
---@field fraction number 全书比例 0..1，必填
---@field chapter_idx integer|nil 连续章序号（1-based）；部分源没有
---@field chapter_title string|nil 当前章节标题（跨源可读，不依赖 idx）
---@field chapter_fraction number|nil 章内比例 0..1
---@field page integer|nil 当前文档页码（1-based）
---@field total_pages integer|nil 当前文档总页数
---@field locator string|nil XPointer/CFI 等精确定位
---@field extra table|nil 源私有定位字段，原样往返本地库；跨源代码不得解读其内容
---@field updated_at integer|nil 进度/阅读最后活跃时间（含远端 readUpdateTime）

local logger = require("utils.log")
local ProgressDB = require("book.progress_db")

local Progress = {
    last_revision = 0,
    sync_runs = {},
    decisions = {},
}

---@class ProgressDecision
---@field phase "pulling"|"choosing"|"ready"
---@field resolved boolean|nil 本次阅读会话已经做过冲突选择
---@field active boolean
---@field job { cancel: fun() }|nil
---@field dialog table|nil
---@field toc_ready fun(err: string|nil)|nil 等章节目录准备完成后继续拉取

---@param identity BookIdentity
---@return ProgressDecision
function Progress.decision(identity)
    local key = identity.source_id .. "\31" .. identity.stable_id
    local state = Progress.decisions[key]
    if not state then
        state = { phase = "ready", active = true }
        Progress.decisions[key] = state
    end
    return state
end

--- 发送前再查：覆盖阅读中、休眠与整源推脏，持久的未决标记也保护关书/重启后的同步。
---@param identity BookIdentity
---@return boolean
function Progress.canPush(identity)
    local state = Progress.decisions[identity.source_id .. "\31" .. identity.stable_id]
    if state and state.phase ~= "ready" then return false end
    local row = ProgressDB.get(identity.source_id, identity.stable_id)
    return not row or row.decision_pending ~= 1
end

---@param identity BookIdentity
function Progress.closeDecision(identity)
    local key = identity.source_id .. "\31" .. identity.stable_id
    local state = Progress.decisions[key]
    if not state then return end
    state.active = false
    if state.job then state.job.cancel() end
    if state.dialog then state.dialog:close() end
    Progress.decisions[key] = nil
end

--- 钳制到 0..1，不做百分数换算（阅读器自己算的比例）。
---@return number
function Progress.clamp01(raw)
    local n = tonumber(raw) or 0
    if n < 0 then return 0 end
    if n > 1 then return 1 end
    return n
end

--- 阅读 / 静读天下的位置是章号 + 章内字符。文件里没有真实百分比时 fraction 和
--- at_fraction 都写成 0，这个 0 不是「在书的开头」。章首且偏移为 0 才是真的开头。
---@param pos ProgressPosition|nil
---@return number|nil
function Progress.offsetOnly(pos)
    if type(pos) ~= "table" or type(pos.extra) ~= "table" then return nil end
    local offset = tonumber(pos.extra.offset)
    if not offset or offset < 0 then return nil end
    if (tonumber(pos.fraction) or 0) > 0 then return nil end
    if (tonumber(pos.extra.at_fraction) or 0) > 0 then return nil end
    if offset == 0 and (tonumber(pos.chapter_idx) or 1) <= 1 then return nil end
    return offset
end

--- fraction 钳制到 0..1；源给的 (1, 100] 当百分数。略大于 1 的浮点误差仍是比例，不能当成 1%。
---@return number
function Progress.clampFraction(raw)
    local n = tonumber(raw) or 0
    if n > 1 + 1e-6 and n <= 100 then
        n = n / 100
    end
    return Progress.clamp01(n)
end

--- 百分比钳制到 0..100 整数。
--- as_frac 或 (0,1) 区间值按比例换算；finished 为真且未满则抬到 100。
---@param raw any 原始进度（百分数或 0..1 比例）
---@param finished boolean|nil 是否已读完
---@param as_frac boolean|nil 强制按 0..1 比例解释
---@return number
function Progress.clampPercent(raw, finished, as_frac)
    local n = tonumber(raw) or 0
    if as_frac or (n > 0 and n < 1) then
        n = n * 100
    end
    n = math.floor(n + 0.5)
    if n < 0 then
        n = 0
    elseif n > 100 then
        n = 100
    end
    if finished and n < 100 then
        return 100
    end
    return n
end

--- 生成单调递增的进度修订号（同一进程内不会重复）。
--- 秒级时间戳在同一秒内多次写入会撞号，而修订号是 pending_progress 判定新旧的
--- 依据，必须严格递增。
---@return integer
function Progress.nextRevision()
    Progress.last_revision = math.max(os.time(), Progress.last_revision + 1)
    return Progress.last_revision
end

--- 只取通用阅读坐标的拷贝（剥掉 sync_status / updated_at 等库字段）。
---@param row ProgressPosition
---@return ProgressPosition
function Progress.rowPosition(row)
    return {
        fraction = row.fraction,
        chapter_idx = row.chapter_idx,
        chapter_title = row.chapter_title,
        chapter_fraction = row.chapter_fraction,
        page = row.page,
        total_pages = row.total_pages,
        locator = row.locator,
        extra = row.extra,
    }
end

--- 将一个 Source 的本地脏进度推到远端。Pull 只走 reader.session.progress.pull（开书冲突 UI）。
---@param source BookSource
---@param opts { identity?: BookIdentity, dirty_only?: boolean }|nil
---@param cb fun(result: SyncResult|nil, err: any)|nil
---@return { cancel: fun() }
local function syncOnce(source, opts, cb)
    opts = opts or {}
    local current = require("source.auth").currentAccount(source.id)
    local target = opts.identity and opts.identity.stable_id or "all"
    local can_push = type(source.putProgressAsync) == "function"
    local cancelled, current_job = false, nil
    local result = { pulled = 0, pushed = 0, hidden = 0, conflicts = 0, skipped = false }
    logger.dbg("book.progress sync start", source.id, target,
        opts.dirty_only and "dirty_only" or "full")
    --- 终结整次同步并回调；已取消时静默丢弃。
    ---@param value SyncResult|nil nil 表示失败
    local function finish(value, err)
        if cancelled then return end
        if value then
            logger.dbg("book.progress sync done", source.id, target,
                "pulled", value.pulled or 0, "pushed", value.pushed or 0,
                "conflicts", value.conflicts or 0)
        else
            logger.warn("book.progress sync failed", source.id, target, err)
        end
        if cb then cb(value, err) end
    end
    if not can_push then
        require("ui/uimanager"):nextTick(require("ui.guard").wrap("progress sync", function()
            result.skipped, result.reason = true, "unsupported"
            finish(result)
        end))
        return { cancel = function() cancelled = true end }
    end

    local identities, seen = {}, {}
    --- 把一个待同步身份加入队列，按 (stable_id, chapter_idx) 去重。
    ---@param source_id string
    ---@param stable_id string|nil 空串与 nil 直接忽略
    ---@param chapter_idx integer|nil nil 表示整本书
    local function add(source_id, stable_id, chapter_idx)
        local key = tostring(stable_id) .. "\31" .. tostring(chapter_idx or 0)
        if stable_id and stable_id ~= "" and not seen[key] then
            seen[key] = true
            identities[#identities + 1] = {
                source_id = source_id, stable_id = stable_id, chapter_idx = chapter_idx,
            }
        end
    end
    -- 只推不拉：全量与 dirty_only 的推送集合相同（本地脏行），区别只在推送失败是否中止
    if opts.identity then
        add(source.id, opts.identity.stable_id, opts.identity.chapter_idx)
    else
        for _idx, row in ipairs(ProgressDB.unsynced(source.id)) do
            add(source.id, row.stable_id, row.chapter_idx)
        end
    end

    local index = 1
    --- 处理队列里的下一个身份：本地脏行先推；队列空即 finish。从不 pull。
    local function nextIdentity()
        if cancelled then return end
        if not current() then finish(nil, "source account changed"); return end
        local identity = identities[index]
        index = index + 1
        if not identity then
            if result.push_error and not opts.dirty_only then
                finish(nil, result.push_error)
            else
                finish(result)
            end
            return
        end

        local row = ProgressDB.get(source.id, identity.stable_id)
        if row and row.sync_status == 0 then
            if row.account_pending then
                local BookDB = require("book.books_db")
                local book = BookDB.shelfBook(source, identity.stable_id)
                local missing = book and book.deleted == 1 and book.sync_status == 1
                if missing then
                    logger.dbg("book.progress transfer kept locally: not on new shelf", source.id, identity.stable_id)
                    if not ProgressDB.markSynced(source.id, identity.stable_id, row.updated_at, Progress.rowPosition(row)) then
                        finish(nil, "failed to retain local progress")
                        return
                    end
                    return nextIdentity()
                end
            end
            if not Progress.canPush(identity) then
                result.deferred = (result.deferred or 0) + 1
                logger.dbg("book.progress push deferred: decision pending", source.id, identity.stable_id)
                nextIdentity()
                return
            end
            local pos = Progress.rowPosition(row)
            current_job = source:putProgressAsync(identity, pos, function(ok, err, meta)
                current_job = nil
                if cancelled then return end
                if not current() then finish(nil, "source account changed"); return end
                if ok ~= true and type(meta) == "table" and meta.permanent then
                    -- 源判定这行永远推不上（缺章节 / 坐标对不上 / 服务端收下不记账）：标已同步丢弃。
                    logger.warn("book.progress push dropped", source.id, identity.stable_id, err)
                    ProgressDB.markSynced(source.id, identity.stable_id, row.updated_at, pos)
                    result.dropped = (result.dropped or 0) + 1
                    nextIdentity()
                    return
                end
                if ok ~= true then
                    -- 单本失败不中止整次同步：其余书照推；全量模式最后仍报失败。
                    result.push_error = result.push_error or err or "progress push failed"
                    logger.warn("book.progress push failed; keep dirty", source.id, identity.stable_id, err)
                    nextIdentity()
                    return
                end
                -- 按推送时的修订号确认：换章会抬修订号，这一版已经到云端，新版本保持脏，下一轮再推。
                -- 确认失败不再中止整次同步，否则后面的书推不出去，下一轮开书又把旧云端当成冲突。
                if not ProgressDB.markSynced(source.id, identity.stable_id, row.updated_at, pos) then
                    logger.dbg("book.progress confirm superseded", source.id, identity.stable_id)
                    nextIdentity()
                    return
                end
                result.pushed = result.pushed + 1
                nextIdentity()
            end)
            return
        end
        nextIdentity()
    end
    require("ui/uimanager"):nextTick(require("ui.guard").wrap("progress sync", nextIdentity))
    return { cancel = function()
            cancelled = true
            if current_job and current_job.cancel then current_job:cancel() end
        end }
end

---@param source_id string
function Progress.abortSource(source_id)
    local prefix = source_id .. "\31"
    for key, run in pairs(Progress.sync_runs) do
        if key:sub(1, #prefix) == prefix then
            Progress.sync_runs[key] = nil
            for _idx, subscriber in ipairs(run.subscribers) do subscriber.active = false end
            if run.job then run.job:cancel() end
        end
    end
end

--- 合并完全相同的重入同步；不同书籍/模式仍各自执行，不能混用结果。
---@param source BookSource
---@param opts { identity?: BookIdentity, dirty_only?: boolean }|nil
---@param cb fun(result: SyncResult|nil, err: any)|nil
---@return { cancel: fun() }
function Progress.syncAsync(source, opts, cb)
    opts = opts or {}
    local identity = opts.identity
    local key = table.concat({
        source.id,
        tostring(identity and identity.stable_id or "all"),
        tostring(identity and identity.chapter_idx or 0),
        opts.dirty_only and "dirty" or "full",
    }, "\31")
    local subscriber = { active = true, cb = cb }
    local run = Progress.sync_runs[key]
    if run then
        run.subscribers[#run.subscribers + 1] = subscriber
    else
        run = { subscribers = { subscriber } }
        Progress.sync_runs[key] = run
        run.job = syncOnce(source, opts, function(result, err)
            if Progress.sync_runs[key] == run then Progress.sync_runs[key] = nil end
            for _idx, item in ipairs(run.subscribers) do
                if item.active and item.cb then item.cb(result, err) end
            end
        end)
    end
    return { cancel = function()
            if not subscriber.active then return end
            subscriber.active = false
            for _idx, item in ipairs(run.subscribers) do
                if item.active then return end
            end
            if Progress.sync_runs[key] == run then
                Progress.sync_runs[key] = nil
                if run.job and run.job.cancel then run.job.cancel() end
            end
        end }
end

return Progress
