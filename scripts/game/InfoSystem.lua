-- ============================================================================
-- InfoSystem.lua - 信息揭露系统
-- 分析仓库内容，生成每轮的全场信息和角色私密线索
-- 统一 revealEvents 引擎
--
-- v2: ctx 参数模式，支持多房间并发
-- ============================================================================

local Config = require("game.Config")
local RevealPlanner = require("game.RevealPlanner")

local InfoSystem = {}

-- ============================================================================
-- 初始化（返回 ctx 对象）
-- ============================================================================

---@param warehouseItems table
---@param players table
---@param warehouseTypeId string|nil
---@return table ctx
function InfoSystem.Init(warehouseItems, players, warehouseTypeId)
    local ctx = {
        warehouseItems = warehouseItems,
        roundInfos = {},
        warehouseTypeId = warehouseTypeId,
        players = players,
        warehouseStats = nil,
        revealCtx = nil,  -- RevealPlanner 的 ctx
    }

    -- 统计仓库数据
    ctx.warehouseStats = InfoSystem.AnalyzeWarehouse(warehouseItems)

    -- 初始化专精匹配（兼容旧数据）
    InfoSystem.InitSpecialty(ctx, players)

    -- RevealPlanner 初始化（返回其 ctx）
    ctx.revealCtx = RevealPlanner.Init(warehouseItems)

    print("[InfoSystem] Initialized with " .. #warehouseItems .. " items (lazy generation)")
    print("[InfoSystem] Total value: " .. ctx.warehouseStats.totalValue)

    return ctx
end

--- 按需生成指定轮次的信息（反作弊）
local function EnsureRoundGenerated(ctx, round)
    if ctx.roundInfos[round] then return end
    ctx.roundInfos[round] = {
        publics = RevealPlanner.GetRoundPlan(ctx.revealCtx, round),
        skills = InfoSystem.GenerateSkillInfos(ctx, round, ctx.players),
    }
    print("[InfoSystem] Generated info for round " .. round .. " on demand")
end

-- ============================================================================
-- 初始化专精匹配（兼容旧数据，新角色不再使用）
-- ============================================================================

function InfoSystem.InitSpecialty(ctx, players)
    if not Config.WAREHOUSE_TYPES then return end
    local typeIds = {}
    for typeId, _ in pairs(Config.WAREHOUSE_TYPES) do
        typeIds[#typeIds + 1] = typeId
    end
    for _, player in ipairs(players) do
        local char = player.character
        if char.passiveEffect and char.passiveEffect.type == "specialty" then
            local randType = typeIds[math.random(1, #typeIds)]
            player.specialtyType = randType
            player.specialtyMatch = (randType == ctx.warehouseTypeId)
            local typeName = Config.WAREHOUSE_TYPES[randType] and Config.WAREHOUSE_TYPES[randType].name or randType
            print("[InfoSystem] " .. char.name .. " specialty: " .. typeName
                .. (player.specialtyMatch and " (MATCH!)" or " (no match)"))
        end
    end
end

-- ============================================================================
-- 分析仓库内容，建立统计数据（纯函数，不依赖 ctx）
-- ============================================================================

function InfoSystem.AnalyzeWarehouse(items)
    local stats = {
        totalCount = #items,
        totalValue = 0,
        categoryCounts = {},
        categoryNames = {},
        rarityCounts = {},
        rarityNames = {},
        highestRarity = nil,
        lowestRarity = nil,
        mostValuableItem = nil,
        leastValuableItem = nil,
        rarityOrder = {},
    }

    for i, r in ipairs(Config.RARITY) do
        stats.rarityOrder[r.id] = i
    end

    local highIdx, lowIdx = 0, 999
    local highVal, lowVal = 0, 999999999

    for _, item in ipairs(items) do
        local realValue = item.realValue or Config.GetItemRealValue(item)
        stats.totalValue = stats.totalValue + realValue

        if item.category then
            local cat = Config.GetCategory(item.category)
            stats.categoryCounts[item.category] = (stats.categoryCounts[item.category] or 0) + 1
            stats.categoryNames[item.category] = cat.name
        end

        local rar = Config.GetRarity(item.rarity)
        stats.rarityCounts[item.rarity] = (stats.rarityCounts[item.rarity] or 0) + 1
        stats.rarityNames[item.rarity] = rar.name

        local rIdx = stats.rarityOrder[item.rarity] or 0
        if rIdx > highIdx then
            highIdx = rIdx
            stats.highestRarity = item.rarity
        end
        if rIdx < lowIdx then
            lowIdx = rIdx
            stats.lowestRarity = item.rarity
        end
        if realValue > highVal then
            highVal = realValue
            stats.mostValuableItem = item
        end
        if realValue < lowVal then
            lowVal = realValue
            stats.leastValuableItem = item
        end
    end

    return stats
end

-- ============================================================================
-- 工具函数
-- ============================================================================

function InfoSystem.MakeRarityReveals(ctx, rarityId)
    local reveals = {}
    for _, item in ipairs(ctx.warehouseItems) do
        if item.rarity == rarityId and item.idx then
            reveals[#reveals + 1] = { itemIdx = item.idx, targetLevel = 2 }
        end
    end
    return reveals
end

-- ============================================================================
-- 揭示事件引擎（统一处理 revealEvents）
-- ============================================================================

function InfoSystem.ShouldTrigger(trigger, round)
    if trigger == "every_round" then return true end
    local exactRound = trigger:match("^round_(%d+)$")
    if exactRound then return round == tonumber(exactRound) end
    local fromRound = trigger:match("^from_round_(%d+)$")
    if fromRound then return round >= tonumber(fromRound) end
    return false
end

function InfoSystem.FilterByCategory(ctx, category)
    if not category then return ctx.warehouseItems end
    local catSet = {}
    if type(category) == "string" then
        catSet[category] = true
    elseif type(category) == "table" then
        for _, c in ipairs(category) do catSet[c] = true end
    end
    local result = {}
    for _, item in ipairs(ctx.warehouseItems) do
        if catSet[item.category] then result[#result + 1] = item end
    end
    return result
end

function InfoSystem.GetCategoryDisplayName(category)
    if not category then return nil end
    if type(category) == "string" then
        local cat = Config.GetCategory(category)
        return cat and cat.name or category
    elseif type(category) == "table" then
        local names = {}
        for _, c in ipairs(category) do
            local cat = Config.GetCategory(c)
            names[#names + 1] = cat and cat.name or c
        end
        return table.concat(names, "和")
    end
    return nil
end

function InfoSystem.PickRandomItems(candidates, n)
    if #candidates <= n then return candidates end
    local copy = {}
    for i, item in ipairs(candidates) do copy[i] = item end
    for i = #copy, 2, -1 do
        local j = math.random(1, i)
        copy[i], copy[j] = copy[j], copy[i]
    end
    local result = {}
    for i = 1, n do result[i] = copy[i] end
    return result
end

function InfoSystem.PickHighestItems(ctx, candidates, n)
    local sorted = {}
    for i, item in ipairs(candidates) do sorted[i] = item end
    table.sort(sorted, function(a, b)
        local aIdx = ctx.warehouseStats.rarityOrder[a.rarity] or 0
        local bIdx = ctx.warehouseStats.rarityOrder[b.rarity] or 0
        if aIdx ~= bIdx then return aIdx > bIdx end
        local aVal = a.realValue or Config.GetItemRealValue(a)
        local bVal = b.realValue or Config.GetItemRealValue(b)
        return aVal > bVal
    end)
    local result = {}
    for i = 1, math.min(n, #sorted) do result[i] = sorted[i] end
    return result
end

function InfoSystem.SelectItems(ctx, target, candidates)
    if target == "all" or target == "category_all" then
        return candidates
    end
    local n = tonumber(target:match("(%d+)$"))
    if not n then return {} end

    if target:match("^random_") or target:match("^category_random_") then
        return InfoSystem.PickRandomItems(candidates, n)
    elseif target:match("^highest_") then
        return InfoSystem.PickHighestItems(ctx, candidates, n)
    elseif target:match("^rare_random_") then
        local rares = {}
        for _, item in ipairs(candidates) do
            local rIdx = ctx.warehouseStats.rarityOrder[item.rarity] or 0
            if rIdx >= 4 then rares[#rares + 1] = item end
        end
        return InfoSystem.PickRandomItems(rares, n)
    end
    return {}
end

function InfoSystem.ProcessRevealEvent(ctx, event, playerIdx, round)
    local level = event.level
    local target = event.target
    local category = event.category
    local candidates = InfoSystem.FilterByCategory(ctx, category)
    local catName = InfoSystem.GetCategoryDisplayName(category)

    if level == "L0" then
        local text
        if catName then
            text = catName .. "类共有 " .. #candidates .. " 件物品"
        else
            text = "仓库共有 " .. #candidates .. " 件物品"
        end
        return { text = text, icon = "" }
    end

    local selected = InfoSystem.SelectItems(ctx, target, candidates)
    if #selected == 0 then return nil end

    local levelNum = ({ L1 = 1, L2 = 2, L3 = 3 })[level] or 2
    local reveals = {}
    for _, item in ipairs(selected) do
        if item.idx then
            reveals[#reveals + 1] = { itemIdx = item.idx, targetLevel = levelNum }
        end
    end

    local text
    if level == "L1" then
        if catName then
            text = "你看到了 " .. #selected .. " 件" .. catName .. "物品的轮廓"
        else
            text = "你看到了 " .. #selected .. " 件物品的轮廓"
        end

    elseif level == "L2" then
        local rarCounts = {}
        local rarOrder = {}
        for _, item in ipairs(selected) do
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
        local prefix = catName and (catName .. "中") or ""
        text = "鉴别" .. prefix .. #selected .. "件品质：" .. table.concat(parts, "、")

    elseif level == "L3" then
        local parts = {}
        for _, item in ipairs(selected) do
            local rar = Config.GetRarity(item.rarity)
            local val = item.realValue or Config.GetItemRealValue(item)
            parts[#parts + 1] = item.name .. "（" .. rar.name .. "，" .. FormatValue(val) .. "）"
        end
        text = "看透：" .. table.concat(parts, "、")
    else
        return nil
    end

    local result = { text = text, icon = "", reveals = reveals }

    if level == "L3" and #selected >= 1 then
        result.revealedItem = selected[1]
    end

    return result
end

-- ============================================================================
-- 生成角色私密线索
-- ============================================================================

function InfoSystem.GenerateSkillInfos(ctx, round, players)
    local skills = {}

    for idx, player in ipairs(players) do
        local char = player.character
        local revealEvents = char.revealEvents
        local infos = {}

        if revealEvents then
            for _, event in ipairs(revealEvents) do
                if InfoSystem.ShouldTrigger(event.trigger, round) then
                    local result = InfoSystem.ProcessRevealEvent(ctx, event, idx, round)
                    if result then
                        infos[#infos + 1] = result
                    end
                end
            end
        end

        if #infos > 0 then
            local info = infos[1]
            info.round = round
            info.scope = "skill"
            info.targetPlayer = idx
            if #infos > 1 then
                info.extraInfos = {}
                for i = 2, #infos do
                    infos[i].round = round
                    infos[i].scope = "skill"
                    infos[i].targetPlayer = idx
                    info.extraInfos[#info.extraInfos + 1] = infos[i]
                end
            end
            skills[idx] = info

            if player.isHuman then
                print("[InfoSystem] Round " .. round .. " skill for " .. player.name .. ": " .. info.text)
                if info.extraInfos then
                    for _, extra in ipairs(info.extraInfos) do
                        print("[InfoSystem]   extra: " .. extra.text)
                    end
                end
            end
        end
    end

    return skills
end

-- ============================================================================
-- 主动技能：全仓透视
-- ============================================================================

function InfoSystem.RevealTopItems(ctx, count, skip)
    skip = skip or 0
    local sorted = {}
    for _, item in ipairs(ctx.warehouseItems) do
        sorted[#sorted + 1] = item
    end
    table.sort(sorted, function(a, b)
        local va = a.realValue or Config.GetItemRealValue(a)
        local vb = b.realValue or Config.GetItemRealValue(b)
        return va > vb
    end)

    local result = {}
    local startIdx = skip + 1
    local endIdx = math.min(skip + count, #sorted)
    for i = startIdx, endIdx do
        local item = sorted[i]
        local rar = Config.GetRarity(item.rarity)
        local val = item.realValue or Config.GetItemRealValue(item)
        result[#result + 1] = {
            text = "TOP" .. i .. "：" .. item.name .. "（" .. rar.name .. "，价值 " .. val .. "）",
            icon = "",
            revealedItem = item,
            round = 0,
            scope = "skill",
        }
    end
    return result
end

-- ============================================================================
-- 辅助函数（保留兼容）
-- ============================================================================

function InfoSystem.PickUnrevealedItem(ctx, playerIdx, currentRound)
    local shown = {}
    for r = 1, currentRound - 1 do
        if ctx.roundInfos[r] and ctx.roundInfos[r].skills[playerIdx] then
            local si = ctx.roundInfos[r].skills[playerIdx]
            if si.revealedItem then
                local rid = si.revealedItem.id or si.revealedItem.idx
                if rid then shown[rid] = true end
            end
            if si.extraInfos then
                for _, extra in ipairs(si.extraInfos) do
                    if extra.revealedItem then
                        local rid = extra.revealedItem.id or extra.revealedItem.idx
                        if rid then shown[rid] = true end
                    end
                end
            end
        end
    end
    for r = 1, currentRound do
        if ctx.roundInfos[r] and ctx.roundInfos[r].publics then
            for _, pi in ipairs(ctx.roundInfos[r].publics) do
                if pi.revealedItem then
                    local rid = pi.revealedItem.id or pi.revealedItem.idx
                    if rid then shown[rid] = true end
                end
            end
        end
    end

    local candidates = {}
    for _, item in ipairs(ctx.warehouseItems) do
        local itemId = item.id or item.idx
        if itemId and not shown[itemId] then
            candidates[#candidates + 1] = item
        end
    end

    if #candidates == 0 then return nil end
    return candidates[math.random(1, #candidates)]
end

-- ============================================================================
-- 外部接口（ctx 模式）
-- ============================================================================

function InfoSystem.GetRoundInfos(ctx, round)
    EnsureRoundGenerated(ctx, round)
    return ctx.roundInfos[round]
end

function InfoSystem.GetAllPublicInfos(ctx, upToRound)
    local result = {}
    for r = 1, upToRound do
        EnsureRoundGenerated(ctx, r)
        if ctx.roundInfos[r] and ctx.roundInfos[r].publics then
            for _, info in ipairs(ctx.roundInfos[r].publics) do
                result[#result + 1] = info
            end
        end
    end
    return result
end

function InfoSystem.GetPlayerSkillInfos(ctx, playerIdx, upToRound)
    local result = {}
    for r = 1, upToRound do
        EnsureRoundGenerated(ctx, r)
        if ctx.roundInfos[r] and ctx.roundInfos[r].skills[playerIdx] then
            result[#result + 1] = ctx.roundInfos[r].skills[playerIdx]
        end
    end
    return result
end

function InfoSystem.GetWarehouseStats(ctx)
    return ctx.warehouseStats
end

return InfoSystem
