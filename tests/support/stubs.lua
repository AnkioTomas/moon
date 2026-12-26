--[[--
KOReader 模块替身：让插件逻辑在裸 LuaJIT 下可 require。

只 stub 测试真正碰到的模块；缺什么再补，别提前造整棵 UI 树。

数据目录：datastorage 指向仓库根 `config` 软链（见 support.config）。

@module tests.support.stubs
--]]

local Stubs = {}

local _queue = {}

local function shellQuote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function commandOk(command)
    local result = os.execute(command)
    return result == true or result == 0
end

local function installIfMissing(name, loader)
    if package.preload[name] or package.loaded[name] then
        return
    end
    package.preload[name] = loader
end

--- 裸 LuaJIT 没有 KOReader 的 lfs 名称；测试只需要基础 POSIX 文件操作。
local function installLfs()
    installIfMissing("libs/libkoreader-lfs", function()
        local lfs = {}

        function lfs.attributes(path, name)
            local quoted = shellQuote(path)
            local pipe = io.popen(
                "(stat -c '%F|%s|%Y' -- " .. quoted
                .. " 2>/dev/null || stat -f '%HT|%z|%m' " .. quoted .. " 2>/dev/null)"
            )
            if not pipe then return nil end
            local line = pipe:read("*l")
            pipe:close()
            if not line then return nil end
            local kind, size, modification = line:match("^([^|]+)|(%d+)|(%d+)$")
            local attr = {
                mode = kind and kind:lower():find("directory", 1, true) and "directory" or "file",
                size = tonumber(size),
                modification = tonumber(modification),
            }
            return name and attr[name] or attr
        end

        lfs.symlinkattributes = lfs.attributes

        function lfs.mkdir(path)
            if commandOk("mkdir -- " .. shellQuote(path) .. " 2>/dev/null") then
                return true
            end
            return nil, "mkdir failed"
        end

        function lfs.rmdir(path)
            return os.remove(path)
        end

        function lfs.dir(path)
            local pipe = assert(io.popen("ls -A1 " .. shellQuote(path) .. " 2>/dev/null"))
            local names = { ".", ".." }
            for name in pipe:lines() do
                names[#names + 1] = name
            end
            pipe:close()
            local index = 0
            local function nextName()
                index = index + 1
                return names[index]
            end
            return nextName, {}
        end

        function lfs.touch(path, atime, mtime)
            local fh = io.open(path, "ab")
            if not fh then return nil, "touch failed" end
            fh:close()
            local timestamp = mtime or atime
            if timestamp and not commandOk(
                "touch -m -d @" .. tostring(math.floor(timestamp)) .. " -- " .. shellQuote(path)
                .. " 2>/dev/null || touch -m -t \"$(date -r "
                .. tostring(math.floor(timestamp)) .. " +%Y%m%d%H%M.%S)\" " .. shellQuote(path)
                .. " 2>/dev/null"
            ) then
                return nil, "touch timestamp failed"
            end
            return true
        end

        function lfs.currentdir()
            local pipe = assert(io.popen("pwd"))
            local path = pipe:read("*l")
            pipe:close()
            return path
        end

        return lfs
    end)
end

local function installFfiUtil()
    installIfMissing("ffi/util", function()
        local util = {}

        function util.template(str, ...)
            local params = { n = select("#", ...), ... }
            if params.n == 0 then return str end
            return (str:gsub("%%([1-9][0-9]?)", function(i)
                return params[tonumber(i)]
            end))
        end

        function util.basename(path)
            local stripped = tostring(path):match(".*[^/]") or "/"
            return stripped:match("([^/]+)$") or "/"
        end

        function util.dirname(path)
            local stripped = tostring(path):gsub("/+$", "")
            local parent = stripped:match("^(.*)/[^/]*$")
            if not parent or parent == "" then return "." end
            return parent
        end

        function util.copyFile(from, to)
            local input, err = io.open(from, "rb")
            if not input then return err end
            local output, out_err = io.open(to, "wb")
            if not output then input:close(); return out_err end
            output:write(input:read("*a"))
            input:close()
            output:close()
        end

        function util.purgeDir(path)
            local lfs = require("libs/libkoreader-lfs")
            local iter, state = lfs.dir(path)
            while true do
                local name = iter(state)
                if not name then break end
                if name ~= "." and name ~= ".." then
                    local full = path .. "/" .. name
                    if lfs.attributes(full, "mode") == "directory" then
                        local ok, err = util.purgeDir(full)
                        if not ok then return ok, err end
                    else
                        local ok, err = os.remove(full)
                        if not ok then return ok, err end
                    end
                end
            end
            return os.remove(path)
        end

        function util.orderedPairs(values)
            local keys = {}
            for key in pairs(values) do keys[#keys + 1] = key end
            table.sort(keys)
            local index = 0
            return function()
                index = index + 1
                local key = keys[index]
                if key ~= nil then return key, values[key] end
            end
        end

        return util
    end)
end

local function installSha2()
    -- 本机有 koreader/ 克隆时 base/ffi/sha2.lua 已在 package.path（纯 Lua，裸 LuaJIT 能跑），用真的
    if package.searchpath("ffi/sha2", package.path) then return end
    installIfMissing("ffi/sha2", function()
        local sha2 = {}

        local function digest(command, value)
            local path = os.tmpname()
            local file = assert(io.open(path, "wb"))
            file:write(value)
            file:close()
            local pipe = assert(io.popen(command .. " " .. shellQuote(path)))
            local line = pipe:read("*l")
            pipe:close()
            os.remove(path)
            return assert(line and line:match("^([0-9a-fA-F]+)")):lower()
        end

        local function hasher(command, value)
            if value ~= nil then return digest(command, value) end
            local chunks = {}
            return function(chunk)
                if chunk ~= nil then
                    chunks[#chunks + 1] = chunk
                    return
                end
                return digest(command, table.concat(chunks))
            end
        end

        function sha2.md5(value)
            return hasher("md5sum", value)
        end

        function sha2.sha1(value)
            return hasher("sha1sum", value)
        end

        function sha2.sha256(value)
            return hasher("sha256sum", value)
        end

        function sha2.hex_to_bin(hex)
            return (hex:gsub("%x%x", function(hh) return string.char(tonumber(hh, 16)) end))
        end

        function sha2.bin_to_hex(bin)
            return (bin:gsub(".", function(c) return string.format("%02x", c:byte()) end))
        end

        -- 同 ffi/sha2 签名：hash_func 回十六进制，HMAC 也回十六进制；md5 / sha1 / sha256 块长都是 64
        function sha2.hmac(hash_func, key, message)
            local bxor = require("bit").bxor
            if #key > 64 then key = sha2.hex_to_bin(hash_func(key)) end
            key = key .. string.rep("\0", 64 - #key)
            local ipad = key:gsub(".", function(c) return string.char(bxor(c:byte(), 0x36)) end)
            local opad = key:gsub(".", function(c) return string.char(bxor(c:byte(), 0x5c)) end)
            return hash_func(opad .. sha2.hex_to_bin(hash_func(ipad .. message)))
        end

        return sha2
    end)
end

local function installLuaSettings()
    installIfMissing("luasettings", function()
        local LuaSettings = {}
        LuaSettings.__index = LuaSettings

        local function serialize(value)
            local kind = type(value)
            if kind == "string" then return string.format("%q", value) end
            if kind == "number" or kind == "boolean" or kind == "nil" then
                return tostring(value)
            end
            assert(kind == "table", "unsupported settings value: " .. kind)
            local parts = { "{" }
            for key, nested in pairs(value) do
                parts[#parts + 1] = "[" .. serialize(key) .. "]=" .. serialize(nested) .. ","
            end
            parts[#parts + 1] = "}"
            return table.concat(parts)
        end

        function LuaSettings:open(path)
            local ok, data = pcall(dofile, path)
            return setmetatable({
                file = path,
                data = ok and type(data) == "table" and data or {},
            }, self)
        end

        function LuaSettings:reset(data)
            self.data = data
            return self
        end

        function LuaSettings:readSetting(key, default)
            if self.data[key] == nil and default ~= nil then self.data[key] = default end
            return self.data[key]
        end

        function LuaSettings:saveSetting(key, value)
            self.data[key] = value
            return self
        end

        function LuaSettings:delSetting(key)
            self.data[key] = nil
            return self
        end

        function LuaSettings:has(key)
            return self.data[key] ~= nil
        end

        function LuaSettings:flush()
            if not self.file then return self end
            local file = assert(io.open(self.file, "w"))
            file:write("-- ", self.file, "\nreturn ", serialize(self.data), "\n")
            file:close()
            return self
        end

        return LuaSettings
    end)
end

local function installLeafStubs()
    installIfMissing("ffi/blitbuffer", function()
        return { COLOR_BLACK = 0, COLOR_WHITE = 255, COLOR_GRAY = 170, COLOR_GRAY_E = 238 }
    end)
    installIfMissing("ffi/posix", function()
        return {}
    end)
    installIfMissing("ffi/posix_h", function()
        require("ffi").cdef([[
            int setenv(const char *, const char *, int);
            int unsetenv(const char *);
            void *malloc(size_t);
            void free(void *);
        ]])
        return true
    end)
    installIfMissing("ui/geometry", function()
        local Geom = {}
        Geom.__index = Geom
        function Geom:new(options)
            return setmetatable(options or {}, self)
        end
        function Geom.boundingBox(boxes)
            local x, y, right, bottom
            for _idx, box in ipairs(boxes) do
                x, y = math.min(x or box.x, box.x), math.min(y or box.y, box.y)
                right = math.max(right or box.x + box.w, box.x + box.w)
                bottom = math.max(bottom or box.y + box.h, box.y + box.h)
            end
            if x then return Geom:new{ x = x, y = y, w = right - x, h = bottom - y } end
        end
        function Geom:intersect(other)
            local x, y = math.max(self.x, other.x), math.max(self.y, other.y)
            local right = math.min(self.x + self.w, other.x + other.w)
            local bottom = math.min(self.y + self.h, other.y + other.h)
            return Geom:new{ x = x, y = y, w = right - x, h = bottom - y }
        end
        return Geom
    end)
    for _idx, name in ipairs({ "ui/widget/linewidget", "ui/widget/container/topcontainer" }) do
        installIfMissing(name, function()
            local Leaf = {}
            function Leaf:new(options)
                return options or {}
            end
            return Leaf
        end)
    end
    installIfMissing("ui/event", function()
        local Event = {}
        function Event:new(name, ...)
            return { handler = "on" .. name, args = { ... } }
        end
        return Event
    end)
    installIfMissing("ui/widget/widget", function()
        local Widget = {}
        Widget.__index = Widget
        function Widget:extend(subclass)
            subclass = subclass or {}
            subclass.__index = subclass
            return setmetatable(subclass, { __index = self })
        end
        function Widget:new(options)
            local o = setmetatable(options or {}, self)
            if o.init then o:init() end
            return o
        end
        function Widget:getSize()
            return self.dimen
        end
        return Widget
    end)
    installIfMissing("ui/widget/container/widgetcontainer", function()
        local WidgetContainer = {}
        WidgetContainer.__index = WidgetContainer
        function WidgetContainer:extend(subclass)
            subclass = subclass or {}
            subclass.__index = subclass
            return setmetatable(subclass, self)
        end
        function WidgetContainer:new(options)
            return setmetatable(options or {}, self)
        end
        function WidgetContainer:getSize()
            return self.dimen or (self[1] and self[1]:getSize()) or { x = 0, y = 0, w = 0, h = 0 }
        end
        function WidgetContainer:paintTo(bb, x, y)
            if self[1] and self[1].paintTo then self[1]:paintTo(bb, x, y) end
        end
        function WidgetContainer:free(full)
            for _, widget in ipairs(self) do
                if widget.free then widget:free(full) end
            end
        end
        return WidgetContainer
    end)
    installIfMissing("ui/widget/verticalspan", function()
        local VerticalSpan = {}
        function VerticalSpan:new(options)
            return options or {}
        end
        return VerticalSpan
    end)
end

local function clearQueue()
    _queue = {}
end

--- 立刻执行（及嵌套调度的）nextTick / scheduleIn 回调
function Stubs.flush()
    local guard = 0
    while #_queue > 0 do
        guard = guard + 1
        if guard > 1000 then
            error("stubs.flush: queue runaway")
        end
        local batch = _queue
        _queue = {}
        for i = 1, #batch do
            batch[i]()
        end
    end
end

function Stubs.reset()
    clearQueue()
end

local function installUIManager()
    package.preload["ui/uimanager"] = function()
        local UIManager = { _window_stack = {} }
        function UIManager:nextTick(fn)
            _queue[#_queue + 1] = fn
        end
        function UIManager:scheduleIn(_delay, fn)
            _queue[#_queue + 1] = fn
        end
        function UIManager:unschedule(fn)
            for i = #_queue, 1, -1 do
                if _queue[i] == fn then
                    table.remove(_queue, i)
                end
            end
        end
        function UIManager:show(widget)
        end
        function UIManager:close(widget)
        end
        function UIManager:avoidFlashOnNextRepaint() end
        function UIManager:setDirty(widget, refresh)
        end
        function UIManager:insertZMQ()
        end
        function UIManager:removeZMQ()
        end
        function UIManager:preventStandby()
        end
        function UIManager:allowStandby()
        end
        UIManager.event_hook = { execute = function() end }
        return UIManager
    end
end

local function installLogger()
    package.preload["logger"] = function()
        -- levels/setLevel 是给真实 dbg.lua 用的：它被 geometry 链间接 require，
        -- 缺了就在 turnOff() 里索引 nil 崩掉整个 spec
        local logger = {
            levels = { dbg = 1, info = 2, warn = 3, err = 4 },
        }
        function logger.dbg() end
        function logger.info() end
        function logger.warn() end
        function logger.error() end
        function logger:setLevel() end
        return logger
    end
end

local function installBookLog()
    package.preload["utils.log"] = function()
        local log = {}
        function log.dbg() end
        function log.info() end
        function log.warn() end
        function log.error() end
        log.err = log.error
        function log.flush() end
        function log.flushSync() end
        return log
    end
end

local function installGettext()
    package.preload["gettext"] = function()
        -- 可索引 callable table：current_lang/translation 供 l10n 模块与测试读写；
        -- __call 保持恒等（返回源串），避免 en 目录合并后污染其它测试的文案断言
        local GetText = {
            current_lang = "zh_CN",
            translation = {},
        }
        return setmetatable(GetText, {
            __call = function(_, s)
                return s
            end,
        })
    end
end

local function installSocketutil()
    package.preload["socketutil"] = function()
        return {
            USER_AGENT = "BookTest/0",
        }
    end
end

--- 裸 LuaJIT 没有 LuaSocket；只补业务直接用到的 gettime。
local function installLuaSocket()
    installIfMissing("socket", function()
        return { gettime = os.clock }
    end)
end

--- rapidjson / json.util 随 KOReader 分发，裸 LuaJIT 装不进来；utils.json 用真的，底下换成最小替身。
local function installJson()
    package.preload["rapidjson"] = function()
        local JSON = require("support.json_stub")
        return {
            null = JSON.null,
            array = function(t) return setmetatable(t or {}, JSON.array_mt) end,
            encode = JSON.encode,
            decode = function(text)
                local ok, value = pcall(JSON.decode, text)
                if not ok then return nil, value end
                return value
            end,
        }
    end
    package.preload["json.util"] = function()
        return {
            null = function() end,
            IsArray = function(t)
                local meta = getmetatable(t)
                if meta and meta.__is_luajson_array then return true end
                if #t == 0 then return false end
            end,
        }
    end
end

--- 把 DataStorage 指到测试沙箱数据目录（support.config，非模拟器 config/）
local function installDataStorage()
    package.preload["datastorage"] = function()
        local Config = require("support.config")
        local dir = Config.dir()
        local DS = {}
        function DS:getDataDir()
            return dir
        end
        function DS:getFullDataDir()
            return dir
        end
        function DS:getSettingsDir()
            return dir .. "/settings"
        end
        function DS:getDocSettingsDir()
            return dir .. "/docsettings"
        end
        function DS:getDocSettingsHashDir()
            return dir .. "/hashdocsettings"
        end
        function DS:getHistoryDir()
            return dir .. "/history"
        end
        function DS:getPatchesDir()
            return dir .. "/patches"
        end
        return DS
    end
end

function Stubs.install()
    -- 先接线数据目录与 native 库，再装其它 stub
    local Config = require("support.config")
    local has_native = Config.setupNativePath()
    local frontend = io.open(Config.root() .. "/koreader/frontend/ui/uimanager.lua", "r")
    local has_frontend = frontend ~= nil
    if frontend then frontend:close() end
    Config.installUtilStub()
    if not has_native then
        installLfs()
        installSha2()
    end
    if not has_frontend then
        installFfiUtil()
        installLuaSettings()
        installLeafStubs()
        installIfMissing("version", function()
            return { getShortVersion = function() return "test" end }
        end)
    end
    installUIManager()
    installIfMissing("pluginshare", function() return {} end)
    -- 真实 doccache 顶层会 dlopen mupdf，没有完整 native 库的机器上直接炸。
    installIfMissing("document/doccache", function() return { cached = {} } end)
    installIfMissing("ui/network/manager", function()
        return {
            isOnline = function() return true end,
            isConnected = function() return true end,
            runWhenOnline = function(_, fn)
                if fn then fn() end
            end,
            runWhenConnected = function(_, fn)
                if fn then fn() end
            end,
        }
    end)
    -- 真实 pluginloader 顶层会拉起整套 UI；源注册表只读 enabled_plugins，用例按需塞 { path = ... }。
    installIfMissing("pluginloader", function()
        return { enabled_plugins = {} }
    end)
    installLogger()
    installBookLog()
    installGettext()
    installSocketutil()
    installLuaSocket()
    installJson()
    installDataStorage()
    -- 离线 LuaJIT 无 LUA52COMPAT，缺 table.pack（ffi/util.template 需要）
    if not table.pack then
        table.pack = function(...)
            return { n = select("#", ...), ... }
        end
    end
    clearQueue()
end

return Stubs
