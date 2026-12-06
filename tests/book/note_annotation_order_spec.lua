--[[-- book.note.annotation_order：旧 KOReader 无效 xpointer 排序必须是全序。 --]]

local Assert = require("support.assert")

package.loaded["book.note.annotation_order"] = nil
package.loaded["apps.reader.modules.readerannotation"] = nil

-- 模拟尚未打 #15994 的 ReaderAnnotation（没有 getInvalidXPointersOrder）。
local ReaderAnnotation = {}
package.preload["apps.reader.modules.readerannotation"] = function()
    return ReaderAnnotation
end

local Order = require("book.note.annotation_order")

local valid = { ["/ok/1"] = true, ["/ok/2"] = true }
local doc = {
    isXPointerInDocument = function(_, xp) return valid[xp] == true end,
    getPageFromXPointer = function(_, xp)
        if xp == "/ok/1" then return 1 end
        if xp == "/ok/2" then return 2 end
        return nil
    end,
    compareXPointers = function(_, a, b)
        if a == b then return 0 end
        if a == "/ok/1" and b == "/ok/2" then return 1 end
        if a == "/ok/2" and b == "/ok/1" then return -1 end
        return nil
    end,
}
local self = { document = doc }

local bad_a = { page = "/bad/a", datetime = "2026-01-01", drawer = "lighten" }
local bad_b = { page = "/bad/b", datetime = "2026-01-02", drawer = "lighten" }
local good = { page = "/ok/1", pos1 = "/ok/1", datetime = "2026-01-03", drawer = "lighten" }

-- 旧行为：两边都 return true → 炸 sort。新行为必须一真一假。
Assert.eq(Order._order(self, bad_a, bad_b, "page"), true)
Assert.eq(Order._order(self, bad_b, bad_a, "page"), false)
Assert.eq(Order._order(self, bad_a, good, "page"), true)
Assert.eq(Order._order(self, good, bad_a, "page"), false)

local items = { bad_b, good, bad_a }
table.sort(items, function(a, b) return Order._rolling(self, a, b) end)
Assert.eq(items[1].page, "/bad/a")
Assert.eq(items[2].page, "/bad/b")
Assert.eq(items[3].page, "/ok/1")

Order.ensure()
Assert.eq(type(ReaderAnnotation.getInvalidXPointersOrder), "function")
Assert.eq(type(ReaderAnnotation.isItemInPositionOrderRolling), "function")

-- 已有上游修复时 ensure 不再覆盖。
local sentinel = function() return "keep" end
ReaderAnnotation.getInvalidXPointersOrder = sentinel
Order.ensure() -- applied 已置位，直接返回
-- 重新加载模块验证「已有方法则跳过」
package.loaded["book.note.annotation_order"] = nil
local Order2 = require("book.note.annotation_order")
ReaderAnnotation.getInvalidXPointersOrder = sentinel
Order2.ensure()
Assert.eq(ReaderAnnotation.getInvalidXPointersOrder, sentinel)
