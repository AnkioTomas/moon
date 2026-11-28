--[[--
features.ime.candidate_bar 离线用例：VirtualKeyboard / zh_CN 布局 / 词库全 stub。

候选条是自研 Strip widget（顶掉 addKeys 建的首行），假键盘给出最小容器壳：
kb[1][1][1][1] = VerticalGroup（其 [1] = 首行，行内键/span 交错，奇数位是键）。

验证：候选行按「开关 + 词库」插入与摘除、Strip 顶替首行、addChar/delChar 级
字母拦截与候选刷新、点候选提交、翻页、退格回退、换层（addKeys 重建）后
候选条仍活着、光标移走后不误删文本、大写与非字母走原路、
物理键盘 / SDL 文本输入（直调 inputbox 包装表）回退原生 IME、
关闭时全透传；月读词库缺失但 KO 码表可用时仍装候选条；两者皆无才透传。

@module tests.features.ime.candidate_bar_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")

-- ── 桩：UI 基础件 ────────────────────────────────────

package.preload["ui/uimanager"] = function()
    local q = {}
    local dirty_calls = 0
    return {
        setDirty = function()
            dirty_calls = dirty_calls + 1
        end,
        nextTick = function(_, f)
            q[#q + 1] = f
        end,
        scheduleIn = function(_, _, f)
            q[#q + 1] = f
        end,
        unschedule = function(_, f)
            for i = #q, 1, -1 do
                if q[i] == f then
                    table.remove(q, i)
                end
            end
        end,
        _flush = function()
            while #q > 0 do
                local batch = q
                q = {}
                for i = 1, #batch do
                    batch[i]()
                end
            end
        end,
        _dirtyCalls = function()
            return dirty_calls
        end,
    }
end
package.preload["ui/geometry"] = function()
    local Geom = {}
    Geom.__index = Geom
    function Geom:new(o) return setmetatable(o, self) end
    function Geom:copy() return Geom:new{ x = self.x, y = self.y, w = self.w, h = self.h } end
    return Geom
end
package.preload["ui/size"] = function()
    return { padding = { small = 4 } }
end
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = 0, COLOR_GRAY = 1, COLOR_WHITE = 2 }
end
package.preload["ui/widget/textwidget"] = function()
    return { new = function(_, o)
        return { text = o.text, fgcolor = o.fgcolor, setText = function(self, t) self.text = t end,
            getSize = function(self) return { w = #self.text * 10, h = 20 } end,
            free = function() end }
    end }
end

-- ── 桩：词库 ─────────────────────────────────────────

local dict_available = true
local dict_file_exists = true
local ko_available = true
local lookup_calls = {}
local WORDS = { "你好", "你好吗", "内耗", "拟合", "泥沼", "尼龙", "匿迹", "逆转", "匿名", "溺爱" }
local KO_WORDS = { nihao = { "你好", "倪浩" }, ni = { "你", "尼" } }
package.preload["features.ime.pinyin.dictionary"] = function()
    return {
        isAvailable = function()
            return dict_available or ko_available
        end,
        fileExists = function()
            return dict_file_exists
        end,
        lookup = function(code)
            lookup_calls[#lookup_calls + 1] = code
            if dict_available and code == "nihao" then
                return WORDS
            end
            if not dict_available and ko_available then
                return KO_WORDS[code] or {}
            end
            return {}
        end,
    }
end
local current_profile
package.preload["features.ime.registry"] = function()
    current_profile = {
        id = "pinyin",
        mapKey = function(key)
            if type(key) == "string" and key:match("^%a$") then
                key = key:lower()
                return key, key
            end
        end,
    }
    return {
        current = function() return current_profile end,
        isAvailable = function() return require("features.ime.pinyin.dictionary").isAvailable() end,
        lookup = function(_, code) return require("features.ime.pinyin.dictionary").lookup(code) end,
    }
end

-- ── 桩：zh_CN 键盘布局（只有一行字母键，候选行由被测模块注入）──────

local zh_keys = {
    { "q", "w", "e", "r", "t", "y", "u", "i", "o", "p" },
}
package.preload["ui/data/keyboardlayouts/zh_CN_keyboard"] = function()
    return { keys = zh_keys }
end

-- ── 桩：VirtualKeyboard 原型 ─────────────────────────
-- init 照真机语义：读布局模块 keys → addKeys 造键（layout[i][j]）与最小容器壳
-- → 照 zh_CN wrapInputBox 语义把 inputbox.addChars/delChar 包成 wrapMethod 表
-- （虚拟键与物理键盘/SDL 文本输入都经过这层包装表）。
-- 换层（Shift/Sym、number 输入框切字母层）只调 addKeys，键位全部重建。

local native_adds = {}
local native_dels = 0
local layout_view_updates = 0

local function fakeKey(width)
    return {
        label = "",
        width = width or 60,
        face = {},
        bold = false,
        flash_keyboard = true,
    }
end

--- 假输入框：charlist/charpos 照 InputText 语义（候选栏靠它校验输入码没脱节）
local function fakeInputBox()
    local inputbox = {
        charlist = {},
        charpos = 1,
        addChars = function(self, s)
            for c in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                table.insert(self.charlist, self.charpos, c)
                self.charpos = self.charpos + 1
            end
        end,
        delChar = function(self)
            if self.charpos > 1 then
                self.charpos = self.charpos - 1
                table.remove(self.charlist, self.charpos)
            end
        end,
    }
    function inputbox:initTextBox()
        layout_view_updates = layout_view_updates + 1
    end
    return inputbox
end

local function text(kb)
    return table.concat(kb.inputbox.charlist)
end

local wrapped_mt = { __call = function(self, ...) return self.func(...) end }

--- 模拟 zh_CN wrapInputBox：包装表默认 func 即原生 generic_ime 入口
---（字母被 IME 吃掉换成行内候选，不直接进文本；非字母直接落文本——照真身语义）。
local function wrapInputBox(ib)
    local plain_add = ib.addChars
    local plain_del = ib.delChar
    ib.addChars = setmetatable({
        func = function(_, s)
            native_adds[#native_adds + 1] = s
            if type(s) ~= "string" or not s:match("^%l+$") then
                plain_add(ib, s) -- 非字母：原生 IME 直接写文本
            end
        end,
        raw_method_call = function(_, s)
            plain_add(ib, s)
        end,
    }, wrapped_mt)
    ib.delChar = setmetatable({
        func = function()
            native_dels = native_dels + 1
        end,
        raw_method_call = function()
            plain_del(ib)
        end,
    }, wrapped_mt)
end

local VK = {
    key_padding = 2,
    addKeys = function(self)
        self._addKeys_count = (self._addKeys_count or 0) + 1
        self.layout = {}
        for _, row in ipairs(self.KEYS) do
            local widgets = {}
            for j = 1, #row do
                local key = fakeKey()
                local def = row[j]
                if type(def) == "table" then
                    key.label = def.label or ""
                elseif type(def) == "string" then
                    key.label = def
                end
                widgets[j] = key
            end
            self.layout[#self.layout + 1] = widgets
        end
        -- 最小容器壳：kb[1][1][1][1] = vg，vg[1] = 首行（键/span 交错，奇数位是键）
        local row1 = self.layout[1]
        local hg = { getSize = function() return { w = 618, h = 64 } end }
        for j = 1, #row1 do
            hg[2 * j - 1] = row1[j]
            if j < #row1 then
                hg[2 * j] = { width = 2 }
            end
        end
        local vg = { hg, getSize = function() return { w = 618, h = 64 } end }
        self[1] = { { { vg } } }
    end,
    init = function(self)
        self.KEYS = require("ui/data/keyboardlayouts/zh_CN_keyboard").keys
        self:addKeys()
        wrapInputBox(self.inputbox)
    end,
    addChar = function(self, key)
        self.inputbox:addChars(key)
    end,
    delChar = function(self)
        self.inputbox:delChar()
    end,
    onCloseWidget = function(self)
        self.closed = true
    end,
}
package.preload["ui/widget/virtualkeyboard"] = function()
    return VK
end

-- FocusManager 原生入口：被测模块包在外面，记录有没有落到原生
VK.onFocusMove = function(self) self.native_move = (self.native_move or 0) + 1 return true end
VK.onPress = function(self) self.pressed = self.layout[self.selected.y][self.selected.x] return true end

-- InputText 原型：实体键落在 onKeyPress，被测模块包在外面
local native_keys = {}
local InputTextProto = {
    onKeyPress = function(_self, key)
        native_keys[#native_keys + 1] = key.key
        return true
    end,
}
package.preload["ui/widget/inputtext"] = function()
    return InputTextProto
end

-- 纯按键焦点：只要开关与按阅读顺序的可点项
local focus_on = false
package.preload["ui.focus"] = function()
    return {
        enabled = function() return focus_on end,
        list = function(root) return root.items end,
    }
end

-- ── 被测模块 ─────────────────────────────────────────

local pinyin_on = true
local Bar = require("features.ime.candidate_bar")
Bar.install({ enabled = function() return pinyin_on end })

local function flush()
    require("ui/uimanager")._flush()
end

local function newKeyboard()
    local kb = setmetatable({ inputbox = fakeInputBox(), selected = { x = 1, y = 1 } }, { __index = VK })
    kb:init() -- 走包装后的 init：同步候选行 + addKeys 装候选条 + 替换包装表 func
    return kb
end

local function typeCode(kb, code)
    for i = 1, #code do
        VK.addChar(kb, code:sub(i, i))
    end
end

--- 打完字并冲刷防抖 → 查库回调
local function typeAndLookup(kb, code)
    typeCode(kb, code)
    flush()
end

--- 当前键盘的候选条（layout[1] 被候选条顶掉；焦点导航开着时 layout 已按屏幕重拼，取模块里的）
local function stripOf(kb)
    local first = kb.layout[1][1]
    return first.cells and first or Bar._strip
end

--- cells 里没有固定槽位：◀ 在 1，▶ 在末位，候选词紧挨着排在中间（含空档）
local function rowLabels(kb)
    local labels = {}
    local cells = stripOf(kb).cells
    for j = 1, #cells do
        local tw = cells[j] and cells[j].tw
        labels[j] = tw and tw.text or ""
    end
    return labels
end

--- 第 n 个候选词 cell（1 起；cells = ◀ 左档? 词×k 右档 ▶）
local function wordCell(kb, n)
    local cells = stripOf(kb).cells
    local count = 0
    for j = 2, #cells - 1 do
        local cell = cells[j]
        if cell.tw and cell.tw.text ~= "" then
            count = count + 1
            if count == n then
                return cell
            end
        end
    end
end

--- 条总宽守恒：cells 宽度和 + 缝数×gap == dimen.w
local function assertTotalWidth(kb)
    local strip = stripOf(kb)
    local sum = (#strip.cells - 1) * strip.gap
    for _, cell in ipairs(strip.cells) do
        sum = sum + cell.w
    end
    Assert.eq(sum, strip.dimen.w, "条总宽必须恒定")
end

--- 队列居中：两侧空档宽度差不超过 1px
local function assertCentered(kb)
    local cells = stripOf(kb).cells
    Assert.is_true(math.abs(cells[2].w - cells[#cells - 1].w) <= 1, "两侧空档必须对称（居中）")
end

-- ── 用例 ─────────────────────────────────────────────

-- 候选行注入：zh_CN 布局 keys[1] 被插入带标记的 10 键行，首行被 Strip 顶掉
do
    local kb = newKeyboard()
    Assert.is_true(zh_keys[1]._ime_bar == true, "候选行必须插到布局第一行")
    Assert.eq(#zh_keys[1], 10)
    Assert.eq(#zh_keys, 2, "原字母行保留")
    local strip = stripOf(kb)
    Assert.is_true(type(strip.paintTo) == "function", "首行必须是自研候选条")
    Assert.eq(#kb.layout[1], 1, "FocusManager 布局里整行一个部件")
    Assert.is_true(type(strip.dimen.copy) == "function", "DPad 确认键会 dimen:copy()，必须是 Geom")
    Assert.eq(strip.nav_w, 60, "◀▶ 宽度取自被顶掉的键")
    newKeyboard()
    Assert.eq(#zh_keys, 2, "连续 init 只保留一行候选行")
    Assert.is_nil(zh_keys[2]._ime_bar)
    Assert.eq(strip.budget, 480, "预算 = 7 槽 + 空档的原宽之和")
    Assert.eq(strip.gap, 2, "缝宽取自 keyboard.key_padding")
    Assert.eq(rowLabels(kb)[1], "◀")
    local labels = rowLabels(kb)
    Assert.eq(labels[#labels], "▶")
    Assert.is_false(kb.layout[2][1].flash_keyboard, "启用时所有布局键必须跳过阻塞式闪烁")
end

-- 候选 cell 宽 = 文本自然宽 + 左右内边距；条总宽恒定
do
    local kb = newKeyboard()
    typeCode(kb, "nihao") -- 停键前只显示拼音码
    local cell = wordCell(kb, 1)
    Assert.eq(cell.tw.text, "nihao")
    Assert.eq(cell.w, 5 * 10 + 2 * 10, "cell 宽 = 文本宽 + 左右 padding")
    assertTotalWidth(kb)
    flush()
    for i = #lookup_calls, 1, -1 do
        lookup_calls[i] = nil
    end
end

-- 队列不满时整体居中：余量均分到两侧空档，词紧凑排布（右侧不留透底灰带）
do
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    -- 词宽（文本+padding）：你好 80、你好吗 110、内耗/拟合/泥沼各 80 → 累计 430，尼龙 80 放不下
    Assert.eq(wordCell(kb, 1).tw.text, "你好")
    Assert.eq(wordCell(kb, 1).w, 80, "不拉长：词 cell 保持 文本宽+padding")
    Assert.eq(wordCell(kb, 5).tw.text, "泥沼")
    Assert.is_nil(wordCell(kb, 6), "放不下的词不占槽")
    assertCentered(kb)
    assertTotalWidth(kb)
    for i = #lookup_calls, 1, -1 do
        lookup_calls[i] = nil
    end
end

-- 字母输入：拼音码进输入框，候选条只重建 cells，不重建键盘。
do
    local kb = newKeyboard()
    local dirty_before = require("ui/uimanager")._dirtyCalls()
    typeCode(kb, "nihao")
    Assert.eq(text(kb), "nihao", "拼音码应先显示在输入框")
    Assert.eq(#lookup_calls, 0, "防抖未到期不得查库")
    Assert.eq(wordCell(kb, 1).tw.text, "nihao", "停键前候选条只显示拼音码")
    Assert.eq(require("ui/uimanager")._dirtyCalls(), dirty_before, "连打期间不得每键重绘整块键盘")
    flush()
    Assert.eq(lookup_calls[#lookup_calls], "nihao")
    Assert.eq(#lookup_calls, 1, "连打只查最后一次")
    Assert.eq(require("ui/uimanager")._dirtyCalls(), dirty_before + 1, "查询完成后只重绘一次候选行")
    Assert.eq(#native_adds, 0, "激活时字母不进原生 IME")
    Assert.eq(kb._addKeys_count, 1, "打字只重建候选条 cells，不得 addKeys 重建键盘")
    Assert.eq(wordCell(kb, 1).tw.text, "你好")
    Assert.eq(wordCell(kb, 2).tw.text, "你好吗")
    Assert.eq(wordCell(kb, 3).tw.text, "内耗")
    Assert.is_true(kb.KEYS[1][2].width > 0, "占位键宽必须有效（addKeys 基准行）")
end

-- 仓颉键帽显示字根，但预编辑和词库查询都使用字母编码。
do
    local pinyin_profile = current_profile
    local roots = { o = "人", n = "弓" }
    current_profile = {
        id = "cangjie",
        labels = roots,
        mapKey = function(key)
            key = type(key) == "string" and key:lower() or nil
            if key and roots[key] then return key, key end
        end,
    }
    local kb = newKeyboard()
    typeCode(kb, "on")
    Assert.eq(text(kb), "on", "仓颉预编辑必须显示字母编码")
    flush()
    Assert.eq(lookup_calls[#lookup_calls], "on", "仓颉词库仍按 ASCII 码查询")
    VK.delChar(kb)
    Assert.eq(text(kb), "o", "退格按一个编码字母删除")
    kb:onCloseWidget()
    current_profile = pinyin_profile
end

-- 物理键盘 / SDL 文本输入：直调 inputbox 包装表，不经过 VirtualKeyboard.addChar，
-- 回退原生 IME（与 pinyinplus 一致的取舍，Android 屏幕键盘不走这条路）
do
    local before = #native_adds
    local kb = newKeyboard()
    kb.inputbox:addChars("n")
    kb.inputbox:addChars("i")
    Assert.eq(#native_adds, before + 2, "SDL 文本输入必须走原生 IME")
    Assert.eq(text(kb), "", "字母被原生 IME 吃掉（行内候选），不进文本")
end

-- 键盘关闭必须取消尚未触发的查询。
do
    local before = #lookup_calls
    local kb = newKeyboard()
    typeCode(kb, "ni")
    kb:onCloseWidget()
    flush()
    Assert.is_true(kb.closed)
    Assert.eq(#lookup_calls, before, "关闭后的防抖查询不得再访问词库")
end

-- 点候选：插整词，候选条清空
do
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    local view_updates_before = layout_view_updates
    wordCell(kb, 2).callback() -- 第 2 个候选「你好吗」
    Assert.eq(text(kb), "你好吗")
    Assert.eq(layout_view_updates, view_updates_before + 1, "候选提交只能重建一次文本布局")
    Assert.is_nil(wordCell(kb, 1), "提交后候选条清空")
end

-- 空格提交首选：查词完成后提交首个词，不把空格写进输入框。
do
    local before = #native_adds
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    VK.addChar(kb, " ")
    Assert.eq(text(kb), "你好")
    Assert.eq(#native_adds, before, "拼写中的空格不应进入原生 IME")
    Assert.is_nil(wordCell(kb, 1), "空格提交后候选条清空")
end

-- 空格不等待查词：候选尚未返回时提交当前拼音，也不留下空格。
do
    local before = #native_adds
    local kb = newKeyboard()
    typeCode(kb, "ni")
    VK.addChar(kb, " ")
    Assert.eq(text(kb), "ni")
    Assert.eq(#native_adds, before, "查词未完成时空格也不应透传")
    flush()
    Assert.is_nil(wordCell(kb, 1), "已提交的拼写不得被延迟查词重新显示")
end

-- 换层：addKeys 重建全部键位（Shift/Sym、number 输入框切字母层），候选条必须重装
do
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    kb:addKeys() -- 换层
    Assert.eq(wordCell(kb, 1).tw.text, "你好", "换层后候选必须画在新候选条上")
    wordCell(kb, 1).callback() -- 新候选条上的候选可点
    Assert.eq(text(kb), "你好")
end

-- 翻页：固定七个候选槽；▶ 翻页、◀ 回翻（第二页不满员，队列居中）
do
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    local cells = stripOf(kb).cells
    cells[#cells].callback() -- ▶
    Assert.eq(wordCell(kb, 1).tw.text, "逆转")
    Assert.eq(wordCell(kb, 3).tw.text, "溺爱")
    Assert.is_nil(wordCell(kb, 4), "第二页只剩三个候选")
    assertCentered(kb)
    assertTotalWidth(kb)
    stripOf(kb).cells[1].callback() -- ◀
    Assert.eq(wordCell(kb, 1).tw.text, "你好")
end

-- 翻页按钮的灰显与可用性
do
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    local cells = stripOf(kb).cells
    Assert.is_nil(cells[1].callback, "第一页 ◀ 不可点")
    Assert.eq(cells[1].tw.fgcolor, 1, "第一页 ◀ 灰显")
    Assert.eq(cells[#cells].tw.fgcolor, 0, "有下一页时 ▶ 正常色")
    cells[#cells].callback() -- ▶
    cells = stripOf(kb).cells
    Assert.eq(cells[1].tw.fgcolor, 0, "第二页 ◀ 可点")
    Assert.is_nil(cells[#cells].callback, "最后一页 ▶ 不可点")
end

-- 退格：有输入码时逐字母回退；码空后删普通文本
do
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    VK.delChar(kb)
    Assert.eq(text(kb), "niha")
    Assert.eq(lookup_calls[#lookup_calls], "nihao", "退格后防抖未到期不查库")
    flush()
    Assert.eq(lookup_calls[#lookup_calls], "niha")
    for _ = 1, 4 do
        VK.delChar(kb) -- 删空剩余字母
    end
    Assert.eq(text(kb), "")
    Assert.eq(native_dels, 0, "激活时退格不走原生 IME")
end

-- 拼音码不属于输入框文本：移动光标后点候选仍在当前位置提交。
do
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    kb.inputbox.charpos = 1 -- 用户点了文本别处
    wordCell(kb, 1).callback()
    Assert.eq(text(kb), "nihao", "光标移走后不应错误替换文本")
end

-- 非字母 / 大写：结束拼写、字母留作普通文本、按键走原路（原生 IME 收到时码栈是空的，
-- 等价普通文本写入）、候选条清空
do
    local before = #native_adds
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    VK.addChar(kb, "，")
    Assert.eq(#native_adds, before + 1, "非字母走原路进原生通道")
    Assert.eq(text(kb), "nihao，", "拼音码和标点应保留")
    Assert.is_nil(wordCell(kb, 1), "候选条已清空")
    VK.addChar(kb, "N")
    Assert.eq(text(kb), "nihao，n", "大写字母也应进入拼音候选状态")
end

-- 非字符串键（上游偶发空键位）：吞掉，不进原生（addChars(nil) 会崩）
do
    local before = #native_adds
    local kb = newKeyboard()
    VK.addChar(kb, nil)
    Assert.eq(#native_adds, before, "空键必须吞掉")
end

-- 预算耗尽：放不下的词整词跳过（不截断、不显示、不可点），后面的短词照常上屏；
-- 没坐满的队列整体居中。回归：截断出 0/过小的 max_width 会让
-- xtext makeLine 抛错（Kindle 真机崩溃）。
do
    local dict = require("features.ime.pinyin.dictionary")
    local orig_lookup = dict.lookup
    local long1 = string.rep("a", 40) -- 400+20 = 420 ≤ 预算 480，占满后剩 60
    local long2 = string.rep("b", 20) -- 200+20 = 220 > 剩余 60：跳过
    local short = string.rep("c", 6) -- 60+20 = 80 > 60：也跳过
    dict.lookup = function()
        return { long1, long2, short, "ddd" } -- "ddd" = 30+20 = 50 ≤ 60：上屏
    end
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    Assert.eq(wordCell(kb, 1).tw.text, long1)
    Assert.eq(wordCell(kb, 1).w, 420)
    Assert.eq(wordCell(kb, 2).tw.text, "ddd", "放不下的词跳过后，短词紧凑上屏")
    Assert.eq(wordCell(kb, 2).w, 50)
    Assert.is_nil(wordCell(kb, 3), "放不下的词不占槽")
    assertCentered(kb)
    assertTotalWidth(kb)
    dict.lookup = orig_lookup
end

-- 月读 sqlite 坏了 / 未下载：仍装候选条，查 KO 码表
do
    dict_available = false
    dict_file_exists = true
    ko_available = true
    local kb = newKeyboard()
    Assert.is_true(zh_keys[1]._ime_bar == true, "无月读词库仍装候选行")
    typeAndLookup(kb, "nihao")
    Assert.eq(wordCell(kb, 1).tw.text, "你好", "候选用 KO 码表")
    Assert.eq(wordCell(kb, 2).tw.text, "倪浩")
    dict_file_exists = false
    kb = newKeyboard()
    typeAndLookup(kb, "ni")
    Assert.eq(wordCell(kb, 1).tw.text, "你")
    dict_available = true
    dict_file_exists = true
end

-- 月读词库与 KO 码表都不可用：候选行摘掉，输入透传原生 IME
do
    dict_available = false
    ko_available = false
    local before = #native_adds
    local kb = newKeyboard()
    Assert.is_nil(zh_keys[1]._ime_bar, "无任何候选源时候选行必须摘掉")
    Assert.is_true(kb.layout[1][1].flash_keyboard, "无候选源时不得改变原生键盘反馈")
    Assert.eq(#zh_keys, 1)
    Assert.eq(#kb.layout, 1, "键盘少一行")
    typeCode(kb, "ni")
    Assert.eq(#native_adds, before + 2, "无候选源时字母透传原生 IME")
    Assert.eq(text(kb), "", "不透写输入框")
    dict_available = true
    ko_available = true
end

-- 月读词库就位后：下次键盘 init 用月读词表（无需重装 hook）
do
    local kb = newKeyboard()
    Assert.is_true(zh_keys[1]._ime_bar == true, "词库可用后候选行回来")
    typeAndLookup(kb, "nihao")
    Assert.eq(wordCell(kb, 1).tw.text, "你好")
    Assert.eq(wordCell(kb, 3).tw.text, "内耗", "月读词表优先于 KO")
end

-- 简繁转换：查词结果按 ime_script 转字形；默认 keep 原样
do
    local ime = require("utils.settings").get("features.ime")
    Assert.eq(ime.ime_script, "keep")
    ime.ime_script = "traditional"
    local got
    package.loaded["features.ime.script"] = {
        convertWords = function(words, target)
            got = target
            local out = {}
            for i, w in ipairs(words) do out[i] = w == "内耗" and "內耗" or w end
            return out
        end,
    }
    local kb = newKeyboard()
    typeAndLookup(kb, "nihao")
    Assert.eq(got, "traditional")
    Assert.eq(wordCell(kb, 3).tw.text, "內耗")
    ime.ime_script = "keep"
    package.loaded["features.ime.script"] = nil
end

-- 换布局前放弃未提交的输入码：光标还在码上就删掉；光标离开则保留文本
do
    local kb = newKeyboard()
    typeCode(kb, "ni")
    Assert.eq(text(kb), "ni")
    Bar.abandon()
    Assert.eq(text(kb), "")
    kb.inputbox:addChars("留")
    typeCode(kb, "hao")
    Assert.eq(text(kb), "留hao")
    kb.inputbox.charpos = 2
    Bar.abandon()
    Assert.eq(text(kb), "留hao")
    Bar.abandon()
    Assert.eq(text(kb), "留hao")
end

-- 功能关闭：全透传且摘行
do
    pinyin_on = false
    local before = #native_adds
    local kb = newKeyboard()
    Assert.is_nil(zh_keys[1]._ime_bar, "关闭后候选行必须摘掉")
    typeCode(kb, "abc")
    Assert.eq(#native_adds, before + 3, "关闭时字母全透传")
    pinyin_on = true
end

-- ── 实体键盘（K3）：字母落在 InputText:onKeyPress，转给键盘同一条路 ──────────

local function key(name, mods)
    local k = { key = name, modifiers = mods or {} }
    k[name] = true
    return k
end

do
    local kb = newKeyboard()
    kb.visible = true
    local ib = kb.inputbox
    ib.focused = true
    local before = #native_keys
    Assert.is_true(InputTextProto.onKeyPress(ib, key("N")))
    Assert.is_true(InputTextProto.onKeyPress(ib, key("I")))
    Assert.eq(text(kb), "ni", "实体字母进月读输入码（小写）")
    Assert.eq(#native_keys, before, "月读接走的键不落原生")
    InputTextProto.onKeyPress(ib, key("Del"))
    Assert.eq(text(kb), "n", "拼写中删除回退输入码")
    InputTextProto.onKeyPress(ib, key("I"))
    InputTextProto.onKeyPress(ib, key("H"))
    InputTextProto.onKeyPress(ib, key("A"))
    InputTextProto.onKeyPress(ib, key("O"))
    flush()
    InputTextProto.onKeyPress(ib, key(" "))
    Assert.eq(text(kb), "你好", "拼写中空格上屏首选")
    InputTextProto.onKeyPress(ib, key(" "))
    Assert.eq(native_keys[#native_keys], " ", "没在拼写的空格走原生")
    InputTextProto.onKeyPress(ib, key("N", { Shift = true }))
    Assert.eq(native_keys[#native_keys], "N", "带修饰键走原生")
    InputTextProto.onKeyPress(ib, key("Del"))
    Assert.eq(native_keys[#native_keys], "Del", "没在拼写的删除走原生")
    ib.focused = false
    local n = #native_keys
    InputTextProto.onKeyPress(ib, key("N"))
    Assert.eq(#native_keys, n + 1, "没聚焦的输入框不接管")
end

-- 键盘收起时打字：先把键盘弹出来（候选行在键盘上）
do
    local kb = newKeyboard()
    kb.inputbox.focused = true
    local shown = 0
    kb.inputbox.onShowKeyboard = function() shown = shown + 1 kb.visible = true end
    InputTextProto.onKeyPress(kb.inputbox, key("N"))
    Assert.eq(shown, 1)
    InputTextProto.onKeyPress(kb.inputbox, key("I"))
    Assert.eq(shown, 1, "已经弹出就不再弹")
    Assert.eq(text(kb), "ni")
end

-- ── 五向焦点：弹窗项 → 候选行 → 键位行，一张 layout ──────────

local Geom = require("ui/geometry")

local function rect(x, y, w, h) return Geom:new{ x = x, y = y, w = w, h = h } end

--- 屏幕：字段 (0,0) 600×40；按钮行 y=50：取消 0..290、确定 310..600；
--- 候选条 y=500；键位行 y=570，10 个键各 60 宽。
local function focusScene()
    focus_on = true
    local kb = newKeyboard()
    kb.visible = true
    local field = { dimen = rect(0, 0, 600, 40), onTapThemeArea = true }
    local cancel = { dimen = rect(0, 50, 290, 30) }
    local ok = { dimen = rect(310, 50, 290, 30) }
    local host = { { items = { field, cancel, ok } } }
    kb.inputbox.parent = host
    kb.inputbox.dimen = rect(8, 8, 584, 24)
    kb.inputbox.focused = true
    for j, k in ipairs(kb.layout[2]) do
        k.dimen = rect((j - 1) * 62, 570, 60, 60)
        k.handleEvent = function(self, ev) self.focused = ev.handler == "onFocus" end
    end
    local strip = stripOf(kb)
    strip.dimen.x, strip.dimen.y, strip.painted = 0, 500, true
    Bar.abandon() -- 按条的坐标重排 cells
    return kb, host, field, cancel, ok
end

local function focused(kb) return kb.layout[kb.selected.y][kb.selected.x] end

local function move(kb, dx, dy) return VK.onFocusMove(kb, { dx, dy }) end

do
    local kb, host, field, cancel, ok = focusScene()
    -- 键盘刚弹出：焦点在正在输入的字段
    move(kb, 0, 0)
    Assert.eq(focused(kb).target, field, "初始焦点在输入字段")
    Assert.eq(host[1].items[host._focus_idx], field, "弹窗画框跟着焦点")
    move(kb, 0, 1)
    Assert.eq(focused(kb).target, cancel, "下 → 按钮行横向最近（字段中心 300 离取消 145 更近）")
    move(kb, 1, 0)
    Assert.eq(focused(kb).target, ok, "右 → 确定")
    move(kb, 1, 0)
    Assert.eq(focused(kb).target, cancel, "行尾再右环绕到行首")
    move(kb, 0, 1)
    Assert.eq(focused(kb), kb.layout[3][3], "没在拼写：下 → 键位行，落到横向最近的键（取消中心 145）")
    Assert.is_true(focused(kb).focused, "键收到 Focus")
    Assert.eq(host._focus_idx, false, "焦点离开弹窗：弹窗不画框")
    move(kb, 0, 1)
    Assert.eq(focused(kb).target, field, "最底再下环绕到最上")
    move(kb, 0, -1)
    Assert.eq(focused(kb), kb.layout[3][5], "最上再上环绕到最底（字段中心 300）")
    Assert.eq(kb.native_move, nil, "全程不落原生 FocusManager")
end

-- 打字：候选出来时焦点在弹窗 → 跳到首个候选；左右选词；选完回到字段
do
    local kb, host, field = focusScene()
    move(kb, 0, 0)
    typeAndLookup(kb, "nihao")
    Assert.eq(focused(kb).word, "你好", "候选出来焦点落在首个候选词")
    Assert.eq(host._focus_idx, false)
    move(kb, 1, 0)
    Assert.eq(focused(kb).word, "你好吗")
    Assert.eq(stripOf(kb).focus_role, 2, "条上高亮跟着焦点")
    VK.onPress(kb)
    Assert.eq(kb.pressed.word, "你好吗", "中心键点的是焦点所在的候选")
    focused(kb).callback() -- 点按的效果：选词
    Assert.eq(text(kb), "你好吗")
    Assert.eq(focused(kb).target, field, "选完候选行消失，焦点回到输入字段")
end

-- 空格上屏焦点所在的词；翻页时焦点留在 ▶
do
    local kb = focusScene()
    move(kb, 0, 0)
    typeAndLookup(kb, "nihao")
    move(kb, -1, 0)
    Assert.eq(focused(kb).role, "next", "首词再左环绕到 ▶（第 1 页 ◀ 不可点，不进焦点）")
    Bar.lookup.pages[3] = { "多一页" }
    focused(kb).callback()
    Assert.eq(focused(kb).role, "next", "翻页后焦点仍在 ▶")
    focused(kb).callback()
    local row = kb.layout[kb.selected.y]
    Assert.eq(focused(kb), row[#row], "末页 ▶ 失效：焦点落到同行最近的项（末个词）")
    Assert.eq(focused(kb).word, "多一页")
    move(kb, 1, 0)
    Assert.eq(focused(kb).role, "prev", "行尾再右环绕到 ◀")
    move(kb, 1, 0)
    VK.addChar(kb, " ")
    Assert.eq(text(kb), "多一页", "空格上屏焦点所在的候选")
end

-- 焦点在键上打字（屏幕键盘打字）不被候选抢走；键盘关闭把焦点还给弹窗
do
    local kb, host = focusScene()
    move(kb, 0, 0)
    move(kb, 0, 1)
    move(kb, 0, 1)
    local on_key = focused(kb)
    typeAndLookup(kb, "nihao")
    Assert.eq(focused(kb), on_key, "焦点在键上，候选出来也不动")
    VK.onCloseWidget(kb)
    Assert.is_nil(host._focus_idx, "键盘关闭：弹窗重新取焦点")
    Assert.is_true(host._focus_dirty)
    Assert.is_false(on_key.focused, "键盘上的焦点框清掉")
end

-- 焦点在键上用实体键打字：焦点交回字段，候选出来落到首个候选词
do
    local kb, _host, field = focusScene()
    move(kb, 0, 0)
    move(kb, 0, 1)
    move(kb, 0, 1)
    local on_key = focused(kb)
    Bar.lookup.code = "x" -- 拼写中、候选还没回来
    Bar.lookup.pages = {}
    InputTextProto.onKeyPress(kb.inputbox, key(" "))
    Assert.is_false(on_key.focused, "键位焦点框清掉")
    Assert.eq(focused(kb).target, field, "实体键打字焦点回字段")
    Bar.abandon()
    InputTextProto.onKeyPress(kb.inputbox, key("N"))
    InputTextProto.onKeyPress(kb.inputbox, key("I"))
    flush()
    Assert.eq(focused(kb).strip ~= nil, true, "候选出来落到候选行")
    Assert.eq(focused(kb).role, 1, "首个候选词")
    focus_on = false
end

-- 触屏设备（焦点导航关）：方向键走原生
do
    local kb = newKeyboard()
    move(kb, 0, 1)
    Assert.eq(kb.native_move, 1)
end

-- 清理：preload 桩不卸会污染后续 spec
for _, name in ipairs({
    "ui/uimanager", "ui/size", "ffi/blitbuffer", "features.ime.pinyin.dictionary",
    "ui/data/keyboardlayouts/zh_CN_keyboard", "ui/widget/virtualkeyboard",
    "ui/widget/textwidget", "ui/widget/inputtext", "ui.focus",
}) do
    package.preload[name] = nil
    package.loaded[name] = nil
end
package.loaded["features.ime.candidate_bar"] = nil
