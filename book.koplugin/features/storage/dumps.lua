--[[--
Kindle 用户存储根目录上的崩溃转储与 Indexer 诊断文件。

手工列表：只扫 `Device.home_dir`（官方为 `/mnt/us`）顶层的 Indexer 诊断与
完整命名的 cvm 崩溃转储，列出后由用户选择删除。
自动清理（`autoScan` / `autoCleanAsync`）：范围更宽——用户存储根与 documents
顶层已知命名的 cvm 崩溃转储（`.core`、`_crash*.tgz` / `_crash*.txt`、`.sdr`）直接删，不列给用户看；
只看 `cvm_` 前缀会误删用户自建的同前缀文件 / 目录，所以按后缀收紧。
由桌面打开 1 分钟后的定时器触发。

两者都不递归子目录、不跟随符号链接、不把普通 `*.txt` / `*.core` 算进来。
目录、越界路径和已替换的文件都不能删。测试可注入 roots，避免碰到真实设备。

@module koplugin.book.features.storage.dumps
--]]

local lfs = require("libs/libkoreader-lfs")

local Dumps = {}

--- 测试注入的扫描根；生产代码不要设。
Dumps._roots = nil

--- 只认这两种已知文件名；模式整串锚定，带路径分隔或相对段的名字匹配不上。
---@param name string
---@return boolean
function Dumps.isDumpName(name)
    return name:match("^Indexer_Dump_%d+%.txt$") ~= nil or name:match("^cvm_%d+_[%w._%-]+%.core$") ~= nil
end

--- 自动清理只认已知的 cvm 崩溃转储命名，不认任意 cvm_ 前缀：
--- 用户在 /mnt/us 或 documents 顶层自建的 cvm_ 文件 / 目录不能被静默删掉。
--- 收：cvm_*.core（含 .core 目录）、cvm_*_crash*.tgz / cvm_*_crash*.txt 边车、对应的 cvm_*.sdr 目录。
--- 比手工列表的完整 .core 名宽，crash 边车文件也归它管。
---@param name string
---@return boolean
function Dumps.isCvmName(name)
    if type(name) ~= "string" or not name:match("^cvm_.") then return false end
    if name:match("%.core$") or name:match("%.sdr$") then return true end
    return name:match("_crash.*%.tgz$") ~= nil or name:match("_crash.*%.txt$") ~= nil
end

---@param path string
---@return string|nil
local function trimSlash(path)
    path = path:gsub("/+", "/"):gsub("/$", "")
    return path ~= "" and path or nil
end

--- Kindle 官方用户存储根：`Device.home_dir`（device.lua 中为 `/mnt/us`）。
--- 非 Kindle 不扫，以免在模拟器或其它设备上误扫家目录。
---@return string[]
function Dumps.defaultRoots()
    if Dumps._roots then return Dumps._roots end
    local Device = require("device")
    if not Device:isKindle() then return {} end
    local home = trimSlash(Device.home_dir)
    if not home or lfs.attributes(home, "mode") ~= "directory" then return {} end
    return { home }
end

--- 自动清理的扫描根：用户存储根 + documents 顶层。crash 边车（.tgz/.txt）落在
--- documents 下，只扫根目录会漏掉它们。
---@return string[]
function Dumps.autoRoots()
    if Dumps._roots then return Dumps._roots end
    local Device = require("device")
    if not Device:isKindle() then return {} end
    local home = trimSlash(Device.home_dir)
    if not home or lfs.attributes(home, "mode") ~= "directory" then return {} end
    local roots = { home }
    local docs = home .. "/documents"
    if lfs.attributes(docs, "mode") == "directory" then roots[#roots + 1] = docs end
    return roots
end

---@param path string
---@param root string
---@param allow_cvm boolean|nil 自动清理范围：已知命名的 cvm 转储即可，不必是完整 .core 名
---@return boolean
function Dumps.isInsideRoot(path, root, allow_cvm)
    path, root = trimSlash(path), trimSlash(root)
    if not path or not root then return false end
    local function known(n) return Dumps.isDumpName(n) or (allow_cvm and Dumps.isCvmName(n)) end
    local name = path:match("([^/]+)$")
    if not name or path ~= root .. "/" .. name or not known(name) then
        return false
    end
    local ffiUtil = require("ffi/util")
    local real_root = trimSlash(ffiUtil.realpath(root) or root)
    local real_path = ffiUtil.realpath(path)
    if not real_path then
        return true
    end
    real_path = trimSlash(real_path)
    local real_parent = real_path:match("^(.*)/[^/]+$")
    local real_name = real_path:match("([^/]+)$")
    return real_parent == real_root and real_name == name and known(real_name)
end

--- 同步扫描（给子进程和测试用）。只看根目录顶层普通文件。
---@param roots string[]|nil
---@return { items: table[], total: number, count: number }
function Dumps.scan(roots)
    local items, total = {}, 0
    for _idx, root in ipairs(roots or Dumps.defaultRoots()) do
        root = trimSlash(root)
        if root and lfs.attributes(root, "mode") == "directory" then
            for name in lfs.dir(root) do
                local path = root .. "/" .. name
                -- symlinkattributes 对符号链接给 link，只收普通文件
                local link = Dumps.isDumpName(name) and lfs.symlinkattributes(path)
                if link and link.mode == "file" then
                    items[#items + 1] = {
                        path = path, root = root, name = name,
                        size = link.size, mtime = link.modification, ino = link.ino, dev = link.dev,
                    }
                    total = total + link.size
                end
            end
        end
    end
    table.sort(items, function(a, b) return a.path < b.path end)
    return { items = items, total = total, count = #items }
end

--- 同步扫描自动清理范围：各根顶层已知命名的 cvm 转储文件与目录（.sdr 边车整目录删），
--- 跳过符号链接。
---@param roots string[]|nil
---@return { items: table[], total: number, count: number }
function Dumps.autoScan(roots)
    local items, total = {}, 0
    for _idx, root in ipairs(roots or Dumps.autoRoots()) do
        root = trimSlash(root)
        if root and lfs.attributes(root, "mode") == "directory" then
            for name in lfs.dir(root) do
                if Dumps.isCvmName(name) then
                    local path = root .. "/" .. name
                    local link = lfs.symlinkattributes(path)
                    if link and link.mode == "file" then
                        items[#items + 1] = {
                            path = path, root = root, name = name, allow_cvm = true,
                            size = link.size, mtime = link.modification, ino = link.ino, dev = link.dev,
                        }
                        total = total + link.size
                    elseif link and link.mode == "directory" then
                        items[#items + 1] = {
                            path = path, root = root, name = name, allow_cvm = true, dir = true,
                            size = 0, mtime = link.modification,
                        }
                    end
                end
            end
        end
    end
    table.sort(items, function(a, b) return a.path < b.path end)
    return { items = items, total = total, count = #items }
end

--- 自动清理：子进程里扫描并直接删除，不弹列表、不要确认、不提醒用户。
---@param cb fun(result: { removed: number, bytes: number }|nil)
---@param roots string[]|nil
---@return { cancel: fun() }
function Dumps.autoCleanAsync(cb, roots)
    return require("workers.job").run(function()
        local result = Dumps.autoScan(roots)
        local removed, bytes = 0, 0
        for _idx, item in ipairs(result.items) do
            if item.dir then
                if require("utils.fs").removeTree(item.path) then removed = removed + 1 end
            elseif Dumps.remove(item) then
                removed = removed + 1
                bytes = bytes + (item.size or 0)
            end
        end
        return { removed = removed, bytes = bytes }
    end, {
        name = "storage.dumps.auto", kind = "light",
        -- 活儿很轻（列目录 + unlink）；FUSE 卡死时别让这个槽永远挂着。
        timeout = 300,
        on_done = cb,
        on_failed = function(err)
            require("utils.log").warn("book storage dumps auto-clean failed", err)
            cb(nil)
        end,
    })
end

--- 子进程扫描，避免卡 UI。
---@param cb fun(result: table|nil)
---@param roots string[]|nil
---@return { cancel: fun() }
function Dumps.scanAsync(cb, roots)
    roots = roots or Dumps.defaultRoots()
    return require("workers.job").run(function()
        return require("features.storage.dumps").scan(roots)
    end, {
        name = "storage.dumps", kind = "light",
        on_done = cb,
        on_failed = function(err)
            require("utils.log").warn("book storage dumps scan failed", err)
            cb(nil)
        end,
    })
end

--- 删除前重验：仍是范围内的普通文件，且没有被换成别的文件。
---@param item table scan 给出的条目
---@return string|nil err missing / replaced / not_file / out_of_scope
function Dumps.verify(item)
    if not Dumps.isInsideRoot(item.path, item.root, item.allow_cvm) then return "out_of_scope" end
    local link = lfs.symlinkattributes(item.path)
    if not link then return "missing" end
    if link.mode ~= "file" then return "not_file" end
    if link.ino ~= item.ino or link.dev ~= item.dev or link.size ~= item.size
        or link.modification ~= item.mtime then
        return "replaced"
    end
    return nil
end

--- 删除单个已校验文件。不会删目录，不会跟随符号链接。
---@param item table
---@return boolean ok
---@return string|nil err
function Dumps.remove(item)
    local err = Dumps.verify(item)
    if err then return false, err end
    local ok = os.remove(item.path)
    local still = lfs.symlinkattributes(item.path)
    if still or not ok then return false, "failed" end
    return true
end

--- 逐项删除，互不影响。
---@param items table[]
---@return { removed: table[], errors: { item: table, err: string }[] }
function Dumps.removeMany(items)
    local removed, errors = {}, {}
    for _idx, item in ipairs(items) do
        local ok, err = Dumps.remove(item)
        if ok then
            removed[#removed + 1] = item
        else
            errors[#errors + 1] = { item = item, err = err }
        end
    end
    return { removed = removed, errors = errors }
end

return Dumps
