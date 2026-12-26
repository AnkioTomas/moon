--[[--
Job：fork 失败语义，以及 scheduleIn 收 IPC（不挂 ZMQ）。
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")
local Stubs = require("support.stubs")
local ffi = require("ffi")
pcall(function()
    ffi.cdef("int close(int);")
end)

Stubs.install()

local warnings = {}
package.preload["utils.log"] = function()
    return { dbg = function() end, flushSync = function() end, warn = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
        warnings[#warnings + 1] = table.concat(parts, " ")
    end }
end
package.loaded["utils.log"] = nil

local function jsonEncode(value)
    local t = type(value)
    if value == nil then return "null" end
    if t == "boolean" then return value and "true" or "false" end
    if t == "number" then return tostring(value) end
    if t == "string" then
        return '"' .. value:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
    end
    if t ~= "table" then error("json.encode: " .. t) end
    local n = #value
    if n > 0 then
        local parts = {}
        for i = 1, n do parts[i] = jsonEncode(value[i]) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local parts = {}
    for k, v in pairs(value) do
        parts[#parts + 1] = jsonEncode(tostring(k)) .. ":" .. jsonEncode(v)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function jsonDecode(input)
    local i = 1
    local parse_value
    local function peek() return input:sub(i, i) end
    local function skip()
        while input:sub(i, i):match("%s") do i = i + 1 end
    end
    local function parse_string()
        i = i + 1
        local out = {}
        while true do
            local c = input:sub(i, i)
            if c == "" then error("bad string") end
            if c == '"' then
                i = i + 1
                return table.concat(out)
            end
            if c == "\\" then
                out[#out + 1] = input:sub(i + 1, i + 1)
                i = i + 2
            else
                out[#out + 1] = c
                i = i + 1
            end
        end
    end
    local function parse_object()
        i = i + 1
        local obj = {}
        skip()
        if peek() == "}" then
            i = i + 1
            return obj
        end
        while true do
            skip()
            local key = parse_string()
            skip()
            assert(peek() == ":")
            i = i + 1
            obj[key] = parse_value()
            skip()
            local c = peek()
            if c == "}" then
                i = i + 1
                return obj
            end
            assert(c == ",")
            i = i + 1
        end
    end
    local function parse_array()
        i = i + 1
        local arr = {}
        skip()
        if peek() == "]" then
            i = i + 1
            return arr
        end
        while true do
            arr[#arr + 1] = parse_value()
            skip()
            local c = peek()
            if c == "]" then
                i = i + 1
                return arr
            end
            assert(c == ",")
            i = i + 1
        end
    end
    parse_value = function()
        skip()
        local c = peek()
        if c == '"' then return parse_string() end
        if c == "{" then return parse_object() end
        if c == "[" then return parse_array() end
        if input:sub(i, i + 3) == "true" then
            i = i + 4
            return true
        end
        if input:sub(i, i + 4) == "false" then
            i = i + 5
            return false
        end
        if input:sub(i, i + 3) == "null" then
            i = i + 4
            return nil
        end
        local s, e = input:find("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
        local n = tonumber(input:sub(s, e))
        i = e + 1
        return n
    end
    return parse_value()
end

package.preload["utils.json"] = function()
    return { encode = jsonEncode, decode = jsonDecode }
end
package.loaded["utils.json"] = nil

local util = {
    pending = "",
    alive = false,
    run = function()
        return false, "fork failed"
    end,
}
local real_c = ffi.C
local child_exits = {}
ffi.C = setmetatable({
    WNOHANG = 1, EINTR = 4,
    _exit = function(code) child_exits[#child_exits + 1] = code end,
    waitpid = function(pid, status)
        if util.wait_errno then
            ffi.errno(util.wait_errno)
            return -1
        end
        if util.alive then return 0 end
        status[0] = util.exit_status or 0
        if util.on_collect then util.on_collect() end
        return pid
    end,
}, { __index = real_c })
package.preload["ffi/util"] = function()
    return {
        runInSubProcess = function(...)
            return util.run(...)
        end,
        isSubProcessDone = function()
            return not util.alive
        end,
        getNonBlockingReadSize = function()
            return #util.pending
        end,
        terminateSubProcess = function()
            util.alive = false
        end,
    }
end
package.loaded["ffi/util"] = nil

package.preload["ffi/posix"] = function()
    return {
        strerror = function() return "No child processes" end,
        read = function(_, buffer, size)
            local n = math.min(#util.pending, size)
            if n > 0 then
                ffi.copy(buffer, util.pending, n)
                util.pending = util.pending:sub(n + 1)
            end
            return n
        end,
    }
end
package.loaded["ffi/posix"] = nil

local zmq_inserts = 0
local UIManager = require("ui/uimanager")
local insertZMQ = UIManager.insertZMQ
function UIManager:insertZMQ(...)
    zmq_inserts = zmq_inserts + 1
    return insertZMQ(self, ...)
end

-- 回调是插件自己的调度入口：抛错经 ui/guard 报告（弹错误页），不是只记一行日志。
local guarded = {}
package.loaded["ui.guard"] = {
    call = function(label, fn, ...)
        local ok, err = pcall(fn, ...)
        if not ok then guarded[#guarded + 1] = label .. ": " .. tostring(err) end
    end,
}
package.loaded["workers.job"] = nil
local Job = require("workers.job")
local Protocol = require("workers.protocol")
Assert.is_false(Job.inSubProcess())

Assert.errors(function()
    Job.run(function() end, { name = "test.kind" })
end, "kind must be")

local failed
local job = Job.run(function() end, {
    name = "test.fork",
    kind = "light",
    on_failed = function(err) failed = err end,
})
Assert.eq(job.state, "failed")
Assert.eq(job.error, "fork failed")
Assert.eq(failed, "fork failed")
Assert.eq(zmq_inserts, 0)

util.alive = false
util.pending = Protocol.encode({ type = "done", result = { files = 10 } })
util.run = function()
    return 42, 4095
end

local result
local done_job = Job.run(function() end, {
    name = "test.poll",
    kind = "light",
    on_done = function(value) result = value end,
})
Assert.eq(zmq_inserts, 0)
Assert.eq(done_job.state, "running")
Assert.eq(done_job.pid, 42)
Stubs.flush()
Assert.eq(zmq_inserts, 0)
Assert.eq(done_job.state, "done")
Assert.eq(result.files, 10)
Assert.is_nil(done_job.poll_fn)

-- 子进程 progress 帧按序转给 on_progress，之后 done 照常收尾。
util.alive = false
util.pending = Protocol.encode({ type = "progress", value = 3 })
    .. Protocol.encode({ type = "progress", value = 7 })
    .. Protocol.encode({ type = "done", result = { files = 1 } })
local seen_progress = {}
local progress_job = Job.run(function() end, {
    name = "test.progress",
    kind = "light",
    on_progress = function(value) seen_progress[#seen_progress + 1] = value end,
})
Stubs.flush()
Assert.eq(progress_job.state, "done")
Assert.eq(seen_progress[1], 3)
Assert.eq(seen_progress[2], 7)
Assert.len(seen_progress, 2)

util.alive = true
util.pending = Protocol.encode({ type = "done", result = { files = 9 } })
local cancelled_seen
local live = Job.run(function() end, {
    name = "test.cancel",
    kind = "heavy",
    on_cancelled = function() cancelled_seen = true end,
    on_done = function() error("cancel should not complete") end,
})
Assert.eq(zmq_inserts, 0)
live:cancel()
Assert.eq(live.state, "cancelled")
Assert.is_true(cancelled_seen)
Assert.is_nil(live.poll_fn)
Stubs.flush()
Assert.eq(live.state, "cancelled")

local instant_value
local instant_progress
local instant = Job.run(function(progress)
    progress(5)
    return 42
end, {
    name = "test.instant",
    kind = "instant",
    on_done = function(value) instant_value = value end,
    on_progress = function(value) instant_progress = value end,
})
Assert.eq(instant.state, "queued")
Assert.is_nil(instant.pid)
Stubs.flush()
Assert.eq(instant_value, 42)
Assert.eq(instant_progress, 5)
Assert.eq(instant.state, "done")

local called = false
local instant_cancelled
local cancelled = Job.run(function() called = true end, {
    name = "test.instant.cancel",
    kind = "instant",
    on_cancelled = function() instant_cancelled = true end,
    on_done = function() error("instant cancel should not complete") end,
})
cancelled:cancel()
Assert.is_true(cancelled.settled)
Assert.eq(cancelled.state, "cancelled")
Assert.is_true(instant_cancelled)
Assert.is_nil(cancelled.poll_fn)
Stubs.flush()
Assert.is_false(called)
Assert.eq(cancelled.state, "cancelled")

local instant_failed = Job.run(function() error("boom") end, {
    name = "test.instant.fail",
    kind = "instant",
})
Stubs.flush()
Assert.eq(instant_failed.state, "failed")
Assert.matches(instant_failed.error, "boom")

-- on_done 抛错：任务仍结算为 done（槽位释放），错误经 guard 报告而非吞掉。
guarded = {}
local bad_done = Job.run(function() return 1 end, {
    name = "test.instant.baddone",
    kind = "instant",
    on_done = function() error("done handler boom", 0) end,
})
Stubs.flush()
Assert.eq(bad_done.state, "done")
Assert.len(guarded, 1)
Assert.eq(guarded[1], "job test.instant.baddone on_done: done handler boom")

local System = require("workers.system")
local slots = System:concurrency()
Assert.is_true(slots >= 1)
Assert.is_true(slots <= 20)

function System:concurrency() return 1 end
util.alive = false
util.pending = Protocol.encode({ type = "done", result = { n = 1 } })
local first = Job.run(function() end, {
    name = "test.slot.a",
    kind = "light",
})
local second = Job.run(function() end, {
    name = "test.slot.b",
    kind = "light",
})
Assert.eq(first.state, "running")
Assert.eq(second.state, "queued")
second:cancel()
Assert.eq(second.state, "cancelled")
Stubs.flush()
Assert.eq(first.state, "done")
Assert.eq(second.state, "cancelled")

-- 同样的「没有结果」必须区分信号、退出码和状态已被别处回收，不能一律猜 OOM。
for _idx, case in ipairs({
    { status = 9, expected = "signal=9" },
    { status = 11, expected = "signal=11" },
    { status = 7 * 256, expected = "exit=7" },
    { status = 0, expected = "exit=0" },
    { errno = 10, expected = "job waitpid failed: No child processes" },
}) do
    util.pending, util.alive = "", false
    util.exit_status, util.wait_errno = case.status, case.errno
    local missing = Job.run(function() end, { name = "test.no-result", kind = "light" })
    Stubs.flush()
    Assert.eq(missing.state, "failed")
    Assert.matches(missing.error, case.expected)
    Assert.matches(warnings[#warnings], case.expected)
end
util.wait_errno, util.exit_status = 4, nil
local interrupted = Job.run(function() end, { name = "test.wait-interrupted", kind = "light" })
interrupted:_poll()
Assert.is_false(interrupted.settled, "waitpid 被信号打断不等于子进程退出")
util.wait_errno = nil
Stubs.flush()
Assert.eq(interrupted.state, "failed")
Assert.eq(interrupted.exit_status, "exit=0")

-- 第一次读管道后到 waitpid 之间完成：补读得到 done 就结束，不能再误报无结果退出。
util.pending, util.alive = "", false
util.on_collect = function()
    util.pending = Protocol.encode({ type = "done", result = { n = 2 } })
end
local warnings_before = #warnings
local raced = Job.run(function() end, { name = "test.exit-race", kind = "light" })
Stubs.flush()
Assert.eq(raced.state, "done")
Assert.eq(#warnings, warnings_before)
util.on_collect = nil

-- fork 子进程先瘦身再跑 worker；同一进程里的假 child 会把 in_child 留下，测完要拨回去。
local Posix = require("ffi/posix")
local slim_order = {}
local slim_keep = {}
package.loaded["workers.slim"] = {
    afterFork = function(keep_images)
        slim_order[#slim_order + 1] = "slim"
        slim_keep[#slim_keep + 1] = keep_images
    end,
}
Posix.write = function(_, buffer, size)
    util.pending = util.pending .. require("ffi").string(buffer, size)
    return size
end
util.alive = false
util.pending = ""
util.run = function(func)
    func(99, 7)
    Assert.eq(child_exits[#child_exits], 0, "子进程跑完必须自己 _exit，不能把调用栈带回主循环")
    return 99, 8
end
local slim_result
local slimmed = Job.run(function()
    slim_order[#slim_order + 1] = "worker"
    Assert.is_true(Job.inSubProcess())
    return { ok = true }
end, {
    name = "test.slim",
    kind = "light",
    on_done = function(value) slim_result = value end,
})
Stubs.flush()
Assert.eq(slim_order[1], "slim")
Assert.eq(slim_order[2], "worker")
Assert.len(slim_order, 2)
Assert.eq(slimmed.state, "done")
Assert.is_true(slim_result.ok)
Assert.is_false(slim_keep[1], "默认瘦身丢掉封面缓存")

util.pending = ""
local kept = Job.run(function() return { ok = true } end, {
    name = "test.keep-images",
    kind = "light",
    keep_images = true,
    on_done = function() end,
})
Stubs.flush()
Assert.eq(kept.state, "done")
Assert.is_true(slim_keep[2], "keep_images 传到子进程瘦身")

-- 瘦身异常必须记录，但不能把用户任务一起判失败。
package.loaded["workers.slim"].afterFork = function() error("slim release failed") end
util.pending = ""
local warning_count = #warnings
local fallback_result
local fallback = Job.run(function() return { ok = true } end, {
    name = "test.slim-failed",
    kind = "light",
    on_done = function(value) fallback_result = value end,
})
Stubs.flush()
Assert.eq(fallback.state, "done")
Assert.is_true(fallback_result.ok)
Assert.eq(#warnings, warning_count + 1)
Assert.matches(warnings[#warnings], "book.worker slim failed")
Assert.matches(warnings[#warnings], "slim release failed")

local in_fn = Job.inSubProcess
for i = 1, 8 do
    local name = debug.getupvalue(in_fn, i)
    if name == "in_child" then
        debug.setupvalue(in_fn, i, false)
        break
    end
end
Assert.is_false(Job.inSubProcess())
package.loaded["workers.slim"] = nil

-- idle_timeout：收到 progress 时重置超时定时器，不传 idle_timeout 时保持墙钟超时不动。
do
    local ui = require("ui/uimanager")
    local unscheduled, scheduled = {}, {}
    local orig_unschedule, orig_schedule = ui.unschedule, ui.scheduleIn
    ui.unschedule = function(self_, fn)
        unscheduled[#unscheduled + 1] = fn
        return orig_unschedule(self_, fn)
    end
    ui.scheduleIn = function(self_, sec, fn)
        scheduled[#scheduled + 1] = { sec = sec, fn = fn }
        return orig_schedule(self_, sec, fn)
    end
    util.run = function() return 99, 8 end
    util.alive = true
    util.pending = ""
    local got_prog
    local idle_job = Job.run(function() end, {
        name = "test.idle-timeout",
        kind = "light",
        timeout = 30,
        idle_timeout = true,
        on_progress = function(v) got_prog = v end,
    })
    local first_timeout_fn = idle_job.timeout_fn
    Assert.not_nil(first_timeout_fn)
    idle_job:_dispatch({ type = "progress", value = 123 })
    Assert.eq(got_prog, 123)
    Assert.eq(unscheduled[1], first_timeout_fn, "progress 必须先取消旧超时")
    Assert.is_true(idle_job.timeout_fn ~= first_timeout_fn, "progress 必须重排新超时")
    Assert.eq(scheduled[#scheduled].sec, 30)
    idle_job:cancel()

    -- 普通 timeout（无 idle_timeout）：progress 不重排超时。
    unscheduled = {}
    local wall_job = Job.run(function() end, {
        name = "test.wall-timeout",
        kind = "light",
        timeout = 30,
    })
    local wall_timeout_fn = wall_job.timeout_fn
    wall_job:_dispatch({ type = "progress", value = 456 })
    Assert.len(unscheduled, 0, "未开 idle_timeout 时 progress 不动超时")
    Assert.eq(wall_job.timeout_fn, wall_timeout_fn)
    wall_job:cancel()

    ui.unschedule, ui.scheduleIn = orig_unschedule, orig_schedule
    Stubs.flush()
end

ffi.C = real_c
