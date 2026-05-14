-- ============================================================================
-- EstimateValue.lua - 仓库估价算法（多人版）
-- 从 bidK 移植，适配多房间架构
-- 支持两种模式：
--   "min"      : 最低估价（保守，用于出价上限保护）
--   "expected" : 期望估价（中性，用于仓库质量判断）
-- ============================================================================

local Config = require("game.Config")

local EstimateValue = {}

-- ============================================================================
-- 仓库类型 -> 物品配置模块映射（与 WarehouseGenerator 保持一致）
-- ============================================================================

local warehouseModules = {
    grocery    = "game.Config.Warehouses.ItemPool",
    techpark   = "game.Config.Warehouses.TechPark",
    datacenter = "game.Config.Warehouses.DataCenter",
    bondedport = "game.Config.Warehouses.BondedPort",
    shipwreck  = "game.Config.Warehouses.Shipwreck",
}

-- ============================================================================
-- 查找表缓存（按仓库类型缓存）
-- ============================================================================

--- 缓存结构: tableCache[whTypeId] = { min = {...}, avg = {...}, poolAvg = number }
local tableCache = {}

--- 构建指定仓库类型的 min 和 avg 查找表
---@param whTypeId string 仓库类型ID
---@return table tables { min, avg, poolAvg }
local function buildTables(whTypeId)
    if tableCache[whTypeId] then return tableCache[whTypeId] end

    local moduleName = warehouseModules[whTypeId]
    if not moduleName then
        moduleName = warehouseModules["grocery"]
        whTypeId = "grocery"
        if tableCache[whTypeId] then return tableCache[whTypeId] end
    end

    local mod = require(moduleName)

    -- === min 查找表（用于最低估价） ===
    local qualityMinValue = {}
    local qualitySizeMinValue = {}

    -- === avg 查找表（用于期望估价） ===
    local categoryAvg = {}
    local categorySizeAvg = {}
    local categoryQualityAvg = {}
    local qualityAvgWeighted = {}

    local totalCatWeight = 0
    local categoryWeights = mod.categoryWeights or {}

    local qualitySumWeighted = {}
    local qualityCountWeighted = {}

    for _, cat in ipairs(mod.categories) do
        local catId = cat.id
        local catWeight = categoryWeights[catId] or 1
        totalCatWeight = totalCatWeight + catWeight

        local catSum = 0
        local catCount = 0
        local sizeSum = {}
        local sizeCount = {}
        local qualSum = {}
        local qualCount = {}

        for _, item in ipairs(cat.items) do
            local q = item.quality
            local v = item.value
            local w = item.cols
            local h = item.rows

            if not qualityMinValue[q] or v < qualityMinValue[q] then
                qualityMinValue[q] = v
            end
            local sizeKey = q .. ":" .. w .. "x" .. h
            if not qualitySizeMinValue[sizeKey] or v < qualitySizeMinValue[sizeKey] then
                qualitySizeMinValue[sizeKey] = v
            end

            catSum = catSum + v
            catCount = catCount + 1

            local sk = w .. "x" .. h
            sizeSum[sk] = (sizeSum[sk] or 0) + v
            sizeCount[sk] = (sizeCount[sk] or 0) + 1

            qualSum[q] = (qualSum[q] or 0) + v
            qualCount[q] = (qualCount[q] or 0) + 1

            qualitySumWeighted[q] = (qualitySumWeighted[q] or 0) + v * catWeight
            qualityCountWeighted[q] = (qualityCountWeighted[q] or 0) + catWeight
        end

        if catCount > 0 then
            categoryAvg[catId] = catSum / catCount
        end

        for sk, sum in pairs(sizeSum) do
            categorySizeAvg[catId .. ":" .. sk] = sum / sizeCount[sk]
        end

        for q, sum in pairs(qualSum) do
            categoryQualityAvg[catId .. ":" .. q] = sum / qualCount[q]
        end
    end

    for q, sum in pairs(qualitySumWeighted) do
        qualityAvgWeighted[q] = sum / qualityCountWeighted[q]
    end

    local poolAvg = 0
    if totalCatWeight > 0 then
        for _, cat in ipairs(mod.categories) do
            local catId = cat.id
            local catWeight = categoryWeights[catId] or 1
            local catAvg = categoryAvg[catId] or 0
            poolAvg = poolAvg + (catWeight / totalCatWeight) * catAvg
        end
    end

    local tables = {
        min = {
            qualityMinValue = qualityMinValue,
            qualitySizeMinValue = qualitySizeMinValue,
        },
        avg = {
            categoryAvg = categoryAvg,
            categorySizeAvg = categorySizeAvg,
            categoryQualityAvg = categoryQualityAvg,
            qualityAvgWeighted = qualityAvgWeighted,
        },
        poolAvg = poolAvg,
    }
    tableCache[whTypeId] = tables
    return tables
end

-- ============================================================================
-- 取值函数
-- ============================================================================

local function getMinValue(tables, quality, w, h)
    local min = tables.min
    local key = quality .. ":" .. w .. "x" .. h
    return min.qualitySizeMinValue[key] or min.qualityMinValue[quality] or 0
end

local function getExpectedValue(tables, level, item)
    local avg = tables.avg

    if level >= 3 then
        return item.realValue or 0
    end

    local cat = item.category
    local q = item.rarity
    local sk = item.w .. "x" .. item.h

    if level >= 2 then
        if cat then
            local key = cat .. ":" .. q
            if avg.categoryQualityAvg[key] then
                return avg.categoryQualityAvg[key]
            end
        end
        return avg.qualityAvgWeighted[q] or tables.poolAvg
    end

    if level >= 1 then
        if cat then
            local key = cat .. ":" .. sk
            if avg.categorySizeAvg[key] then
                return avg.categorySizeAvg[key]
            end
            return avg.categoryAvg[cat] or tables.poolAvg
        end
        return tables.poolAvg
    end

    if cat then
        return avg.categoryAvg[cat] or tables.poolAvg
    end

    return tables.poolAvg
end

-- ============================================================================
-- 从信息流收集约束（min 模式专用）
-- ============================================================================

local function collectRarityCounts(publicInfos, skillInfos)
    local known = {}

    local function extract(info)
        if info.rarityId and info.rarityCount then
            known[info.rarityId] = info.rarityCount
        end
    end

    local function extractAll(info)
        extract(info)
        if info.extraInfos then
            for _, extra in ipairs(info.extraInfos) do
                extract(extra)
            end
        end
    end

    for _, info in ipairs(publicInfos) do extractAll(info) end
    for _, info in ipairs(skillInfos) do extractAll(info) end
    return known
end

local function collectValueHintLow(publicInfos, skillInfos)
    local bestLow = 0

    local function check(info)
        if info.valueLow and info.valueLow > bestLow then bestLow = info.valueLow end
    end

    for _, info in ipairs(publicInfos) do check(info) end
    for _, info in ipairs(skillInfos) do
        check(info)
        if info.extraInfos then
            for _, extra in ipairs(info.extraInfos) do check(extra) end
        end
    end
    return bestLow
end

-- ============================================================================
-- 核心算法：最低估价 (min 模式)
-- 多人版：items 作为参数传入，不依赖 GameState
-- ============================================================================

--- 计算已知信息下的仓库预估最低总价
---@param infoState table 信息状态 { publicInfos, skillInfos, itemRevealLevels }
---@param whTypeId string|nil 仓库类型ID
---@param items table 仓库物品列表（从 room.auction.items 传入）
---@return number estimatedMin
---@return number knownCount
---@return number totalCount
function EstimateValue.Calculate(infoState, whTypeId, items)
    if not items or #items == 0 then
        return 0, 0, 0
    end

    if not infoState then
        return 0, 0, #items
    end

    local tables = buildTables(whTypeId or "grocery")

    local publicInfos = infoState.publicInfos or {}
    local skillInfos = infoState.skillInfos or {}
    local revealLevels = infoState.itemRevealLevels or {}

    local fullyRevealed = {}
    local qualityRevealed = {}
    local unknownItems = {}

    for _, item in ipairs(items) do
        local level = revealLevels[item.idx] or 0
        if level >= 3 then
            fullyRevealed[#fullyRevealed + 1] = item
        elseif level >= 2 then
            qualityRevealed[#qualityRevealed + 1] = item
        else
            unknownItems[#unknownItems + 1] = item
        end
    end

    local knownCount = #fullyRevealed + #qualityRevealed

    local totalMin = 0

    for _, item in ipairs(fullyRevealed) do
        totalMin = totalMin + (item.realValue or 0)
    end

    for _, item in ipairs(qualityRevealed) do
        totalMin = totalMin + getMinValue(tables, item.rarity, item.w, item.h)
    end

    local rarityCounts = collectRarityCounts(publicInfos, skillInfos)

    if next(rarityCounts) then
        local remaining = {}
        for rarId, count in pairs(rarityCounts) do
            remaining[rarId] = count
        end

        for _, item in ipairs(fullyRevealed) do
            if remaining[item.rarity] then
                remaining[item.rarity] = remaining[item.rarity] - 1
                if remaining[item.rarity] <= 0 then remaining[item.rarity] = nil end
            end
        end
        for _, item in ipairs(qualityRevealed) do
            if remaining[item.rarity] then
                remaining[item.rarity] = remaining[item.rarity] - 1
                if remaining[item.rarity] <= 0 then remaining[item.rarity] = nil end
            end
        end

        local quotas = {}
        for rarId, count in pairs(remaining) do
            for _ = 1, count do
                quotas[#quotas + 1] = rarId
            end
        end

        if #quotas > 0 then
            local whiteBase = 0
            local itemWhiteCost = {}
            for i, item in ipairs(unknownItems) do
                local wc = getMinValue(tables, "white", item.w, item.h)
                itemWhiteCost[i] = wc
                whiteBase = whiteBase + wc
            end

            local quotasByRarity = {}
            for _, rarId in ipairs(quotas) do
                quotasByRarity[rarId] = (quotasByRarity[rarId] or 0) + 1
            end

            local assigned = {}
            for rarId, count in pairs(quotasByRarity) do
                local candidates = {}
                for i, item in ipairs(unknownItems) do
                    if not assigned[i] then
                        local rarCost = getMinValue(tables, rarId, item.w, item.h)
                        local delta = rarCost - itemWhiteCost[i]
                        candidates[#candidates + 1] = { idx = i, delta = delta }
                    end
                end
                table.sort(candidates, function(a, b) return a.delta < b.delta end)
                local take = math.min(count, #candidates)
                for j = 1, take do
                    assigned[candidates[j].idx] = true
                    whiteBase = whiteBase + candidates[j].delta
                end
            end

            totalMin = totalMin + whiteBase
        else
            for _, item in ipairs(unknownItems) do
                totalMin = totalMin + getMinValue(tables, "white", item.w, item.h)
            end
        end
    else
        for _, item in ipairs(unknownItems) do
            totalMin = totalMin + getMinValue(tables, "white", item.w, item.h)
        end
    end

    local hintLow = collectValueHintLow(publicInfos, skillInfos)
    return math.max(totalMin, hintLow), knownCount, #items
end

-- ============================================================================
-- 核心算法：期望估价 (expected 模式)
-- ============================================================================

--- 计算已知信息下的仓库期望总价值
---@param infoState table 信息状态
---@param whTypeId string|nil 仓库类型ID
---@param items table 仓库物品列表
---@return number expectedTotal
---@return number poolAvg
---@return number itemCount
function EstimateValue.CalculateExpected(infoState, whTypeId, items)
    if not items or #items == 0 then
        return 0, 0, 0
    end

    local tables = buildTables(whTypeId or "grocery")

    if not infoState then
        return tables.poolAvg * #items, tables.poolAvg, #items
    end

    local revealLevels = infoState.itemRevealLevels or {}

    local expectedTotal = 0
    for _, item in ipairs(items) do
        local level = revealLevels[item.idx] or 0
        expectedTotal = expectedTotal + getExpectedValue(tables, level, item)
    end

    return expectedTotal, tables.poolAvg, #items
end

-- ============================================================================
-- 辅助接口
-- ============================================================================

function EstimateValue.GetPoolAverage(whTypeId)
    local tables = buildTables(whTypeId or "grocery")
    return tables.poolAvg
end

function EstimateValue.RegisterWarehouseModule(whTypeId, moduleName)
    warehouseModules[whTypeId] = moduleName
    tableCache[whTypeId] = nil
end

return EstimateValue
