--[[--
第三方插件安装：从 moon-store 返回的 Release zip 资产下载安装，复用 utils.plugin_install
的路径安全、暂存与回滚机制。解压后拒绝覆盖月读核心（book.koplugin），并把真实安装目录名回传给调用方。

@module koplugin.book.features.marketplace.install
--]]

local InstallCore = require("utils.plugin_install")
local Installed = require("features.marketplace.installed")
local Catalog = require("features.marketplace.catalog")
local Version = require("utils.version")
local Paths = require("utils.paths")
local Job = require("workers.job")
local Request = require("http.request")

local MarketInstall = {}

-- 插件目录全进程共享：同一时刻只允许一个安装在写。
local busy = false

--- KOReader 插件目录（月读的同级目录）。禁止把第三方插件写进 book.koplugin 内部。
---@param plugin_root string
---@return string|nil
---@return string|nil err
function MarketInstall.pluginsParent(plugin_root)
    local parent = Installed.parent(plugin_root)
    if not parent then return nil, "plugin_root" end
    return parent
end

---@param name any
---@return boolean
function MarketInstall.isReservedName(name)
    return Installed.RESERVED_DIRS[name] == true
end

--- 资产文件名：zip 基名。商店收下的官方 zip 都能装，只拒路径、控制字符和过长的名字。
---@param value any
---@return boolean
function MarketInstall.isAssetName(value)
    if type(value) ~= "string" or #value < 5 or #value > 200 then return false end
    if value:find("[/\\]") or value:find("..", 1, true) or value:find("[%z%c]") then return false end
    return value:lower():sub(-4) == ".zip"
end

---@param url any
---@return boolean
local function isSafeHttpUrl(url)
    if type(url) ~= "string" or url == "" then return false end
    if url:find("[%s%c]") then return false end
    return url:match("^https://[^/]+/") ~= nil
end

--- 提取插件可用的 Release zip 资产列表（支持单包与多包自选）。
---@param plugin table|nil
---@return table[]
function MarketInstall.assets(plugin)
    if type(plugin) ~= "table" then return {} end
    local out, seen = {}, {}
    local function add(name, url)
        if not isSafeHttpUrl(url) then return end
        local clean_name = MarketInstall.isAssetName(name) and name or nil
        if not clean_name then
            local tail = url:match("/([^/?#]+)$")
            if MarketInstall.isAssetName(tail) then clean_name = tail end
        end
        if not clean_name or seen[url] then return end
        seen[url] = true
        out[#out + 1] = { name = clean_name, url = url }
    end
    if type(plugin.release_assets) == "table" then
        for _idx, row in ipairs(plugin.release_assets) do
            if type(row) == "table" then add(row.name, row.url) end
        end
    end
    if #out == 0 and type(plugin.release_url) == "string" and plugin.release_url ~= "" then
        add(plugin.release_asset, plugin.release_url)
    end
    return out
end

--- 根据插件条目与选定资产生成安装计划。失败返回稳定错误码。
---@param plugin table
---@param asset table
---@param plugin_root string
---@return table|nil plan
---@return string|nil err
function MarketInstall.plan(plugin, asset, plugin_root)
    if type(plugin) ~= "table" then return nil, "no_release" end
    if type(asset) ~= "table" or not MarketInstall.isAssetName(asset.name) then
        return nil, "asset"
    end
    if not isSafeHttpUrl(asset.url) then
        return nil, "unsafe_url"
    end
    local parent, parent_err = MarketInstall.pluginsParent(plugin_root)
    if not parent then return nil, parent_err end
    local meta = type(plugin.meta) == "table" and plugin.meta or nil
    if MarketInstall.isReservedName(plugin.repo)
        or (meta and (MarketInstall.isReservedName(meta.plugin) or MarketInstall.isReservedName(meta.name))) then
        return nil, "reserved"
    end
    local slug = tostring(plugin.repo or plugin.uid or asset.name):gsub("[^%w._-]", "_")
    local version = Catalog.catalogVersion(plugin) or ""
    return {
        url = asset.url,
        asset_name = asset.name,
        version = version,
        tag = tostring(plugin.release_tag or ""),
        title = Catalog.displayTitle(plugin) or asset.name,
        uid = plugin.uid,
        parent = parent,
        archive = "marketplace-" .. slug .. ".zip",
    }
end

--- 安装成功后登记市场身份与版本。dir 缺省时按目录条目推测；没有可登记的信息返回 true。
---@param plugin table|nil
---@param plan table
---@param dir string|nil zip 里的真实目录名
---@return boolean|nil ok
---@return string|nil err
function MarketInstall.record(plugin, plan, dir)
    local name = type(dir) == "string" and dir or Installed.pluginDir(plugin)
    if not (plugin and name) then return true end
    local version = (plan.version ~= "" and plan.version) or (plan.tag ~= "" and plan.tag) or nil
    return Installed.remember(plugin, name, version)
end

--- 下载并安装。成功回调 cb(true, installed_dir_name)；失败回调 cb(false, err)。
--- 立刻返回 { cancel }。句柄始终打到当前阶段（下载或解压），取消后不再回调。
--- 测试可注入 download / run，避免真实拉取或解压外部包。
---@param plan table
---@param opts { download?: function, run?: function, on_progress?: function }|nil
---@param cb fun(ok: boolean, detail: string|nil)
---@return { cancel: fun() }
function MarketInstall.perform(plan, opts, cb)
    opts = opts or {}
    local idle = { cancel = function() end }
    if busy then
        cb(false, "busy")
        return idle
    end
    if type(plan) ~= "table" or not isSafeHttpUrl(plan.url) then
        cb(false, "unsafe_url")
        return idle
    end
    busy = true
    Paths.ensureDir(Paths.root())
    local archive = Paths.root() .. "/" .. plan.archive
    os.remove(archive)
    os.remove(archive .. ".part")

    local cancelled = false
    local stage = idle
    local handle = {
        cancel = function()
            if cancelled then return end
            cancelled = true
            stage.cancel()
            os.remove(archive)
            os.remove(archive .. ".part")
            busy = false
        end,
    }

    local function done(ok, detail)
        if cancelled then return end
        os.remove(archive)
        os.remove(archive .. ".part")
        busy = false
        cb(ok, detail)
    end

    --- 下载回调可能在 download() 返回前同步发生，这时不能再用下载句柄盖掉解压句柄。
    local phase = "download"
    local function adopt(job)
        if cancelled then
            if job and job.cancel then job:cancel() end
            return
        end
        if job and job.cancel then
            stage = { cancel = function() job:cancel() end }
        else
            stage = idle
        end
    end

    local function runInstall()
        if opts.run then
            local ok, detail = opts.run(archive, plan)
            if ok == false or ok == nil then
                done(false, detail or "install_failed")
            else
                done(true, type(detail) == "string" and detail or nil)
            end
            return
        end
        adopt(Job.run(function()
            local installed, detail = InstallCore.run(archive, plan.parent, nil, {
                verify = function(name, staging)
                    if MarketInstall.isReservedName(name) or not Installed.isPluginDir(name) then
                        return "reserved"
                    end
                    -- 读 moon_source.lua 正文抠 moon=，子进程里不 dofile（会拉月读模块）。
                    local file = io.open(staging .. "/" .. name .. "/moon_source.lua", "r")
                    if not file then return end
                    local text = file:read("*a")
                    file:close()
                    local need = Version.moonRequirement(text)
                    if need and not Version.atLeast(require("bookversion"), need) then
                        return "moon_version"
                    end
                end,
            })
            if not installed then error(detail, 0) end
            return detail
        end, {
            name = "marketplace.install",
            kind = "heavy",
            timeout = 120,
            on_done = function(installed_name) done(true, installed_name) end,
            on_failed = function(err) done(false, tostring(err):match("[^\n]*")) end,
        }))
    end

    local download = opts.download or function(url, dest, dcb)
        return Request.download({
            url = url,
            timeout = require("http.timeout").net(10),
            allow_redirects = true,
            resume = false,
            background = true,
            on_progress = opts.on_progress,
        }, dest, dcb)
    end
    local fetched = download(plan.url, archive, function(ok, err)
        if cancelled then return end
        if not ok then
            done(false, err or "download")
            return
        end
        phase = "install"
        runInstall()
    end)
    if phase == "download" then adopt(fetched) end
    return handle
end

return MarketInstall
