/* 大体积纯文本处理热循环：
 *   - RFC 3629 UTF-8 合法性校验（8 字节 ASCII 快路径）
 *   - GBK -> UTF-8 转码（复用 gbk.bin 映射表）
 *   - 单遍换行符规范化（\r\n / \r -> \n，无 \r 时零拷贝快返）
 *   - 单遍 XML/HTML 特殊字符转义（& < > "，无特殊字符时零拷贝快返）
 *   - 整章段落 <p>...</p> 流式拼装（含全角/NBSP/空白去首尾 + XML 转义）
 *   - 纯文本行索引 + 标题/目录/广告候选预筛（过滤 99%+ 纯正文行）
 */

static int32_t codec_utf8_valid(const uint8_t *s, int32_t len) {
    if (!s && len > 0) return 0;
    if (len < 0) return 0;
    int32_t i = 0;
    while (i < len) {
        uint8_t b = s[i];
        if (b < 0x80) {
            /* 8 字节 ASCII 快路径 */
            while (i + 8 <= len) {
                uint8_t m = s[i] | s[i + 1] | s[i + 2] | s[i + 3] |
                            s[i + 4] | s[i + 5] | s[i + 6] | s[i + 7];
                if (m & 0x80) break;
                i += 8;
            }
            while (i < len && s[i] < 0x80) i++;
            continue;
        }
        if (b >= 0xC2 && b <= 0xDF) {
            if (i + 1 >= len) return 0;
            uint8_t b1 = s[i + 1];
            if ((b1 & 0xC0) != 0x80) return 0;
            i += 2;
        } else if (b == 0xE0) {
            if (i + 2 >= len) return 0;
            uint8_t b1 = s[i + 1], b2 = s[i + 2];
            if (b1 < 0xA0 || b1 > 0xBF || (b2 & 0xC0) != 0x80) return 0;
            i += 3;
        } else if ((b >= 0xE1 && b <= 0xEC) || b == 0xEE || b == 0xEF) {
            if (i + 2 >= len) return 0;
            uint8_t b1 = s[i + 1], b2 = s[i + 2];
            if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) return 0;
            i += 3;
        } else if (b == 0xED) {
            if (i + 2 >= len) return 0;
            uint8_t b1 = s[i + 1], b2 = s[i + 2];
            if (b1 < 0x80 || b1 > 0x9F || (b2 & 0xC0) != 0x80) return 0;
            i += 3;
        } else if (b == 0xF0) {
            if (i + 3 >= len) return 0;
            uint8_t b1 = s[i + 1], b2 = s[i + 2], b3 = s[i + 3];
            if (b1 < 0x90 || b1 > 0xBF || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) return 0;
            i += 4;
        } else if (b >= 0xF1 && b <= 0xF3) {
            if (i + 3 >= len) return 0;
            uint8_t b1 = s[i + 1], b2 = s[i + 2], b3 = s[i + 3];
            if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) return 0;
            i += 4;
        } else if (b == 0xF4) {
            if (i + 3 >= len) return 0;
            uint8_t b1 = s[i + 1], b2 = s[i + 2], b3 = s[i + 3];
            if (b1 < 0x80 || b1 > 0x8F || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) return 0;
            i += 4;
        } else {
            return 0;
        }
    }
    return 1;
}

/* GBK -> UTF-8（与 utils/charset.lua 的 gbkToUtf8 语义完全一致）。
 * gbk_map 为 gbk.bin（126 * 191 * 2 = 48132 字节），小端 UCS-2。
 * 返回写入字节数；out_cap 不足返回 -2；参数非法返回 -1。
 */
static int32_t codec_gbk_to_utf8(const uint8_t *in, int32_t in_len,
                                 const uint8_t *gbk_map, int32_t map_len,
                                 uint8_t *out, int32_t out_cap) {
    if (!in || !gbk_map || !out || in_len < 0 || out_cap < 0) return -1;
    if (map_len < 126 * 191 * 2) return -1;
    int32_t i = 0, o = 0;
    while (i < in_len) {
        uint8_t b = in[i];
        if (b < 0x80) {
            if (o + 1 > out_cap) return -2;
            out[o++] = b;
            i++;
        } else if (b >= 0x81 && b <= 0xFE && i + 1 < in_len) {
            uint8_t b2 = in[i + 1];
            if (b2 >= 0x40 && b2 <= 0xFE) {
                int32_t idx = ((int32_t)(b - 0x81) * 191 + (int32_t)(b2 - 0x40)) * 2;
                uint32_t cp = (uint32_t)gbk_map[idx] | ((uint32_t)gbk_map[idx + 1] << 8);
                if (cp > 0) {
                    if (cp < 0x80) {
                        if (o + 1 > out_cap) return -2;
                        out[o++] = (uint8_t)cp;
                    } else if (cp < 0x800) {
                        if (o + 2 > out_cap) return -2;
                        out[o++] = (uint8_t)(0xC0 | (cp >> 6));
                        out[o++] = (uint8_t)(0x80 | (cp & 0x3F));
                    } else {
                        if (o + 3 > out_cap) return -2;
                        out[o++] = (uint8_t)(0xE0 | (cp >> 12));
                        out[o++] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
                        out[o++] = (uint8_t)(0x80 | (cp & 0x3F));
                    }
                }
                i += 2;
            } else if (b2 >= 0x30 && b2 <= 0x39 && i + 3 < in_len) {
                /* 4 字节 GB18030：与 Lua 版一致跳过 */
                i += 4;
            } else {
                i++;
            }
        } else {
            i++;
        }
    }
    return o;
}

/* 规范化换行符（\r\n / \r -> \n）。
 * 若输入中不含 \r，返回 -1（调用方直接复用原串，零拷贝）；否则返回写入 out 的字节数（<= len）。
 */
static int32_t codec_normalize_newlines(const uint8_t *in, int32_t len, uint8_t *out) {
    if (!in || len < 0) return -2;
    int32_t first_cr = -1;
    for (int32_t i = 0; i < len; i++) {
        if (in[i] == '\r') { first_cr = i; break; }
    }
    if (first_cr < 0) return -1;
    if (!out) return -2;
    if (first_cr > 0) mc_copy(out, in, first_cr);
    int32_t o = first_cr;
    for (int32_t i = first_cr; i < len; i++) {
        uint8_t c = in[i];
        if (c == '\r') {
            out[o++] = '\n';
            if (i + 1 < len && in[i + 1] == '\n') i++;
        } else {
            out[o++] = c;
        }
    }
    return o;
}

/* XML/HTML 特殊字符转义（& < > "）。
 * 若输入不含需转义字符，返回 -1（零拷贝）；缓冲不足返回 -2；成功返回输出长度。
 */
static int32_t codec_xml_escape(const uint8_t *in, int32_t len, uint8_t *out, int32_t out_cap) {
    if (!in || len < 0 || out_cap < 0) return -3;
    int32_t first = -1;
    for (int32_t i = 0; i < len; i++) {
        uint8_t c = in[i];
        if (c == '&' || c == '<' || c == '>' || c == '"') { first = i; break; }
    }
    if (first < 0) return -1;
    if (!out) return -3;
    if (first > out_cap) return -2;
    if (first > 0) mc_copy(out, in, first);
    int32_t o = first;
    for (int32_t i = first; i < len; i++) {
        uint8_t c = in[i];
        if (c == '&') {
            if (o + 5 > out_cap) return -2;
            out[o++] = '&'; out[o++] = 'a'; out[o++] = 'm'; out[o++] = 'p'; out[o++] = ';';
        } else if (c == '<') {
            if (o + 4 > out_cap) return -2;
            out[o++] = '&'; out[o++] = 'l'; out[o++] = 't'; out[o++] = ';';
        } else if (c == '>') {
            if (o + 4 > out_cap) return -2;
            out[o++] = '&'; out[o++] = 'g'; out[o++] = 't'; out[o++] = ';';
        } else if (c == '"') {
            if (o + 6 > out_cap) return -2;
            out[o++] = '&'; out[o++] = 'q'; out[o++] = 'u'; out[o++] = 'o'; out[o++] = 't'; out[o++] = ';';
        } else {
            if (o + 1 > out_cap) return -2;
            out[o++] = c;
        }
    }
    return o;
}

static int32_t is_ascii_space(uint8_t c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f';
}

/* 对一行文本做 paragraphLine 裁剪（两端 ASCII 空白 + 段首全角空格 U+3000 / NBSP U+00A0 及其后空白），
 * 并输出 [out_start, out_end)。
 */
static void trim_paragraph_line(const uint8_t *s, int32_t start, int32_t end,
                                int32_t *out_start, int32_t *out_end) {
    while (start < end && is_ascii_space(s[start])) start++;
    while (end > start && is_ascii_space(s[end - 1])) end--;
    for (;;) {
        if (start + 3 <= end && s[start] == 0xE3 && s[start + 1] == 0x80 && s[start + 2] == 0x80) {
            start += 3;
            while (start < end && is_ascii_space(s[start])) start++;
        } else if (start + 2 <= end && s[start] == 0xC2 && s[start + 1] == 0xA0) {
            start += 2;
            while (start < end && is_ascii_space(s[start])) start++;
        } else {
            break;
        }
    }
    *out_start = start;
    *out_end = end;
}

static int32_t append_bytes(uint8_t *out, int32_t out_cap, int32_t *o, const uint8_t *src, int32_t n) {
    if (*o + n > out_cap) return 0;
    for (int32_t i = 0; i < n; i++) out[(*o)++] = src[i];
    return 1;
}

static int32_t append_xml_escaped(uint8_t *out, int32_t out_cap, int32_t *o, const uint8_t *src, int32_t n) {
    int32_t pos = *o;
    for (int32_t i = 0; i < n; i++) {
        uint8_t c = src[i];
        if (c == '&') {
            if (pos + 5 > out_cap) return 0;
            out[pos++] = '&'; out[pos++] = 'a'; out[pos++] = 'm'; out[pos++] = 'p'; out[pos++] = ';';
        } else if (c == '<') {
            if (pos + 4 > out_cap) return 0;
            out[pos++] = '&'; out[pos++] = 'l'; out[pos++] = 't'; out[pos++] = ';';
        } else if (c == '>') {
            if (pos + 4 > out_cap) return 0;
            out[pos++] = '&'; out[pos++] = 'g'; out[pos++] = 't'; out[pos++] = ';';
        } else if (c == '"') {
            if (pos + 6 > out_cap) return 0;
            out[pos++] = '&'; out[pos++] = 'q'; out[pos++] = 'u'; out[pos++] = 'o'; out[pos++] = 't'; out[pos++] = ';';
        } else {
            if (pos + 1 > out_cap) return 0;
            out[pos++] = c;
        }
    }
    *o = pos;
    return 1;
}

/* 将一段以 \n 分隔的整章正文直接拼装成 XHTML 片段（含可选 <h1>title</h1> + <p>...</p>）。
 * 适用于 reflow == false 且整章正文字节数 <= max_part_chars 的常规热路径（占 99% 章节），
 * 单遍完成 paragraphLine 裁剪 + XML 转义 + 标签拼装，零 Lua 中间字符串。
 * include_h1 != 0 时在开头写 <h1>escaped(title)</h1>。
 * 若全空行且 include_h1 != 0，仅输出 <h1>escaped(title)</h1>。
 * 返回写入字节数；out_cap 不足返回 -2；参数非法返回 -1。
 */
static int32_t codec_format_chapter_html(const uint8_t *title, int32_t title_len, int32_t include_h1,
                                         const uint8_t *body, int32_t body_len,
                                         uint8_t *out, int32_t out_cap) {
    if (!out || out_cap < 0 || body_len < 0 || title_len < 0) return -1;
    if ((title_len > 0 && !title) || (body_len > 0 && !body)) return -1;
    int32_t o = 0;
    int32_t first_elem = 1;
    if (include_h1) {
        if (!append_bytes(out, out_cap, &o, (const uint8_t *)"<h1>", 4)) return -2;
        if (!append_xml_escaped(out, out_cap, &o, title, title_len)) return -2;
        if (!append_bytes(out, out_cap, &o, (const uint8_t *)"</h1>", 5)) return -2;
        first_elem = 0;
    }
    int32_t i = 0;
    while (i < body_len) {
        int32_t line_start = i;
        while (i < body_len && body[i] != '\n') i++;
        int32_t line_end = i;
        if (i < body_len && body[i] == '\n') i++;
        int32_t ps, pe;
        trim_paragraph_line(body, line_start, line_end, &ps, &pe);
        if (ps < pe) {
            if (!first_elem) {
                if (o + 1 > out_cap) return -2;
                out[o++] = '\n';
            }
            if (!append_bytes(out, out_cap, &o, (const uint8_t *)"<p>", 3)) return -2;
            if (!append_xml_escaped(out, out_cap, &o, body + ps, pe - ps)) return -2;
            if (!append_bytes(out, out_cap, &o, (const uint8_t *)"</p>", 4)) return -2;
            first_elem = 0;
        }
    }
    return o;
}

/* 判断一行（已去除两端空白与前导全角空格/等号）是否可能是章标题、内嵌目录表头或广告行。
 * 返回 0 表示确定只是普通正文行（绝对不命中 chapterTitle / TOC_HEADERS / adLine），
 * 返回 1 表示候选行，需交给 Lua 精确规则判定。零漏报（conservative superset）。
 */
static int32_t codec_is_special_line(const uint8_t *s, int32_t len) {
    if (!s || len <= 0) return 0;
    int32_t start = 0, end = len;
    trim_paragraph_line(s, start, end, &start, &end);
    if (start >= end) return 0;
    int32_t tlen = end - start;
    const uint8_t *p = s + start;

    /* 前导等号剥离 */
    int32_t h = 0;
    while (h < tlen && p[h] == '=') h++;
    while (h < tlen && is_ascii_space(p[h])) h++;
    if (h >= tlen) return 0;
    uint8_t c0 = p[h];

    /* 1. ASCII 首字符：数字、括号、字母（Chapter/Section/Page/Part/Book/Volume/Act/Prologue/Contents/epub...） */
    if ((c0 >= '0' && c0 <= '9') || (c0 >= 'A' && c0 <= 'Z') || (c0 >= 'a' && c0 <= 'z') ||
        c0 == '(' || c0 == '[' || c0 == '-' || c0 == '_') {
        return 1;
    }

    /* 2. UTF-8 3 字节首字快速分派：覆盖所有中文标题/卷/括号/序号/目录/广告前缀首字节 */
    if (h + 2 < tlen && (c0 >= 0xE2 && c0 <= 0xEF)) {
        uint32_t u3 = ((uint32_t)c0 << 16) | ((uint32_t)p[h + 1] << 8) | (uint32_t)p[h + 2];
        switch (u3) {
            case 0xE7ACAC: /* 第 */
            case 0xE4B88A: /* 上 */
            case 0xE4B8AD: /* 中 */
            case 0xE4B88B: /* 下 */
            case 0xE5898D: /* 前 */
            case 0xE5908E: /* 后 */
            case 0xE5BE8C: /* 後 */
            case 0xE58DB7: /* 卷 */
            case 0xEFBC88: /* （ */
            case 0xE38090: /* 【 */
            case 0xE99BB6: /* 零 */
            case 0xE38087: /* 〇 */
            case 0xE4B880: /* 一 */
            case 0xE4BA8C: /* 二 */
            case 0xE4B889: /* 三 */
            case 0xE59B9B: /* 四 */
            case 0xE4BA94: /* 五 */
            case 0xE585AD: /* 六 */
            case 0xE4B883: /* 七 */
            case 0xE585AB: /* 八 */
            case 0xE4B99D: /* 九 */
            case 0xE58D81: /* 十 */
            case 0xE799BE: /* 百 */
            case 0xE58D83: /* 千 */
            case 0xE4B8A4: /* 两 */
            case 0xE5BA8F: /* 序 */
            case 0xE6A594: /* 楔 */
            case 0xE5BC95: /* 引 */
            case 0xE5B0BE: /* 尾 */
            case 0xE795AA: /* 番 */
            case 0xE7BB88: /* 终 */
            case 0xE69C80: /* 最 */
            case 0xE5AE8C: /* 完 */
            case 0xE8AF91: /* 译 */
            case 0xE99984: /* 附 */
            case 0xE887B4: /* 致 */
            case 0xE5A4A7: /* 大 */
            case 0xE5A496: /* 外 */
            case 0xE587BA: /* 出 */
            case 0xE79BAE: /* 目 */
            case 0xE69CAC: /* 本 */
            case 0xE689AB: /* 扫 */
            case 0xE6A0A1: /* 校 */
            case 0xE7B2BE: /* 精 */
            case 0xE6898B: /* 手 */
            case 0xE69BB4: /* 更 */
            case 0xE28094: /* — */
                return 1;
            default:
                break;
        }
    }
    if (h + 1 < tlen && c0 == 0xC2 && p[h + 1] == 0xB7) return 1; /* · */

    /* 3. 短行（<= 240 字节）检查 adLine 子串（本书由 / epub） */
    if (tlen <= 240) {
        for (int32_t i = 0; i + 3 < tlen; i++) {
            uint8_t c = p[i];
            if ((c == 'e' || c == 'E') && (p[i + 1] == 'p' || p[i + 1] == 'P') &&
                (p[i + 2] == 'u' || p[i + 2] == 'U') && (p[i + 3] == 'b' || p[i + 3] == 'B')) {
                return 1;
            }
            if (c == 0xE6 && i + 8 < tlen &&
                p[i + 1] == 0x9C && p[i + 2] == 0xAC && /* 本 */
                p[i + 3] == 0xE4 && p[i + 4] == 0xB9 && p[i + 5] == 0xA6 && /* 书 */
                p[i + 6] == 0xE7 && p[i + 7] == 0x94 && p[i + 8] == 0xB1) { /* 由 */
                return 1;
            }
        }
    }
    return 0;
}
