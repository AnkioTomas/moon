--[[--
book.books_db 软删除（hidden）与重新入库：软删除 / 彻底删除后重新加入书库或远端重新拉回时清 hidden；
在架的软删除书经远端同步仍保持 hidden。真实 sqlite 执行。

@module tests.book.books_db_hidden_spec
--]]

local Assert = require("support.assert")
local Config = require("support.config")

local sqlite_ok = pcall(require, "lua-ljsqlite3/init")
if not sqlite_ok then
    Assert.skip("当前离线环境没有 ljsqlite3 Lua 模块")
end

local db_path = Config.dir() .. "/book_hidden_spec.sqlite3"
for _idx, suffix in ipairs({ "", "-wal", "-shm" }) do os.remove(db_path .. suffix) end

package.loaded["utils.paths"] = nil
package.preload["utils.paths"] = function()
    return {
        dbPath = function() return db_path end,
        ensureSettings = function() end,
        sanitizeSourceId = function(id) return id end,
    }
end
for _idx, name in ipairs({ "utils.db", "utils.event", "book.books_db", "book.chapters_db", "book.catalog" }) do
    package.loaded[name] = nil
end

local Base = require("utils.db")
local BookDB = require("book.books_db")
local Catalog = require("book.catalog")
Assert.not_nil(Base.open())

local function onShelf(source_id, stable_id)
    local rows = Catalog.listBooks(source_id, { limit = 100 })
    for _idx, row in ipairs(rows) do
        if row.stable_id == stable_id then return true end
    end
    return false
end

local function state(source_id, stable_id)
    local row = BookDB.get(source_id, stable_id)
    return tonumber(row.deleted), tonumber(row.hidden), tonumber(row.sync_status)
end

local function seed(stable_id)
    Assert.is_true(BookDB.upsert({ source_id = "wechat", stable_id = stable_id, title = stable_id }))
    Assert.is_true(BookDB.markSynced("wechat", stable_id))
end

-- 1. 软删除的书，用户主动重新加入书库
seed("soft")
Assert.is_true(BookDB.setHidden("wechat", "soft", true))
Assert.is_false(onShelf("wechat", "soft"), "软删除后默认书架不可见")
Assert.is_true(BookDB.upsertLocal({ source_id = "wechat", stable_id = "soft", title = "soft" }))
local d, h = state("wechat", "soft")
Assert.eq(d, 0)
Assert.eq(h, 0, "重新加入书库清掉软删除")
Assert.is_true(onShelf("wechat", "soft"), "重新加入书库后书架可见")

-- 2. 软删除 → 彻底删除 → 重新加入书库
seed("soft_hard")
Assert.is_true(BookDB.setHidden("wechat", "soft_hard", true))
Assert.is_true(BookDB.markDeleted("wechat", "soft_hard"))
d, h = state("wechat", "soft_hard")
Assert.eq(d, 1)
Assert.eq(h, 0, "彻底删除不留 hidden=1")
Assert.is_true(BookDB.upsertLocal({ source_id = "wechat", stable_id = "soft_hard", title = "soft_hard" }))
local s
d, h, s = state("wechat", "soft_hard")
Assert.eq(d, 0)
Assert.eq(h, 0)
Assert.eq(s, 0, "复活的墓碑标脏，待推加架")
Assert.is_true(onShelf("wechat", "soft_hard"))

-- 2b. 历史遗留 deleted=1, hidden=1 墓碑，用户重新加入书库
seed("legacy_local")
Assert.is_true(Base.exec("UPDATE books SET deleted=1, hidden=1, sync_status=0 WHERE stable_id='legacy_local';"))
Assert.is_true(BookDB.upsertLocal({ source_id = "wechat", stable_id = "legacy_local", title = "legacy_local" }))
d, h, s = state("wechat", "legacy_local")
Assert.eq(d, 0); Assert.eq(h, 0); Assert.eq(s, 0)
Assert.is_true(onShelf("wechat", "legacy_local"))

-- 3. 历史遗留 deleted=1, hidden=1, sync_status=1，远端重新拉回
seed("legacy_remote")
Assert.is_true(Base.exec("UPDATE books SET deleted=1, hidden=1, sync_status=1 WHERE stable_id='legacy_remote';"))
Assert.is_true(BookDB.reconcile("wechat", {
    { stable_id = "legacy_remote", title = "legacy_remote", deleted = 0 },
    { stable_id = "soft", deleted = 0 },
    { stable_id = "soft_hard", deleted = 0 },
    { stable_id = "legacy_local", deleted = 0 },
}))
d, h = state("wechat", "legacy_remote")
Assert.eq(d, 0)
Assert.eq(h, 0, "墓碑经远端重新上架清 hidden")
Assert.is_true(onShelf("wechat", "legacy_remote"))

-- 3b. 同样的历史行经 upsertRemoteMany 拉回
seed("legacy_many")
Assert.is_true(Base.exec("UPDATE books SET deleted=1, hidden=1, sync_status=1 WHERE stable_id='legacy_many';"))
Assert.is_true(BookDB.upsertRemoteMany({ { source_id = "wechat", stable_id = "legacy_many", deleted = 0 } }))
d, h = state("wechat", "legacy_many")
Assert.eq(d, 0); Assert.eq(h, 0)

-- 3c. 本地未推的脏删墓碑：远端仍有这本书也不复活
seed("dirty_tomb")
Assert.is_true(BookDB.markDeleted("wechat", "dirty_tomb"))
Assert.is_true(BookDB.upsertRemote({ source_id = "wechat", stable_id = "dirty_tomb", deleted = 0 }))
d, h, s = state("wechat", "dirty_tomb")
Assert.eq(d, 1, "脏删墓碑不被远端复活")
Assert.eq(s, 0)

-- 4. 正常软删除的在架书，远端同步后仍保持 hidden=1
seed("keep_soft")
Assert.is_true(BookDB.setHidden("wechat", "keep_soft", true))
Assert.is_true(BookDB.upsertRemote({ source_id = "wechat", stable_id = "keep_soft", deleted = 0 }))
d, h, s = state("wechat", "keep_soft")
Assert.eq(d, 0); Assert.eq(h, 1, "upsertRemote 不破坏软删除"); Assert.eq(s, 1)
Assert.is_true(BookDB.reconcile("wechat", {
    { stable_id = "keep_soft", deleted = 0 },
    { stable_id = "legacy_remote", deleted = 0 },
    { stable_id = "legacy_many", deleted = 0 },
}))
d, h = state("wechat", "keep_soft")
Assert.eq(d, 0); Assert.eq(h, 1, "reconcile 不破坏软删除")
Assert.is_false(onShelf("wechat", "keep_soft"))
-- 远端快照不带成员字段（只补元数据）也不动 hidden
Assert.is_true(BookDB.upsertRemote({ source_id = "wechat", stable_id = "keep_soft", title = "keep_soft" }))
Assert.eq(tonumber(BookDB.get("wechat", "keep_soft").hidden), 1)
-- 在架软删除书被编辑标脏（setLibraryMembership on_shelf=true）也不动 hidden
Assert.is_true(BookDB.setLibraryMembership("wechat", "keep_soft", true))
Assert.eq(tonumber(BookDB.get("wechat", "keep_soft").hidden), 1, "在架行标脏不取消软删除")

-- 5. 墓碑从「软删除」筛选恢复在架：历史 deleted=1, hidden=1 也清 hidden
seed("restore_tomb")
Assert.is_true(Base.exec("UPDATE books SET deleted=1, hidden=1, sync_status=1 WHERE stable_id='restore_tomb';"))
Assert.is_true(BookDB.setLibraryMembership("wechat", "restore_tomb", true))
d, h = state("wechat", "restore_tomb")
Assert.eq(d, 0); Assert.eq(h, 0, "墓碑恢复在架后书架可见")
Assert.is_true(onShelf("wechat", "restore_tomb"))

-- 6. 本地扫盘 upsert 复活墓碑清 hidden；在架软删除书扫盘不动 hidden
Assert.is_true(BookDB.upsert({ source_id = "local", stable_id = "/b/tomb.epub", title = "t" }))
Assert.is_true(Base.exec("UPDATE books SET deleted=1, hidden=1 WHERE stable_id='/b/tomb.epub';"))
Assert.is_true(BookDB.upsert({ source_id = "local", stable_id = "/b/tomb.epub", title = "t" }))
d, h = state("local", "/b/tomb.epub")
Assert.eq(d, 0); Assert.eq(h, 0)
Assert.is_true(BookDB.upsert({ source_id = "local", stable_id = "/b/soft.epub", title = "s" }))
Assert.is_true(BookDB.setHidden("local", "/b/soft.epub", true))
Assert.is_true(BookDB.upsert({ source_id = "local", stable_id = "/b/soft.epub", title = "s" }))
Assert.eq(tonumber(BookDB.get("local", "/b/soft.epub").hidden), 1, "扫盘不取消在架书的软删除")

Base.close()
for _idx, suffix in ipairs({ "", "-wal", "-shm" }) do os.remove(db_path .. suffix) end
