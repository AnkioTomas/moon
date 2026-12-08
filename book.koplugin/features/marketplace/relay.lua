--[[--
远程管理页里的应用市场：网页经本机接口（`remote.lua`）下发安装和删除，设备自己向 moon-store 拉取。

op = "remove" 时 uid 是插件目录名、字体文件名或主题名，各自的删除函数负责校验，不碰月读本身。
插件 / 字体 / 主题都由这台机器自己向 moon-store 拉取，不接受网页传来的下载地址。
主题依赖可选扩展「月华美化」；没装就回报 no_beautify。
`Relay.saveToken` 存下市场交来的个人令牌（只存本机配置，不写进日志）。
`Relay.shareTheme` 用这个令牌把主题 zip 直接 POST 到 /api/v1/store/themes。
每件活交给后台任务队列（workers.tasks，download 类）执行，可在后台任务里查看；结果留在 `hosted.jobs`，页面来取。

@module koplugin.book.features.marketplace.relay
--]]

require("l10n").apply()

local _ = require("gettext")
local logger = require("utils.log")
local Request = require("http.request")
local Client = require("features.marketplace.client")
local Link = require("features.marketplace.link")
local MarketInstall = require("features.marketplace.install")
local Installed = require("features.marketplace.installed")

local Relay = {}

local PLUGIN_ROOT = debug.getinfo(1, "S").source:match("^@(.*)/features/marketplace/relay%.lua$")

--- 只报用户字体：$DATA/fonts 顶层文件；KOReader 自带字体在子目录里，不会扫到。
local function fontNames()
    local lfs = require("libs/libkoreader-lfs")
    local dir = require("ui.fonts").settingsFontsDir()
    local out = {}
    if lfs.attributes(dir, "mode") ~= "directory" then return out end
    for name in lfs.dir(dir) do
        local ext = type(name) == "string" and name:lower():match("%.([^.]+)$")
        if ext == "ttf" or ext == "ttc" or ext == "otf" or ext == "cff" then
            out[#out + 1] = name
        end
    end
    table.sort(out)
    return out
end

--- 月华美化主题模块：没装扩展就返回 nil，远程主题功能自动降级。
---@return table|nil
local function beautifyTheme()
    local ok, Theme = pcall(require, "moonbeautify.themes.theme")
    if ok and type(Theme) == "table" and Theme.list and Theme.importZip and Theme.delete then
        return Theme
    end
    return nil
end

local function themeNames()
    local Theme = beautifyTheme()
    if not Theme then return {} end
    local ok, list = pcall(Theme.list)
    if not ok or type(list) ~= "table" then return {} end
    local out = {}
    for _i, name in ipairs(list) do
        if type(name) == "string" and name ~= "" then
            out[#out + 1] = name
        end
    end
    table.sort(out)
    return out
end

local function deviceInfo()
    return {
        name = require("utils.device").name(),
        model = require("device").model,
        moon = require("bookversion"),
        koreader = require("version"):getShortVersion(),
    }
end

--- 只报用户插件：能和市场目录或安装记录核对上的，和「已安装」页同一口径；KOReader 自带的不报。
--- `update` 与市场页「更新」同一判断，手机不再自己比版本。
local function pluginStatus()
    if not PLUGIN_ROOT then return {} end
    local Catalog = require("features.marketplace.catalog")
    local out = {}
    for _idx, entry in ipairs(Installed.supported(PLUGIN_ROOT)) do
        local version = entry.local_plugin.version
        local item = {
            name = entry.local_plugin.name,
            version = version or "",
            uid = entry.plugin.uid or "",
        }
        if Catalog.isNewer(Catalog.catalogVersion(entry.plugin), version) then
            item.update = true
        end
        out[#out + 1] = item
    end
    return out
end

---@param plugin table
---@param asset string|nil
---@return table|nil
---@return string|nil err
---@return string[]|nil names
local function pickAsset(plugin, asset)
    local assets = MarketInstall.assets(plugin)
    if type(asset) == "string" and asset ~= "" then
        if not MarketInstall.isAssetName(asset) then return nil, "asset" end
        for _idx, item in ipairs(assets) do
            if item.name == asset then return item end
        end
        return nil, "asset"
    end
    if #assets == 1 then return assets[1] end
    if #assets == 0 then return nil, "no_release" end
    local names = {}
    for _idx, item in ipairs(assets) do names[#names + 1] = item.name end
    return nil, "asset", names
end

---@param text string
local function askRestart(text)
    require("ui/uimanager"):nextTick(function()
        require("ui.themes.widgets.confirm"):new{
            title = _("月读"),
            text = text,
            ok_text = _("重启"),
            cancel_text = _("稍后"),
            ok_callback = function()
                require("ui/uimanager"):nextTick(require("utils.restart").now)
            end,
        }:show()
    end)
end

---@param done fun(err: string|nil, assets: string[]|nil)
local function installPlugin(uid, asset, done)
    if not PLUGIN_ROOT then return done("plugin_root") end
    Client.getDetail(uid, function(plugin, err)
        if not plugin then return done(err or "not_found") end
        local chosen, pick_err, names = pickAsset(plugin, asset)
        if not chosen then return done(pick_err or "asset", names) end
        local plan, plan_err = MarketInstall.plan(plugin, chosen, PLUGIN_ROOT)
        if not plan then return done(plan_err or "no_release") end
        MarketInstall.perform(plan, nil, function(ok, detail)
            if not ok then
                logger.warn("marketplace relay install failed", detail)
                return done(type(detail) == "string" and detail or "download")
            end
            local remembered, remember_err = MarketInstall.record(plugin, plan, detail)
            if not remembered then logger.warn("marketplace relay record failed", remember_err) end
            done(nil)
            askRestart(_("插件已安装到本地。需要重启 KOReader 后才会加载。现在重启？"))
        end)
    end)
end

---@param done fun(err: string|nil)
local function installFont(uid, done)
    Client.getJson("/api/v1/store/fonts/" .. uid, function(data, err)
        local row = type(data) == "table" and data.data or nil
        if err or type(row) ~= "table" or row.uid ~= uid then
            return done(err or "not_found")
        end
        local item = {
            id = uid,
            name = tostring(row.name or uid),
            filename = row.filename,
            url = Client.BASE_URL .. "/api/v1/store/fonts/" .. uid .. "/download",
            size = tonumber(row.size_bytes),
        }
        require("ui.fonts.catalog").downloadToUserAsync(item, nil, function(ok, detail)
            if not ok then
                logger.warn("marketplace relay font failed", detail)
                return done(type(detail) == "string" and detail or "download")
            end
            done(nil)
            require("ui/uimanager"):nextTick(function()
                require("ui.themes.widgets.toast"):new{ text = _("字体已下载到月读"), timeout = 3 }:show()
            end)
        end)
    end)
end

local function removePlugin(dir_name, done)
    if not PLUGIN_ROOT then return done("plugin_root") end
    local ok, err = Installed.remove(PLUGIN_ROOT, dir_name)
    if not ok then return done(err or "delete") end
    done(nil)
    askRestart(_("插件已删除。需要重启 KOReader 后才会卸载。现在重启？"))
end

local function removeFont(filename, done)
    if not require("ui.fonts").deleteUserFont(filename) then return done("missing") end
    done(nil)
    require("ui/uimanager"):nextTick(function()
        require("ui.themes.widgets.toast"):new{ text = _("字体已从月读删除"), timeout = 3 }:show()
    end)
end

---@param done fun(err: string|nil)
local function installTheme(uid, done)
    local Theme = beautifyTheme()
    if not Theme then return done("no_beautify") end
    Client.getJson("/api/v1/store/themes/" .. uid, function(data, err)
        local row = type(data) == "table" and data.data or nil
        if err or type(row) ~= "table" or row.uid ~= uid then
            return done(err or "not_found")
        end
        local url = Client.BASE_URL .. "/api/v1/store/themes/" .. uid .. "/download"
        local dest = require("utils.paths").tmpname(".theme.zip")
        require("http.request").download({
            url = url,
            timeout = require("http.timeout").net(10),
            allow_redirects = true,
            resume = true,
            headers = { Accept = "application/zip,*/*" },
        }, dest, function(ok, detail)
            if not ok then
                os.remove(dest)
                logger.warn("marketplace relay theme download failed", detail)
                return done(type(detail) == "string" and detail or "download")
            end
            local imported, name_or_err = Theme.importZip(dest)
            os.remove(dest)
            if not imported then
                logger.warn("marketplace relay theme import failed", name_or_err)
                return done("import")
            end
            done(nil)
            require("ui/uimanager"):nextTick(function()
                require("ui.themes.widgets.toast"):new{
                    text = _("主题已下载到月读"),
                    timeout = 3,
                }:show()
            end)
        end)
    end)
end

local function removeTheme(name, done)
    local Theme = beautifyTheme()
    if not Theme then return done("no_beautify") end
    if not Link.themeName(name) then return done("uid") end
    local ok, err = Theme.delete(name)
    if not ok then
        if err == "beautify_in_use" then return done("beautify_in_use") end
        return done(type(err) == "string" and err ~= "" and "missing" or "delete")
    end
    done(nil)
    require("ui/uimanager"):nextTick(function()
        require("ui.themes.widgets.toast"):new{ text = _("主题已从月读删除"), timeout = 3 }:show()
    end)
end

--- 市场交给这台设备的个人令牌。没有或不是 64 位十六进制就当没登录。
---@return string|nil
local function storeToken()
    local cfg = require("utils.settings").get("features.marketplace")
    local token = type(cfg) == "table" and cfg.store_token or nil
    if type(token) ~= "string" or #token ~= 64 or not token:match("^%x+$") then return nil end
    return token
end

---@param job table
---@param done fun(err: string|nil, assets: string[]|nil)
local function perform(job, done)
    if job.op == "remove" then
        if job.kind == "plugin" then return removePlugin(job.uid, done) end
        if job.kind == "font" then return removeFont(job.uid, done) end
        if job.kind == "theme" then return removeTheme(job.uid, done) end
        return done("uid")
    end
    if job.kind == "plugin" and Link.pluginUid(job.uid) then
        return installPlugin(job.uid, job.asset, done)
    end
    if job.kind == "font" and Link.fontUid(job.uid) then
        return installFont(job.uid, done)
    end
    if job.kind == "theme" and Link.themeUid(job.uid) then
        return installTheme(job.uid, done)
    end
    done("uid")
end

--- 收到的活排在这里；插件安装全局互斥，所以一次只交一件给后台任务队列。
local queue, running = {}, false

---@param owner table
---@param job table
---@param err string|nil
---@param assets string[]|nil
local function report(owner, job, err, assets)
    local state = owner.jobs[job.id]
    if state then
        state.state = err == nil and "done" or "failed"
        state.error = err or ""
        state.assets = assets or {}
    end
end

local function runNext()
    if running or #queue == 0 then return end
    local item = table.remove(queue, 1)
    local job = item.job
    local function finish(err, assets)
        report(item.owner, job, err, assets)
        running = false
        runNext()
    end
    running = true
    local task, reason = require("workers.tasks").enqueue{
        key = "relay\0" .. item.key,
        kind = "download",
        label = job.op == "remove" and _("删除") or _("安装"),
        title = type(job.name) == "string" and job.name ~= "" and job.name or tostring(job.uid),
        run = function(_report, done)
            perform(job, function(err, assets)
                done({ ok = err == nil, err = err, assets = assets })
            end)
        end,
        on_done = function(result) finish(result.err, result.assets) end,
        on_cancel = function() finish("cancelled") end,
    }
    if not task then finish(reason == "queue_full" and "queue_full" or "busy") end
end

--- 存下市场交来的个人令牌。不是 64 位十六进制就忽略。
---@param token any
---@return boolean
function Relay.saveToken(token)
    if type(token) ~= "string" or #token ~= 64 or not token:match("^%x+$") then return false end
    token = token:lower()
    local cfg = require("utils.settings").get("features.marketplace")
    if cfg.store_token ~= token then
        cfg.store_token = token
        require("utils.settings").save("features.marketplace")
    end
    return true
end

--- 网页经本机接口下发的活；结果留在 hosted.jobs，页面来取。
local hosted = { jobs = {}, order = {} }
local HOSTED_MAX = 50

--- 空表经 json.encode 会变成 {}。网页把这三列当数组用，{} 上没有 indexOf，整页被 catch 谎报成断网。
local function jsonArray(list)
    if #list > 0 then return list end
    local util = require("json").util
    if util and util.InitArray then return util.InitArray({}) end
    return list
end

---@return table
function Relay.snapshot()
    local jobs = {}
    for id, job in pairs(hosted.jobs) do jobs[id] = job end
    return {
        device = deviceInfo(),
        plugins = jsonArray(pluginStatus()),
        fonts = jsonArray(fontNames()),
        themes = jsonArray(themeNames()),
        jobs = jobs,
    }
end

---@param kind any
---@param uid any
---@param op string install|remove
---@param asset any
---@param name any
---@return string|nil id
---@return string|nil err
function Relay.submit(op, kind, uid, asset, name)
    if op ~= "install" and op ~= "remove" then return nil, "uid" end
    if kind ~= "plugin" and kind ~= "font" and kind ~= "theme" then return nil, "uid" end
    if type(uid) ~= "string" or uid == "" or #uid > 240 then return nil, "uid" end
    if type(asset) ~= "string" or #asset > 200 then asset = nil end
    if type(name) ~= "string" or name == "" then name = uid end
    if #hosted.order >= HOSTED_MAX then
        local old = table.remove(hosted.order, 1)
        hosted.jobs[old] = nil
    end
    local id = require("utils.random").bytes(8):gsub(".", function(c) return string.format("%02x", c:byte()) end)
    local job = { id = id, op = op, kind = kind, uid = uid, asset = asset, name = name }
    hosted.jobs[id] = { op = op, kind = kind, name = name:sub(1, 120), state = "queued", error = "", assets = {} }
    hosted.order[#hosted.order + 1] = id
    queue[#queue + 1] = { job = job, owner = hosted, key = id }
    runNext()
    return id
end

local uploading = false

--- 用设备上的个人令牌把主题 zip 直接交给市场。
---@param name string
---@param done fun(err: string|nil)
function Relay.shareTheme(name, done)
    if not Link.themeName(name) then return done("uid") end
    local token = storeToken()
    if not token then return done("login") end
    if uploading then return done("busy") end
    local Theme = beautifyTheme()
    if not Theme then return done("no_beautify") end
    if type(Theme.export) ~= "function" then return done("export") end
    local found = false
    for _i, item in ipairs(themeNames()) do
        if item == name then
            found = true
            break
        end
    end
    if not found then return done("missing") end
    local Paths = require("utils.paths")
    local destDir = Paths.tmpname("")
    if not Paths.ensureDir(destDir) then return done("export") end
    local exported, zip = Theme.export(name, destDir)
    if not exported or type(zip) ~= "string" then
        os.remove(destDir)
        return done("export")
    end
    local size = require("libs/libkoreader-lfs").attributes(zip, "size")
    if type(size) ~= "number" or size <= 0 then
        os.remove(zip)
        os.remove(destDir)
        return done("missing")
    end
    uploading = true
    Request.request({
        url = Client.BASE_URL .. "/api/v1/store/themes?name=" .. require("utils.text").urlEncode(name),
        method = "POST",
        body_file = zip,
        body_size = size,
        background = true,
        timeout = require("http.timeout").net(10),
        headers = {
            Accept = "application/json",
            ["Content-Type"] = "application/octet-stream",
            Authorization = "Bearer " .. token,
        },
    }, function(res, err)
        os.remove(zip)
        os.remove(destDir)
        uploading = false
        if err or type(res) ~= "table" or not Request.ok(res.code) then
            return done("network")
        end
        local data = Client.decodeJson(res.body)
        if type(data) ~= "table" or data.ok ~= true then
            local reason = type(data) == "table" and data.error or nil
            if type(reason) ~= "string" or reason == "" then reason = "upload" end
            return done(reason)
        end
        done(nil)
        require("ui/uimanager"):nextTick(function()
            require("ui.themes.widgets.toast"):new{ text = _("已交给市场"), timeout = 3 }:show()
        end)
    end)
end

return Relay
