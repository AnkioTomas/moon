--[[--
本地书库目录选择器在 Android 不可读 /storage/emulated 和 /storage 下可上翻至外置存储卡（#220）。

@module tests.source.local.external_sd_spec
--]]

local Assert = require("support.assert")
local lfs = require("libs/libkoreader-lfs")
local Device = {}
package.loaded["device"] = Device
local Setting = require("source.local.setting")

local root = os.tmpname()
os.remove(root)
local storage_dir = root .. "/storage"
local emu_dir = storage_dir .. "/emulated"
local internal = emu_dir .. "/0"
local sd = storage_dir .. "/6266-6463"
os.execute("mkdir -p '" .. internal .. "' '" .. sd .. "/books'")

local realDir = lfs.dir
Device.hasExternalSD = function() return sd end
lfs.dir = function(path)
    if path == emu_dir or path == storage_dir then
        error("cannot open " .. path .. ": Permission denied")
    end
    return realDir(path)
end

-- 从 /storage/emulated/0 出发，subdirs(parent, visited) 应能合成 "0"，subdirs(/storage, visited) 应含外置卡
local visited = { [internal] = true }
local emu_subs = Setting.subdirs(emu_dir, visited)
Assert.not_nil(emu_subs)
Assert.eq(emu_subs[1], "0")

local storage_subs = Setting.subdirs(storage_dir, visited)
Assert.not_nil(storage_subs)
local has_sd, has_emu = false, false
for _i, name in ipairs(storage_subs) do
    if name == "6266-6463" then has_sd = true end
    if name == "emulated" then has_emu = true end
end
Assert.is_true(has_sd, "本地书库目录选择器应在 /storage 下看到外置存储卡")
Assert.is_true(has_emu, "本地书库目录选择器应在 /storage 下保留 emulated")

-- 不可读目录本身不能作为 usableDir 被直接保存为书库根
Assert.is_false(Setting.usableDir(emu_dir))
Assert.is_false(Setting.usableDir(storage_dir))
Assert.is_true(Setting.usableDir(sd))

lfs.dir = realDir
os.execute("rm -rf '" .. root .. "'")
