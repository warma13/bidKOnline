-- ============================================================================
-- ServerSettlement.lua - 结算系统：结算 + 快捷回收 + 输家补偿
-- 从 Server.lua 提取，依赖注入模式
-- ============================================================================

local Shared = require("network.Shared")
local Room = require("network.Room")

local M = {}

-- 注入的依赖
local EVENTS_
local rooms_                        -- { [roomId] = room }
local UpdateWealth_                 -- function(userId)
local SaveUnrecycledToWarehouse_    -- function(room, seatId, connection)

--- 初始化模块，注入依赖
---@param deps table { EVENTS, rooms, UpdateWealth, SaveUnrecycledToWarehouse }
function M.Init(deps)
    EVENTS_ = deps.EVENTS
    rooms_ = deps.rooms
    UpdateWealth_ = deps.UpdateWealth
    SaveUnrecycledToWarehouse_ = deps.SaveUnrecycledToWarehouse
end

-- ============================================================================
-- 结算
-- ============================================================================

--- 进入结算阶段
---@param room table
---@param winnerSeat number
function M.EnterSettlement(room, winnerSeat)
    room.auction.state = Room.STATE.SETTLEMENT
    room.auction.settlementWinner = winnerSeat
    local cost = room.auction.finalPrice
    if cost == 0 then
        cost = room.auction.bids[winnerSeat] or 0
    end

    room.auction.balances[winnerSeat] = room.auction.balances[winnerSeat] - cost

    local profit = room.auction.totalValue - cost

    room.recycledSet = {}
    room.compensationClaimed = false

    if profit < 0 then
        room.compensationAmount = math.floor(-profit / 10)
    else
        room.compensationAmount = 0
    end

    print("[Server] === SETTLEMENT === room #" .. room.id)
    print("[Server] Winner: seat " .. winnerSeat .. " Cost: " .. cost .. " Profit: " .. profit)

    -- 云端扣款（对所有真人赢家）
    if Room.IsHuman(room, winnerSeat) then
        local userId = Room.GetUserId(room, winnerSeat)
        if userId then
            Room.AddGold(room, winnerSeat, -cost)
            serverCloud:Add(userId, "gold", -cost, {
                ok = function()
                    print("[Server] Cloud gold deducted: -" .. cost)
                    UpdateWealth_(userId)
                end,
                error = function(c, r) print("[Server] Cloud deduct error: " .. tostring(r)) end,
            })
        end
    end

    local itemsData = {}
    for _, item in ipairs(room.auction.items) do
        table.insert(itemsData, {
            name = item.name,
            quality = item.rarity,
            price = item.realValue,
            category = item.category,
            icon = item.icon,
        })
    end

    -- 给每位真人发送结算（包含该玩家自己的余额）
    for seatId, seat in pairs(room.seats) do
        if seat.isHuman and seat.connection then
            local data = VariantMap()
            data["WinnerSeat"] = Variant(winnerSeat)
            data["Cost"] = Variant(cost)
            data["TotalValue"] = Variant(room.auction.totalValue)
            data["Profit"] = Variant(profit)
            data["ItemsJson"] = Variant(Shared.Encode(itemsData))
            data["WinnerBalance"] = Variant(room.auction.balances[winnerSeat])
            data["CompensationAmount"] = Variant(room.compensationAmount)
            data["PlayerBalance"] = Variant(seat.gold)
            seat.connection:SendRemoteEvent(EVENTS_.SETTLEMENT, true, data)
        end
    end

    room.auction.state = Room.STATE.GAME_OVER
    print("[Server] Game over in room #" .. room.id)

    -- 如果赢家已离开，自动将所有物品存入仓库
    local winnerSeatObj = room.seats[winnerSeat]
    if winnerSeatObj and winnerSeatObj.left and winnerSeatObj.isHuman then
        print("[Server] Winner seat " .. winnerSeat .. " has left, auto-saving all items to warehouse")
        SaveUnrecycledToWarehouse_(room, winnerSeat, nil)
    end

    -- 如果所有真人都已离开，直接销毁房间
    if room.humanCount <= 0 then
        print("[Server] Room #" .. room.id .. " has no humans left after settlement, destroying")
        rooms_[room.id] = nil
    end
end

-- ============================================================================
-- 快捷回收
-- ============================================================================

function M.HandleQuickRecycle(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = M._getRoomAndSeat(connection)
    if not room then return end
    if room.auction.state ~= Room.STATE.GAME_OVER then return end

    local winnerSeat = room.auction.settlementWinner or -1
    if winnerSeat ~= seatId then
        print("[Server] Recycle rejected: seat " .. seatId .. " is not winner")
        return
    end

    local indicesJson = eventData["IndicesJson"]:GetString()
    local indices = Shared.Decode(indicesJson)
    if not indices or #indices == 0 then return end

    local totalValue = 0
    local recycledIndices = {}
    for _, idx in ipairs(indices) do
        if not room.recycledSet[idx] then
            for _, item in ipairs(room.auction.items) do
                if item.idx == idx then
                    totalValue = totalValue + (item.realValue or 0)
                    room.recycledSet[idx] = true
                    table.insert(recycledIndices, idx)
                    break
                end
            end
        end
    end

    if totalValue <= 0 then return end

    -- 更新玩家金币
    Room.AddGold(room, seatId, totalValue)
    room.auction.balances[seatId] = room.auction.balances[seatId] + totalValue

    local userId = Room.GetUserId(room, seatId)
    if userId then
        serverCloud:Add(userId, "gold", totalValue, {
            ok = function()
                print("[Server] Cloud gold +recycle: +" .. totalValue)
                UpdateWealth_(userId)
            end,
            error = function(c, r) print("[Server] Cloud recycle error: " .. tostring(r)) end,
        })
    end

    local data = VariantMap()
    data["Gold"] = Variant(Room.GetGold(room, seatId))
    data["RecycledJson"] = Variant(Shared.Encode(recycledIndices))
    data["AddedValue"] = Variant(totalValue)
    Room.SendToSeat(room, seatId, EVENTS_.RECYCLE_RESULT, data)

    print("[Server] Recycled " .. #recycledIndices .. " items in room #" .. room.id)
end

-- ============================================================================
-- 输家补偿
-- ============================================================================

function M.HandleClaimCompensation(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = M._getRoomAndSeat(connection)
    if not room then return end
    if room.auction.state ~= Room.STATE.GAME_OVER then return end

    local winnerSeat = room.auction.settlementWinner or -1
    if winnerSeat == seatId then
        print("[Server] Compensation rejected: player is winner")
        return
    end

    if room.compensationClaimed then
        print("[Server] Compensation already claimed")
        return
    end

    if room.compensationAmount <= 0 then return end

    room.compensationClaimed = true

    Room.AddGold(room, seatId, room.compensationAmount)
    room.auction.balances[seatId] = room.auction.balances[seatId] + room.compensationAmount

    local userId = Room.GetUserId(room, seatId)
    if userId then
        serverCloud:Add(userId, "gold", room.compensationAmount, {
            ok = function()
                print("[Server] Cloud gold +compensation: +" .. room.compensationAmount)
                UpdateWealth_(userId)
            end,
            error = function(c, r) print("[Server] Cloud compensation error: " .. tostring(r)) end,
        })
    end

    local data = VariantMap()
    data["Gold"] = Variant(Room.GetGold(room, seatId))
    data["CompensationAmount"] = Variant(room.compensationAmount)
    Room.SendToSeat(room, seatId, EVENTS_.GOLD_UPDATE, data)

    print("[Server] Compensation claimed in room #" .. room.id)
end

-- ============================================================================
-- 内部辅助：通过 connection 查找房间和座位（注入）
-- ============================================================================

--- 设置 GetRoomAndSeat 回调（由 Server.lua 注入）
---@param fn function(connection): room, seatId
function M.SetGetRoomAndSeat(fn)
    M._getRoomAndSeat = fn
end

return M
