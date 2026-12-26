--[[--
features.lockscreen.background：背景模式；必应/摸鱼日报图交给 online。

@module tests.features.lockscreen.background_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")

local settings = { lock_screen_background = "none" }
local files = {}
local original_date = os.date
local today = { year = 2020, month = 1, day = 2 }
os.date = function(fmt)
    if fmt == "*t" then return { year = today.year, month = today.month, day = today.day } end
    return string.format("%04d-%02d-%02d", today.year, today.month, today.day)
end
local cycle_stub
cycle_stub = {
    lock_cycles = 0,
    RETRY_EVERY = 5,
    pending = function(pending)
        if not pending then return "" end
        return ":" .. tostring(cycle_stub.lock_cycles)
    end,
    retry = function(pending, every)
        if not pending then return "" end
        every = every or cycle_stub.RETRY_EVERY
        return ":" .. tostring(math.floor(cycle_stub.lock_cycles / every))
    end,
}
package.preload["features.lockscreen.cycle"] = function() return cycle_stub end

local bing_path = "/tmp/moon-online-cache/bing.jpg"
local myrl_path = "/tmp/moon-online-cache/myrl.png"
local bing_ready = false
local myrl_ready = false
local bing_ensures = 0
local myrl_ensures = 0

package.preload["utils.paths"] = function()
    return {
        screensaverDir = function() return "/tmp/moon-screensaver" end,
        ensureScreensaverDir = function() end,
        onlineCacheDir = function() return "/tmp/moon-online-cache" end,
        ensureOnlineCache = function() end,
    }
end
package.preload["utils.settings"] = function()
    return {
        get = function(name) assert(name == "features.lockscreen"); return settings end,
        save = function(name) assert(name == "features.lockscreen") end,
    }
end
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path)
            return files[path]
        end,
        dir = function(path)
            local names = files[path .. "/__dir__"] or {}
            local i = 0
            return function()
                i = i + 1
                return names[i]
            end
        end,
    }
end
package.preload["ui/renderimage"] = function()
    return {
        renderImageFile = function(_, path)
            local attr = files[path]
            if not attr or not attr.valid then
                return nil
            end
            return { free = function() end }
        end,
    }
end
package.preload["online.bing"] = function()
    return {
        imageFile = function() return bing_path end,
        imagePath = function() return bing_ready and bing_path or nil end,
        imageReady = function() return bing_ready end,
        ensureImage = function(_, cb)
            bing_ensures = bing_ensures + 1
            if bing_ready then
                cb(bing_path)
                return
            end
            files[bing_path] = { mode = "file", size = 64, valid = true }
            bing_ready = true
            cb(bing_path)
        end,
        invalidateImage = function()
            bing_ready = false
            files[bing_path] = nil
        end,
    }
end
package.preload["online.myrl"] = function()
    return {
        imageFile = function() return myrl_path end,
        imagePath = function() return myrl_ready and myrl_path or nil end,
        imageReady = function() return myrl_ready end,
        ensureImage = function(_, cb)
            myrl_ensures = myrl_ensures + 1
            if myrl_ready then
                cb(myrl_path)
                return
            end
            files[myrl_path] = { mode = "file", size = 64, valid = true }
            myrl_ready = true
            cb(myrl_path)
        end,
        invalidateImage = function()
            myrl_ready = false
            files[myrl_path] = nil
        end,
    }
end
package.preload["features.lockscreen.components.current"] = function()
    return {
        book = function()
            return { cover = "/tmp/cover.png" }
        end,
    }
end
package.preload["features.lockscreen.layout"] = function()
    return {
        portraitSize = function() return 480, 800 end,
    }
end

package.loaded["features.lockscreen.background"] = nil
local Background = require("features.lockscreen.background")
local function background(mode)
    return Background.background(mode)
end
local function resourcePath(mode)
    return Background.resolve(background(mode))
end
local screen_dir = require("utils.paths").screensaverDir()
local folder_dir = screen_dir .. "/wallpapers"

-- 整屏铺底的都是背景：日报整图缩进不裁，海报墙自绘铺底。
Assert.is_true(Background.validMode("myrl"))
Assert.is_true(background("myrl").contain)
Assert.is_true(Background.validMode("poster"))
Assert.eq(type(background("poster").blocks), "function")
Assert.is_nil(resourcePath("poster"))
Assert.is_false(Background.validMode("cover_card"))
Assert.is_false(Background.validMode("nope"))
Assert.eq(resourcePath("bing"), bing_path)

settings.lock_screen_background = "none"
local got
Background.ensure(background("none"), function(path) got = path end)
Assert.is_nil(got)

settings.lock_screen_background = "custom"
files[resourcePath("custom")] = { mode = "file", size = 32 }
Background.ensure(background("custom"), function(path) got = path end)
Assert.eq(got, resourcePath("custom"))

settings.lock_screen_background = "cover"
files["/tmp/cover.png"] = { mode = "file", size = 32 }
Background.ensure(background("cover"), function(path) got = path end)
Assert.eq(got, "/tmp/cover.png")

-- 当前书无封面：fileOk(nil) 不得炸 attributes
package.loaded["features.lockscreen.components.current"] = nil
package.preload["features.lockscreen.components.current"] = function()
    return {
        book = function()
            return { title = "no-cover" }
        end,
    }
end
package.loaded["features.lockscreen.background"] = nil
Background = require("features.lockscreen.background")
got = "sentinel"
Background.ensure(background("cover"), function(path) got = path end)
Assert.is_nil(got)

settings.lock_screen_background = "bing"
bing_ready = false
bing_ensures = 0
Background.ensure(background("bing"), function(path) got = path end)
Assert.eq(bing_ensures, 1)
Assert.eq(got, bing_path)
Assert.is_true(Background.isFresh(background("bing")))

local myrl = background("myrl")
myrl_ready = false
myrl_ensures = 0
Background.ensure(myrl, function(path) got = path end)
Assert.eq(myrl_ensures, 1)
Assert.eq(got, myrl_path)

Background.invalidate(background("bing"))
Assert.is_false(Background.isFresh(background("bing")))
bing_ensures = 0
Background.ensure(background("bing"), function(path) got = path end)
Assert.eq(bing_ensures, 1)
Assert.eq(got, bing_path)

-- folder：空目录
settings.lock_screen_background = "folder"
files[folder_dir] = { mode = "directory", modification = 1 }
files[folder_dir .. "/__dir__"] = { ".", ".." }
got = "sentinel"
Background.ensure(background("folder"), function(path) got = path end)
Assert.is_nil(got)

-- folder：同一锁屏次数固定一张，次数 +1 换下一张，不落盘任何状态
local wall = folder_dir .. "/a.png"
files[folder_dir] = { mode = "directory", modification = 2 }
files[folder_dir .. "/__dir__"] = { ".", "..", "a.png", "b.jpg", "notes.txt", "._a.png" }
files[wall] = { mode = "file", size = 64 }
files[folder_dir .. "/b.jpg"] = { mode = "file", size = 64 }
files[folder_dir .. "/notes.txt"] = { mode = "file", size = 64 }
files[folder_dir .. "/._a.png"] = { mode = "file", size = 64 }
cycle_stub.lock_cycles = 0
Background.ensure(background("folder"), function(path) got = path end)
local first = got
Assert.is_true(first == wall or first == folder_dir .. "/b.jpg", "只挑图片，不挑 ._ 隐藏文件")
Background.ensure(background("folder"), function(path) got = path end)
Assert.eq(got, first, "同一次数不换")
Assert.eq(background("folder").cache_key(), "0")
cycle_stub.lock_cycles = 1
Background.ensure(background("folder"), function(path) got = path end)
Assert.is_true(got ~= first, "锁屏次数变了才换")
Assert.eq(background("folder").cache_key(), "1")
cycle_stub.lock_cycles = 0
Assert.is_nil(settings.lock_screen_asset_cache)

-- folder 随机：同一轮多次取是同一张，换轮不与上一张重复，只有一张图时照样给
settings.lock_screen_folder_random = true
local last
for cycle = 1, 20 do
    cycle_stub.lock_cycles = cycle
    local pick = Background.resolve(background("folder"))
    Assert.is_true(pick == wall or pick == folder_dir .. "/b.jpg")
    Assert.eq(Background.resolve(background("folder")), pick, "同一轮固定")
    Assert.is_true(pick ~= last, "不连着两次同一张")
    last = pick
end
files[folder_dir] = { mode = "directory", modification = 3 }
files[folder_dir .. "/__dir__"] = { "a.png" }
Assert.eq(Background.resolve(background("folder")), wall)
cycle_stub.lock_cycles = 21
Assert.eq(Background.resolve(background("folder")), wall)
settings.lock_screen_folder_random = nil
cycle_stub.lock_cycles = 0

-- 用户选的文件夹 / 自定义图优先于默认位置
local picked = "/mnt/us/wallpapers"
settings.lock_screen_folder = picked
files[picked] = { mode = "directory", modification = 1 }
files[picked .. "/__dir__"] = { "x.png" }
files[picked .. "/x.png"] = { mode = "file", size = 64 }
Assert.eq(Background.folder(), picked)
Background.ensure(background("folder"), function(path) got = path end)
Assert.eq(got, picked .. "/x.png")
settings.lock_screen_folder = nil
Assert.eq(Background.folder(), folder_dir)

Assert.eq(Background.customImage(), screen_dir .. "/custom.png", "没选过用升级前的位置")
settings.lock_screen_custom_image = "/mnt/us/me.jpg"
files["/mnt/us/me.jpg"] = { mode = "file", size = 64 }
Background.ensure(background("custom"), function(path) got = path end)
Assert.eq(got, "/mnt/us/me.jpg")
settings.lock_screen_custom_image = nil

package.loaded["utils.external"] = nil
package.loaded["source.registry"] = nil
local ready = true
local exts = {}
package.preload["source.registry"] = function()
    return {
        extensions = function() return exts end,
        extensionsReady = function() return ready end,
    }
end
exts[1] = { id = "ext.demo", features = { lockscreen = {
    backgrounds = function()
        return {
            { id = "postcard", label = "明信片", cache_key = function() return "k" end,
                blocks = function(rect) return { { text = "ok", width = rect.w } } end },
            { id = "postcard", label = "重复", blocks = function() return {} end },
            { id = "blank", label = "没画面" },
            { id = "boom", label = "会炸", blocks = function() error("boom") end },
        }
    end,
} } }
local found = Background.find("ext.demo.postcard")
Assert.eq(found.label, "明信片")
Assert.eq(found.cache_key(), "k")
Assert.eq(found.blocks({ w = 8 })[1].text, "ok")
Assert.eq(#Background.find("ext.demo.boom").blocks({}), 0)
Assert.is_nil(Background.find("ext.demo.blank"))
Assert.is_true(Background.validMode("ext.demo.postcard"))
Assert.eq(Background.background("ext.demo.postcard").id, "ext.demo.postcard")
Assert.eq(Background.background("nope").id, "bing")
local saw = 0
for _idx, item in ipairs(Background.options()) do
    if item.value == "ext.demo.postcard" then saw = saw + 1 end
end
Assert.eq(saw, 1, "duplicate background id is skipped")
ready = false
exts[1] = nil
Assert.is_true(Background.resolvable("ext.demo.postcard"))
ready = true
Assert.eq(Background.resolvable("ext.demo.postcard"), false)
Assert.is_true(Background.resolvable("none"))

os.date = original_date
