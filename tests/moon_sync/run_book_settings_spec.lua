--[[--
书籍配置开关关着时，阅读同步回合跳过整段 SDR，不列远端 sdr 目录。

@module tests.moon_sync.run_book_settings_spec
--]]

local Assert = require("support.assert")
package.preload["utils.json"] = function()
    local JSON = require("support.json_stub")
    return { encode = JSON.encode, decode = JSON.decode }
end
package.loaded["utils.json"] = nil

local book_settings = false
package.loaded["moon_sync"] = {
    configured = function() return false end,
    syncBookSettings = function() return book_settings end,
    syncExtra = function() return false end,
    readingPlan = function() return {} end,
}
package.loaded["book.books_db"] = {
    sidecarBooks = function()
        return { { source_id = "local", stable_id = "book-1", path = "/books/a.epub", reader_prefs = "{\"x\":1}" } }
    end,
}
package.loaded["utils.extension"] = {
    list = function() return {} end,
}

local lists = {}
local dav = {
    listAsync = function(_self, path, cb)
        lists[#lists + 1] = path
        cb({})
    end,
    getAsync = function(_self, _path, _dest, _opts, cb) cb(nil, "missing", 404) end,
}

local Run = require("moon_sync.run")
local result
Run.reading({}, dav, "/root", function() end, function(ok, err) result = { ok = ok, err = err } end)
Assert.is_true(result.ok, result.err)
Assert.eq(#lists, 0, "关着不列 sdr")

book_settings = true
lists = {}
-- syncSdr 会按源列目录；空目录也算走过 SDR。
local result2
Run.reading({}, dav, "/root", function() end, function(ok, err) result2 = { ok = ok, err = err } end)
Assert.is_true(result2.ok, result2.err)
local saw_sdr = false
for _idx, path in ipairs(lists) do
    if path:find("/sdr", 1, true) then saw_sdr = true end
end
Assert.is_true(saw_sdr, "开着才列 sdr")
