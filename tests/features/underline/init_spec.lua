--[[-- 正文横线：只在 CREngine 流式文档上注册并绘制；开关关闭不画；改配置落盘并重画。 --]]

local Assert = require("support.assert")

package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(value) return value end end

local conf = { enabled = false }
local saved = 0
package.preload["utils.settings"] = function()
    return {
        get = function(name) assert(name == "features.underline"); return conf end,
        save = function(name) assert(name == "features.underline"); saved = saved + 1 end,
    }
end
local painted = 0
package.preload["features.underline.grid"] = function()
    return {
        VIEW_MODULE_NAME = "book_underline",
        paint = function() painted = painted + 1 end,
        invalidate = function() end,
    }
end
package.preload["ui.guard"] = function()
    return { paint = function(_label, fn, ...) return fn(...) end }
end
local dirty = 0
package.preload["ui/uimanager"] = function()
    return { setDirty = function() dirty = dirty + 1 end }
end

local Underline = require("features.underline")

local function reader(provider, has_pages)
    local registered
    local ui = {
        document = { provider = provider, info = { has_pages = has_pages } },
        view = { registerViewModule = function(_self, name, mod) registered = { name, mod } end },
        dialog = {},
    }
    return ui, function() return registered end
end

local epub, epub_registered = reader("crengine", false)
local pdf, pdf_registered = reader("mupdf", true)
Assert.is_true(Underline.supported(epub))
Assert.is_false(Underline.supported(pdf))
Assert.is_false(Underline.supported(nil))

Underline.onReaderReady({ ui = pdf })
Assert.is_nil(pdf_registered())
Underline.onReaderReady({ ui = epub })
Assert.eq(epub_registered()[1], "book_underline")

Underline:paintTo({}, 0, 0)
Assert.eq(painted, 0)
conf.enabled = true
Underline:paintTo({}, 0, 0)
Assert.eq(painted, 1)
Underline:paintTo({}, 0, 0)
Assert.eq(painted, 2, "第二次绘制不能被实例字段遮住 config()")
Assert.is_true(type(Underline.config) == "function")

package.loaded["apps/reader/readerui"] = { instance = epub }
Underline.save()
Assert.eq(saved, 1)
Assert.eq(dirty, 1)
package.loaded["apps/reader/readerui"] = { instance = pdf }
Underline.save()
Assert.eq(dirty, 1)
