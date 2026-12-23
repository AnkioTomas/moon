--[[--
http.request 离线用例：ok / header / download / 请求补丁路径（纯本地，无网络）

request/get/post/download 的真实网络路径不在离线范围。
泵与补丁见 tests/http/turbo_spec.lua。

@module tests.http.request_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")
local Config = require("support.config")

local network_connected = true
package.loaded["ui/network/manager"] = nil
package.preload["ui/network/manager"] = function()
    return {
        isConnected = function() return network_connected end,
    }
end

local Request = require("http.request")

-- ── ok：2xx 判定边界 ─────────────────────────────────────
do
    Assert.is_true(Request.ok(200))
    Assert.is_true(Request.ok(207)) -- WebDAV Multi-Status
    Assert.is_true(Request.ok(299))
    Assert.is_false(Request.ok(300))
    Assert.is_false(Request.ok(199))
    Assert.is_false(Request.ok(404))
    Assert.is_true(Request.ok("201")) -- 字符串数字经 tonumber
    Assert.is_false(Request.ok("abc"))
    Assert.is_false(Request.ok(nil))
    Assert.is_false(Request.ok(true))
end

-- 离线出口：不创建 Turbo client、不打开下载文件；失败回调推迟到下一 tick（不覆盖调用方随后保存的句柄）。
do
    local Stubs = require("support.stubs")
    network_connected = false
    local request_err, stream_err, download_ok, download_err
    Request.request({ url = "https://example.test/offline" }, function(_, err)
        request_err = err
    end)
    Request.stream({ url = "https://example.test/offline" }, {
        on_done = function(err) stream_err = err end,
    })
    local dest = Config.dir() .. "/.moon/offline-download.bin"
    pcall(os.remove, dest)
    pcall(os.remove, dest .. ".part")
    Request.download({ url = "https://example.test/offline" }, dest, function(ok, err)
        download_ok, download_err = ok, err
    end)
    local get_err, post_err
    Request.get("https://example.test/offline", {}, function(_, err)
        get_err = err
    end)
    Request.post("https://example.test/offline", "x", {}, function(_, err)
        post_err = err
    end)
    Assert.is_nil(request_err)
    Stubs.flush()
    Assert.matches(request_err, "网络不可用")
    Assert.matches(stream_err, "网络不可用")
    Assert.is_false(download_ok)
    Assert.matches(download_err, "网络不可用")
    Assert.matches(get_err, "网络不可用")
    Assert.matches(post_err, "网络不可用")
    Assert.is_nil(io.open(dest, "rb"))
    Assert.is_nil(io.open(dest .. ".part", "rb"))
    network_connected = true
end

-- ── header：Turbo headers 对象 / 普通 table 双兼容 ────────
do
    -- Turbo HTTPHeaders 风格：get(name, true) 忽略大小写命中
    local turbo_ci = {
        get = function(_, name, ci)
            if ci and name:lower() == "content-type" then
                return "text/html"
            end
            return nil
        end,
    }
    Assert.eq(Request.header({ headers = turbo_ci }, "Content-Type"), "text/html")
    Assert.is_nil(Request.header({ headers = turbo_ci }, "X-Missing"))

    -- 普通 table：精确键
    Assert.eq(
        Request.header({ headers = { ["Content-Type"] = "application/epub" } }, "Content-Type"),
        "application/epub"
    )
    -- 普通 table：大小写回退 name:lower()
    Assert.eq(
        Request.header({ headers = { ["content-type"] = "text/plain" } }, "Content-Type"),
        "text/plain"
    )
    Assert.is_nil(Request.header({ headers = {} }, "X-Missing"))
    Assert.is_nil(Request.header({}, "X-Missing")) -- 无 headers 字段
    Assert.is_nil(Request.header(nil, "X-Missing")) -- 无 res
    Assert.eq(
        Request.header({ headers = { ["CoNtEnT-TyPe"] = "mixed" } }, "content-type"),
        "mixed"
    )
end

-- ── GET / POST 参数透传 ──────────────────────────────────
do
    local original = Request.request
    local captured = {}
    Request.request = function(opts, cb)
        captured[#captured + 1] = opts
        cb({ code = 200, body = "" })
        return { cancel = function() end }
    end
    Request.get("https://example.test/get", { allow_redirects = true }, function() end)
    Request.post("https://example.test/post", "x", { allow_redirects = true }, function() end)
    Request.request = original
    Assert.is_true(captured[1].allow_redirects)
    Assert.is_true(captured[2].allow_redirects)
end

-- ── download 原子落位 ────────────────────────────────────
do
    local original_stream = Request.stream
    local real_rename = os.rename
    local real_remove = os.remove
    local dest = Config.dir() .. "/.moon/test_download.bin"
    local renamed
    local removed
    local progress = {}
    pcall(real_remove, dest .. ".part")

    Request.stream = function(_, handlers)
        handlers.on_headers(200, { ["Content-Length"] = "7" })
        handlers.on_data("pay")
        handlers.on_data("load")
        handlers.on_done()
        return { cancel = function() end }
    end
    os.rename = function(from, to)
        renamed = { from, to }
        return true
    end
    os.remove = function(path)
        removed = path
        return true
    end

    local ok_d, err_d
    Request.download({
        url = "https://example.test/file",
        on_progress = function(n) progress[#progress + 1] = n end,
    }, dest, function(ok, err)
        ok_d, err_d = ok, err
    end)

    Request.stream = original_stream
    os.rename = real_rename
    os.remove = real_remove

    Assert.eq(renamed[1], dest .. ".part")
    Assert.eq(renamed[2], dest)
    Assert.is_nil(removed)
    Assert.eq(progress[1], 3)
    Assert.eq(progress[2], 7)
    Assert.is_true(ok_d)
    Assert.is_nil(err_d)
    pcall(real_remove, dest .. ".part")
end

-- 连接中途断开但流未报错：字节数不足 Content-Length 时判失败，不把半截包落位。
do
    local original_stream = Request.stream
    local dest = Config.dir() .. "/.moon/test_download_short.bin"
    os.remove(dest) -- 清掉旧运行残留，否则断言测的是历史文件
    Request.stream = function(_, h)
        h.on_headers(200, { ["Content-Length"] = "10" })
        h.on_data("pay")
        h.on_done()
        return { cancel = function() end }
    end
    local ok_d, err_d
    Request.download({ url = "https://example.test/file" }, dest, function(ok, err)
        ok_d, err_d = ok, err
    end)
    Request.stream = original_stream

    Assert.is_false(ok_d)
    Assert.eq(err_d, "download incomplete: 3/10")
    Assert.is_nil(io.open(dest, "rb"))
    Assert.is_nil(io.open(dest .. ".part", "rb"))
end

-- ── resume 续传 ─────────────────────────────────────────
local function writeFile(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end
local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

-- 已有 .part 时带 Range 发请求，206 追加，进度含已下基数。
do
    local original_stream = Request.stream
    local dest = Config.dir() .. "/.moon/test_download_resume.bin"
    writeFile(dest .. ".part", "pay")
    os.remove(dest)
    local seen_headers, progress = nil, {}
    Request.stream = function(opts, h)
        seen_headers = opts.headers
        h.on_headers(206, { ["Content-Length"] = "4", ["Content-Range"] = "bytes 3-6/7" })
        h.on_data("load")
        h.on_done()
        return { cancel = function() end }
    end
    local ok_d, err_d
    Request.download({
        url = "https://example.test/file",
        resume = true,
        on_progress = function(n) progress[#progress + 1] = n end,
    }, dest, function(ok, err) ok_d, err_d = ok, err end)
    Request.stream = original_stream

    Assert.eq(seen_headers.Range, "bytes=3-")
    Assert.is_true(ok_d)
    Assert.is_nil(err_d)
    Assert.eq(readFile(dest), "payload")
    Assert.eq(progress[#progress], 7)
    Assert.is_nil(io.open(dest .. ".part", "rb"))
    os.remove(dest)
end

-- 服务器不认 Range 回 200：截断重下，不能把旧半截拼在前面。
do
    local original_stream = Request.stream
    local dest = Config.dir() .. "/.moon/test_download_resume200.bin"
    writeFile(dest .. ".part", "pay")
    os.remove(dest)
    Request.stream = function(_, h)
        h.on_headers(200, { ["Content-Length"] = "7" })
        h.on_data("payload")
        h.on_done()
        return { cancel = function() end }
    end
    local ok_d
    Request.download({ url = "https://example.test/file", resume = true }, dest, function(ok) ok_d = ok end)
    Request.stream = original_stream

    Assert.is_true(ok_d)
    Assert.eq(readFile(dest), "payload")
    os.remove(dest)
end

-- 续传中途失败：.part 保留已下字节，下次接着下；不带 resume 仍按旧行为删。
do
    local original_stream = Request.stream
    local dest = Config.dir() .. "/.moon/test_download_resume_fail.bin"
    writeFile(dest .. ".part", "pay")
    os.remove(dest)
    Request.stream = function(_, h)
        h.on_headers(206, { ["Content-Length"] = "4", ["Content-Range"] = "bytes 3-6/7" })
        h.on_data("lo")
        h.on_done("boom")
        return { cancel = function() end }
    end
    local ok_d, err_d
    Request.download({ url = "https://example.test/file", resume = true }, dest, function(ok, err) ok_d, err_d = ok, err end)
    Assert.is_false(ok_d)
    Assert.eq(err_d, "boom")
    Assert.eq(readFile(dest .. ".part"), "paylo")
    Assert.is_nil(io.open(dest, "rb"))

    -- 同一路径不带 resume 再失败：.part 必须删掉（旧契约）。
    Request.stream = function(_, h)
        h.on_headers(200, { ["Content-Length"] = "7" })
        h.on_data("pa")
        h.on_done("boom")
        return { cancel = function() end }
    end
    Request.download({ url = "https://example.test/file" }, dest, function(ok, err) ok_d, err_d = ok, err end)
    Request.stream = original_stream
    Assert.is_false(ok_d)
    Assert.is_nil(io.open(dest .. ".part", "rb"))
end

-- 206 的起始偏移与本地对不上：报错且不碰 .part（追加必坏文件）。
do
    local original_stream = Request.stream
    local dest = Config.dir() .. "/.moon/test_download_resume_mismatch.bin"
    writeFile(dest .. ".part", "pay")
    os.remove(dest)
    Request.stream = function(_, h)
        h.on_headers(206, { ["Content-Length"] = "2", ["Content-Range"] = "bytes 5-6/7" })
        h.on_data("ad")
        h.on_done()
        return { cancel = function() end }
    end
    local ok_d, err_d
    Request.download({ url = "https://example.test/file", resume = true }, dest, function(ok, err) ok_d, err_d = ok, err end)
    Request.stream = original_stream

    Assert.is_false(ok_d)
    Assert.matches(err_d, "range mismatch")
    Assert.eq(readFile(dest .. ".part"), "pay")
    os.remove(dest .. ".part")
end

-- ── SNI 补丁：turbo 握手前对域名补 SNI（无 SNI 时 Cloudflare 类主机直接挂起到超时）──
do
    local UIManager = require("ui/uimanager")
    UIManager.setInputTimeout = function() end
    UIManager.resetInputTimeout = function() end
    -- 自建 loop:add_callback 里的 fn 会 yield fetch 结果，用协程模拟 turbo 的 _resume_coroutine
    local ioloop = {
        add_callback = function(_, fn)
            local co = coroutine.create(fn)
            local _, res = coroutine.resume(co)
            if coroutine.status(co) == "suspended" then
                coroutine.resume(co, res)
            end
        end,
    }
    package.loaded["turbo"] = nil
    package.preload["turbo"] = function()
        return {
            log = { categories = {} },
            ioloop = {
                IOLoop = function()
                    return ioloop
                end,
            },
            async = {
                HTTPClient = function()
                    return {
                        fetch = function(self, _url, opts)
                            local fields = {
                                { "Host", "api.ankio.net" },
                                { "User-Agent", "Turbo Client v2.0.0" },
                            }
                            local headers = {
                                get = function(_, name, ci)
                                    for _, field in ipairs(fields) do
                                        if (ci and field[1]:lower() == name:lower())
                                                or (not ci and field[1] == name) then
                                            return field[2]
                                        end
                                    end
                                end,
                                set = function(_, name, value, ci)
                                    for i = #fields, 1, -1 do
                                        if (ci and fields[i][1]:lower() == name:lower())
                                                or (not ci and fields[i][1] == name) then
                                            table.remove(fields, i)
                                        end
                                    end
                                    fields[#fields + 1] = { name, value }
                                end,
                                add = function(_, name, value)
                                    fields[#fields + 1] = { name, value }
                                end,
                            }
                            opts.on_headers(headers)
                            Assert.eq(opts.user_agent, "BookTestAgent")
                            Assert.eq(headers:get("Accept", true), "application/json")
                            Assert.eq(headers:get("X-Test", true), "yes")
                            Assert.eq(headers:get("User-Agent", true), "BookTestAgent")
                            Assert.is_nil(headers:get("Content-Length", true))
                            return { code = 200, body = "ok" }
                        end,
                    }
                end,
            },
        }
    end
    local handshake_calls = 0
    package.preload["turbo.crypto"] = function()
        return {
            ssl_create_client_context = function()
                return 0, {}
            end,
            ssl_do_handshake = function()
                handshake_calls = handshake_calls + 1
                return true
            end,
        }
    end
    package.preload["socket"] = function()
        return { gettime = os.clock, dns = { getaddrinfo = function()
            return { { family = "inet", addr = "10.0.0.1" } }
        end } }
    end
    -- 复现 turbo LuaSocket 路径：connect 立刻失败时用点号调用 _handle_connect_fail。
    package.preload["turbo.iostream"] = function()
        local IOStream = {}
        function IOStream:_handle_connect_fail(err)
            self.fail_self = self
            self.fail_err = err
        end
        function IOStream:connect(_address, _port)
            self._handle_connect_fail("Network is unreachable")
        end
        return { IOStream = IOStream }
    end

    -- 触发一次请求让 patchTurbo 装上 SNI / 连接失败补丁
    local got_code
    Request.request({
        url = "https://api.ankio.net/myrl",
        headers = {
            ["Accept"] = "application/json",
            ["User-Agent"] = "BookTestAgent",
            ["Content-Length"] = "3",
            ["X-Test"] = "yes",
        },
    }, function(res)
        got_code = res and res.code
    end)
    Assert.eq(got_code, 200)

    local crypto = require("turbo.crypto")
    local sni_hosts = {}
    local fake_sock = {
        sni = function(_, host)
            sni_hosts[#sni_hosts + 1] = host
        end,
    }
    -- 域名：握手前设 SNI，且只设一次
    local stream = { _ssl = fake_sock, _ssl_hostname = "api.ankio.net" }
    crypto.ssl_do_handshake(stream)
    crypto.ssl_do_handshake(stream)
    Assert.eq(#sni_hosts, 1)
    Assert.eq(sni_hosts[1], "api.ankio.net")
    -- IPv4 / IPv6 字面量不发 SNI
    crypto.ssl_do_handshake({ _ssl = fake_sock, _ssl_hostname = "1.2.3.4" })
    crypto.ssl_do_handshake({ _ssl = fake_sock, _ssl_hostname = "2001:db8::1" })
    Assert.eq(#sni_hosts, 1)
    -- 原始握手都被透传
    Assert.eq(handshake_calls, 4)

    -- LuaSocket 点号调用必须把流对象补回去，否则离线开书会炸 iostream.lua:476
    -- （IP 字面量不走异步 DNS，connect 同步到达桩；主机名解析见 tests/http/turbo/init_spec.lua）
    local iostream = require("turbo.iostream")
    local fail_stream = {}
    iostream.IOStream.connect(fail_stream, "203.0.113.5", 443)
    Assert.eq(fail_stream.fail_err, "Network is unreachable")
    Assert.eq(fail_stream.fail_self, fail_stream)
    fail_stream.fail_err = nil
    fail_stream:_handle_connect_fail("timeout")
    Assert.eq(fail_stream.fail_err, "timeout")
    Assert.eq(fail_stream.fail_self, fail_stream)

    -- 普通请求在 yield 后取消必须立即关连接，并拆掉超时和已入队回调。
    -- 只关 socket 时，连接超时和写完成回调会在下一次泵里补跑。
    local queued
    ioloop.add_callback = function(_, fn)
        queued = fn
    end
    ioloop._timeouts = { [3] = true, [4] = true, [7] = true }
    ioloop._timeouts_sz = 3
    ioloop.remove_timeout = function(self, ref)
        if not self._timeouts[ref] then
            return false
        end
        self._timeouts[ref] = nil
        self._timeouts_sz = self._timeouts_sz - 1
        return true
    end
    local turbo = require("turbo")
    local closed = 0
    local stream = {
        closed = function() return false end,
        close = function() closed = closed + 1 end,
        _write_callback = function() end,
    }
    local keeper = function() end
    local client
    turbo.async.HTTPClient = function()
        client = {
            io_loop = ioloop,
            connect_timeout_ref = 3,
            request_timeout_ref = 7,
            iostream = stream,
            fetch = function()
                return {}
            end,
        }
        ioloop._callbacks = {
            { function() end, { stream, function() end } },
            { function() end, client },
            { keeper, { marker = true } },
        }
        return client
    end
    local calls = 0
    local job = Request.request({ url = "https://api.ankio.net/pending" }, function()
        calls = calls + 1
    end)
    local co = coroutine.create(queued)
    Assert.is_true(coroutine.resume(co))
    Assert.eq(coroutine.status(co), "suspended")
    job.cancel()
    Assert.eq(closed, 1)
    Assert.eq(calls, 0)
    Assert.is_nil(client.connect_timeout_ref)
    Assert.is_nil(client.request_timeout_ref)
    Assert.is_nil(ioloop._timeouts[3])
    Assert.is_true(ioloop._timeouts[4])
    Assert.is_nil(ioloop._timeouts[7])
    Assert.eq(ioloop._timeouts_sz, 1)
    Assert.is_nil(stream._write_callback)
    Assert.eq(#ioloop._callbacks, 1)
    Assert.eq(ioloop._callbacks[1][1], keeper)

    -- Basic 认证：turbo 不认 auth_username，必须自己写 Authorization 头（WebDAV 401 回归）。
    ioloop.add_callback = function(_, fn)
        local co = coroutine.create(fn)
        local _, res = coroutine.resume(co)
        if coroutine.status(co) == "suspended" then
            coroutine.resume(co, res)
        end
    end
    local sent
    turbo.async.HTTPClient = function()
        return {
            fetch = function(_, _url, opts)
                sent = { Host = "127.0.0.1" }
                opts.on_headers({
                    get = function(_, name) return sent[name] end,
                    set = function(_, name, value) sent[name] = value end,
                    add = function(_, name, value) sent[name] = value end,
                })
                return { code = 207, body = "" }
            end,
        }
    end
    Request.request({ url = "http://127.0.0.1:8088/books/", method = "PROPFIND",
        auth_username = "moon", auth_password = "moon" }, function() end)
    Assert.eq(sent.Authorization, "Basic bW9vbjptb29u")
    Request.request({ url = "http://127.0.0.1:8088/books/", auth_username = "" }, function() end)
    Assert.is_nil(sent.Authorization)
end

-- streamBody：只发 setup 阶段备好的 self.req，不再 _prepare（重复 Host/Content-Length 会让服务器不回应）。
do
    local Fetch = require("http.request.fetch")
    local path = Config.dir() .. "/stream_body.bin"
    local f = assert(io.open(path, "wb"))
    f:write(("x"):rep(70 * 1024))
    f:close()
    local writes, prepared = {}, 0
    local client = { req = "HEAD", _prepare_http_request = function() prepared = prepared + 1 end }
    client.iostream = { write = function(_, data, cb) writes[#writes + 1] = #data; cb() end }
    client._headers_written_cb = function() writes.done = true end
    Fetch.streamBody(client, assert(io.open(path, "rb")))
    client:_send_http_request()
    os.remove(path)
    Assert.eq(prepared, 0, "不重复生成请求头")
    Assert.eq(writes[1], 4, "先发请求头")
    Assert.eq(writes[2] + writes[3], 70 * 1024, "文件分块发完")
    Assert.is_true(writes.done)
    Assert.is_nil(client._book_body_file, "发完关文件")

    -- 没发完就取消：Fetch.close 关文件，不留句柄
    local held = assert(io.open(Config.dir() .. "/stream_body2.bin", "wb"))
    held:write("abc")
    held:close()
    local f2 = assert(io.open(Config.dir() .. "/stream_body2.bin", "rb"))
    local c2 = { iostream = { closed = function() return true end } }
    Fetch.streamBody(c2, f2)
    Fetch.close(c2)
    Assert.is_nil(c2._book_body_file)
    Assert.eq(io.type(f2), "closed file")
    os.remove(Config.dir() .. "/stream_body2.bin")
end

-- body_file 打不开：不发请求（头里已写 Content-Length，空 body 服务器会等到超时），直接回错
do
    local Request = require("http.request")
    local got_err
    Request.request({ url = "http://127.0.0.1:8088/up", method = "PUT",
        body_file = Config.dir() .. "/no-such-file.bin", body_size = 3 }, function(_res, err) got_err = err end)
    Assert.not_nil(got_err)
    Assert.matches(tostring(got_err), "no%-such%-file")
end

-- 本机回环不看网卡（蓝牙守护进程接口在 Wi-Fi 关着时也要能连）。
do
    network_connected = false
    -- 桩掉占泵：只验联网判断，不起真 ioloop。放在文件末尾：放行后会加载真 socket，前面的 socket 桩就失效了。
    local Fetch = require("http.request.fetch")
    local Turbo = require("http.turbo")
    local acquire = Turbo.acquire
    Turbo.acquire = function() return nil, "pump stub" end
    Assert.matches(select(2, Fetch.begin({ url = "http://127.0.0.1:8321/status" }, "spec")), "pump stub")
    Assert.matches(select(2, Fetch.begin({ url = "http://127.0.0.10/x" }, "spec")), "网络不可用")
    Turbo.acquire = acquire
end

-- Basic 认证只发给原主机：跟随跳转到别的主机（CDN）时不带账号密码。
do
    local Fetch = require("http.request.fetch")
    local opts = Fetch.options({ url = "https://User:pw@NAS.example:8443/dav/a.epub", auth_username = "u", auth_password = "p" }, 1)
    local function sent(host)
        local fields = { Host = host }
        opts.on_headers({
            get = function(_self, key) return fields[key] end,
            add = function(_self, key, value) fields[key] = value end,
        })
        return fields.Authorization
    end
    Assert.eq(sent("nas.example"), "Basic dTpw")
    -- Host 头带非默认端口（http/turbo/patch.lua 补的）也算原主机。
    Assert.eq(sent("NAS.example:8443"), "Basic dTpw")
    Assert.is_nil(sent("cdn.example"))
    Assert.is_nil(sent("cdn.example:8443"))
    local v6 = Fetch.options({ url = "http://[2001:db8::1]:8080/opds", auth_username = "u", auth_password = "p" }, 1)
    local fields = { Host = "[2001:db8::1]:8080" }
    v6.on_headers({
        get = function(_self, key) return fields[key] end,
        add = function(_self, key, value) fields[key] = value end,
    })
    Assert.eq(fields.Authorization, "Basic dTpw")
    Assert.is_nil(Fetch.options({ url = "nas.example/a" }, 1).on_headers({ get = function() end, add = function() end }))
end

-- background：走 Job（带 idle_timeout），进度透传 (bytes, total)，失败保留 res.code，取消删 .part，有代理回退 turbo。
do
    network_connected = true
    local Stubs = require("support.stubs")
    local captured_opts
    package.loaded["workers.job"] = nil
    package.preload["workers.job"] = function()
        return {
            run = function(_worker, opts)
                captured_opts = opts
                return { cancel = function()
                    if opts.on_cancelled then opts.on_cancelled() end
                end }
            end,
        }
    end
    local dest = Config.dir() .. "/.moon/bg-download.bin"
    local ok_d, err_d, res_d, prog_b, prog_t
    local handle = Request.download({
        url = "https://example.test/big.bin",
        background = true,
        timeout = 30,
        on_progress = function(n, t) prog_b, prog_t = n, t end,
    }, dest, function(ok, err, res)
        ok_d, err_d, res_d = ok, err, res
    end)
    Assert.not_nil(handle.cancel)
    Assert.eq(captured_opts.kind, "medium")
    Assert.is_true(captured_opts.idle_timeout, "background 下载必须走空闲超时而非硬总超时")
    Assert.matches(captured_opts.name, "http%.download")
    captured_opts.on_progress({ bytes = 42, total = 100 })
    Assert.eq(prog_b, 42)
    Assert.eq(prog_t, 100)
    captured_opts.on_done({ ok = true, code = 200, headers = { ["content-type"] = "application/epub+zip" }, bytes = 100 })
    Assert.is_true(ok_d)
    Assert.is_nil(err_d)
    Assert.eq(res_d.code, 200)
    Assert.eq(Request.header(res_d, "Content-Type"), "application/epub+zip")

    -- 结构化非 2xx 错误：必须保留 res.code 供 WebDAV 等调用方识别。
    ok_d, err_d, res_d = nil, nil, nil
    Request.download({
        url = "https://example.test/missing.bin",
        background = true,
    }, dest, function(ok, err, res)
        ok_d, err_d, res_d = ok, err, res
    end)
    captured_opts.on_done({ ok = false, code = 404, err = "HTTP/1.1 404 Not Found" })
    Assert.is_false(ok_d)
    Assert.eq(err_d, "HTTP/1.1 404 Not Found")
    Assert.eq(res_d.code, 404)

    -- 取消且非 resume：必须清理 .part，且与 turbo 路径一致不再回调 cb。
    ok_d, err_d = nil, nil
    local pf = assert(io.open(dest .. ".part", "wb"))
    pf:write("partial")
    pf:close()
    local cancel_handle = Request.download({
        url = "https://example.test/cancel.bin",
        background = true,
    }, dest, function(ok, err)
        ok_d, err_d = ok, err
    end)
    cancel_handle:cancel()
    Assert.is_nil(ok_d, "background 取消后不得再回调 cb（与 turbo 一致）")
    local check = io.open(dest .. ".part", "rb")
    Assert.is_nil(check, "background 取消且非 resume 必须删除 .part")

    -- 本机回环：Wi-Fi 断开也放行。
    network_connected = false
    captured_opts = nil
    local loop_handle = Request.download({
        url = "http://127.0.0.1:8080/local.bin",
        background = true,
    }, dest, function() end)
    Assert.not_nil(captured_opts, "127.0.0.1 回环断网也必须走 Job")
    loop_handle:cancel()
    network_connected = true

    -- 配了 HTTP 代理时：background 仍走 Job（blocking.lua 原生支持 HTTP 代理与 HTTPS CONNECT 隧道）。
    captured_opts = nil
    local orig_http = package.loaded["socket.http"]
    package.loaded["socket.http"] = { PROXY = "http://127.0.0.1:7890" }
    local proxy_handle = Request.download({
        url = "https://example.test/via-proxy.bin",
        background = true,
    }, dest, function() end)
    Assert.not_nil(captured_opts, "配了 HTTP 代理时 background 仍走 Job")
    proxy_handle:cancel()
    package.loaded["socket.http"] = orig_http

    -- background + body_file 上传：走 Job（带 idle_timeout），回传 { code, headers, body }，取消静默。
    captured_opts = nil
    local up_res, up_err
    local up_handle = Request.request({
        url = "https://dav.example.test/books/big.epub",
        method = "PUT",
        body_file = dest,
        body_size = 1024,
        background = true,
    }, function(res, err)
        up_res, up_err = res, err
    end)
    Assert.not_nil(up_handle.cancel)
    Assert.eq(captured_opts.kind, "medium")
    Assert.is_true(captured_opts.idle_timeout)
    Assert.matches(captured_opts.name, "http%.upload")
    captured_opts.on_done({ ok = true, code = 201, headers = { etag = '"1"' }, body = "" })
    Assert.is_nil(up_err)
    Assert.eq(up_res.code, 201)
    Assert.eq(up_res.headers.etag, '"1"')

    -- 非 2xx：Blocking.upload 记 ok = false 但带 code；调用方仍要拿到 { code, body }，
    -- 否则 WebDAV 分不清传输失败与服务器拒绝，relay 读不到错误响应体。
    up_res, up_err = nil, nil
    Request.request({
        url = "https://dav.example.test/books/big.epub",
        method = "PUT",
        body_file = dest,
        body_size = 1024,
        background = true,
    }, function(res, err)
        up_res, up_err = res, err
    end)
    captured_opts.on_done({ ok = false, code = 507, headers = {}, body = '{"error":"quota"}', err = "HTTP 507" })
    Assert.is_nil(up_err, "服务器拒绝不是传输层错误")
    Assert.not_nil(up_res)
    Assert.eq(up_res.code, 507)
    Assert.eq(up_res.body, '{"error":"quota"}')

    -- 传输层失败没有 code：照旧 cb(nil, err)。
    up_res, up_err = "unset", nil
    Request.request({
        url = "https://dav.example.test/books/big.epub",
        method = "PUT",
        body_file = dest,
        body_size = 1024,
        background = true,
    }, function(res, err)
        up_res, up_err = res, err
    end)
    captured_opts.on_done({ ok = false, err = "timeout" })
    Assert.is_nil(up_res)
    Assert.eq(up_err, "timeout")

    package.preload["workers.job"] = nil
    package.loaded["workers.job"] = nil
    Stubs.flush()
end
