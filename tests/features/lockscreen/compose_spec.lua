--[[--
features.lockscreen.compose：背景就绪后合成、取消，背景图与自绘铺底交给 render。

@module tests.features.lockscreen.compose_spec
--]]

local Assert = require("support.assert")

local asset_cb
local asset_cancelled
local ensure_mode = "async"
local render_calls
local render_background
local accent = 0
local ticks = {}
package.preload["ui/uimanager"] = function()
    return {
        nextTick = function(_, fn) ticks[#ticks + 1] = fn end,
    }
end
local function flush()
    while #ticks > 0 do table.remove(ticks, 1)() end
end
package.preload["ui.themes"] = function()
    return { current = function() return { color = { accent = accent } } end }
end

package.preload["utils.paths"] = function()
    return {
        screensaverDir = function() return "/tmp/moon-compose" end,
        ensureScreensaverDir = function() end,
    }
end

package.preload["utils.settings"] = function()
    return {
        get = function() return {} end,
    }
end

package.preload["features.lockscreen.background"] = function()
    return {
        ensure = function(_, cb)
            asset_cb = cb
            if ensure_mode == "error" then
                cb(nil, "asset failed")
                return nil
            elseif ensure_mode == "success" then
                cb("/tmp/background.png")
                return nil
            end
            return {
                cancel = function() asset_cancelled = true end,
            }
        end,
        invalidate = function() end,
        dayKey = function() return "2026-10-26" end,
    }
end

package.preload["features.lockscreen.layout"] = function()
    return {
        portraitSize = function() return 480, 800 end,
        panel = function() return {} end,
    }
end

package.preload["features.lockscreen.components.base"] = function()
    return {
        find = function() return nil end,
    }
end

package.preload["features.lockscreen.render"] = function()
    return {
        write = function(_, background, blocks)
            render_calls = render_calls + 1
            render_background = background
            Assert.eq(blocks[1].text, "center-center")
            return true, nil, false
        end,
    }
end

-- 单测里 heavy job 同步跑；真实路径 fork。
local job_opts
package.preload["workers.job"] = function()
    return {
        run = function(worker, opts)
            job_opts = opts
            local cancelled = false
            local handle = {
                cancel = function()
                    cancelled = true
                    if opts.on_cancelled then opts.on_cancelled() end
                end,
            }
            ticks[#ticks + 1] = function()
                if cancelled then return end
                local ok, result = pcall(worker)
                if cancelled then return end
                if not ok then
                    if opts.on_failed then opts.on_failed(result) end
                    return
                end
                if opts.on_done then opts.on_done(result) end
            end
            return handle
        end,
    }
end

package.loaded["features.lockscreen.compose"] = nil
local Compose = require("features.lockscreen.compose")

local component = {
    id = "current",
    layout = "quote",
    blocks = function(position)
        return { { text = position } }
    end,
}

local function plan(asset)
    return {
        component = component,
        asset = asset or { id = "test" },
        position = "center-center",
        wide = true,
    }
end

-- 模式 / 主题色切换必须使已有 PNG 失效；灰度时改预设色不改变有效强调色。
local key_plan = plan()
local gray_key = Compose.dayKey(key_plan)
accent = 0x0756AD
local blue_key = Compose.dayKey(key_plan)
Assert.is_true(gray_key ~= blue_key)
accent = 0x7038A0
Assert.is_true(Compose.dayKey(key_plan) ~= blue_key)
accent = 0
Assert.eq(Compose.dayKey(key_plan), gray_key)

local function reset()
    asset_cb = nil
    asset_cancelled = false
    ensure_mode = "async"
    render_calls = 0
    render_background = nil
    job_opts = nil
    ticks = {}
end

-- 异步背景：返回可取消任务；建块在 nextTick，写盘在 job（单测同步排进 ticks）。
reset()
local results = {}
local job = Compose.build(plan(), function(ok, err)
    results[#results + 1] = { ok = ok, err = err }
end)
Assert.not_nil(job)
Assert.eq(render_calls, 0)
asset_cb("/tmp/background.png")
Assert.eq(render_calls, 0, "写盘不在 ensure 回调里")
flush()
Assert.eq(render_calls, 1)
Assert.eq(#results, 1)
Assert.is_true(results[1].ok)
Assert.is_true(job_opts.keep_images, "合成子进程要留着已解码的封面")
Assert.eq(render_background.path, "/tmp/background.png")
Assert.is_nil(render_background.contain)
Assert.is_nil(render_background.blocks)

-- 本地背景 ensure 同步回调：仍返回可取消句柄，合成经 nextTick + job。
reset()
ensure_mode = "success"
local sync_result
job = Compose.build(plan(), function(ok) sync_result = ok end)
Assert.not_nil(job)
Assert.eq(render_calls, 0)
flush()
Assert.eq(render_calls, 1)
Assert.is_true(sync_result)

-- 取消向背景任务传播，迟到回调不得渲染或通知调用方。
reset()
local cancelled_result
job = Compose.build(plan(), function(ok) cancelled_result = ok end)
assert(job).cancel()
Assert.is_true(asset_cancelled)
asset_cb("/tmp/background.png")
flush()
Assert.eq(render_calls, 0)
Assert.is_nil(cancelled_result)

-- 自绘背景（海报墙）拿整屏矩形出铺底块；contain 原样交给 render。
reset()
local backdrop_rect
job = Compose.build(plan({
    id = "wall",
    contain = true,
    blocks = function(rect)
        backdrop_rect = rect
        return { { text = "wall" } }
    end,
}), function() end)
asset_cb(nil)
flush()
Assert.eq(render_calls, 1)
Assert.eq(backdrop_rect.w, 480)
Assert.eq(backdrop_rect.h, 800)
Assert.is_nil(render_background.path)
Assert.is_true(render_background.contain)
Assert.eq(render_background.blocks[1].text, "wall")

-- 资源失败直接报错，不渲染。
reset()
ensure_mode = "error"
local failed, failure
job = Compose.build(plan(), function(ok, err)
    failed, failure = ok, err
end)
Assert.is_false(failed)
Assert.eq(failure, "asset failed")
Assert.eq(render_calls, 0)

-- 统计页是背景块：封面在 bg.blocks 里，写 PNG 前必须等它落定。
reset()
local awaited, await_cb
package.preload["ui.themes.widgets.image"] = function()
    return {
        await = function(root, cb)
            awaited, await_cb = root, cb
            return { cancel = function() end }
        end,
    }
end
package.loaded["ui.themes.widgets.image"] = nil
local cover = {}
job = Compose.build(plan({
    blocks = function()
        return { { kind = "widget", widget = cover } }
    end,
}), function() end)
asset_cb(nil)
flush()
Assert.eq(render_calls, 0, "背景封面未落定不得写 PNG")
Assert.eq(awaited[1], cover)
await_cb()
flush()
Assert.eq(render_calls, 1)
