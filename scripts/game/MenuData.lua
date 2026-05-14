-- ============================================================================
-- MenuData.lua - 菜单数据定义（区域/角色/难度）
-- ============================================================================

local MenuData = {}

-- ============================================================================
-- 区域定义
-- ============================================================================

MenuData.REGIONS = {
    {
        id = "oldtown",
        name = "旧城商业区",
        description = "老街深巷里的杂货铺仓库，破烂里藏着宝贝",
        color = { 255, 200, 100, 255 },
        bgColor = { 50, 40, 25, 255 },
        bg = "image/region_bg_oldtown.jpg",
        mapX = 0.22, mapY = 0.65,
        categories = { "material", "consumable", "accessory" },
        warehouseNames = { "街边杂货铺" },
        rounds = 5,
        players = 4,
    },
    {
        id = "techpark",
        name = "科技产业园",
        description = "倒闭的AI独角兽公司仓库，满是前沿设备和实验室遗物",
        color = { 140, 180, 255, 255 },
        bgColor = { 20, 25, 50, 255 },
        bg = "image/region_bg_techpark.jpg",
        mapX = 0.65, mapY = 0.35,
        categories = { "weapon", "armor", "material" },
        warehouseNames = { "AI独角兽总部", "黑夜之城" },
        rounds = 5,
        players = 4,
    },
    {
        id = "bondedport",
        name = "港口保税区",
        description = "繁忙国际港口的海关保税仓库区，无人认领的集装箱等你开箱",
        color = { 100, 220, 200, 255 },
        bgColor = { 20, 45, 45, 255 },
        bg = "image/region_bg_bondedport.jpg",
        mapX = 0.72, mapY = 0.75,
        categories = { "weapon", "accessory", "material" },
        warehouseNames = { "海关保税仓", "远洋货轮残骸" },
        rounds = 5,
        players = 4,
    },
}

-- ============================================================================
-- 角色定义
-- ============================================================================

MenuData.CHARACTERS = {
    {
        id = "zhao_muyao",
        name = "赵沐瑶",
        avatar = "Textures/characters/ye_lingxi.png",
        portrait = "Textures/characters/portraits/portrait_zhao_muyao.png",
        ability = "能源嗅觉",
        description = "第1轮：知晓能源的件数\n第2轮起每轮：鉴别能源中随机1件的品质\n第4轮：看透能源中最珍贵的1件",
        specialty = "能源",
        color = { 255, 200, 100, 255 },
    },
    {
        id = "lin_yuanzhou",
        name = "林远舟",
        avatar = "Textures/characters/gu_qianhe.png",
        portrait = "Textures/characters/portraits/portrait_lin_yuanzhou.png",
        ability = "博古通今",
        description = "第1轮：知晓古董的件数\n第2轮：鉴别古董中随机3件的品质\n第4轮：看透古董中最珍贵的1件",
        specialty = "古董",
        color = { 140, 180, 255, 255 },
    },
    {
        id = "qian_siyuan",
        name = "钱思远",
        avatar = "Textures/characters/qian_bonian.png",
        portrait = "Textures/characters/portraits/portrait_qian_siyuan.png",
        ability = "数据分析",
        description = "第1轮：知晓科技的件数\n第3轮：鉴别全部科技物品的品质\n第5轮：看透科技中最珍贵的1件",
        specialty = "科技",
        color = { 100, 220, 200, 255 },
    },
    {
        id = "gu_qingyun",
        name = "顾清韵",
        avatar = "Textures/characters/shen_jinghong.png",
        portrait = "Textures/characters/portraits/portrait_gu_qingyun.png",
        ability = "艺术直觉",
        description = "第1轮：看到全部艺术物品的轮廓\n第3轮：鉴别全部艺术物品的品质\n第5轮：看透艺术中最珍贵的1件",
        specialty = "艺术",
        color = { 200, 160, 255, 255 },
    },
    {
        id = "shen_yuke",
        name = "沈玉珂",
        avatar = "Textures/characters/su_qiaoqiao.png",
        portrait = "Textures/characters/portraits/portrait_shen_yuke.png",
        ability = "珠光宝气",
        description = "第1轮：知晓珠宝的件数\n第2轮：看透珠宝中随机2件的全部信息\n第4轮：鉴别珠宝中另外随机2件的品质",
        specialty = "珠宝",
        color = { 255, 140, 180, 255 },
    },
    {
        id = "zhou_zhengting",
        name = "周正霆",
        avatar = "Textures/characters/zhao_tiezhu.png",
        portrait = "Textures/characters/portraits/portrait_zhou_zhengting.png",
        ability = "精密制造",
        description = "第1轮：知晓机械的件数\n第2轮：看到全部机械物品的轮廓\n第3轮：看透机械中随机2件的全部信息",
        specialty = "机械",
        color = { 180, 200, 140, 255 },
    },
    {
        id = "fang_yichen",
        name = "方逸尘",
        avatar = "Textures/characters/chen_laogen.png",
        portrait = "Textures/characters/portraits/portrait_fang_yichen.png",
        ability = "物流天眼",
        description = "第1轮：知晓交通的件数\n第2轮：鉴别全部交通物品的品质\n第4轮：看透交通中最珍贵的1件",
        specialty = "交通",
        color = { 220, 160, 100, 255 },
    },
    {
        id = "han_moli",
        name = "韩墨璃",
        avatar = "Textures/characters/fang_jinshu.png",
        portrait = "Textures/characters/portraits/portrait_han_moli.png",
        ability = "文玩双绝",
        description = "第1轮：知晓古董和艺术的件数\n每轮：鉴别古董或艺术中随机1件的品质",
        specialty = "古董/艺术",
        color = { 255, 180, 120, 255 },
    },
    {
        id = "sun_yichen",
        name = "孙弈辰",
        avatar = "Textures/characters/sun_yichen.png",
        portrait = "Textures/characters/portraits/portrait_sun_yichen.png",
        ability = "理工之星",
        description = "第1轮：知晓能源和科技的件数\n第3轮：鉴别全部能源和科技物品的品质\n第5轮：看透其中最珍贵的1件",
        specialty = "能源/科技",
        color = { 100, 180, 255, 255 },
    },
    {
        id = "wu_jianzhi",
        name = "吴鉴之",
        avatar = "Textures/characters/wu_jianzhi.png",
        portrait = "Textures/characters/portraits/portrait_wu_jianzhi.png",
        ability = "慧眼识珠",
        description = "第1轮：看到仓库全部物品的轮廓\n第3轮：看透紫色及以上随机2件的全部信息",
        specialty = "通才",
        color = { 200, 200, 200, 255 },
    },
    {
        id = "he_qiming",
        name = "何启明",
        avatar = "Textures/characters/he_qiming.png",
        portrait = "Textures/characters/portraits/portrait_he_qiming.png",
        ability = "消息灵通",
        description = "每轮：鉴别仓库中随机3件物品的品质",
        specialty = "通才",
        color = { 160, 220, 160, 255 },
    },
}

-- ============================================================================
-- 难度定义
-- ============================================================================

MenuData.DIFFICULTIES = {
    {
        id = "easy",
        name = "简单",
        emoji = "🟢",
        description = "普通物品较多，适合新手",
        color = { 100, 210, 100, 255 },
    },
    {
        id = "normal",
        name = "普通",
        emoji = "🟡",
        description = "均衡的物品分布",
        color = { 255, 210, 80, 255 },
    },
    {
        id = "hard",
        name = "困难",
        emoji = "🔴",
        description = "稀有和传说物品更多，风险更高",
        color = { 255, 80, 80, 255 },
    },
}

return MenuData
