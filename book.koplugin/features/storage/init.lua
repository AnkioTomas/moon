--[[--
存储告急提醒：桌面打开后，数据目录所在分区可用空间低于 500MB 就弹一次窗（每个进程一次）。

封面缓存、书库与日志都落在数据目录；分区写满后 sqlite 写入会报 disk is full，所以要在写满之前告诉用户。

cvm 崩溃转储自动清理：桌面打开后加 1 分钟定时器，到点在子进程里直接删掉
用户存储根与 documents 顶层已知命名的 cvm 崩溃转储（开关 `features.storage` 的
crash_auto_clean，默认开；每个进程只清一次，删掉了才弹 Toast）。

@module koplugin.book.features.storage
--]]

require("l10n").apply()

local _ = require("gettext")
local T = require("ffi/util").template

local Storage = {
    LOW_BYTES = 500 * 1024 * 1024,
    _warned = false,
    _dumps_auto_done = false,
}

local AUTO_CLEAN_DELAY = 60

--- 数据目录所在分区用量；取不到返回 nil。
---@return { total: number, used: number, available: number }|nil
function Storage.disk()
    return require("utils.fs").disk(require("datastorage"):getDataDir())
end

--- 可用空间不足时弹窗；取不到空间（df 失败）不提醒。
---@return boolean shown
function Storage.check()
    if Storage._warned then return false end
    local disk = Storage.disk()
    local available = disk and disk.available
    if not available or available >= Storage.LOW_BYTES then return false end
    Storage._warned = true
    require("ui.themes.widgets.confirm"):new{
        title = _("存储空间不足"),
        text = T(_("设备可用存储空间只剩 %1 MB，继续使用可能导致书库写入失败。请清理不用的书籍或缓存。"),
            math.floor(available / 1024 / 1024)),
        ok_text = _("知道了"),
        cancel_text = _("忽略"),
    }:show()
    return true
end

--- 自动清理 cvm 崩溃转储：桌面打开 1 分钟后在子进程里直接删，不列文件、不要确认、
--- 也不提醒用户（只记日志）。开关关闭、非 Kindle（没有扫描根）或本进程已清过时不动。
function Storage.autoCleanDumps()
    if Storage._dumps_auto_done then return false end
    local Dumps = require("features.storage.dumps")
    if #Dumps.autoRoots() == 0 then return false end
    local cfg = require("utils.settings").get("features.storage")
    if cfg.crash_auto_clean == false then return false end
    Storage._dumps_auto_done = true
    require("ui/uimanager"):scheduleIn(AUTO_CLEAN_DELAY, function()
        Dumps.autoCleanAsync(function(result)
            if result and result.removed > 0 then
                require("utils.log").info("book storage dumps auto-cleaned",
                    result.removed, result.bytes)
            end
        end)
    end)
    return true
end

-- 扩展点登记（features 加载器 require 本模块时执行一次；见 utils/extension.lua）。
require("utils.extension").add("desktop.opened", function()
    Storage.check()
    Storage.autoCleanDumps()
end)

return Storage
