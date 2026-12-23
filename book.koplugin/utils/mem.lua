--[[--
可用内存、重书提醒阈值，以及费内存步骤的预检。

开书 / KFX 转换峰值常到文件体积的数倍。提醒阈值 = clamp(可用内存/4, 8MB, 40MB)；
读不到 MemAvailable 时回退 20MB（与历史 BIG_BOOK_BYTES 一致）。
字体/样式「重书」降级仍用 reader.prefs.BIG_BOOK_BYTES，不跟瞬时可用内存晃。

预检（canAfford）：把步骤峰值估算和 util.calcFreeMem（已按 85% 打折）比较，
不够就拒绝开跑，避免 Kindle PaperWhite 2 这类 256MB 设备在转码/解包中被 SIGKILL。
读不到可用内存（非 Linux / 模拟器）不拦截。

crengine 四块解压缓存的上限 = 12.5MB × cre_storage_size_factor（DOC_BUFFER_SIZE = 10MB）。
KOReader 未设置时默认 40，上限约 500MB。512MB 的 PaperWhite 5 开大书会把缓存顶满，
OOM 杀掉系统进程，表现为整机重启；重启后缓存清空，所以「现在又能看」。
用户没设过这项时，按物理内存的 1/4 与可用内存的 1/2 中较小者选系数（夹在 2～39），并在 cacheInit 当次生效后删掉，
不写进设置文件。用户设过的值一律不动。

Kindle 启动模式复用官方环境变量 STOP_FRAMEWORK（koreader.sh --framework_stop）。

KOReader 的高内存警报看的是 RSS（含字体文件映射）。PaperWhite 2 上一打开中文书就过 100MB，
再开着「阅读中自动重启」就会每几分钟 quit(85)。可用内存还高于 workers.system 的余量时，
把这次检查的阈值临时抬高，警报和重启都不触发；真的低于余量时仍走 KOReader 原逻辑。

@module koplugin.book.utils.mem
--]]

local Mem = {}

local MB = 1024 * 1024
local FALLBACK = 20 * MB
local FLOOR = 8 * MB
local CEIL = 40 * MB
--- 估算误差与进程余量。calcFreeMem 已留 15%，这里再垫一截，避免刚好卡线仍被杀。
local HEADROOM = 4 * MB
--- Woff.toSfnt 用 inflate.stream 的 64KB 分块写盘（已核对 utils.inflate.CHUNK）。
local WOFF_INFLATE_CHUNK = 65536
--- crengine 四块解压缓存在 factor=1 时的合计（2.5+4.5+4.5+1 MB）。
local CRE_CACHE_BASE = 13107200
local CRE_FACTOR_MIN = 2
--- KOReader credocument.lua 的默认值。算出来 ≥40 就不必改。
local CRE_FACTOR_DEFAULT = 40

Mem.INSUFFICIENT = "memory insufficient"

--- calcFreeMem 的两个返回值：可用（已打折）、物理总量。非 Linux 为 nil, nil。
---@return number|nil available
---@return number|nil total
local function memInfo()
    local util = require("util")
    local calc = util and util.calcFreeMem
    if type(calc) ~= "function" then return nil, nil end
    local available, total = calc()
    if type(available) ~= "number" or available <= 0 then available = nil end
    if type(total) ~= "number" or total <= 0 then total = nil end
    return available, total
end

--- 当前大致可用字节（KOReader util.calcFreeMem，已留 85% 余量）；非 Linux（读不到 /proc/meminfo）为 nil。
---@return number|nil
function Mem.availableBytes()
    return (memInfo())
end

--- 物理内存字节数（MemTotal，不打折）。读不到为 nil。
---@return number|nil
function Mem.totalBytes()
    return (select(2, memInfo()))
end

--- 未设置 cre_storage_size_factor 时该用的系数。
--- 缓存上限取物理内存的 1/4 与当前可用内存的 1/2 中较小者，再换成系数
--- （PW3 总量 503MB 却常只剩 50MB 可用，整本重排会把缓存撑到 OOM）。≥ KOReader 默认 40 时返回 nil。
---@param total_bytes number|nil
---@param avail_bytes number|nil 读不到时只按物理内存算
---@return number|nil
function Mem.creStorageFactor(total_bytes, avail_bytes)
    total_bytes = tonumber(total_bytes)
    if not total_bytes or total_bytes <= 0 then return nil end
    local cap = math.floor(total_bytes / 4)
    avail_bytes = tonumber(avail_bytes)
    if avail_bytes and avail_bytes > 0 then cap = math.min(cap, math.floor(avail_bytes / 2)) end
    local factor = math.floor(cap / CRE_CACHE_BASE)
    if factor < CRE_FACTOR_MIN then return CRE_FACTOR_MIN end
    if factor >= CRE_FACTOR_DEFAULT then return nil end
    return factor
end

--- 首次打开 / KFX 转换前的确认阈值（字节）。
---@return number
function Mem.warnThresholdBytes()
    local free = Mem.availableBytes()
    if not free then return FALLBACK end
    local q = math.floor(free / 4)
    if q < FLOOR then return FLOOR end
    if q > CEIL then return CEIL end
    return q
end

--- 文件是否达到提醒阈值。
---@param size number|nil
---@return boolean
function Mem.isHeavy(size)
    return (tonumber(size) or 0) >= Mem.warnThresholdBytes()
end

--- 展示用整数 MB（向上取整到至少 1，避免「0 MB」）。
---@param bytes number|nil
---@return number|nil
function Mem.mb(bytes)
    bytes = tonumber(bytes)
    if not bytes or bytes < 0 then return nil end
    return math.max(1, math.floor(bytes / MB + 0.5))
end

--- Kindle 当前启动模式。复用 koreader.sh 的 STOP_FRAMEWORK（--framework_stop 时为 "yes"）。
--- no-framework：已关掉 Kindle 系统界面；framework：框架仍在跑；not-applicable：非 Kindle。
---@return string "no-framework"|"framework"|"not-applicable"
function Mem.startupMode()
    if os.getenv("STOP_FRAMEWORK") == "yes" then
        return "no-framework"
    end
    return require("device"):isKindle() and "framework" or "not-applicable"
end

--- 以 no-framework 重启能否腾出 Kindle 系统界面占用的内存。
---@return boolean
function Mem.canOfferNoFramework()
    return Mem.startupMode() == "framework"
end

--- WOFF→sfnt 峰值估算（字节）。
--- 已核对：Woff.toSfnt 先 read("*a") 整份源文件，再按表分块 inflate 写盘（块 64KB），
--- sfnt 不整份留在内存。峰值 ≈ 源文件 + 64KB，不再是旧注释里的「源文件 + 2×最大表」。
---@param woff_bytes number|nil
---@return number
function Mem.estimateWoffToSfnt(woff_bytes)
    return (tonumber(woff_bytes) or 0) + WOFF_INFLATE_CHUNK
end

--- 预检：needed 为步骤峰值增量。不够则返回统一的 memory insufficient 错误串。
---@param needed number|nil
---@return boolean ok
---@return string|nil err
---@return table detail { needed: number, available: number|nil, unknown: boolean|nil }
function Mem.canAfford(needed)
    needed = math.max(0, tonumber(needed) or 0)
    local available = Mem.availableBytes()
    local budget = needed > 0 and (needed + HEADROOM) or 0
    local detail = { needed = budget, available = available }
    if budget <= 0 then return true, nil, detail end
    if not available then
        detail.unknown = true
        return true, nil, detail
    end
    if available >= budget then return true, nil, detail end
    local err = string.format("%s need=%sMB avail=%sMB",
        Mem.INSUFFICIENT, tostring(Mem.mb(budget)), tostring(Mem.mb(available)))
    return false, err, detail
end

---@param err any
---@return boolean
function Mem.isInsufficient(err)
    return type(err) == "string" and err:find(Mem.INSUFFICIENT, 1, true) ~= nil
end

--- 外部书源插件 API（勿因主仓无调用而删除）：微信读书 chapter.lua 的解包预检弹窗用。
--- 章节解包预检弹窗里的操作名。文案在核心词典，书源不要再 require("gettext")。
---@return string
function Mem.chapterUnpackWhat()
    return require("gettext")("章节解包")
end

--- 内存不够：warn 日志（立刻落盘）并弹确认框。
--- Kindle 且框架仍在跑时，提供「以 no-framework 模式重启」；否则只告知无法继续。
--- 须在 UI 线程调用（不要在 Job 子进程里弹窗）。
---@param opts { what: string, needed: number, available: number|nil, id?: any, dest?: any }
function Mem.promptInsufficient(opts)
    opts = opts or {}
    local logger = require("utils.log")
    local what = opts.what or ""
    local need_mb = Mem.mb(opts.needed) or "?"
    local avail_mb = Mem.mb(opts.available) or "?"
    local mode = Mem.startupMode()
    local parts = {
        "book.mem insufficient", what,
        "need=" .. tostring(need_mb) .. "MB",
        "avail=" .. tostring(avail_mb) .. "MB",
        "startup_mode=" .. mode,
    }
    if opts.id then parts[#parts + 1] = "id=" .. tostring(opts.id) end
    if opts.dest then parts[#parts + 1] = "dest=" .. tostring(opts.dest) end
    logger.warn(unpack(parts))
    logger.flushSync()

    local _ = require("gettext")
    local T = require("ffi/util").template
    local offer = Mem.canOfferNoFramework()
    local text
    if offer then
        text = T(_("当前可用运行内存约 %1 MB，完成「%2」大约需要 %3 MB，继续的话可能被系统强制结束。可以用 no-framework 模式重启（关闭 Kindle 系统界面以腾出运行内存），然后再试一次。"),
            avail_mb, what, need_mb)
    else
        text = T(_("当前可用运行内存约 %1 MB，完成「%2」大约需要 %3 MB，运行内存不足，无法继续。"),
            avail_mb, what, need_mb)
    end
    local confirm = {
        text = text,
        ok_text = offer and _("以 no-framework 重启") or _("确定"),
        cancel_text = offer and _("取消") or _("关闭"),
    }
    if offer then
        confirm.ok_callback = function() require("utils.restart").noFramework() end
    end
    require("ui.themes.widgets.confirm"):new(confirm):show()
end

--- 可用内存仍高于 fork 余量时，RSS 超阈值是字体映射，不是快被杀掉。
--- 读不到 MemAvailable 时不拦截。
---@param available_mb number|nil
---@return boolean
function Mem.rssRestartIsFalseAlarm(available_mb)
    if type(available_mb) ~= "number" then return false end
    return available_mb >= require("workers.system").RESERVE_MB
end

--- 包住 ReaderDeviceStatus.checkHighMemoryUsage（FM / Reader 各一份，只包一次）。
--- 原函数用 self.memory_threshold 做判断，并在末尾自己预约下一次。假警报时临时抬高阈值再调它。
---@param ds table|nil
function Mem.guardDeviceStatus(ds)
    if type(ds) ~= "table" or ds._moon_rss_guard or type(ds.checkHighMemoryUsage) ~= "function" then
        return
    end
    ds._moon_rss_guard = true
    local orig = ds.checkHighMemoryUsage
    ds.checkHighMemoryUsage = function(sync)
        local saved
        if Mem.rssRestartIsFalseAlarm(require("workers.system"):memAvailableMB()) then
            saved = ds.memory_threshold
            ds.memory_threshold = 1e9
        end
        local ok, err = pcall(orig, sync)
        if saved ~= nil then ds.memory_threshold = saved end
        if not ok then error(err, 0) end
    end
end

local cre_cache_limited = false

--- 第一次初始化 crengine 缓存前套上按物理内存算出的系数。
--- 只包 CreDocument.cacheInit：用户设置优先；没设过的，本次调用临时写入再删掉，不落盘。
function Mem.limitCreCache()
    if cre_cache_limited then return end
    cre_cache_limited = true
    local settings = rawget(_G, "G_reader_settings")
    if type(settings) ~= "table" or type(settings.has) ~= "function" then return end
    local factor = Mem.creStorageFactor(Mem.totalBytes(), Mem.availableBytes())
    if not factor then return end
    local CreDocument = require("document/credocument")
    local orig = CreDocument.cacheInit
    if type(orig) ~= "function" then return end
    local Log = require("utils.log")
    Log.info("book.mem cre cache factor", factor, "total=" .. tostring(Mem.mb(Mem.totalBytes())) .. "MB")
    CreDocument.cacheInit = function(...)
        if settings:has("cre_storage_size_factor") then return orig(...) end
        settings:saveSetting("cre_storage_size_factor", factor)
        local ok, err = pcall(orig, ...)
        settings:delSetting("cre_storage_size_factor")
        if not ok then error(err, 0) end
    end
end

return Mem
