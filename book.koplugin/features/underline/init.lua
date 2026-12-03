--[[--
正文横线：排版文档（CREngine，非固定版面）每个可见文字行下画一条线。

配置全局生效（settings/underline.lua，字段见 setting.lua），不分书。绘制与几何在 grid.lua。
单例注册成阅读页 view module，`ui` 每次开书覆写、关书清掉；缓存键自带设置与排版哈希，不需要手动失效。

@module koplugin.book.features.underline
--]]

require("l10n").apply()

local Grid = require("features.underline.grid")
local Guard = require("ui.guard")
local MoonSettings = require("utils.settings")

local Underline = {}

--- 当前阅读页是不是排版文档（横线只认 CREngine 的流式文档）。
---@param ui table|nil
---@return boolean
function Underline.supported(ui)
    local document = ui and ui.document
    return document ~= nil and document.provider == "crengine"
        and document.info ~= nil and not document.info.has_pages and ui.view ~= nil
end

---@return table 全局配置（就地改，save("features.underline") 落盘）
function Underline.config()
    return MoonSettings.get("features.underline")
end

--- 阅读页 view module 入口。
function Underline:paintTo(bb, x, y)
    local settings = Underline.config()
    if not settings.enabled then return end
    self.settings = settings
    Guard.paint("underline", Grid.paint, self, bb, x, y)
end

--- 改完配置落盘，开着书就重画（阅读里的设置页 / 快捷面板）。
function Underline.save()
    MoonSettings.save("features.underline")
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    if Underline.supported(ui) and not ui.tearing_down then
        require("ui/uimanager"):setDirty(ui.dialog, "partial")
    end
end

---@param plugin BookPlugin
function Underline.onReaderReady(plugin)
    if not Underline.supported(plugin.ui) then return end
    Underline.ui = plugin.ui
    plugin.ui.view:registerViewModule(Grid.VIEW_MODULE_NAME, Underline)
end

Underline.events = {
    CloseDocument = function(_plugin)
        Underline.ui = nil
        Grid.invalidate(Underline)
    end,
}

return Underline
