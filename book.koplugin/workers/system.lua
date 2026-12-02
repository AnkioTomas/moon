--[[--
Job 调度：FIFO 排队，按 concurrency 同时拉起 fork。

不是 class。全世界一份队列。Job.run 只往这里丢任务。instant 不进调度。

@module koplugin.book.workers.system
--]]

local System = {
    wait = {},
    running = 0,
    --- 留给主进程的 MemAvailable。低于此值再 fork，子进程被 SIGKILL 后主进程也会失去输入。
    RESERVE_MB = 15,
}

function System:take()
    while self.wait[1] do
        local job = table.remove(self.wait, 1)
        if not job.settled then
            return job
        end
    end
end

--- 余量不够：把还没 fork 的任务失败掉，避免调用方一直等、用户再点一次又踩进 OOM。
---@param reason string
function System:failWaiting(reason)
    local pending = {}
    local job = self:take()
    while job do
        pending[#pending + 1] = job
        job = self:take()
    end
    if #pending == 0 then return end
    local mem = self:memAvailableMB()
    local msg = reason .. " avail=" .. (mem and tostring(math.floor(mem)) or "?") .. "MB"
    local logger = require("utils.log")
    logger.warn("book.worker refused", msg)
    logger.flushSync()
    for _idx, item in ipairs(pending) do
        item:_finish("failed", nil, msg)
    end
    self:promptLowMemory(mem)
end

--- 用人话告诉用户内存不够（Kindle 上可一键 no-framework 重启）；30 秒内只弹一次。
---@param mem number|nil
function System:promptLowMemory(mem)
    local now = os.time()
    if self.prompted_at and now - self.prompted_at < 30 then return end
    self.prompted_at = now
    require("ui/uimanager"):nextTick(function()
        local _ = require("gettext")
        require("utils.mem").promptInsufficient({
            what = _("后台任务"),
            needed = self.RESERVE_MB * 1048576,
            available = mem and mem * 1048576 or nil,
        })
    end)
end

function System:pump()
    local cap = self:concurrency()
    if cap == 0 then
        -- 还有子进程在跑：等它结束再决定，不在它背后再起一个。
        if self.running == 0 then self:failWaiting("memory insufficient") end
        return
    end
    while self.running < cap do
        local job = self:take()
        if not job then
            return
        end
        self.running = self.running + 1
        job:_start()
    end
end

--- 发布一个待 fork 的 Job。
---@param job table
function System:publish(job)
    self.wait[#self.wait + 1] = job
    self:pump()
end

--- 一个 fork 结束（成功/失败/取消），让出槽位。
function System:release()
    self.running = self.running - 1
    self:pump()
end

--- 可用内存 MB。有 MemAvailable 直接用；Kindle 的 3.0 内核没有它，只拿 MemFree 会把几十 MB 可回收的
--- 页缓存算成「不可用」（实测 MemFree 11MB、实际可回收约 64MB），所有 fork 被误拒。
--- 回退按 MemFree + Buffers + (Cached - Shmem)：tmpfs 页不能回收；被映射的干净文件页可以（KOReader 顶栏的剩余内存同口径），
--- 扣掉 Mapped 会把 160MB 可回收算成 7MB，所有 fork 被误拒。
---@return number|nil MB
function System:memAvailableMB()
    local f = io.open("/proc/meminfo", "r")
    if not f then
        return nil
    end
    local m = {}
    for line in f:lines() do
        local key, kb = line:match("^(%w+):%s*(%d+)")
        if key then m[key] = tonumber(kb) end
    end
    f:close()
    local kb = m.MemAvailable
    if not kb and m.MemFree then
        kb = m.MemFree + (m.Buffers or 0)
            + math.max(0, (m.Cached or 0) - (m.Shmem or 0))
    end
    return kb and (kb / 1024) or nil
end

--- 同时允许的 fork 数：先给主进程留 RESERVE_MB，其余每 32MB 一个槽，夹在 1～8。
--- 低于余量返回 0（一个都不开）。旧的「至少 1 个」会在 MemAvailable 只剩 20MB 时仍去打包日志，
--- 子进程被 SIGKILL，输入管道跟着断，KOReader 整进程重启。
--- 读不到 /proc/meminfo 按 4。
---@return number
function System:concurrency()
    local mem = self:memAvailableMB()
    if not mem then
        return 4
    end
    if mem < self.RESERVE_MB then
        return 0
    end
    return math.max(1, math.min(8, math.floor((mem - self.RESERVE_MB) / 32)))
end

return System
