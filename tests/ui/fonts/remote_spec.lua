--[[--
ui.fonts.remote：远程管理字体页接口。list 带用户字体大小与当前字体；upload 校验文件名、同名、内存后交给
Catalog.installAsync（临时文件所有权移交，拒绝时删掉）；remove 只删用户字体。

@module tests.ui.fonts.remote_spec
--]]

local Assert = require("support.assert")
local Config = require("support.config")

local dir = Config.dir() .. "/fonts_remote_spec"
os.execute("mkdir -p '" .. dir .. "'")
local function touch(path, body)
    local f = assert(io.open(path, "wb"))
    f:write(body or "x")
    f:close()
end
local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() end
    return f ~= nil
end

local installs, deleted = {}, {}
local afford = true
package.loaded["utils.mem"] = { canAfford = function() return afford, "memory insufficient" end }
package.loaded["utils.paths"] = { ensureDir = function() return true end }
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, key)
        local f = io.open(path, "rb")
        if not f then return nil end
        local size = f:seek("end")
        f:close()
        return key == "size" and size or { size = size }
    end,
}
package.loaded["ui.fonts"] = {
    currentId = function() return "Kai.ttf" end,
    settingsFontsDir = function() return dir end,
    userFontPath = function(name) return dir .. "/" .. name end,
    isFile = exists,
    deleteUserFont = function(name)
        if name ~= "Kai.ttf" then return false end
        deleted[#deleted + 1] = name
        return true
    end,
}
package.loaded["ui.fonts.catalog"] = {
    listLocalAsync = function(cb)
        cb({
            { id = "Kai.ttf", name = "楷体", kind = "user" },
            { id = "Web.woff", name = "Web", kind = "user", woff = true },
            { id = "Sys.ttf", name = "系统", kind = "system" },
        })
    end,
    targetFilename = function(item)
        local name = item.filename
        return type(name) == "string" and name:match("^[%w_%-]+%.ttf$") and name or nil
    end,
    installAsync = function(src, filename, cb)
        installs[#installs + 1] = { src = src, filename = filename }
        cb(true, filename)
        return { cancel = function() end }
    end,
}
package.loaded["ui.fonts.remote"] = nil
local Remote = require("ui.fonts.remote")

local function call(method, action, params)
    local status, result
    Remote.handle(method, action, params, function(s, r) status, result = s, r end)
    return status, result
end

-- list
touch(dir .. "/Kai.ttf", "12345")
do
    local status, result = call("GET", "list", {})
    Assert.eq(status, 200)
    local fonts = result.fonts
    Assert.len(fonts, 3)
    Assert.eq(fonts[1].size, 5, "用户字体带大小")
    Assert.is_true(fonts[1].current, "当前界面字体")
    Assert.is_true(fonts[2].woff)
    Assert.is_nil(fonts[2].size, "文件不在就没有大小")
    Assert.is_nil(fonts[3].size, "系统字体不读大小")
    Assert.is_nil(fonts[3].current)
end

-- upload：不认的扩展名拒绝并删掉临时文件
do
    local temp = dir .. "/up1.part"
    touch(temp)
    local status = call("POST", "upload", { temp = temp, name = "evil.exe" })
    Assert.eq(status, 400)
    Assert.is_false(exists(temp), "拒绝时删临时文件")
end

-- upload：同名拒绝，不覆盖正在用的字体
do
    local temp = dir .. "/up2.part"
    touch(temp)
    local status = call("POST", "upload", { temp = temp, name = "Kai.ttf" })
    Assert.eq(status, 409)
    Assert.is_false(exists(temp))
    Assert.len(installs, 0)
end

-- upload：内存不够不开子进程
do
    afford = false
    local temp = dir .. "/up3.part"
    touch(temp)
    local status = call("POST", "upload", { temp = temp, name = "New.ttf" })
    Assert.eq(status, 413)
    Assert.is_false(exists(temp))
    Assert.len(installs, 0)
    afford = true
end

-- upload：正常交给 installAsync
do
    local temp = dir .. "/up4.part"
    touch(temp)
    local status, result = call("POST", "upload", { temp = temp, name = "New.ttf" })
    Assert.eq(status, 200)
    Assert.eq(result.name, "New.ttf")
    Assert.eq(installs[1].src, temp)
    Assert.eq(installs[1].filename, "New.ttf")
    os.remove(temp)
end

-- upload：安装失败把原因带回去
do
    package.loaded["ui.fonts.catalog"].installAsync = function(_src, _filename, cb)
        cb(nil, "字体安装失败")
    end
    local status, result = call("POST", "upload", { temp = dir .. "/none.part", name = "Bad.ttf" })
    Assert.eq(status, 422)
    Assert.eq(result.error, "字体安装失败")
end

-- remove
do
    Assert.eq(call("POST", "remove", { name = "Kai.ttf" }), 200)
    Assert.eq(deleted[1], "Kai.ttf")
    Assert.eq(call("POST", "remove", { name = "Nope.ttf" }), 404)
    Assert.eq(call("POST", "remove", {}), 404, "缺名字")
end

Assert.eq(call("GET", "nope", {}), 404)
Assert.eq(call("POST", "list", {}), 404, "list 只认 GET")

os.execute("rm -rf '" .. dir .. "'")
