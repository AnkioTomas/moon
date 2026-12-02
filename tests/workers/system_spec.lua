--[[-- workers.system：按自身 concurrency 限流，排队任务等槽位。 --]]

local Assert = require("support.assert")
local Stubs = require("support.stubs")
local ffi = require("ffi")
pcall(function()
    ffi.cdef("int close(int);")
end)

Stubs.install()

package.preload["utils.log"] = function()
    return {
        dbg = function() end,
        warn = function() end,
        flushSync = function() end,
    }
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
    if #value > 0 then
        local parts = {}
        for i = 1, #value do parts[i] = jsonEncode(value[i]) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local parts = {}
    for k, v in pairs(value) do
        parts[#parts + 1] = jsonEncode(tostring(k)) .. ":" .. jsonEncode(v)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

package.preload["json"] = function()
    return {
        encode = jsonEncode,
        decode = function(s)
            if type(s) == "string" and s:find('"type":"done"', 1, true) then
                return { type = "done", result = { ok = true } }
            end
            return {}
        end,
    }
end
package.loaded["json"] = nil

local util = {
    pending = "",
    alive = true,
    run = function()
        -- Job 收尾会真的 close(read_fd)：用必然未打开的号，别关掉 runner 进程里的真实 fd
        return 7, 4095
    end,
}
package.preload["ffi/util"] = function()
    return {
        runInSubProcess = function()
            return util.run()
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

local Job = require("workers.job")
local System = require("workers.system")
local Protocol = require("workers.protocol")

local prompts = {}
package.loaded["utils.mem"] = { promptInsufficient = function(o) prompts[#prompts + 1] = o end }

-- 低于余量不 fork：19MB 是这次日志里子进程被 SIGKILL 的水位
local saved_mem = System.memAvailableMB
System.memAvailableMB = function() return 14 end
Assert.eq(System:concurrency(), 0)
local refused = Job.run(function() return "nope" end, {
    name = "sys.oom",
    kind = "medium",
})
Assert.eq(refused.state, "failed")
Assert.matches(refused.error, "memory insufficient")
Assert.matches(refused.error, "avail=14MB")
Stubs.flush()
Assert.len(prompts, 1)
Assert.eq(prompts[1].available, 14 * 1048576)
System.memAvailableMB = function() return 40 end
Assert.eq(System:concurrency(), 1)
System.memAvailableMB = function() return 60 end
Assert.eq(System:concurrency(), 1)
System.memAvailableMB = function() return nil end
Assert.eq(System:concurrency(), 4)
System.memAvailableMB = saved_mem

-- 没有 MemAvailable 的老内核：MemFree 11MB + Buffers 25MB + (Cached 51 - Mapped 12 - Shmem 12)MB ≈ 62.7MB
local real_open = io.open
io.open = function(path, mode)
    if path ~= "/proc/meminfo" then return real_open(path, mode) end
    local body = "MemFree: 11296 kB\nBuffers: 25520 kB\nCached: 51572 kB\nMapped: 12236 kB\nShmem: 11988 kB\n"
    return { lines = function() return body:gmatch("[^\n]+") end, close = function() end }
end
Assert.is_true(math.abs(System:memAvailableMB() - 62.66) < 0.1)
io.open = real_open

function System:concurrency() return 1 end
util.alive = false
util.pending = Protocol.encode({ type = "done", result = { ok = true } })
local a = Job.run(function() end, { name = "sys.a", kind = "medium" })
local b = Job.run(function() end, { name = "sys.b", kind = "medium" })
Assert.eq(a.state, "running")
Assert.eq(b.state, "queued")
b:cancel()
Stubs.flush()
Assert.eq(a.state, "done")
Assert.eq(b.state, "cancelled")
