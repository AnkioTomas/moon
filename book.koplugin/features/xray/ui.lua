--[[--
X-Ray 阅读 UI：底部分栏主菜单、弹窗详情（主题 TextViewer，带遮罩）、划词补全、后台生成任务。

@module koplugin.book.features.xray.ui
--]]

require("l10n").apply()

local List = require("ui.themes.widgets.list")
local ProgressDialog = require("ui.themes.widgets.progress_dialog")
local TextViewer = require("ui.themes.widgets.text_viewer")
local Toast = require("ui.themes.widgets.toast")
local Text = require("utils.text")
local Kinds = require("features.xray.kinds")
local Setting = require("features.xray.setting")
local XrayDB = require("features.xray.db")
local _ = require("gettext")
local T = require("ffi/util").template

local UI = {}

--- 当前打开的 X-Ray 主菜单（生成成功后刷新列表）。
---@type table|nil
local main_holder

--- 弹一条 3 秒自动消失的提示。
---@param text string
local function info(text)
    Toast:new{ text = text, timeout = 3 }:show()
end

--- 当前阅读会话的书籍身份；没有会话时 nil。
---@return BookIdentity|nil
local function currentIdentity()
    local current = require("reader.session").current()
    return current and current.identity
end

---@param entity table
---@return string[]
local function entityLines(entity)
    local lines = {}
    local kind_label = Kinds.label(entity.kind)
    if kind_label ~= "" then
        lines[#lines + 1] = T(_("类型：%1"), kind_label)
    end
    if entity.aliases and #entity.aliases > 0 then
        lines[#lines + 1] = T(_("别名：%1"), table.concat(entity.aliases, "、"))
    end
    if entity.role and entity.role ~= "" then
        lines[#lines + 1] = T(_("身份：%1"), entity.role)
    end
    if entity.description and entity.description ~= "" then
        if #lines > 0 then
            lines[#lines + 1] = ""
        end
        for line in (entity.description .. "\n"):gmatch("([^\n]*)\n") do
            lines[#lines + 1] = line
        end
    end
    return lines
end

--- 前向声明（定义在下面）：生成完成后重载当前分栏、AI 与网络检查。
local refreshMainTab, ensureReady

--- 删除实体：名字与别名进墓碑，自动预取不再加回；显式重新生成 / 划词补全可再收录。
---@param entity table
local function removeEntity(entity)
    local identity = currentIdentity()
    if not identity then return end
    if not XrayDB.remove(identity.source_id, identity.stable_id, entity) then
        info(_("删除失败"))
        return
    end
    require("features.xray.marks").invalidate()
    refreshMainTab(main_holder)
    info(T(_("已删除：%1"), entity.name))
end

--- 问灵：和书中人物对话。整屏对话窗，每轮把整条对话一起发出去；只在这扇窗里保留，关窗即结束。
--- 发送失败或取消时这一轮不算数，下次打开输入框还是刚才那句话。
---@param entity table 人物实体
local function talk(entity)
    local identity = currentIdentity()
    if not identity then
        info(_("当前书籍没有可用身份"))
        return
    end
    if not ensureReady() then return end
    local messages = { require("features.xray.fetch").persona(require("apps/reader/readerui").instance, identity, entity) }
    local transcript, draft = {}, ""
    local viewer

    local function send(question)
        local chain = { unpack(messages) }
        chain[#chain + 1] = { role = "user", content = question }
        local handle, cancelled
        local loading = ProgressDialog:new{
            title = entity.name,
            text = _("等待回应…"),
            dismissable = false,
            on_cancel = function()
                cancelled = true
                if handle then handle.cancel() end
            end,
        }
        handle = loading:showWhile(require("ai").chat, chain, {
            localize = true, timeout = require("http.timeout").ai(0.5),
        }, function(content, err)
            if cancelled then return end
            loading:close()
            local answer = content and require("features.ai.explain").plain(content) or ""
            if answer == "" then
                info(T(_("问灵失败：%1"), tostring(err or _("未知错误"))))
                return
            end
            chain[#chain + 1] = { role = "assistant", content = answer }
            messages, draft = chain, ""
            transcript[#transcript + 1] = T(_("我：%1"), question)
            transcript[#transcript + 1] = T(_("%1：%2"), entity.name, answer)
            viewer:setContent{ text = table.concat(transcript, "\n\n"), to_end = true }
        end)
    end

    local function ask()
        require("ui.themes.widgets.input"):new{
            title = T(_("对「%1」说"), entity.name),
            fields = { { text = draft, hint = _("想聊点什么？") } },
            ok_text = _("发送"),
            callback = function(question)
                draft = Text.trim(question)
                if draft ~= "" and ensureReady() then send(draft) end
            end,
        }:show()
    end

    viewer = TextViewer:new{
        title = T(_("问灵 · %1"), entity.name),
        text = _("对方只知道你读到这里为止发生的事。对话不会保存，关闭窗口即结束。"),
        -- 误触下滑会丢掉整段对话，只留关闭按钮和返回键。
        swipe_dismiss = "off",
        buttons = { { text = _("说话"), variant = "primary", callback = ask } },
    }
    viewer:show()
    ask()
end

--- 展示已收录实体详情：标题左侧删除，人物的底栏带「问灵」。
---@param entity table
function UI.showEntity(entity)
    local text = table.concat(entityLines(entity), "\n")
    local viewer
    viewer = TextViewer:new{
        title = entity.name,
        text = text ~= "" and text or _("（无内容）"),
        fullscreen = false,
        left_icon = "delete",
        left_callback = function()
            viewer:close()
            require("ui.themes.widgets.confirm"):new{
                text = T(_("删除「%1」？自动识别不会再加回；手动重新生成仍可收录。"), entity.name),
                ok_text = _("删除"),
                ok_callback = function() removeEntity(entity) end,
            }:show()
        end,
        buttons = entity.kind == "character" and {
            { text = _("问灵"), variant = "primary", callback = function() talk(entity) end },
        } or nil,
    }
    viewer:show()
end

--- 事件时间线：每个节点一段，● 标出位置，节点之间用竖线连起来。
---@param event { title: string, nodes: { time: string, description: string, characters: string[], pos: number }[] }
function UI.showEvent(event)
    local lines = {}
    for index, node in ipairs(event.nodes) do
        lines[#lines + 1] = node.time ~= "" and ("● " .. node.time) or string.format("● %d%%", math.floor(node.pos))
        lines[#lines + 1] = "│ " .. node.description
        if #node.characters > 0 then lines[#lines + 1] = "│ " .. table.concat(node.characters, "、") end
        if index < #event.nodes then lines[#lines + 1] = "│" end
    end
    TextViewer:new{ title = event.title, text = table.concat(lines, "\n"), fullscreen = false }:show()
end

--- 未配置 AI 或没联网时提示并拦下操作；离线立即失败，不等联网回调。
---@return boolean 是否可以继续
function ensureReady()
    if not require("ai").isConfigured() then
        info(_("请先在月读设置中配置 AI 服务"))
        return false
    end
    if not require("ui/network/manager"):isConnected() then
        info(_("网络不可用，请先连接 Wi-Fi"))
        return false
    end
    return true
end

--- 事件列表：一行一个事件（按首次出现的位置排序），右侧是节点数，点开看它的时间线。
---@param identity BookIdentity
---@return table[]
local function eventRows(identity)
    local groups, order = {}, {}
    for _idx, node in ipairs(XrayDB.listEvents(identity.source_id, identity.stable_id)) do
        local group = groups[node.title]
        if not group then
            group = { title = node.title, nodes = {} }
            groups[node.title] = group
            order[#order + 1] = group
        end
        group.nodes[#group.nodes + 1] = node
    end
    local items = {}
    for _idx, group in ipairs(order) do
        items[#items + 1] = {
            text = group.title,
            mandatory = T(_("%1 个节点"), #group.nodes),
            keep_open = true,
            callback = function() UI.showEvent(group) end,
        }
    end
    if #items == 0 then
        items[1] = { text = _("暂无事件，阅读或重新生成后会出现在这里"), enabled = false }
    end
    return items
end

---@param tab_id string
---@param identity BookIdentity
---@return table[]
local function rowsForTab(tab_id, identity)
    if tab_id == "event" then return eventRows(identity) end
    local items = {}
    for i, entity in ipairs(XrayDB.list(identity.source_id, identity.stable_id, tab_id)) do
        local subtitle = entity.role or ""
        if subtitle == "" then subtitle = entity.description or "" end
        items[#items + 1] = {
            text = entity.name,
            mandatory = Text.truncateUtf8(subtitle, 40),
            keep_open = true,
            callback = function()
                UI.showEntity(entity)
            end,
        }
    end
    if #items == 0 then
        items[1] = {
            text = _("暂无数据，点左上角重新生成"),
            enabled = false,
        }
    end
    return items
end

--- 生成完成后重载当前分栏，停在原页。
---@param holder table|nil
function refreshMainTab(holder)
    if not holder or not holder.menu then
        return
    end
    holder.menu:setItems(rowsForTab(holder.menu.tabs.active, holder.identity))
end

--- 这本书 X-Ray 实体任务的 key：「按当前位置更新」与「分析全书」共用，同一时间只跑一个。
---@param identity BookIdentity
---@return string
local function taskKey(identity)
    return "xray\0" .. identity.source_id .. "\0" .. identity.stable_id
end

--- 已有同 key 任务就跟随它的进度，返回 true。
---@param key string
---@return boolean
local function followRunning(key)
    local running = require("workers.tasks").get(key)
    if running then require("workers.ui.task_dialog").follow(running) end
    return running ~= nil
end

--- 任务体包一层取字：在任务里把全书正文落到临时文件（可取消），再交给 make(path) 生成的任务体。
--- extract 成功后文件归这里：分析结束或取消时删掉；禁止再 read("*a") 整本回主进程。
---@param ui table ReaderUI
---@param make fun(path: string): fun(report: function, done: function): table|nil
---@return fun(report: function, done: function): table
local function withText(ui, make)
    local doc = ui and ui.document
    return function(report, done)
        -- 同 chapterTask：任务可能断网回 waiting 后才跑，换了书 extract 会读错文档。
        if ui.document ~= doc then
            done({ ok = false, stale = true, err = _("书籍已关闭或更换") })
            return nil
        end
        local inner, path_held
        local function drop()
            if path_held then
                os.remove(path_held)
                path_held = nil
            end
        end
        local outer = require("features.reflow.extract").run(ui, function(path, err)
            if not path then done({ ok = false, err = err }); return end
            path_held = path
            inner = make(path)(report, function(result)
                drop()
                done(result)
            end)
        end, report)
        return { cancel = function()
            outer.cancel()
            if inner then inner.cancel() end
            drop()
        end }
    end
end

---@param identity BookIdentity
---@return string
local function bookTitle(identity)
    local title = Text.trim((identity.book or {}).title)
    return title ~= "" and title or _("X-Ray")
end

--- 强制按当前位置重新生成 X-Ray（后台任务，可取消、可转后台）；完成报三类数量并刷新标记与分栏。
---@param ui table|nil
---@param identity BookIdentity|nil
function UI.refresh(ui, identity)
    identity = identity or currentIdentity()
    if not ui or not identity then
        info(_("当前书籍没有可用身份"))
        return
    end
    local key = taskKey(identity)
    if followRunning(key) or not ensureReady() then return end
    XrayDB.clearRemoved(identity.source_id, identity.stable_id)
    local doc = ui.document
    require("workers.ui.task_dialog").start{
        key = key,
        kind = "ai",
        title = bookTitle(identity),
        restartable = true,
        run = function(report, done)
            -- 断网回 waiting 后换了书就别再跑：comprehensive 读的是当前 document。
            if ui.document ~= doc then
                done({ ok = false, stale = true, err = _("书籍已关闭或更换") })
                return
            end
            report(_("正在重新生成 X-Ray…"))
            return require("features.xray.fetch").comprehensive(ui, identity, function(result, err)
                done({ ok = result ~= nil, data = result, err = err })
            end)
        end,
        on_done = function(result)
            if not result.ok then
                info(T(_("X-Ray 失败：%1"), tostring(result.err or _("未知错误"))))
                return
            end
            local data = result.data
            info(T(_("X-Ray 已更新：人物 %1，地点 %2，专有名词 %3"),
                tostring(#data.characters), tostring(#data.locations), tostring(#data.terms)))
            require("features.xray.marks").invalidate()
            refreshMainTab(main_holder)
        end,
    }
end

--- 分析全书：取字与逐段请求 AI 都在后台任务里（可取消、可转后台）；
--- 这本书已有 X-Ray 任务就只跟随它的进度；上次没分析完的从断点接着来（游标见 features.xray.db）。
---@param ui table ReaderUI
---@param identity BookIdentity
function UI.scanBook(ui, identity)
    local key = taskKey(identity)
    if followRunning(key) or not ensureReady() then return end
    local function start()
        XrayDB.clearRemoved(identity.source_id, identity.stable_id)
        require("workers.ui.task_dialog").start{
            key = key,
            kind = "ai",
            title = bookTitle(identity),
            restartable = true,
            run = withText(ui, function(path) return require("features.xray.fetch").scanBook(identity, path) end),
            retryable = function(result) return not (result and result.stale) end,
            on_done = function(result)
                if not result.ok then
                    -- 中途段已落库时 progressed 为真：强调续跑，别说成「整次失败」。
                    local err = tostring(result.err or _("未知错误")):match("[^\n]*")
                    info(result.progressed
                        and T(_("X-Ray 已保存部分结果（%1）。再次分析会从断点继续"), err)
                        or T(_("X-Ray 全书分析中断：%1。再次分析会从断点继续"), err))
                    return
                end
                info(_("X-Ray 全书分析完成"))
                refreshMainTab(main_holder)
            end,
        }
    end
    local resume = require("features.xray.fetch").scanProgress(identity)
    require("ui.themes.widgets.confirm"):new{
        text = resume and T(_("上次全书分析进行到第 %1 / %2 段，继续从断点分析？"), resume.done, resume.total)
            or _("逐段读取全书，由 AI 一次性提取所有人物、地点和专有名词，结果包含剧透。书越长请求越多、耗时越久，可转到后台运行。继续？"),
        ok_text = _("继续"),
        ok_callback = start,
    }:show()
end

--- 重置此书 X-Ray；确认回调里检查任务，避免等待确认时扫描被唤醒并写回数据。
---@param ui table|nil
---@param identity BookIdentity|nil
function UI.resetBook(ui, identity)
    identity = identity or currentIdentity()
    if not identity then
        info(_("当前书籍没有可用身份"))
        return
    end
    require("ui.themes.widgets.confirm"):new{
        text = _("重置此书 X-Ray？将清空已收录的人物 / 地点 / 专有名词、删除记录与分析进度，之后需重新生成。"),
        ok_text = _("重置"),
        ok_callback = function()
            if require("workers.tasks").get(taskKey(identity)) then
                info(_("本书 X-Ray 正在生成，请先取消或等待完成"))
                return
            end
            if not XrayDB.reset(identity.source_id, identity.stable_id) then
                info(_("重置失败"))
                return
            end
            require("features.xray.marks").invalidate()
            refreshMainTab(main_holder)
            info(_("已重置此书 X-Ray"))
        end,
    }:show()
end

--- 本章（可选含下一章）里还没识别过的章：{ idx, start_page, end_page }[]。没有目录的书只有「整本」一份，章号记 0。
--- 只查目录与库判重（毫秒级），取字推迟到任务里时间片分批跑；章起止页在此拍快照，翻页不影响在跑的章。
---@param ui table ReaderUI
---@param identity BookIdentity
---@param with_next boolean
---@param force boolean|nil 已识别过的也重做
---@return { idx: integer, start_page: integer, end_page: integer }[]
local function chapterJobs(ui, identity, with_next, force)
    local Session = require("reader.session")
    local snapshot = Session.current()
    local idx = Session.chapterIndex()
    local jobs = {}
    for offset = 0, with_next and 1 or 0 do
        local chapter = idx and idx + offset or (offset == 0 and 0 or nil)
        if chapter and (force or not XrayDB.chapterDone(identity.source_id, identity.stable_id, chapter)) then
            local start_page, end_page = require("reader.context").chapterRange(ui, snapshot and snapshot.page or 0, offset)
            if start_page then jobs[#jobs + 1] = { idx = chapter, start_page = start_page, end_page = end_page } end
        end
    end
    return jobs
end

--- 逐章识别的任务（ai 类，可重跑：做完的章记在 xray_chapter，重跑跳过）。
--- 每章先在主线程时间片分批取字（批间让出输入，不挡翻页刷屏），取到再交 AI；
--- 取不到字的章跳过，全部取不到按失败处理（可重试）。句柄始终指向当前阶段。
--- ReaderUI 是复用实例：入队时拍下 document，任务排队 / 断网回 waiting 期间换了书，
--- 旧页码区间会读到新书的正文并按旧身份落库——每章开跑前比对，不一致即止（不重试，重开书会重新入队）。
---@param ui table ReaderUI
---@param identity BookIdentity
---@param jobs { idx: integer, start_page: integer, end_page: integer }[]
---@param on_done fun(result: table)
---@return table
local function chapterTask(ui, identity, jobs, on_done)
    local finished = {}
    local doc = ui and ui.document
    return {
        key = taskKey(identity),
        kind = "ai",
        title = bookTitle(identity),
        restartable = true,
        retryable = function(result) return not (result and result.stale) end,
        run = function(report, done)
            local position, handle, marked = 0, nil, 0
            local function nextJob()
                position = position + 1
                while jobs[position] and finished[jobs[position].idx] do position = position + 1 end
                local job = jobs[position]
                if not job then
                    done({ ok = marked > 0, err = marked > 0 and nil or _("取不到本章正文") })
                    return
                end
                if ui.document ~= doc then
                    -- 已完成的章落库了就算成功，剩下的等重开书再预取；一章没做则失败且不重试。
                    if marked > 0 then
                        done({ ok = true })
                    else
                        done({ ok = false, stale = true, err = _("书籍已关闭或更换") })
                    end
                    return
                end
                report(_("正在识别章节人物"), position - 1, #jobs)
                handle = require("reader.context").chapterTextAsync(ui, job.start_page, job.end_page, function(text)
                    if not text then nextJob(); return end
                    handle = require("features.xray.fetch").chapter(identity, text, function(result, err)
                        if not result then done({ ok = false, err = err }); return end
                        XrayDB.markChapter(identity.source_id, identity.stable_id, job.idx)
                        finished[job.idx] = true
                        marked = marked + 1
                        require("features.xray.marks").invalidate()
                        refreshMainTab(main_holder)
                        nextJob()
                    end)
                end)
            end
            nextJob()
            return { cancel = function() if handle then handle.cancel() end end }
        end,
        on_done = on_done,
    }
end

--- 识别本章（前台任务：进度窗，可转后台）。
---@param ui table ReaderUI
---@param identity BookIdentity|nil
function UI.chapter(ui, identity)
    identity = identity or currentIdentity()
    if not ui or not identity then
        info(_("当前书籍没有可用身份"))
        return
    end
    local key = taskKey(identity)
    if followRunning(key) or not ensureReady() then return end
    local jobs = chapterJobs(ui, identity, false, true)
    if #jobs == 0 then
        info(_("取不到本章正文"))
        return
    end
    XrayDB.clearRemoved(identity.source_id, identity.stable_id)
    require("workers.ui.task_dialog").start(chapterTask(ui, identity, jobs, function(result)
        if result.ok then
            info(_("本章 X-Ray 已更新"))
        else
            info(T(_("X-Ray 失败：%1"), tostring(result.err or _("未知错误")):match("[^\n]*")))
        end
    end))
end

--- 自动预取本章（with_next 时连下一章）的人物（翻页时由 init 的挂点调用）：
--- 同步阶段只查目录与库判重（毫秒级），取字推迟到任务里时间片分批跑，不挡翻页刷屏。
--- 没网、没配 AI、同本书已有任务时返回 false（调用方下次翻页再试）；已入队（或无事可做）返回 true。
---@param ui table ReaderUI
---@param with_next boolean
---@return boolean
function UI.prefetch(ui, with_next)
    local identity = currentIdentity()
    if not identity then return true end
    if not require("ai").isConfigured() or not require("ui/network/manager"):isConnected()
        or require("workers.tasks").get(taskKey(identity)) then
        return false
    end
    if not ui or not ui.document then return true end
    local jobs = chapterJobs(ui, identity, with_next)
    if #jobs > 0 then
        require("workers.tasks").enqueue(chapterTask(ui, identity, jobs, function() end))
    end
    return true
end

--- 打开 X-Ray 主菜单（底部分栏，左上角重新生成）。
---@param ui table|nil
---@param initial_tab string|nil
function UI.openMain(ui, initial_tab)
    local identity = currentIdentity()
    if not ui or not identity then
        info(_("当前书籍没有可用身份"))
        return
    end
    local tabs = {}
    for _idx, kind in ipairs(Kinds) do
        if kind.id ~= "event" or Setting.eventsEnabled() then tabs[#tabs + 1] = kind end
    end
    initial_tab = initial_tab or "character"
    if initial_tab == "event" and not Setting.eventsEnabled() then initial_tab = "character" end
    local holder = { identity = identity }
    main_holder = holder
    holder.menu = List:new{
        title = _("X-Ray"),
        subtitle = Kinds.label(initial_tab),
        items = rowsForTab(initial_tab, identity),
        left_icon = "sync",
        left_callback = function()
            require("ui.themes.widgets.sheet"):new{ title = _("X-Ray"), items = {
                { text = _("识别本章人物"), callback = function() UI.chapter(ui, identity) end },
                { text = _("按当前位置更新"), callback = function() UI.refresh(ui, identity) end },
                { text = _("分析全书（含剧透）"), callback = function() UI.scanBook(ui, identity) end },
                { text = _("重置此书 X-Ray"), callback = function() UI.resetBook(ui, identity) end },
            } }:show()
        end,
        tabs = { tabs = tabs, active = initial_tab, on_tab = function(tab_id)
            holder.menu.subtitle = Kinds.label(tab_id)
            return rowsForTab(tab_id, identity)
        end },
        close_callback = function()
            if main_holder == holder then
                main_holder = nil
            end
        end,
    }
    holder.menu:show()
end

--- 选词查询 / 补全实体（划词菜单入口，不在 X-Ray 主菜单）。
---@param ui table|nil
---@param word string|nil
function UI.lookup(ui, word)
    local identity = currentIdentity()
    if not ui or not identity then
        info(_("当前书籍没有可用身份"))
        return
    end
    word = Text.trim(word)
    if word == "" then
        return
    end
    local Fetch = require("features.xray.fetch")
    -- 已收录的直接出详情：离线、未配置 AI 也能查。
    local hit = Fetch.findLocal(identity, word)
    if hit then
        UI.showEntity(hit)
        return
    end
    if not ensureReady() then return end
    local handle, cancelled
    local loading = ProgressDialog:new{
        title = word,
        text = _("X-Ray 查询中…"),
        dismissable = false,
        on_cancel = function()
            cancelled = true
            if handle then handle.cancel() end
        end,
    }
    loading:show()
    handle = Fetch.lookupWord(ui, identity, word, function(entity, err)
        if cancelled then return end
        loading:close()
        if not entity then
            info(T(_("未找到：%1"), tostring(err or word)))
            return
        end
        UI.showEntity(entity)
        require("features.xray.marks").invalidate()
    end)
end

return UI
