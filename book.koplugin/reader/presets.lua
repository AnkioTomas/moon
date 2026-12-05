--[[--
我的排版预设：把当前 CRE 排版（字体 + 全部 copt）存成命名预设，之后一键套回任意书。
预设还带上各功能经 `reader.preset_parts` 挂点登记的部分（如「排版」页的段落 / 行距选择）。
存 settings/reader.lua 的 `layout_presets`（数组，同名覆盖）。预设只含排版风格；
右开本、语言断词、专属 CSS、词典这类「这本书的属性」（reader.prefs 的 DOC_KEYS）不进预设。

套用 = 把预设写进当前文档的活状态（configurable、字体）后重开文档：关书时 `Session.onCloseDocument`
照常 captureAndSave，章节书的全书偏好因此换成这套，后续章节开书由 `Prefs.inject` 带上。

@module koplugin.book.reader.presets
--]]

local Settings = require("utils.settings")
local Ext = require("utils.extension")

local Presets = {}

---@return table[]
function Presets.list()
    return Settings.get("reader").layout_presets
end

--- 当前排版存成预设；同名覆盖。没有支持排版的文档（桌面）时只存各功能部分。
---@param ui table|nil ReaderUI
---@param name string
function Presets.save(ui, name)
    local prefs = ui and require("reader.prefs").capture(ui) or {}
    local preset = {
        name = name, font_id = prefs.font_id, font_name = prefs.font_name,
        font_face = prefs.font_face, copt = prefs.copt, parts = {},
    }
    for _idx, part in ipairs(Ext.list("reader.preset_parts")) do
        preset.parts[part.id] = part.capture()
    end
    local presets = Presets.list()
    for idx, old in ipairs(presets) do
        if old.name == name then
            presets[idx] = preset
            Settings.save("reader")
            return
        end
    end
    presets[#presets + 1] = preset
    Settings.save("reader")
end

---@param index number
function Presets.remove(index)
    table.remove(Presets.list(), index)
    Settings.save("reader")
end

--- 套用：先还原各功能部分；当前开着支持排版的文档且预设带字体排版时，再改字体 / 排版并重开文档。
---@param ui table|nil ReaderUI
---@param preset table
---@return boolean ok
function Presets.apply(ui, preset)
    for _idx, part in ipairs(Ext.list("reader.preset_parts")) do
        if preset.parts[part.id] then part.restore(preset.parts[part.id]) end
    end
    local FontReader = require("ui.fonts.reader")
    if not (preset.copt and ui and FontReader.supports(ui)) then return true end
    for key, value in pairs(preset.copt) do
        ui.document.configurable[key] = value
    end
    if preset.font_id and preset.font_id ~= "" then
        if not FontReader.apply(ui, preset.font_id, preset.font_name) then return false end
    elseif preset.font_face then
        ui.font:onSetFont(preset.font_face)
    end
    require("reader.prefs").write(ui.doc_settings, preset)
    ui.doc_settings:flush()
    ui:reloadDocument(nil, true)
    return true
end

return Presets
