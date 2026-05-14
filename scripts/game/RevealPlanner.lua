-- ============================================================================
-- RevealPlanner.lua - 仓库公开信息揭示计划生成器
-- 纯数据模块，不依赖 UI，根据仓库物品生成每轮的揭示计划
--
-- 评分公式: S = ΔW(m) × T(n) × Q(q)
-- 每轮 5 个备选方案，随机抽取 1 个
--
-- v2: ctx 参数模式，支持多房间并发
-- ============================================================================

local Config = require("game.Config")

local RevealPlanner = {}

-- 品质 → 颜色名称映射
local QUALITY_COLOR_NAME = {
    white     = "白色",
    green     = "绿色",
    blue      = "蓝色",
    purple    = "紫色",
    gold      = "金色",
    red       = "红色",
}

-- 品质排序索引（用于比较高低）
local QUALITY_ORDER = {}
for i, r in ipairs(Config.RARITY) do
    QUALITY_ORDER[r.id] = i
end

-- ============================================================================
-- 全局 FormatValue（InfoSystem 也用到）
-- ============================================================================

function FormatValue(val)
    if val >= 100000000 then
        return string.format("%.1f亿", val / 100000000)
    elseif val >= 10000 then
        return string.format("%.1f万", val / 10000)
    end
    return tostring(math.floor(val))
end

-- ============================================================================
-- 统计分析（基于 ctx）
-- ============================================================================

local function analyze(ctx)
    ctx.stats = {
        totalCount = #ctx.items,
        catItems = {},
        catNames = {},
        catIds = {},
        qualityItems = {},
        qualityIds = {},
    }
    local stats = ctx.stats

    for _, item in ipairs(ctx.items) do
        local cat = item.category
        if cat then
            if not stats.catItems[cat] then
                stats.catItems[cat] = {}
                local catDef = Config.GetCategory(cat)
                stats.catNames[cat] = catDef and catDef.name or cat
            end
            local list = stats.catItems[cat]
            list[#list + 1] = item
        end

        local q = item.rarity
        if q then
            if not stats.qualityItems[q] then
                stats.qualityItems[q] = {}
            end
            local list = stats.qualityItems[q]
            list[#list + 1] = item
        end
    end

    for catId in pairs(stats.catItems) do
        stats.catIds[#stats.catIds + 1] = catId
    end

    for qId in pairs(stats.qualityItems) do
        stats.qualityIds[#stats.qualityIds + 1] = qId
    end
    table.sort(stats.qualityIds, function(a, b)
        return (QUALITY_ORDER[a] or 0) < (QUALITY_ORDER[b] or 0)
    end)
end

-- ============================================================================
-- 辅助函数
-- ============================================================================

local function shuffle(list)
    local copy = {}
    for i, v in ipairs(list) do copy[i] = v end
    for i = #copy, 2, -1 do
        local j = math.random(1, i)
        copy[i], copy[j] = copy[j], copy[i]
    end
    return copy
end

local function pickRandom(list, n)
    if #list <= n then return list end
    local shuffled = shuffle(list)
    local result = {}
    for i = 1, n do result[i] = shuffled[i] end
    return result
end

local function pickUnusedCategory(ctx)
    local candidates = {}
    for _, catId in ipairs(ctx.stats.catIds) do
        if not ctx.usedCategories[catId] then
            candidates[#candidates + 1] = catId
        end
    end
    if #candidates == 0 then candidates = ctx.stats.catIds end
    if #candidates == 0 then return nil end
    return candidates[math.random(1, #candidates)]
end

local function pickUnusedQuality(ctx, preferHigh)
    local candidates = {}
    for _, qId in ipairs(ctx.stats.qualityIds) do
        if not ctx.usedQualities[qId] then
            candidates[#candidates + 1] = qId
        end
    end
    if #candidates == 0 then candidates = ctx.stats.qualityIds end
    if #candidates == 0 then return nil end

    if preferHigh then
        table.sort(candidates, function(a, b)
            return (QUALITY_ORDER[a] or 0) > (QUALITY_ORDER[b] or 0)
        end)
        local top = math.min(2, #candidates)
        return candidates[math.random(1, top)]
    else
        return candidates[math.random(1, #candidates)]
    end
end

local function makeReveals(ctx, items, targetLevel)
    local reveals = {}
    for _, item in ipairs(items) do
        if item.idx then
            local cur = ctx.itemRevealLevels[item.idx] or 0
            if targetLevel > cur then
                reveals[#reveals + 1] = { itemIdx = item.idx, targetLevel = targetLevel }
            end
        end
    end
    return reveals
end

local function applyReveals(ctx, reveals)
    for _, r in ipairs(reveals) do
        local cur = ctx.itemRevealLevels[r.itemIdx] or 0
        if r.targetLevel > cur then
            ctx.itemRevealLevels[r.itemIdx] = r.targetLevel
        end
    end
end

local function qualityBreakdownText(items)
    local rarCounts = {}
    local rarOrder = {}
    for _, item in ipairs(items) do
        local rar = Config.GetRarity(item.rarity)
        local name = rar.name
        if not rarCounts[name] then
            rarCounts[name] = 0
            rarOrder[#rarOrder + 1] = name
        end
        rarCounts[name] = rarCounts[name] + 1
    end
    local parts = {}
    for _, name in ipairs(rarOrder) do
        parts[#parts + 1] = rarCounts[name] .. "件" .. name
    end
    return table.concat(parts, "、")
end

local function getUnrevealedItems(ctx, belowLevel)
    local candidates = {}
    for _, item in ipairs(ctx.items) do
        if item.idx and (ctx.itemRevealLevels[item.idx] or 0) < belowLevel then
            candidates[#candidates + 1] = item
        end
    end
    return candidates
end

-- ============================================================================
-- 信息生成器（全部接收 ctx 参数）
-- ============================================================================

local generators = {}

function generators.category_quality(ctx, catId)
    catId = catId or pickUnusedCategory(ctx)
    if not catId then return nil end
    local items = ctx.stats.catItems[catId]
    if not items or #items == 0 then return nil end
    local catName = ctx.stats.catNames[catId] or catId

    ctx.usedCategories[catId] = true
    return {
        type = "category_quality",
        text = catName .. "类藏品共" .. #items .. "件：" .. qualityBreakdownText(items),
        reveals = makeReveals(ctx, items, 2),
    }
end

function generators.dual_category_outline(ctx)
    local candidates = {}
    for _, catId in ipairs(ctx.stats.catIds) do
        if not ctx.usedCategories[catId] then
            candidates[#candidates + 1] = catId
        end
    end
    if #candidates < 2 then
        candidates = {}
        for _, catId in ipairs(ctx.stats.catIds) do
            candidates[#candidates + 1] = catId
        end
    end
    if #candidates < 2 then return nil end

    local picked = pickRandom(candidates, 2)
    local allItems = {}
    local names = {}
    for _, catId in ipairs(picked) do
        ctx.usedCategories[catId] = true
        local catName = ctx.stats.catNames[catId] or catId
        names[#names + 1] = catName
        for _, item in ipairs(ctx.stats.catItems[catId] or {}) do
            allItems[#allItems + 1] = item
        end
    end

    return {
        type = "dual_category_outline",
        text = "扫描到" .. table.concat(names, "和") .. "类共" .. #allItems .. "件藏品的轮廓",
        reveals = makeReveals(ctx, allItems, 1),
    }
end

function generators.category_outline(ctx, catId)
    catId = catId or pickUnusedCategory(ctx)
    if not catId then return nil end
    local items = ctx.stats.catItems[catId]
    if not items or #items == 0 then return nil end
    local catName = ctx.stats.catNames[catId] or catId

    ctx.usedCategories[catId] = true
    return {
        type = "category_outline",
        text = "扫描到" .. catName .. "类" .. #items .. "件藏品的轮廓",
        reveals = makeReveals(ctx, items, 1),
    }
end

function generators.quality_group_quality(ctx, qualityId)
    qualityId = qualityId or pickUnusedQuality(ctx, false)
    if not qualityId then return nil end
    local items = ctx.stats.qualityItems[qualityId]
    if not items or #items == 0 then return nil end
    local colorName = QUALITY_COLOR_NAME[qualityId] or qualityId

    ctx.usedQualities[qualityId] = true
    return {
        type = "quality_group_quality",
        text = "鉴别出全部" .. #items .. "件" .. colorName .. "品质藏品",
        reveals = makeReveals(ctx, items, 2),
    }
end

function generators.rarity_size_hint(ctx, qualityId)
    qualityId = qualityId or "gold"
    local items = ctx.stats.qualityItems[qualityId]
    if not items or #items == 0 then
        qualityId = pickUnusedQuality(ctx, true)
        if not qualityId then return nil end
        items = ctx.stats.qualityItems[qualityId]
        if not items or #items == 0 then return nil end
    end

    local colorName = QUALITY_COLOR_NAME[qualityId] or qualityId
    local totalCells = 0
    for _, item in ipairs(items) do
        totalCells = totalCells + (item.w or 1) * (item.h or 1)
    end
    local avgCells = math.floor(totalCells / #items + 0.5)

    ctx.usedQualities[qualityId] = true
    return {
        type = "rarity_size_hint",
        text = colorName .. "品质藏品共" .. #items .. "件，平均占" .. avgCells .. "格",
        reveals = makeReveals(ctx, items, 1),
    }
end

function generators.random_items_full(ctx, n)
    n = n or 3
    local candidates = getUnrevealedItems(ctx, 3)
    if #candidates == 0 then return nil end

    local selected = pickRandom(candidates, n)
    local parts = {}
    for _, item in ipairs(selected) do
        local rar = Config.GetRarity(item.rarity)
        local val = item.realValue or Config.GetItemRealValue(item)
        parts[#parts + 1] = item.name .. "（" .. rar.name .. "，" .. FormatValue(val) .. "）"
    end

    return {
        type = "random_items_full",
        text = "发现" .. #selected .. "件藏品：" .. table.concat(parts, "、"),
        reveals = makeReveals(ctx, selected, 3),
    }
end

function generators.random_highest_full(ctx, n)
    n = n or 1
    local candidates = getUnrevealedItems(ctx, 3)
    if #candidates == 0 then return nil end

    table.sort(candidates, function(a, b)
        return (QUALITY_ORDER[a.rarity] or 0) > (QUALITY_ORDER[b.rarity] or 0)
    end)

    local pool = {}
    local poolSize = math.min(n * 3, #candidates)
    for i = 1, poolSize do
        pool[#pool + 1] = candidates[i]
    end
    local selected = pickRandom(pool, n)

    local parts = {}
    for _, item in ipairs(selected) do
        local rar = Config.GetRarity(item.rarity)
        local val = item.realValue or Config.GetItemRealValue(item)
        parts[#parts + 1] = item.name .. "（" .. rar.name .. "，" .. FormatValue(val) .. "）"
    end

    return {
        type = "random_highest_full",
        text = "发现珍品：" .. table.concat(parts, "、"),
        reveals = makeReveals(ctx, selected, 3),
    }
end

function generators.random_items_quality(ctx, n)
    n = n or 2
    local candidates = getUnrevealedItems(ctx, 2)
    if #candidates == 0 then
        candidates = getUnrevealedItems(ctx, 3)
    end
    if #candidates == 0 then return nil end

    local selected = pickRandom(candidates, n)
    return {
        type = "random_items_quality",
        text = "鉴别" .. #selected .. "件品质：" .. qualityBreakdownText(selected),
        reveals = makeReveals(ctx, selected, 2),
    }
end

function generators.random_items_outline(ctx, n)
    n = n or 3
    local candidates = getUnrevealedItems(ctx, 1)
    if #candidates == 0 then
        candidates = getUnrevealedItems(ctx, 2)
    end
    if #candidates == 0 then return nil end

    local selected = pickRandom(candidates, n)
    return {
        type = "random_items_outline",
        text = "扫描到" .. #selected .. "件藏品的轮廓",
        reveals = makeReveals(ctx, selected, 1),
    }
end

function generators.rarity_count(ctx, qualityId)
    qualityId = qualityId or pickUnusedQuality(ctx, true)
    if not qualityId then return nil end
    local items = ctx.stats.qualityItems[qualityId]
    if not items or #items == 0 then return nil end
    local colorName = QUALITY_COLOR_NAME[qualityId] or qualityId

    ctx.usedQualities[qualityId] = true
    return {
        type = "rarity_count",
        text = colorName .. "品质的藏品有 " .. #items .. " 件",
        reveals = {},
    }
end

function generators.total_count(ctx)
    return {
        type = "total_count",
        text = "仓库中共有 " .. ctx.stats.totalCount .. " 件藏品",
        reveals = {},
    }
end

function generators.category_count(ctx, catId)
    catId = catId or pickUnusedCategory(ctx)
    if not catId then return nil end
    local items = ctx.stats.catItems[catId]
    if not items or #items == 0 then return nil end
    local catName = ctx.stats.catNames[catId] or catId

    ctx.usedCategories[catId] = true
    return {
        type = "category_count",
        text = catName .. "类藏品有 " .. #items .. " 件",
        reveals = {},
    }
end

-- ============================================================================
-- 每轮配置
-- ============================================================================

local ROUND_CONFIG = {
    [1] = {
        { gen = "category_quality" },
        { gen = "dual_category_outline" },
        { gen = "random_items_full", args = { n = 2 } },
        { gen = "random_items_quality", args = { n = 4 } },
        { gen = "quality_group_quality" },
    },
    [2] = {
        { gen = "rarity_size_hint", args = { qualityId = "gold" } },
        { gen = "random_items_quality", args = { n = 3 } },
        { gen = "category_outline" },
        { gen = "random_items_full", args = { n = 1 } },
        { gen = "rarity_count", args = { qualityId = "purple" } },
    },
    [3] = {
        { gen = "random_items_full", args = { n = 3 } },
        { gen = "category_quality" },
        { gen = "random_items_quality", args = { n = 5 } },
        { gen = "random_highest_full", args = { n = 1 } },
        { gen = "category_outline" },
    },
    [4] = {
        { gen = "random_items_quality", args = { n = 2 } },
        { gen = "random_items_full", args = { n = 1 } },
        { gen = "random_items_outline", args = { n = 3 } },
        { gen = "rarity_count" },
        { gen = "category_count" },
    },
    [5] = {
        { gen = "rarity_count", args = { qualityId = "gold" } },
        { gen = "rarity_count" },
        { gen = "category_count" },
        { gen = "random_items_quality", args = { n = 1 } },
        { gen = "random_items_outline", args = { n = 1 } },
    },
}

-- ============================================================================
-- 生成逻辑
-- ============================================================================

local function tryGenerate(ctx, entry)
    local genFn = generators[entry.gen]
    if not genFn then return nil end

    if entry.args then
        if entry.args.qualityId then
            return genFn(ctx, entry.args.qualityId)
        elseif entry.args.n then
            return genFn(ctx, entry.args.n)
        elseif entry.args.catId then
            return genFn(ctx, entry.args.catId)
        end
    end
    return genFn(ctx)
end

local function generateRound(ctx, round)
    local config = ROUND_CONFIG[round]
    if not config then return {} end

    local shuffled = shuffle(config)
    for _, entry in ipairs(shuffled) do
        local info = tryGenerate(ctx, entry)
        if info then
            info.round = round
            info.scope = "public"
            applyReveals(ctx, info.reveals)
            return { info }
        end
    end

    return {}
end

-- ============================================================================
-- 公开接口（ctx 模式）
-- ============================================================================

--- 初始化：分析仓库物品，预生成所有轮次的揭示计划
--- 返回 ctx 对象，后续调用需传入
---@param items table 仓库物品列表
---@return table ctx
function RevealPlanner.Init(items)
    local ctx = {
        items = items,
        itemRevealLevels = {},
        roundPlans = {},
        usedCategories = {},
        usedQualities = {},
        stats = nil,
    }

    for _, item in ipairs(items) do
        if item.idx then
            ctx.itemRevealLevels[item.idx] = 0
        end
    end

    analyze(ctx)

    for round = 1, Config.GAME.MaxRounds do
        ctx.roundPlans[round] = generateRound(ctx, round)
        for _, info in ipairs(ctx.roundPlans[round]) do
            print("[RevealPlanner] Round " .. round .. " [" .. info.type .. "]: " .. info.text)
        end
    end

    return ctx
end

--- 获取某轮的揭示计划
---@param ctx table
---@param round number
---@return table[]
function RevealPlanner.GetRoundPlan(ctx, round)
    return ctx.roundPlans[round] or {}
end

--- 查询某物品当前揭示等级
---@param ctx table
---@param itemIdx number
---@return number
function RevealPlanner.GetItemRevealLevel(ctx, itemIdx)
    return ctx.itemRevealLevels[itemIdx] or 0
end

--- 获取所有物品的揭示等级表
---@param ctx table
---@return table
function RevealPlanner.GetAllRevealLevels(ctx)
    return ctx.itemRevealLevels
end

return RevealPlanner
