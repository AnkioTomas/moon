--[[--
PathPicker 在 Android 不可读父目录（/storage/emulated、/storage）下能翻到外置存储卡选图（#201）。

@module tests.ui.themes.widgets.path_picker_storage_spec
--]]

local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("paper")

local lfs = require("libs/libkoreader-lfs")
local Device = require("device")
local PathPicker = require("ui.themes.widgets.path_picker")

local root = os.tmpname()
os.remove(root)
local storage_dir = root .. "/storage"
local emu_dir = storage_dir .. "/emulated"
local internal = emu_dir .. "/0"
local sd = storage_dir .. "/6266-6463"
os.execute("mkdir -p '" .. internal .. "' '" .. sd .. "'")
os.execute("touch '" .. sd .. "/wall.jpg'")

local realDir = lfs.dir
Device.hasExternalSD = function() return sd end
lfs.dir = function(path)
    if path == emu_dir or path == storage_dir then
        error("cannot open " .. path .. ": Permission denied")
    end
    return realDir(path)
end

local picked
local picker = PathPicker:new{
    path = internal,
    select_file = true,
    filter = function(name) return name:match("%.jpg$") ~= nil end,
    on_select = function(p) picked = p end,
}

-- 从 /storage/emulated/0 点上一级到不可读的 /storage/emulated，再点上一级到不可读的 /storage
picker.left_callback()
Assert.eq(picker.path, emu_dir)
Assert.eq(picker.items[1].text, "0")

picker.left_callback()
Assert.eq(picker.path, storage_dir)
local found_sd
for _i, item in ipairs(picker.items) do
    if item.text == "6266-6463" then found_sd = item end
end
Assert.not_nil(found_sd, "在 /storage 下应能看到外置存储卡 6266-6463")

-- 进入外置存储卡并选择图片
found_sd.callback()
Assert.eq(picker.path, sd)
local found_img
for _i, item in ipairs(picker.items) do
    if item.text == "wall.jpg" then found_img = item end
end
Assert.not_nil(found_img, "外置存储卡内应列出图片")
found_img.callback()
Assert.eq(picked, sd .. "/wall.jpg")

lfs.dir = realDir
os.execute("rm -rf '" .. root .. "'")
