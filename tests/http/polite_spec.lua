--[[-- http.polite：逐本请求的限量、间隔与被拦冷却；http.user_agent：选择与回落。 --]]

local Assert = require("support.assert")
local Stubs = require("support.stubs")

local cfgs = {}
package.preload["utils.settings"] = function()
    return {
        getSource = function(id) cfgs[id] = cfgs[id] or {}; return cfgs[id] end,
        saveSource = function() end,
    }
end
Stubs.install()
local Polite = require("http.polite")
local UserAgent = require("http.user_agent")

local function items(n)
    local t = {}
    for i = 1, n do t[i] = { id = i } end
    return t
end

-- 限量：30 本只发 max 个，跳过的不占名额
do
    local sent, done = {}, false
    Polite.each({
        source_id = "p1", items = items(30), max = 5,
        skip = function(it) return it.id % 2 == 0 end,
        fetch = function(it, cb) sent[#sent + 1] = it.id; cb(nil); return { cancel = function() end } end,
        on_done = function() done = true end,
    })
    Stubs.flush()
    Assert.eq(#sent, 5, "最多 5 个请求")
    Assert.eq(sent[5], 9, "偶数被跳过")
    Assert.is_true(done)
end

-- 被拦：立刻停，冷却期内下一轮一个请求都不发
do
    local sent, done = 0, false
    local function run()
        sent, done = 0, false
        Polite.each({
            source_id = "p2", items = items(10),
            fetch = function(_, cb) sent = sent + 1; cb("HTTP 403"); return { cancel = function() end } end,
            is_blocked = function(err) return tostring(err):find("403", 1, true) ~= nil end,
            on_done = function() done = true end,
        })
        Stubs.flush()
    end
    run()
    Assert.eq(sent, 1, "被拦后立刻停")
    Assert.is_true(done)
    Assert.is_true(Polite.blockedFor("p2") > 0)
    run()
    Assert.eq(sent, 0, "冷却期内不发请求")
    Assert.is_true(done)
end

-- 普通失败不算被拦，继续补下一本；取消后不再回调
do
    local sent, done = 0, false
    local job = Polite.each({
        source_id = "p3", items = items(3),
        fetch = function(_, cb) sent = sent + 1; cb("HTTP 404"); return { cancel = function() end } end,
        is_blocked = function() return false end,
        on_done = function() done = true end,
    })
    job.cancel()
    Stubs.flush()
    Assert.eq(sent, 1, "取消后不再发下一个")
    Assert.is_false(done)
end

-- User-Agent：缺省回落源默认；预设与自定义；非法自定义不写入
do
    Assert.eq(UserAgent.get("u1", "DEF"), "DEF")
    Assert.is_nil(UserAgent.choice("u1"))
    Assert.is_true(UserAgent.set("u1", "safari_ios"))
    Assert.eq(UserAgent.get("u1", "DEF"), UserAgent.preset("safari_ios").ua)
    Assert.eq(UserAgent.choice("u1"), "safari_ios")
    Assert.is_false(UserAgent.set("u1", "custom", "bad\r\nua"), "换行不收")
    Assert.is_false(UserAgent.set("u1", "custom", "   "), "空白不收")
    Assert.eq(UserAgent.choice("u1"), "safari_ios", "非法输入不改原选择")
    Assert.is_true(UserAgent.set("u1", "custom", "  MyUA/1  "))
    Assert.eq(UserAgent.get("u1", "DEF"), "MyUA/1")
    Assert.is_false(UserAgent.set("u1", "nope"))
    Assert.is_true(UserAgent.set("u1", nil))
    Assert.eq(UserAgent.get("u1", "DEF"), "DEF")
end
