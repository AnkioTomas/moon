--[[--
远程管理里的应用市场接口（/api/market/<action>，经 web.routes 挂入，登记在 features.marketplace）。

远程管理页（http://局域网地址，/market.html）直接读商店的公开接口来展示，点安装再调这里，由设备自己去下载。
商店网站不连局域网，不需要连接码；配对由远程管理自己的浏览器配对负责。

  GET  /api/market/info                 → { store }
  GET  /api/market/state                → { device, plugins, fonts, themes, jobs }
  POST /api/market/install|remove       { kind, uid, asset?, name? } → { id }
  POST /api/market/token                { token }

@module koplugin.book.features.marketplace.remote
--]]

local Client = require("features.marketplace.client")
local Relay = require("features.marketplace.relay")

local Remote = {}

---@param method string
---@param action string
---@param params table
---@param cb fun(status: integer, result: table)
function Remote.handle(method, action, params, cb)
    if method == "GET" and action == "info" then
        return cb(200, { store = Client.BASE_URL })
    end
    if method == "GET" and action == "state" then
        return cb(200, Relay.snapshot())
    end
    if method ~= "POST" then return cb(405, { error = "method" }) end
    params = type(params) == "table" and params or {}
    if action == "install" or action == "remove" then
        local id, err = Relay.submit(action, params.kind, params.uid, params.asset, params.name)
        if not id then return cb(400, { error = err or "uid" }) end
        return cb(200, { id = id })
    end
    if action == "token" then
        if not Relay.saveToken(params.token) then return cb(400, { error = "token" }) end
        return cb(200, { ok = true })
    end
    return cb(404, { error = "action" })
end

return Remote
