--[[--
utils.storage：Android 外置存储卡发现与不可读父目录子项合成（#201 / #220）。

@module tests.utils.storage_spec
--]]

local Assert = require("support.assert")
local root = os.tmpname()
os.remove(root)
local internal = root .. "/storage/emulated/0"
local sd = root .. "/storage/6266-6463"
local sd_space = root .. "/storage/My SD"
os.execute("mkdir -p '" .. internal .. "' '" .. sd .. "' '" .. sd_space .. "'")

local Device = {}
package.loaded["device"] = Device
local Storage = require("utils.storage")

-- 1) Device:hasExternalSD + android 扩展接口发现存储根
Device.hasExternalSD = function() return sd end
package.loaded["android"] = {
    getExternalStoragePath = function() return internal end,
    getExternalSdPath = function() return sd end,
}
Storage.MOUNTS_FILE = nil

local roots = Storage.roots()
local has_internal, has_sd = false, false
for _i, r in ipairs(roots) do
    if r == internal then has_internal = true end
    if r == sd then has_sd = true end
end
Assert.is_true(has_internal, "应发现机身存储根")
Assert.is_true(has_sd, "应发现外置存储卡根")

-- 2) 不可读父目录合成子项：/storage/emulated -> {"0"}；/storage -> {"6266-6463", "emulated"}
local emu_children = Storage.syntheticChildren(root .. "/storage/emulated")
Assert.eq(#emu_children, 1)
Assert.eq(emu_children[1], "0")

local storage_children = Storage.syntheticChildren(root .. "/storage")
Assert.eq(#storage_children, 2)
Assert.eq(storage_children[1], "6266-6463")
Assert.eq(storage_children[2], "emulated")

-- 3) remembered 已访问子路径在没有 Device/android 时也能合成
Device.hasExternalSD = nil
package.loaded["android"] = nil
local mem_children = Storage.syntheticChildren(root .. "/storage/emulated", { [internal] = true })
Assert.eq(#mem_children, 1)
Assert.eq(mem_children[1], "0")

-- 4) /proc/mounts 解析（忽略 /storage/emulated 和 /storage/self）
local mounts_file = root .. "/mounts"
local fh = assert(io.open(mounts_file, "w"))
fh:write("/dev/fuse /storage/emulated fuse rw 0 0\n")
fh:write("/dev/fuse /storage/self fuse rw 0 0\n")
fh:close()
Storage.MOUNTS_FILE = mounts_file
local from_mounts = Storage.roots()
for _i, r in ipairs(from_mounts) do
    Assert.is_true(r ~= "/storage/emulated", "不应收录 /storage/emulated")
    Assert.is_true(r ~= "/storage/self", "不应收录 /storage/self")
end

os.execute("rm -rf '" .. root .. "'")
