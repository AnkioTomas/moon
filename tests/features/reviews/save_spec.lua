--[[-- 段评长按存成当前文档的划线笔记：新建、追加、重复、没文字、对不上位置。 --]]

local Assert = require("support.assert")
local Stubs = require("support.stubs")
Stubs.install()

local ui

local function open(quote)
    ui = {
        dialog = {},
        document = {
            getTextFromXPointers = function(_document, pos0, pos1)
                if pos0 == "p0" and pos1 == "p1" then return quote end
            end,
        },
        annotation = {
            annotations = {},
            addItem = function(self, item)
                item.datetime = item.datetime or "2026-01-01 00:00:00"
                self.annotations[#self.annotations + 1] = item
                return #self.annotations
            end,
        },
        view = {
            highlight = { saved_drawer = "lighten", saved_color = "gray" },
            footer = { updates = 0, maybeUpdateFooter = function(self) self.updates = self.updates + 1 end },
        },
        toc = { getTocTitleByPage = function() return "第一章" end },
        events = {},
        handleEvent = function(self, event) self.events[#self.events + 1] = event end,
    }
    package.loaded["apps/reader/readerui"] = { instance = ui }
end

local Save = require("features.reviews.save")
local spot = { pos0 = "p0", pos1 = "p1", text = "别的" }

open("  原文句子  ")
Assert.eq(Save.comment(spot, { author = "悠闲", content = "  学习了  " }), "已存为笔记")
Assert.len(ui.annotation.annotations, 1)
local item = ui.annotation.annotations[1]
Assert.eq(item.text, "原文句子", "划线文字取文档里的原句")
Assert.eq(item.note, "学习了\n\n—— 悠闲")
Assert.eq(item.pos0, "p0")
Assert.eq(item.pos1, "p1")
Assert.eq(item.page, "p0")
Assert.eq(item.drawer, "lighten")
Assert.eq(item.color, "gray")
Assert.eq(item.chapter, "第一章")
Assert.eq(ui.events[1].handler, "onAnnotationsModified")
Assert.eq(ui.events[1].args[1].index_modified, 1)
Assert.eq(ui.events[1].args[1].nb_notes_added, 1)
Assert.is_nil(ui.events[1].args[1].nb_highlights_added)
Assert.eq(ui.view.footer.updates, 1)

Assert.eq(Save.comment(spot, { author = "悠闲", content = "学习了" }), "已在笔记中")
Assert.len(ui.annotation.annotations, 1)
Assert.eq(#ui.events, 1, "重复保存不改注解")

Assert.eq(Save.comment(spot, { author = "包子铺", content = "不同意", reply_to = "悠闲" }), "已存为笔记")
Assert.eq(item.note, "学习了\n\n—— 悠闲\n\n回复 悠闲：不同意\n\n—— 包子铺")
Assert.eq(item.text, "原文句子", "追加不改划线文字")
Assert.is_nil(ui.events[2].args[1].index_modified, "改已有笔记不当成新划线")
Assert.len(ui.annotation.annotations, 1)

-- 短评是长评的前缀时不能当成已经存过。
ui.annotation.annotations[1].note = "好\n\n—— 甲乙"
Assert.eq(Save.comment(spot, { author = "甲", content = "好" }), "已存为笔记")
Assert.eq(item.note, "好\n\n—— 甲乙\n\n好\n\n—— 甲")

-- 已有划线但还没有备注：补上备注，并按划线转笔记计数。
open("原文句子")
ui.annotation.annotations[1] = {
    drawer = "lighten", pos0 = "p0", pos1 = "p1", page = "p0", text = "原文句子",
}
Assert.eq(Save.comment(spot, { author = "甲", content = "补一句" }), "已存为笔记")
Assert.eq(ui.annotation.annotations[1].note, "补一句\n\n—— 甲")
Assert.eq(ui.events[1].args[1].nb_highlights_added, -1)
Assert.eq(ui.events[1].args[1].nb_notes_added, 1)
Assert.is_nil(ui.events[1].args[1].index_modified)
Assert.len(ui.annotation.annotations, 1, "不另起一条划线")

open("原文句子")
Assert.eq(Save.comment(spot, { author = "甲", content = "   " }), "这条评论没有文字")
Assert.len(ui.annotation.annotations, 0)
Assert.eq(Save.comment({ text = "本章" }, { author = "甲", content = "章末" }), "这句原文没法定位")
Assert.len(ui.annotation.annotations, 0)
Assert.eq(Save.comment({ pos0 = "gone", pos1 = "p1" }, { author = "甲", content = "对不上" }), "这句原文没法定位")
Assert.len(ui.annotation.annotations, 0)

package.loaded["apps/reader/readerui"] = { instance = nil }
Assert.eq(Save.comment(spot, { author = "甲", content = "没打开书" }), "这句原文没法定位")
