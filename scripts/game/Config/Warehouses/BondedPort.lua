-- ============================================================================
-- Config/Warehouses/BondedPort.lua - 港口保税区物品配置
-- 港口独有品类：日用（37件）
-- 通过 WarehouseGenerator 合并 ItemPool 共享物品池使用
-- value 即最终价格，无稀有度乘数
-- ============================================================================

local BondedPort = {}

-- 品类权重（港口保税区：通用品类 + 独有的日用品）
BondedPort.categoryWeights = {
    antique    = 15,   -- 古董：国际走私古董时有截获
    energy     = 5,    -- 能源：港口能源物品较少
    tech       = 15,   -- 科技：电子产品是国际货运大宗
    art        = 10,   -- 艺术：艺术品跨境运输常见
    jewel      = 12,   -- 珠宝：海关截获珠宝走私常见
    mechanical = 13,   -- 机械：进口工业设备/精密仪器
    transport  = 10,   -- 交通：滞留进口车辆零件
    daily      = 20,   -- 日用：港口独有品类
}

local IMG = "items/保税区/"

-- ============================================================================
-- 日用品  (37件)
-- 来源：海关截获的走私日用品、超期未提的进口家居用品、货主弃货的免税品集装箱
-- ============================================================================
BondedPort.daily = {
    -- 白 ×10
    { name = "破塑料桶",     rows = 1, cols = 1, quality = "white",  value = 5,       desc = "裂了缝的彩色塑料水桶",                         image = IMG .. "破塑料桶.png" },
    { name = "旧牙刷",       rows = 1, cols = 1, quality = "white",  value = 3,       desc = "刷毛炸开的进口牙刷",                           image = IMG .. "旧牙刷.png" },
    { name = "褪色毛巾",     rows = 1, cols = 2, quality = "white",  value = 8,       desc = "颜色洗没了的棉毛巾",                           image = IMG .. "褪色毛巾.png" },
    { name = "过期洗衣液",   rows = 1, cols = 1, quality = "white",  value = 10,      desc = "结块的进口洗衣液",                             image = IMG .. "过期洗衣液.png" },
    { name = "碎瓷杯",       rows = 1, cols = 1, quality = "white",  value = 5,       desc = "杯把断了的马克杯",                             image = IMG .. "碎瓷杯.png" },
    { name = "旧拖鞋",       rows = 1, cols = 1, quality = "white",  value = 8,       desc = "鞋底磨平的家居拖鞋",                           image = IMG .. "旧拖鞋.png" },
    { name = "空文具盒",     rows = 1, cols = 2, quality = "white",  value = 15,      desc = "铁皮文具盒，锁扣坏了",                         image = IMG .. "空文具盒.png" },
    { name = "发黄枕套",     rows = 1, cols = 1, quality = "white",  value = 12,      desc = "变黄发霉的棉枕套",                             image = IMG .. "发黄枕套.png" },
    { name = "旧电熨斗",     rows = 1, cols = 1, quality = "white",  value = 20,      desc = "底板烧焦的老式电熨斗",                         image = IMG .. "旧电熨斗.png" },
    { name = "破拖把",       rows = 1, cols = 1, quality = "white",  value = 25,      desc = "拖把头散架的旋转拖把",                         image = IMG .. "破拖把.png" },
    -- 绿 ×8
    { name = "进口保温杯",   rows = 1, cols = 1, quality = "green",  value = 180,     desc = "日本品牌不锈钢保温杯，包装完好",               image = IMG .. "进口保温杯.png" },
    { name = "德国刀具套装", rows = 1, cols = 2, quality = "green",  value = 250,     desc = "三件套厨刀，刀鞘齐全",                         image = IMG .. "德国刀具套装.png" },
    { name = "香薰蜡烛礼盒", rows = 2, cols = 2, quality = "green",  value = 300,     desc = "法国进口香薰蜡烛四件套",                       image = IMG .. "香薰蜡烛礼盒.png" },
    { name = "铸铁煎锅",     rows = 1, cols = 1, quality = "green",  value = 220,     desc = "法国品牌搪瓷铸铁锅",                           image = IMG .. "铸铁煎锅.png" },
    { name = "真丝床品套装", rows = 2, cols = 2, quality = "green",  value = 280,     desc = "意大利真丝四件套，密封未拆",                   image = IMG .. "真丝床品套装.png" },
    { name = "手工皂礼盒",   rows = 1, cols = 1, quality = "green",  value = 150,     desc = "马赛手工皂十二块装",                           image = IMG .. "手工皂礼盒.png" },
    { name = "水晶杯对杯",   rows = 1, cols = 1, quality = "green",  value = 200,     desc = "捷克水晶红酒杯一对",                           image = IMG .. "水晶杯对杯.png" },
    { name = "钢笔墨水套装", rows = 1, cols = 2, quality = "green",  value = 130,     desc = "德国品牌钢笔配彩色墨水",                       image = IMG .. "钢笔墨水套装.png" },
    -- 蓝 ×5
    { name = "品牌石英表",   rows = 1, cols = 1, quality = "blue",   value = 600,     desc = "瑞士品牌石英表，走时准确",                     image = IMG .. "品牌石英表.png" },
    { name = "限量版香水",   rows = 1, cols = 1, quality = "blue",   value = 750,     desc = "法国限量版淡香精，编号瓶",                     image = IMG .. "限量版香水.png" },
    { name = "手工地毯",     rows = 2, cols = 3, quality = "blue",   value = 900,     desc = "波斯手工编织羊毛地毯",                         image = IMG .. "手工地毯.png" },
    { name = "银质餐具套装", rows = 1, cols = 2, quality = "blue",   value = 500,     desc = "英国银质刀叉匙24件套",                         image = IMG .. "银质餐具套装.png" },
    { name = "品牌旅行包",   rows = 2, cols = 2, quality = "blue",   value = 650,     desc = "德国品牌铝框旅行包",                           image = IMG .. "品牌旅行包.png" },
    -- 紫 ×5
    { name = "手作陶瓷茶具", rows = 2, cols = 2, quality = "purple", value = 3000,    desc = "日本手作茶具五件套，附桐木箱",                 image = IMG .. "手作陶瓷茶具.png" },
    { name = "北欧落地灯",   rows = 1, cols = 1, quality = "purple", value = 5000,    desc = "北欧设计师签名款落地灯",                       image = IMG .. "北欧落地灯.png" },
    { name = "定制皮具箱",   rows = 2, cols = 3, quality = "purple", value = 8000,    desc = "意大利手工缝制旅行皮箱",                       image = IMG .. "定制皮具箱.png" },
    { name = "古董壁炉屏",   rows = 1, cols = 1, quality = "purple", value = 85000,   desc = "19世纪法国铸铁壁炉屏，浮雕精美",               image = IMG .. "古董壁炉屏.png" },
    { name = "限量版瓷器套装", rows = 2, cols = 2, quality = "purple", value = 120000, desc = "皇家哥本哈根限量手绘瓷器",                     image = IMG .. "限量版瓷器套装.png" },
    -- 金 ×5
    { name = "名牌手提包",   rows = 1, cols = 1, quality = "gold",   value = 5000,    desc = "法国奢侈品牌经典款，全新未用",                 image = IMG .. "名牌手提包.png" },
    { name = "定制西装",     rows = 2, cols = 1, quality = "gold",   value = 8000,    desc = "萨维尔街裁缝手工定制西装",                     image = IMG .. "定制西装.png" },
    { name = "纯金钢笔",     rows = 1, cols = 1, quality = "gold",   value = 12000,   desc = "18K金笔身限量钢笔",                           image = IMG .. "纯金钢笔.png" },
    { name = "手工水晶吊灯", rows = 2, cols = 2, quality = "gold",   value = 18000,   desc = "威尼斯穆拉诺手工水晶吊灯",                     image = IMG .. "手工水晶吊灯.png" },
    { name = "古董座钟音乐盒", rows = 2, cols = 2, quality = "gold", value = 45000,   desc = "1900年代瑞士座钟音乐盒，镀金机芯",             image = IMG .. "古董座钟音乐盒.png" },
    -- 红 ×4
    { name = "大师手作茶壶", rows = 1, cols = 1, quality = "red",    value = 80000,   desc = "人间国宝级陶艺家亲制茶壶",                     image = IMG .. "大师手作茶壶.png" },
    { name = "皇室定制瓷器", rows = 2, cols = 2, quality = "red",    value = 150000,  desc = "英国皇室特别定制骨瓷餐具全套",                 image = IMG .. "皇室定制瓷器.png" },
    { name = "古董八音盒",   rows = 2, cols = 3, quality = "red",    value = 350000,  desc = "19世纪瑞士滚筒八音盒，72音梳齿完好",           image = IMG .. "古董八音盒.png" },
    { name = "传世和田玉砚", rows = 2, cols = 2, quality = "red",    value = 800000,  desc = "整块和田玉籽料雕琢的砚台，底部有乾隆御题",     image = IMG .. "传世和田玉砚.png" },
}

-- 品类列表（仅包含独有品类，通用品类通过 WarehouseGenerator 合并 ItemPool）
BondedPort.categories = {
    { id = "daily", name = "日用", icon = "", items = BondedPort.daily },
}

return BondedPort
