# 143 真机压力测试执行手册

给按步骤执行的测试者。目标不是「页面能打开」，而是在极限操作下把内存持续上涨、操作卡住、空闲 CPU 不回落、进程被系统杀掉逼出来。每一项都要留下数字和日志摘录。没留下证据的项记「未测」，不要记「通过」。

设备是 143，一台固件 5.12.2.2 的 Kindle Basic（600×800），不是 Paperwhite。SSH：`root@192.168.100.143`，端口 2222。`ping` 失败时 SSH 仍可能通，以 SSH 为准。SSH 超时就停下来报告「143 不在线」，不要改去别的设备。

---

## 1. 红线

- 先备份设备上的插件和数据，测完不要自行还原，等用户说。
- 书源只测设备上已经登录的，不登出、不换号、不重新登录。
- 不要用 `kill` 杀 `reader.lua`。重启只用仓库里的 `tools/kindle_restart.sh`。
- 不要提交、不要推送 git。未跟踪的 `cs.lua` 和空的 `tests/zymk_debug_spec.lua` 不打包、不提交。
- 不要为了凑「有兽焉 / 米菲兔秋季」去下载主题。143 上没有这两套，缺口单独记。
- 截图里如果出现账号、书架隐私，交付前打码。
- 屏幕花了、进程被杀、SSH 断了，先保存日志和截图，再继续。不要重启来「恢复现场」直到证据已拷走。

---

## 2. 这台机器已经知道的事实

写计划时核对过的数字。开测时重新采一遍，用新数字做基线，不要沿用下面的旧值当通过线。

| 项 | 值 |
|---|---|
| 型号线索 | FBInk「Bourbon on Wario」，固件 `038-juno_120202_bourbon_wario-379151`，5.12.2.2 |
| 屏幕 | 600×800，8bpp，framebuffer rotation 3，stride 608 |
| 内存 | MemTotal 254828 kB，没有 swap |
| `/proc/meminfo` | 这份内核没有 `MemAvailable`。可用内存用 `MemFree + Buffers + Cached` 估算 |
| 插件目录 | `/mnt/us/koreader/plugins/book.koplugin` |
| 数据目录 | `/mnt/us/koreader/.moon`，日志 `/mnt/us/koreader/.moon/book.log` |
| 已有备份 | `/mnt/us/moon-stress-backup-20261209-032451`（约 51.5 MB：插件 13.6 MB，`.moon` 37.9 MB，sqlite 做过 `.backup` 且 integrity ok） |
| 被换下的旧插件 | `/mnt/us/koreader/plugins/book.koplugin.pre-stress`。名字不以 `.koplugin` 结尾，KOReader 不会加载它 |
| 当前包 | 本地 `main` 的 `b20ed38a`（壁纸按目标尺寸解码）。包会去掉 `types/`、`demo/`、`features/demo/` |
| 书架 | 未删除：本地 61 本，`18ta` 2 本。另有大量已删除行，不要把已删除的算进书架规模 |
| 美化主题 | 设备上见过：故宫熊猫、苔猫、月读默认。没有「有兽焉」「米菲兔秋季」 |
| 故宫熊猫素材 | `wall.jpg` 1012×1350；`reader_page.png`、`page_frame.png` 1080×1440。比用户反馈里约 36 MB 的 pixmap 小 |
| 历史 Killed | `crash.log` 里已有 5 行 `Killed`。判定只看**新增**，基线要在开测时重数 |
| 桌面底栏（143 实见） | 首页、图书馆、订阅、书城、统计、设置。旧计划写的「书库 / 洞察」以设备上的字为准 |

重启脚本曾经在拉起时打出：

```text
/var/tmp/koreader.sh: /mnt/us/koreader/libkohelper.sh: line 64: syntax error: unexpected end of file (expecting "}")
```

之后 `reader.lua` 仍在跑，月读也启动了，但日志有 `wake: previous session did not exit cleanly`。所以：重启日志里的这句语法错误要记下来；进程在、月读起来了，才能继续。进程不在，停止并报告，不要手动 kill。

界面驱动：设备上有 `/mnt/us/koreader/patches/2-zz-emu-driver.lua`。往 `/dev/input/event1` 写触摸事件，KOReader 收不到。只用驱动的 `D.tap` / `D.hold` / `D.swipe`。

壁纸开关：设置 → 外观区域的「月华美化」→ 主题 →「混搭」→ 壁纸分类 → 右侧眼睛。成功时日志类似 `moonbeautify theme part toggled 故宫熊猫/wallpaper on`。一轮安排了 10 次点击，命令立刻返回 `scheduled`，实际日志只记到 6 次开关，结束状态是「未启用」。`crash_killed` 仍是 5。reader RSS 从约 66 MB 升到约 73–74 MB。这只说明这一轮没有新增 Killed，不能写成「壁纸压力已通过」。

之后连续点左上角返回，屏幕上出现 KOReader 顶栏和快捷面板，下半屏是竖条状的封面和文字残影。当时没有新增 Killed。这项记为「画面异常，未定性」，后面第 12 节要求单独复现并截图。

---

## 3. 连接

在用户的 Mac 上：

```bash
ssh -o ConnectTimeout=8 -o StrictHostKeyChecking=no -o BatchMode=yes -p 2222 root@192.168.100.143 'echo ok; date "+%F %T %Z"'
```

不通就结束本轮，报告超时原文。

拷文件不要用会卡住的 `scp -O`。用：

```bash
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 'cat /tmp/moon-shots/NAME.png' > /Users/ankio/moon-143-stress/NAME.png
```

设备时钟和月读日志里同时出现过 UTC 和北京时间。每个时间戳旁边保留原文，并记下当时设备 `date` 的输出。不要先换算再覆盖原文。

---

## 4. 推送前（已做过的不要重做，除非备份丢了）

仓库：`/Users/ankio/Documents/SourceCode/Java/moon`。

1. `git status -sb` 和 `git log -1 --oneline`。确认 HEAD 含 `b20ed38a`。若有别的未提交改动，先问用户要不要打进包，不要擅自包含。
2. 看备份还在不在：

```bash
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 'ls -ld /mnt/us/moon-stress-backup-20261209-032451 /mnt/us/koreader/plugins/book.koplugin.pre-stress'
```

备份在，就不要再覆盖它。备份不在，新建一个带时间戳的目录，同时备份 `book.koplugin` 和 `.moon`。sqlite 用 `sqlite3 ... ".backup ..."`，不要直接复制正在写的库。

3. 打包：

```bash
cd /Users/ankio/Documents/SourceCode/Java/moon
tools/package.sh "" /tmp/moon-143-pkg/book.koplugin.zip
```

4. 确认包里有按尺寸解码：解压后的 `book.koplugin/ui/themes/widgets/image/core.lua` 应有 `fitDecodeSize` 和 `ensureDecodeBudget`。
5. 若设备上的插件还不是这个包，再替换。替换前把当前插件挪到不带 `.koplugin` 后缀的名字。
6. 重启：

```bash
cd /Users/ankio/Documents/SourceCode/Java/moon
tools/kindle_restart.sh 192.168.100.143
```

大约 40 秒。它会先休眠落盘再拉起。SSH 跑在 KOReader 里，所以设备端脚本必须脱离会话。看 `/tmp/ko_restart.log`。然后确认：

```bash
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 'ps | grep reader.lua | grep -v grep; tail -20 /tmp/ko_restart.log'
```

---

## 5. 监控（全程挂着，中途不要停）

Mac 上的样例脚本在 `/Users/ankio/moon-143-stress/monitor.sh`。它直接读 `MemAvailable`，这台内核没有这一项，那一列会是空的。用下面这份，估算可用内存，并分开统计 reader 进程：

```sh
#!/bin/sh
# 每 5 秒一行。放到设备 /tmp/monitor.sh，后台运行。
OUT=/tmp/moon_stress_monitor.log
echo "start $(date '+%F %T %Z')" >> "$OUT"
prev_total=0
prev_idle=0
while true; do
  ts=$(date '+%F %T')
  memfree=$(awk '/^MemFree:/{print $2}' /proc/meminfo)
  buffers=$(awk '/^Buffers:/{print $2}' /proc/meminfo)
  cached=$(awk '/^Cached:/{print $2}' /proc/meminfo)
  est=$(( ${memfree:-0} + ${buffers:-0} + ${cached:-0} ))
  rss=0
  pids=""
  for p in $(pidof reader.lua 2>/dev/null); do
    r=$(awk '/VmRSS/{print $2}' /proc/$p/status 2>/dev/null)
    rss=$((rss + ${r:-0}))
    pids="$pids $p"
  done
  set -- $(awk '/^cpu /{print $2,$3,$4,$5,$6,$7,$8}' /proc/stat)
  user=$1; nice=$2; sys=$3; idle=$4; iow=$5; irq=$6; sirq=$7
  total=$((user+nice+sys+idle+iow+irq+sirq))
  idle_all=$((idle+iow))
  dt=$((total-prev_total))
  di=$((idle_all-prev_idle))
  if [ "$prev_total" -ne 0 ] && [ "$dt" -gt 0 ]; then
    cpu=$(( (100*(dt-di))/dt ))
  else
    cpu=0
  fi
  prev_total=$total
  prev_idle=$idle_all
  oom=$(dmesg 2>/dev/null | grep -c -i -e oom-killer -e 'Out of memory')
  killed=$(grep -c '^Killed' /mnt/us/koreader/crash.log 2>/dev/null)
  echo "$ts est_avail_kb=$est memfree_kb=$memfree reader_rss_kb=$rss cpu_pct=$cpu oom_lines=$oom crash_killed=$killed pids=$pids" >> "$OUT"
  sleep 5
done
```

启动：

```bash
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 'pidof -x monitor.sh || (setsid sh /tmp/monitor.sh </dev/null >/dev/null 2>&1 &)'
```

若 `pidof -x` 不存在，用 `ps | grep monitor.sh | grep -v grep`。

每个操作开始前、结束后、结束后再静置 60 秒，各记一行监控。另外抓这些日志的**增量**（用行号，不要只看 tail 的感觉）：

```bash
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 '
echo ===crash===
grep -n "^Killed" /mnt/us/koreader/crash.log
echo ===dmesg oom===
dmesg | grep -i -e oom -e "Out of memory" | tail -20
echo ===moon===
grep -n -e "previous session did not exit cleanly" -e "book.perf" -e "memory insufficient" -e "wallpaper decode failed" -e "theme part toggled" /mnt/us/koreader/.moon/book.log | tail -40
'
```

`book.perf slow` 在单步 ≥100 ms 时记 info。分段计时 `book.perf <label> <总ms> ms` 在总耗时达到该处阈值时记 warn。把 ≥1000 ms 的行单独列出来。

设备上的「运行状态」用来对照：设置 → 我的设备 → 本机。看进程 RSS、CPU、Lua 堆估算。Lua 堆按模块分析要几百毫秒，只在空闲时点一次，不要在压力循环里反复点。

---

## 6. 怎么点屏幕

驱动每 0.3 秒读 `/tmp/ko_cmd.lua`，在 KOReader 主循环里执行，结果写 `/tmp/ko_out.txt`，首行 `OK` 或 `ERR`。心跳是 `/tmp/ko_emu_beat.txt`。心跳长时间不变，说明主循环卡住或进程没了，这时去对监控里的 pid 和 Killed，不要继续点。

从 Mac 投递（把命令文件送到设备的 `/tmp/ko_cmd.lua`）：

```bash
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 'rm -f /tmp/ko_out.txt; cat > /tmp/ko_cmd.lua' << 'LUA'
return D.top()
LUA
sleep 1
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 'cat /tmp/ko_out.txt'
```

`D.tap(x,y)`、`D.hold(x,y)`、`D.swipe(x,y,dir,dist)` 用的是屏幕绝对坐标。子控件自己的相对坐标不能直接拿来点。必须用控件的 `dimen.x`、`dimen.y`。

先列出带文字的控件和绝对位置，再点中心：

```lua
local UIManager = require("ui/uimanager")
local lines, seen = {}, {}
local function label(w)
  if type(w) ~= "table" then return "" end
  local t = w.text or w.title
  if type(t) == "string" and t ~= "" then return t end
  if type(w.text_widget) == "table" then return label(w.text_widget) end
  return ""
end
local function walk(w, depth)
  if type(w) ~= "table" or seen[w] or depth > 16 then return end
  seen[w] = true
  local d = w.dimen
  local lab = label(w):gsub("%s+", " ")
  if d and (d.w or 0) > 8 and (d.h or 0) > 8 and lab ~= "" then
    lines[#lines + 1] = string.format("%d,%d %dx%d %s", d.x or 0, d.y or 0, d.w, d.h, lab)
  end
  for i = 1, #w do walk(w[i], depth + 1) end
end
for i = #UIManager._window_stack, 1, -1 do
  lines[#lines + 1] = "-- stack " .. tostring(UIManager._window_stack[i].widget.name or UIManager._window_stack[i].widget.title or "?")
  walk(UIManager._window_stack[i].widget, 0)
end
return table.concat(lines, "\n")
```

点的坐标 = `(x + w/2, y + h/2)`。点完再 `D.top()`，确认窗口栈变了。没变就是点空了，换坐标，不要把「没反应」写成功能失败，除非坐标已经核对过。

截图会截到残影。先全屏重绘再截：

```lua
local U = require("ui/uimanager")
U:setDirty("all", "full")
U:forceRePaint()
return 1
```

等约 1.5 秒，再：

```lua
require("ui/uimanager"):forceRePaint()
return D.shot("step_name")
```

图在设备 `/tmp/moon-shots/`。

重复点击如果用 `scheduleIn`，命令返回 `scheduled` 只表示排上了，不表示做完了。进度写到单独文件，轮询那个文件：

```lua
local U = require("ui/uimanager")
local path = "/tmp/stress_progress.txt"
local f = io.open(path, "w"); f:write("start\n"); f:close()
local n, total = 0, 10
local function step()
  n = n + 1
  D.tap(508, 204) -- 换成当前控件中心，不要照抄
  local o = io.open(path, "a"); o:write("tap " .. n .. " " .. os.date("%H:%M:%S") .. "\n"); o:close()
  if n < total then U:scheduleIn(2.5, step) else
    local e = io.open(path, "a"); e:write("done\n"); e:close()
  end
end
U:scheduleIn(0.2, step)
return "scheduled"
```

做完以进度文件出现 `done` 为准，并且用日志里的开关次数核对。两者不一致，以日志和屏幕为准，并在报告里写明差了几次。

---

## 7. 基线

冷启动到首页之后，什么都不点，静置 60 秒，记：

- 估算可用内存
- reader RSS 合计
- reader pid 列表
- 系统 CPU
- `crash.log` 的 `Killed` 行数
- dmesg 里 oom 行数
- book.log 里 `previous session did not exit cleanly` 的行数

这组叫 B0。后面所有「上涨」都相对 B0，以及相对该压力段开始前的那一行。

再记壁纸和封面的像素，用来判断有没有压到大图：

```bash
ssh -o StrictHostKeyChecking=no -p 2222 root@192.168.100.143 '
find /mnt/us -type f \( -iname "wall.jpg" -o -iname "reader_page.png" -o -iname "page_frame.png" -o -iname "*.png" -o -iname "*.jpg" \) -size +200k 2>/dev/null | head -40
'
```

对候选图读宽高。PNG 看文件头 IHDR，JPEG 用能用的工具。记下：路径、文件字节数、宽、高、`宽×高×4` 的估算解码峰值（MB）。

`ensureDecodeBudget` 按**原图像素 × 4** 预检，不够就失败并给占位，避免被杀。MuPDF 解 PNG 仍可能先分配全图像素。所以「按目标尺寸解码」降低的是缩放后的常驻位图，不保证 PNG 峰值消失。极限用例必须包含设备上像素最大的那张 PNG，而不只是当前启用的主题。

---

## 8. 每一项怎么测

每一项固定四步：

1. 记下开始前监控行、窗口栈 `D.top()`。
2. 做「普通操作」一次。
3. 做「极限操作」。次数写在表里，中途不要因为「看起来正常」提前停。
4. 离开该界面，静置 60 秒，再记监控。保存一张全屏重绘后的截图。摘录这一段新增的日志。

结果只能是：通过 / 失败 / 未测 / 设备上没有这个入口。失败必须附日志或截图路径。

### 8.1 桌面

底栏以设备显示为准。143 上是：首页、图书馆、订阅、书城、统计、设置。

| 编号 | 入口 | 普通操作 | 极限操作 |
|---|---|---|---|
| D1 | 首页 | 打开，看推荐/统计卡片是否画完 | 首页和其他底栏页来回切 20 次，每次间隔 1 秒 |
| D2 | 图书馆 | 打开书架 | 见 8.2 |
| D3 | 订阅 | 打开订阅列表 | 有网时刷新一次；无网记「无网未刷」，仍要打开列表 |
| D4 | 书城 | 打开 | 进入一个已能打开的分类再返回，重复 10 次 |
| D5 | 统计 | 打开统计 | 切换统计里的时间范围或子页，来回 10 次 |
| D6 | 设置 | 打开设置列表 | 设置列表滑到底再滑回顶，重复 10 次 |

### 8.2 图书馆与书源

| 编号 | 项 | 普通操作 | 极限操作 |
|---|---|---|---|
| L1 | 本地书 | 打开一本本地书到正文，再退回书架 | 退出再进入，共 30 次（与压力场景 S2 合并计数，不要做两遍 30） |
| L2 | 混合书架 | 看本地和在线是否在同一列表 | 快速上下滑，每次滑过至少一屏，连续 30 次滑动 |
| L3 | 封面 | 等封面出来 | 专挑大封面：缓存里较大的图，例如 `/mnt/us/koreader/.moon/cache/local/image/` 下较大的 png。快速滑动 40 次，滑动间隔约 0.4 秒，不要等封面全部加载完再滑下一屏 |
| L4 | 书架刷新 | 增量刷新一次 | 增量 5 次。全量刷新只做 1 次，并且只在有网时做。刷新过程中不要再点别的 |
| L5 | 详情 | 打开一本书的详情 | 详情和书架来回 15 次 |
| L6 | 目录 | 打开章节目录 | 目录滑到底、滑回顶，各 5 次 |
| L7 | 进度 | 记下打开前进度，翻几页，退出再进，看进度是否还在 | 不要求改进度同步到云端。不要登出 |

书源：只打开设置里「启用的书源」「当前书库」「账号」看状态，确认仍是原来的登录。不要点退出登录。

### 8.3 阅读

选一本本地 EPUB 做主路径，再尽量各找一本 TXT、PDF、AZW3/KF8。找不到的格式记「设备上没有」。

| 编号 | 项 | 普通操作 | 极限操作 |
|---|---|---|---|
| R1 | 翻页 | 左右点按或滑动翻页 10 次 | 连续翻页 80 次，间隔约 0.35 秒。记录是否越翻越慢 |
| R2 | 翻页动画 | 打开翻页动画，换一种风格、一档速度，再翻 10 页 | 动画开着连续翻 40 页 |
| R3 | 上下进度条 | 确认上下栏有进度 | 开关进度条各 5 次，每次看是否重绘 |
| R4 | 侧栏 | 呼出阅读侧栏，打开目录/书签/书摘中实际存在的页 | 侧栏打开关闭 20 次 |
| R5 | 夜间与亮度 | 切到夜间再切回 | 夜间和日间来回 10 次。若已开壁纸，这一组要在壁纸开启时再做 10 次 |
| R6 | 排版 | 改一项行距或边距，看正文重排 | 连续改 8 次排版项，每次等正文出来再改下一项 |
| R7 | 书内字体映射 | 打开设置页 | 若能选到替换字体，切换 5 次 |
| R8 | 正文横线 | 仅 EPUB/TXT。开关一次 | 开关 8 次 |
| R9 | 竖排 | 打开竖排阅读 | 竖排和横排来回 6 次，并在竖排下翻页 20 次 |
| R10 | 仿生阅读 | 打开仿生阅读 | 开关 8 次，开着时翻页 20 次 |
| R11 | TXT 转 EPUB 提示 | 打开 TXT，看是否提示转 EPUB | 提示出现就关掉，不要真的转换，除非用户同意 |
| R12 | AZW3/KF8 | 打开一本 AZW3 | 打开、退出 10 次 |
| R13 | 切章 | 下一章一次 | 连续切章 50 次。若全书不足 50 章，到末章后回到前面继续，直到满 50 次。每次记录是否卡住 |

### 8.4 划词

在正文长按选出一个词。菜单上的字以屏幕为准，常见的是词典、百度百科、翻译、高亮、笔记、书摘。没有的按钮记「没有这个按钮」。

| 编号 | 项 | 极限操作 |
|---|---|---|
| S1 | 词典 | 打开再关闭 15 次 |
| S2 | 百科 | 有网才等结果。打开关闭 10 次 |
| S3 | 翻译 | 有网才等结果。打开关闭 10 次 |
| S4 | X-Ray | 打开 X-Ray 面板，关闭，重复 10 次。若有「刷新 X-Ray」，只刷 1 次 |
| S5 | 生僻字/行间标注 | 打开对应显示，翻页 15 次 |
| S6 | 段评 | 有段评标记就点开。打开关闭 10 次。没有标记记「这本书没有段评」 |
| S7 | 高亮与笔记 | 划词后加一条高亮，再从侧栏打开高亮列表。不要删除用户原有笔记 |
| S8 | 书摘分享 | 生成书摘预览，关闭。不要对外发送 |

### 8.5 外观和壁纸（重点）

路径：设置 → 「月华美化」→ 主题 → 「混搭」→ 壁纸。右侧眼睛是开关。点之前用第 6 节的控件列表拿到眼睛的绝对中心。上次成功的大约位置是 `(508, 204)`，只作参考，必须以当次 `dimen` 为准。

| 编号 | 项 | 极限操作 |
|---|---|---|
| W1 | 界面壁纸 | 打开故宫熊猫的界面壁纸，确认背景出现，日志有 `theme part toggled ... wallpaper on`。然后关闭。开关合计 10 次状态变化（开和关都算一次）。每次间隔至少 2 秒，等画面稳定。用日志里的 toggled 行数核对，不要用命令返回的 scheduled |
| W2 | 阅读壁纸 | 若混搭里阅读壁纸是另一块，同样开关各 10 次。然后带着阅读壁纸进入正文，翻页 30 次，再退出 |
| W3 | 夜间 + 壁纸 | 壁纸开着切夜间，再切回，各 6 次 |
| W4 | 大图 | 列出设备上所有主题壁纸的像素。对像素最大的那张做 W1 同样的 10 次开关。若最大的仍明显小于「约 36 MB 解码峰值」（例如 1012×1350×4 ≈ 5.5 MB），报告里写「本机没有用户反馈的那种大图，这条极限没压到」 |
| W5 | 主题切换 | 在已安装主题之间切换 8 次（故宫熊猫、苔猫、月读默认） |

占位图、解码失败日志 `book wallpaper decode failed`、`memory insufficient` 都要摘录。出现占位但进程活着，记「预检拦住了」，不要记成通过，也不要记成被杀。

### 8.6 系统与其它功能

每项至少打开一次，再做右边的重复。打不开就截图并记未打开。

| 编号 | 项 | 去哪找 | 极限操作 |
|---|---|---|---|
| Y1 | 时间 | 设置里的时间、时区 | 打开页面即可，不要改系统时间 |
| Y2 | 电池 | 电池相关页 | 打开即可 |
| Y3 | 输入法 | 输入法设置 | 打开一个搜索框，弹出键盘再收起，10 次。不要提交搜索到会改数据的地方 |
| Y4 | 锁屏密码 | 密码设置 | 只看页面。不要设置新密码，不要清除密码 |
| Y5 | 自动锁屏 / 锁屏图 | 锁屏设置 | 打开预览。不要替换用户锁屏图 |
| Y6 | 蓝牙 | 蓝牙 | 可以进入扫描页。不要配对新设备 |
| Y7 | Cookie | Cookie 存储，或远程管理里的浏览器登录 | 只看状态 |
| Y8 | 远程管理 | 远程管理 | 若服务没开，不要为了测试打开对外端口，除非页面只是状态。用手机宽度检查网页的要求只在改了远程管理网页时适用；这次不改网页就不测移动布局 |
| Y9 | 存储清理 | 存储空间 | 打开并看分类大小。不要删除 |
| Y10 | 插件市场 | 插件市场 | 打开列表。不要安装、不要更新 |
| Y11 | 更新 | 更新 | 只看是否有更新。不要安装 |
| Y12 | 底栏拓展 | 底栏拓展 | 打开设置页 |
| Y13 | 桌面快捷面板 | 从屏幕上沿下拉 | 打开关闭 15 次。若出现下半屏竖条残影，按第 12 节取证 |
| Y14 | 年度回顾 | 年度回顾 | 打开。不要生成后外发 |
| Y15 | 订阅 | 订阅页 | 有网刷新 1 次 |
| Y16 | WebDAV 同步 | 设置 → 月读同步 | 有网才同步 1 次。失败记失败原因，不要改服务器配置 |
| Y17 | 可停用功能 | 功能开关 | 只打开列表。不要停用功能 |
| Y18 | 智能 / 问书 | 智能 | 打开设置。不要发起会联网计费的长请求；若只是本地页，打开即可 |

---

## 9. 压力场景（必须按次数做完）

这些场景和上面的极限操作重叠时，合并计数，在报告里写「已在某编号完成」。

| 编号 | 场景 | 次数 | 怎么做 |
|---|---|---|---|
| P1 | 冷启动到首页 | 3 次完整重启 | 只用 `tools/kindle_restart.sh 192.168.100.143`。每次从脚本开始计时，到首页截图能认出底栏为止。记下 `/tmp/ko_restart.log` 是否又有 libkohelper 语法错误，以及 book.log 是否新增 unclean exit |
| P2 | 进出阅读 | 30 次 | 同一本本地书。进到正文，确认有字，再回到书架。间隔约 1 秒 |
| P3 | 书架封面快速滑动 | 40 次滑动 | 含大封面。间隔约 0.4 秒 |
| P4 | 连续切章 | 50 次 | 见 R13 |
| P5 | 壁纸开关 | 打开 10 次 | 见 W1。用进度文件和日志核对次数 |
| P6 | 划词面板 | 打开关闭 15 次 | 见 S1，词典即可，其它划词项另计 |
| P7 | 设置页 | 来回翻 10 次 | 并打开运行状态、存储、市场各 1 次，只看不删不装 |
| P8 | 休眠唤醒 | 10 次 | 用电源键属性，不要杀进程。一次休眠加一次唤醒算 1 次。每次唤醒后确认还在 KOReader，并记 pid 是否变化 |
| P9 | 联网同步或订阅刷新 | 1 次 | 没网就记「无网，未做」 |

休眠唤醒示例（在设备上执行，执行后 SSH 可能短暂断开，等它回来）：

```sh
lipc-set-prop -i com.lab126.powerd powerButton 1
# 等到 screenSaver
lipc-get-prop com.lab126.powerd state
sleep 3
lipc-set-prop -i com.lab126.powerd powerButton 1
# 等到 active
```

---

## 10. 怎样才算极限，怎样才算失败

单点数字不够。要看一段曲线。

**直接失败，任一成立：**

1. `crash.log` 里以 `Killed` 开头的行，比 B0 多。
2. dmesg 新增 `oom-killer` 或 `Out of memory`。
3. 没有执行重启脚本，但 `reader.lua` 的 pid 变了，或进程没了。
4. book.log 新增 `wake: previous session did not exit cleanly`，并且这次之前我们没有执行 `tools/kindle_restart.sh`，也没有做休眠唤醒。重启脚本自己会先休眠再退出，它之后出现这句要记下，但不单独算功能失败。
5. 一次点击后 8 秒窗口栈和画面都不变，且心跳 `/tmp/ko_emu_beat.txt` 停了。心跳还在但点空了，不算这一条。
6. 操作结束后静置 30 秒，监控里的系统 CPU 仍高于 20%。
7. 某压力段结束后静置 60 秒，reader RSS 比该段开始前高 20 MB 以上，并且下一段继续涨。
8. 估算可用内存（MemFree+Buffers+Cached）低于 15 MB。
9. 全屏重绘之后，画面仍是错位、竖条、残影。

**泄漏嫌疑，还没到失败：**

- 同一循环里，RSS 每 10 次都比前 10 次高，但静置 60 秒后回落。记「上涨但会回落」，附数字。
- 静置后仍高 8–20 MB，且后面的循环不再继续涨。记「缓存抬高」，附数字。

**卡顿：**

- 日志出现 `book.perf` 且该步 ≥1000 ms。
- 或操作后超过 2 秒才看到目标页，但进程还在。记卡顿，附耗时。

**通过：**

- 规定次数做完；
- 没有上面的直接失败；
- 离开该页并静置 60 秒后，RSS 回到 B0 附近（允许高 8 MB 以内的缓存）。

「能打开」只是普通操作通过。极限次数没做完，整项不能写通过。

---

## 11. 报告格式

结果写到 Mac：`/Users/ankio/moon-143-stress/results/REPORT.md`。同时保留监控原文。

报告开头写：

- 测试时间（设备 `date` 原文 + 北京时间）
- 插件对应的 git 提交
- 备份路径是否仍在
- B0 的那一行监控
- `Killed` 基线行数

然后一张表，每个编号一行：

```text
编号 | 结果 | 做了几次 | 开始 RSS/可用/CPU | 结束静置 60 秒 RSS/可用/CPU | 新增 Killed | 耗时感受或 book.perf | 证据路径
```

失败项下面贴日志摘录，前后各留几行，带原文时间。

最后单独三节：

1. 没压到的极限（例如没有有兽焉 / 米菲兔秋季，没有 36 MB 级 PNG）。
2. 画面异常（快捷面板下半屏竖条残影）。
3. 重启脚本的 libkohelper 语法错误是否再次出现。

---

## 12. 已知坑

1. 没有 `MemAvailable`。空列不是内存为 0。
2. 往 `/dev/input/event1` 写事件无效。
3. 点击坐标必须是绝对 `dimen`。按截图估的 y 会点到相邻行。
4. `return "scheduled"` 会马上写出 OK。循环是否结束看进度文件和业务日志。
5. 截图脏区会有残影。先 `setDirty("all","full")`。
6. `scp -O` 可能卡住。用 `ssh cat`。
7. 重启脚本可能打印 libkohelper 语法错误，但 reader 仍起来。以进程和月读日志为准，同时把错误留下。
8. 连续返回可能拉出 KOReader 顶栏/快捷面板。下半屏曾出现竖条残影。复现步骤：回到月读桌面，从顶部下拉打开快捷面板，全屏重绘后截一张；关掉面板，再全屏重绘截一张。两张都留。对比 framebuffer 旋转是否仍是 3。
9. 历史 `Killed` 有 5 行。新增才算失败。
10. 打包会去掉 demo。设备上少了演示页，不是功能丢失。
11. 书源不要登出。清理存储、市场安装、更新、改密码、改锁屏图，都不要做。

---

## 13. 执行顺序

1. 确认 143 SSH。
2. 确认备份和当前插件是否已是 `b20ed38a`。缺备份先备份。
3. 启动第 5 节监控，采 B0。
4. 用第 6 节列出当前屏幕控件，确认驱动心跳在走。
5. 按 D、L、R、S、W、Y 的编号做。壁纸 W1–W4 不要跳过。
6. 再补压力场景里还没合并做完的次数。
7. 做第 12 节第 8 条的残影复现。
8. 写报告。不要还原备份，不要提交。
