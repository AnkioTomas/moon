--[[-- features.marketplace.relay：远程管理页下发的安装 / 删除排队执行，结果留给页面取；主题直接上传。 --]]

local Assert = require("support.assert")

local Json = require("support.json_stub")
package.preload["json"] = function() return Json end

local posts = {}
package.preload["http.request"] = function()
    return {
        get = function() error("relay 测试只发 POST") end,
        post = function(url, body, opts, cb)
            posts[#posts + 1] = { url = url, body = Json.decode(body), opts = opts, cb = cb }
            return { cancel = function() posts[#posts].cancelled = true end }
        end,
        ok = function(code) return type(code) == "number" and code >= 200 and code < 300 end,
        request = function(opts, cb)
            posts[#posts + 1] = { url = opts.url, body = nil, opts = opts, cb = cb, file = opts.body_file }
            return { cancel = function() posts[#posts].cancelled = true end }
        end,
    }
end

local timers = {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, fn) timers[#timers + 1] = fn end,
        unschedule = function(_self, fn)
            for i = #timers, 1, -1 do
                if timers[i] == fn then table.remove(timers, i) end
            end
        end,
        nextTick = function() end,
    }
end
package.preload["ui.guard"] = function()
    return { wrap = function(_name, fn) return fn end }
end
local tmp_root = os.getenv("TMPDIR") or "/tmp"
if tmp_root:sub(-1) ~= "/" then tmp_root = tmp_root .. "/" end
local font_dir = tmp_root .. "moon-relay-share-fonts"
os.execute('rm -rf "' .. font_dir .. '" && mkdir -p "' .. font_dir .. '"')

local removed_plugins, removed_fonts = {}, {}
package.preload["ui.fonts"] = function()
    return {
        settingsFontsDir = function() return font_dir end,
        deleteUserFont = function(filename)
            if filename ~= "song.ttf" then return false end
            removed_fonts[#removed_fonts + 1] = filename
            return true
        end,
    }
end

package.preload["utils.device"] = function() return { name = function() return "书房的月读" end } end
package.preload["device"] = function() return { model = "KindlePaperWhite5" } end
package.preload["bookversion"] = function() return "1.2.3" end
package.preload["version"] = function() return { getShortVersion = function() return "v2025.10" end } end

local installed_plugins, installed_fonts = {}, {}
local listed_plugins = {
    {
        local_plugin = { name = "nice.koplugin", version = "0.9" },
        plugin = { uid = "github:Acme/nice", version = "1.2.0" },
    },
}
package.preload["features.marketplace.client"] = function()
    return {
        BASE_URL = "https://moon-store.ankio.net",
        decodeJson = function(text) return Json.decode(text) end,
        getDetail = function(uid, cb) cb({ uid = uid, release_assets = { { name = "nice.zip" } } }) end,
        getJson = function(path, cb)
            local uid = path:match("([^/]+)$")
            cb({ data = { uid = uid, name = "宋", filename = "song.ttf", size_bytes = 3 } })
        end,
    }
end
package.preload["features.marketplace.install"] = function()
    return {
        assets = function(plugin) return plugin.release_assets end,
        isAssetName = function() return true end,
        plan = function(plugin) return { version = "1.0", uid = plugin.uid } end,
        record = function() return true end,
        perform = function(plan, _progress, cb)
            installed_plugins[#installed_plugins + 1] = plan.uid
            cb(true, "nice.koplugin")
        end,
    }
end
package.preload["features.marketplace.installed"] = function()
    return {
        supported = function() return listed_plugins end,
        remember = function() end,
        remove = function(_root, dir_name)
            if dir_name == "book.koplugin" then return nil, "reserved" end
            removed_plugins[#removed_plugins + 1] = dir_name
            return true
        end,
    }
end
package.preload["ui.fonts.catalog"] = function()
    return {
        downloadToUserAsync = function(item, _progress, cb)
            installed_fonts[#installed_fonts + 1] = item.url
            cb(true, item.filename)
        end,
    }
end

-- 后台任务队列：默认立刻执行；hold 时先攒着，release 再跑。
local tasks, hold, held = {}, false, {}
package.preload["workers.tasks"] = function()
    return {
        enqueue = function(spec)
            tasks[#tasks + 1] = spec
            local function go()
                spec.run(function() end, function(result) spec.on_done(result) end)
            end
            if hold then held[#held + 1] = go else go() end
            return spec
        end,
    }
end
local function release()
    local due = held
    held = {}
    for _idx, go in ipairs(due) do go() end
end

package.preload["moonbeautify.themes.theme"] = function()
    return {
        list = function() return { "春日" } end,
        importZip = function() return true, "春日" end,
        delete = function() return true end,
        export = function(name, destDir)
            if name ~= "春日" then return false, "missing" end
            local path = destDir .. "/春日.zip"
            local f = assert(io.open(path, "wb"))
            f:write("zip")
            f:close()
            return true, path
        end,
    }
end

local store_cfg = {}
package.preload["utils.settings"] = function()
    return {
        get = function() return store_cfg end,
        save = function() end,
    }
end

local marked = {}
Json.util = {
    InitArray = function(list)
        marked[list] = true
        return list
    end,
}

local Link = require("features.marketplace.link")
local Relay = require("features.marketplace.relay")

local function job(id) return Relay.snapshot().jobs[id] end

-- 清单：设备信息和插件的更新判断都由月读给出。
local snap = Relay.snapshot()
Assert.eq("书房的月读", snap.device.name)
Assert.eq("KindlePaperWhite5", snap.device.model)
Assert.eq("1.2.3", snap.device.moon)
Assert.eq("v2025.10", snap.device.koreader)
Assert.eq(1, #snap.plugins)
Assert.eq("nice.koplugin", snap.plugins[1].name)
Assert.eq("github:Acme/nice", snap.plugins[1].uid)
Assert.eq(true, snap.plugins[1].update, "版本新旧只由月读判断")
Assert.eq(0, #snap.fonts)
Assert.is_true(marked[snap.fonts], "空字体清单必须标成 JSON 数组")
Assert.is_nil(marked[snap.plugins], "非空清单保持原表")

-- 非法参数当场拒绝。
Assert.eq("uid", select(2, Relay.submit("drop", "font", "a", nil, nil)))
Assert.eq("uid", select(2, Relay.submit("install", "other", "a", nil, nil)))
Assert.eq("uid", select(2, Relay.submit("install", "font", "", nil, nil)))

-- 安装插件和字体：每件一条后台任务，任务名用页面带来的名字，没有就用编号。
local pid = Relay.submit("install", "plugin", "github:Acme/nice", nil, "好插件")
local fid = Relay.submit("install", "font", "f_ab")
local bid = Relay.submit("install", "font", "../etc")
Assert.eq(true, type(pid) == "string" and #pid == 16)
Assert.eq("github:Acme/nice", installed_plugins[1])
Assert.eq("https://moon-store.ankio.net/api/v1/store/fonts/f_ab/download", installed_fonts[1])
Assert.eq("download", tasks[1].kind)
Assert.eq("relay\0" .. pid, tasks[1].key)
Assert.eq("安装", tasks[1].label)
Assert.eq("好插件", tasks[1].title)
Assert.eq("f_ab", tasks[2].title)
Assert.eq("done", job(pid).state)
Assert.eq("done", job(fid).state)
Assert.eq("failed", job(bid).state)
Assert.eq("uid", job(bid).error)

-- 卸载插件、删除字体；月读本身和不存在的字体删不掉。
local r1 = Relay.submit("remove", "plugin", "nice.koplugin")
local r2 = Relay.submit("remove", "plugin", "book.koplugin")
local r3 = Relay.submit("remove", "font", "song.ttf", nil, "宋体")
local r4 = Relay.submit("remove", "font", "../x.ttf")
Assert.eq("删除", tasks[4].label)
Assert.eq(1, #removed_plugins)
Assert.eq("nice.koplugin", removed_plugins[1])
Assert.eq(1, #removed_fonts)
Assert.eq("song.ttf", removed_fonts[1])
Assert.eq("done", job(r1).state)
Assert.eq("reserved", job(r2).error)
Assert.eq("done", job(r3).state)
Assert.eq("宋体", job(r3).name)
Assert.eq("missing", job(r4).error)

-- 排队：一次只交一件给后台任务，前一件做完才交下一件。
hold = true
local q1 = Relay.submit("install", "font", "f_cd")
local q2 = Relay.submit("install", "font", "f_ef")
Assert.eq("queued", job(q1).state)
Assert.eq("queued", job(q2).state)
Assert.eq(1, #held)
release()
Assert.eq("done", job(q1).state)
Assert.eq(1, #held)
release()
Assert.eq("done", job(q2).state)
Assert.eq("https://moon-store.ankio.net/api/v1/store/fonts/f_ef/download", installed_fonts[#installed_fonts])
hold = false

-- 个人令牌：只收 64 位十六进制。
local device_token = string.rep("ab", 32)
Assert.eq(false, Relay.saveToken("short"))
Assert.eq(false, Relay.saveToken(nil))
Assert.eq(true, Relay.saveToken(device_token))
Assert.eq(device_token, store_cfg.store_token)

local share_err
local posts_before = #posts
store_cfg.store_token = nil
Relay.shareTheme("春日", function(err) share_err = err end)
Assert.eq("login", share_err)
Assert.eq(posts_before, #posts, "没令牌不上传")

Relay.shareTheme("../春日", function(err) share_err = err end)
Assert.eq("uid", share_err)

store_cfg.store_token = device_token
Relay.shareTheme("新主题", function(err) share_err = err end)
Assert.eq("missing", share_err)
Assert.eq(posts_before, #posts, "没有这个主题不上传")

share_err = "pending"
Relay.shareTheme("春日", function(err) share_err = err or "ok" end)
local uploaded = posts[#posts]
Assert.eq(true, uploaded.url:find("/api/v1/store/themes?name=", 1, true) ~= nil)
Assert.eq("Bearer " .. device_token, uploaded.opts.headers.Authorization)
Assert.eq("application/octet-stream", uploaded.opts.headers["Content-Type"])
Assert.eq(3, uploaded.opts.body_size)
Assert.eq("pending", share_err, "请求没回来不算交完")
Relay.shareTheme("春日", function(err) share_err = err end)
Assert.eq("busy", share_err)
uploaded.cb({ code = 200, body = '{"ok":false,"error":"无效主题包"}' }, nil)
Assert.eq("无效主题包", share_err)
Assert.eq(nil, io.open(uploaded.file, "rb"), "导出的 zip 传完就删")

share_err = "pending"
Relay.shareTheme("春日", function(err) share_err = err or "ok" end)
uploaded = posts[#posts]
uploaded.cb({ code = 200, body = '{"ok":true}' }, nil)
Assert.eq("ok", share_err)


-- 编号 / 名称校验。
Assert.eq(true, Link.pluginUid("github:Acme/nice"))
Assert.eq(false, Link.pluginUid("../x"))
Assert.eq(true, Link.fontUid("f_ab12"))
Assert.eq(false, Link.fontUid("../etc"))
Assert.eq(true, Link.themeUid("t_ab12"))
Assert.eq(true, Link.themeName("春日"))
Assert.eq(false, Link.themeName("../春日"))
