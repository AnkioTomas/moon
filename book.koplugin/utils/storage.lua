--[[--
存储根发现与不可读父目录补全（Android 外置存储卡 /storage/XXXX-XXXX）。

Android 6+ 上 /storage/emulated 通常不可读（lfs.dir 报 EACCES），/storage 也常不可读或漏列外置卡，
但 /storage/emulated/0 与 /storage/XXXX-XXXX 本身可读。路径选择器向上翻层或列出 /storage 时，
结合 Device:hasExternalSD()、android 扩展接口与 /proc/mounts 补出已知可读子目录，不让用户困在机身存储内。

@module koplugin.book.utils.storage
--]]

local lfs = require("libs/libkoreader-lfs")

local Storage = {}

--- 挂载表路径（测试可改）。
Storage.MOUNTS_FILE = "/proc/mounts"

local MOUNT_PREFIXES = {
    "/storage/",
    "/mnt/media_rw/",
    "/mnt/extsd",
}

local IGNORED_MOUNTS = {
    ["/storage/emulated"] = true,
    ["/storage/emulated/obb"] = true,
    ["/storage/self"] = true,
    ["/storage/self/primary"] = true,
}

---@param path string|nil
---@return string
function Storage.normalize(path)
    if type(path) ~= "string" or path == "" then return "/" end
    local clean = path:gsub("/+$", "")
    return clean == "" and "/" or clean
end

---@param path string
---@return string
function Storage.parent(path)
    local clean = Storage.normalize(path)
    local up = clean:match("^(.*)/[^/]+$")
    return (up == nil or up == "") and "/" or up
end

---@param path string|nil
---@return boolean
function Storage.isReadableDir(path)
    if type(path) ~= "string" or path == "" then return false end
    if lfs.attributes(path, "mode") ~= "directory" then return false end
    local ok = pcall(lfs.dir, path)
    return ok
end

---@param mp string
---@return boolean
local function isExternalMount(mp)
    if IGNORED_MOUNTS[mp] then return false end
    for _idx, prefix in ipairs(MOUNT_PREFIXES) do
        if mp:sub(1, #prefix) == prefix then return true end
    end
    return false
end

---@param s string
---@return string
local function unescapeMount(s)
    return (s:gsub("\\(%d%d%d)", function(oct)
        local code = tonumber(oct, 8)
        return code and string.char(code) or ("\\" .. oct)
    end))
end

--- 返回当前设备已知可读的存储根目录列表（已去重、排序）。
---@return string[]
function Storage.roots()
    local seen, out = {}, {}
    local function add(path)
        if type(path) ~= "string" or path == "" then return end
        local clean = Storage.normalize(path)
        if clean == "/" or seen[clean] then return end
        if Storage.isReadableDir(clean) then
            seen[clean] = true
            out[#out + 1] = clean
        end
    end

    local ok_dev, Device = pcall(require, "device")
    if ok_dev and type(Device) == "table" then
        if type(Device.hasExternalSD) == "function" then
            local ok_sd, sd = pcall(Device.hasExternalSD, Device)
            if ok_sd then add(sd) end
        end
        if type(Device.home_dir) == "string" then add(Device.home_dir) end
    end

    local ok_and, android = pcall(require, "android")
    if ok_and and type(android) == "table" then
        if type(android.getExternalStoragePath) == "function" then
            local ok_p, p = pcall(android.getExternalStoragePath)
            if ok_p then add(p) end
        end
        if type(android.getExternalSdPath) == "function" then
            local ok_p, p = pcall(android.getExternalSdPath)
            if ok_p then add(p) end
        end
    end

    local fh = Storage.MOUNTS_FILE and io.open(Storage.MOUNTS_FILE, "r") or nil
    if fh then
        for line in fh:lines() do
            local mp = line:match("^%S+%s+(%S+)")
            if mp then
                mp = Storage.normalize(unescapeMount(mp))
                if isExternalMount(mp) then add(mp) end
            end
        end
        fh:close()
    end

    table.sort(out)
    return out
end

--- 在 dir 下根据已知存储根和已访问路径合成直接子目录名（去重、排序）。
---@param dir string
---@param remembered table<string, boolean>|string[]|nil
---@return string[]
function Storage.syntheticChildren(dir, remembered)
    local base = Storage.normalize(dir)
    local prefix = base == "/" and "/" or (base .. "/")
    local seen, names = {}, {}

    local function consider(path)
        if type(path) ~= "string" then return end
        local clean = Storage.normalize(path)
        if clean:sub(1, #prefix) ~= prefix or #clean <= #prefix then return end
        local rest = clean:sub(#prefix + 1)
        local child = rest:match("^([^/]+)")
        if child and child ~= "" and child ~= "." and child ~= ".." and not seen[child] then
            seen[child] = true
            names[#names + 1] = child
        end
    end

    for _idx, root in ipairs(Storage.roots()) do
        consider(root)
    end
    if type(remembered) == "table" then
        for k, v in pairs(remembered) do
            if type(k) == "string" and v then
                consider(k)
            elseif type(v) == "string" then
                consider(v)
            end
        end
    end

    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    return names
end

return Storage
