--[[--
字体的远程管理接口（/api/fonts/*，经 web.routes 挂入，登记在 ui.fonts）。

  GET  list                    本地字体（用户 / 本地 / 系统），用户字体带大小，当前界面字体标 current
  POST upload?name=<文件名>     原始文件体：装进 $DATA/fonts（同名拒绝，先删再传）
  POST remove {name}           删除用户字体（正在用的界面 / 西文字体自动回退）

结果 cb(status, table)：2xx 是数据，4xx/5xx 是 { error = 文案 }。

@module koplugin.book.ui.fonts.remote
--]]

local Catalog = require("ui.fonts.catalog")
local Fonts = require("ui.fonts")
local lfs = require("libs/libkoreader-lfs")
local logger = require("utils.log")
local _ = require("gettext")

local Remote = {}

local GET, POST = {}, {}

function GET.list(_q, cb)
    Catalog.listLocalAsync(function(items, err)
        if err then return cb(500, { error = _("字体扫描失败") }) end
        local current = Fonts.currentId()
        local out = {}
        for i, it in ipairs(items) do
            local path = it.kind == "user" and Fonts.userFontPath(it.id)
            out[i] = {
                id = it.id, name = it.name, kind = it.kind, woff = it.woff,
                size = path and lfs.attributes(path, "size") or nil,
                current = it.id == current or nil,
            }
        end
        cb(200, { fonts = out })
    end)
end

function POST.upload(q, cb)
    local temp = q.temp
    local filename = Catalog.targetFilename({ filename = q.name })
    if not filename then
        os.remove(temp)
        return cb(400, { error = _("只支持 TTF、OTF、TTC 字体") })
    end
    if Fonts.isFile(Fonts.userFontPath(filename)) then
        os.remove(temp)
        return cb(409, { error = _("已有同名字体，先删除再上传") })
    end
    -- 校验与补空格在子进程里读整个文件，内存不够就别开
    local affordable, mem_err = require("utils.mem").canAfford(lfs.attributes(temp, "size"))
    if not affordable then
        logger.warn("book.font upload refused", filename, mem_err)
        os.remove(temp)
        return cb(413, { error = _("运行内存不足，无法安装这么大的字体") })
    end
    require("utils.paths").ensureDir(Fonts.settingsFontsDir())
    Catalog.installAsync(temp, filename, function(ok, detail)
        if not ok then return cb(422, { error = detail }) end
        cb(200, { ok = true, name = detail })
    end)
end

function POST.remove(b, cb)
    if type(b.name) ~= "string" or not Fonts.deleteUserFont(b.name) then
        return cb(404, { error = _("找不到这个字体") })
    end
    cb(200, { ok = true })
end

---@param method string
---@param action string
---@param params table
---@param cb fun(status: number, result: table)
function Remote.handle(method, action, params, cb)
    local fn = (method == "GET" and GET or POST)[action]
    if not fn then return cb(404, { error = _("接口不存在") }) end
    fn(params, cb)
end

return Remote
