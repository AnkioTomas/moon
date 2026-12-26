--[[--
月读同步的登录凭证开关：关着时账号类源的配置和 secrets/ 不上传不下载，远端清单里原样留着；开着才传。

@module tests.moon_sync.run_scope_spec
--]]

local Assert = require("support.assert")
package.preload["utils.json"] = function()
    local JSON = require("support.json_stub")
    return { encode = JSON.encode, decode = JSON.decode }
end
package.loaded["utils.json"] = nil
local credentials = false
package.loaded["moon_sync"] = {
    syncFonts = function() return false end,
    syncCredentials = function() return credentials end,
    credentialIds = function() return { zz_scope_account = true } end,
    syncConfig = function(id) return id ~= "zz_scope_skip" end,
}

local Fs = require("utils.fs")
local Paths = require("utils.paths")
local JSON = require("support.json_stub")
local Run = require("moon_sync.run")
Run.reading = function(_handle, _dav, _root, _report, cb) cb(true) end

local account = Paths.settingsDir() .. "/zz_scope_account.lua"
local plain = Paths.settingsDir() .. "/zz_scope_plain.lua"
Assert.is_true(Paths.ensureDir(Paths.settingsDir()))
Assert.is_true(Fs.write(account, "return { cookie = 'local' }"))
Assert.is_true(Fs.write(plain, "return { x = 1 }"))

local remote_manifest = JSON.encode({ files = {
    ["settings/zz_scope_account.lua"] = { hash = "remote-account", mtime = os.time() + 100 },
    ["secrets/zz_scope.json"] = { hash = "remote-secret", mtime = os.time() + 100 },
} })
local puts, gets, manifest
local dav = {
    getAsync = function(_self, path, dest, _opts, cb)
        if path:match("manifest%.json$") then
            Fs.write(dest, remote_manifest)
            return cb(true)
        end
        if path:match("/settings/") or path:match("/secrets/") then
            gets[#gets + 1] = path
            Fs.write(dest, "return {}")
            return cb(true)
        end
        cb(nil, "missing", 404)
    end,
    putFileAsync = function(_self, remote, local_path, cb)
        if remote:match("manifest%.json$") then manifest = JSON.decode(Fs.read(local_path)) end
        puts[#puts + 1] = remote
        cb(true)
    end,
    ensurePathAsync = function(_self, _path, cb) cb(true) end,
}

local function sync()
    puts, gets, manifest = {}, {}, nil
    local result
    Run.payload({}, dav, "/root", function() end, function(ok, err) result = { ok = ok, err = err } end)
    Assert.is_true(result.ok, result.err)
end

local function has(list, needle)
    for _idx, item in ipairs(list) do
        if item:find(needle, 1, true) then return true end
    end
    return false
end

sync()
Assert.is_false(has(puts, "zz_scope_account"), "关着不上传账号配置")
Assert.is_false(has(gets, "zz_scope_account"), "关着不下载远端账号配置")
Assert.is_false(has(gets, "zz_scope.json"), "关着不下载 secrets/")
Assert.is_true(has(puts, "zz_scope_plain"), "普通设置照常上传")
Assert.eq(manifest.files["settings/zz_scope_account.lua"].hash, "remote-account", "远端条目原样保留")
Assert.eq(manifest.files["secrets/zz_scope.json"].hash, "remote-secret")
Assert.eq(Fs.read(account), "return { cookie = 'local' }", "本地登录态不被盖")

credentials = true
sync()
Assert.is_true(has(gets, "zz_scope_account"), "开着才按清单拉远端更新的账号配置")
Assert.is_true(has(gets, "zz_scope.json"))

os.remove(account)
os.remove(plain)
os.remove(Paths.root() .. "/secrets/zz_scope.json")
