--[[--
无触屏/方向键报告且无 Device.keyboard_layout 时（Yota3 墨水屏面），
Input 兜底用 VirtualKeyboard，避免触发 KOReader physicalkeyboard.lua:83 ipairs(nil) 崩溃（#221）。

@module tests.ui.themes.widgets.input_keyboard_fallback_spec
--]]

local Assert = require("support.assert")
local Kit = require("support.widget_stubs")
Kit.install("soft")

local Device = require("device")
local vk_created, last_layer = 0, nil
package.loaded["ui/widget/virtualkeyboard"] = {
    new = function(_self, opts)
        vk_created = vk_created + 1
        last_layer = opts.keyboard_layer
        return { getSize = function() return { w = 100, h = 200 } end }
    end,
}

package.loaded["ui/widget/inputtext"] = {
    new = function(_self, opts)
        local obj = opts
        if type(obj.initKeyboard) == "function" then
            obj:initKeyboard()
        else
            error("would hit PhysicalKeyboard ipairs(nil)")
        end
        obj.getSize = function() return { w = 100, h = 40 } end
        obj.isKeyboardVisible = function() return false end
        obj.onShowKeyboard = function() end
        obj.onCloseKeyboard = function() end
        obj.getText = function() return obj.text end
        return obj
    end,
}

Device.isTouchDevice = function() return false end
Device.hasDPad = function() return false end
Device.keyboard_layout = nil
package.loaded["ui.themes.widgets.input"] = nil

local Input = require("ui.themes.widgets.input")
local dlg = Input:new{
    title = "WebDAV",
    fields = { { text = "https://example.com" } },
}
Assert.eq(vk_created, 1, "应回落创建 VirtualKeyboard 而不走 PhysicalKeyboard")
Assert.eq(last_layer, 2)
Assert.not_nil(dlg.inputs[1].keyboard)
