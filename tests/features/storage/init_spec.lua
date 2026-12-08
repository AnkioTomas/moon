--[[--
storage：可用空间低于 500MB 才弹窗，每个进程只弹一次，取不到空间不弹。
@module tests.features.storage.init_spec
--]]

local Assert = require("support.assert")
local Stubs = require("support.stubs")
local Themed = require("support.theme_stubs")

Stubs.install()
Themed.install()

local available = 100 * 1024 * 1024
-- df 返回 total, free[, available]；旧 KOReader 没有第三个值
local free
local base = require("ffi/util")
package.loaded["ffi/util"] = { template = base.template,
    df = function() return available and 1e10 or nil, free or available, free and available or nil end }
package.loaded["datastorage"] = { getDataDir = function() return "/tmp" end }

local Storage = require("features.storage")

available = 600 * 1024 * 1024
Assert.eq(Storage.check(), false, "空间充足不弹")
Assert.eq(#Themed.made, 0)

available = nil
Assert.eq(Storage.check(), false, "df 失败不弹")

available = 100 * 1024 * 1024
Assert.eq(Storage.check(), true)
Assert.eq(Themed.last("confirm").shown, true)
Assert.matches(Themed.last("confirm").text, "100 MB")

Assert.eq(Storage.check(), false, "同一进程只弹一次")

Assert.eq(Storage.disk().available, 100 * 1024 * 1024, "没有 available 时取 free")
free = 7
Assert.eq(Storage.disk().available, 100 * 1024 * 1024)
Assert.eq(Storage.disk().used, 1e10 - 7)

-- —— autoCleanDumps：桌面打开后 1 分钟定时器 + 开关 + 每进程一次 ——
local scheduled, storage_cfg, auto_roots, last_auto_cb = {}, {}, { "/mnt/us" }, nil
package.loaded["ui/uimanager"] = {
    scheduleIn = function(_self, delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn } end,
}
package.loaded["features.storage.dumps"] = {
    autoRoots = function() return auto_roots end,
    autoCleanAsync = function(cb)
        last_auto_cb = cb
        return { cancel = function() end }
    end,
}
package.loaded["utils.settings"] = {
    get = function() return storage_cfg end,
    save = function() end,
}
local log_lines = {}
package.loaded["utils.log"] = {
    info = function(...)
        local parts = {}
        for _i, v in ipairs({ ... }) do parts[#parts + 1] = tostring(v) end
        log_lines[#log_lines + 1] = table.concat(parts, " ")
    end,
}

-- 开关关闭：不排定时器。
storage_cfg.crash_auto_clean = false
Assert.eq(Storage.autoCleanDumps(), false)
Assert.eq(#scheduled, 0)

-- 没有扫描根（非 Kindle）：不排定时器。
storage_cfg.crash_auto_clean = nil
auto_roots = {}
Assert.eq(Storage.autoCleanDumps(), false)
Assert.eq(#scheduled, 0)

-- 默认开：排 60 秒定时器；到点清理，删掉了才弹 Toast；本进程只清一次。
auto_roots = { "/mnt/us" }
Assert.eq(Storage.autoCleanDumps(), true)
Assert.eq(#scheduled, 1)
Assert.eq(scheduled[1].delay, 60)
scheduled[1].fn()
Assert.not_nil(last_auto_cb)
last_auto_cb({ removed = 2, bytes = 3 * 1024 * 1024 })
Assert.eq(#log_lines, 1, "清掉了才记日志")
Assert.matches(log_lines[1], "2 3145728")
Assert.is_nil(Themed.last("toast"), "不提醒用户，没有 Toast")
Assert.eq(Storage.autoCleanDumps(), false, "同一进程只清一次")

-- 没删掉任何东西：不记日志。
log_lines = {}
Storage._dumps_auto_done = false
last_auto_cb = nil
scheduled = {}
Storage.autoCleanDumps()
scheduled[1].fn()
last_auto_cb({ removed = 0, bytes = 0 })
Assert.eq(#log_lines, 0)
-- 清理失败（result=nil）也不记。
Storage._dumps_auto_done = false
last_auto_cb = nil
scheduled = {}
Storage.autoCleanDumps()
scheduled[1].fn()
last_auto_cb(nil)
Assert.eq(#log_lines, 0)
