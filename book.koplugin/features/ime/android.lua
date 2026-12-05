--[[--
安卓系统输入法：由 KOBoard 插件（https://github.com/titandrive/koboard）提供，我们只负责代用户装上并启用 / 停用。

KOReader 自己没有弹系统键盘的能力，KOBoard 用 DexClassLoader 注册自定义 InputConnection 做到这一点。
开关状态就是「koboard.koplugin 已装且没被停用」，不另存设置；装 / 启停都要重启 KOReader 才生效。

@module koplugin.book.features.ime.android
--]]

local Installed = require("features.marketplace.installed")
local MarketInstall = require("features.marketplace.install")

local Android = {}

local DIR = "koboard.koplugin"
local URL = "https://github.com/titandrive/koboard/releases/latest/download/koboard.koplugin.zip"
local PLUGIN_ROOT = debug.getinfo(1, "S").source:match("^@(.*)/features/ime/android%.lua$")

---@return boolean
function Android.available()
    return require("device"):isAndroid() == true
end

---@return string|nil
local function path()
    local parent = PLUGIN_ROOT and Installed.parent(PLUGIN_ROOT)
    return parent and parent .. "/" .. DIR
end

---@return boolean
function Android.installed()
    local dir = path()
    return dir ~= nil and require("lfs").attributes(dir, "mode") == "directory"
end

---@return boolean
function Android.enabled()
    return Android.installed() and not Installed.isDisabled(DIR)
end

--- 开 / 关。装好或启停后回调 cb(ok, err)；调用方负责提示重启。
---@param on boolean
---@param cb fun(ok: boolean|nil, err: string|nil)
function Android.setEnabled(on, cb)
    if not on or Android.installed() then
        return cb(Installed.setDisabled(DIR, not on))
    end
    local parent, err = MarketInstall.pluginsParent(PLUGIN_ROOT or "")
    if not parent then return cb(false, err) end
    MarketInstall.perform({ url = URL, archive = "koboard.zip", parent = parent }, nil, function(ok, detail)
        if not ok then return cb(false, detail) end
        cb(Installed.setDisabled(DIR, false))
    end)
end

return Android
