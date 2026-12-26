--[[--
阅读统计的兜底同步：远端没变就不重拉；压缩过的老记录不会被别的设备的原始行再加一遍。

@module tests.moon_sync.run_stats_spec
--]]

local Assert = require("support.assert")
package.preload["utils.json"] = function()
    local JSON = require("support.json_stub")
    return { encode = JSON.encode, decode = JSON.decode }
end
package.loaded["utils.json"] = nil

local SRC = "zz_run_stats"
local BASE = "R/.moon-koreader/reading/" .. SRC .. "/Stats"
local sidecars = {}
package.loaded["moon_sync"] = {
    configured = function() return false end,
    syncBookSettings = function() return #sidecars > 0 end,
    syncExtra = function() return false end,
    readingPlan = function() return { { id = SRC, progress = false, notes = false, stats = true } } end,
}
package.loaded["utils.device_id"] = { ensure = function() return "me" end }

local Fs = require("utils.fs")
local DB = require("utils.db")
local JSON = require("utils.json")
local StatsDB = require("book.stats_db")
local Run = require("moon_sync.run")

local remote, clock, gets, puts = {}, os.time(), 0, 0
local function put(name, doc)
    clock = clock + 1
    remote[BASE .. "/" .. name .. ".json"] = { body = JSON.encode(doc), mtime = clock }
end
local dav = {
    listAsync = function(_self, dir, cb)
        local out = {}
        for path, file in pairs(remote) do
            local parent, name = path:match("^(.*)/([^/]+)$")
            if parent == dir then out[#out + 1] = { name = name, mtime = file.mtime } end
        end
        cb(out)
    end,
    getAsync = function(_self, path, dest, _opts, cb)
        gets = gets + 1
        if not remote[path] then return cb(nil, "missing", 404) end
        Fs.write(dest, remote[path].body)
        cb(true)
    end,
    putFileAsync = function(_self, path, src, cb)
        puts = puts + 1
        clock = clock + 1
        remote[path] = { body = Fs.read(src), mtime = clock }
        cb(true)
    end,
    ensurePathAsync = function(_self, _path, cb) cb(true) end,
}

local function sync()
    gets, puts = 0, 0
    local result
    Run.reading({ trusted = true }, dav, "R", function() end, function(ok, err) result = { ok = ok, err = err } end)
    Assert.is_true(result.ok, result.err)
end
local function seconds(id) return StatsDB.summaryByBook(SRC, id).total_seconds end
local function compact() StatsDB.compactSynced(SRC, os.time() - 30 * 86400, 1000) end
local function reset() DB.exec("DELETE FROM reading_stats WHERE source_id=?;", SRC) end

-- 60 天前同一小时内的 10 页，每页 30 秒
local hour = os.date("*t", os.time() - 60 * 86400)
hour.min, hour.sec = 0, 0
local OLD = os.time(hour)
local function oldPages()
    local rows = {}
    for i = 1, 10 do
        rows[i] = { record_type = "page", page = i, start_time = OLD + i * 60, duration = 30,
            total_pages = 100, event_count = 1 }
    end
    return rows
end
reset()

-- 远端没变就不重拉
StatsDB.add({ source_id = SRC, stable_id = "mine", record_type = "page", page = 1,
    start_time = os.time() - 100, duration = 40, total_pages = 100 })
put("theirs", { other = oldPages() })
sync()
Assert.eq(puts, 1, "脏书推上去")
Assert.eq(seconds("theirs"), 300, "没有本地行的书拉下来")
sync()
Assert.eq(gets, 1, "自己刚推的那份只核对一次")
sync()
Assert.eq(gets + puts, 0, "什么都没变，一个文件都不传")

local more = oldPages()
more[11] = { record_type = "page", page = 11, start_time = os.time() - 50, duration = 20 }
put("theirs", { other = more })
sync()
Assert.eq(gets, 1, "远端变了才拉那一本")
Assert.eq(seconds("theirs"), 320)

-- 压缩之后别的设备的原始行再来，不重复累加
for _round = 1, 3 do
    compact()
    put("theirs", { other = more })
    sync()
    Assert.eq(seconds("theirs"), 320, "汇总过的小时不再收原始行")
end

-- 反过来：对方把同一段压成了汇总，本机还是逐页
reset()
for _idx, row in ipairs(oldPages()) do
    row.source_id, row.stable_id = SRC, "raw"
    StatsDB.add(row, StatsDB.SYNCED)
end
local rollup = { record_type = "page_rollup", page = 10, start_time = OLD, duration = 300,
    total_pages = 100, event_count = 10, last_time = OLD + 600 }
put("raw", { other = { rollup } })
sync()
Assert.eq(seconds("raw"), 300, "已有逐页行的小时不收汇总")

-- 同一栏里压缩到一半：汇总和剩下的逐页都要收
put("half", { other = {
    { record_type = "page_rollup", page = 5, start_time = OLD, duration = 150, event_count = 5, last_time = OLD + 300 },
    { record_type = "page", page = 6, start_time = OLD + 360, duration = 30 },
} })
sync()
Assert.eq(seconds("half"), 180)

-- 坏行跳过，不拖累同一份里的其它行
put("bad", { other = { "x", { record_type = "page", page = 1, duration = 0, start_time = OLD },
    { record_type = "page", page = 2, start_time = OLD, duration = 9 } } })
sync()
Assert.eq(seconds("bad"), 9)

-- 上万本不用动的书连着跳过，不能撑爆栈
for i = 1, 20000 do sidecars[i] = { source_id = SRC, stable_id = "s" .. i, reader_prefs = "x" } end
require("book.books_db").sidecarBooks = function() return sidecars end
sync()

reset()
os.remove(require("utils.paths").cacheDir() .. "/moon_sync_stats")
os.remove(require("utils.paths").cacheDir() .. "/moon_sync_sdr")
