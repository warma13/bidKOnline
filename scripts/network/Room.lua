-- ============================================================================
-- Room.lua - 房间数据结构与工具函数
-- 每个房间是一场独立的竞拍对局，包含自己的玩家、拍卖状态、延迟回调
-- ============================================================================

local Config = require("game.Config")

local Room = {}

-- ============================================================================
-- 状态常量
-- ============================================================================

Room.STATE = {
    WAITING       = "WAITING",
    SHOWING_LOOT  = "SHOWING_LOOT",
    BIDDING       = "BIDDING",
    REVEALING     = "REVEALING",
    FINAL_AUCTION = "FINAL_AUCTION",
    SETTLEMENT    = "SETTLEMENT",
    GAME_OVER     = "GAME_OVER",
}

-- ============================================================================
-- 房间工厂：创建一个新房间实例
-- ============================================================================

local roomIdCounter_ = 0

---@return table room 新房间实例
function Room.Create(region, difficulty)
    roomIdCounter_ = roomIdCounter_ + 1
    local roomId = roomIdCounter_

    local room = {
        id = roomId,
        region = region or "forest",
        difficulty = difficulty or "normal",

        -- 座位管理: seats[seatId] = { connection, userId, gold, isHuman, character }
        seats = {},
        humanCount = 0,

        -- 拍卖状态
        auction = {
            state = Room.STATE.WAITING,
            round = 0,
            timer = 0,
            items = {},
            warehouse = nil,
            totalValue = 0,
            balances = {},
            bids = {},
            acted = {},
            finalPlayers = {},
            finalPrice = 0,
            finalActed = {},
            finalBids = {},
            players = {},           -- 玩家角色信息列表
            character = nil,        -- 废弃字段，兼容
            settlementWinner = nil,
        },

        -- InfoSystem 上下文（per-room）
        infoCtx = nil,

        -- 结算回收/补偿
        recycledSet = {},
        compensationAmount = 0,
        compensationClaimed = false,

        -- 延迟回调
        delayedCallbacks = {},
    }

    -- 初始化余额
    for i = 1, Config.MAX_PLAYERS do
        room.auction.balances[i] = Config.INITIAL_BALANCE
    end

    print("[Room] Created room #" .. roomId .. " region=" .. region .. " difficulty=" .. difficulty)
    return room
end

-- ============================================================================
-- 座位管理
-- ============================================================================

--- 将真人玩家加入房间
---@param room table
---@param seatId number
---@param connection userdata
---@param userId number|nil
---@param gold number
function Room.AddHuman(room, seatId, connection, userId, gold, character, nickname)
    room.seats[seatId] = {
        connection = connection,
        userId = userId,
        gold = gold,
        isHuman = true,
        character = character or "",
        nickname = nickname or "",
    }
    room.humanCount = room.humanCount + 1
    room.auction.balances[seatId] = gold
    print("[Room#" .. room.id .. "] Human joined seat " .. seatId .. " userId=" .. tostring(userId) .. " char=" .. tostring(character))
end

--- 将 AI 加入房间
---@param room table
---@param seatId number
---@param gold number
function Room.AddAI(room, seatId, gold)
    room.seats[seatId] = {
        connection = nil,
        userId = nil,
        gold = gold,
        isHuman = false,
    }
    room.auction.balances[seatId] = gold
end

--- 检查座位是否为真人
function Room.IsHuman(room, seatId)
    local seat = room.seats[seatId]
    return seat and seat.isHuman or false
end

--- 获取座位的 connection（AI 返回 nil）
function Room.GetConnection(room, seatId)
    local seat = room.seats[seatId]
    return seat and seat.connection or nil
end

--- 获取座位的 userId
function Room.GetUserId(room, seatId)
    local seat = room.seats[seatId]
    return seat and seat.userId or nil
end

--- 获取座位的金币
function Room.GetGold(room, seatId)
    local seat = room.seats[seatId]
    return seat and seat.gold or 0
end

--- 设置座位的金币
function Room.SetGold(room, seatId, gold)
    local seat = room.seats[seatId]
    if seat then
        seat.gold = gold
    end
end

--- 增减座位金币
function Room.AddGold(room, seatId, amount)
    local seat = room.seats[seatId]
    if seat then
        seat.gold = seat.gold + amount
    end
end

--- 检查房间是否已满
function Room.IsFull(room)
    local count = 0
    for _ in pairs(room.seats) do count = count + 1 end
    return count >= Config.MAX_PLAYERS
end

--- 获取已占用的座位数
function Room.GetSeatCount(room)
    local count = 0
    for _ in pairs(room.seats) do count = count + 1 end
    return count
end

-- ============================================================================
-- 广播工具
-- ============================================================================

--- 向房间内所有真人玩家发送事件
function Room.Broadcast(room, eventName, data)
    for seatId, seat in pairs(room.seats) do
        if seat.isHuman and seat.connection then
            seat.connection:SendRemoteEvent(eventName, true, data)
        end
    end
end

--- 向房间内指定座位发送事件（只发真人）
function Room.SendToSeat(room, seatId, eventName, data)
    local seat = room.seats[seatId]
    if seat and seat.isHuman and seat.connection then
        seat.connection:SendRemoteEvent(eventName, true, data)
    end
end

-- ============================================================================
-- 延迟回调管理
-- ============================================================================

--- 添加延迟回调
function Room.DelaySeconds(room, seconds, callback)
    table.insert(room.delayedCallbacks, { remaining = seconds, callback = callback })
end

--- 处理延迟回调（每帧调用）
function Room.ProcessDelayedCallbacks(room, dt)
    local i = 1
    while i <= #room.delayedCallbacks do
        local item = room.delayedCallbacks[i]
        item.remaining = item.remaining - dt
        if item.remaining <= 0 then
            item.callback()
            table.remove(room.delayedCallbacks, i)
        else
            i = i + 1
        end
    end
end

-- ============================================================================
-- 房间重置
-- ============================================================================

--- 重置房间的游戏状态（保留座位信息）
function Room.ResetGameState(room)
    room.auction.state = Room.STATE.WAITING
    room.auction.round = 0
    room.auction.timer = 0
    room.auction.items = {}
    room.auction.warehouse = nil
    room.auction.totalValue = 0
    room.auction.bids = {}
    room.auction.acted = {}
    room.auction.finalPlayers = {}
    room.auction.finalPrice = 0
    room.auction.finalActed = {}
    room.auction.finalBids = {}
    room.auction.players = {}
    room.auction.settlementWinner = nil
    room.infoCtx = nil
    room.recycledSet = {}
    room.compensationAmount = 0
    room.compensationClaimed = false
    room.delayedCallbacks = {}
end

return Room
