--[[-- reader.page_marks：单实例标记层的互斥占位、扣段绘制、点按分发与图层隔离。 --]]

local Assert = require("support.assert")

package.preload["ffi/blitbuffer"] = function()
    return {
        COLOR_DARK_GRAY = 1, COLOR_WHITE = 0, TYPE_BB8 = 1,
        Color8 = function(v) return v end, ColorRGB32 = function(v) return v end,
        new = function(w, h)
            return {
                getWidth = function() return w end,
                getHeight = function() return h end,
                fill = function() end,
                free = function() end,
                getPixel = function() return { getColor8 = function() return { a = 255 } end } end,
                setPixel = function() end,
            }
        end,
    }
end
package.preload["ui/size"] = function() return { line = { thick = 2 } } end
local reported = {}
package.preload["ui.guard"] = function()
    local broken = {}
    return {
        paint = function(label, fn, ...)
            if broken[label] then return end
            local ok = pcall(fn, ...)
            if not ok then broken[label] = true; reported[#reported + 1] = label end
        end,
        call = function(label, fn, ...)
            local res = { pcall(fn, ...) }
            if res[1] then return unpack(res, 2) end
            reported[#reported + 1] = label
        end,
    }
end

local PageMarks = require("reader.page_marks")

--- 记录每次 paintRect 的横向区间（虚线每段 6px，起点即 x）。
local function newBB()
    local rects = {}
    return { rects = rects, paintRect = function(_bb, x, y, w) rects[#rects + 1] = { x = x, y = y, w = w } end }
end

local function newUi()
    local ui = {
        view = { dimen = { w = 200, h = 200 }, highlight_visible = true, highlight = { visible_boxes = {} } },
        zones = {},
    }
    function ui.view.registerViewModule(_view, name, module) ui.module = { name = name, module = module } end
    function ui.registerTouchZones(_self, list) ui.zones[#ui.zones + 1] = list[1] end
    return ui
end

local function layer(list)
    return { marks = function() return list end }
end

do
    -- 每个 ReaderUI 一个实例：唯一 view module + 唯一点按区，图层按 priority 排序。
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({}))
    Assert.eq(PageMarks.add(ui, "xray", 10, layer({})), inst)
    Assert.eq(ui.module.name, "book_page_marks")
    Assert.eq(ui.module.module, inst)
    Assert.len(ui.zones, 1)
    Assert.eq(ui.zones[1].id, "book_page_marks_tap")
    Assert.contains(ui.zones[1].overrides, "tap_forward")
    Assert.eq(inst.layers[1].id, "xray")
    Assert.eq(inst.layers[2].id, "reviews")
end

do
    -- 互斥：自有划线 → 长标记优先占位（长句 > 单词实体）；同行扣掉已占区间只画剩余段，点按只认画出的段。
    local ui = newUi()
    ui.view.highlight.visible_boxes = { { rect = { x = 0, y = 0, w = 20, h = 20 } } }
    local hit = {}
    PageMarks.add(ui, "reviews", 20, layer({ {
        boxes = { { x = 0, y = 0, w = 100, h = 20 }, { x = 0, y = 20, w = 40, h = 20 } },
        tap = function() hit[#hit + 1] = "review" end,
    } }))
    local inst = PageMarks.add(ui, "xray", 10, layer({
        -- 同行落进长句里的单词实体：让位，整段被占不画（长句优先）。
        { boxes = { { x = 40, y = 0, w = 20, h = 20 } }, tap = function() hit[#hit + 1] = "xray" end },
        -- 句外的实体不受互斥影响，照画。
        { boxes = { { x = 120, y = 0, w = 30, h = 20 } }, tap = function() hit[#hit + 1] = "other" end },
        -- 同层后交出的「John」落在「John Doe」里：整段被占，不画。
        { boxes = { { x = 120, y = 0, w = 10, h = 20 } }, tap = function() hit[#hit + 1] = "dup" end },
    }))
    local bb = newBB()
    inst:paintTo(bb)
    Assert.len(inst.painted, 2, "被完全覆盖的标记不画")
    Assert.eq(inst.painted[1].mark.boxes[1].x, 120)
    local pieces = inst.painted[2].pieces
    Assert.len(pieces, 2, "长句首行只扣掉自有划线，第二行整段")
    Assert.eq(pieces[1].x, 20); Assert.eq(pieces[1].w, 80)
    Assert.eq(pieces[2].y, 20); Assert.eq(pieces[2].w, 40)
    for _idx, rect in ipairs(bb.rects) do
        Assert.is_false(rect.y == 19 and rect.x < 20, "自有划线区内不画下划线")
    end
    Assert.is_true(ui.zones[1].handler({ pos = { x = 45, y = 10 } }))
    Assert.eq(hit[#hit], "review")
    Assert.is_true(ui.zones[1].handler({ pos = { x = 130, y = 10 } }))
    Assert.eq(hit[#hit], "other")
    Assert.is_false(ui.zones[1].handler({ pos = { x = 10, y = 5 } }), "自有划线处交给原生")
    Assert.is_false(ui.zones[1].handler({ pos = { x = 150, y = 150 } }))
    Assert.eq(table.concat(hit, ","), "review,other")

    -- 划线隐藏时 visible_boxes 是旧数据，不参与占位。
    ui.view.highlight_visible = false
    inst:paintTo(newBB())
    Assert.eq(inst.painted[2].pieces[1].x, 0)
end

do
    -- 同宽标记：priority 小的先占位（如实体先于段评）。
    local ui = newUi()
    local hit = {}
    PageMarks.add(ui, "reviews", 20, layer({
        { boxes = { { x = 0, y = 0, w = 30, h = 20 } }, tap = function() hit[#hit + 1] = "review" end },
    }))
    local inst = PageMarks.add(ui, "xray", 10, layer({
        { boxes = { { x = 0, y = 0, w = 30, h = 20 } }, tap = function() hit[#hit + 1] = "xray" end },
    }))
    inst:paintTo(newBB())
    Assert.len(inst.painted, 1, "同宽互斥：priority 小的画出")
    Assert.is_true(ui.zones[1].handler({ pos = { x = 10, y = 10 } }))
    Assert.eq(hit[1], "xray")
end

do
    -- 相邻两行只挨着边，不算同行；碎段窄于 4px 不画。
    local ui = newUi()
    ui.view.highlight.visible_boxes = { { rect = { x = 0, y = 0, w = 98, h = 20 } } }
    local inst = PageMarks.add(ui, "reviews", 20, layer({ {
        boxes = { { x = 0, y = 0, w = 100, h = 20 }, { x = 0, y = 20, w = 100, h = 20 } },
        tap = function() end,
    } }))
    inst:paintTo(newBB())
    Assert.len(inst.painted[1].pieces, 1)
    Assert.eq(inst.painted[1].pieces[1].y, 20)
end

do
    -- 一层画坏只停那一层，其它层照画。
    local ui = newUi()
    local inst = PageMarks.add(ui, "xray", 10, { marks = function() error("boom") end })
    PageMarks.add(ui, "reviews", 20, layer({ { boxes = { { x = 0, y = 0, w = 50, h = 20 } }, tap = function() end } }))
    inst:paintTo(newBB())
    Assert.eq(reported[1], "xray.marks")
    Assert.len(inst.painted, 1)
end

do
    local box = { x = 10, y = 20, w = 30, h = 20 }
    Assert.is_true(PageMarks.hit({ x = 10, y = 10 }, box), "文字上方留半行容错")
    Assert.is_false(PageMarks.hit({ x = 10, y = 9 }, box))
    Assert.is_false(PageMarks.hit({ x = 41, y = 25 }, box))
    Assert.is_true(PageMarks.intersects({ x = -5, y = 0, w = 10, h = 10 }, 100, 100))
    Assert.is_false(PageMarks.intersects({ x = 0, y = 100, w = 10, h = 10 }, 100, 100))
    Assert.is_false(PageMarks.intersects({ x = 0, y = 0, w = 0, h = 10 }, 100, 100))
    Assert.is_false(PageMarks.intersects(nil, 100, 100))
end

do
    -- 排版指纹：有方法时取值；没有或调用失败时返回 nil，不能当成崩溃点。
    Assert.eq(PageMarks.renderingHash({ getDocumentRenderingHash = function() return 7 end }), 7)
    Assert.is_nil(PageMarks.renderingHash({}))
    Assert.is_nil(PageMarks.renderingHash(nil))
    Assert.is_nil(PageMarks.renderingHash({ getDocumentRenderingHash = function() error("boom") end }))
    Assert.is_true(PageMarks.canMapXPointers({
        getPageFromXPointer = function() end,
        getScreenBoxesFromPositions = function() end,
    }))
    Assert.is_false(PageMarks.canMapXPointers({ getPageFromXPointer = function() end }))
    Assert.is_false(PageMarks.canMapXPointers({}))
    Assert.is_false(PageMarks.canMapXPointers(nil))
end

do
    -- 图层可选 paint：画完下划线后自绘，不占位。
    local ui = newUi()
    local painted = 0
    local inst = PageMarks.add(ui, "rare", 30, { marks = function() return {} end, paint = function() painted = painted + 1 end })
    inst:paintTo(newBB())
    Assert.eq(painted, 1)
    Assert.len(inst.painted, 0)
end

do
    -- badge：不画下划线、不占位，对话气泡画在末行末尾（贴右边缘不越界），点按只认气泡。
    package.preload["ui/widget/textwidget"] = function()
        return { new = function(_cls, opts)
            return { text = opts.text, getSize = function() return { w = 16, h = 12 } end,
                paintTo = function() end, free = function() end }
        end }
    end
    package.preload["ui/font"] = function() return { getFace = function() return {} end } end
    local ui = newUi()
    local tapped = 0
    local inst = PageMarks.add(ui, "reviews", 20, layer({ {
        boxes = { { x = 10, y = 20, w = 30, h = 20 }, { x = 10, y = 40, w = 185, h = 20 } },
        badge = "9",
        tap = function() tapped = tapped + 1 end,
    } }))
    local bb = newBB()
    bb.getWidth = function() return 200 end
    bb.getHeight = function() return 200 end
    bb.getPixel = function() return { getColor8 = function() return { a = 255 } end } end
    bb.setPixel = function() end
    inst:paintTo(bb)
    local rect = inst.painted[1].pieces[1]
    Assert.is_true(rect.x + rect.w <= 200, "气泡不越过屏幕右缘")
    Assert.is_true(inst:onTap({ pos = { x = rect.x + 1, y = rect.y + 1 } }))
    Assert.eq(tapped, 1)
    Assert.is_false(inst:onTap({ pos = { x = 12, y = 25 } }), "气泡之外不响应")
end

do
    -- 气泡透明度：半透明时白底叠到黑底上变灰，缺省不透明时仍是纯白。
    local ui = newUi()
    PageMarks.add(ui, "reviews", 20, layer({ {
        boxes = { { x = 10, y = 40, w = 185, h = 20 } },
        badge = "9",
        alpha = 128,
    } }))
    local pixels = {}
    local bb = newBB()
    bb.getWidth = function() return 200 end
    bb.getHeight = function() return 200 end
    bb.getPixel = function() return { getColor8 = function() return { a = 0 } end } end
    bb.setPixel = function(_bb, x, y, color) pixels[x .. "," .. y] = color end
    ui._book_page_marks:paintTo(bb)
    Assert.eq(pixels["187,50"], 128, "气泡中心按透明度与底色混合")
end

--- 白底上若干行墨迹。rows[y] = true 表示这一行有字。
local function inkBB(rows, inverse)
    local bb = {
        getWidth = function() return 400 end,
        getHeight = function() return 400 end,
        getPixel = function(_bb, _x, y)
            local on = rows[y] == true
            if inverse then on = not on end
            local a = on and 0 or 255
            return { getColor8 = function() return { a = a } end }
        end,
        rects = {},
        paintRect = function(self, x, y, w) self.rects[#self.rects + 1] = { x = x, y = y, w = w } end,
    }
    if inverse then bb.getInverse = function() return 1 end end
    return bb
end

local function fill(rows, y0, y1)
    for y = y0, y1 do rows[y] = true end
end

local function lineYs(bb)
    local ys = {}
    for _idx, rect in ipairs(bb.rects) do ys[rect.y] = true end
    local out = {}
    for y in pairs(ys) do out[#out + 1] = y end
    table.sort(out)
    return out
end

do
    -- 没有像素可读（测试画布）时仍贴着行框底，旧行为不变。
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({
        { boxes = { { x = 0, y = 0, w = 40, h = 20 } }, solid = true, tap = function() end },
    }))
    local bb = newBB()
    inst:paintTo(bb)
    Assert.eq(bb.rects[1].y, 19)
end

do
    -- 点状：每点 2px、间隔 2px；不透明度 <255 走混合，不走 paintRect。
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({
        { boxes = { { x = 0, y = 0, w = 10, h = 20 } }, style = "dotted", alpha = 128, gray = 0x20,
            tap = function() end },
    }))
    local bb = newBB()
    local blended = {}
    bb.blendRectRGB32 = function(_bb, x, _y, w) blended[#blended + 1] = { x = x, w = w } end
    inst:paintTo(bb)
    Assert.len(bb.rects, 0, "半透明不走 paintRect")
    Assert.eq(blended[1].w, 2)
    Assert.eq(blended[2].x - blended[1].x, 4)
end

do
    -- offset 上下微调线位置，负数靠近文字。
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({
        { boxes = { { x = 0, y = 0, w = 40, h = 20 } }, solid = true, offset = -3, tap = function() end },
    }))
    local bb = newBB()
    inst:paintTo(bb)
    Assert.eq(bb.rects[1].y, 16)
end

do
    -- 字形在行框里偏上（下留白厚）：线要抬到两行墨迹正中，不能贴框底。
    -- 行框 y=100 h=40，墨迹 105–125，下一行墨迹从 145 起。笔画厚 2，中心在 135。
    local rows = {}
    fill(rows, 105, 125)
    fill(rows, 145, 165)
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({
        { boxes = { { x = 10, y = 100, w = 200, h = 40 } }, solid = true, tap = function() end },
    }))
    local bb = inkBB(rows)
    inst:paintTo(bb)
    Assert.eq(bb.rects[1].y, 134, "偏下的框底要抬到行距正中")
end

do
    -- 字形框贴着墨迹、行距在框外：线要降到空隙里，不能贴着字底。
    -- 行框 y=100 h=22，墨迹铺满 100–121，下一行从 140 起。空隙 122–139 的中心是 130.5。
    local rows = {}
    fill(rows, 100, 121)
    fill(rows, 140, 158)
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({
        { boxes = { { x = 10, y = 100, w = 200, h = 22 } }, solid = true, tap = function() end },
    }))
    local bb = inkBB(rows)
    inst:paintTo(bb)
    Assert.eq(bb.rects[1].y, 130, "贴着字的框底要降到行距正中")
    Assert.is_true(inst:onTap({ pos = { x = 20, y = 131 } }), "点在框外的线上也要命中")
end

do
    -- 段距比行距厚：线留在正常行距里，不漂进两段之间的大空白。
    -- 墨迹 105–120，下一段从 160 起（仍在一行高以内，但比本行留白厚）。按留白估下一行顶在 145，笔画顶 132。
    local rows = {}
    fill(rows, 105, 120)
    fill(rows, 160, 180)
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({
        { boxes = { { x = 10, y = 100, w = 200, h = 40 } }, solid = true, tap = function() end },
    }))
    local bb = inkBB(rows)
    inst:paintTo(bb)
    Assert.eq(bb.rects[1].y, 132)
end

do
    -- 同一行网格上，段首高框（段前距在上沿）和普通框用同一个偏移。
    -- 夜间反色：墨迹是亮的，照样取中。
    local rows = {}
    fill(rows, 105, 125)
    fill(rows, 145, 165)
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({ {
        boxes = {
            { x = 10, y = 80, w = 200, h = 60 },
            { x = 10, y = 140, w = 200, h = 40 },
        },
        solid = true,
        tap = function() end,
    } }))
    local bb = inkBB(rows, true)
    inst:paintTo(bb)
    local ys = lineYs(bb)
    Assert.eq(ys[1], 134, "段首高框对齐到行框底减同一个偏移")
    Assert.eq(ys[2], 174, "普通框用同一个偏移")
end

do
    -- 正文行数多过脚注时，按正文行高取中，不被更矮的框带跑。
    local rows = {}
    fill(rows, 105, 125)
    fill(rows, 145, 165)
    fill(rows, 185, 205)
    fill(rows, 300, 319)
    fill(rows, 330, 349)
    local ui = newUi()
    local inst = PageMarks.add(ui, "reviews", 20, layer({ {
        boxes = {
            { x = 10, y = 100, w = 200, h = 40 },
            { x = 10, y = 140, w = 200, h = 40 },
            { x = 10, y = 300, w = 40, h = 20 },
        },
        solid = true,
        tap = function() end,
    } }))
    local bb = inkBB(rows)
    inst:paintTo(bb)
    local ys = lineYs(bb)
    Assert.eq(ys[1], 134)
    Assert.eq(ys[2], 174)
    Assert.eq(ys[3], 314, "脚注跟着正文的偏移，不按自己更矮的框另算")
end
