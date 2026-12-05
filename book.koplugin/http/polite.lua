--[[--
逐本请求的礼貌执行器：书架同步后给每本书补详情这类「一本一请求」的循环共用。

站点风控看的是频率，所以三件事一律由这里管，不让各源各写一遍：
  1. 每轮最多发 max 个请求，剩下的留给下次同步接着补（调用方的 skip 要能认出「已经补过」的）；
  2. 两个请求之间隔 gap 秒（本地跳过的不算请求，不等）；
  3. fetch 报告被站点拦了（is_blocked(err) 为真，通常是 HTTP 403 / 429）就立刻停，
     并在 cooldown 秒内整体不再发起，状态落在 settings/<id>.lua 的 fetch_blocked_until。

@module koplugin.book.http.polite
--]]

local Polite = {}

Polite.DEFAULT_MAX = 12
Polite.DEFAULT_GAP = 2
Polite.DEFAULT_COOLDOWN = 3600

---@class PoliteOpts
---@field source_id string
---@field items table[]
---@field skip fun(item: table): boolean|nil 不用请求的条目（已有数据、已知失效）
---@field fetch fun(item: table, done: fun(err: any)): { cancel: fun() }|nil 发一个请求，完成时调 done（成功传 nil）
---@field is_blocked fun(err: any): boolean|nil 这个错误是不是站点拦截
---@field on_done fun()
---@field max integer|nil
---@field gap number|nil
---@field cooldown integer|nil

--- 距离解除拦截还有几秒；没被拦返回 0。
---@param source_id string
---@return integer
function Polite.blockedFor(source_id)
    local until_ts = tonumber(require("utils.settings").getSource(source_id).fetch_blocked_until) or 0
    return math.max(0, until_ts - os.time())
end

---@param opts PoliteOpts
---@return { cancel: fun() }
function Polite.each(opts)
    local settings = require("utils.settings")
    local max = opts.max or Polite.DEFAULT_MAX
    local gap = opts.gap or Polite.DEFAULT_GAP
    local cooldown = opts.cooldown or Polite.DEFAULT_COOLDOWN
    local items = opts.items
    local cancelled, finished, job, timer = false, false, nil, nil
    local index, sent = 0, 0

    local function finish()
        if finished or cancelled then return end
        finished = true
        opts.on_done()
    end

    local step
    local function afterRequest(err)
        if cancelled then return end
        if err ~= nil and opts.is_blocked and opts.is_blocked(err) then
            local cfg = settings.getSource(opts.source_id)
            cfg.fetch_blocked_until = os.time() + cooldown
            settings.saveSource(opts.source_id, cfg)
            return finish()
        end
        if sent >= max or index >= #items then return finish() end
        timer = function() timer = nil; step() end
        require("ui/uimanager"):scheduleIn(gap, timer)
    end

    function step()
        if cancelled then return end
        while true do
            index = index + 1
            local item = items[index]
            if not item then return finish() end
            if not (opts.skip and opts.skip(item)) then
                sent = sent + 1
                local pending = true
                local handle = opts.fetch(item, function(err)
                    pending = false
                    afterRequest(err)
                end)
                if pending then job = handle end
                return
            end
        end
    end

    if Polite.blockedFor(opts.source_id) > 0 then
        finish()
    else
        step()
    end

    return { cancel = function()
        cancelled = true
        if timer then require("ui/uimanager"):unschedule(timer); timer = nil end
        if job then job.cancel() end
    end }
end

return Polite
