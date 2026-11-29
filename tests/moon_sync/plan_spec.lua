--[[--
月读同步：设备谱系、文件方向、阅读数据能不能盖本地。

@module tests.moon_sync.plan_spec
--]]

local Assert = require("support.assert")
local Plan = require("moon_sync.plan")
local Lock = require("moon_sync.lock")

Assert.is_true(Lock.trusted(nil, nil))
Assert.is_true(Lock.trusted(Lock.encode("book-b", 200), nil), "没见过就信")
Assert.is_true(Lock.trusted("book-b", Lock.encode("book-a", 100)), "没有时间的旧内容没有谱系")
Assert.eq(Lock.owner("  book-b \n"), "book-b")
Assert.is_true(Lock.trusted(Lock.encode("book-b", 200), Lock.encode("book-a", 100)), "更新的设备")
Assert.is_true(Lock.trusted(Lock.encode("book-a", 100), Lock.encode("book-a", 100)), "同时间同设备")
Assert.is_false(Lock.trusted(Lock.encode("book-b", 100), Lock.encode("book-a", 100)), "同时间另一台设备各写一份")
Assert.is_false(Lock.trusted(Lock.encode("book-b", 50), Lock.encode("book-a", 100)), "更旧的不信")

Assert.is_true(Plan.safeRel("settings/desktop.lua"))
Assert.is_true(Plan.safeRel("secrets/marketplace.json"))
Assert.is_true(Plan.safeRel("fonts/noto/NotoSans.ttf"))
Assert.is_false(Plan.safeRel("../settings/desktop.lua"))
Assert.is_false(Plan.safeRel("settings/../../etc/passwd"))
Assert.is_false(Plan.safeRel("/tmp/x"))
Assert.is_false(Plan.safeRel("reading/kindle.json"))

local off = { fonts = false, credentials = false, credential_ids = { moon = true, ["ext.wx"] = true } }
Assert.is_true(Plan.excluded("fonts/a.ttf", off))
Assert.is_true(Plan.excluded("secrets/marketplace.json", off))
Assert.is_true(Plan.excluded("settings/moon.lua", off))
Assert.is_true(Plan.excluded("settings/ext.wx.lua", off), "第三方源 id 带点")
Assert.is_false(Plan.excluded("settings/local.lua", off), "没有账号的源照常同步")
Assert.is_false(Plan.excluded("settings/desktop.lua", off))
Assert.is_false(Plan.excluded("settings/moon/x.lua", off))
local on = { fonts = true, credentials = true, credential_ids = off.credential_ids }
Assert.is_false(Plan.excluded("fonts/a.ttf", on))
Assert.is_false(Plan.excluded("secrets/marketplace.json", on))
Assert.is_false(Plan.excluded("settings/moon.lua", on))
local picked = {
    fonts = true, credentials = true, credential_ids = off.credential_ids,
    sync_config = function(id) return id == "reader" end,
}
Assert.is_true(Plan.excluded("settings/ui.lua", picked), "没勾选的界面配置留下")
Assert.is_false(Plan.excluded("settings/reader.lua", picked))
Assert.is_false(Plan.excluded("settings/moon_sync.lua", picked), "同步自己的配置始终带走")
Assert.is_false(Plan.excluded("settings/moon.lua", picked), "登录凭证开着时账号文件仍同步")

local upload, download = Plan.files({
    ["settings/a.lua"] = { hash = "1", mtime = 10 },
    ["settings/b.lua"] = { hash = "2", mtime = 5 },
    ["settings/c.lua"] = { hash = "same", mtime = 1 },
}, {
    ["settings/b.lua"] = { hash = "9", mtime = 8 },
    ["settings/c.lua"] = { hash = "same", mtime = 3 },
    ["settings/d.lua"] = { hash = "4", mtime = 1 },
})
Assert.eq(table.concat(upload, ","), "settings/a.lua", "只在本地、以及本地更新的才上传")
Assert.eq(table.concat(download, ","), "settings/b.lua,settings/d.lua")

local stale_upload, stale_download = Plan.files({
    ["settings/a.lua"] = { hash = "1", mtime = 10 },
    ["settings/b.lua"] = { hash = "old", mtime = 1 },
}, {
    ["settings/b.lua"] = { hash = "new", mtime = 9 },
    ["settings/d.lua"] = { hash = "4", mtime = 1 },
}, false)
Assert.eq(table.concat(stale_upload, ","), "settings/a.lua,settings/b.lua", "不信的清单不盖本地")
Assert.eq(table.concat(stale_download, ","), "")

Assert.is_false(Plan.shouldApply({ updated_at = 10, sync_status = 0 }, { updated_at = 20 }), "本地脏行不盖")
Assert.is_false(Plan.shouldApply({ updated_at = 10, sync_status = 1 }, { updated_at = 10 }))
Assert.is_true(Plan.shouldApply({ updated_at = 10, sync_status = 1 }, { updated_at = 11 }))
Assert.is_true(Plan.shouldApply(nil, { updated_at = 1 }))
Assert.is_false(Plan.shouldApply(nil, nil))
