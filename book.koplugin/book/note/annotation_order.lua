--[[--
兼容 KOReader 2026.07：ReaderAnnotation 对无效 xpointer 的比较器不满足偏序，
``table.sort`` 会抛 ``invalid order function for sorting``。

上游 #15994（2026-09）已修；本模块在旧版上一次性打上同等逻辑，新版检测到
``getInvalidXPointersOrder`` 已存在则不动。

@module koplugin.book.book.note.annotation_order
--]]

local AnnotationOrder = {}

local applied

--- 与上游一致：无效 xpointer 排到前面；两边都无效时用 datetime 做全序。
---@param self table ReaderAnnotation
---@param a table
---@param b table
---@param key string
---@return boolean|nil
local function getInvalidXPointersOrder(self, a, b, key)
    local doc = self.document
    if not doc or type(doc.isXPointerInDocument) ~= "function" then return end
    local a_xp, b_xp = a and a[key], b and b[key]
    local is_a_valid = type(a_xp) == "string" and a_xp ~= "" and doc:isXPointerInDocument(a_xp)
    local is_b_valid = type(b_xp) == "string" and b_xp ~= "" and doc:isXPointerInDocument(b_xp)
    if is_a_valid and is_b_valid then return end
    if is_a_valid then
        return false
    elseif is_b_valid then
        return true
    end
    -- 两边都无效：必须全序，禁止再 return true（那是旧 bug）。
    return tostring(a and a.datetime or "") < tostring(b and b.datetime or "")
end

---@param self table ReaderAnnotation
---@param a table
---@param b table
---@return boolean
local function isItemInPositionOrderRolling(self, a, b)
    local order = getInvalidXPointersOrder(self, a, b, "page")
    if order ~= nil then
        return order
    end
    local a_page = self.document:getPageFromXPointer(a.page)
    local b_page = self.document:getPageFromXPointer(b.page)
    if a_page ~= b_page then
        -- 防御：解析失败时仍给全序，避免 nil 比较炸排序。
        return (tonumber(a_page) or 0) < (tonumber(b_page) or 0)
    end
    if (not a.drawer) ~= (not b.drawer) then
        return not a.drawer
    end
    local compare_xp = self.document:compareXPointers(a.page, b.page)
    if not compare_xp then
        return tostring(a.page or "") < tostring(b.page or "")
    end
    if a.drawer and compare_xp == 0 then
        order = getInvalidXPointersOrder(self, a, b, "pos1")
        if order ~= nil then
            return order
        end
        local end_cmp = self.document:compareXPointers(a.pos1, b.pos1)
        if not end_cmp then
            return tostring(a.pos1 or "") < tostring(b.pos1 or "")
        end
        return end_cmp > 0
    end
    return compare_xp > 0
end

--- 若当前 KOReader 仍是坏比较器，打上 #15994 等价补丁。只执行一次。
function AnnotationOrder.ensure()
    if applied then return end
    local ok, ReaderAnnotation = pcall(require, "apps.reader.modules.readerannotation")
    if not ok or type(ReaderAnnotation) ~= "table" then return end
    applied = true
    if type(ReaderAnnotation.getInvalidXPointersOrder) == "function" then
        return
    end
    ReaderAnnotation.getInvalidXPointersOrder = getInvalidXPointersOrder
    ReaderAnnotation.isItemInPositionOrderRolling = isItemInPositionOrderRolling
end

--- 刷新阅读器注解页码并按文档顺序排序（先 ensure 旧版补丁）。
---@param ui table|nil ReaderUI
function AnnotationOrder.refresh(ui)
    AnnotationOrder.ensure()
    local ann = ui and ui.annotation
    if not ann or type(ann.updateAnnotations) ~= "function" then return end
    ann:updateAnnotations(true)
end

-- 测试用：暴露比较逻辑，不依赖真实 ReaderAnnotation 类。
AnnotationOrder._order = getInvalidXPointersOrder
AnnotationOrder._rolling = isItemInPositionOrderRolling

return AnnotationOrder
