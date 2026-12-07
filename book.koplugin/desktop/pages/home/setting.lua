--[[--
首页的配置声明（settings/home.lua，经 `utils.settings.get("desktop.pages.home")` 读写）。

@module koplugin.book.desktop.pages.home.setting
--]]

return {
    defaults = {
        -- 并排组合：每组 ≥2 个组件 id，同页合成一行（Layout.cleanGroups 校验）。
        home_rows = {},
        home_weather_city = "",
        -- 天气数据源：空 = 接口默认；auto / open-meteo / wttr / 7timer / met。
        home_weather_source = "",
        home_clock_weather_order = "weather_left",
        -- 时钟「时间↔日期」间距（物理像素）；负值让两行重叠更紧，可在时钟组件设置里调。与 clock.lua 的 GAP_BASE 一致。
        home_clock_gap = -36,
        home_recent_list_rows = 2,
        home_recent_list_cols = 4,
        home_recent_list_show_title = true,
        home_recent_list_show_author = false,
        -- 第一本 = 最近读的那本；列表默认留给「当前阅读」大卡片，堆叠卡片默认放中间。
        home_recent_list_show_first = false,
        home_recent_cards_show_first = true,
        -- 最近阅读卡片布局：stack 堆叠（默认）/ stereo 立体透视。
        home_recent_cards_layout = "stack",
        -- 卡片说明区。缺省全开，和加上开关之前的画面一致；作者默认开，不要抄列表的默认关。
        home_recent_cards_show_title = true,
        home_recent_cards_show_author = true,
        home_recent_cards_show_progress = true,
        -- 最近阅读列表 / 卡片共用：去掉 books.read_state=1 的已读完。
        home_recent_hide_finished = false,
        -- 一言 / 书摘整个组件是否居中。
        home_hitokoto_center = false,
        -- 一言联网刷新间隔（秒）；0 = 不联网，有缓存用缓存，没有再用内置句子。
        home_hitokoto_ttl = 3600,
        -- 一言句子类型（官方字母）；缺省全选。空或脏数据按全部类型处理。
        home_hitokoto_types = { "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l" },
        home_excerpt_center = false,
        -- 阅读统计卡片底色不透明度（阅读统计、阅读小卡共用；百分比，0 = 全透明，露出壁纸）。
        home_stats_opacity = 100,
        -- 书架：行数 1–4，0 = 自动按分配高度；每行 3–8 本。
        home_shelf_rows = 1,
        home_shelf_cols = 4,
        home_shelf_show_title = true,
        home_shelf_show_author = false,
    },
    -- home_widgets 为 nil = 尚未初始化，用默认布局；空表 = 用户清空后的空白首页。
    keys = { "home_widgets" },
}
