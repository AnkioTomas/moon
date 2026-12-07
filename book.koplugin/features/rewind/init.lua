--[[--
年度回顾：全屏故事卡 + AI 年度关键词提炼 + 海报截图分享。

入口仅在设置「设备」组（插件市场下方）。打开直接展示故事卡，不阻塞。

@module koplugin.book.features.rewind
--]]

require("l10n").apply()

local _ = require("gettext")
local T = require("ffi/util").template

local Rewind = {}

local KEYWORD_SYSTEM = [[你是月读的年度阅读报告主编。根据用户这一年的真实阅读数据、书单与作者，提炼一个有画面感、不落俗套的年度关键词并写出解释。
要求：
- 只输出 JSON：{"word":"...","note":"..."}
- word：2~4 个汉字的年度关键词，尽量结合用户读过的题材/书名气质与阅读习惯（避开空洞套话）
- note：2 句话、65 字以内，自然有温度，可点出 1~2 本真实书名或阅读习惯，禁止编造未给的数字与书名
- 不要 Markdown、不要序号、不要引号包裹 word]]

---@param year_data table
---@return string
local function buildFacts(year_data)
    local facts = {
        T(_("年份：%1"), year_data.year),
        T(_("总时长：%1"), year_data.total_text or ""),
        T(_("读过：%1 本，读完：%2 本，有阅读天数：%3 天"),
            year_data.book_count or 0, #(year_data.finished or {}), year_data.active_days or 0),
    }
    if (year_data.streak or 0) >= 2 then
        facts[#facts + 1] = T(_("最长连续：%1 天"), year_data.streak)
    end
    if (year_data.pages_per_hour or 0) > 0 then
        facts[#facts + 1] = T(_("总页数：%1 页，均速约 %2 页/小时"), year_data.total_pages or 0, year_data.pages_per_hour)
    end
    if year_data.books and #year_data.books > 0 then
        local titles = {}
        for i = 1, math.min(6, #year_data.books) do
            local b = year_data.books[i]
            local name = (type(b.title) == "string" and b.title ~= "") and b.title or tostring(b.stable_id or "")
            if type(b.authors) == "string" and b.authors ~= "" then
                titles[#titles + 1] = name .. "（" .. b.authors .. "）"
            else
                titles[#titles + 1] = name
            end
        end
        facts[#facts + 1] = T(_("读得最久的书：%1"), table.concat(titles, "、"))
    end
    if year_data.top_authors and #year_data.top_authors > 0 then
        local names = {}
        for i = 1, math.min(4, #year_data.top_authors) do
            names[#names + 1] = year_data.top_authors[i].name
        end
        facts[#facts + 1] = T(_("最常读作者：%1"), table.concat(names, "、"))
    end
    return table.concat(facts, "\n")
end

---@param res table|nil
---@return { word: string, note: string }|nil
function Rewind.parseKeyword(res)
    if type(res) ~= "table" then return nil end
    local word = type(res.word) == "string" and res.word:match("^%s*(.-)%s*$") or ""
    local note = type(res.note) == "string" and res.note:match("^%s*(.-)%s*$") or ""
    if word == "" or note == "" then return nil end
    return { word = word, note = note }
end

--- 打开年度回顾（可选年份），立即展示卡片不阻塞。
---@param year number|nil
function Rewind.open(year)
    local Cards = require("features.rewind.cards")
    local UI = require("features.rewind.ui")
    UI.open(Cards.load(nil, year))
end

--- 静默异步请求 AI 关键词（不弹任务窗，返回可取消句柄）；cb({ word, note }|nil, err)。
---@param year_data table
---@param cb fun(kw: { word: string, note: string }|nil, err: any)
---@return table|nil handle
function Rewind.fetchKeyword(year_data, cb)
    return require("ai").jsonExtract({
        { role = "system", content = KEYWORD_SYSTEM },
        { role = "user", content = buildFacts(year_data) },
    }, {
        localize = true,
        max_tokens = 300,
        timeout = require("http.timeout").ai(1),
    }, function(result, err)
        local kw = Rewind.parseKeyword(result)
        if not kw then
            cb(nil, err or _("AI 没有返回有效关键词"))
            return
        end
        cb(kw, nil)
    end)
end

--- 按需用 AI 提炼年度关键词 + 解释；结束后 cb({ word, note }|nil)。
---@param year_data table
---@param cb fun(kw: { word: string, note: string }|nil)
function Rewind.aiKeyword(year_data, cb)
    if not require("ai").isConfigured() then
        require("ui.themes.widgets.toast"):new{
            text = _("请先在月读设置中配置 AI 服务"),
            timeout = 3,
        }:show()
        cb(nil)
        return
    end
    if not require("ui/network/manager"):isConnected() then
        require("ui.themes.widgets.toast"):new{
            text = _("AI 提炼关键词需联网"),
            timeout = 3,
        }:show()
        cb(nil)
        return
    end

    require("workers.ui.task_dialog").start{
        key = "rewind_kw_" .. tostring(year_data.year),
        kind = "ai",
        title = _("提炼年度关键词"),
        restartable = true,
        run = function(_report, done)
            return Rewind.fetchKeyword(year_data, function(kw, err)
                if not kw then
                    done({ ok = false, err = err })
                    return
                end
                done({ ok = true, kw = kw })
            end)
        end,
        on_done = function(result)
            if result and result.ok and result.kw then
                cb(result.kw)
                return
            end
            if result and result.err then
                require("ui.themes.widgets.toast"):new{
                    text = T(_("关键词生成失败：%1"), tostring(result.err)),
                    timeout = 3,
                }:show()
            end
            cb(nil)
        end,
    }
end

return Rewind
