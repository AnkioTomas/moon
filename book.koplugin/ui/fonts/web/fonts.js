/* 字体管理：上传到 $DATA/fonts（逐个传，设备逐个校验安装），列出与删除。接口见 ui/fonts/remote.lua。 */
(function () {
    var panel = el('fontup');
    var input = el('upfile');
    var pick = el('uppick');
    var upState = el('upstate');
    var listState = el('liststate');
    var busy = false;

    function row(f) {
        var r = document.createElement('div');
        r.className = 'setting-row';
        var tx = document.createElement('span');
        tx.className = 'row-text';
        var title = document.createElement('span');
        title.className = 'row-title';
        title.textContent = f.name;
        var subs = [f.id];
        if (f.size) subs.push(fmt(f.size));
        if (f.current) subs.push(t('当前界面字体'));
        if (f.woff) subs.push(t('WOFF 格式，部分界面可能显示不了'));
        var sub = document.createElement('span');
        sub.className = 'row-sub';
        sub.textContent = subs.join(' · ');
        tx.appendChild(title);
        tx.appendChild(sub);
        r.appendChild(tx);
        if (f.kind === 'user') {
            var del = document.createElement('button');
            del.type = 'button';
            del.className = 'btn-outline danger-text';
            del.textContent = t('删除');
            del.onclick = function () { remove(f); };
            r.appendChild(del);
        }
        return r;
    }

    function fill(id, fonts) {
        var box = el(id);
        box.textContent = '';
        fonts.forEach(function (f) { box.appendChild(row(f)); });
    }

    function load() {
        return jfetch('/api/fonts/list').then(function (d) {
            var groups = { user: [], local: [], system: [] };
            (d.fonts || []).forEach(function (f) { (groups[f.kind] || groups.system).push(f); });
            fill('user-list', groups.user);
            fill('local-list', groups.local);
            fill('system-list', groups.system);
            el('local-sum').textContent = t('子文件夹（%1）', groups.local.length);
            el('system-sum').textContent = t('系统字体（%1）', groups.system.length);
            setState(listState, groups.user.length ? '' : t('还没有上传过字体'));
        }).catch(function (err) {
            setState(listState, t('加载失败: %1', err.message || String(err)), 'err');
        });
    }

    function remove(f) {
        var msg = f.current ? t('这是当前界面字体，删除后界面换回默认字体。') : '';
        dialog({ title: t('删除字体「%1」？', f.name), msg: msg, ok: t('删除'), danger: true }).then(function (yes) {
            if (!yes) return;
            jfetch('/api/fonts/remove', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ name: f.id }),
            }).then(load).catch(function (err) {
                setState(listState, t('删除失败: %1', err.message || String(err)), 'err');
            });
        });
    }

    function upload(files) {
        if (busy || !files.length) return;
        busy = true;
        pick.disabled = true;
        var failed = [];
        var i = 0;
        function next() {
            if (i >= files.length) {
                busy = false;
                pick.disabled = false;
                if (failed.length) setState(upState, failed.join('\n'), 'err');
                else setState(upState, t('已安装 %1 个字体 ✓', files.length), 'ok');
                return load();
            }
            var file = files[i++];
            setState(upState, t('正在上传并安装 %1（%2）…', file.name, fmt(file.size)));
            return jfetch('/api/fonts/upload?name=' + encodeURIComponent(file.name), { method: 'POST', body: file })
                .catch(function (err) { failed.push(file.name + ': ' + (err.message || String(err))); })
                .then(next);
        }
        next();
    }

    pick.onclick = function () { if (!busy) input.click(); };
    input.onchange = function () {
        upload(Array.prototype.slice.call(input.files));
        input.value = '';
    };
    panel.addEventListener('dragover', function (event) {
        event.preventDefault();
        if (event.dataTransfer) event.dataTransfer.dropEffect = busy ? 'none' : 'copy';
    });
    panel.addEventListener('drop', function (event) {
        event.preventDefault();
        upload(Array.prototype.slice.call((event.dataTransfer && event.dataTransfer.files) || []));
    });

    load();
})();
