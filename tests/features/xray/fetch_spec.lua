--[[-- features.xray.fetch：mock AI.jsonExtract，校验初始化/增量两条路径与合并落库。 --]]

local Assert = require("support.assert")
local Json = require("support.json_stub")

package.preload["utils.json"] = function()
    return { decode = Json.decode, encode = Json.encode }
end

local entity_rows = {}
local scan_cursor
local event_rows = {}
package.preload["features.xray.db"] = function()
    return {
        listEvents = function() return event_rows end,
        addEvents = function(_source_id, _stable_id, events)
            for _idx, event in ipairs(events) do event_rows[#event_rows + 1] = event end
            return true
        end,
        scanCursor = function() return scan_cursor end,
        saveScanCursor = function(source_id, stable_id, digest, done, total)
            scan_cursor = { digest = digest, done = done, total = total }
            return true
        end,
        clearScanCursor = function() scan_cursor = nil; return true end,
        list = function(source_id, stable_id, kind)
            local out = {}
            for index, row in ipairs(entity_rows) do
                if not kind or row.kind == kind then
                    out[#out + 1] = row
                end
            end
            return out
        end,
        removedSet = function() return {} end,
        restore = function() end,
        chapterDone = function() return false end,
        markChapter = function() end,
        replace = function(source_id, stable_id, entities)
            entity_rows = {}
            for index, entity in ipairs(entities) do
                entity_rows[#entity_rows + 1] = entity
            end
            return true
        end,
    }
end
local prior_limits = {}
package.preload["reader.context"] = function()
    return {
        forAnalysis = function(ui, prior_limit)
            prior_limits[#prior_limits + 1] = prior_limit or "default"
            return {
                current_page = "Mina at Whitby saw Dracula",
                prior_text = "prior",
                page = 5,
            }
        end,
        currentPage = function() return 5 end,
    }
end
local chapter_idx
package.preload["reader.session"] = function()
    return {
        current = function() return { percent = 42 } end,
        chapterIndex = function() return chapter_idx end,
    }
end

--- 每次调用按顺序吐一个预设响应，并记下 prompt。
local replies, prompts = {}, {}
local recap, recap_asked
package.preload["ai"] = function()
    return {
        isConfigured = function() return true end,
        priorSummaries = function(ident, idx, chapters)
            recap_asked = { identity = ident, idx = idx, chapters = chapters }
            return recap
        end,
        jsonExtract = function(messages, opts, cb)
            prompts[#prompts + 1] = messages[2].content
            cb(table.remove(replies, 1))
        end,
    }
end

local full_reply = {
    known = true,
    characters = {
        { name = "Mina", aliases = { "Mina Harker" }, role = "heroine", description = "brave" },
        { name = "Van Helsing", aliases = {}, role = "doctor", description = "hunter" },
    },
    locations = { { name = "Whitby", description = "town" } },
    terms = { { name = "Dracula", aliases = {}, description = "title" } },
}

local Fetch = require("features.xray.fetch")
local identity = {
    source_id = "moon", stable_id = "book",
    book = { title = "Dracula", authors = "Stoker", intro = "A vampire novel." },
}

--- 重置库与 AI 队列后跑一次综合拉取。
local function run(rows, queued, ident, force)
    entity_rows, replies, prompts = rows, queued, {}
    local result, failure
    Fetch.comprehensive({}, ident or identity, function(value, err)
        result, failure = value, err
    end)
    return result, failure
end

-- 初始化：库空时也只按当前位置的正文识别，并做 grounding（不凭知识库编造）
local result, failure = run({}, {
    { characters = { { name = "Mina", aliases = { "Mina Harker" } }, { name = "Imaginary", aliases = {} } },
      locations = {}, terms = {} },
})
Assert.is_nil(failure)
Assert.len(prompts, 1)
Assert.matches(prompts[1], "CURRENT PAGE")
Assert.is_nil(prompts[1]:find("已有知识", 1, true))
Assert.eq(#result.characters, 1)
Assert.eq(result.characters[1].name, "Mina")

-- 事件：落库时带位置，标题截断、无标题丢弃；已收录事件标题出现在下一次提示词里
event_rows = {}
require("utils.settings").get("features.xray").book_xray_events = true
result, failure = run({}, {
    { characters = {}, locations = {}, terms = {}, events = {
        { title = "Mina meets Helsing", description = "node-detail-xyz", characters = { "Mina", "Van Helsing" } },
        { title = "", description = "no title" },
    } },
})
Assert.is_nil(failure)
Assert.len(event_rows, 1)
Assert.eq(event_rows[1].title, "Mina meets Helsing")
Assert.eq(event_rows[1].characters[2], "Van Helsing")
Assert.is_true(event_rows[1].pos >= 1)
run({}, { { characters = {}, locations = {}, terms = {} } })
Assert.matches(prompts[1], "EXISTING EVENTS")
Assert.matches(prompts[1], "%- Mina meets Helsing")
Assert.matches(prompts[1], "最近：node%-detail%-xyz")

-- 事件默认关：提示词不带事件，也不落库
require("utils.settings").get("features.xray").book_xray_events = false
event_rows = {}
run({}, { { characters = {}, locations = {}, terms = {}, events = { { title = "T", description = "d" } } } })
Assert.is_nil(prompts[1]:find("EVENTS", 1, true))
Assert.is_nil(prompts[1]:find('"events"', 1, true))
Assert.len(event_rows, 0)

-- 模型漏掉 aliases：不能抛错
result, failure = run({}, { { characters = { { name = "Mina" } }, locations = {}, terms = {} } })
Assert.is_nil(failure)
Assert.eq(result.characters[1].name, "Mina")

-- 没有书名：直接走章节上下文
result, failure = run({}, { full_reply }, { source_id = "moon", stable_id = "x", book = {} })
Assert.is_nil(failure)
Assert.len(prompts, 1)
Assert.matches(prompts[1], "CURRENT PAGE")
Assert.matches(prompts[1], "阅读进度：约 42%%")
Assert.eq(#result.characters, 1)

-- 已有数据 + force：章节增量，合并旧实体并丢弃未 grounding 的名字
prior_limits = {}
result, failure = run({
    { kind = "character", name = "Old", aliases = {}, role = "", description = "老管家", updated_at = 1 },
}, {
    { characters = { { name = "Mina", aliases = {} }, { name = "Imaginary", aliases = {} } },
      locations = {}, terms = {} },
})
Assert.is_nil(failure)
Assert.len(prompts, 1)
Assert.matches(prompts[1], "EXISTING ENTITIES:\n人物：\n%- Old — 老管家")
Assert.matches(prompts[1], "把正文中的写法原样加入 aliases")
Assert.matches(prompts[1], "以 EXISTING 中的原描述为基础")
Assert.eq(prior_limits[1], "default", "刷新用章节全量前文")
local names = {}
for index, row in ipairs(result.characters) do names[row.name] = true end
Assert.is_true(names.Old)
Assert.is_true(names.Mina)
Assert.is_nil(names.Imaginary)

-- 没有前文摘要：提示词不带 STORY SO FAR（与原来一致）
Assert.is_nil(prompts[1]:find("STORY SO FAR", 1, true))

-- 有前文摘要：增量与划词提示词末尾带上，按当前章取最多 5 章
chapter_idx, recap = 7, "第六章\n伯爵来到了惠特比。"
run({ { kind = "character", name = "Old", aliases = {}, role = "", description = "", updated_at = 1 } }, {
    { characters = {}, locations = {}, terms = {} },
})
Assert.matches(prompts[1], "STORY SO FAR")
Assert.matches(prompts[1], "伯爵来到了惠特比。$")
Assert.eq(recap_asked.identity, identity)
Assert.eq(recap_asked.idx, 7)
Assert.eq(recap_asked.chapters, 5)
entity_rows, prompts = {}, {}
replies = { { is_valid = true, type = "character", item = { name = "Mina", aliases = {}, description = "x" } } }
Fetch.lookupWord({}, identity, "Mina", function() end)
Assert.matches(prompts[1], "伯爵来到了惠特比。$")
chapter_idx, recap = nil, nil

-- 划词：只取小段前文
entity_rows, prompts, prior_limits = {}, {}, {}
replies = { { is_valid = true, type = "character", item = { name = "Mina", aliases = {}, description = "x" } } }
local looked
Fetch.lookupWord({}, identity, "Mina", function(item) looked = item end)
Assert.eq(looked.name, "Mina")
Assert.eq(prior_limits[1], 2000)
Assert.matches(prompts[1], "全书中的整体描述")

-- 只查本地：名字、别名都认，不分大小写；没收录返回 nil，不请求 AI
entity_rows, prompts = {
    { kind = "character", name = "Mina", aliases = { "Mina Harker" } },
}, {}
Assert.eq(Fetch.findLocal(identity, " mina harker ").name, "Mina")
Assert.eq(Fetch.findLocal(identity, "MINA").name, "Mina")
Assert.is_nil(Fetch.findLocal(identity, "Lucy"))
Assert.len(prompts, 0)

-- AI 失败：不回落，直接报错
result, failure = run({}, {})
Assert.is_nil(result)
Assert.len(prompts, 1)

-- 分段：优先在换行处断开；没有合适换行时不切断 UTF-8 字符
local parts = Fetch.chunks("aaaa\nbbbb\ncc", 6)
Assert.eq(parts[1], "aaaa")
Assert.eq(parts[2], "bbbb")
Assert.eq(parts[3], "cc")
local utf_parts = Fetch.chunks("一二三四", 7)
Assert.eq(utf_parts[1], "一二")
Assert.eq(utf_parts[2], "三四")
local sentence_parts = Fetch.chunks("一二三。四五六七八九", 12)
Assert.eq(sentence_parts[1], "一二三。", "无换行的长段落在句末断开，不切断词")
Assert.eq(sentence_parts[2], "四五六七")
Assert.eq(sentence_parts[3], "八九")
Assert.len(Fetch.chunks("", 8), 0)
Assert.len(Fetch.chunks("  \n  ", 8), 0)

-- 文件分段与内存分段结果一致（只记区间，不把全书拼进字符串）
local function writeTemp(body)
    local path = os.tmpname()
    local f = assert(io.open(path, "wb"))
    f:write(body)
    f:close()
    return path
end
local sample = "aaaa\nbbbb\ncc"
local sample_path = writeTemp(sample)
local bounds, byte_len = Fetch.chunkBounds(sample_path, 6)
Assert.eq(byte_len, #sample)
Assert.len(bounds, 3)
local from_file = {}
for _idx, bound in ipairs(bounds) do
    local f = assert(io.open(sample_path, "rb"))
    f:seek("set", bound.from - 1)
    from_file[#from_file + 1] = (f:read(bound.to - bound.from + 1) or ""):match("^%s*(.-)%s*$")
    f:close()
end
Assert.eq(from_file[1], parts[1])
Assert.eq(from_file[2], parts[2])
Assert.eq(from_file[3], parts[3])
os.remove(sample_path)

-- 全书分析：逐段请求、每段落库；只带本段提到的已收录实体；失败后重跑从断点续
local invalidated = 0
package.loaded["features.xray.marks"] = { invalidate = function() invalidated = invalidated + 1 end }
local chunk_a = string.rep("x", 10000) .. " Mina at Whitby"
local chunk_b = string.rep("y", 10000) .. " Lucy met Mina"
local book_path = writeTemp(chunk_a .. "\n" .. chunk_b)
entity_rows, prompts = {
    { kind = "character", name = "Old", aliases = {}, role = "", description = "老管家", updated_at = 1 },
}, {}
replies = {
    { characters = { { name = "Mina", aliases = {} }, { name = "Ghost", aliases = {} } }, locations = {}, terms = {} },
}
local scan = Fetch.scanBook(identity, book_path)
local reports = {}
---@type { ok: boolean, err: any, progressed: boolean|nil }
local outcome
local function attempt()
    outcome = nil
    scan(function(text, count, total) reports[#reports + 1] = { text, count, total } end,
        function(res) outcome = res end)
end
attempt()
Assert.eq(outcome.ok, false, "第二段没回复，本次尝试失败")
Assert.is_true(outcome.progressed, "做完了一段：这次失败不计入重试次数")
Assert.eq(invalidated, 1, "页内标记只在尝试结束时刷新一次")
Assert.eq(scan_cursor.done, 1, "游标落库：第一段已完成")
Assert.eq(scan_cursor.total, 2)
Assert.eq(Fetch.scanProgress(identity).done, 1)
Assert.len(prompts, 3, "第二段失败后就地再试一次")
Assert.is_nil(prompts[1]:find("Old", 1, true), "本段没提到的实体不进提示词")
Assert.matches(prompts[2], "%- Mina")
Assert.eq(reports[1][2], 0)
Assert.eq(reports[1][3], 2)
local names_after = {}
for _idx, row in ipairs(entity_rows) do names_after[row.name] = true end
Assert.is_true(names_after.Old)
Assert.is_true(names_after.Mina)
Assert.is_nil(names_after.Ghost, "未在本段出现的名字丢弃")

-- 没推进的失败照常计入重试次数
prompts = {}
attempt()
Assert.eq(outcome.ok, false)
Assert.is_true(not outcome.progressed)

-- 下次重新点「分析全书」：新建的任务体按游标从第二段开始
prompts = {}
scan = Fetch.scanBook(identity, book_path)
-- 输出被截断时后面的段缺失（nil），只处理有的部分
replies = { { characters = { { name = "Lucy", aliases = {} } } } }
attempt()
Assert.eq(outcome.ok, true)
Assert.is_nil(scan_cursor, "全部完成删游标")
Assert.is_nil(Fetch.scanProgress(identity))
Assert.len(prompts, 1, "重跑只请求没做完的段")
Assert.matches(prompts[1], "Lucy met Mina")
Assert.eq(reports[#reports][2], 2)
names_after = {}
for _idx, row in ipairs(entity_rows) do names_after[row.name] = true end
Assert.is_true(names_after.Lucy)
os.remove(book_path)

-- 识别档位：节约不带摘要与前文、上限收紧；高质量放宽
local xray_conf = require("utils.settings").get("features.xray")
local function runQuality(q)
    xray_conf.book_xray_quality = q
    chapter_idx, recap, recap_asked = 7, "第六章\n伯爵来到了惠特比。", nil
    run({ { kind = "character", name = "Mina", aliases = {}, description = "x" } }, { { characters = {}, locations = {}, terms = {} } })
end
runQuality("save")
Assert.is_nil(recap_asked, "节约档不取前情摘要")
Assert.matches(prompts[1], "人物不超过 10，地点不超过 5，专有名词不超过 5")
Assert.is_nil(prompts[1]:find("prior", 1, true), "节约档不带本页之前的正文")
Assert.matches(prompts[1], "description 不超过 40 字")
runQuality("standard")
Assert.matches(prompts[1], "人物不超过 25，地点不超过 15，专有名词不超过 15")
Assert.eq(recap_asked.chapters, 5)
runQuality("high")
Assert.matches(prompts[1], "人物不超过 40，地点不超过 25，专有名词不超过 25")
Assert.eq(recap_asked.chapters, 10)
Assert.matches(prompts[1], "description 写详实")

-- 问灵：人物资料、已读正文、前情都进 system；只带该人物（含别名）读到此处为止的经历，后面的事件不给模型。
event_rows = {
    { title = "航行", description = "Mina 抵达惠特比", characters = { "Mina Harker" }, pos = 10 },
    { title = "航行", description = "Lucy 独自出门", characters = { "Lucy" }, pos = 20 },
    { title = "追捕", description = "Mina 被咬", characters = { "Mina" }, pos = 80 },
}
local persona = Fetch.persona({}, identity, {
    kind = "character", name = "Mina", aliases = { "Mina Harker" }, role = "heroine", description = "brave",
})
Assert.eq(persona.role, "system")
for _idx, part in ipairs({ "《Dracula》（作者：Stoker）", "人物「Mina」", "约 42%", "身份：heroine", "简介：brave",
    "航行：Mina 抵达惠特比", "Mina at Whitby saw Dracula", "伯爵来到了惠特比" }) do
    Assert.is_true(persona.content:find(part, 1, true) ~= nil, "缺少：" .. part)
end
Assert.is_nil(persona.content:find("被咬", 1, true), "没读到的事件不能给模型")
Assert.is_nil(persona.content:find("独自出门", 1, true), "别人的经历不带")
event_rows, chapter_idx, recap = {}, nil, nil
