--[[--
远程安装 / 删除时对编号和名称的校验：插件 uid、字体 / 主题编号、主题名。

@module koplugin.book.features.marketplace.link
--]]

local Link = {}

---@param uid any
---@return boolean
function Link.pluginUid(uid)
    if type(uid) ~= "string" or uid == "" or #uid > 240 then return false end
    if uid:find("..", 1, true) or uid:find("%s") or uid:find("%c") then return false end
    return uid:match("^[%w%.:_%-/@]+$") ~= nil
end

---@param uid any
---@return boolean
function Link.fontUid(uid)
    return type(uid) == "string" and uid:match("^f_%x+$") ~= nil
end

---@param uid any
---@return boolean
function Link.themeUid(uid)
    return type(uid) == "string" and uid:match("^t_%x+$") ~= nil
end

--- 删除主题时 uid 是主题目录名（月读上报的清单项），不是商店 t_ 编号。
---@param name any
---@return boolean
function Link.themeName(name)
    if type(name) ~= "string" or name == "" or #name > 120 then return false end
    -- 拒路径穿越与隐藏暂存目录；中文主题名允许，交给 Theme.delete 再收一道
    if name:find("..", 1, true) or name:find("/") or name:find("\\") then return false end
    if name:sub(1, 1) == "." then return false end
    return true
end

return Link
