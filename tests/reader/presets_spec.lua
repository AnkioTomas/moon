--[[--
reader.presets 离线用例：保存（同名覆盖）、删除、套用后重开文档。

@module tests.reader.presets_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, inject-field

local Assert = require("support.assert")

local reader_cfg = { layout_presets = {} }
local saves = 0
package.preload["utils.settings"] = function()
    return { get = function() return reader_cfg end, save = function() saves = saves + 1 end }
end
local written
package.preload["reader.prefs"] = function()
    return {
        capture = function(ui) return ui.prefs end,
        write = function(_doc, prefs) written = prefs end,
    }
end
local applied_font
package.preload["ui.fonts.reader"] = function()
    return {
        supports = function(ui) return ui.supported end,
        apply = function(_ui, id, name) applied_font = { id, name } return true end,
    }
end

local parts_restored
require("utils.extension").add("reader.preset_parts", {
    id = "demo", capture = function() return { indent = "two" } end,
    restore = function(data) parts_restored = data end,
})
local Presets = require("reader.presets")

local function newUi(supported, prefs)
    local ui
    ui = {
        supported = supported, prefs = prefs, reloads = 0, flushed = 0,
        document = { configurable = { font_size = 20 } },
        doc_settings = { flush = function() ui.flushed = ui.flushed + 1 end },
        font = { onSetFont = function(_self, face) ui.face = face end },
    }
    function ui:reloadDocument() self.reloads = self.reloads + 1 end
    return ui
end

local ui = newUi(true, { font_id = "f1", font_name = "宋体", font_face = "Song", copt = { font_size = 24 } })
Presets.save(ui, "大字")
Assert.len(Presets.list(), 1)
Assert.eq(Presets.list()[1].copt.font_size, 24)

ui.prefs.copt = { font_size = 30 }
Presets.save(ui, "大字")
Assert.len(Presets.list(), 1, "同名覆盖")
Assert.eq(Presets.list()[1].copt.font_size, 30)
Presets.save(nil, "桌面")
Assert.is_nil(Presets.list()[2].copt, "没有文档只存功能部分")
Assert.eq(Presets.list()[2].parts.demo.indent, "two")
Presets.remove(2)

local target = newUi(true)
Assert.is_true(Presets.apply(target, Presets.list()[1]))
Assert.eq(target.document.configurable.font_size, 30)
Assert.eq(applied_font[1], "f1")
Assert.eq(written.name, "大字")
Assert.eq(parts_restored.indent, "two")
Assert.eq(target.reloads, 1)
Assert.eq(target.flushed, 1)

local no_id = { name = "无 id", parts = {}, font_face = "Kai", copt = { font_size = 18 } }
Assert.is_true(Presets.apply(target, no_id))
Assert.eq(target.face, "Kai")

local pdf = newUi(false)
parts_restored = nil
Assert.is_true(Presets.apply(pdf, Presets.list()[1]))
Assert.eq(pdf.reloads, 0)
Assert.eq(parts_restored.indent, "two", "不支持排版的文档仍还原功能部分")

Presets.remove(1)
Assert.len(Presets.list(), 0)
return true
