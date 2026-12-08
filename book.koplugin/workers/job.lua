--[[--
一次性任务。kind 决定是否 fork，以及父进程隔多久看一眼结果。

  instant  不 fork，nextTick（闭包应在约 200ms 内结束，否则卡 UI）
  light    fork，0.5s 收结果
  medium   fork，2s
  heavy    fork，5s

Job.run 对 fork 任务只做发布；workers.system 按设备性能限流。
子进程禁止碰 sqlite；库操作必须走 instant。
fork 之后、跑任务之前会定向丢掉位图缓存（workers.slim），结束仍走 runInSubProcess 的 _exit。
keep_images 的任务要画父进程已解码的封面，这两级缓存不丢。

结果经 JSON 回传（函数 / userdata / 循环引用传不回，单帧上限 Protocol.MAX_FRAME 4MB）；progress 每调一次写一帧，调用方自己节流。
on_done / on_failed / on_cancelled 恰好触发一个；排队中的 fork 任务也能取消。子进程里 Job.inSubProcess() 为真。
并发：MemAvailable 先留 15MB 给主进程，其余每 32MB 一个槽，夹在 1–8；低于 15MB 直接失败、不 fork。读不到 /proc/meminfo 按 4。句柄挂在拥有者实例上，模块级 _job 视为缺陷。

@module koplugin.book.workers.job
--]]

local ffi = require("ffi")
local bit = require("bit")
local ffiUtil = require("ffi/util")
local Posix = require("ffi/posix")
local Protocol = require("workers.protocol")
local logger = require("utils.log")

---@class BookJob
---@field ui table|nil
---@field poll number
---@field poll_fn fun()|nil
---@field timeout_fn fun()|nil
---@field read_fd any
---@field pid any
---@field name string
---@field kind string
---@field state string
---@field timeout number|nil
---@field idle_timeout boolean|nil
---@field exit_status string|nil
---@field _reaped boolean|nil
---@field on_done fun(result: any)|nil
---@field on_failed fun(err: any)|nil
---@field on_cancelled fun(job: BookJob)|nil
---@field on_progress fun(value: any)|nil
local Job = {}
Job.__index = Job

--- fork 子进程里为 true。父进程这份永远是 false。
local in_child = false

-- 父进程先取好 _exit：子进程里若 cdef 丢了，ffi.C._exit 会抛 "missing declaration"，
-- runInSubProcess 收不了尾，子进程就带着父进程的调用栈回到主循环，成了抢屏幕的第二个月读。
pcall(ffi.cdef, "void _exit(int);")
local c_exit = ffi.C._exit


function Job.inSubProcess()
    return in_child
end

local READ_CHUNK = 64 * 1024
-- 主循环单线程，读完立刻 ffi.string 拷走，全部 Job 共用一块。
local read_buffer = ffi.new("char[?]", READ_CHUNK)
local KINDS = {
    instant = 0,
    light = 0.5,
    medium = 2,
    heavy = 5,
}

--- 回调是插件自己的调度入口（nextTick / scheduleIn 里跑，KOReader 不保护）：
--- 抛错经 guard 弹错误页，且不能打断调度器的槽位释放。
---@param self table
---@param hook "on_done"|"on_failed"|"on_cancelled"|"on_progress"
local function notify(self, hook, ...)
    local callback = self[hook]
    if not callback then return end
    require("ui.guard").call("job " .. self.name .. " " .. hook, callback, ...)
end

---@param fd number
---@param message table
---@return boolean|nil, string|nil
local function writeFrame(fd, message)
    local ok, frame = pcall(Protocol.encode, message)
    if not ok then return nil, tostring(frame) end
    local wrote_ok, err = pcall(Posix.write, fd, ffi.cast("const char *", frame), #frame, true)
    if not wrote_ok then
        return nil, "job pipe write failed: " .. tostring(err)
    end
    return true
end

---@param ui table
---@param pid number|nil
---@param poll number
local function reap(ui, pid, poll)
    if not pid or ffiUtil.isSubProcessDone(pid) then return end
    ui:scheduleIn(poll, function() reap(ui, pid, poll) end)
end

function Job:_release()
    if self.ui then
        if self.timeout_fn then self.ui:unschedule(self.timeout_fn) end
        if self.poll_fn then self.ui:unschedule(self.poll_fn) end
    end
    if self.read_fd then ffi.C.close(self.read_fd) end
    self.read_fd = nil
    self.poll_fn = nil
    self.timeout_fn = nil
    if not self._reaped then reap(self.ui, self.pid, self.poll) end
end

---@param state "done"|"failed"|"cancelled"
---@param err string|nil
function Job:_finish(state, result, err)
    if self.settled then return end
    self.settled = true
    self.state = state
    self.error = err
    if state ~= "done" and self.pid and not self._reaped then
        ffiUtil.terminateSubProcess(self.pid)
    end
    logger.dbg("book.worker", self.name, self.kind, state, err or "")
    if state == "done" then
        notify(self, "on_done", result)
    elseif state == "failed" then
        notify(self, "on_failed", err)
    else
        notify(self, "on_cancelled", self)
    end
    self:_release()
    if self._slotted then
        self._slotted = false
        require("workers.system"):release()
    end
end

function Job:cancel()
    self:_finish("cancelled")
end

function Job:_armTimeout()
    local timeout = self.timeout
    if not timeout or timeout <= 0 or not self.ui then return end
    if self.timeout_fn then self.ui:unschedule(self.timeout_fn) end
    self.timeout_fn = function()
        self:_finish("failed", nil, "timeout")
    end
    self.ui:scheduleIn(timeout, self.timeout_fn)
end

function Job:_dispatch(message)
    if message.type == "progress" then
        if self.idle_timeout then self:_armTimeout() end
        notify(self, "on_progress", message.value)
    elseif message.type == "done" then
        self:_finish("done", message.result)
    elseif message.type == "failed" then
        self:_finish("failed", nil, message.error or "job failed")
    end
end

function Job:_read()
    if not self.read_fd then return end
    while true do
        local available = ffiUtil.getNonBlockingReadSize(self.read_fd)
        if not available or available <= 0 then return end
        local size = math.min(available, READ_CHUNK)
        local ok, count = pcall(Posix.read, self.read_fd, read_buffer, size, false)
        if not ok then
            self:_finish("failed", nil, "job pipe read failed: " .. tostring(count))
            return
        end
        local messages, err = Protocol.feed(self.decoder, ffi.string(read_buffer, count))
        if not messages then
            self:_finish("failed", nil, err or "worker protocol failed")
            return
        end
        for _idx, message in ipairs(messages) do self:_dispatch(message) end
        if self.settled or count < size then return end
    end
end

--- ffiUtil.isSubProcessDone 会丢掉 waitpid 的状态，之后再也分不清正常退出与信号终止。
function Job:_collect()
    local status = ffi.new("int[1]")
    local ret = ffi.C.waitpid(self.pid, status, ffi.C.WNOHANG)
    if ret == 0 then return false end
    if ret < 0 then
        if ffi.errno() == ffi.C.EINTR then return false end
        local err = "job waitpid failed: " .. Posix.strerror()
        logger.warn("book.worker", self.name, err)
        logger.flushSync()
        self:_finish("failed", nil, err)
        return true
    end
    local signal = bit.band(status[0], 127)
    self.exit_status = signal == 0
        and ("exit=" .. bit.rshift(status[0], 8)) or ("signal=" .. signal)
    self._reaped = true
    return true
end

function Job:_poll()
    if self.settled then return end
    self:_read()
    if self.settled then return end
    if self.pid and self:_collect() then
        if self.settled then return end
        self:_read()
        if self.settled then return end
        local ok, err = Protocol.finish(self.decoder)
        local mem = require("workers.system"):memAvailableMB()
        logger.warn("book.worker exited without result", self.name, "pid=" .. tostring(self.pid),
            self.exit_status, "buffer=" .. (#self.decoder.buffer + self.decoder.pending),
            mem and ("MemAvailable " .. math.floor(mem) .. "MB") or "")
        logger.flushSync()
        self:_finish("failed", nil, (ok and "job exited without result" or err) .. " (" .. self.exit_status .. ")")
        return
    end
    self.ui:scheduleIn(self.poll, self.poll_fn)
end

---@param self table
---@param worker fun(): any
local function runInstant(self, worker)
    self.ui = require("ui/uimanager")
    self.poll_fn = function()
        if self.settled then return end
        self.state = "running"
        local ok, result = xpcall(worker, debug.traceback, function(value)
            notify(self, "on_progress", value)
        end)
        if self.settled then return end
        if ok then
            self:_finish("done", result)
        else
            self:_finish("failed", nil, tostring(result))
        end
    end
    self.ui:nextTick(self.poll_fn)
    return self
end

--- 真正 fork。只由 system 在拿到槽位后调用。
function Job:_start()
    self._slotted = true
    local worker = self._worker
    self._worker = nil
    self.decoder = Protocol.newDecoder()
    local pid, read_fd = ffiUtil.runInSubProcess(function(_pid, write_fd)
        in_child = true
        pcall(function()
            local keep_images = self.keep_images
            local slim_ok, slim_err = pcall(function()
                require("workers.slim").afterFork(keep_images)
            end)
            if not slim_ok then
                logger.warn("book.worker slim failed", slim_err)
            end
            local function send(message) return writeFrame(write_fd, message) end
            local ok, result = xpcall(worker, debug.traceback, function(value)
                send({ type = "progress", value = value })
            end)
            if ok then
                local sent, err = send({ type = "done", result = result })
                if not sent then send({ type = "failed", error = err }) end
            else
                send({ type = "failed", error = tostring(result) })
            end
        end)
        c_exit(0)
    end, true)

    if not pid then
        self:_finish("failed", nil, tostring(read_fd))
        return
    end

    self.pid, self.read_fd = pid, read_fd
    self.state = "running"
    self.ui = require("ui/uimanager")
    self.poll_fn = function() self:_poll() end
    self.ui:scheduleIn(self.poll, self.poll_fn)
    self:_armTimeout()
end

--- worker 收到 progress(value)：子进程里每次调用写一帧（管道有容量上限，调用方自行节流），
--- 父进程轮询时转给 opts.on_progress。
---@param worker fun(progress: fun(value: any)): any
---@param opts { name: string, kind: "instant"|"light"|"medium"|"heavy", on_done: function|nil, on_failed: function|nil, on_cancelled: function|nil, on_progress: fun(value: any)|nil, timeout: number|nil, idle_timeout: boolean|nil, keep_images: boolean|nil }
---@return table
function Job.run(worker, opts)
    assert(type(worker) == "function", "workers.job.run: worker must be function")
    opts = opts or {}
    assert(type(opts.name) == "string" and opts.name ~= "",
        "workers.job.run: opts.name required")
    local poll = KINDS[opts.kind]
    assert(poll, "workers.job.run: kind must be instant|light|medium|heavy")
    local self = setmetatable({
        name = opts.name,
        kind = opts.kind,
        poll = poll,
        timeout = opts.timeout,
        idle_timeout = opts.idle_timeout == true,
        state = "queued",
        on_done = opts.on_done,
        on_failed = opts.on_failed,
        on_cancelled = opts.on_cancelled,
        on_progress = opts.on_progress,
        -- 子进程要画父进程已解码的封面时置真，瘦身不得丢掉那两级位图缓存。
        keep_images = opts.keep_images == true,
    }, Job)
    logger.dbg("book.worker queued", self.name, self.kind)

    if opts.kind == "instant" then
        return runInstant(self, worker)
    end

    self._worker = worker
    require("workers.system"):publish(self)
    return self
end

return Job
