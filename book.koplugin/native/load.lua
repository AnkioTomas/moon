--[[--
C 动态库加载。

每个库一个子目录：`native/<name>/`，只入库源码（`<name>.c`）。
产物名：`libmoon_<name>_<tag>_v1.<ext>`，由 `tools/build_native.sh` 或 Release CI 生成，不进 git。
  tag  由运行时平台决定（见 `Native.tag`）
  ext  Windows=dll，macOS/iOS=dylib，其余=so

发布包带各平台动态库；`.c` / `.h` 由 `tools/package.sh` 剔除。
Android 共享存储经常 noexec，先复制到应用私有目录再 `dlopen`。
加载失败或 `test` 返回假时返回 nil，调用方走 Lua 回退。

@module native.load
--]]

local ffi = require("ffi")

local Native = {}

local ROOT = (debug.getinfo(1, "S").source:match("^@(.*)/native/[^/]+$") or ".")
local cache = {} -- name → lib | false

local function fileSize(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local size = file:seek("end")
    file:close()
    return size
end

local function copyFile(src, dest)
    local inn = io.open(src, "rb")
    if not inn then return false end
    local data = inn:read("*a")
    inn:close()
    local tmp = dest .. ".tmp"
    local out = io.open(tmp, "wb")
    if not out then return false end
    local written = out:write(data)
    out:close()
    if not written then
        os.remove(tmp)
        return false
    end
    os.remove(dest)
    if os.rename(tmp, dest) then return true end
    os.remove(tmp)
    return false
end

local function sameBytes(a, b)
    local fa, fb = io.open(a, "rb"), io.open(b, "rb")
    if not fa or not fb then
        if fa then fa:close() end
        if fb then fb:close() end
        return false
    end
    local same = fa:read("*a") == fb:read("*a")
    fa:close()
    fb:close()
    return same
end

--- 当前进程应加载的库标签（与构建脚本产物名一致）。
---@return string
function Native.tag()
    local arch = ffi.arch -- arm / arm64 / x86 / x64
    if ffi.os == "Windows" then
        if arch == "x64" then return "windows-x64" end
        if arch == "x86" then return "windows-x86" end
        return "windows-" .. arch
    end
    if ffi.os == "Linux" and os.getenv("IS_ANDROID") then
        return "android-" .. arch
    end
    if ffi.os == "OSX" then
        -- 官方 LuaJIT 把 iOS 也报成 OSX；用 /var/mobile 区分真机。
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        if ok and lfs.attributes("/var/mobile", "mode") == "directory" then
            return "ios-" .. arch
        end
        return "osx-" .. arch
    end
    -- Linux：Kindle / Kobo / 桌面。arm 必须按 softfp/hardfp 选，混用会崩。
    if arch == "arm" then
        return ffi.abi("hardfp") and "linux-armhf" or "linux-armel"
    end
    if arch == "arm64" then return "linux-arm64" end
    if arch == "x64" then return "linux-x64" end
    if arch == "x86" then return "linux-x86" end
    return "linux-" .. arch
end

---@return string
function Native.ext()
    if ffi.os == "Windows" then return "dll" end
    if ffi.os == "OSX" then return "dylib" end
    return "so"
end

local function libPath(name, filename)
    local src = ROOT .. "/native/" .. name .. "/" .. filename
    if not fileSize(src) then return nil end
    if not (ffi.os == "Linux" and os.getenv("IS_ANDROID")) then return src end
    local ok, android = pcall(require, "android")
    if not ok or type(android.dir) ~= "string" or android.dir == "" then return src end
    local dest = android.dir .. "/" .. filename
    if not sameBytes(src, dest) and not copyFile(src, dest) then return src end
    pcall(ffi.cdef, "int chmod(const char *path, int mode);")
    pcall(ffi.C.chmod, dest, 448)
    return dest
end

--- 打开 `native/<name>/libmoon_<name>_<tag>_v1.<ext>`。
---@param name string
---@param cdef string|nil
---@param test fun(lib: ffi.cdata*): boolean|nil
---@return ffi.cdata*|nil
function Native.open(name, cdef, test)
    local hit = cache[name]
    if hit ~= nil then return hit or nil end
    cache[name] = false
    local filename = "libmoon_" .. name .. "_" .. Native.tag() .. "_v1." .. Native.ext()
    local path = libPath(name, filename)
    if not path then return nil end
    if cdef then pcall(ffi.cdef, cdef) end
    local ok, lib = pcall(ffi.load, path)
    if not ok then return nil end
    if test and not test(lib) then return nil end
    cache[name] = lib
    return lib
end

--- 插件根目录（含 `native/` 的那一层）。
---@return string
function Native.root()
    return ROOT
end

return Native
