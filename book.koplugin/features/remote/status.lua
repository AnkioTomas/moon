--[[--
设备状态只读路由。

@module koplugin.book.features.remote.status
--]]

local JSON = require("utils.json")

local Status = {}

---@param conn table
---@param method string
function Status.route(self, conn, method)
    if method ~= "GET" then
        return self:_fail(conn, 405, "Method Not Allowed")
    end
    return self:_json(conn, 200, JSON.encode(self.handlers.get_status()))
end

return Status
