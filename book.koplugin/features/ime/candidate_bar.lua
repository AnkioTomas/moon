--[[--
中文输入法候选栏：复用 zh_CN 键盘并按当前方法解释按键。

@module koplugin.book.features.ime.candidate_bar
--]]

local Geom = require("ui/geometry")
local Strip = require("features.ime.strip")
local Registry = require("features.ime.registry")
local util = require("util")
local Job = require("workers.job")
local Guard = require("ui.guard")

local ZH_MODULE = "ui/data/keyboardlayouts/zh_CN_keyboard"
local SLOT_COUNT = Strip.SLOT_COUNT

local Bar = {
    _enabled = nil,
    _hooked = false,
    _want = false,
    _active = false,
    _keyboard = nil,
    _strip = nil,
    _profile = nil,
    lookup = {
        code = "",
        preedit = {},
        pages = {},
        page = 1,
        debounce = nil,
        job = nil,
        generation = 0,
    },
}

-- ── 基础工具 ─────────────────────────────────────────

--- 绕过 IME 包装直写输入框，避免候选字再次进入原生 IME。
---@param inputbox table InputText 实例
---@param chars string
local function rawAddChars(inputbox, chars)
    local f = inputbox.addChars
    if type(f) == "table" and f.raw_method_call then
        f:raw_method_call(chars)
    else
        inputbox:addChars(chars)
    end
end

--- 绕过 IME 包装删除光标前一个字符。
---@param inputbox table InputText 实例
local function rawDelChar(inputbox)
    local f = inputbox.delChar
    if type(f) == "table" and f.raw_method_call then
        f:raw_method_call()
    else
        inputbox:delChar()
    end
end

--- 把光标前 count 个字符整体换成 chars。
--- InputText 没有批量替换 API。候选提交若循环 delChar，会让每个拼音字母都
--- free/init 一遍 TextBoxWidget；Kindle 上这比查词慢得多。直接改 charlist
--- 后只重排一次（调用方已经过 codeAtCursor，charlist/charpos 必然存在）。
---@param inputbox table InputText 实例
---@param count number 待替换的字符数（已输入的拼音码长度）
---@param chars string 替换成的词
---@return boolean 只读、不可编辑或光标前不足 count 个字符时 false
local function rawReplaceBeforeCursor(inputbox, count, chars)
    if inputbox.readonly
            or inputbox.isTextEditable and not inputbox:isTextEditable(true) then
        return false
    end
    local start_pos = inputbox.charpos - count
    if start_pos < 1 then
        return false
    end
    for _n = 1, count do
        table.remove(inputbox.charlist, start_pos)
    end
    local added = util.splitToChars(chars)
    for i = #added, 1, -1 do
        table.insert(inputbox.charlist, start_pos, added[i])
    end
    inputbox.charpos = start_pos + #added
    inputbox.undo_charlist = nil
    inputbox.is_text_edited = true
    inputbox:initTextBox(nil, true)
    return true
end

--- 在 zh_CN 布局数据首部插入候选行。调用前 applyKeyboardLabels 已把布局恢复成
--- 不含候选行的基线，所以这里只管插入。
--- 必须在 VirtualKeyboard:init 读 keys 之前调用——键盘高度按行数算。
--- 行内空键数量决定 addKeys 的基准键宽。建出来的首行随后
--- 被 Strip 整条顶掉，这些键只是占位。
---@param columns number 普通布局 10，完整注音布局 11
local function insertBarRow(columns)
    local row = { _ime_bar = true }
    for i = 1, columns do
        row[i] = { label = "", width = 1.0 }
    end
    row[1].label = "◀"
    row[columns].label = "▶"
    table.insert(require(ZH_MODULE).keys, 1, row)
end

local keyboard_baseline

---@return string|nil
local function primaryChar(value)
    if type(value) == "string" then return #value == 1 and value or nil end
    if type(value) ~= "table" then return nil end
    for i = 1, #value do
        local found = primaryChar(value[i])
        if found then return found end
    end
end

--- 大千注音默认层需要 11/10/10/11 个字符键。
--- zh_CN 基于英文布局：缺少 - , . /，且分号在 Shift 层；这里只修正这些真实键位。
---@param keys table
local function applyZhuyinKeys(keys)
    keys[1][11] = { "-", "-", "-", "-" }
    keys[3][10][2] = util.tableDeepCopy(keys[3][10][1])

    local row = keys[4]
    if row[1] and row[1].label then table.remove(row, 1) end
    table.insert(row, #row, { ",", ",", ",", "," })
    table.insert(row, #row, { ".", ".", ".", "." })
    table.insert(row, #row, { "/", "/", "/", "/" })
    row[#row].width = 1.0
end

--- 每次初始化先恢复原始 zh_CN 键帽，再应用当前输入法标签。
---@param profile table|nil
local function applyKeyboardLabels(profile)
    local layout = require(ZH_MODULE)
    if not keyboard_baseline then
        keyboard_baseline = util.tableDeepCopy(layout.keys)
    end
    local restored = util.tableDeepCopy(keyboard_baseline)
    for key in pairs(layout.keys) do layout.keys[key] = nil end
    for key, value in pairs(restored) do layout.keys[key] = value end
    if not profile then return end
    if profile.rows then
        local rows = profile.rows(layout.keys)
        for i = #layout.keys, 1, -1 do layout.keys[i] = nil end
        for i, row in ipairs(rows) do layout.keys[i] = row end
        return
    end
    if profile.id == "zhuyin" then
        applyZhuyinKeys(layout.keys)
    end
    local labels = profile.labels
    if type(labels) ~= "table" then return end
    -- 字根 / 韵母键帽可关：关上保留原生字母键帽。
    if profile.optional_labels and not require("utils.settings").get("features.ime").ime_keycaps then
        return
    end
    for _idx, row in ipairs(layout.keys) do
        for _idx, key in ipairs(row) do
            if type(key) == "table" then
                for layer = 1, 2 do
                    local raw = primaryChar(key[layer])
                    local code = raw and raw:lower()
                    local label = code and labels[code]
                    if label then
                        local value = key[layer]
                        local alt = profile.show_codes and code:upper() or nil
                        if type(value) == "table" then
                            value.label = label
                            value.alt_label = alt
                        else
                            key[layer] = {
                                label = label,
                                alt_label = alt,
                                value,
                            }
                        end
                    end
                end
            end
        end
    end
end

--- 把当前键盘标记为脏区，让候选行在本轮刷新里重画（无键盘时无操作）。
--- 只标记脏区，让 UIManager 在本轮 forceRePaint 里画：
--- 自行 widgetRepaint 候选条会跟 VirtualKey 的 invert/forceRePaint 抢 buffer，真机闪退。
--- 刷新类型必须留灰阶（ui）：fast 在 Kindle 上是 DU 波形（2 级灰），
--- 会把键缝透出的浅灰分割线量化成白，打字后候选行就没线了。
local function redraw()
    if not Bar._keyboard then
        return
    end
    require("ui/uimanager"):setDirty(Bar._keyboard, function()
        return "ui", Bar._keyboard.dimen
    end)
end

-- ── 候选状态 ─────────────────────────────────────────

--- 结束本次拼写：取消在途查询，清空输入码与候选分页。
local function clearCode()
    Bar.lookup.generation = Bar.lookup.generation + 1
    if Bar.lookup.debounce then
        Bar.lookup.debounce:cancel()
    end
    if Bar.lookup.job then
        Bar.lookup.job:cancel()
    end
    Bar.lookup.job = nil
    Bar.lookup.code = ""
    Bar.lookup.preedit = {}
    Bar.lookup.pages = {}
    Bar.lookup.page = 1
end

--- 按候选槽数把词表切成分页（保持词频序）。
---@param words string[]
---@return string[][]
local function makePages(words)
    local pages, page = {}, {}
    for _idx, word in ipairs(words) do
        if #page == SLOT_COUNT then
            pages[#pages + 1], page = page, {}
        end
        page[#page + 1] = word
    end
    if #page > 0 then
        pages[#pages + 1] = page
    end
    return pages
end

--- 校验光标前紧邻的字符确实是当前输入码。
--- 用户点走光标或别处改了文本时会不成立，此时必须放弃这次拼写而不是乱替换。
---@param inputbox table InputText 实例
---@return boolean
local function codeAtCursor(inputbox)
    local pos = inputbox.charpos
    if not pos then
        return false
    end
    for i = #Bar.lookup.preedit, 1, -1 do
        pos = pos - 1
        if inputbox.charlist[pos] ~= Bar.lookup.preedit[i] then
            return false
        end
    end
    return true
end

--- 提交候选：删掉已输入的字母、插入整词，并结束本次拼写。
---@param word string
---@return boolean 无输入码、光标已离开输入码或替换失败时 false
local function commit(word)
    local inputbox = Bar._keyboard and Bar._keyboard.inputbox
    if not inputbox or Bar.lookup.code == "" then
        return false
    end
    if not codeAtCursor(inputbox) then
        clearCode()
        return false
    end
    if not rawReplaceBeforeCursor(inputbox, #Bar.lookup.preedit, word) then
        return false
    end
    clearCode()
    return true
end

-- ── 五向焦点 ─────────────────────────────────────────
-- 纯按键设备（K3）键盘弹着时，方向键 / 中心键都归键盘的 FocusManager（它是顶层窗口）。
-- 一张 layout 按屏幕从上到下：输入弹窗的可点项（字段、取消 / 确定，同高的成一行）→ 候选行（拼写中）
-- → 键盘各行。上下换行（落到横向最近的项），左右在行内走，到头环绕。
-- 中心键是 FocusManager 原生的：在焦点项中心合成点按；落在弹窗上的点按由 UIManager 转给
-- is_always_active 的弹窗，所以弹窗按钮、候选词、键位一律「点它」。
-- 弹窗自己的焦点框（ui/focus）只在焦点落在弹窗项上时画，其余时间 _focus_idx = false。

--- 弹窗可点项的代理：dimen 跟着原控件走（重绘可能换掉 dimen 表），Focus / Unfocus 改弹窗焦点下标。
local FormItem = {}
function FormItem.__index(item, key)
    if key == "dimen" then return item.target.dimen end
    return FormItem[key]
end

---@param event table
function FormItem:handleEvent(event)
    local host = self.host
    if event.handler == "onFocus" then
        host._focus_list, host._focus_idx = self.list, self.idx
    elseif event.handler == "onUnfocus" then
        if host._focus_list and host._focus_list[host._focus_idx] == self.target then
            host._focus_idx = false
        end
    else
        return
    end
    require("ui/uimanager"):setDirty(host, "ui")
end

--- 重建前后认同一项：弹窗项看原控件，候选 cell 看 role（翻页会重建 cell），键位看对象本身。
local function sameItem(a, b)
    if a == b then return true end
    if a.target then return a.target == b.target end
    return a.strip ~= nil and b.strip ~= nil and a.role == b.role
end

---@return table[][] 弹窗可点项按行（Focus.list 已按竖向中心、同行按 x 排好）
local function formRows(kb)
    local host = kb.inputbox and kb.inputbox.parent
    local list = host and host[1] and require("ui.focus").list(host[1])
    local rows, bottom = {}, nil
    for i, w in ipairs(list or {}) do
        local d = w.dimen
        -- 竖向有重叠的算同一行（按钮高矮不一时中心对不齐）
        if not bottom or d.y >= bottom then
            rows[#rows + 1], bottom = {}, d.y + d.h
        end
        bottom = math.max(bottom, d.y + d.h)
        local row = rows[#rows]
        row[#row + 1] = setmetatable({ host = host, list = list, idx = i, target = w }, FormItem)
    end
    return rows
end

---@return number, number
local function center(item)
    local d = item.dimen
    return d.x + d.w / 2, d.y + d.h / 2
end

--- 行内横向离 item 最近的项。
---@return number
local function nearestX(row, item)
    local ix = center(item)
    local best, best_d = 1, nil
    for x, w in ipairs(row) do
        local d = math.abs(center(w) - ix)
        if not best_d or d < best_d then best, best_d = x, d end
    end
    return best
end

--- 换 layout 并把焦点挪到 rows[y][x]；旧焦点项自己发 Unfocus（换表后 FocusManager 已找不到它）。
local function focusAt(kb, rows, x, y, cur)
    local Event = require("ui/event")
    local target = rows[y][x]
    kb.layout, kb._ime_focus = rows, target
    kb.selected.x, kb.selected.y = x, y
    if cur and cur ~= target then cur:handleEvent(Event:new("Unfocus")) end
    target:handleEvent(Event:new("Focus"))
    redraw()
end

--- 按当前屏幕重建 layout，焦点依次取：
--- 1. 新一轮候选出来（first）且焦点在弹窗或候选行上 → 首个候选词（中心键即选它）；
--- 2. 原焦点项还在 → 不动（翻页时 ◀▶ 不动）；
--- 3. 原焦点在候选行、候选行没了（选完词）→ 回到正在输入的字段；
--- 4. 原焦点项没了（键盘换层重建键位、翻到末页 ▶ 失效）→ 离它最近的项（候选 cell 只在候选行里找）；
--- 5. 键盘刚弹出、还没焦点 → 正在输入的字段。
---@param kb table VirtualKeyboard
---@param first boolean|nil 候选是新查出来的
---@return table[][]|nil rows
local function syncFocus(kb, first)
    -- 键盘画过（候选条有了屏幕坐标）才拼：之前键位的 dimen 还是初值，算不出方位
    if not (kb == Bar._keyboard and Bar._strip and Bar._strip.painted
            and require("ui.focus").enabled()) then
        return
    end
    local rows = formRows(kb)
    local cand = Bar._strip:focusable()
    if #cand > 0 then rows[#rows + 1] = cand end
    for _idx, row in ipairs(Bar._key_rows) do
        rows[#rows + 1] = row
    end
    local function find(want)
        for y, row in ipairs(rows) do
            for x, w in ipairs(row) do
                if want(w) then return x, y end
            end
        end
    end
    -- 焦点项记在键盘上：换层时 addKeys 整张换掉 layout，selected 坐标就对不上了；
    -- 键盘自带的 selected 初值也不算焦点
    local cur = kb._ime_focus
    local x, y
    if first and #cand > 0 and cur and (cur.target or cur.strip) then
        x, y = find(function(w) return w == cand[1] end)
    end
    if not x and cur then
        x, y = find(function(w) return sameItem(cur, w) end)
    end
    if not x and cur and not (cur.strip and #cand == 0) then
        local cx, cy = center(cur)
        local best
        for ry, row in ipairs(rows) do
            -- 候选 cell 只在候选行里找（翻到末页 ▶ 失效，落到同行最近的项）
            if not cur.strip or row == cand then
                for rx, w in ipairs(row) do
                    local wx, wy = center(w)
                    local d = (wx - cx) ^ 2 + (wy - cy) ^ 2
                    if not best or d < best then best, x, y = d, rx, ry end
                end
            end
        end
    end
    if not x then
        local ib = kb.inputbox.dimen
        x, y = find(function(w)
            local d = w.target and w.dimen
            return d and d.x <= ib.x and d.y <= ib.y
                and d.x + d.w >= ib.x + ib.w and d.y + d.h >= ib.y + ib.h
        end)
    end
    if not x then x, y = 1, 1 end
    if cur and sameItem(cur, rows[y][x]) then
        kb.layout, kb._ime_focus = rows, rows[y][x]
        kb.selected.x, kb.selected.y = x, y
    else
        focusAt(kb, rows, x, y, cur)
    end
    return rows
end

--- 页码收口后把当前页词表交给候选条重建 cells（布局规则全在 strip.lua）。
--- 同时挂上翻页与选词回调；未装候选条时无操作。
---@param first boolean|nil 候选是新查出来的（焦点规则见 syncFocus）
local function refresh(first)
    local strip = Bar._strip
    if not strip then
        return
    end
    local pages = math.max(1, #Bar.lookup.pages)
    if Bar.lookup.page > pages then
        Bar.lookup.page = pages
    end
    strip:setCells(Bar.lookup.pages[Bar.lookup.page] or {}, {
        page = Bar.lookup.page,
        pages = pages,
        on_page = function(delta)
            Bar.lookup.page = Bar.lookup.page + delta
            refresh()
            redraw()
        end,
        on_word = function(word)
            commit(word)
            refresh()
            redraw()
        end,
    })
    syncFocus(Bar._keyboard, first)
end

--- 换输入法前丢掉未提交的拼写。光标还在输入码上就删掉这些字符；
--- 光标已经离开则只清状态，不改文本。
function Bar.abandon()
    local inputbox = Bar._keyboard and Bar._keyboard.inputbox
    if inputbox and Bar.lookup.code ~= "" and codeAtCursor(inputbox) then
        rawReplaceBeforeCursor(inputbox, #Bar.lookup.preedit, "")
    end
    clearCode()
    refresh()
end

--- 候选条挂进键盘：addKeys 建完整棵树后，把首行 HorizontalGroup 整条顶掉。
--- 布局树：kb[1]=BottomContainer → 键盘框 FrameContainer → CenterContainer
--- → VerticalGroup，其 [1] 即首行（行内键与 span 交错，奇数位是键）。
--- 结构对不上就不装（候选栏停用、输入全透传；首行退回等宽空键行）。
---@param kb table VirtualKeyboard 实例
---@return boolean 是否装上候选条
local function installStrip(kb)
    Bar._strip = nil
    if not (kb.KEYS and kb.KEYS[1] and kb.KEYS[1]._ime_bar) then
        return false
    end
    local vg = kb[1] and kb[1][1] and kb[1][1][1] and kb[1][1][1][1]
    local row = vg and vg[1]
    if not (row and row.getSize and row[1] and row[1].width) then
        return false
    end
    local budget = 0
    for j = 3, 17, 2 do -- 第 2..9 个键（7 候选槽 + 空档）
        budget = budget + row[j].width
    end
    local size = row:getSize()
    local strip = Strip:new{
        dimen = Geom:new{ w = size.w, h = size.h },
        gap = kb.key_padding or 2,
        face = row[1].face, -- 与被顶掉的键同款键盘字体（含 keyboard_key_font_size/bold 设置）
        bold = row[1].bold,
        nav_w = row[1].width,
        budget = budget,
        cells = {},
    }
    vg[1] = strip -- 顶掉的首行是 addKeys 刚建的（空标签，无 xtext），丢弃无泄漏
    kb.layout[1] = { strip } -- 方向键 / 中心键先经 syncFocus 按屏幕重拼 layout，这一行只是初值
    Bar._key_rows = { select(2, unpack(kb.layout)) }
    Bar._strip = strip
    return true
end

-- ── VirtualKeyboard 拦截 ─────────────────────────────

local orig_init, orig_addKeys, orig_addChar, orig_delChar, orig_onCloseWidget, orig_onFocusMove, orig_onPress, orig_onKeyPress

-- 连打只查最后一次；查询和候选行重绘都在 UIManager 调度里跑，不在按键路径。
local LOOKUP_WAIT = 0.15

--- 查库结果回来之前先只显示输入码本身，避免候选行空一拍。
local function showCodeOnly()
    if Bar.lookup.code == "" then
        Bar.lookup.pages = {}
    else
        Bar.lookup.pages = makePages({ table.concat(Bar.lookup.preedit) })
    end
    Bar.lookup.page = 1
end

--- 实际查词并刷新候选行（debounce 到期后执行）。
---@param keyboard table 发起查询的 VirtualKeyboard 实例
---@param code string 输入码（小写字母串）
local function startLookup(keyboard, code)
    if keyboard ~= Bar._keyboard or code == "" or code ~= Bar.lookup.code then
        return
    end
    local generation = Bar.lookup.generation
    local profile = Bar._profile
    Bar.lookup.job = Job.run(function()
        return Registry.lookup(profile, code)
    end, {
        name = "features.ime.lookup",
        kind = "instant",
        on_done = function(words)
            if generation ~= Bar.lookup.generation or profile ~= Bar._profile
                    or keyboard ~= Bar._keyboard or code ~= Bar.lookup.code then
                return
            end
            local script = require("utils.settings").get("features.ime").ime_script
            if type(words) ~= "table" or #words == 0 then
                words = { code }
            elseif script ~= "keep" then
                words = require("features.ime.script").convertWords(words, script)
            end
            Bar.lookup.pages = makePages(words)
            Bar.lookup.page = 1
            refresh(true)
            redraw()
        end,
    })
end

--- 连打去抖：只查最后一次输入码（debounce 句柄进程内共用，首次调用时建）。
---@param keyboard table 发起查询的 VirtualKeyboard 实例
---@param code string 输入码
local function requestLookup(keyboard, code)
    if Bar.lookup.job then
        Bar.lookup.job:cancel()
        Bar.lookup.job = nil
    end
    if not Bar.lookup.debounce then
        Bar.lookup.debounce = require("utils.timing").debounce(startLookup, LOOKUP_WAIT)
    end
    -- The debounce handle is shared, so keep the owner in its arguments. A
    -- callback from an old keyboard must never repaint the current one.
    Bar.lookup.debounce(keyboard, code)
end

--- 关掉该键盘实例所有按键的闪烁：原生闪烁会在字符回调前强制提交一次墨水刷新，
--- Kindle 上后续 UI 刷新会阻塞等 marker，整屏发卡。
---@param kb table VirtualKeyboard 实例
local function disableKeyFlash(kb)
    for _idx, row in ipairs(kb.layout or {}) do
        for _idx, key in ipairs(row) do
            key.flash_keyboard = false
        end
    end
end

--- VirtualKeyboard:addKeys 包装：键位重建后（init、换层、换布局都会走这里）
--- 重新挂候选条。安装失败时必须停用拦截，避免吞掉原生输入。
---@param ... any 透传给原方法
local function wrappedAddKeys(self, ...)
    orig_addKeys(self, ...)
    local ok = Guard.call("ime addKeys", function()
        if Bar._want then
            -- 只改这个键盘实例；插件关闭或词库不可用时仍服从 KOReader 设置。
            disableKeyFlash(self)
        end
        Bar._keyboard = self
        Bar._active = Bar._want and installStrip(self)
        refresh()
        return true
    end)
    if not ok then Bar._active = false end
end

--- VirtualKeyboard:init 包装：建键盘树之前定下这次要不要候选行并同步布局数据
--- （键盘高度按行数算，晚了就来不及）。
--- isAvailable：拼音在无月读 sqlite 时仍为真（KO 码表），其它布局必须自有词库。
--- number 输入框从符号层起步、不打字，候选行直接不装。
---@param ... any 透传给原方法
local function wrappedInit(self, ...)
    local ok = Guard.call("ime init", function()
        Bar._profile = Registry.current()
        Bar._want = Bar._enabled() and Registry.isAvailable(Bar._profile)
            and not (self.inputbox and self.inputbox.input_type == "number")
        applyKeyboardLabels(Bar._want and Bar._profile or nil)
        if Bar._want then
            insertBarRow(Bar._profile.id == "zhuyin" and 11 or 10)
        end
        clearCode()
        return true
    end)
    if not ok then Bar._want = false end
    orig_init(self, ...)
end

--- VirtualKeyboard:addChar 包装：候选栏激活时接管字母键。
--- 字母就地小写写进输入框并追加到输入码；空格提交首选（提交失败才透传）；
--- 其余键结束本次拼写后走原路。未激活时全透传。
--- 上游偶发非字符串键（如空键位）会被吞掉：透传给原生会 addChars(nil) 直接崩。
---@param key string 按键字符
local function wrappedAddChar(self, key)
    Bar._keyboard = self
    if type(key) ~= "string" then
        return
    end
    if not Bar._active then
        return orig_addChar(self, key)
    end
    if Bar.lookup.code ~= "" and not codeAtCursor(self.inputbox) then
        clearCode()
    end
    local char = Bar._profile.mapKey(key)
    if char then
        Bar.lookup.preedit[#Bar.lookup.preedit + 1] = char
        Bar.lookup.code = table.concat(Bar.lookup.preedit)
        rawAddChars(self.inputbox, char)
        showCodeOnly()
        refresh(true)
        requestLookup(self, Bar.lookup.code)
        return
    end
    if key == " " and Bar.lookup.code ~= "" then
        -- 空格上屏焦点所在的候选词，焦点不在词上就上屏首选
        local word = Bar._strip and Bar._strip:focusedWord()
            or Bar.lookup.pages[1] and Bar.lookup.pages[1][1]
        local committed = word and commit(word)
        refresh()
        redraw()
        if committed then
            return
        end
        return orig_addChar(self, key)
    end
    if Bar.lookup.code ~= "" then
        clearCode()
        refresh()
        redraw()
    end
    return orig_addChar(self, key)
end

--- VirtualKeyboard:delChar 包装：拼写中逐字母回退输入码并重查，
--- 光标已离开输入码则先结束拼写再走原路。
local function wrappedDelChar(self)
    Bar._keyboard = self
    if Bar._active and Bar.lookup.code ~= "" then
        if not codeAtCursor(self.inputbox) then
            clearCode()
            refresh()
            redraw()
            return orig_delChar(self)
        end
        table.remove(Bar.lookup.preedit)
        Bar.lookup.code = table.concat(Bar.lookup.preedit)
        rawDelChar(self.inputbox)
        showCodeOnly()
        refresh(true)
        requestLookup(self, Bar.lookup.code)
        return
    end
    return orig_delChar(self)
end

--- 键盘关闭时取消尚未触发或尚未完成的查询；保留当前 Strip 引用，
--- 因为 KOReader 隐藏后可能复用同一个键盘实例。
--- 键盘交出的五向焦点还给弹窗（_focus_idx = false 是 syncFocus 让出的）。
local function wrappedOnCloseWidget(self, ...)
    if self == Bar._keyboard then
        Guard.call("ime close", function()
            clearCode()
            refresh()
            if self._ime_focus then
                self._ime_focus:handleEvent(require("ui/event"):new("Unfocus"))
                self._ime_focus = nil
            end
            local host = self.inputbox and self.inputbox.parent
            if host and host._focus_idx == false then
                host._focus_idx, host._focus_dirty = nil, true
            end
        end)
    end
    return orig_onCloseWidget(self, ...)
end

--- 方向键：在 syncFocus 拼好的 layout 里走。上下换行、落到横向最近的项，左右在行内走，到头都环绕。
local function wrappedOnFocusMove(self, args)
    local rows = Bar._active and Guard.call("ime focus", syncFocus, self)
    if not rows then
        return orig_onFocusMove(self, args)
    end
    local dx, dy = args[1], args[2]
    local x, y = self.selected.x, self.selected.y
    local cur = rows[y][x]
    if dy ~= 0 then
        y = (y - 1 + dy) % #rows + 1
        x = nearestX(rows[y], cur)
    else
        x = (x - 1 + dx) % #rows[y] + 1
    end
    focusAt(self, rows, x, y, cur)
    return true
end

--- 中心键：先按屏幕重拼 layout（弹窗可能挪过、键盘刚弹出还没走过方向键），再由 FocusManager 点焦点项。
local function wrappedOnPress(self, ...)
    if Bar._active then Guard.call("ime focus", syncFocus, self) end
    return orig_onPress(self, ...)
end

--- 实体键盘（K3）打的字不经 VirtualKeyboard:addChar：键盘不接字母，按键落到弹窗里聚焦的
--- InputText:onKeyPress。候选栏要接的键（映射成输入码的字母、拼写中的空格 / 删除）转给键盘的
--- addChar / delChar，与屏幕键同一条路；键盘收起了先弹出来（候选行在键盘上）。其余键原样。
local function wrappedKeyPress(self, key)
    local kb = Bar._keyboard
    if Bar._active and kb and self == kb.inputbox and self.focused then
        local ch = #key.key == 1 and key.key:lower() or nil
        for _name, on in pairs(key.modifiers) do
            if on then ch = nil end
        end
        local composing = Bar.lookup.code ~= ""
        if ch and (Bar._profile.mapKey(ch) or ch == " " and composing) then
            if not kb.visible then self:onShowKeyboard() end
            -- 实体键打字时焦点停在屏幕键位上没有意义：交回字段，候选出来就落到首个候选词
            local cur = kb._ime_focus
            if cur and not (cur.target or cur.strip) then
                cur:handleEvent(require("ui/event"):new("Unfocus"))
                kb._ime_focus = nil
                Guard.call("ime focus", syncFocus, kb)
            end
            kb:addChar(ch)
            return true
        end
        if composing and (key["Del"] or key["Backspace"]) then
            kb:delChar()
            return true
        end
    end
    return orig_onKeyPress(self, key)
end

--- 拦截体出错就停用候选栏、退回原生输入，免得每个键都再抛一次。
---@param label string
---@param fn function
---@return function
local function keyHook(label, fn)
    return function(self, ...)
        local args, n = { ... }, select("#", ...)
        local ok = Guard.call(label, function()
            fn(self, unpack(args, 1, n))
            return true
        end)
        if not ok then Bar._active = false end
    end
end

--- 安装 VirtualKeyboard 钩子；重复安装不重复包装方法。
---@param opts { enabled: fun(): boolean }
function Bar.install(opts)
    Bar._enabled = opts.enabled
    if Bar._hooked then
        return
    end
    local VK = require("ui/widget/virtualkeyboard")
    orig_init = VK.init
    orig_addKeys = VK.addKeys
    orig_addChar = VK.addChar
    orig_delChar = VK.delChar
    orig_onCloseWidget = VK.onCloseWidget
    orig_onFocusMove = VK.onFocusMove
    orig_onPress = VK.onPress
    VK.init = wrappedInit
    VK.addKeys = wrappedAddKeys
    VK.addChar = keyHook("ime addChar", wrappedAddChar)
    VK.delChar = keyHook("ime delChar", wrappedDelChar)
    if orig_onCloseWidget then VK.onCloseWidget = wrappedOnCloseWidget end
    if orig_onFocusMove then VK.onFocusMove = wrappedOnFocusMove end
    if orig_onPress then VK.onPress = wrappedOnPress end
    local InputText = require("ui/widget/inputtext")
    orig_onKeyPress = InputText.onKeyPress
    InputText.onKeyPress = wrappedKeyPress
    Bar._hooked = true
end

return Bar
