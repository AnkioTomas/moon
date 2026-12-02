--[[--
下一章提前排进 crengine 缓存。

切章走 switchDocument，时间几乎全在 crengine 解析加排版。缓存能跳过这两步，
但引擎只在文件大于 65536 字节时才查找缓存，章节 HTML 通常更小，所以先在文件尾
补一段 HTML 注释（不参与排版）。

排版在 fork 出的子进程里做，用当前已打开文档的字体、样式和边距，这样缓存哈希
和接下来那次打开一致。子进程在排完之前不写缓存索引，避免和正在读的这本书抢
cr3cache.inx；切到这一章时才让它落盘，父进程等它退出再打开。

@module koplugin.book.reader.session.cre_cache
--]]

local CACHE_MIN = 65537
local TEMP_MARK = "<!--moon:temp-->"

local CreCache = {}

local state
local job
local parent_pid

local function sharedState()
    if state then return state end
    local ffi = require("ffi")
    local bit = require("bit")
    local bytes = 3 * ffi.sizeof("uint32_t")
    local mapped = ffi.C.mmap(nil, bytes,
        bit.bor(ffi.C.PROT_READ, ffi.C.PROT_WRITE),
        bit.bor(ffi.C.MAP_SHARED, ffi.C.MAP_ANONYMOUS), -1, 0)
    if mapped == nil or mapped == ffi.cast("void*", -1) then return nil end
    state = ffi.cast("uint32_t*", mapped)
    parent_pid = ffi.C.getpid()
    return state
end

--- 把 HTML 补到引擎肯查找缓存的大小。已够大、临时章、不是 HTML 时不动。
--- 注释只含空格，不出现 `--`。
---@param path string
---@return integer|nil size 补完后的字节数；不该处理或写失败时 nil
function CreCache.ensureSize(path)
    if type(path) ~= "string" or not path:match("%.html$") then return nil end
    local file = io.open(path, "rb")
    if not file then return nil end
    local head = file:read(64) or ""
    local size = file:seek("end")
    file:close()
    if type(size) ~= "number" or head:find(TEMP_MARK, 1, true) then return nil end
    if size >= CACHE_MIN then return size end
    local extra = CACHE_MIN - size
    if extra < 8 then extra = 8 end
    local out = io.open(path, "ab")
    if not out then return nil end
    local ok = out:write("<!--", string.rep(" ", extra - 7), "-->")
    out:close()
    if not ok then return nil end
    return size + extra
end

local function resetState()
    if not state then return end
    state[0], state[1], state[2] = 0, 0, 0
end

--- 丢掉还在排的下一章，不写缓存。
function CreCache.stop()
    local current = job
    job = nil
    if not current then return end
    resetState()
    local ffiutil = require("ffi/util")
    ffiutil.terminateSubProcess(current.pid)
    ffiutil.isSubProcessDone(current.pid, true)
end

--- 当前阅读器的字体和样式已经套上之后调用。path 必须是接下来要打开的那份 HTML。
---@param ui table
---@param path string
function CreCache.warm(ui, path)
    if type(path) ~= "string" or path == "" then return end
    if job and job.path == path then return end
    local document = ui and ui.document
    if not document or not document._document or (document.info and document.info.has_pages) then
        return
    end
    if document.file == path then return end
    if not CreCache.ensureSize(path) then return end
    local slot = sharedState()
    if not slot then return end
    CreCache.stop()
    resetState()
    local ffiutil = require("ffi/util")
    local ffi = require("ffi")
    local pid = ffiutil.runInSubProcess(function(my_pid)
        -- 新开一个视图。拆掉当前这份会在析构里把正在读的书的缓存写回磁盘。
        local newdoc = require("document/credocument"):new{ file = path }
        newdoc:setupDefaultView()
        local previous = ui.document
        ui.document = newdoc
        local applied, apply_err = pcall(function()
            if ui.typeset then ui.typeset:onReadSettings(ui.doc_settings) end
            if ui.font then ui.font:onReadSettings(ui.doc_settings) end
            if ui.typography then ui.typography:onReadSettings(ui.doc_settings) end
            if ui.rolling then ui.rolling:onReadSettings(ui.doc_settings) end
        end)
        ui.document = previous
        if not applied then
            error(apply_err)
        end
        local old_view = previous._document
        local view = newdoc._document
        local function copyInt(name)
            view:setIntProperty(name, old_view:getIntProperty(name))
        end
        copyInt("window.status.title")
        copyInt("window.status.author")
        copyInt("window.status.clock")
        copyInt("window.status.pos.page.number")
        copyInt("window.status.pos.page.count")
        copyInt("crengine.page.header.chapter.marks")
        copyInt("window.status.battery")
        copyInt("window.status.battery.percent")
        copyInt("window.status.pos.percent")
        if ui.view and ui.view.view_mode then
            newdoc:setViewMode(ui.view.view_mode)
        end
        local status = previous.configurable and previous.configurable.status_line
        if status ~= nil then newdoc:setStatusLineProp(status) end
        newdoc:setCallback(nil)
        -- 排版期间不建缓存文件。切章的父进程还开着另一份缓存索引。
        view:setIntProperty("crengine.cache.filesize.min", 0x40000000)
        if not newdoc:loadDocument() then return end
        view:renderDocument()
        slot[1] = 1
        while slot[2] == 0 do
            if slot[0] ~= 0 and slot[0] ~= my_pid then return end
            if ffi.C.getppid() ~= parent_pid then return end
            ffiutil.usleep(200000)
        end
        view:setIntProperty("crengine.cache.filesize.min", 65536)
        view:renderDocument()
        view:close()
    end)
    if not pid or pid == 0 or pid == false then
        require("utils.log").warn("chapter cache warm fork failed", path)
        return
    end
    slot[0] = pid
    job = { pid = pid, path = path }
    require("utils.log").info("chapter cache warm", path)
end

local FINISH_WAIT_MS = 2000

--- 马上要打开 path。预排的是别的章、或还没排完就丢掉（等它排完等于把切章卡死在主线程）；
--- 排完了只差落盘，就让它落盘并限时等它退出，超时强杀，缓存没写成只是退回正常解析。
---@param path string
function CreCache.finish(path)
    local current = job
    if not current then return end
    if current.path ~= path or not state or state[1] == 0 then
        CreCache.stop()
        return
    end
    job = nil
    state[2] = 1
    local ffiutil = require("ffi/util")
    local waited = 0
    while not ffiutil.isSubProcessDone(current.pid) and waited < FINISH_WAIT_MS do
        ffiutil.usleep(10000)
        waited = waited + 10
    end
    if waited >= FINISH_WAIT_MS then
        require("utils.log").warn("chapter cache finish timeout", path)
        ffiutil.terminateSubProcess(current.pid)
        ffiutil.isSubProcessDone(current.pid, true)
    end
    resetState()
end

return CreCache
