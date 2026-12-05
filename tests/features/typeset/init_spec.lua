--[[-- 排版混搭：各维度 CSS 拼接叠在用户微调之前；只在排版文档上 hook；关书还原；改选择触发重排。 --]]

local Assert = require("support.assert")

package.preload["l10n"] = function() return { apply = function() end } end
package.preload["gettext"] = function() return function(value) return value end end

local conf = { indent = "off", leading = "off" }
local saved = 0
package.preload["utils.settings"] = function()
    return {
        get = function(name)
            if name == "reader" then return { layout_presets = {} } end
            assert(name == "features.typeset")
            return conf
        end,
        save = function(name) assert(name == "features.typeset"); saved = saved + 1 end,
    }
end
package.preload["ui/event"] = function()
    return { new = function(_self, name) return { name = name } end }
end

local Typeset = require("features.typeset")

local function reader(rolling)
    local calls, events = {}, {}
    local document = {
        setStyleSheet = function(_doc, file, appended) calls[#calls + 1] = { file, appended } end,
    }
    local ui = { rolling = rolling, document = document, handleEvent = function(_self, ev) events[#events + 1] = ev.name end }
    return ui, document, calls, events
end

-- 没选风格：原样透传
local ui, document, calls = reader(true)
local native = document.setStyleSheet
Typeset.onCreate({ ui = ui })
document.setStyleSheet(document, "base", "tweaks")
Assert.eq(calls[1][2], "tweaks")

-- 混搭：段落 + 行距两个维度的 CSS 都在，且排在用户微调之前
conf.indent, conf.leading = "two", "wide"
document.setStyleSheet(document, "base", "user")
Assert.matches(calls[2][2], "text%-indent: 2em")
Assert.matches(calls[2][2], "line%-height: 1.7")
Assert.matches(calls[2][2], "\nuser$")
Assert.is_true(Typeset.active())

-- 选项值失效当没选
conf.indent, conf.leading = "gone", "off"
document.setStyleSheet(document, "base", "x")
Assert.eq(calls[3][2], "x")
Assert.is_true(not Typeset.active())

-- 重复 onCreate 不叠 hook；关书还原
local hooked = document.setStyleSheet
Typeset.onCreate({ ui = ui })
Assert.is_true(document.setStyleSheet == hooked)
Typeset.events.CloseDocument({ ui = ui })
Assert.is_true(document.setStyleSheet == native)
Assert.is_nil(ui._book_typeset)

-- 别人在我们之后又包了一层：不能把对方的 hook 抹掉
local ui2, document2 = reader(true)
Typeset.onCreate({ ui = ui2 })
local theirs = function() end
document2.setStyleSheet = theirs
Typeset.events.CloseDocument({ ui = ui2 })
Assert.is_true(document2.setStyleSheet == theirs)

-- 非排版文档 / 文件管理器侧不 hook
local pdf, pdf_doc = reader(false)
local pdf_native = pdf_doc.setStyleSheet
Typeset.onCreate({ ui = pdf })
Assert.is_true(pdf_doc.setStyleSheet == pdf_native)
Typeset.onCreate({ ui = {} })

-- 改选择：只落盘；flush 才对开着的排版书重排一次（连改几项只排一次），没改动不排，没开书不发
local ui3, _doc3, _calls3, events3 = reader(true)
Typeset.onCreate({ ui = ui3 })
package.loaded["apps/reader/readerui"] = { instance = ui3 }
Typeset.set("align", "justify")
Typeset.set("leading", "wide")
Assert.eq(conf.align, "justify")
Assert.eq(saved, 2)
Assert.eq(#events3, 0)
Typeset.flush()
Typeset.flush()
Assert.eq(#events3, 1)
Assert.eq(events3[1], "ApplyStyleSheet")
package.loaded["apps/reader/readerui"] = { instance = nil }
Typeset.set("align", "off")
Typeset.flush()
Assert.eq(#events3, 1)

-- 还原：所有维度回到 off
conf.indent, conf.heading = "one", "rule"
Typeset.reset()
Assert.is_true(not Typeset.active())
Assert.eq(conf.heading, "off")

-- 预设：整套套用并能识别；没在预设里的维度被清掉；nextPreset 依次轮换，自定义从第一个开始
package.loaded["apps/reader/readerui"] = { instance = nil }
conf.heading, conf.dropcap = "left", "three"
Assert.is_nil(Typeset.currentPreset())
Assert.eq(Typeset.nextPreset(), "紧凑")
Assert.eq(Typeset.currentPreset().id, "compact")
Assert.eq(conf.indent, "two")
Assert.eq(conf.dropcap, "off")
Assert.eq(Typeset.nextPreset(), "书页")
Assert.eq(conf.dropcap, "two")
Assert.eq(Typeset.nextPreset(), "宽松")
Assert.is_nil(Typeset.nextPreset())
Assert.is_true(not Typeset.active())
Assert.matches(Typeset.css() or "", "^$")

-- 选项列表：预设行在前，每个分组一个 group 分隔项，维度行跟在后面
local items = Typeset.items()
Assert.eq(items[1].title, "预设")
Assert.eq(items[2].group, "我的预设")
local para
for idx, item in ipairs(items) do
    if item.group == "段落" then para = idx end
end
Assert.eq(items[para + 1].title, "首行缩进")
items[para + 1].on_select("two")
Assert.eq(conf.indent, "two")
