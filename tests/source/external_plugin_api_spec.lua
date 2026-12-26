--[[--
外部书源插件 API 回归：v0.8.10 → v0.8.11 曾把这些「主仓无调用、但外部书源插件在用」的
函数 / 模块当死代码删掉，升级后 moonsource-weread、moonsource-fanqie 及大量 moonsource-*
报 attempt to call a nil value / module not found。这里钉住它们存在且行为与 v0.8.10 一致。

  - book.stats_db  StatsDB.bookTotals      （moonsource-weread source.lua）
  - book.books_db  BookDB.hideMissing      （moonsource-weread shelf_import.lua）
  - book.store     Store.rememberDetail    （绝大多数 moonsource-* source.lua 的详情落库）
  - crypto.gcm     Gcm.ctr                 （moonsource-fanqie comic.lua 漫画页图）
  - utils.mem      Mem.chapterUnpackWhat   （moonsource-weread chapter.lua）
  - crypto.des                             （旧版晋江等书源）
  - source.ua_setting                      （旧版书源设置页）
  - source.with_chapter_uid                （旧版长佩 / 快看等书源）

@module tests.source.external_plugin_api_spec
--]]

local Assert = require("support.assert")
local Config = require("support.config")

-- 模块本身必须能 require，且导出仍是函数。
for _, item in ipairs({
    { "crypto.des", { "encrypt", "decrypt", "encryptBase64", "decryptBase64" } },
    { "source.ua_setting", { "row" } },
    { "source.with_chapter_uid", { "run" } },
    { "crypto.gcm", { "ctr", "decrypt", "hkdf" } },
    { "utils.mem", { "chapterUnpackWhat" } },
}) do
    local ok, mod = pcall(require, item[1])
    Assert.is_true(ok and type(mod) == "table", "外部书源插件依赖的模块必须存在：" .. item[1])
    for _, name in ipairs(item[2]) do
        Assert.eq(type(mod[name]), "function", item[1] .. "." .. name .. " 必须保留")
    end
end

-- crypto.des：CBC / PKCS7 往返与 Base64 包装。
local Des = require("crypto.des")
local key, iv = "KW8Dvm2N", "1ae2c94b"
for _, plain in ipairs({ "", "a", "12345678", "晋江章节正文 des roundtrip" }) do
    Assert.eq(Des.decrypt(Des.encrypt(plain, key, iv), key, iv), plain, "DES 往返")
    Assert.eq(Des.decryptBase64(Des.encryptBase64(plain, key, iv), key, iv), plain, "DES Base64 往返")
end
Assert.is_nil(Des.decrypt("short", key, iv), "非整块密文返回 nil")

-- crypto.gcm：Gcm.ctr 是 CTR 流，同一参数作用两次还原；与 GCM 解密去掉标签后的结果一致。
local Gcm = require("crypto.gcm")
local Aes = require("crypto.aes")
local gkey = Aes.from_hex("000102030405060708090a0b0c0d0e0f")
local giv = Aes.from_hex("101112131415161718191a1b")
local data = string.rep("fanqie comic page ", 20)
local ct = Gcm.ctr(gkey, giv, data)
Assert.eq(#ct, #data)
Assert.is_true(ct ~= data, "密文应不同于明文")
Assert.eq(Gcm.ctr(gkey, giv, ct), data, "CTR 流两次作用还原")
Assert.eq(Gcm.ctr(gkey, giv, ""), "", "空输入")

-- utils.mem
Assert.eq(type(require("utils.mem").chapterUnpackWhat()), "string")

-- source.with_chapter_uid：identity.chapter_idx → toc[idx].uid → start(uid, cb)
local WithUid = require("source.with_chapter_uid")
local got
local src = { loadTocAsync = function(_self, _identity, cb) cb({ { uid = "u1" }, { uid = "u2" } }); return { cancel = function() end } end }
local handle = WithUid.run(src, { chapter_idx = 2 }, "目录为空", function(uid, finish) got = uid; finish("ok"); return nil end,
    function(v, e) got = { v, e } end)
Assert.eq(type(handle.cancel), "function")
Assert.eq(got[1], "ok")
local err
WithUid.run(src, { chapter_idx = 9 }, "目录为空", function() error("不该调用") end, function(_v, e) err = e end)
Assert.eq(err, "目录为空", "目录缺该章时报调用方给的文案")

if not pcall(require, "lua-ljsqlite3/init") then
    return
end

local path = Config.dir() .. "/external_plugin_api_spec.sqlite3"
for _, suffix in ipairs({ "", "-wal", "-shm" }) do os.remove(path .. suffix) end
package.loaded["utils.paths"] = nil
package.preload["utils.paths"] = function()
    return { dbPath = function() return path end, ensureSettings = function() end,
        sanitizeSourceId = function(id) return id end }
end
package.loaded["utils.settings"] = nil
package.preload["utils.settings"] = function()
    return { getSource = function() return {} end }
end

package.loaded["utils.json"] = nil
package.preload["utils.json"] = function() return require("support.json_stub") end

local BookDB = require("book.books_db")
local Store = require("book.store")
local StatsDB = require("book.stats_db")
Assert.eq(type(BookDB.hideMissing), "function", "BookDB.hideMissing 必须保留")
Assert.eq(type(Store.rememberDetail), "function", "Store.rememberDetail 必须保留")
Assert.eq(type(StatsDB.bookTotals), "function", "StatsDB.bookTotals 必须保留")

-- BookDB.hideMissing
local SRC = "weread"
for _, id in ipairs({ "a", "b", "c" }) do
    Assert.is_true(BookDB.upsertRemote({ source_id = SRC, stable_id = id, deleted = 0, title = id }))
end
Assert.is_true(BookDB.upsertRemote({ source_id = "other", stable_id = "z", deleted = 0, title = "z" }))
Assert.eq(BookDB.hideMissing(SRC, {}), 0, "keep 为空一律不动")
Assert.eq(#BookDB.libraryStableIdsBySource(SRC), 3)
Assert.eq(BookDB.hideMissing(SRC, { "a", "c" }), 1, "不在 keep 里的在架行标删")
Assert.eq(BookDB.get(SRC, "b").deleted, 1)
Assert.eq(BookDB.get(SRC, "a").deleted, 0)
Assert.eq(BookDB.get("other", "z").deleted, 0, "不影响别的源")
Assert.eq(BookDB.hideMissing(SRC, { "a", "c" }), 0, "重复收尾不再计数")

-- Store.rememberDetail：保存详情，但不改变书架成员关系（已下架的仍下架）。
local saved, serr = Store.rememberDetail({ source_id = SRC, stable_id = "d", title = "详情", intro = "简介" })
Assert.is_nil(serr)
Assert.eq(saved.title, "详情")
Assert.not_nil(saved.meta and saved.meta.detail_at, "记录详情保存时间")
Assert.eq(BookDB.get(SRC, "b").deleted, 1, "b 已被 hideMissing 下架")
local again = Store.rememberDetail({ source_id = SRC, stable_id = "b", deleted = 0, title = "b2" })
Assert.eq(again.deleted, 1, "详情落库不把已下架的书重新上架")
Assert.eq(again.title, "b2")

-- StatsDB.bookTotals：stable_id → 云端单书累计秒
StatsDB.add({ source_id = SRC, stable_id = "a", record_type = "book_total", page = 0,
    start_time = 1000, duration = 500, total_pages = 0, last_time = 1000 })
StatsDB.add({ source_id = SRC, stable_id = "c", record_type = "book_total", page = 0,
    start_time = 1000, duration = 42, total_pages = 0, last_time = 1000 })
local totals = StatsDB.bookTotals(SRC)
Assert.eq(totals.a, 500)
Assert.eq(totals.c, 42)
Assert.is_nil(totals.b)
Assert.is_nil(next(StatsDB.bookTotals("nobody")), "没有快照的源返回空表")
