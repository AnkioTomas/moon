--[[--
界面壁纸：把一张图铺在月读自己的各个界面之下。

全局设一张图、铺法、透明度，独立于锁屏配置；总开关之外每个界面可单独开关，并可单独换图 /
换铺法 / 换透明度（没覆盖的项跟随全局；墨水屏上某张图在首页清楚、在设置页看不清字时单独调）：
  home / library / subscribe / store / insight  桌面各页签
  settings  设置叠层
  dialog    其余弹窗、详情等主题窗口（画在遮罩之下）

阅读页（reader，默认关）：crengine 把正文整屏铺满不透明，垫在下面看不见，所以改用它自带的
平铺背景图接口：按屏幕尺寸渲染成 PNG 交给 `document:setBackgroundImage`，正文直接画在图上。
夜间按屏幕状态压暗后写 PNG；不保持图片原色时预先补偿整屏反色，
避免白天壁纸盖住已经变成浅色的正文。
只有 crengine 文档（EPUB / TXT / HTML 等）有这个接口，PDF / 漫画不生效；打开书时设置，开着书改设置会立即重铺。
两件与刷新相关的事：
1. `setBackgroundImage` 把整屏背景计入 drawn-images；KOReader 用 coverage≥7.5% 判「图片页」
   （dither / 可选每页全刷）。阅读壁纸不是正文图，装上后要从统计里扣掉这一屏。
2. PW5/PW6 等 MTK（以及 Zelda REAGL）上 `waveform_partial` 默认就是 REAGL/GLR16，驱动会把
   这类波形强制成 UPDATE_MODE_FULL——诊断里 flashing=false 仍是整屏 FULL。照片壁纸一开，
   每次翻页的 REAGL FULL 看起来就像「关了全刷还是每页闪」。装阅读壁纸时把 partial 临时
   降到 GL16（保持 PARTIAL），关书再还原。

位图按「路径 + 尺寸 + 铺法 + 透明度」留最近两张。只留一张时，两个作用面来回切会把刚解好的
扔掉再解一整屏，切页就卡一下。改设置经 invalidate 丢掉。
解码按目标尺寸缩（并预检原图像素内存）；超大主题 PNG 不够内存时失败占位，不硬解到被系统杀掉。
白天跟画布走，彩屏保留颜色。夜间彩屏压成灰度：整屏 RGB32 再叠反色太贵，
阅读页另按文档的图片反色设置补偿。
背景不透明的图在夜间再压暗（大约留两成亮度），白底不再铺满屏幕；带透明通道的图保持原亮度。
贴图只把缓存的 inverse 标成和画布一样，像素不再翻成底片，之后走 C。
这张图已经在缓存里时，不再铺页面底色：紧接着就被整屏盖住，夜间那一屏是白画。

界面上「铺满整片的底色」不止一层：页根一层、Sections 正文框又一层（所以只摘
页根的话只有上面一条透得出来）。hollow 整棵树走一遍，把这些层一起摘掉；卡片、
对话框因为 style 是共享令牌（带圆角 / 阴影）不会被摘。

@module koplugin.book.features.wallpaper
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Night = require("utils.night")
local lfs = require("libs/libkoreader-lfs")
local Image = require("utils.image")
local MoonSettings = require("utils.settings")
local Paths = require("utils.paths")
local logger = require("utils.log")
local Screen = Device.screen

local M = {}

--- 作用面：桌面各页签（id 同页签 id）、设置叠层、其余弹窗、阅读页。
M.SCOPES = require("features.wallpaper.setting").SCOPES
--- 旧版只有 desktop（各页签）与 dialog（设置叠层和其余弹窗）两个开关：新键没存过就沿用旧键。
local LEGACY = {
    home = "desktop", library = "desktop", subscribe = "desktop", store = "desktop", insight = "desktop",
    settings = "dialog",
}

---@return table
local function conf()
    return MoonSettings.get("features.wallpaper")
end

local function save()
    MoonSettings.save("features.wallpaper", conf())
    M.invalidate()
    -- 开着书改阅读背景（阅读里的设置页）立即生效，不用等下次开书
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    if ui and ui.book and ui.document and not ui.tearing_down then M.onReaderReady(ui.book) end
end

-- ── 全局：图 / 铺法 / 透明度 ──────────────

math.randomseed(os.time())
local picks = {} -- 文件夹 → { picked = 本轮抽中的图, previous = 上一轮的图（重抽时避开） }

--- 文件夹壁纸：从里面随机抽一张，每次启动 / 唤醒换一张（同一轮固定，不然每次重绘都变）。
---@param dir string
---@return string|nil
local function folderPick(dir)
    local state = picks[dir] or {}
    picks[dir] = state
    if state.picked then return state.picked end
    local files = {}
    for name in lfs.dir(dir) do
        if Image.suffix(name) then files[#files + 1] = dir .. "/" .. name end
    end
    if #files == 0 then return nil end
    table.sort(files)
    state.picked = files[math.random(#files)]
    if #files > 1 and state.picked == state.previous then state.picked = files[state.picked == files[1] and 2 or 1] end
    return state.picked
end

--- 配置里的图可以是文件，也可以是文件夹（从中随机抽）。
---@param candidate string
---@return string|nil
local function resolve(candidate)
    if lfs.attributes(candidate, "mode") == "directory" then return folderPick(candidate) end
    return candidate
end

--- 全局壁纸（文件或文件夹）；没选过且旧版图源是「自定义」时用 .moon/screensaver/wallpaper.png。
---@return string|nil
function M.image()
    local c = conf()
    if c.wallpaper_custom_image then return c.wallpaper_custom_image end
    if c.wallpaper_source == "custom" then return Paths.screensaverDir() .. "/wallpaper.png" end
end

--- 唤醒时每个文件夹重抽一张（没配文件夹就什么都不做）。
function M.onResume()
    for _dir, state in pairs(picks) do state.previous, state.picked = state.picked, nil end
    if next(picks) then M.invalidate() end
end

---@param path string 图片文件或文件夹
function M.setImage(path)
    conf().wallpaper_custom_image = path
    save()
end

--- 某个界面的覆盖值（图 / 铺法 / 透明度），nil = 跟随全局。
---@param scope string
---@param field "image"|"contain"|"opacity"
---@overload fun(scope: string, field: "image"): string|nil
---@overload fun(scope: string, field: "contain"): boolean|nil
---@overload fun(scope: string, field: "opacity"): integer|nil
---@return string|boolean|integer|nil
function M.override(scope, field)
    return conf()["wallpaper_" .. field .. "_" .. scope]
end

---@param scope string
---@param field "image"|"contain"|"opacity"
---@param value string|boolean|integer|nil nil = 清除覆盖
function M.setOverride(scope, field, value)
    conf()["wallpaper_" .. field .. "_" .. scope] = value
    save()
end

--- 铺法：整图缩进（两侧留底色）为 true，缺省铺满裁切。scope 有覆盖用覆盖。
---@param scope string|nil
---@return boolean
function M.contain(scope)
    local own = scope and M.override(scope, "contain")
    if own ~= nil then return own end
    return conf().wallpaper_contain == true
end

---@param on boolean
function M.setContain(on)
    conf().wallpaper_contain = on == true
    save()
end

--- 壁纸不透明度（百分比，10~100，缺省 30）。scope 有覆盖用覆盖。
--- 覆盖值不是数就当没设：布尔写进透明度会在解码里拿去和数字比，整屏解码每帧重来。
---@param scope string|nil
---@return integer
function M.opacity(scope)
    local own = scope and M.override(scope, "opacity")
    if type(own) == "number" then return own end
    return conf().wallpaper_opacity
end

---@param percent integer
function M.setOpacity(percent)
    conf().wallpaper_opacity = percent
    save()
end

-- ── 总开关与顶栏 / 底栏 ──────────────────

--- 总开关。关上就整个不画，各界面的开关原样留着（再开就回来）。
---@return boolean
function M.isOn()
    return conf().wallpaper_enabled ~= false
end

---@param on boolean
function M.setOn(on)
    conf().wallpaper_enabled = on == true
    save()
end

--- 顶栏 / 底栏要不要跟着透出壁纸；关的那条补回页面底色。
---@return {top: boolean, bottom: boolean}
function M.bars()
    local c = conf()
    return { top = c.wallpaper_topbar ~= false, bottom = c.wallpaper_tabbar ~= false }
end

--- 底栏文字不变灰：壁纸透出底栏时，未选中格的图标文字跟正文同色。
---@return boolean
function M.plainTabbar()
    return conf().wallpaper_tabbar_plain == true
end

---@return boolean
function M.translucentTabbar()
    return conf().wallpaper_tabbar_translucent == true
end

---@param on boolean
function M.setTranslucentTabbar(on)
    conf().wallpaper_tabbar_translucent = on == true
    save()
end

---@param on boolean
function M.setPlainTabbar(on)
    conf().wallpaper_tabbar_plain = on == true
    save()
end

---@param which string top / bottom
---@param on boolean
function M.setBar(which, on)
    conf()[which == "bottom" and "wallpaper_tabbar" or "wallpaper_topbar"] = on == true
    save()
end

-- ── 各界面开关 ──────────────────────────

--- 某个界面是否铺壁纸：总开关开、该界面开关开、且有图。
---@param scope string|nil 页签 id / settings / dialog / reader；不认识的页签（扩展页签）算旧版的 desktop
---@return boolean
function M.enabled(scope)
    if not scope or not M.isOn() then return false end
    return M.scopeOn(scope) and (M.override(scope, "image") or M.image()) ~= nil
end

--- 该界面自己的开关（不看总开关与有没有图）。
---@param scope string
---@return boolean
function M.scopeOn(scope)
    local c = conf()
    local value = c["wallpaper_" .. scope]
    -- 阅读页是新增的，没开过就不开：沿用旧开关会让升级用户的书页突然铺上壁纸。
    if value == nil and scope ~= "reader" then value = c["wallpaper_" .. (LEGACY[scope] or "desktop")] end
    return value == true
end

--- 任一界面开着（总开关关了就不算）。
---@return boolean
function M.anyEnabled()
    for _idx, scope in ipairs(M.SCOPES) do
        if M.enabled(scope) then return true end
    end
    return false
end

---@param scope string
---@param on boolean
function M.setScope(scope, on)
    conf()["wallpaper_" .. scope] = on == true
    save()
end

-- ── 解析与缓存 ──────────────────────────

local revision = 0
---@type { revision: number, [string]: string|false }
local resolved = { revision = -1 }
--- 最近用到的铺好的位图，末尾是刚用过的。两张够盖住「桌面 ↔ 设置」来回切。
---@type { key: string, bb: table }[]
local cached = {}
local CACHE_SLOTS = 2
-- 硬件夜间把像素反成底片之后记在这里。缓存释放时清掉，避免 cdata 键把缓冲钉住。
local negated = {}
-- paintTo 只 blit 已就绪缓存；整屏 decode 放下一拍，避免弹窗首帧卡死 Kindle。
local pending = {}

local function dropCached()
    for _idx, slot in ipairs(cached) do
        if slot.bb then
            negated[slot.bb] = nil
            if slot.bb.free then slot.bb:free() end
        end
    end
    cached = {}
end

--- 命中则把这张挪到末尾（当最近使用）。
---@param key string
---@return table|nil
local function takeCached(key)
    for i = 1, #cached do
        if cached[i].key == key then
            local slot = table.remove(cached, i)
            cached[#cached + 1] = slot
            return slot
        end
    end
end

---@param key string
---@param bb table
local function storeCached(key, bb)
    cached[#cached + 1] = { key = key, bb = bb }
    while #cached > CACHE_SLOTS do
        local old = table.remove(cached, 1)
        if old.bb then
            negated[old.bb] = nil
            if old.bb.free then old.bb:free() end
        end
    end
end

--- 丢掉已解析的路径与位图；改了任何设置之后调用。
function M.invalidate()
    revision = revision + 1
    pending = {}
    dropCached()
end

--- 该界面实际用的壁纸文件（专用图优先，专用图读不了回全局图）；scope 缺省取全局图。图不可读返回 nil。
--- 结果按 revision 记忆：绘制是热路径，不能每次都开文件读头。
---@param scope string|nil
---@return string|nil
function M.path(scope)
    if resolved.revision ~= revision then resolved = { revision = revision } end
    local id = scope or ""
    if resolved[id] == nil then
        local path
        for _idx, candidate in ipairs({ scope and M.override(scope, "image") or false, M.image() or false }) do
            local file = candidate and resolve(candidate)
            if file and Image.ok(file) then path = file break end
        end
        resolved[id] = path or false
    end
    return (resolved[id] or nil) --[[@as string|nil]]
end

--- 墨水屏跟画布走。彩屏保留 RGB32。
--- BB4 不能改类型，否则 C 贴图直接退出。
---@param bpp integer|nil
---@param dim boolean|nil
---@return integer
local function bufferType(bpp, dim)
    if bpp == Blitbuffer.TYPE_BB4 or bpp == Blitbuffer.TYPE_BB8 then return bpp end
    return bpp or Blitbuffer.TYPE_BBRGB32
end

--- 同步解一张铺好的位图；失败返回 nil。只给异步队列和阅读页预热用，禁止进 paintTo。
--- dim：夜间时垫黑底并压暗，透明处保持黑底。阅读页也走这里。
---@param path string
---@param w number
---@param h number
---@param bpp integer|nil
---@param contain boolean
---@param opacity number
---@param dim boolean|nil
---@return table|nil
local function decodeSurface(path, w, h, bpp, contain, opacity, dim, keepColors)
    ---@type BlitBuffer|nil
    local bb
    local ok, err = pcall(function()
        -- MuPDF 解 PNG 仍会先分配全图像素；按原图尺寸预检，不够就失败，别把进程撑到被杀。
        local nw, nh = Image.dimensions(path)
        if nw and nh and nw > 0 and nh > 0 then
            local afford, mem_err = require("utils.mem").canAfford(nw * nh * 4)
            if not afford then error(mem_err or "memory insufficient", 0) end
        end
        -- 尽量按铺满/装入后的目标尺寸解码，缩短缩放后的常驻位图；PNG 峰值仍可能到原图像素。
        local dw, dh = w, h
        if nw and nh and nw > 0 and nh > 0 then
            local scale = (contain and math.min or math.max)(w / nw, h / nh)
            dw = math.max(1, math.ceil(nw * scale))
            dh = math.max(1, math.ceil(nh * scale))
            -- 极端宽高比的 cover 会解出远超一屏的图；限制在约 3 屏像素内。
            local cap = w * h * 3
            if dw * dh > cap then
                local shrink = math.sqrt(cap / (dw * dh))
                dw = math.max(1, math.floor(dw * shrink))
                dh = math.max(1, math.floor(dh * shrink))
            end
        end
        local source = require("ui/renderimage"):renderImageFile(path, false, dw, dh)
        if not source then error("cannot decode wallpaper: " .. tostring(path)) end
        local iw, ih = source:getWidth(), source:getHeight()
        if not iw or not ih or iw <= 0 or ih <= 0 then
            error("cannot decode wallpaper: " .. tostring(path))
        end
        local image = require("ui/widget/imagewidget"):new{
            image = source,
            image_disposable = true,
            width = w,
            height = h,
            scale_factor = (contain and math.min or math.max)(w / iw, h / ih),
            alpha = true,
            -- 离屏合成不跟随屏幕反色；夜间亮度在下面统一处理。
            original_in_nightmode = false,
        }
        bb = Blitbuffer.new(w, h, bufferType(bpp, dim)) --[[@as BlitBuffer]]
        bb:fill(dim and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
        image:paintTo(bb, 0, 0)
        image:free()
        if not dim and opacity < 100 then bb:lightenRect(0, 0, w, h, 1 - opacity / 100) end
        -- 夜间透明度同样生效：压向黑色，满不透明保留一半亮度；开方式曲线，低透明度不至于全黑
        -- 阅读页的图垫在夜间正文下面，压得更暗，浅色字才读得清。
        if dim then
            local keep = (keepColors and 0.25 or 0.5) * (math.min(opacity, 100) / 100) ^ 0.35
            bb:darkenRect(0, 0, w, h, 1 - keep)
        end
    end)
    if not ok then
        if bb and bb.free then bb:free() end
        logger.warn("book wallpaper decode failed", path, err)
        return nil
    end
    return bb
end

--- 按目标尺寸取已就绪的位图；miss 时排队下一拍解码并返回 nil（本帧保留底色）。
---@param w number
---@param h number
---@param bpp integer|nil 目标画布类型；彩色压成 BB8
---@param scope string 界面（专用图按它取）
---@return table|nil
local function surface(w, h, bpp, scope)
    local path = M.path(scope)
    if not path then return nil end
    local contain = M.contain(scope)
    local opacity = M.opacity(scope)
    local dim = Night.on()
    local key = table.concat({
        path, w, h, contain and "contain" or "cover", bufferType(bpp, dim), opacity,
        dim and "night" or "day",
    }, "|")
    local hit = takeCached(key)
    if hit then return hit.bb end
    if pending[key] then return nil end
    pending[key] = true
    local queued_rev = revision
    local UIManager = require("ui/uimanager")
    UIManager:nextTick(require("ui.guard").wrap("wallpaper.decode", function()
        pending[key] = nil
        if queued_rev ~= revision then return end
        if (Night.on()) ~= dim then return end
        if takeCached(key) then return end
        local bb = decodeSurface(path, w, h, bpp, contain, opacity, dim)
        if not bb then return end
        storeCached(key, bb)
        -- 只脏顶层窗口：全屏 setDirty("all") 在墨水屏上比局刷贵。
        local stack = UIManager._window_stack
        local top = stack and stack[#stack]
        UIManager:setDirty(top and top.widget or "all", "ui")
    end))
    return nil
end

--- 缓存里是该看到的亮度。软件夜间画布 inverse=1，拷贝即可。
--- 硬件夜间画布 inverse 仍是 0，面板会再反一次，先把像素反过去，只做这一次。
---@param dest BlitBuffer
---@param src BlitBuffer
local function alignInverse(dest, src)
    if not (dest.getInverse and src.setInverse and src.invertRect) then return end
    local hw = Screen.night_mode and dest:getInverse() == 0
    if hw ~= (negated[src] == true) then
        src:invertRect(0, 0, src:getWidth(), src:getHeight())
        negated[src] = hw or nil
    end
    local inv = dest:getInverse()
    if inv ~= src:getInverse() then src:setInverse(inv) end
end

---@param dest BlitBuffer
---@param src BlitBuffer
---@param x number
---@param y number
---@param sx number
---@param sy number
---@param w number
---@param h number
local function blitWallpaper(dest, src, x, y, sx, sy, w, h)
    alignInverse(dest, src)
    dest:blitFrom(src, x, y, sx, sy, w, h)
end

--- 壁纸已经解好：页面底色会被整屏盖住。夜间这层底色走软件反色，切页签时整屏白画。
---@param scope string
---@return boolean
function M.skipPageBg(scope)
    if not M.enabled(scope) then return false end
    local w, h = Screen:getWidth(), Screen:getHeight()
    local screen_bb = Screen.bb
    local path = M.path(scope)
    if not path then return false end
    local key = table.concat({
        path, w, h, M.contain(scope) and "contain" or "cover",
        bufferType(screen_bb and screen_bb.getType and screen_bb:getType() or nil, Night.on()),
        M.opacity(scope),
        Night.on() and "night" or "day",
    }, "|")
    for i = 1, #cached do
        if cached[i].key == key then return true end
    end
    return false
end

--- 把壁纸铺进目标画布。没开、没图、解图失败都不画，返回 false 让调用方保留底色。
---@param bb BlitBuffer
---@param x number
---@param y number
---@param w number
---@param h number
---@param scope string desktop / dialog
---@return boolean
function M.paintTo(bb, x, y, w, h, scope)
    if not M.enabled(scope) then return false end
    w, h = math.floor(w), math.floor(h)
    if w <= 0 or h <= 0 then return false end
    local img = surface(w, h, bb.getType and bb:getType() or nil, scope)
    if not img then return false end
    blitWallpaper(bb, img, x, y, 0, 0, w, h)
    return true
end

--- 把这层方块的底色摘掉（只摘「只有 bg」的那层），记在 out 里好还原。
--- 底色本身就是内容的方块（热力图格子）设 keep_bg = true 跳过。
---@param widget table
---@param out table[]
---@param depth number
local function hollowTree(widget, out, depth)
    if type(widget) ~= "table" or depth > 24 then return end
    if widget.box_w ~= nil then
        local style = widget.style
        if type(style) == "table" and style.bg ~= nil and not widget._hollow_style and not widget.keep_bg then
            local only_bg = true
            for key in pairs(style) do
                if key ~= "bg" then only_bg = false break end
            end
            if only_bg then
                widget._hollow_style, widget.style = style, {}
                out[#out + 1] = widget
            end
        end
    end
    for i = 1, #widget do hollowTree(widget[i], out, depth + 1) end
end

--- 页自己铺的整片底色不止一层：页根一层，Sections 正文框又一层——只摘页根的话
--- 只有上面一条透得出来。整棵树走一遍一起摘掉，壁纸从下面透上来。
--- 卡片、对话框的 style 是共享令牌（带圆角 / 阴影），键不止 bg，一律跳过。
---@param widget table|nil 页根或面板
---@param scope string
---@return boolean
function M.hollow(widget, scope)
    if type(widget) ~= "table" then return false end
    if not M.enabled(scope) then
        M.restore(widget)
        return false
    end
    -- 弹窗每帧都调这里，不能每帧走一遍整棵树：配置没变（revision 未变）且子件数
    -- 没变就复用上次结果。换页 / 改设置会得到新的控件或新的 revision，自然会重走。
    if widget._hollow_rev == revision and widget._hollow_n == #widget then
        return widget._hollowed ~= nil and #widget._hollowed > 0
    end
    if not widget._hollowed then widget._hollowed = {} end
    hollowTree(widget, widget._hollowed, 0)
    widget._hollow_rev, widget._hollow_n = revision, #widget
    return #widget._hollowed > 0
end

--- 顶栏 / 底栏用：开关打开才透空，关上就把底色还回去。
---@param widget table|nil
---@param scope string
---@param on boolean
---@return boolean
function M.hollowBars(widget, scope, on)
    if not on then
        M.restore(widget)
        return false
    end
    return M.hollow(widget, scope)
end

--- 把 hollow 摘掉的底色全部还回去。
---@param widget table|nil
function M.restore(widget)
    if type(widget) ~= "table" or not widget._hollowed then return end
    for _idx, box in ipairs(widget._hollowed) do
        if box._hollow_style then
            box.style, box._hollow_style = box._hollow_style, nil
        end
    end
    widget._hollowed, widget._hollow_rev, widget._hollow_n = nil, nil, nil
end

--- 顶栏 / 底栏关掉的那条补回页面底色。壁纸已经铺满整屏，这里再盖一层。
---@param bb BlitBuffer
---@param x number
---@param y number
---@param w number
---@param h number
function M.paintBars(bb, x, y, w, h)
    if not M.isOn() then return end
    local bars = M.bars()
    if bars.top and bars.bottom then return end
    local color = Blitbuffer.Color8(require("ui.themes").current().color.page)
    if not bars.top then
        bb:paintRect(x, y, w, require("desktop.topbar").height(), color)
    end
    if not bars.bottom then
        local height = require("ui.themes.widgets.tabbar").height()
        bb:paintRect(x, y + h - height, w, height, color)
    end
end

--- 弹窗用：按整屏尺寸出图，只贴窗口盖住的那一块。窗口比屏小（锚定小窗）时
--- 不会出现「同一张图缩到窗口大小」的接缝，和桌面壁纸连成一片。
---@param bb BlitBuffer
---@param x number
---@param y number
---@param w number
---@param h number
---@param scope string
---@return boolean
function M.paintWindow(bb, x, y, w, h, scope)
    if not M.enabled(scope) then return false end
    w, h = math.floor(w), math.floor(h)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local sx, sy = math.max(0, math.floor(x)), math.max(0, math.floor(y))
    w, h = math.min(w, sw - sx), math.min(h, sh - sy)
    if w <= 0 or h <= 0 then return false end
    -- 按窗口自己的尺寸取图：边框图贴合弹窗，而不是整屏图裁出一块。
    local img = surface(w, h, bb.getType and bb:getType() or nil, scope)
    if not img then return false end
    blitWallpaper(bb, img, sx, sy, 0, 0, w, h)
    return true
end

--- 包一层控件：先铺壁纸，再画子件（桌面外壳用）。
---@param scope string
---@param w number
---@param h number
---@param child table
---@return table
function M.wrap(scope, w, h, child)
    return require("features.wallpaper.widget"):new{
        scope = scope, width = w, height = h, [1] = child,
    }
end

local reader_key
--- 阅读壁纸启用期间替换掉的 Screen.waveform_partial；nil = 未替换。
local saved_partial

--- REAGL/GLR16 之外的灰阶 partial。MTK/Zelda 上是 GL16(=3)，老 Carta REAGL 上是 GL16(=5)。
--- 读到的常量若仍等于当前 reagl（头文件未装 / 装错族），丢掉走回退表。
---@return number|nil
---@param screen table|nil
local function nonReaglPartial(screen)
    screen = screen or require("device").screen
    local reagl = screen.waveform_reagl
    if not reagl then return nil end
    local function accept(mode)
        mode = tonumber(mode)
        if mode and mode ~= reagl then return mode end
    end
    local ffi = require("ffi")
    local C = ffi.C
    local device = require("device")
    if device.isMTK and device:isMTK() then
        local ok, mode = pcall(function() return C.MTK_WAVEFORM_MODE_GL16 end)
        if ok then
            local got = accept(mode)
            if got then return got end
        end
    end
    if device.isZelda and device:isZelda() then
        local ok, mode = pcall(function() return C.WAVEFORM_MODE_ZELDA_GL16 end)
        if ok then
            local got = accept(mode)
            if got then return got end
        end
    end
    do
        local ok, mode = pcall(function() return C.WAVEFORM_MODE_GL16 end)
        if ok then
            local got = accept(mode)
            if got then return got end
        end
    end
    -- 头文件不可用或族不对：按已知 REAGL 编号回退
    if reagl == 4 then return 3 end
    if reagl == 8 or reagl == 9 or reagl == 6 then return 5 end
    return nil
end

--- 阅读壁纸装上时：若本机 partial 就是 REAGL，临时换成 GL16，避免每页被驱成 FULL。
function M.demoteReaderReagl()
    local screen = require("device").screen
    if saved_partial ~= nil then return end
    local reagl = screen.waveform_reagl
    if not (reagl and screen.waveform_partial == reagl) then return end
    local gl16 = nonReaglPartial(screen)
    if not gl16 or gl16 == screen.waveform_partial then return end
    saved_partial = screen.waveform_partial
    screen.waveform_partial = gl16
end

--- 关书 / 退出：还原被阅读壁纸改过的 partial 波形。
function M.restoreReaderPartial()
    if saved_partial == nil then return end
    require("device").screen.waveform_partial = saved_partial
    saved_partial = nil
end

--- cre `setBackgroundImage(tiled)` 每页往 drawn-images 加一整屏；阅读壁纸不是正文图，
--- 装上后扣掉这一屏，否则 KOReader 会按「图片页」dither / 默认每页全刷。
---@param document table
function M.ignoreReaderBackgroundStats(document)
    if document._moon_wallpaper_bg_stats then return end
    local orig = document.getDrawnImagesStatistics
    if not orig then return end
    document._moon_wallpaper_bg_stats = true
    function document:getDrawnImagesStatistics()
        local count, coverage = orig(self)
        if (count or 0) < 1 then return count, coverage end
        coverage = (coverage or 0) - 1
        if coverage < 0 then coverage = 0 end
        return count - 1, coverage
    end
end

--- 阅读页壁纸：首帧后再解码写 PNG，交给 crengine 平铺（不挡开书）。
--- 同一张图 / 尺寸 / 铺法 / 透明度 / 昼夜与图片反色设置相同时复用。
--- 这本书已经挂上同一张就不再 setBackgroundImage：那会清掉 crengine 的缩放缓存，下一页重画整屏。
---@param plugin BookPlugin
function M.onReaderReady(plugin)
    local ui = plugin.ui
    local document = ui.document
    if not (document and document.setBackgroundImage and M.enabled("reader")) then
        M.restoreReaderPartial()
        -- 开着书把它关掉 / 清掉图：已挂上的背景要摘掉，不然要等下次开书才消失
        if document and document._moon_wallpaper_key then
            document._moon_wallpaper_key = nil
            document:setBackgroundImage(nil)
            require("ui/uimanager"):setDirty(ui.dialog, "partial")
        end
        return
    end
    local w, h = Screen:getWidth(), Screen:getHeight()
    local path = M.path("reader")
    if not path then
        logger.warn("book wallpaper reader: no usable image", M.override("reader", "image"), M.image())
        M.restoreReaderPartial()
        return
    end
    local contain, opacity = M.contain("reader"), M.opacity("reader")
    local dim = Screen.night_mode == true
    local invert = dim and document._nightmode_images == false
    local key = table.concat({
        path, w, h, contain and "contain" or "cover", opacity,
        dim and "night" or "day", tostring(invert),
    }, "|")
    Paths.ensureCacheRoot()
    local file = Paths.cacheDir() .. "/wallpaper_reader.png"
    if reader_key == key and lfs.attributes(file, "mode") then
        if document._moon_wallpaper_key ~= key then
            document:setBackgroundImage(file)
            document._moon_wallpaper_key = key
            M.ignoreReaderBackgroundStats(document)
            M.demoteReaderReagl()
        end
        return
    end
    local queued_rev = revision
    require("ui/uimanager"):nextTick(require("ui.guard").wrap("wallpaper.reader", function()
        if queued_rev ~= revision then return end
        if ui.document ~= document then return end
        if (Screen.night_mode == true) ~= dim then return end
        local screen_bb = Screen.bb
        local bpp = screen_bb and screen_bb.getType and screen_bb:getType() or nil
        local img = decodeSurface(path, w, h, bpp, contain, opacity, dim, true)
        if not img then return end
        -- 不保留图片原色时，引擎不会替背景抵消整屏反色，写盘前先补偿一次。
        if invert then img:invertRect(0, 0, w, h) end
        img:writePNG(file)
        img:free()
        reader_key = key
        document._moon_wallpaper_key = key
        document:setBackgroundImage(file)
        logger.info("book wallpaper reader applied", path, w, h)
        M.ignoreReaderBackgroundStats(document)
        M.demoteReaderReagl()
        require("ui/uimanager"):setDirty(ui.dialog, "partial")
    end))
end

--- 开着书切昼夜时重铺阅读壁纸。菜单和快捷面板发 ToggleNightMode，
--- 自动夜间发 SetNightMode。事件到达时屏幕标志可能还没翻，下一拍再铺。
---@param plugin BookPlugin
local function refreshReaderWallpaper(plugin)
    if not (plugin.ui and plugin.ui.document) then return end
    require("ui/uimanager"):nextTick(function()
        if plugin.ui and plugin.ui.document then M.onReaderReady(plugin) end
    end)
end

M.events = {
    CloseDocument = function(_plugin)
        M.restoreReaderPartial()
    end,
    SetNightMode = refreshReaderWallpaper,
    ToggleNightMode = refreshReaderWallpaper,
}

function M.onExit(_plugin)
    M.restoreReaderPartial()
end

local Ext = require("utils.extension")

Ext.add("desktop.backdrop", {
    content = function(widget, tab) M.hollow(widget, tab) end,
    tabbar = function(bar, tab) M.hollowBars(bar, tab, M.bars().bottom) end,
    plain_tabbar = function(tab) return M.plainTabbar() and M.bars().bottom and M.enabled(tab) end,
    translucent_tabbar = function(tab) return M.translucentTabbar() and M.bars().bottom and M.enabled(tab) end,
    wrap = function(w, h, child, tab) return M.wrap(tab, w, h, child) end,
    skip_page_bg = function(tab) return M.skipPageBg(tab) end,
})

Ext.add("modal.backdrop", function(modal, bb, x, y)
    -- 非全屏弹窗的 dimen 是整屏（含遮罩点按区）。若按这块整屏贴壁纸，会盖掉下层页面：
    -- 壁纸位图从白底按透明度淡化而来，再叠网点，看起来就像只有遮罩没有原内容。
    if modal.mask or not modal.covers_fullscreen then
        M.restore(modal[1])
        return
    end
    local scope = modal.name == "book_settings_overlay" and "settings" or "dialog"
    local painted = M.paintWindow(bb, x, y, modal.dimen.w, modal.dimen.h, scope)
    if painted then M.hollow(modal[1], scope) else M.restore(modal[1]) end
end)

return M
