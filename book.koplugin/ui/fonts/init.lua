--[[--
月读插件字体：id → 文件 → CRE 字体名的解析，以及 UI 字体设置。

  set(id, name)       写 ui.ui_font / ui_font_name；非空 id 须 FreeType 能打开，否则拒绝
  applyCurrent()      唯一改 Font.fontmap 的入口；坏字体/污染的 settings.fontmap 回退 SAFE_UI
  canOpen(path)       FreeType 实开探测（选字体与 apply 共用）
  faceForId / faceNameForId  解析字体名（前者顺带注册进 CRE）；pathForId 只给文件路径

字源：
  id == ""                         恢复首次备份的 fontmap（配置空值；选择器不提供此项）
  .moon/fonts/<id>.ttf             微信读书已下载（旧版 <id>.woff 解析时就地转换）
  $DATA/fonts/<basename>           KOReader 设置目录字库
  FontList 其余路径                 系统字库（basename == id）

列表与下载在 `ui.fonts.catalog`，应用到阅读文档在 `ui.fonts.reader`。
远程管理的字体页（上传 / 列表 / 删除）在 `ui.fonts.remote`，本模块加载时登记 `web.routes`。

@module koplugin.book.ui.fonts
--]]

local DataStorage = require("datastorage")
local Font = require("ui/font")
local FontList = require("fontlist")
local lfs = require("libs/libkoreader-lfs")
local logger = require("utils.log")
local util = require("util")
local Paths = require("utils.paths")
local MoonSettings = require("utils.settings")
local Text = require("utils.text")
local Woff = require("ui.fonts.woff")
local Sfnt = require("ui.fonts.sfnt")
local _ = require("gettext")

local Fonts = {}

--- 字体存储迁移版本号（1 = 将旧 .moon/fonts 迁入 $DATA/fonts 用户字体目录并同步配置）。
Fonts.MIGRATION_VER = 1

local UI_FACES = {
    "cfont", "tfont", "smalltfont", "x_smalltfont",
    "ffont", "smallffont", "largeffont",
    "rifont", "pgfont", "hfont",
    "infofont", "smallinfofont", "smallinfofontbold",
    "x_smallinfofont", "xx_smallinfofont",
}

-- KOReader frontend/ui/font.lua 默认值；settings.reader.lua 里的 fontmap 若已是坏字体，
-- 进程里 Font.fontmap 在插件 init 前就被污染，不能当「恢复默认」的备份源。
local SAFE_UI = {
    cfont = "NotoSans-Regular.ttf",
    tfont = "NotoSans-Bold.ttf",
    smalltfont = "NotoSans-Bold.ttf",
    x_smalltfont = "NotoSans-Bold.ttf",
    ffont = "NotoSans-Regular.ttf",
    smallffont = "NotoSans-Regular.ttf",
    largeffont = "NotoSans-Regular.ttf",
    rifont = "NotoSans-Regular.ttf",
    pgfont = "NotoSans-Regular.ttf",
    hfont = "NotoSans-Regular.ttf",
    infofont = "NotoSans-Regular.ttf",
    smallinfofont = "NotoSans-Regular.ttf",
    smallinfofontbold = "NotoSans-Bold.ttf",
    x_smallinfofont = "NotoSans-Regular.ttf",
    xx_smallinfofont = "NotoSans-Regular.ttf",
}

local _defaults = nil
local _bold_patched = false
local _registered_fonts = {}
-- 只缓存已解析的字体路径；命中后检查目标文件，避免每次开书遍历整个字库。
local _resolved_paths = {}

--- 微信读书字体在 .moon/fonts 下的落盘路径（sfnt）。
--- id 去空白后非 [%w._-] 一律换成下划线，才能安全拼进文件名。
---@param id string
---@return string|nil nil 表示 id 规范化后为空
function Fonts.wereadPath(id)
    id = Text.stripWhitespace(id):gsub("[^%w%._%-]", "_")
    if id == "" then return nil end
    return Paths.fontsDir() .. "/" .. id .. ".ttf"
end

---@param path string|nil
---@return boolean
function Fonts.isFile(path)
    return path ~= nil and lfs.attributes(path, "mode") == "file"
end

--- 已下载的微信读书字体文件：.ttf，或旧版直接落盘、尚未迁移的 .woff；未下载返回 nil。
---@param id string
---@return string|nil
function Fonts.downloadedPath(id)
    local path = Fonts.wereadPath(id)
    if not path then return nil end
    if Fonts.isFile(path) then return path end
    local woff = path:gsub("%.ttf$", ".woff")
    return Fonts.isFile(woff) and woff or nil
end

--- 删除已下载的微信读书字体文件（.ttf 与旧版 .woff）。
---@param id string
---@return boolean removed 至少删掉一个文件
function Fonts.removeDownloaded(id)
    _resolved_paths[id] = nil
    local path = Fonts.wereadPath(id)
    if not path then return false end
    local removed = false
    for _idx, file in ipairs({ path, (path:gsub("%.ttf$", ".woff")) }) do
        if Fonts.isFile(file) then
            removed = os.remove(file) == true or removed
            _registered_fonts[file] = nil
        end
    end
    return removed
end

--- WOFF 落成 path 处的 sfnt；WOFF2 或损坏时原样改名（FreeType 按内容识别），不再重复尝试。
---@param woff string
---@param path string
---@return boolean
function Fonts.finalizeWoff(woff, path)
    logger.info("book.font woff convert start", woff, "dest=" .. path)
    logger.flushSync()
    local ok, err = Woff.toSfnt(woff, path)
    if ok then
        os.remove(woff)
        logger.info("book.font woff convert done", path)
        logger.flushSync()
        return true
    end
    logger.warn("book.font woff convert failed", woff, err)
    logger.flushSync()
    -- 预检未开跑时不要把原 WOFF 改名成 .ttf；其它转换失败仍走原逻辑。
    if require("utils.mem").isInsufficient(err) then return false end
    return os.rename(woff, path) == true
end

--- 用户字体目录（$DATA/fonts）下的安全文件路径；拒绝路径穿越与控制字符。
---@param filename string|nil
---@return string|nil
function Fonts.userFontPath(filename)
    if type(filename) ~= "string" then return nil end
    local clean = Text.trim(filename)
    if clean == "" or clean:find("[/\\]") or clean:find("%.%.") or clean:find("[%c%z]") or clean:sub(1, 1) == "." then
        return nil
    end
    return Fonts.settingsFontsDir() .. "/" .. clean
end

--- KOReader 设置目录 fonts（$DATA/fonts）
---@return string
function Fonts.settingsFontsDir()
    return DataStorage:getDataDir() .. "/fonts"
end

--- 从内存与 FontList/Font.faces 缓存里移除指定字体路径，避免删除后继续命中失效缓存。
---@param filename string
---@param path string
local function purgeFontCaches(filename, path)
    local stem = filename:gsub("%.[^%.]+$", "")
    for key, val in pairs(_resolved_paths) do
        if val == path or key == filename or key == stem then
            _resolved_paths[key] = nil
        end
    end
    _registered_fonts[path] = nil
    if type(FontList.fontlist) == "table" then
        for i = #FontList.fontlist, 1, -1 do
            if FontList.fontlist[i] == path then
                table.remove(FontList.fontlist, i)
            end
        end
    end
    if type(FontList.fontinfo) == "table" then
        FontList.fontinfo[path] = nil
    end
    if type(Font.faces) == "table" then
        for hash, face_obj in pairs(Font.faces) do
            if type(face_obj) == "table"
                and (face_obj.realname == filename or face_obj.realname == path or face_obj.orig_font == filename) then
                Font.faces[hash] = nil
            end
        end
    end
    local catalog = package.loaded["ui.fonts.catalog"]
    if type(catalog) == "table" and type(catalog.invalidateLocalScan) == "function" then
        catalog.invalidateLocalScan()
    end
end

--- 删除用户字体（$DATA/fonts/<filename>）；若正是当前界面或西文字体，自动回退兜底避免闪退。
---@param filename string
---@return boolean
function Fonts.deleteUserFont(filename)
    local path = Fonts.userFontPath(filename)
    if not path then return false end
    local removed = false
    if Fonts.isFile(path) then
        removed = os.remove(path) == true
    end
    if not removed then
        -- 兼容旧目录残留的同名文件
        local stem = filename:gsub("%.[^%.]+$", "")
        removed = Fonts.removeDownloaded(stem)
    end
    if not removed then return false end
    purgeFontCaches(filename, path)
    local stem = filename:gsub("%.[^%.]+$", "")
    local cur = Fonts.currentId()
    if cur == filename or cur == stem then
        local ui_conf = MoonSettings.get("ui")
        ui_conf.ui_font = ""
        ui_conf.ui_font_name = ""
        MoonSettings.save("ui")
        Fonts.applyCurrent()
    end
    local reader_conf = MoonSettings.get("reader")
    if reader_conf.western_font_id == filename or reader_conf.western_font_id == stem then
        reader_conf.western_font_id = ""
        reader_conf.western_font_name = ""
        MoonSettings.save("reader")
    end
    logger.info("book.font deleted user font", filename, path)
    return true
end

--- 已装的微信读书字体路径；旧版 .woff 在这里就地迁移。
---@param id string
---@return string|nil
local function installedWereadPath(id)
    local found = Fonts.downloadedPath(id)
    if not found or not found:match("%.woff$") then return found end
    local path = found:gsub("%.woff$", ".ttf")
    return Fonts.finalizeWoff(found, path) and path or found
end

--- 把字体文件路径插到 FontList 队首，让 KOReader 能解析到它。
--- 已在列表里就不重复插；插队首是为了同名 basename 时优先命中本插件指定的文件。
---@param path string
local function registerFontPath(path)
    FontList:getFontList()
    for _idx, p in ipairs(FontList.fontlist) do
        if p == path then return end
    end
    table.insert(FontList.fontlist, 1, path)
end

--- 在目录树里按 basename 找字体文件。
---@param dir string
---@param id string
---@return string|nil
local function findInDir(dir, id)
    local found
    if lfs.attributes(dir, "mode") ~= "directory" then
        return nil
    end
    util.findFiles(dir, function(path, file)
        if not found and file == id then
            found = path
        end
    end)
    return found
end

--- 设置目录或 FontList 里按 basename 找字体。
---@param id string
---@return string|nil
local function findInstalledFont(id)
    local path = findInDir(Fonts.settingsFontsDir(), id)
    if path then return path end
    FontList:getFontList()
    for _idx, p in ipairs(FontList.fontlist or {}) do
        if Text.basename(p) == id and Fonts.isFile(p) then return p end
    end
    return nil
end

---@param path string
---@return table|nil
local function ensureFontInfo(path)
    FontList:getFontList()
    if FontList.fontinfo[path] then
        return FontList.fontinfo[path]
    end
    -- 只读这一个文件：_readList 会把整个目录的字体逐个打开（几十个大 CJK 字体在 Kindle 上要十几秒）。
    -- collectFaceInfo 是 fontlist 的局部函数，从 _readList 的上值里取；取不到退回整目录读。
    local collect
    for i = 1, math.huge do
        local name, value = debug.getupvalue(FontList._readList, i)
        if not name then break end
        if name == "collectFaceInfo" then collect = value break end
    end
    if collect then
        local fi = collect(path)
        if fi and next(fi) then
            fi.change = lfs.attributes(path, "change")
            FontList.fontinfo[path] = fi
        end
        return FontList.fontinfo[path]
    end
    local dir = path:match("^(.*)/[^/]+$")
    if not dir then
        return nil
    end
    -- _readList 会把整个目录追加进 fontlist；path 已由 registerFontPath 登记，追加的全部截掉。
    local n = #FontList.fontlist
    FontList:_readList(dir, { cache_dirty = false })
    for i = #FontList.fontlist, n + 1, -1 do
        FontList.fontlist[i] = nil
    end
    return FontList.fontinfo[path]
end

--- CRE 按「族名 + 字重」认字体，同族名的第二个文件注册时被丢弃，选了也显示成别的字体
--- （Kindle 黑体 / 黑体粗都叫 STHeiti，且与系统字库同名）。用户字库里与别的文件撞族名的，
--- 把族名改成「原名-文件名校验」；系统字库不动。必须在 CRE engineInit 注册字库之前跑才对本次进程生效。
---@return integer renamed
function Fonts.separateFamilies()
    FontList:getFontList()
    local user_dirs = { [FontList.fontdir or ""] = true, [Fonts.settingsFontsDir() or ""] = true }
    local groups = {}
    for path, info in pairs(FontList.fontinfo) do
        local name = type(info) == "table" and info[1] and info[1].name
        if name then
            local file = Text.basename(path)
            local g = groups[name] or { files = {} }
            groups[name] = g
            if user_dirs[path:match("^(.*)/[^/]+$") or ""] and Fonts.isFile(path) then
                g.files[file] = path
            else
                g.system = true
            end
        end
    end
    local renamed = 0
    for name, g in pairs(groups) do
        local files = {}
        for file in pairs(g.files) do files[#files + 1] = file end
        table.sort(files)
        -- 有系统同名字体时用户字体全部改名；否则留文件名最小的一个保持原族名。
        for i = g.system and 1 or 2, #files do
            local sum = 0
            for _idx, byte in ipairs({ files[i]:byte(1, -1) }) do sum = (sum * 31 + byte) % 65536 end
            local ascii = name:gsub("[^%w%-_ ]", "")
            local family = (ascii ~= "" and ascii or "Font") .. string.format("-%04x", sum)
            local changed, err = Sfnt.setFamily(g.files[files[i]], family)
            if changed then
                renamed = renamed + 1
                logger.info("book.font family renamed", files[i], name, "->", family)
                for path in pairs(FontList.fontinfo) do
                    if Text.basename(path) == files[i] then FontList.fontinfo[path] = nil end
                end
                ensureFontInfo(g.files[files[i]])
            elseif err then
                logger.warn("book.font family rename failed", files[i], err)
            end
        end
    end
    return renamed
end

--- 字体 id → 字体文件路径，并登记进 FontList。
--- 优先在 $DATA/fonts 与 FontList 精确查找；无扩展名的旧版 id（如微信读书 "syst"）自动尝试补 `.ttf`，
--- 最后兜底查旧 .moon/fonts，确保已有书籍 .sdr 与旧设置升级后无缝命中。
---@param id string
---@return string|nil path, string|nil err
local function resolvePath(id)
    local path = _resolved_paths[id]
    if path and Fonts.isFile(path) then return path end
    _resolved_paths[id] = nil
    path = findInstalledFont(id)
    if not path and not id:match("%.[^%.]+$") then
        path = findInstalledFont(id .. ".ttf")
    end
    if not path then
        path = installedWereadPath(id)
    end
    if not path then return nil, _("字体文件不存在") end
    registerFontPath(path)
    _resolved_paths[id] = path
    return path
end

--- 字体 id → 字体文件路径（登记进 FontList）；不读字体信息，自绘只要文件时用这个。
---@type fun(id: string): string|nil, string|nil
Fonts.pathForId = resolvePath

--- 字体 id → CRE 字体名与字体文件路径；不触发 CRE 注册，用于偏好比较和保存。
---@param id string
---@return string|nil face, string|nil err, string|nil path
function Fonts.faceNameForId(id)
    local path, err = resolvePath(id)
    if not path then return nil, err end
    Fonts.separateFamilies()
    local info = ensureFontInfo(path)
    if not info or not info[1] or not info[1].name then
        local f = io.open(path, "rb")
        local magic = f and f:read(4) or ""
        if f then f:close() end
        logger.warn("book font unreadable", path, "magic=" .. string.format("%q", magic))
        -- 已下载的微信读书字体读不出就是坏文件：删掉，下次选择时重新下载，不再永远卡在「已下载」。
        if path == Fonts.wereadPath(id) then os.remove(path) end
        return nil, _("应用字体失败")
    end
    return info[1].name, nil, path
end

---@param id string
---@return string|nil, string|nil
function Fonts.faceForId(id)
    local face, err, path = Fonts.faceNameForId(id)
    if not face or _registered_fonts[path] then
        return face, err
    end
    local cre = require("document/credocument"):engineInit()
    local registered, register_err = pcall(cre.registerFont, path)
    logger.dbg(
        "book font register",
        "id=" .. tostring(id),
        "path=" .. path,
        "face=" .. face,
        "registered=" .. tostring(registered),
        "error=" .. tostring(register_err)
    )
    -- engineInit 已注册 FontList 里的全部字体，crengine 拒绝同一路径重复注册；
    -- 所以注册失败时只要该字体名已可用就算成功。
    if not registered and not util.arrayContains(cre.getFontFaces(), face) then
        return nil, _("应用字体失败")
    end
    _registered_fonts[path] = true
    return face
end

--- 按 id / basename / 绝对路径找字体文件。精确比 basename，不用宿主那种易炸的 path:find。
---@param realname string|nil
---@return string|nil
function Fonts.resolveFacePath(realname)
    if type(realname) ~= "string" or realname == "" then return nil end
    if Fonts.isFile(realname) then return realname end
    local dir = FontList.fontdir
    if dir and Fonts.isFile(dir .. "/" .. realname) then
        return dir .. "/" .. realname
    end
    -- resolvePath = 微信读书落盘 + 设置目录 / FontList 按 basename 精确匹配
    return select(1, resolvePath(realname))
end

--- 查 `Font.faces`，键与宿主 getFace 相同。
---@param realname string
---@param orig_size number
---@param faceindex number|nil
---@return table|nil face
---@return string hash
---@return number scaled
local function cachedFace(realname, orig_size, faceindex)
    local scaled = require("device").screen:scaleBySize(orig_size)
    local hash = realname .. scaled
    if faceindex then hash = hash .. "/" .. faceindex end
    local face = Font.faces[hash]
    if face then face.orig_size = orig_size end
    return face, hash, scaled
end

--- 按绝对路径打开 face，写入与宿主相同的 `Font.faces` 缓存键。
--- 回落字体名通常在内置目录，经 patch 后走宿主实现，这里不复制一份 getFallbackFont。
---@param font string
---@param size number|nil
---@param faceindex number|nil
---@return table|nil
function Fonts.getFace(font, size, faceindex)
    if type(font) ~= "string" or font == "" then return nil end
    local orig_size = size or (Font.sizemap and Font.sizemap[font]) or 16
    local realname = (Font.fontmap and Font.fontmap[font]) or font
    local cached, hash, scaled = cachedFace(realname, orig_size, faceindex)
    if cached then return cached end
    local path = Fonts.resolveFacePath(realname) or Fonts.resolveFacePath(font)
    if not path then return nil end
    local ok, ftsize = pcall(require("ffi/freetype").newFaceSize, path, scaled, faceindex)
    if not ok or not ftsize then return nil end
    local face_obj = {
        orig_font = font,
        realname = realname,
        size = scaled,
        orig_size = orig_size,
        ftsize = ftsize,
        hash = hash,
        is_real_bold = type(Font.isRealBoldFont) == "function" and Font:isRealBoldFont(realname) or false,
        -- 合成粗体的强度（与宿主同为 3/8）。缺了它 bold 不生效，细体字形还会被当成粗体缓存。
        embolden_half_strength = ftsize:getEmboldenHalfStrength(3 / 8),
        hb_features = { "+kern", "+liga" },
    }
    -- 主字体直接返回自己；其余回落到 Font.fallbacks（Noto 等），由 patch 进宿主 getFace。
    face_obj.getFallbackFont = function(num)
        if not num or num == 0 then return face_obj end
        if not face_obj.fallbacks then face_obj.fallbacks = {} end
        if face_obj.fallbacks[num] ~= nil then return face_obj.fallbacks[num] end
        local next_num, cur = #face_obj.fallbacks + 1, 0
        for _idx, name in ipairs(Font.fallbacks or {}) do
            if name ~= face_obj.realname then
                local fb = Font:getFace(name, face_obj.orig_size)
                if fb then
                    cur = cur + 1
                    if cur == next_num then
                        face_obj.fallbacks[next_num] = fb
                        return fb
                    end
                end
            end
        end
        face_obj.fallbacks[next_num] = false
        return false
    end
    Font.faces[hash] = face_obj
    return face_obj
end

local _getface_patched = false

--- 内置目录仍走宿主；否则用绝对路径打开，成功直接返回。
--- 若界面 fontmap 指向的字体已被删或损坏，自动兜底到 SAFE_UI 内置字体，避免 KOReader UI 闪退。
--- 不再调用宿主里会因 `%1` 等抛 invalid capture index 的 :find 回落。
function Fonts.patchGetFace()
    if _getface_patched then return end
    _getface_patched = true
    local orig = Font.getFace
    Font.getFace = function(self, font, size, faceindex)
        font = font or (self.fontmap and self.fontmap.cfont)
        local realname = (self.fontmap and self.fontmap[font]) or font
        -- 已打开过的直接给：一次开桌面要问近两百次，每次都去 stat 字体文件共 30ms 上下。
        -- 删字体时 purgeFontCaches 会清 Font.faces，不会拿到已删的。
        if type(realname) == "string" then
            local cached = cachedFace(realname, size or (self.sizemap and self.sizemap[font]) or 16, faceindex)
            if cached then return cached end
        end
        local dir = FontList.fontdir
        if type(realname) == "string" and dir and Fonts.isFile(dir .. "/" .. realname) then
            return orig(self, font, size, faceindex)
        end
        local face = Fonts.getFace(font, size, faceindex)
        if face then return face end
        -- 仅对 fontmap 槽位（界面字体）做安全内置字体兜底；显式传坏路径的调用仍返回 nil。
        if self.fontmap and font and self.fontmap[font] then
            local safe = SAFE_UI[font] or "NotoSans-Regular.ttf"
            if safe ~= realname then
                logger.warn("book.font getFace missing, fallback safe", tostring(font), tostring(realname), "->", safe)
                self.fontmap[font] = safe
                return orig(self, safe, size, faceindex) or Fonts.getFace(safe, size, faceindex)
            end
        end
        return nil
    end
end

--- FreeType 能否真正打开该文件。文件在盘上 ≠ 可用：坏 ttf / 假后缀 / 截断下载
--- 会让 KOReader 冷启动建 FileManager 时 face 为 nil 直接崩（见 KPW5 crash.log）。
---@param path string
---@return boolean
function Fonts.canOpen(path)
    if not Fonts.isFile(path) then return false end
    local ok, size = pcall(function()
        return require("ffi/freetype").newFaceSize(path, 16)
    end)
    if not ok or not size then return false end
    -- newFaceSize 的 face 进弱缓存；size 用完立刻释放，避免无意义占坑。
    size:done()
    return true
end

--- fontmap 里的 basename（如 xwwk.ttf）能否被 FreeType 打开（内置目录或 FontList）。
---@param basename string|nil
---@return boolean
local function canOpenMapped(basename)
    if type(basename) ~= "string" or basename == "" then return false end
    local dir = FontList.fontdir
    if dir and Fonts.canOpen(dir .. "/" .. basename) then return true end
    FontList:getFontList()
    for _idx, path in ipairs(FontList.fontlist or {}) do
        if Text.basename(path) == basename and Fonts.canOpen(path) then return true end
    end
    return false
end

--- 清掉 KOReader 持久化的 fontmap（reader.lua 启动时会灌进 Font.fontmap，早于插件）。
local function clearPersistedFontmap()
    if G_reader_settings:has("fontmap") then
        G_reader_settings:delSetting("fontmap")
        logger.warn("book.font cleared persisted fontmap")
    end
end

--- 当前配置的 UI 字体 id；空串表示用系统默认 fontmap。
---@return string
function Fonts.currentId()
    return MoonSettings.get("ui").ui_font or ""
end

--- 当前 UI 字体的显示名：优先用配置里记的中文名，退回 id，都没有显示「系统默认」。
---@return string
function Fonts.currentName()
    local s = MoonSettings.get("ui")
    if s.ui_font_name and s.ui_font_name ~= "" then return s.ui_font_name end
    if s.ui_font and s.ui_font ~= "" then return s.ui_font end
    return _("系统默认")
end

--- 写 ui.ui_font；非空 id 必须能被 FreeType 打开，否则拒绝落盘（避免一键砖机）。
---@param id string 空=恢复默认 fontmap
---@param name string|nil
---@return boolean|nil ok, string|nil err
function Fonts.set(id, name)
    if id ~= "" then
        local path, err = resolvePath(id)
        if not path then return nil, err or _("字体文件不存在") end
        if not Fonts.canOpen(path) then
            -- 微信读书下载的坏包清掉，下次可选「重新下载」。
            if path == Fonts.wereadPath(id) then Fonts.removeDownloaded(id) end
            return nil, _("字体文件损坏，无法用作界面字体")
        end
    end
    local s = MoonSettings.get("ui")
    s.ui_font = id
    s.ui_font_name = id ~= "" and name or ""
    MoonSettings.save("ui")
    logger.info("book.font set", id, s.ui_font_name)
    return true
end

--- 清掉已落盘的坏界面字体配置（不经 set 校验，避免循环）。
local function clearUiFont()
    local s = MoonSettings.get("ui")
    s.ui_font = ""
    s.ui_font_name = ""
    MoonSettings.save("ui")
end

--- 把配置里的字体真正写进 Font.fontmap（唯一改 fontmap 的入口）。
--- 文件缺失或 FreeType 打不开时退回系统默认并清配置，不让 KO 因坏字体起不来。
--- 在 FileManager:setupLayout 之前由插件 init 调用，正好挡在冷启动崩点前。
function Fonts.applyCurrent()
    Fonts.patchGetFace()
    -- 只备份一次。settings 里已污染的 fontmap 不能当备份，改用 SAFE_UI。
    if not _defaults then
        _defaults = {}
        local healed = false
        -- 十几个界面字型多半映射到同几个文件；每次 canOpen 都要 FreeType 开一遍字体。
        local openable = {}
        for _idx, key in ipairs(UI_FACES) do
            local cur = Font.fontmap[key] or ""
            if openable[cur] == nil then openable[cur] = canOpenMapped(cur) end
            if openable[cur] then
                _defaults[key] = cur
            else
                _defaults[key] = SAFE_UI[key] or "NotoSans-Regular.ttf"
                Font.fontmap[key] = _defaults[key]
                healed = true
            end
        end
        if healed then clearPersistedFontmap() end
    end
    -- 界面字体加粗：TextWidget / TextBoxWidget 创建时都经 getAdjustedFace 决定是否加粗，在这里统一打开。
    if not _bold_patched then
        _bold_patched = true
        local adjusted = Font.getAdjustedFace
        Font.getAdjustedFace = function(self, face, bold)
            return adjusted(self, face, bold or MoonSettings.get("ui").font_bold or nil)
        end
    end
    local id = Fonts.currentId()
    local path = id ~= "" and select(1, resolvePath(id)) or nil
    if path and Fonts.canOpen(path) then
        local base = Text.basename(path)
        for _idx, key in ipairs(UI_FACES) do
            Font.fontmap[key] = base
        end
        return
    end
    if id ~= "" then
        logger.warn("book.font unusable, fallback default", id, path and "bad file" or "missing")
        if path and path == Fonts.wereadPath(id) then Fonts.removeDownloaded(id) end
        clearUiFont()
    end
    for key, val in pairs(_defaults) do
        Font.fontmap[key] = val
    end
    clearPersistedFontmap()
end

--- 跨文件系统流式搬运文件（rename 失败时回落），先写 .tmp 再原子改名，完成后删源文件。
---@param src string
---@param dest string
---@return boolean
local function moveFile(src, dest)
    if os.rename(src, dest) then return true end
    local tmp = dest .. ".mig.tmp"
    local fin = io.open(src, "rb")
    if not fin then return false end
    local fout = io.open(tmp, "wb")
    if not fout then fin:close(); return false end
    local ok = true
    while true do
        local chunk = fin:read(65536)
        if not chunk then break end
        if not fout:write(chunk) then ok = false; break end
    end
    fin:close()
    local closed = fout:close()
    if not ok or not closed or not os.rename(tmp, dest) then
        os.remove(tmp)
        return false
    end
    os.remove(src)
    return true
end

--- 首次升级一次性迁移（按 ui.fonts_migrated_ver 版本号）：
--- 1. 把旧 .moon/fonts 里的字体（含旧 .woff）迁入 $DATA/fonts 用户字体目录；
--- 2. 把已配置的界面 / 西文 / 默认阅读字体 id 更新为迁移后的文件名；
--- 3. 若配置指向的字体文件缺失或无法打开，立刻清掉配置兜底，避免冷启动闪退。
---@return boolean migrated 本次是否实际执行了迁移
function Fonts.migrateLegacy()
    local ui_conf = MoonSettings.get("ui")
    if (tonumber(ui_conf.fonts_migrated_ver) or 0) >= Fonts.MIGRATION_VER then
        return false
    end
    local moved = {}
    local legacy_dir = Paths.fontsDir()
    local user_dir = Fonts.settingsFontsDir()
    if lfs.attributes(legacy_dir, "mode") == "directory" then
        Paths.ensureDir(user_dir)
        local ok_dir, iter, state = pcall(lfs.dir, legacy_dir)
        if ok_dir then
            for name in iter, state do
                if name ~= "." and name ~= ".." then
                    local src = legacy_dir .. "/" .. name
                    local low = name:lower()
                    if lfs.attributes(src, "mode") == "file" then
                        local stem = name:gsub("%.[^%.]+$", "")
                        if low:match("%.woff$") then
                            local target_name = stem .. ".ttf"
                            local dest = user_dir .. "/" .. target_name
                            if Fonts.isFile(dest) then
                                os.remove(src)
                                moved[stem], moved[name] = target_name, target_name
                            elseif Fonts.finalizeWoff(src, dest) then
                                moved[stem], moved[name] = target_name, target_name
                            end
                        elseif low:match("%.[ot]t[fc]$") then
                            local dest = user_dir .. "/" .. name
                            if Fonts.isFile(dest) then
                                os.remove(src)
                                moved[stem], moved[name] = name, name
                            elseif moveFile(src, dest) then
                                moved[stem], moved[name] = name, name
                            end
                        end
                    end
                end
            end
        end
    end
    if next(moved) then
        _resolved_paths = {}
        local catalog = package.loaded["ui.fonts.catalog"]
        if type(catalog) == "table" and type(catalog.invalidateLocalScan) == "function" then
            catalog.invalidateLocalScan()
        end
    end

    -- 迁移并兜底界面字体
    local ui_id = ui_conf.ui_font or ""
    if ui_id ~= "" then
        if moved[ui_id] then ui_id = moved[ui_id]; ui_conf.ui_font = ui_id end
        local p = select(1, resolvePath(ui_id))
        if not p or not Fonts.canOpen(p) then
            logger.warn("book.font migration fallback ui_font", ui_id)
            ui_conf.ui_font = ""
            ui_conf.ui_font_name = ""
        end
    end

    -- 迁移并兜底西文字体
    local reader_conf = MoonSettings.get("reader")
    if type(reader_conf.western_font_id) == "string" and reader_conf.western_font_id ~= "" then
        local wid = reader_conf.western_font_id
        local changed = false
        if moved[wid] then wid = moved[wid]; reader_conf.western_font_id = wid; changed = true end
        local p = select(1, resolvePath(wid))
        if not p or not Fonts.canOpen(p) then
            logger.warn("book.font migration fallback western_font_id", wid)
            reader_conf.western_font_id = ""
            reader_conf.western_font_name = ""
            changed = true
        end
        if changed then MoonSettings.save("reader") end
    end

    -- 迁移全局默认阅读字体 id
    local def_id = G_reader_settings:readSetting("book_reader_default_font_id")
    if moved[def_id] then
        G_reader_settings:saveSetting("book_reader_default_font_id", moved[def_id])
    end

    ui_conf.fonts_migrated_ver = Fonts.MIGRATION_VER
    MoonSettings.save("ui")
    logger.info("book.font legacy migration done", "ver=" .. tostring(Fonts.MIGRATION_VER))
    return true
end

--- 插件 init：先执行一次性旧字体迁移，再应用 UI fontmap 与阅读字体组合。
function Fonts.onCreate(ui)
    Fonts.migrateLegacy()
    Fonts.separateFamilies()
    if not _defaults then Fonts.applyCurrent() end
    if ui and ui.document then require("ui.fonts.mixed").install(ui.document) end
end

require("utils.extension").add("web.routes", {
    name = "fonts",
    dir = (debug.getinfo(1, "S").source:match("^@(.+)/[^/]+$") or ".") .. "/web",
    assets = { "fonts.html", "fonts.js" },
    page = {
        href = "/fonts.html", title = "字体", title_long = "字体管理", tile = "tile-blue",
        desc = "上传字体到阅读器，查看和删除已装的字体。",
        icon = "M9.93 13.5h4.14L12 7.98zM20 2H4c-1.1 0-2 .9-2 2v16c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2zm-4.05 16.5-1.14-3H9.17l-1.12 3H5.96l5.11-13h1.86l5.11 13h-2.09z",
    },
    l10n = "ui.fonts.l10n.web",
    -- 常见中文字体 10～30MB，再大 Kindle 装不动
    upload = { upload = 64 * 1024 * 1024 },
    handle = function(method, action, params, cb) require("ui.fonts.remote").handle(method, action, params, cb) end,
})

return Fonts
