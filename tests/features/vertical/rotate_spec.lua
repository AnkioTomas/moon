--[[-- features.vertical：只改当前书的文档实例，坐标在屏幕与引擎之间互换。 --]]
---@diagnostic disable: undefined-field, missing-fields, inject-field

local Assert = require("support.assert")
local Stubs = require("support.stubs")

package.loaded["ffi/blitbuffer"] = package.loaded["ffi/blitbuffer"] or { COLOR_BLACK = 0, COLOR_GRAY_4 = 1 }
package.loaded["device"] = { screen = { getWidth = function() return 600 end, getSize = function() return { w = 600, h = 800 } end } }
package.loaded["ui/size"] = { line = { thick = 2 } }

local Rotate = require("features.vertical.rotate")
local Vertical = require("features.vertical")

local dims
local Document = {}
Document.__index = Document
local engine = { setViewDimen = function(_self, w, h) dims = { w = w, h = h } end }
function Document:setViewDimen() end
function Document:getScreenBoxesFromPositions() return { { x = 10, y = 20, w = 30, h = 40 } } end
function Document:getScreenPositionFromXPointer() return 20, 10 end

local function newUi(doc, settings)
    return {
        document = doc,
        view = { drawHighlightRect = function() end },
        highlight = { onHoldPan = function() end },
        rolling = {},
        typeset = { unscaled_margins = {} },
        handleEvent = function() end,
        doc_settings = { isTrue = function(_self, key) return settings[key] end },
    }
end

local plain = setmetatable({ _document = engine }, Document)
local ui = newUi(plain, {})
Rotate.install(ui)
Assert.eq(Document.getScreenBoxesFromPositions ~= plain.getScreenBoxesFromPositions, true)

-- 引擎 (x=10, y=20, 30×40) → 屏幕：x = 600 - 20 - 40，宽高互换
local box = plain:getScreenBoxesFromPositions()[1]
Assert.eq(box.x, 540)
Assert.eq(box.y, 10)
Assert.eq(box.w, 40)
Assert.eq(box.h, 30)

local x, y = plain:getScreenPositionFromXPointer("xp")
Assert.eq(x, 580)
Assert.eq(y, 10)
Assert.eq(dims.w, 800)
Assert.eq(dims.h, 600)

-- 没开竖排的书不装
local other = setmetatable({ _document = engine }, Document)
Vertical.events.PreRenderDocument({ ui = newUi(other, {}) })
Assert.eq(rawget(other, "getScreenBoxesFromPositions"), nil)
Vertical.events.PreRenderDocument({ ui = newUi(other, { moon_vertical = true }) })
Assert.eq(type(rawget(other, "getScreenBoxesFromPositions")), "function")
Stubs.flush()

-- 页边距：屏幕 左/上/右/下 → 引擎 上/右/下/左 的重排（引擎 左=屏幕上），只对带标记的文档
package.loaded["document/credocument"] = nil
local seen
package.preload["document/credocument"] = function()
    return { setPageMargins = function(_self, l, t, r, b) seen = { l, t, r, b } end }
end
Rotate.patchMargins()
local CreDocument = require("document/credocument")
CreDocument.setPageMargins({ _moon_vertical = true }, 1, 2, 3, 4)
Assert.eq(table.concat(seen, ","), "2,3,4,1")
CreDocument.setPageMargins({}, 1, 2, 3, 4)
Assert.eq(table.concat(seen, ","), "1,2,3,4")
