-- ============================================================================
-- WarehouseGenerator.lua - 仓库生成算法
-- 根据区域+仓库类型生成物品并放置到 m×n 格子中
-- ============================================================================

local Config = require("game.Config")

local WG = {}

-- 仓库类型 → 物品配置模块的映射
-- 值为字符串时使用单个模块，值为数组时合并多个模块的物品池
local warehouseModules = {
    grocery  = "game.Config.Warehouses.ItemPool",
    techpark = "game.Config.Warehouses.TechPark",
    datacenter = { "game.Config.Warehouses.DataCenter", "game.Config.Warehouses.ItemPool" },
    bondedport = { "game.Config.Warehouses.BondedPort", "game.Config.Warehouses.ItemPool" },
    shipwreck  = "game.Config.Warehouses.Shipwreck",
}

-- 常量
local COLS = Config.GAME.LootColumns         -- 10
local MAX_ROWS = Config.GAME.LootMaxRows     -- 20
local MAX_CELLS = COLS * MAX_ROWS            -- 200

-- ============================================================================
-- 预算制权重计算
-- 根据剩余预算和剩余件数，动态计算每件物品的选取权重
-- 核心思想：物品价值越接近"当前目标均价"，权重越高
-- ============================================================================

--- 计算物品的预算制权重
--- @param value number 物品价值
--- @param targetPerPick number 当前目标均价（剩余预算 / 剩余件数）
--- @return number weight 选取权重
local function budgetWeight(value, targetPerPick)
    if targetPerPick <= 0 then targetPerPick = 1 end
    local ratio = value / targetPerPick
    local logRatio = math.log(ratio)
    local k = 1.5
    return math.exp(-k * logRatio * logRatio)
end

-- ============================================================================
-- 内部工具函数
-- ============================================================================

-- 根据权重数组随机选择一个索引（1-based）
local function weightedRandom(weights)
    local total = 0
    for i = 1, #weights do
        total = total + weights[i]
    end
    if total <= 0 then return 1 end
    local r = math.random() * total
    local acc = 0
    for i = 1, #weights do
        acc = acc + weights[i]
        if r <= acc then return i end
    end
    return #weights
end

-- 在 min 和 max 之间取随机整数（含两端）
local function randInt(minVal, maxVal)
    return math.random(minVal, maxVal)
end

-- ============================================================================
-- 格子系统（2D 网格，支持 m×n 物品放置）
-- ============================================================================

local function createGrid()
    local grid = {}
    for r = 1, MAX_ROWS do
        grid[r] = {}
        for c = 1, COLS do
            grid[r][c] = 0
        end
    end
    return grid
end

local function canPlace(grid, row, col, w, h)
    if col + w - 1 > COLS then return false end
    if row + h - 1 > MAX_ROWS then return false end
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if grid[r][c] ~= 0 then return false end
        end
    end
    return true
end

local function placeItem(grid, row, col, w, h, itemIdx)
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            grid[r][c] = itemIdx
        end
    end
end

local function gapScore(grid, row, col, w, h)
    local score = 0
    for c = col, col + w - 1 do
        if row > 1 then
            if grid[row - 1][c] ~= 0 then score = score + 1 end
        else
            score = score + 1
        end
        if row + h <= MAX_ROWS then
            if grid[row + h][c] ~= 0 then score = score + 1 end
        end
    end
    for r = row, row + h - 1 do
        if col > 1 then
            if grid[r][col - 1] ~= 0 then score = score + 1 end
        else
            score = score + 1
        end
        if col + w <= COLS then
            if grid[r][col + w] ~= 0 then score = score + 1 end
        end
    end
    return score
end

local function getUsedRows(grid)
    for r = MAX_ROWS, 1, -1 do
        for c = 1, COLS do
            if grid[r][c] ~= 0 then return r end
        end
    end
    return 0
end

local function findBestPosition(grid, w, h)
    local usedRows = getUsedRows(grid)

    if usedRows > 0 then
        local bestRow, bestCol = nil, nil
        local bestScore = -1

        for r = 1, usedRows do
            for c = 1, COLS do
                if canPlace(grid, r, c, w, h) then
                    local score = gapScore(grid, r, c, w, h)
                    if score > bestScore then
                        bestScore = score
                        bestRow = r
                        bestCol = c
                    end
                end
            end
        end

        if bestRow then return bestRow, bestCol end
    end

    local startRow = usedRows + 1
    for r = startRow, MAX_ROWS do
        for c = 1, COLS do
            if canPlace(grid, r, c, w, h) then
                return r, c
            end
        end
    end

    return nil, nil
end

local function countOccupied(grid)
    local count = 0
    for r = 1, MAX_ROWS do
        for c = 1, COLS do
            if grid[r][c] ~= 0 then count = count + 1 end
        end
    end
    return count
end

-- ============================================================================
-- 物品生成（按仓库类型动态加载物品池）
-- ============================================================================

local poolCache = {}

local function loadModuleItems(moduleName, sizeGroups, allItems, seenNames)
    local mod = require(moduleName)
    for _, cat in ipairs(mod.categories) do
        local catWeight = mod.categoryWeights[cat.id] or 1
        for _, item in ipairs(cat.items) do
            if seenNames[item.name] then goto skipItem end
            seenNames[item.name] = true

            local w = item.cols
            local h = item.rows
            local entry = {
                item = item,
                catIcon = cat.icon,
                catId = cat.id,
                w = w,
                h = h,
                catWeight = catWeight,
            }
            allItems[#allItems + 1] = entry

            local cells = w * h
            local groupIdx = Config.ITEM_SIZE_GROUPS[cells] or 1
            local group = sizeGroups[groupIdx]
            group[#group + 1] = entry

            ::skipItem::
        end
    end
end

local function getPool(whTypeId)
    if poolCache[whTypeId] then return poolCache[whTypeId] end

    local moduleSpec = warehouseModules[whTypeId]
    if not moduleSpec then
        moduleSpec = warehouseModules["grocery"]
        whTypeId = "grocery"
        if poolCache[whTypeId] then return poolCache[whTypeId] end
    end

    local sizeGroups = { {}, {}, {}, {}, {} }
    local allItems = {}
    local seenNames = {}

    if type(moduleSpec) == "table" then
        for _, modName in ipairs(moduleSpec) do
            loadModuleItems(modName, sizeGroups, allItems, seenNames)
        end
    else
        loadModuleItems(moduleSpec, sizeGroups, allItems, seenNames)
    end

    local pool = { sizeGroups = sizeGroups, allItems = allItems }
    poolCache[whTypeId] = pool
    return pool
end

local function pickWeightedBudget(pool, targetPerPick)
    local total = 0
    for _, e in ipairs(pool) do
        e._dynWeight = e.catWeight * budgetWeight(e.item.value, targetPerPick)
        total = total + e._dynWeight
    end
    if total <= 0 then return pool[1] end
    local r = math.random() * total
    local acc = 0
    for _, e in ipairs(pool) do
        acc = acc + e._dynWeight
        if r <= acc then return e end
    end
    return pool[#pool]
end

local function pickWeightedCategory(pool)
    local total = 0
    for _, e in ipairs(pool) do
        total = total + e.catWeight
    end
    if total <= 0 then return pool[1] end
    local r = math.random() * total
    local acc = 0
    for _, e in ipairs(pool) do
        acc = acc + e.catWeight
        if r <= acc then return e end
    end
    return pool[#pool]
end

local function pickFromPool(whTypeId, whType, usedNames, targetPerPick, maxValue)
    local pool = getPool(whTypeId)

    local sizeWeights = whType.sizeWeights
    local attempts = 0
    while attempts < 10 do
        local groupIdx = weightedRandom(sizeWeights)
        local group = pool.sizeGroups[groupIdx]
        if #group > 0 then
            local available = {}
            for _, e in ipairs(group) do
                if not usedNames[e.item.name] and (not maxValue or e.item.value <= maxValue) then
                    available[#available + 1] = e
                end
            end
            if #available > 0 then
                if targetPerPick then
                    return pickWeightedBudget(available, targetPerPick)
                else
                    return pickWeightedCategory(available)
                end
            end
            if targetPerPick then
                return pickWeightedBudget(group, targetPerPick)
            else
                return pickWeightedCategory(group)
            end
        end
        attempts = attempts + 1
    end

    if targetPerPick then
        return pickWeightedBudget(pool.allItems, targetPerPick)
    else
        return pickWeightedCategory(pool.allItems)
    end
end

-- Fisher-Yates 洗牌
local function shuffle(t)
    for i = #t, 2, -1 do
        local j = math.random(1, i)
        t[i], t[j] = t[j], t[i]
    end
end

-- ============================================================================
-- 仓库期望生成算法
-- ============================================================================

--- Box-Muller 变换生成标准正态随机数
local function randNormal()
    local u1 = math.random()
    local u2 = math.random()
    if u1 < 1e-10 then u1 = 1e-10 end
    return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
end

local function calcValueBounds(whTypeId, targetCells)
    local pool = getPool(whTypeId)
    local entries = {}
    for _, e in ipairs(pool.allItems) do
        local cells = e.w * e.h
        entries[#entries + 1] = {
            valuePerCell = e.item.value / cells,
            cells = cells,
            value = e.item.value,
        }
    end

    table.sort(entries, function(a, b) return a.valuePerCell < b.valuePerCell end)
    local minVal = 0
    local remainMin = targetCells
    for _, e in ipairs(entries) do
        if remainMin <= 0 then break end
        if e.cells <= remainMin then
            minVal = minVal + e.value
            remainMin = remainMin - e.cells
        end
    end

    local maxVal = 0
    local remainMax = targetCells
    for i = #entries, 1, -1 do
        local e = entries[i]
        if remainMax <= 0 then break end
        if e.cells <= remainMax then
            maxVal = maxVal + e.value
            remainMax = remainMax - e.cells
        end
    end

    return minVal, maxVal
end

local function sampleSessionParams(whType, whTypeId)
    local baseValue = whType.expectedValue

    local fillRate = 0.50 + randNormal() * 0.12
    fillRate = math.max(0.15, math.min(0.85, fillRate))
    local targetCells = math.floor(MAX_CELLS * fillRate)
    targetCells = math.max(10, math.min(MAX_CELLS - 10, targetCells))

    local boundMin, boundMax = calcValueBounds(whTypeId, targetCells)

    local sigma = baseValue * 0.304
    local targetValue = baseValue + randNormal() * sigma
    targetValue = math.max(boundMin, math.min(boundMax, targetValue))
    targetValue = math.max(baseValue * 0.10, targetValue)

    return targetValue, targetCells
end

-- ============================================================================
-- 主生成函数
-- ============================================================================

function WG.Generate(regionId, warehouseTypeId, diffIdx)
    -- 1. 确定区域
    local region
    if regionId then
        for _, r in ipairs(Config.REGIONS) do
            if r.id == regionId then region = r; break end
        end
    end
    if not region then
        region = Config.REGIONS[math.random(1, #Config.REGIONS)]
    end

    -- 2. 确定难度
    local difficulties = region.difficulties or {}
    local difficultyIdx = diffIdx or 1
    local difficulty = difficulties[difficultyIdx] or difficulties[1]
    if not difficulty then
        difficulty = { level = "normal", label = "普通", entryFee = 0, expectedValue = 100000, rarityWeights = { 55, 25, 12, 5, 3 } }
    end

    -- 3. 确定仓库类型
    local whTypeId = warehouseTypeId
    if not whTypeId then
        local types = region.warehouseTypes
        whTypeId = types[math.random(1, #types)]
    end
    local whType = Config.WAREHOUSE_TYPES[whTypeId]
    if not whType then
        whTypeId = "grocery"
        whType = Config.WAREHOUSE_TYPES[whTypeId]
    end

    -- 4. 合并参数
    local mergedWhType = {
        expectedValue = difficulty.expectedValue,
        sizeWeights = whType.sizeWeights,
    }

    -- 5. 采样本局参数
    local targetValue, targetCells = sampleSessionParams(mergedWhType, whTypeId)

    -- ================================================================
    -- 两阶段选品
    -- ================================================================
    local usedNames = {}
    local selected = {}
    local totalSelectedCells = 0
    local totalSelectedValue = 0

    -- 阶段1：填充物（~75% 格子）
    local fillerMaxValue = targetValue * 0.25
    local fillCells = math.floor(targetCells * 0.75)
    local failCount = 0
    while totalSelectedCells < fillCells and failCount < 10 do
        local entry = pickFromPool(whTypeId, whType, usedNames, nil, fillerMaxValue)
        local itemCells = entry.w * entry.h
        if totalSelectedCells + itemCells > fillCells + 5 then
            local found = false
            for _ = 1, 8 do
                entry = pickFromPool(whTypeId, whType, usedNames, nil, fillerMaxValue)
                itemCells = entry.w * entry.h
                if totalSelectedCells + itemCells <= fillCells + 5 then
                    found = true
                    break
                end
            end
            if not found then
                failCount = failCount + 1
                goto continuePhase1
            end
        end
        failCount = 0
        usedNames[entry.item.name] = true
        selected[#selected + 1] = entry
        totalSelectedCells = totalSelectedCells + itemCells
        totalSelectedValue = totalSelectedValue + entry.item.value
        ::continuePhase1::
    end

    -- 阶段2：高价物品（剩余格子，预算制驱动）
    local remainBudget = targetValue - totalSelectedValue
    failCount = 0
    while totalSelectedCells < targetCells and failCount < 10 do
        local remainCells = targetCells - totalSelectedCells
        local estRemainItems = math.max(1, math.ceil(remainCells / 2.5))
        local targetPerPick = remainBudget / estRemainItems
        if targetPerPick <= 0 then targetPerPick = 1 end

        local entry = pickFromPool(whTypeId, whType, usedNames, targetPerPick)
        local itemCells = entry.w * entry.h
        if totalSelectedCells + itemCells > targetCells + 5 then
            local found = false
            for _ = 1, 8 do
                entry = pickFromPool(whTypeId, whType, usedNames, targetPerPick)
                itemCells = entry.w * entry.h
                if totalSelectedCells + itemCells <= targetCells + 5 then
                    found = true
                    break
                end
            end
            if not found then
                failCount = failCount + 1
                goto continuePhase2
            end
        end
        failCount = 0
        usedNames[entry.item.name] = true
        selected[#selected + 1] = entry
        totalSelectedCells = totalSelectedCells + itemCells
        totalSelectedValue = totalSelectedValue + entry.item.value
        remainBudget = remainBudget - entry.item.value
        ::continuePhase2::
    end

    -- ================================================================
    -- 打乱顺序后统一放置
    -- ================================================================
    shuffle(selected)

    local items = {}
    local grid = createGrid()
    local occupiedCells = 0

    for _, entry in ipairs(selected) do
        local w = entry.w
        local h = entry.h
        local row, col = findBestPosition(grid, w, h)
        if row then
            local realValue = entry.item.value
            local item = {
                idx = #items + 1,
                name = entry.item.name,
                icon = entry.catIcon,
                w = w,
                h = h,
                rarity = entry.item.quality,
                baseValue = entry.item.value,
                realValue = realValue,
                gridRow = row,
                gridCol = col,
                category = entry.catId,
                image = entry.item.image,
                desc = entry.item.desc,
            }
            items[#items + 1] = item
            placeItem(grid, row, col, w, h, item.idx)
            occupiedCells = occupiedCells + (w * h)
        end
    end

    -- 5. 计算实际使用的行数
    local usedRows = 0
    for r = MAX_ROWS, 1, -1 do
        for c = 1, COLS do
            if grid[r][c] ~= 0 then
                usedRows = r
                goto foundLastRow
            end
        end
    end
    ::foundLastRow::

    -- 6. 计算总价值
    local totalValue = 0
    for _, item in ipairs(items) do
        totalValue = totalValue + item.realValue
    end

    -- 7. 生成仓库名称
    local warehouseName = whType.name

    local result = {
        region = region,
        warehouseTypeId = whTypeId,
        warehouseTypeName = whType.name,
        warehouseName = warehouseName,
        items = items,
        grid = grid,
        totalCells = occupiedCells,
        targetCells = targetCells,
        targetValue = math.floor(targetValue),
        totalValue = totalValue,
        usedRows = usedRows,
        itemCount = #items,
    }

    print("[WarehouseGenerator] Generated: " .. warehouseName)
    print("  Region: " .. region.name .. ", Type: " .. whType.name .. ", Difficulty: " .. (difficulty.label or "?"))
    print("  Target: value=" .. math.floor(targetValue) .. ", cells=" .. targetCells .. "/" .. MAX_CELLS
        .. " (" .. math.floor(targetCells/MAX_CELLS*100) .. "%)")
    print("  Actual: items=" .. #items .. ", cells=" .. occupiedCells .. ", value=" .. totalValue)
    print("  Rows used: " .. usedRows .. "/" .. MAX_ROWS)
    print("  Deviation: " .. (totalValue > 0 and (math.floor((totalValue/difficulty.expectedValue - 1) * 100) .. "% from expected") or "N/A"))

    return result
end

--- 获取格子中某位置的物品信息
function WG.GetItemAt(result, row, col)
    local idx = result.grid[row] and result.grid[row][col]
    if not idx or idx == 0 then return nil end
    return result.items[idx]
end

--- 检查 (row, col) 是否为某物品的左上角
function WG.IsItemOrigin(result, row, col)
    local item = WG.GetItemAt(result, row, col)
    if not item then return false end
    return item.gridRow == row and item.gridCol == col
end

--- 打印格子布局（调试用）
function WG.DebugPrintGrid(result)
    print("=== Grid Layout (" .. COLS .. "x" .. result.usedRows .. ") ===")
    for r = 1, math.max(result.usedRows, 1) do
        local line = string.format("%2d |", r)
        for c = 1, COLS do
            local v = result.grid[r][c]
            if v == 0 then
                line = line .. " . "
            else
                line = line .. string.format("%2d ", v)
            end
        end
        print(line)
    end
    print("   +" .. string.rep("---", COLS))

    print("\n=== Items ===")
    for _, item in ipairs(result.items) do
        local rarityData = Config.GetRarity(item.rarity)
        print(string.format("  #%d %s [%s] %dx%d @(%d,%d) val=%d",
            item.idx, item.icon .. item.name, rarityData.name,
            item.w, item.h, item.gridRow, item.gridCol, item.realValue))
    end
end

--- 获取指定仓库类型的完整物品池
function WG.GetItemPool(whTypeId)
    local pool = getPool(whTypeId)
    if not pool then return {} end

    local result = {}
    for _, entry in ipairs(pool.allItems) do
        local t = entry.item
        result[#result + 1] = {
            name     = t.name,
            w        = t.cols,
            h        = t.rows,
            rarity   = t.quality,
            value    = t.value,
            image    = t.image or "",
            desc     = t.desc or "",
            category = entry.catId,
        }
    end
    return result
end

return WG
