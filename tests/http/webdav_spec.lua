--[[--
http.webdav 离线用例：join 拼接 / listAsync（驱动 PROPFIND 解析）/ 状态码文案

PROPFIND 解析不导出，经 package.preload 打桩 http.request 喂罐头 207 XML 驱动。

@module tests.http.webdav_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")

-- 离线 harness 的 LuaJIT 无 LUAJIT_ENABLE_LUA52COMPAT（无 table.pack），
-- ffi/util.template 依赖它；KOReader 真机的 LuaJIT 带 52compat 无此问题。
local saved_pack = table.pack
if not table.pack then
    table.pack = function(...)
        return { n = select("#", ...), ... }
    end
end

-- util stub 缺 htmlEntitiesToUtf8（parseList 需要），换成带该函数的浅拷贝
local saved_util = package.loaded["util"] or require("util")
local util_copy = {}
for k, v in pairs(saved_util) do
    util_copy[k] = v
end
util_copy.htmlEntitiesToUtf8 = function(s)
    return s
end
package.loaded["util"] = util_copy

-- 打桩 http.request：记录请求、喂罐头响应（同步回调）
local captured = {}
local canned_res
local canned_err
local held -- 非 nil 时请求不回包，回调存这里，用来看车道里同时在飞几路
package.preload["http.request"] = function()
    return {
        ok = function(code)
            local n = tonumber(code)
            return n ~= nil and n >= 200 and n < 300
        end,
        request = function(opts, cb)
            captured[#captured + 1] = opts
            if held then
                held[#held + 1] = cb
                return { cancel = function() end }
            end
            local res, err = canned_res, canned_err
            if type(canned_res) == "function" then res, err = canned_res(opts) end
            cb(res, err)
            return { cancel = function() end }
        end,
        download = function(opts, _dest, cb)
            captured[#captured + 1] = opts
            cb(canned_res == nil and canned_err == nil, canned_err, canned_res)
            return { cancel = function() end }
        end,
    }
end
package.loaded["http.request"] = nil
package.loaded["http.webdav"] = nil

local Webdav = require("http.webdav")

-- ── 构造：URL 去尾斜杠、user 回退 ─────────────────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav//", username = "u2" })
    Assert.eq(dav.url, "http://example.com/dav")
    Assert.eq(dav.username, "u2")
    Assert.eq(dav.password, "")
end

-- ── join：斜杠归一 / 段编码 / 目录尾斜杠 ──────────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/", username = "u", password = "p" })
    Assert.eq(dav:join(), "http://example.com/dav")
    Assert.eq(dav:join(""), "http://example.com/dav")
    Assert.eq(dav:join("a/b"), "http://example.com/dav/a/b")
    -- 首尾斜杠归一
    Assert.eq(dav:join("/a/b/"), "http://example.com/dav/a/b")
    Assert.eq(dav:join("///"), "http://example.com/dav")
    -- 段 urlEncode，'/' 保留
    Assert.eq(dav:join("a b/c#d"), "http://example.com/dav/a%20b/c%23d")
    Assert.eq(dav:join("目录/书"), "http://example.com/dav/%E7%9B%AE%E5%BD%95/%E4%B9%A6")
    -- as_dir 强制尾斜杠，且不重复追加
    Assert.eq(dav:join("a", true), "http://example.com/dav/a/")
    Assert.eq(dav:join("/a/", true), "http://example.com/dav/a/")
    Assert.eq(dav:join(nil, true), "http://example.com/dav/")
end

-- ── 罐头 207 XML ─────────────────────────────────────────
-- 根目录：自身条目 + 1 子目录 + 2 文件（两种空 resourcetype 写法）
local XML_ROOT = [[<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/subdir/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/b%20file.txt</d:href>
    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>123</d:getcontentlength><d:getlastmodified>Tue, 02 Jan 2024 03:04:05 GMT</d:getlastmodified></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/a.txt</d:href>
    <d:propstat><d:prop><d:resourcetype></d:resourcetype><d:getcontentlength>45</d:getcontentlength></d:prop></d:propstat>
  </d:response>
</d:multistatus>]]

-- 子目录 books：验证 path 前缀拼接
local XML_BOOKS = [[<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/books/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/books/inner/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/books/x.txt</d:href>
    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>7</d:getcontentlength></d:prop></d:propstat>
  </d:response>
</d:multistatus>]]

-- ── listAsync：目录/文件判定、剔除自身、排序 ──────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/", username = "u", password = "p" })
    canned_res = { code = 207, body = XML_ROOT }
    canned_err = nil

    local entries, err
    dav:listAsync(nil, function(e, er)
        entries, err = e, er
    end)
    Assert.is_nil(err)
    Assert.len(entries, 3) -- 自身 /dav/ 条目被剔除

    -- 排序：目录在前，其后按 name 升序
    Assert.eq(entries[1].name, "subdir")
    Assert.is_true(entries[1].is_dir)
    Assert.eq(entries[1].path, "subdir")
    Assert.eq(entries[1].href, "/dav/subdir/")
    Assert.eq(entries[1].size, 0)
    Assert.is_nil(entries[1].mtime)

    Assert.eq(entries[2].name, "a.txt")
    Assert.is_false(entries[2].is_dir)
    Assert.eq(entries[2].path, "a.txt")
    Assert.eq(entries[2].size, 45)
    Assert.is_nil(entries[2].mtime)

    -- href 百分号解码
    Assert.eq(entries[3].name, "b file.txt")
    Assert.eq(entries[3].href, "/dav/b file.txt")
    Assert.eq(entries[3].size, 123)
    Assert.eq(entries[3].mtime, 1704164645)

    -- 请求本身：PROPFIND + Depth:1 + Basic 凭据 + 目录尾斜杠 URL
    Assert.eq(captured[1].method, "PROPFIND")
    Assert.eq(captured[1].url, "http://example.com/dav/")
    Assert.eq(captured[1].headers["Depth"], "1")
    Assert.eq(captured[1].auth_username, "u")
    Assert.eq(captured[1].auth_password, "p")
    Assert.matches(captured[1].body, "propfind")
end

-- ── listAsync 子目录：child_path 带前缀 ───────────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    canned_res = { code = 207, body = XML_BOOKS }
    canned_err = nil

    local entries
    dav:listAsync("/books/", function(e)
        entries = e
    end)
    Assert.len(entries, 2)
    Assert.eq(entries[1].name, "inner")
    Assert.eq(entries[1].path, "books/inner")
    Assert.eq(entries[2].name, "x.txt")
    Assert.eq(entries[2].path, "books/x.txt")
    Assert.eq(captured[2].url, "http://example.com/dav/books/")
end

-- ── listAsync：完整的空目录响应 → 空表 ──────────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    canned_res = { code = 207, body = '<d:multistatus xmlns:d="DAV:"/>' }
    canned_err = nil

    local entries, err
    dav:listAsync(nil, function(e, er)
        entries, err = e, er
    end)
    Assert.is_nil(err)
    Assert.len(entries, 0)
end

-- 截断、空响应、错误页和容量不足的部分列表都不能冒充完整快照。
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    for _idx, body in ipairs({
        "",
        XML_ROOT:gsub("</d:multistatus>", ""),
        "<html>upstream unavailable</html>",
        (XML_ROOT:gsub("</d:multistatus>", [[
            <d:response><d:href>/dav/</d:href>
            <d:status>HTTP/1.1 507 Insufficient Storage</d:status></d:response>
            </d:multistatus>]])),
    }) do
        canned_res = { code = 207, body = body }
        local entries, err
        dav:listAsync(nil, function(e, er) entries, err = e, er end)
        Assert.is_nil(entries)
        Assert.eq(err, "WebDAV 返回了不完整的目录列表")
    end
end

-- ── listAsync：网络错误点明是连不上 WebDAV ────────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    canned_res = nil
    canned_err = "boom"

    local entries, err
    dav:listAsync(nil, function(e, er)
        entries, err = e, er
    end)
    Assert.is_nil(entries)
    Assert.eq(err, "无法连接 WebDAV 服务器：boom")
    canned_err = nil
end

-- ── listAsync：超时别说成「无法连接」────────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    canned_res = nil
    canned_err = "Request timed out after 60 secs"

    local entries, err
    dav:listAsync(nil, function(e, er)
        entries, err = e, er
    end)
    Assert.is_nil(entries)
    Assert.eq(err, "WebDAV 传输超时：Request timed out after 60 secs")
    canned_err = nil
end

-- ── statusErr 文案（经 listAsync 驱动）────────────────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    local function listErr(code)
        canned_res = { code = code }
        canned_err = nil
        local err
        dav:listAsync(nil, function(_, er)
            err = er
        end)
        return err
    end

    Assert.eq(listErr(401), "WebDAV 认证失败：用户名或密码错误")
    Assert.eq(listErr(403), "WebDAV 没有权限：该账号无法读写这个目录")
    Assert.eq(listErr("404"), "WebDAV 路径不存在：请检查地址和目录")
    Assert.eq(listErr(507), "WebDAV 存储空间不足")
    Assert.eq(listErr(500), "WebDAV 服务器出错（HTTP 500）")
    Assert.eq(listErr(400), "WebDAV 请求失败（HTTP 400）")
    -- 非数字状态码
    Assert.eq(listErr("nope"), "WebDAV 请求失败：nope")
end

-- ── getAsync：状态码 / 连不上 / 本地写盘失败分开报 ─────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    local function get(res, err)
        canned_res, canned_err = res, err
        local out = {}
        dav:getAsync("a.epub", "/tmp/a.epub", nil, function(ok, e, code) out = { ok, e, code } end)
        return out
    end
    local r = get({ code = 403 }, "HTTP 403")
    Assert.is_nil(r[1])
    Assert.eq(r[2], "WebDAV 没有权限：该账号无法读写这个目录")
    Assert.eq(r[3], 403)
    r = get({}, "connection refused")
    Assert.eq(r[2], "无法连接 WebDAV 服务器：connection refused")
    Assert.is_nil(r[3])
    r = get({ code = 200 }, "No space left on device")
    Assert.eq(r[2], "No space left on device", "收到 2xx 后写盘失败不是 WebDAV 的问题")
    canned_res, canned_err = nil, nil
end

-- ── putFileAsync：PUT 文件内容与 Basic 凭据 ───────────────
do
    local path = os.tmpname()
    local file = assert(io.open(path, "wb"))
    file:write("epub-data")
    file:close()
    canned_res = { code = 201, body = "" }
    canned_err = nil
    local dav = Webdav.new({ url = "http://example.com/dav/", username = "u", password = "p" })
    local ok, err
    dav:putFileAsync("书.epub", path, function(v, e) ok, err = v, e end)
    local req = captured[#captured]
    dav:putFileAsync("书.epub", path, function() end, 12)
    local short = captured[#captured]
    os.remove(path)
    Assert.is_true(ok)
    Assert.is_nil(err)
    Assert.eq(req.method, "PUT")
    Assert.eq(req.url, "http://example.com/dav/%E4%B9%A6.epub")
    Assert.eq(req.body_file, path)
    Assert.eq(req.body_size, 9)
    Assert.eq(req.auth_username, "u")
    Assert.eq(req.auth_password, "p")
    Assert.eq(req.timeout, require("http.timeout").net(10), "整本上传用下载档超时")
    Assert.eq(short.timeout, 12, "小文件调用方传入普通超时")
end

-- ── ensurePathAsync：逐级 MKCOL，已存在目录（405）继续 ─────
do
    local dav = Webdav.new({ url = "http://example.com/dav/", username = "u", password = "p" })
    canned_res = { code = 405, body = "" }
    local ok, err
    dav:ensurePathAsync("Apps/Books/.Moon+", function(v, e) ok, err = v, e end)
    Assert.is_true(ok)
    Assert.is_nil(err)
    local count = 0
    for i = #captured - 2, #captured do
        count = count + 1
        Assert.eq(captured[i].method, "MKCOL")
        Assert.eq(captured[i].auth_username, "u")
        Assert.eq(captured[i].auth_password, "p")
    end
    Assert.eq(count, 3)
end

-- ── deleteAsync：DELETE 文件与 Basic 凭据 ─────────────────
do
    canned_res = { code = 204, body = "" }
    canned_err = nil
    local dav = Webdav.new({ url = "http://example.com/dav/", username = "u", password = "p" })
    local ok, err
    dav:deleteAsync("Apps/Books/a.epub", function(v, e) ok, err = v, e end)
    Assert.is_true(ok)
    Assert.is_nil(err)
    local req = captured[#captured]
    Assert.eq(req.method, "DELETE")
    Assert.eq(req.url, "http://example.com/dav/Apps/Books/a.epub")
    Assert.eq(req.auth_username, "u")
    Assert.eq(req.auth_password, "p")
end

-- ── listAsync：默认命名空间（无前缀）的 multistatus 也能解析 ─────
do
    local dav = Webdav.new({ url = "http://example.com/dav/", username = "u", password = "p" })
    canned_res = { code = 207, body = [[<?xml version="1.0"?>
<multistatus xmlns="DAV:">
<response><href>/dav/</href><propstat><prop><resourcetype><collection/></resourcetype></prop></propstat></response>
<response><href>/dav/sub/</href><propstat><prop><resourcetype><collection/></resourcetype></prop></propstat></response>
<response><href>/dav/b.epub</href><propstat><prop><resourcetype/><getcontentlength>42</getcontentlength></prop></propstat></response>
</multistatus>]] }
    canned_err = nil
    local entries
    dav:listAsync(nil, function(e) entries = e end)
    Assert.len(entries, 2)
    Assert.eq(entries[1].name, "sub")
    Assert.is_true(entries[1].is_dir)
    Assert.eq(entries[2].name, "b.epub")
    Assert.eq(entries[2].size, 42)
end

-- ── ensurePath：405 记入已存在，同一目录不再 MKCOL ─────────
do
    local dav = Webdav.new({ url = "http://example.com/dav/", username = "u", password = "p" })
    canned_res = { code = 405, body = "" }
    canned_err = nil
    local before = #captured
    dav:ensurePathAsync("Apps/Books/.Moon+", function() end)
    Assert.eq(#captured, before, "上一轮 405 过的目录直接跳过")
end

-- ── MKCOL 409：列得出目录算已存在，列不出就失败且不继续下级 ─
do
    local dav = Webdav.new({ url = "http://example.com/fresh/", username = "u", password = "p" })
    canned_res = function(opts)
        if opts.method == "PROPFIND" then
            return { code = 404, body = "" }, nil
        end
        return { code = 409, body = "" }, nil
    end
    local ok, err
    local before = #captured
    dav:ensurePathAsync("A/B", function(v, e) ok, err = v, e end)
    Assert.is_nil(ok)
    Assert.eq(err, "WebDAV 请求失败（HTTP 409）")
    Assert.eq(#captured, before + 2, "MKCOL 之后只探测一次，不再建下一级")
    Assert.eq(captured[before + 1].method, "MKCOL")
    Assert.eq(captured[before + 2].method, "PROPFIND")

    canned_res = function(opts)
        if opts.method == "PROPFIND" then
            return { code = 207, body = '<d:multistatus xmlns:d="DAV:"/>' }, nil
        end
        return { code = 409, body = "" }, nil
    end
    before = #captured
    ok = nil
    dav:ensurePathAsync("Kept", function(v) ok = v end)
    Assert.is_true(ok)
    Assert.eq(#captured, before + 2)
    before = #captured
    dav:ensurePathAsync("Kept", function(v) ok = v end)
    Assert.is_true(ok)
    Assert.eq(#captured, before, "探测成功后记入已存在")
    canned_res = { code = 204, body = "" }
end

-- ── 同一服务器同时只飞一个请求 ───────────────────────────
do
    local Request = require("http.request")
    local orig = Request.request
    local held
    Request.request = function(opts, cb)
        captured[#captured + 1] = opts
        if opts.url:find("hold", 1, true) then
            held = function() cb({ code = 204, body = "" }, nil) end
            return { cancel = function() held = nil end }
        end
        return orig(opts, cb)
    end
    local dav = Webdav.new({ url = "http://example.com/serial/", username = "u", password = "p" })
    local first, second = 0, 0
    dav:deleteAsync("hold", function() first = first + 1 end)
    dav:deleteAsync("next", function() second = second + 1 end)
    Assert.eq(first, 0)
    Assert.eq(second, 0)
    local saw_next = false
    for i = 1, #captured do
        if captured[i].url:find("next", 1, true) then saw_next = true end
    end
    Assert.is_false(saw_next, "前一个没结束，下一个不能发出")
    held()
    Assert.eq(first, 1)
    Assert.eq(second, 1)
    Request.request = orig
end

-- ── listAsync Depth:infinity：按 href 还原多层相对路径，目录也解析 mtime ──
do
    local dav = Webdav.new({ url = "http://example.com/dav/" })
    canned_res = { code = 207, body = [[<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/%E7%AC%AC%E4%B8%89%E7%89%A7%E5%9C%BA/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype>
      <d:getlastmodified>Tue, 02 Jan 2024 03:04:05 GMT</d:getlastmodified></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/%E7%AC%AC%E4%B8%89%E7%89%A7%E5%9C%BA/%E7%AC%AC%E4%B8%89%E7%89%A7%E5%9C%BA.epub</d:href>
    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>88</d:getcontentlength></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>http://example.com/dav/%E5%88%86%E7%B1%BB/%E7%B3%BB%E5%88%97/%E4%B9%A6.epub</d:href>
    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>12</d:getcontentlength></d:prop></d:propstat>
  </d:response>
</d:multistatus>]] }
    canned_err = nil
    local entries
    dav:listAsync(nil, function(e) entries = e end, { depth = "infinity", timeout = 120 })
    Assert.len(entries, 3)
    Assert.eq(entries[1].name, "第三牧场")
    Assert.is_true(entries[1].is_dir)
    Assert.eq(entries[1].path, "第三牧场")
    Assert.eq(entries[1].mtime, 1704164645)
    -- 文件按 name 字节序：书.epub < 第三牧场.epub
    Assert.eq(entries[2].name, "书.epub")
    Assert.eq(entries[2].path, "分类/系列/书.epub")
    Assert.eq(entries[3].name, "第三牧场.epub")
    Assert.eq(entries[3].path, "第三牧场/第三牧场.epub")
    Assert.eq(entries[3].size, 88)
    local req = captured[#captured]
    Assert.eq(req.headers["Depth"], "infinity")
    Assert.eq(req.timeout, 120)
end

-- 车道：列目录同一台最多 4 路并发；读写串行，且不被列目录挤占。
do
    local dav = Webdav.new({ url = "http://lanes.example/dav" })
    held, captured = {}, {}
    local listed = 0
    for _i = 1, 6 do dav:listAsync("d", function() listed = listed + 1 end) end
    Assert.len(held, 4, "列目录最多 4 路同时在飞")
    dav:deleteAsync("a", function() end)
    dav:deleteAsync("b", function() end)
    Assert.len(held, 5, "读写另一条车道，第二个排队")
    local list_cb = held[1]
    list_cb({ code = 207, body = "<d:multistatus xmlns:d=\"DAV:\"></d:multistatus>" })
    Assert.eq(listed, 1)
    Assert.len(held, 6, "列目录完成一路就放下一路")
    held[5]({ code = 201 })
    Assert.len(held, 7, "读写完成后放行下一个")
    held = nil
end

-- ── 还原现场（不影响后续 spec 文件）────────────────────────
package.preload["http.request"] = nil
package.loaded["http.request"] = nil
package.loaded["http.webdav"] = nil
package.loaded["util"] = saved_util
table.pack = saved_pack
