--[[--
仿生阅读：把整本书每个词的词首加粗，生成的版本放在这本书的缓存工作目录 `bionic/`。

CREngine 的样式表没法加粗半个词，只能改写正文：EPUB 逐个改写包内 XHTML，其余 CREngine 格式
导出 DOM 写成 .fb2 / .html（图片不保留）。`meta.json` = `{ origin, file }`，与双语版 / 排版版同一套衍生版约定：
同一本书的另一个文件，进度、笔记、统计都记在原书上。加粗标签会改变文本节点序号，两版 xpointer 不通用，
切换时按全书比例落位。

@module koplugin.book.features.bionic
--]]

require("l10n").apply()

local DerivedNote = require("reader.session.derived_note")
local Fs = require("utils.fs")
local JSON = require("json")
local Markup = require("features.bionic.markup")
local MoonSettings = require("utils.settings")
local readMeta = DerivedNote.readMeta
local T = require("ffi/util").template
local _ = require("gettext")

local Bionic = {}

--- 相对书的工作目录。收划线只认这个目录，见 note.derived_dirs。
Bionic.DIR = "bionic"

---@param identity BookIdentity
---@return string
local function workDir(identity)
    return require("utils.paths").bookWorkDir(identity.stable_id, identity.source_id) .. "/" .. Bionic.DIR
end

---@param path string
---@return boolean
local function isHtml(path)
    local ext = path:lower():match("%.(%w+)$")
    return ext == "xhtml" or ext == "html" or ext == "htm"
end

--- 子进程：EPUB 逐项复制，XHTML 加粗词首；mimetype 必须是第一项且不压缩。
---@param origin string
---@param dest string
local function rewriteEpub(origin, dest)
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()
    assert(reader:open(origin), reader.err)
    local writer = Archiver.Writer:new()
    os.remove(dest)
    assert(writer:open(dest, "epub"), writer.err)
    local mtime = os.time()
    writer:setZipCompression("store")
    assert(writer:addFileFromMemory("mimetype", "application/epub+zip", mtime), writer.err)
    writer:setZipCompression("deflate")
    for entry in reader:iterate() do
        if entry.mode == "file" and entry.path ~= "mimetype" then
            local data = assert(reader:extractToMemory(entry.path), reader.err)
            if isHtml(entry.path) then data = Markup.apply(data) end
            assert(writer:addFileFromMemory(entry.path, data, mtime), writer.err)
        end
    end
    reader:close()
    writer:close()
end

--- 子进程：写 dest.part 再改名。
---@param input { kind: string, origin: string, source: string|nil, dest: string, tag: string|nil }
---@return boolean
local function build(input)
    local tmp = input.dest .. ".part"
    if input.kind == "dom" then
        assert(Fs.write(tmp, Markup.apply(assert(Fs.read(input.source)), input.tag)))
    else
        rewriteEpub(input.origin, tmp)
    end
    os.remove(input.dest)
    assert(os.rename(tmp, input.dest))
    return true
end

--- 非 EPUB 此刻从打开的文档导出 DOM（只有这时手里有文档）。
---@param ui table ReaderUI
---@param identity BookIdentity
---@return table
local function prepare(ui, identity)
    local Paths = require("utils.paths")
    local dir = workDir(identity)
    Paths.ensureBookWork(identity.stable_id, identity.source_id)
    assert(Paths.ensureDir(dir))
    local origin = ui.document.file
    local input = { kind = "epub", origin = origin, dest = dir .. "/book.epub", dir = dir }
    if origin:lower():match("%.epub$") then return input end
    local html = ui.document:getHTMLFromXPointer(".0", 0x0020)
    local first = html:match("^%s*<RootNode[^>]*>()") or 1
    local last = html:match("()</RootNode>%s*$") or #html + 1
    local fb2 = html:find("^%s*<FictionBook", first) ~= nil
    local ext = fb2 and "fb2" or "html"
    input.kind = "dom"
    input.tag = fb2 and "strong" or "b"
    input.source = dir .. "/source." .. ext
    input.dest = dir .. "/book." .. ext
    assert(Fs.write(input.source, '<?xml version="1.0" encoding="UTF-8"?>\n' .. html:sub(first, last - 1)))
    return input
end

---@param identity BookIdentity
---@return string
local function chapterKey(identity)
    return identity.source_id .. ":" .. identity.stable_id
end

--- 章节源：这本书是否开着仿生（settings/bionic.lua 的 chapter["<source_id>:<stable_id>"]）。
---@param identity BookIdentity
---@return boolean
function Bionic.chapterOn(identity)
    return MoonSettings.get("features.bionic").chapter[chapterKey(identity)] == true
end

---@param identity BookIdentity
---@param on boolean
local function setChapter(identity, on)
    local settings = MoonSettings.get("features.bionic")
    settings.chapter[chapterKey(identity)] = on or nil
    MoonSettings.save("features.bionic")
end

---@param origin string 原章
---@param dest string
---@return boolean
local function fresh(origin, dest)
    local lfs = require("libs/libkoreader-lfs")
    local a, b = lfs.attributes(dest, "modification"), lfs.attributes(origin, "modification")
    return a ~= nil and b ~= nil and a >= b
end

--- reader.chapter_variant 挂点（单一提供者，本模块排在 translate 之后所以取到的是这里）：
--- 本书开着双语时让位给双语章，否则开着仿生就返回本章仿生版（现做，纯字符串处理）。
---@param identity BookIdentity
---@param idx integer
---@param path string 原章
---@return string|nil
function Bionic.resolveChapter(identity, idx, path)
    local Paths = require("utils.paths")
    local bilingual = require("features.translate.chapter")
    if bilingual.get(identity) or not Bionic.chapterOn(identity) then
        return bilingual.resolve(identity, idx, path)
    end
    local origin = Paths.chapterOrigin(path)
    local dest = Paths.bionicChapterPath(origin)
    if fresh(origin, dest) then return dest end
    local html = Fs.read(origin)
    if not html then return nil end
    assert(Paths.ensureDir(dest:match("^(.*)/[^/]+$")))
    if not Fs.write(dest, Markup.apply(html)) then return nil end
    return dest
end

--- 正在读仿生版（面板按钮高亮）。
---@param ui table
---@return boolean
function Bionic.active(ui)
    if require("utils.paths").isBionicChapter(ui.document.file) then return true end
    local meta = readMeta(workDir(require("reader.session").current().identity))
    return meta ~= nil and meta.file == ui.document.file
end

--- CREngine 文档才能做（章节源按章做）；属主源已卸载的不做。
--- 读别的衍生版时不做：衍生版的划线只会和它的原书收敛，再套一层就回不到笔记库。
---@param ui table
---@return boolean
function Bionic.available(ui)
    local session = require("reader.session").current()
    local source = session and session.identity.source
    if source == nil or ui.rolling == nil then return false end
    if source.type == "chapter" then return true end
    return DerivedNote.originOf(ui.document.file) == nil or Bionic.active(ui)
end

---@param ui table ReaderUI
---@param target string
---@param fraction number 全书进度 0..1
---@param origin string
local function switchTo(ui, target, fraction, origin)
    local Toast = require("ui.themes.widgets.toast")
    if require("libs/libkoreader-lfs").attributes(target, "mode") ~= "file" then
        Toast:new{ text = _("文件不存在") }:show()
        return
    end
    local settings = require("docsettings"):open(target)
    local Prefs = require("reader.prefs")
    local prefs = Prefs.capture(ui)
    if prefs then Prefs.write(settings, prefs) end
    settings:delSetting("last_xpointer")
    settings:saveSetting("last_percent", fraction)
    settings:flush()
    DerivedNote.remember(ui, origin, target ~= origin and target or nil)
    ui:switchDocument(target)
end

---@param identity BookIdentity
---@return string
local function taskKey(identity)
    return "bionic\0" .. identity.source_id .. "\0" .. identity.stable_id
end

---@param ui table ReaderUI
---@param identity BookIdentity
local function start(ui, identity)
    local Toast = require("ui.themes.widgets.toast")
    local input = prepare(ui, identity)
    local origin = input.origin
    require("workers.ui.task_dialog").start{
        key = taskKey(identity),
        kind = "convert",
        title = T(_("%1（仿生阅读）"), identity.book and identity.book.title or ""),
        restartable = true,
        run = function(report, done)
            report(_("正在生成仿生版"))
            local function finish(result) done(result) end
            return require("workers.job").run(function() return build(input) end, {
                name = "bionic.build",
                kind = "heavy",
                on_done = function()
                    -- job 回调里抛错会被吞掉、done 不来：写盘失败按任务失败结束。
                    local ok, err = Fs.write(input.dir .. "/meta.json",
                        JSON.encode({ origin = origin, file = input.dest }))
                    if not ok then return finish({ ok = false, err = err }) end
                    if input.source then os.remove(input.source) end
                    -- 重新生成写回同一路径：旧划线的 xpointer 已作废，下次打开时按文字重新搜。
                    DerivedNote.purge(input.dest)
                    finish({ ok = true, file = input.dest })
                end,
                on_failed = function(err) finish({ ok = false, err = err }) end,
            })
        end,
        on_done = function(result)
            if not result.ok then
                Toast:new{ text = T(_("仿生阅读生成失败：%1"), tostring(result.err):match("[^\n]*")) }:show()
                return
            end
            local reader = require("apps/reader/readerui").instance
            if not (reader and reader.document and reader.document.file == origin) then
                Toast:new{ text = _("仿生版已生成") }:show()
                return
            end
            require("ui.themes.widgets.confirm"):new{
                text = _("仿生版已生成，现在打开？"),
                ok_text = _("打开"),
                ok_callback = function()
                    switchTo(reader, result.file, require("reader.session").current().fraction, origin)
                end,
            }:show()
        end,
    }
end

--- 章节源：按书开关，仿生章随开章生成；切换后按本章内进度重开本章。
---@param ui table
---@param identity BookIdentity
local function toggleChapter(ui, identity)
    local Toast = require("ui.themes.widgets.toast")
    local Paths = require("utils.paths")
    local function flip()
        local on = not Bionic.chapterOn(identity)
        setChapter(identity, on)
        local origin = Paths.chapterOrigin(ui.document.file)
        local idx = tonumber(identity.chapter_idx)
        local target = Bionic.resolveChapter(identity, idx, origin) or origin
        if on and target == origin then
            setChapter(identity, false)
            Toast:new{ text = _("仿生阅读生成失败") }:show()
            return
        end
        if target == ui.document.file then return end
        local settings = require("docsettings"):open(target)
        local Prefs = require("reader.prefs")
        local prefs = Prefs.capture(ui)
        if prefs then Prefs.write(settings, prefs) end
        settings:delSetting("last_xpointer")
        settings:saveSetting("last_percent", ui.rolling:getLastPercent())
        settings:flush()
        local ok, err = require("book.store").touch(target, identity, { chapter_idx = idx })
        if not ok then
            Toast:new{ text = err }:show()
            return
        end
        ui:switchDocument(target)
    end
    if Bionic.chapterOn(identity) then return flip() end
    require("ui.themes.widgets.confirm"):new{
        text = _("这本书的每一章都会词首加粗显示；仿生章里的划线不会保存，原章不变。继续？"),
        ok_text = _("继续"),
        ok_callback = flip,
    }:show()
end

--- 快捷面板入口：读仿生版时切回原书；正在生成时跟随进度；否则打开已有仿生版或生成。
---@param ui table
function Bionic.show(ui)
    local session = require("reader.session").current()
    local identity, fraction = session.identity, session.fraction
    if identity.source.type == "chapter" then return toggleChapter(ui, identity) end
    local meta = readMeta(workDir(identity))
    if meta and ui.document.file == meta.file then
        switchTo(ui, meta.origin, fraction, meta.origin)
        return
    end
    local running = require("workers.tasks").get(taskKey(identity))
    if running then
        require("workers.ui.task_dialog").follow(running)
        return
    end
    local has = meta and meta.origin == ui.document.file
        and require("libs/libkoreader-lfs").attributes(meta.file, "mode") == "file"
    local function generate()
        if ui.document.file:lower():match("%.epub$") then
            start(ui, identity)
            return
        end
        require("ui.themes.widgets.confirm"):new{
            text = _("非 EPUB 格式会导出为新文件，图片不保留；仿生版另存，原书保留不变。继续？"),
            ok_text = _("继续"),
            ok_callback = function() start(ui, identity) end,
        }:show()
    end
    if not has then return generate() end
    require("ui.themes.widgets.sheet"):new{ title = _("仿生阅读"), items = {
        { text = _("打开仿生版"), callback = function() switchTo(ui, meta.file, fraction, meta.origin) end },
        { text = _("重新生成"), callback = generate },
    } }:show()
end

require("utils.extension").add("note.derived_dirs", Bionic.DIR)
require("utils.extension").add("reader.chapter_variant", function(identity, idx, path)
    return require("ui.guard").call("chapter bionic", Bionic.resolveChapter, identity, idx, path)
end)

return Bionic
