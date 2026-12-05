--[[--
桌面的配置声明（settings/desktop.lua，经 `utils.settings.get("desktop")` 读写）。

@module koplugin.book.desktop.setting
--]]

return {
    defaults = {
        -- 首次安装已把 KOReader start_with 种成月读；之后尊重用户改动（menu.lua）。
        start_with_seeded = false,
        -- 首次安装置真，桌面首次前台时问一次要不要看文档，问完置假；老用户不受影响。
        docs_prompt_pending = false,
        -- 启动项为月读时，顶部菜单的抽屉（文件浏览器）图标直接回月读桌面。
        drawer_opens_desktop = true,
        insight_enabled = true,
        -- 关掉后底栏不显示首页，启动与回退都落到图书馆。
        home_enabled = true,
        -- 底栏内置页签的自定义图标：页签 id → 图片路径（desktop/tab_icons.lua）。
        tab_icons = {},
        -- 底栏页签顺序：页签 key 列表（desktop/tab_order.lua），空 = 内置顺序。
        tab_order = {},
        -- 有键设备上用物理翻页键（侧键 / 音量键）翻桌面当前页签；关掉后按键交给文件管理器。
        page_keys = true,
        library_sort = "recent_added",
        library_view = "grid",
        -- 作者 / 系列 / 分类：rows 名称加册数（默认），folder 合集文件夹。工具条按钮切换。
        library_group_view = "rows",
        home_topbar_items = {
            clock = true,
            source = true,
            memory = true,
            cache = true,
            storage = true,
            wifi = true,
            brightness = true,
            battery = true,
        },
    },
}
