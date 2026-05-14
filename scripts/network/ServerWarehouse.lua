-- ============================================================================
-- ServerWarehouse.lua - 仓库系统：网格放置 + 保存/加载/出售/整理/升级
-- 从 Server.lua 提取，依赖注入模式
-- ============================================================================

local Shared = require("network.Shared")
local Config = require("game.Config")
local Room = require("network.Room")

local M = {}

-- 注入的依赖
local EVENTS_
local ConnKey_
local connectionInfo_
local UpdateWealth_  -- function(userId)

--- 初始化模块，注入依赖
---@param deps table { EVENTS, ConnKey, connectionInfo, UpdateWealth }
function M.Init(deps)
    EVENTS_ = deps.EVENTS
    ConnKey_ = deps.ConnKey
    connectionInfo_ = deps.connectionInfo
    UpdateWealth_ = deps.UpdateWealth
end

-- ============================================================================
-- 仓库网格常量和辅助函数
-- ============================================================================

local QUALITY_RANK = { red = 6, gold = 5, purple = 4, blue = 3, green = 2, white = 1 }
local WH_COLS = Config.WAREHOUSE.Cols
local WH_ROWS = Config.WAREHOUSE.Rows

local function whCanPlace(grid, row, col, w, h, maxRows)
    maxRows = maxRows or WH_ROWS
    if col + w - 1 > WH_COLS or row + h - 1 > maxRows then return false end
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if grid[r][c] ~= 0 then return false end
        end
    end
    return true
end

local function whPlaceItem(grid, row, col, w, h, idx)
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            grid[r][c] = idx
        end
    end
end

local function whGapScore(grid, row, col, w, h, maxRows)
    maxRows = maxRows or WH_ROWS
    local score = 0
    for c = col, col + w - 1 do
        if row > 1 then
            if grid[row - 1][c] ~= 0 then score = score + 1 end
        else score = score + 1 end
        if row + h <= maxRows then
            if grid[row + h][c] ~= 0 then score = score + 1 end
        end
    end
    for r = row, row + h - 1 do
        if col > 1 then
            if grid[r][col - 1] ~= 0 then score = score + 1 end
        else score = score + 1 end
        if col + w <= WH_COLS then
            if grid[r][col + w] ~= 0 then score = score + 1 end
        end
    end
    return score
end

local function whGetUsedRows(grid)
    for r = #grid, 1, -1 do
        for c = 1, WH_COLS do
            if grid[r][c] ~= 0 then return r end
        end
    end
    return 0
end

local function whFindBest(grid, w, h, maxRows)
    maxRows = maxRows or WH_ROWS
    local bestRow, bestCol, bestScore = nil, nil, -1
    for r = 1, maxRows do
        for c = 1, WH_COLS do
            if whCanPlace(grid, r, c, w, h, maxRows) then
                local sc = whGapScore(grid, r, c, w, h, maxRows)
                if sc > bestScore then
                    bestScore = sc
                    bestRow = r
                    bestCol = c
                end
            end
        end
    end
    return bestRow, bestCol
end

-- ============================================================================
-- 保存未回收物品到仓库
-- ============================================================================

--- 将对局中未回收的物品保存到云端仓库
---@param room table
---@param seatId number
---@param connection userdata|nil 连接对象（断线时为 nil）
function M.SaveUnrecycledToWarehouse(room, seatId, connection)
    local userId = Room.GetUserId(room, seatId)
    if not userId then return end

    -- 只在结算阶段（赢家）才保存物品
    local winnerSeat = room.auction.settlementWinner
    if not winnerSeat or winnerSeat ~= seatId then
        print("[Server] SaveUnrecycled: seat " .. seatId .. " is not winner, skip")
        return
    end

    local newItems = {}
    for i, item in ipairs(room.auction.items) do
        if not room.recycledSet[i] then
            table.insert(newItems, {
                name = item.name,
                quality = item.rarity,
                price = item.realValue,
                category = item.category,
                icon = item.icon,
                image = item.image,
                gridW = item.w,
                gridH = item.h,
            })
        end
    end
    if #newItems == 0 then return end

    -- 先查询仓库等级，再查仓库数据，确保按玩家实际容量放置
    serverCloud:Get(userId, "warehouseLevel", {
        ok = function(lvScores)
            local whLevel = 1
            if lvScores and lvScores.warehouseLevel then
                whLevel = tonumber(lvScores.warehouseLevel) or 1
            end
            local maxRows = Config.GetWarehouseRows(whLevel)
            print("[Server] SaveUnrecycled: userId=" .. userId .. " whLevel=" .. whLevel .. " maxRows=" .. maxRows)

            serverCloud:Get(userId, "warehouse", {
                ok = function(scores, iscores)
                    local existing = {}
                    if scores and scores.warehouse then
                        local decoded = Shared.Decode(scores.warehouse)
                        if decoded then existing = decoded end
                    end

                    local grid = {}
                    for r = 1, maxRows do
                        grid[r] = {}
                        for c = 1, WH_COLS do grid[r][c] = 0 end
                    end

                    for idx, item in ipairs(existing) do
                        local gx = item.gridX or 1
                        local gy = item.gridY or 1
                        local gw = item.gridW or 1
                        local gh = item.gridH or 1
                        -- 只放入 maxRows 范围内的物品
                        if gy + gh - 1 <= maxRows then
                            whPlaceItem(grid, gy, gx, gw, gh, idx)
                        end
                    end

                    table.sort(newItems, function(a, b)
                        local ra = QUALITY_RANK[a.quality or "white"] or 0
                        local rb = QUALITY_RANK[b.quality or "white"] or 0
                        if ra ~= rb then return ra > rb end
                        return (a.price or 0) > (b.price or 0)
                    end)

                    local autoRecycleValue = 0
                    local storedCount = 0
                    local autoRecycledCount = 0
                    for _, item in ipairs(newItems) do
                        local w = item.gridW or 1
                        local h = item.gridH or 1
                        local row, col = whFindBest(grid, w, h, maxRows)
                        if row then
                            local idx = #existing + 1
                            whPlaceItem(grid, row, col, w, h, idx)
                            item.gridX = col
                            item.gridY = row
                            table.insert(existing, item)
                            storedCount = storedCount + 1
                        else
                            autoRecycleValue = autoRecycleValue + (item.price or 0)
                            autoRecycledCount = autoRecycledCount + 1
                        end
                    end

                    -- 发送存入结果给客户端
                    if connection then
                        local resultData = VariantMap()
                        resultData["StoredCount"] = Variant(storedCount)
                        resultData["AutoRecycledCount"] = Variant(autoRecycledCount)
                        resultData["AutoRecycledGold"] = Variant(autoRecycleValue)
                        connection:SendRemoteEvent(EVENTS_.WAREHOUSE_STORE_RESULT, true, resultData)
                        print("[Server] Warehouse store result: stored=" .. storedCount .. " autoRecycled=" .. autoRecycledCount .. " gold=" .. autoRecycleValue)
                    end

                    local warehouseJson = Shared.Encode(existing)
                    serverCloud:Set(userId, "warehouse", warehouseJson, {
                        ok = function()
                            print("[Server] Warehouse saved: " .. #existing .. " items")
                            UpdateWealth_(userId)
                        end,
                        error = function(c, r) print("[Server] Warehouse save error: " .. tostring(r)) end,
                    })

                    if autoRecycleValue > 0 then
                        Room.AddGold(room, seatId, autoRecycleValue)
                        serverCloud:Add(userId, "gold", autoRecycleValue, {
                            ok = function()
                                print("[Server] Auto-recycle gold +" .. autoRecycleValue)
                                UpdateWealth_(userId)
                            end,
                            error = function(c, r) print("[Server] Auto-recycle gold error: " .. tostring(r)) end,
                        })
                    end
                end,
                error = function(code, reason)
                    print("[Server] Warehouse fetch error: " .. tostring(reason))
                end,
            })
        end,
        error = function(code, reason)
            print("[Server] warehouseLevel fetch error: " .. tostring(reason))
        end,
    })
end

-- ============================================================================
-- 加载仓库
-- ============================================================================

function M.HandleLoadWarehouse(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey_(connection)
    local info = connectionInfo_[key]
    local userId = info and info.userId or nil

    if not userId then
        local data = VariantMap()
        data["ItemsJson"] = Variant("[]")
        connection:SendRemoteEvent(EVENTS_.WAREHOUSE_DATA, true, data)
        return
    end

    -- 先读仓库数据
    serverCloud:Get(userId, "warehouse", {
        ok = function(scores, iscores)
            local items = {}
            if scores and scores.warehouse then
                local decoded = Shared.Decode(scores.warehouse)
                if decoded then items = decoded end
            end

            -- 再读仓库等级
            serverCloud:Get(userId, "warehouseLevel", {
                ok = function(lvScores)
                    local warehouseLevel = 1
                    if lvScores and lvScores.warehouseLevel then
                        warehouseLevel = tonumber(lvScores.warehouseLevel) or 1
                    end

                    -- 加载仓库时保留已保存的位置，只对没有位置的物品分配新位置
                    if #items > 0 then
                        local grid = {}
                        for r = 1, WH_ROWS do
                            grid[r] = {}
                            for c = 1, WH_COLS do grid[r][c] = 0 end
                        end

                        -- 第1遍：先把有位置的物品放入网格
                        local noPos = {}
                        for idx, item in ipairs(items) do
                            local w = item.gridW or 1
                            local h = item.gridH or 1
                            if item.gridX and item.gridY then
                                local col, row = item.gridX, item.gridY
                                if whCanPlace(grid, row, col, w, h) then
                                    whPlaceItem(grid, row, col, w, h, idx)
                                else
                                    -- 位置冲突，归为无位置
                                    noPos[#noPos + 1] = idx
                                end
                            else
                                noPos[#noPos + 1] = idx
                            end
                        end

                        -- 第2遍：为没有位置的物品寻找空位
                        for _, idx in ipairs(noPos) do
                            local item = items[idx]
                            local w = item.gridW or 1
                            local h = item.gridH or 1
                            local row, col = whFindBest(grid, w, h)
                            if row then
                                whPlaceItem(grid, row, col, w, h, idx)
                                item.gridX = col
                                item.gridY = row
                            end
                        end
                    end

                    local data = VariantMap()
                    data["ItemsJson"] = Variant(Shared.Encode(items))
                    data["WarehouseLevel"] = Variant(warehouseLevel)
                    data["WarehouseRows"] = Variant(Config.GetWarehouseRows(warehouseLevel))
                    connection:SendRemoteEvent(EVENTS_.WAREHOUSE_DATA, true, data)
                    print("[Server] Warehouse data sent (" .. #items .. " items, Lv" .. warehouseLevel .. ")")
                end,
                error = function()
                    -- 等级查询失败，仍然发送物品（等级默认1）
                    local data = VariantMap()
                    data["ItemsJson"] = Variant(Shared.Encode(items))
                    data["WarehouseLevel"] = Variant(1)
                    data["WarehouseRows"] = Variant(Config.GetWarehouseRows(1))
                    connection:SendRemoteEvent(EVENTS_.WAREHOUSE_DATA, true, data)
                end,
            })
        end,
        error = function(code, reason)
            print("[Server] Warehouse load error: " .. tostring(reason))
            local data = VariantMap()
            data["ItemsJson"] = Variant("[]")
            data["WarehouseLevel"] = Variant(1)
            data["WarehouseRows"] = Variant(Config.GetWarehouseRows(1))
            connection:SendRemoteEvent(EVENTS_.WAREHOUSE_DATA, true, data)
        end,
    })
end

-- ============================================================================
-- 仓库出售
-- ============================================================================

function M.HandleWarehouseSell(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey_(connection)
    local info = connectionInfo_[key]
    local userId = info and info.userId or nil

    if not userId then return end

    local indicesJson = eventData["IndicesJson"]:GetString()
    local indices = Shared.Decode(indicesJson)
    if not indices or #indices == 0 then return end

    -- 从云端加载仓库，执行出售
    serverCloud:Get(userId, "warehouse", {
        ok = function(scores)
            local existing = {}
            if scores and scores.warehouse then
                local decoded = Shared.Decode(scores.warehouse)
                if decoded then existing = decoded end
            end

            -- 计算出售物品的总价值
            local sellSet = {}
            for _, idx in ipairs(indices) do
                sellSet[idx] = true
            end

            local totalValue = 0
            local soldIndices = {}
            for i, item in ipairs(existing) do
                if sellSet[i] then
                    totalValue = totalValue + (item.price or 0)
                    soldIndices[#soldIndices + 1] = i
                end
            end

            if totalValue <= 0 then return end

            -- 从列表中移除已出售物品，保留剩余物品的原有位置
            local newItems = {}
            for i, item in ipairs(existing) do
                if not sellSet[i] then
                    newItems[#newItems + 1] = item
                end
            end

            -- 保存新仓库数据
            local warehouseJson = Shared.Encode(newItems)
            serverCloud:Set(userId, "warehouse", warehouseJson, {
                ok = function() print("[Server] Warehouse updated after sell: " .. #newItems .. " items remain") end,
                error = function(c, r) print("[Server] Warehouse save error after sell: " .. tostring(r)) end,
            })

            -- 增加金币，在 Add 成功后再 Get 最新余额
            serverCloud:Add(userId, "gold", totalValue, {
                ok = function()
                    print("[Server] Sell gold +" .. totalValue)
                    -- Add 完成后再获取最新金币总额
                    serverCloud:Get(userId, "gold", {
                        ok = function(_, goldIscores)
                            local gold = goldIscores.gold or 0

                            local data = VariantMap()
                            data["Gold"] = Variant(math.floor(gold))
                            data["SoldCount"] = Variant(#soldIndices)
                            data["AddedValue"] = Variant(totalValue)
                            data["SoldJson"] = Variant(Shared.Encode(soldIndices))
                            connection:SendRemoteEvent(EVENTS_.WAREHOUSE_SELL_RESULT, true, data)

                            -- 同时发送更新后的仓库数据
                            local whData = VariantMap()
                            whData["ItemsJson"] = Variant(Shared.Encode(newItems))
                            connection:SendRemoteEvent(EVENTS_.WAREHOUSE_DATA, true, whData)

                            print("[Server] Sold " .. #soldIndices .. " items, gold +" .. totalValue .. ", balance: " .. gold)
                            UpdateWealth_(userId)
                        end,
                        error = function()
                            -- 获取金币失败，仍然发送结果但不含准确余额
                            local data = VariantMap()
                            data["Gold"] = Variant(0)
                            data["SoldCount"] = Variant(#soldIndices)
                            data["AddedValue"] = Variant(totalValue)
                            data["SoldJson"] = Variant(Shared.Encode(soldIndices))
                            connection:SendRemoteEvent(EVENTS_.WAREHOUSE_SELL_RESULT, true, data)
                        end,
                    })
                end,
                error = function(c, r)
                    print("[Server] Sell gold error: " .. tostring(r))
                    -- 金币增加失败也发送结果告知客户端
                    local data = VariantMap()
                    data["Gold"] = Variant(0)
                    data["SoldCount"] = Variant(#soldIndices)
                    data["AddedValue"] = Variant(totalValue)
                    data["SoldJson"] = Variant(Shared.Encode(soldIndices))
                    connection:SendRemoteEvent(EVENTS_.WAREHOUSE_SELL_RESULT, true, data)
                end,
            })
        end,
        error = function(code, reason)
            print("[Server] Warehouse sell load error: " .. tostring(reason))
        end,
    })
end

-- ============================================================================
-- 仓库整理（重排物品，按品质+价格排序后重新放置）
-- ============================================================================

function M.HandleWarehouseSort(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey_(connection)
    local info = connectionInfo_[key]
    local userId = info and info.userId or nil

    if not userId then return end

    serverCloud:Get(userId, "warehouse", {
        ok = function(scores)
            local existing = {}
            if scores and scores.warehouse then
                local decoded = Shared.Decode(scores.warehouse)
                if decoded then existing = decoded end
            end

            if #existing == 0 then return end

            -- 按品质（高→低）+ 尺寸（大→小）+ 价格（高→低）+ 名称 稳定排序
            table.sort(existing, function(a, b)
                local ra = QUALITY_RANK[a.quality or "white"] or 0
                local rb = QUALITY_RANK[b.quality or "white"] or 0
                if ra ~= rb then return ra > rb end
                local sa = (a.gridW or 1) * (a.gridH or 1)
                local sb = (b.gridW or 1) * (b.gridH or 1)
                if sa ~= sb then return sa > sb end
                local pa, pb = (a.price or 0), (b.price or 0)
                if pa ~= pb then return pa > pb end
                return (a.name or "") < (b.name or "")
            end)

            -- 重新放置到网格
            local grid = {}
            for r = 1, WH_ROWS do
                grid[r] = {}
                for c = 1, WH_COLS do grid[r][c] = 0 end
            end

            for idx, item in ipairs(existing) do
                local w = item.gridW or 1
                local h = item.gridH or 1
                local row, col = whFindBest(grid, w, h)
                if row then
                    whPlaceItem(grid, row, col, w, h, idx)
                    item.gridX = col
                    item.gridY = row
                end
            end

            -- 保存排序后的仓库
            local warehouseJson = Shared.Encode(existing)
            serverCloud:Set(userId, "warehouse", warehouseJson, {
                ok = function() print("[Server] Warehouse sorted: " .. #existing .. " items") end,
                error = function(c, r) print("[Server] Warehouse sort save error: " .. tostring(r)) end,
            })

            -- 返回排序后的数据给客户端
            local data = VariantMap()
            data["ItemsJson"] = Variant(Shared.Encode(existing))
            connection:SendRemoteEvent(EVENTS_.WAREHOUSE_DATA, true, data)

            print("[Server] Warehouse sorted and sent (" .. #existing .. " items)")
        end,
        error = function(code, reason)
            print("[Server] Warehouse sort load error: " .. tostring(reason))
        end,
    })
end

-- ============================================================================
-- 仓库升级
-- ============================================================================

function M.HandleWarehouseUpgrade(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey_(connection)
    local info = connectionInfo_[key]
    local userId = info and info.userId or nil

    if not userId then return end

    -- 先读仓库等级
    serverCloud:Get(userId, "warehouseLevel", {
        ok = function(lvScores)
            local currentLevel = 1
            if lvScores and lvScores.warehouseLevel then
                currentLevel = tonumber(lvScores.warehouseLevel) or 1
            end

            -- 检查是否已满级
            if currentLevel >= Config.WAREHOUSE_UPGRADE.MAX_LEVEL then
                local data = VariantMap()
                data["Success"] = Variant(false)
                data["Reason"] = Variant("already_max")
                data["Level"] = Variant(currentLevel)
                data["Gold"] = Variant(0)
                connection:SendRemoteEvent(EVENTS_.WAREHOUSE_UPGRADE_RESULT, true, data)
                return
            end

            -- 再读金币
            serverCloud:Get(userId, "gold", {
                ok = function(scores, iscores)
                    local gold = iscores.gold or 0

                    local cost = Config.GetWarehouseUpgradeCost(currentLevel)
                    if not cost or gold < cost then
                        local data = VariantMap()
                        data["Success"] = Variant(false)
                        data["Reason"] = Variant("not_enough_gold")
                        data["Level"] = Variant(currentLevel)
                        data["Gold"] = Variant(math.floor(gold))
                        data["Cost"] = Variant(cost or 0)
                        connection:SendRemoteEvent(EVENTS_.WAREHOUSE_UPGRADE_RESULT, true, data)
                        return
                    end

                    -- 扣金币
                    local newLevel = currentLevel + 1
                    serverCloud:Add(userId, "gold", -cost, {
                        ok = function()
                            -- 保存新等级
                            serverCloud:Set(userId, "warehouseLevel", tostring(newLevel), {
                                ok = function()
                                    -- 获取更新后的金币
                                    serverCloud:Get(userId, "gold", {
                                        ok = function(updScores, updIscores)
                                            local newGold = updIscores.gold or 0

                                            local newRows = Config.GetWarehouseRows(newLevel)
                                            local data = VariantMap()
                                            data["Success"] = Variant(true)
                                            data["Level"] = Variant(newLevel)
                                            data["Rows"] = Variant(newRows)
                                            data["Gold"] = Variant(math.floor(newGold))
                                            data["Cost"] = Variant(cost)
                                            connection:SendRemoteEvent(EVENTS_.WAREHOUSE_UPGRADE_RESULT, true, data)

                                            print("[Server] Warehouse upgraded: Lv" .. currentLevel .. " → Lv" .. newLevel .. ", cost " .. cost)
                                            UpdateWealth_(userId)
                                        end,
                                        error = function()
                                            local data = VariantMap()
                                            data["Success"] = Variant(true)
                                            data["Level"] = Variant(newLevel)
                                            data["Rows"] = Variant(Config.GetWarehouseRows(newLevel))
                                            data["Gold"] = Variant(0)
                                            data["Cost"] = Variant(cost)
                                            connection:SendRemoteEvent(EVENTS_.WAREHOUSE_UPGRADE_RESULT, true, data)
                                            UpdateWealth_(userId)
                                        end,
                                    })
                                end,
                                error = function(c, r)
                                    print("[Server] Warehouse level save error: " .. tostring(r))
                                end,
                            })
                        end,
                        error = function(c, r)
                            print("[Server] Warehouse upgrade gold deduct error: " .. tostring(r))
                        end,
                    })
                end,
                error = function(c, r)
                    print("[Server] Warehouse upgrade gold read error: " .. tostring(r))
                end,
            })
        end,
        error = function(code, reason)
            print("[Server] Warehouse upgrade load error: " .. tostring(reason))
        end,
    })
end

return M
