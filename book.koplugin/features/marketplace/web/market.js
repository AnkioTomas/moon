/* 应用市场页：直接读商店公开接口展示，安装/删除交给本机 /api/market/*，由设备自己下载。 */
(function () {
    var PAGE_SIZE = 20;
    var ERRORS = {
        busy: '正在安装另一个，请稍候', no_release: '没有可安装的压缩包', asset: '有多个安装包，请选定一个',
        reserved: '不能动月读本身', missing: '月读上已经没有它了', delete: '删除失败', not_found: '市场里没有这个文件',
        network: '月读连不上应用市场', download: '下载失败', uid: '编号无效', plugin_root: '月读找不到插件目录',
        no_beautify: '月读未安装或未启用月华美化', beautify_in_use: '主题正在使用，请先换一套再删', import: '主题导入失败',
        queue_full: '月读上的任务太多了，请稍后再试', cancelled: '已取消', unsafe_url: '下载地址无效，已拒绝',
        forbidden: '应用市场暂时拒绝访问', rate_limit: '请求过于频繁，请稍后再试', not_json: '应用市场返回了无效数据',
        install_failed: '安装失败', empty: '应用市场返回了空列表'
    };
    var KIND_NAME = { plugin: '插件', font: '字体', theme: '主题' };
    var THEME_CATS = [['', '全部'], ['full', '整套'], ['wallpaper', '壁纸'], ['lockscreen', '锁屏'], ['ime', '输入法'], ['widget', '组件'], ['other', '其他']];
    var FONT_CATS = [['', '全部'], ['song', '宋体'], ['hei', '黑体'], ['kai', '楷体'], ['yuan', '圆体'], ['other', '其他']];
    var HUES = [210, 12, 150, 270, 36, 190, 330, 100];

    var tab = 'plugin';
    var cat = '';
        var store = '';
    var page = 1;
    var total = 0;
    var items = [];
    var pluginCats = [['', '全部']];
    var local = { device: {}, plugins: [], fonts: [], themes: [], jobs: {} };
    var waiting = {};
    var loadSeq = 0;
    var timer = null;
    var searching = null;

    function $(id) { return document.getElementById(id); }

    function h(tag, cls, text) {
        var n = document.createElement(tag);
        if (cls) n.className = cls;
        if (text != null) n.textContent = text;
        return n;
    }

    function toast(text, bad) {
        var n = h('div', 'mk-toast' + (bad ? ' err' : ''), text);
        $('mk-toasts').appendChild(n);
        setTimeout(function () { n.remove(); }, bad ? 6000 : 3500);
    }

    function api(path) {
        return fetch(store + '/api/v1/store/' + path, { cache: 'no-store' }).then(function (r) {
            if (!r.ok) throw new Error('HTTP ' + r.status);
            return r.json();
        });
    }

    // 设备端空表会编成 {}。当数组用会在画行时抛错，外层 catch 会把它说成断网。
    function asList(value) {
        return Array.isArray(value) ? value : [];
    }

    function abs(url) { return !url ? '' : (url.charAt(0) === '/' ? store + url : url); }
    function title(e) { return e.title || e.name || e.filename || e.uid; }
    function hue(s) {
        var n = 0;
        for (var i = 0; i < s.length; i++) n = (n * 31 + s.charCodeAt(i)) >>> 0;
        return HUES[n % HUES.length];
    }

    function pluginLocal(uid) {
        for (var i = 0; i < local.plugins.length; i++) if (local.plugins[i].uid === uid) return local.plugins[i];
        return null;
    }

    // 已装标识：插件是目录名，字体是文件名，主题是主题名；没装返回空串。
    function localId(kind, e) {
        if (kind === 'plugin') {
            var p = pluginLocal(e.uid);
            return p ? p.name : '';
        }
        if (kind === 'font') return local.fonts.indexOf(e.filename) >= 0 ? e.filename : '';
        return local.themes.indexOf(e.name) >= 0 ? e.name : '';
    }

    function busyOf(uid) {
        return Object.keys(waiting).some(function (id) { return waiting[id].uid === uid; });
    }

    function kindOf(e) { return e.type === 'font' || /^f_/.test(e.uid) ? 'font' : (/^t_/.test(e.uid) ? 'theme' : 'plugin'); }

    // ── 侧栏：类型 + 分类 ──
    var TABS = [['plugin', '插件'], ['font', '字体'], ['theme', '主题'], ['mine', '已安装']];

    function sideButton(label, active, badge, onclick) {
        var b = h('button');
        b.type = 'button';
        b.className = active ? 'active' : '';
        b.appendChild(h('span', 'g-name', label));
        if (badge) b.appendChild(h('span', 'g-badge', String(badge)));
        b.onclick = onclick;
        return b;
    }

    function paintTabs() {
        var box = $('mk-tabs');
        box.textContent = '';
        var n = local.plugins.length + local.fonts.length + local.themes.length;
        TABS.forEach(function (x) {
            box.appendChild(sideButton(x[1], tab === x[0], x[0] === 'mine' ? n : 0, function () { switchTab(x[0]); }));
        });
    }

    function paintCats() {
        var box = $('mk-cats');
        box.textContent = '';
        var list = tab === 'plugin' ? pluginCats : (tab === 'font' ? FONT_CATS : (tab === 'theme' ? THEME_CATS : []));
        box.hidden = !list.length;
        document.querySelector('.mk-cat-title').hidden = !list.length;
        list.forEach(function (c) {
            box.appendChild(sideButton(c[1], c[0] === cat, 0, function () { cat = c[0]; paintCats(); load(true); }));
        });
    }

    function paintDevice() {
        var d = local.device || {};
        $('mk-device').textContent = [d.name, d.moon ? '月读 ' + d.moon : ''].filter(Boolean).join(' · ');
        paintTabs();
    }

    function switchTab(next) {
        if (next === tab) return;
        tab = next;
        cat = '';
        $('mk-kind').hidden = tab !== 'plugin';
        $('mk-sort').hidden = tab !== 'plugin';
        paintTabs();
        paintCats();
        load(true);
    }

    // ── 列表行 ──
    function iconNode(kind, e, name) {
        var ic = h('div', 'mk-icon');
        if (kind !== 'plugin' && e && e.preview_url) {
            var img = h('img');
            img.alt = '';
            img.loading = 'lazy';
            img.src = abs(e.preview_url);
            img.onerror = function () { img.remove(); ic.textContent = kind === 'font' ? 'Aa' : '🎨'; };
            ic.appendChild(img);
            return ic;
        }
        if (kind === 'font') {
            ic.className += ' is-font';
            ic.textContent = 'Aa';
        } else {
            ic.textContent = Array.from(name)[0] || '?';
            ic.style.background = 'hsl(' + hue(name) + ',45%,48%)';
        }
        return ic;
    }

    function row(kind, e, opts) {
        var tr = h('tr', opts.open ? 'is-open' : '');
        var name = opts.name || title(e);
        var ico = h('td', 'ico');
        ico.appendChild(iconNode(kind, e, name));
        var n = h('td', 'n');
        n.appendChild(h('span', 'f-title', name));
        n.appendChild(h('span', 'f-sub', opts.sub || ''));
        var meta = h('td', 'meta');
        (opts.badges || []).forEach(function (b) { meta.appendChild(h('span', 'mk-badge' + (b[1] ? ' ' + b[1] : ''), b[0])); meta.appendChild(document.createTextNode(' ')); });
        var ops = h('td', 'ops');
        tr.appendChild(ico);
        tr.appendChild(n);
        tr.appendChild(meta);
        tr.appendChild(ops);
        if (opts.open) tr.onclick = opts.open;
        return { tr: tr, ops: ops };
    }

    function fillOps(ops, kind, e) {
        if (busyOf(e.uid)) {
            ops.appendChild(h('span', 'mk-spin'));
            ops.appendChild(document.createTextNode('处理中…'));
            return;
        }
        var have = localId(kind, e);
        var upd = kind === 'plugin' && have && pluginLocal(e.uid).update;
        if (have) {
            var del = h('button', 'is-quiet', '删除');
            del.type = 'button';
            del.onclick = function (ev) { ev.stopPropagation(); confirmRemove(kind, e, have); };
            ops.appendChild(del);
            ops.appendChild(document.createTextNode(' '));
        }
        var go = h('button', 'primary', !have ? '安装' : (upd ? '更新' : '重装'));
        go.type = 'button';
        go.onclick = function (ev) { ev.stopPropagation(); startInstall(kind, e); };
        ops.appendChild(go);
    }

    function marketRow(kind, e) {
        var have = localId(kind, e);
        var upd = kind === 'plugin' && have && pluginLocal(e.uid).update;
        var badges = [];
        if (upd) badges.push(['有新版本', 'is-warn']);
        else if (have) badges.push(['已安装', 'is-ok']);
        if (kind === 'plugin') {
            if (e.featured) badges.push(['精选', 'is-accent']);
            if (e.category_name) badges.push([e.category_name, 'is-accent']);
            if (e.kind === 'koreader') badges.push(['KOReader']);
            if (e.stars) badges.push(['★ ' + e.stars]);
            if (!(e.release_assets || []).length) badges.push(['无安装包', 'is-warn']);
        } else {
            if (e.category_name) badges.push([e.category_name, 'is-accent']);
            if (e.size_label) badges.push([e.size_label]);
        }
        var sub = kind === 'plugin'
            ? [e.version, e.summary].filter(Boolean).join(' · ')
            : [e.author, e.pack_version].filter(Boolean).join(' · ') || (e.note || '');
        var r = row(kind, e, { sub: sub, badges: badges, open: function () { openDetail(kind, e); } });
        fillOps(r.ops, kind, e);
        return r.tr;
    }

    function message(head, sub, retry) {
        var tbody = $('mk-list');
        tbody.textContent = '';
        var tr = h('tr', 'is-empty');
        var td = h('td', 'empty mk-empty');
        td.colSpan = 4;
        td.appendChild(h('strong', '', head));
        td.appendChild(h('div', '', sub || ''));
        if (retry) {
            var b = h('button', 'primary', '重试');
            b.type = 'button';
            b.onclick = retry;
            td.appendChild(b);
        }
        tr.appendChild(td);
        tbody.appendChild(tr);
    }

    function skeleton() {
        var tbody = $('mk-list');
        tbody.textContent = '';
        for (var i = 0; i < 8; i++) {
            var tr = h('tr', 'is-skel');
            var td = h('td');
            td.colSpan = 4;
            td.appendChild(h('span', 'bar'));
            tr.appendChild(td);
            tbody.appendChild(tr);
        }
    }

    function paint() {
        if (tab === 'mine') {
            $('mk-pager').hidden = true;
            return paintMine();
        }
        var tbody = $('mk-list');
        tbody.textContent = '';
        var pages = Math.max(1, Math.ceil(total / PAGE_SIZE));
        $('mk-count').textContent = total ? '共 ' + total + ' 项' : '';
        $('mk-pager').hidden = pages <= 1;
        $('mk-page-label').textContent = page + ' / ' + pages;
        $('mk-prev').disabled = page <= 1;
        $('mk-next').disabled = page >= pages;
        if (!items.length) return message('没有找到', '换个关键词或分类试试');
        items.forEach(function (e) { tbody.appendChild(marketRow(tab, e)); });
    }

    // ── 已安装：直接用设备上报的清单 ──
    function paintMine() {
        var tbody = $('mk-list');
        tbody.textContent = '';
        var q = $('mk-q').value.trim().toLowerCase();
        var count = 0;
        function section(label, kind, list, subOf) {
            list = list.filter(function (x) { return !q || String(x.name || x).toLowerCase().indexOf(q) >= 0; });
            if (!list.length) return;
            var tr = h('tr', 'sec');
            var td = h('td', '', label + ' · ' + list.length);
            td.colSpan = 4;
            tr.appendChild(td);
            tbody.appendChild(tr);
            list.forEach(function (x) {
                var name = x.name || x;
                var badges = x.update ? [['有新版本', 'is-warn']] : [];
                var r = row(kind, null, { name: name, sub: subOf(x), badges: badges });
                var del = h('button', 'is-quiet', '删除');
                del.type = 'button';
                del.onclick = function () { confirmRemove(kind, { uid: name, name: name }, name); };
                r.ops.appendChild(del);
                tbody.appendChild(r.tr);
                count++;
            });
        }
        section('插件', 'plugin', local.plugins, function (p) { return p.version || ''; });
        section('字体', 'font', local.fonts, function () { return ''; });
        section('主题', 'theme', local.themes, function () { return ''; });
        $('mk-count').textContent = count ? '共 ' + count + ' 项' : '';
        if (!count) message('这里还没有东西', '去插件、字体、主题里挑一个装上吧');
    }

    // ── 加载 ──
    function listUrl() {
        var q = $('mk-q').value.trim();
        var p = { plugin: 'plugins', font: 'fonts', theme: 'themes' }[tab] + '?page=' + page + '&pageSize=' + PAGE_SIZE;
        if (q) p += '&q=' + encodeURIComponent(q);
        if (cat) p += '&category=' + encodeURIComponent(cat);
        if (tab === 'plugin') {
            if ($('mk-kind').value) p += '&kind=' + $('mk-kind').value;
            p += '&sort=' + $('mk-sort').value;
        }
        return p;
    }

    function load(reset) {
        if (tab === 'mine') { paint(); return; }
        var seq = ++loadSeq;
        if (reset) page = 1;
        $('mk-count').textContent = '';
        $('mk-pager').hidden = true;
        skeleton();
        api(listUrl()).then(function (data) {
            if (seq !== loadSeq) return;
            items = asList(data.data);
            $('mk-list').parentNode.scrollTop = 0;
            total = data.count || 0;
            paint();
        }, function () {
            if (seq !== loadSeq) return;
            message('连不上应用市场', '请确认设备能上网', function () { load(true); });
        });
    }

    function refresh() {
        return jfetch('/api/market/state').then(function (data) {
            local = data;
            local.plugins = asList(data.plugins);
            local.fonts = asList(data.fonts);
            local.themes = asList(data.themes);
            Object.keys(waiting).forEach(function (id) {
                var job = (data.jobs || {})[id];
                if (!job || (job.state !== 'done' && job.state !== 'failed')) return;
                var w = waiting[id];
                delete waiting[id];
                if (job.state === 'done') toast((w.op === 'remove' ? '已删除：' : '已安装：') + w.name);
                else toast(w.name + '：' + (ERRORS[job.error] || job.error || '失败'), true);
            });
            paintDevice();
            paintUpAll();
            paint();
        }).catch(function () {}).then(function () {
            if (timer) clearTimeout(timer);
            timer = setTimeout(refresh, Object.keys(waiting).length ? 2000 : 15000);
        });
    }

    // ── 顶栏右侧操作 ──
    function pending() { return local.plugins.filter(function (p) { return p.update && p.uid && !busyOf(p.uid); }); }
    function paintUpAll() {
        var n = pending().length;
        $('mk-upall').hidden = !n;
        $('mk-upall').textContent = '更新全部（' + n + '）';
    }

    // ── 动作 ──
    function send(op, kind, e, id, asset) {
        var body = { kind: kind, uid: id, name: title(e) };
        if (asset) body.asset = asset;
        jfetch('/api/market/' + op, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(body)
        }).then(function (data) {
            waiting[data.id] = { uid: e.uid, name: title(e), op: op };
            toast('已发给月读，请稍候…');
            paint();
            refresh();
        }).catch(function (err) {
            toast((err && (ERRORS[err.message] || err.message)) || '操作失败', true);
        });
    }

    function startInstall(kind, e, fromDetail) {
        var assets = (e.release_assets || []).map(function (a) { return a.name; }).filter(Boolean);
        if (kind === 'plugin' && assets.length > 1) return openDetail(kind, e, true);
        send('install', kind, e, e.uid, assets[0] || '');
    }

    function confirmRemove(kind, e, id) {
        modal(function (box, close) {
            box.appendChild(h('h2', '', '删除「' + title(e) + '」？'));
            box.appendChild(h('p', '', '会从月读上移除这个' + KIND_NAME[kind] + '，需要时可以再装回来。'));
            var btns = h('div', 'btns');
            var no = h('button', '', '取消');
            var yes = h('button', 'danger', '删除');
            no.type = yes.type = 'button';
            no.onclick = close;
            yes.onclick = function () { close(); send('remove', kind, e, id); };
            btns.appendChild(no);
            btns.appendChild(yes);
            box.appendChild(btns);
        }, true);
    }

    // ── 弹窗 ──
    function modal(build, small) {
        var ov = $('mk-overlay');
        var box = $('mk-dialog');
        box.textContent = '';
        function close() {
            ov.classList.remove('on');
            ov.hidden = true;
            document.removeEventListener('keydown', onKey);
        }
        function onKey(ev) { if (ev.key === 'Escape') close(); }
        ov.onclick = function (ev) { if (ev.target === ov) close(); };
        document.addEventListener('keydown', onKey);
        build(box, close);
        ov.hidden = false;
        ov.classList.add('on');
        return close;
    }

    function openDetail(kind, e, needAsset) {
        modal(function (box, close) {
            box.appendChild(h('h2', '', title(e)));
            var bits = kind === 'theme'
                ? [e.author, e.pack_version, e.category_name, e.size_label]
                : [e.version, e.owner || e.category_name, e.size_label];
            box.appendChild(h('div', 'mk-sub', bits.filter(Boolean).join(' · ')));
            var body = box;
            if (kind !== 'plugin' && e.preview_url) {
                var img = h('img', 'mk-big');
                img.alt = '';
                img.src = abs(e.preview_url);
                body.appendChild(img);
            }
            body.appendChild(h('p', 'mk-sum', e.summary || e.note || ''));
            var assets = (e.release_assets || []).filter(function (a) { return a && a.name; });
            var chosen = assets[0] ? assets[0].name : '';
            if (kind === 'plugin' && assets.length > 1) {
                body.appendChild(h('div', 'mk-label', needAsset ? '这个插件有多个安装包，请选一个' : '安装包'));
                var list = h('div', 'mk-assets');
                assets.forEach(function (a, i) {
                    var lab = h('label', 'mk-asset');
                    var r = h('input');
                    r.type = 'radio';
                    r.name = 'mk-asset';
                    r.checked = i === 0;
                    r.onchange = function () { chosen = a.name; };
                    lab.appendChild(r);
                    lab.appendChild(h('span', '', a.name));
                    list.appendChild(lab);
                });
                body.appendChild(list);
            }
            var readme = h('pre', 'mk-readme');
            if (kind === 'plugin') {
                body.appendChild(h('div', 'mk-label', '说明'));
                readme.textContent = '加载中…';
                body.appendChild(readme);
                api('plugins/' + encodeURIComponent(e.uid)).then(function (d) {
                    var x = (d && d.data) || {};
                    readme.textContent = (x.readme && x.readme.text) || x.description || e.summary || '暂无说明';
                }).catch(function () { readme.textContent = '说明加载失败'; });
            }
            var btns = h('div', 'btns');
            var cl = h('button', '', '关闭');
            cl.type = 'button';
            cl.onclick = close;
            btns.appendChild(cl);
            if (!busyOf(e.uid)) {
                var have = localId(kind, e);
                var upd = kind === 'plugin' && have && pluginLocal(e.uid).update;
                var go = h('button', 'primary', !have ? '安装到月读' : (upd ? '更新' : '重装'));
                go.type = 'button';
                go.onclick = function () { close(); send('install', kind, e, e.uid, chosen); };
                btns.appendChild(go);
            }
            box.appendChild(btns);
        });
    }

    // ── 事件 ──
    $('mk-q').addEventListener('input', function () {
        clearTimeout(searching);
        searching = setTimeout(function () { load(true); }, 350);
    });
    $('mk-sort').addEventListener('change', function () { load(true); });
    $('mk-kind').addEventListener('change', function () { load(true); });
    $('mk-refresh').addEventListener('click', function () { refresh(); load(false); toast('已刷新'); });
    $('mk-upall').addEventListener('click', function () {
        var list = pending();
        if (!list.length) return;
        list.forEach(function (p) { send('install', 'plugin', { uid: p.uid, title: p.name }, p.uid, ''); });
    });
    $('mk-prev').addEventListener('click', function () { if (page > 1) { page--; load(false); } });
    $('mk-next').addEventListener('click', function () { page++; load(false); });

    // ── 启动 ──
    paintTabs();
    paintCats();
    jfetch('/api/market/info').then(function (d) {
        store = String((d && d.store) || '').replace(/\/+$/, '');
        refresh();
        load(true);
        api('categories').then(function (d2) {
            (d2.data || []).forEach(function (c) { pluginCats.push([c.code, c.name]); });
            if (tab === 'plugin') paintCats();
        }).catch(function () {});
    }).catch(function () {
        message('连不上月读', '请回到远程管理首页确认设备在线', function () { location.reload(); });
    });
})();
