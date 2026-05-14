-- ============================================================================
-- ServerGameFlow.lua - 游戏流程：开局/回合/AI出价/揭示/最终竞拍 + 事件处理
-- 从 Server.lua 提取，依赖注入模式
-- ============================================================================

local Shared = require("network.Shared")
local Config = require("game.Config")
local AuctionRules = require("game.AuctionRules")
local WarehouseGenerator = require("game.WarehouseGenerator")
local InfoSystem = require("game.InfoSystem")
local Room = require("network.Room")
local AIStrategies = require("AI.Strategies")
local AIInfoEstimation = require("AI.InfoEstimation")

local M = {}

-- 注入的依赖
local EVENTS_
local EnterSettlement_    -- function(room, winnerSeat)
local GetRoomAndSeat_     -- function(connection): room, seatId

--- 初始化模块，注入依赖
---@param deps table { EVENTS, EnterSettlement, GetRoomAndSeat }
function M.Init(deps)
    EVENTS_ = deps.EVENTS
    EnterSettlement_ = deps.EnterSettlement
    GetRoomAndSeat_ = deps.GetRoomAndSeat
end

-- ============================================================================
-- 前向声明
-- ============================================================================

local StartRound
local AIPlaceBids
local CheckAllActed
local RevealRound
local EnterFinalAuction
local ScheduleFinalEnd
local BroadcastFinalBidUpdate
local RemoveFinalPlayer
local ScheduleAIFinalBids
local ScheduleSingleAIFinalBid

-- ============================================================================
-- 开始游戏
-- ============================================================================

function M.StartGame(room, region, difficulty)
    region = region or room.region
    difficulty = difficulty or room.difficulty
    print("[Server] === GAME START === room #" .. room.id .. " region=" .. region .. " difficulty=" .. difficulty)

    -- 从 Config.REGIONS 中查找 difficulty level 对应的 diffIdx
    local diffIdx = 1
    for _, r in ipairs(Config.REGIONS) do
        if r.id == region then
            for di, d in ipairs(r.difficulties or {}) do
                if d.level == difficulty then diffIdx = di; break end
            end
            break
        end
    end

    local warehouse = WarehouseGenerator.Generate(region, nil, diffIdx)

    room.auction.warehouse = warehouse
    room.auction.items = warehouse.items
    room.auction.totalValue = warehouse.totalValue

    print("[Server] Generated warehouse: " .. warehouse.warehouseName)
    print("[Server] Items: " .. warehouse.itemCount .. ", Value: " .. warehouse.totalValue)

    -- 构建玩家列表：每位真人用自己选的角色，AI 从剩余角色中分配
    local allChars = Config.CHARACTERS
    room.auction.players = {}

    -- AI 昵称池
    local aiNicknamePool = {}
    for i, n in ipairs(Config.AI_NAMES) do aiNicknamePool[i] = n end
    for i = #aiNicknamePool, 2, -1 do
        local j = math.random(1, i)
        aiNicknamePool[i], aiNicknamePool[j] = aiNicknamePool[j], aiNicknamePool[i]
    end
    local aiNickIdx = 0

    local usedCharIdxSet = {}

    -- 真人玩家座位分配各自选择的角色
    for seatId, seat in pairs(room.seats) do
        if seat.isHuman then
            local charChoice = seat.character or ""
            local charIdx = 1
            for i, ch in ipairs(allChars) do
                if ch.name == charChoice or ch.id == tonumber(charChoice) then
                    charIdx = i
                    break
                end
            end
            if usedCharIdxSet[charIdx] then
                for i, _ in ipairs(allChars) do
                    if not usedCharIdxSet[i] then
                        charIdx = i
                        break
                    end
                end
            end
            usedCharIdxSet[charIdx] = true
            local ch = allChars[charIdx]
            local cloudNick = seat.nickname or ""
            room.auction.players[seatId] = {
                name = ch.name,
                nickname = cloudNick ~= "" and cloudNick or ch.name,
                character = ch,
                isHuman = true,
            }
        end
    end

    -- AI 座位分配角色
    local aiCharPool = {}
    for i, ch in ipairs(allChars) do
        if not usedCharIdxSet[i] then
            aiCharPool[#aiCharPool + 1] = ch
        end
    end
    for i = #aiCharPool, 2, -1 do
        local j = math.random(1, i)
        aiCharPool[i], aiCharPool[j] = aiCharPool[j], aiCharPool[i]
    end
    local aiIdx = 0
    for seatId = 1, Config.MAX_PLAYERS do
        if not room.auction.players[seatId] then
            aiIdx = aiIdx + 1
            local ch = aiCharPool[((aiIdx - 1) % #aiCharPool) + 1]
            aiNickIdx = aiNickIdx + 1
            room.auction.players[seatId] = {
                name = ch.name,
                nickname = aiNicknamePool[aiNickIdx] or ch.name,
                character = ch,
                isHuman = false,
            }
        end
    end

    -- 初始化信息揭示系统
    room.infoCtx = InfoSystem.Init(warehouse.items, room.auction.players, warehouse.warehouseTypeId)
    print("[Server] InfoSystem initialized for room #" .. room.id)

    -- 查找 expectedValue
    local ev = 0
    for _, r in ipairs(Config.REGIONS) do
        if r.id == region then
            for _, d in ipairs(r.difficulties or {}) do
                if d.level == difficulty then
                    ev = d.expectedValue or 0
                    break
                end
            end
            break
        end
    end
    room.auction.expectedValue = ev

    -- AI 状态初始化
    room.auction.roundBids = {}
    room.ai = {
        infoStates = {},
        cachedEstimates = {},
        cachedExpected = {},
        pumpActive = {},
        lastIntents = {},
        tiebreakTimers = {},
    }

    -- 序列化物品数据
    local itemsData = {}
    for _, item in ipairs(warehouse.items) do
        table.insert(itemsData, {
            id = item.idx,
            name = item.name,
            category = item.category,
            quality = item.rarity,
            gridW = item.w,
            gridH = item.h,
            price = item.realValue,
            gridX = item.gridCol,
            gridY = item.gridRow,
            icon = item.icon,
            desc = item.desc,
            image = item.image,
        })
    end

    local gameData = VariantMap()
    gameData["ItemsJson"] = Variant(Shared.Encode(itemsData))
    gameData["TotalValue"] = Variant(room.auction.totalValue)
    gameData["WarehouseName"] = Variant(warehouse.warehouseName)
    gameData["WarehouseType"] = Variant(warehouse.warehouseTypeId)
    gameData["UsedRows"] = Variant(warehouse.usedRows)

    local playersInfo = {}
    for seatId, p in ipairs(room.auction.players) do
        playersInfo[seatId] = {
            name = p.name,
            nickname = p.nickname or p.name,
            charName = p.character.name,
            charAbility = p.character.ability,
            charDesc = p.character.desc,
            charAvatar = p.character.avatar,
            isHuman = p.isHuman or false,
        }
    end
    gameData["PlayersJson"] = Variant(Shared.Encode(playersInfo))

    Room.Broadcast(room, EVENTS_.GAME_START, gameData)

    StartRound(room, 1)
end

-- ============================================================================
-- 回合流程
-- ============================================================================

StartRound = function(room, roundNum)
    room.auction.state = Room.STATE.BIDDING
    room.auction.round = roundNum
    room.auction.timer = Config.ROUND_DURATIONS[roundNum]
    room.auction.bids = {}
    room.auction.acted = {}

    for i = 1, Config.MAX_PLAYERS do
        room.auction.bids[i] = nil
        local seat = room.seats[i]
        if seat and seat.left then
            room.auction.acted[i] = true
        else
            room.auction.acted[i] = false
        end
    end

    print("[Server] === ROUND " .. roundNum .. " START === room #" .. room.id)

    local data = VariantMap()
    data["Round"] = Variant(roundNum)
    data["Duration"] = Variant(room.auction.timer)
    data["Multiplier"] = Variant(Config.ROUND_MULTIPLIERS[roundNum])
    Room.Broadcast(room, EVENTS_.ROUND_START, data)

    -- 发送当轮揭示信息
    local roundInfos = InfoSystem.GetRoundInfos(room.infoCtx, roundNum)
    if roundInfos then
        for seatId, seat in pairs(room.seats) do
            if seat.isHuman and seat.connection then
                local infoPayload = {
                    round = roundNum,
                    publics = {},
                    skill = nil,
                }

                if roundInfos.publics then
                    for _, info in ipairs(roundInfos.publics) do
                        table.insert(infoPayload.publics, {
                            text = info.text,
                            type = info.type,
                            reveals = info.reveals,
                        })
                    end
                end

                if roundInfos.skills and roundInfos.skills[seatId] then
                    local skillInfo = roundInfos.skills[seatId]
                    local skillData = {
                        text = skillInfo.text,
                        reveals = skillInfo.reveals,
                    }
                    if skillInfo.extraInfos then
                        skillData.extras = {}
                        for _, extra in ipairs(skillInfo.extraInfos) do
                            table.insert(skillData.extras, {
                                text = extra.text,
                                reveals = extra.reveals,
                            })
                        end
                    end
                    infoPayload.skill = skillData
                end

                local infoData = VariantMap()
                infoData["InfoJson"] = Variant(Shared.Encode(infoPayload))
                seat.connection:SendRemoteEvent(EVENTS_.ROUND_INFO, true, infoData)
            end
        end
    end

    -- AI 出价
    Room.DelaySeconds(room, 1.0 + math.random() * 2.0, function()
        AIPlaceBids(room, roundNum)
    end)
end

AIPlaceBids = function(room, roundNum)
    if room.auction.state ~= Room.STATE.BIDDING or room.auction.round ~= roundNum then
        return
    end

    local ai = room.ai
    local expectedValue = room.auction.expectedValue or 100000
    local items = room.auction.items
    local whTypeId = room.auction.warehouse and room.auction.warehouse.warehouseTypeId or nil
    local INTENT = AIStrategies.INTENT

    local aiSeats = {}
    for seatId = 1, Config.MAX_PLAYERS do
        if not Room.IsHuman(room, seatId) and not room.auction.acted[seatId] then
            aiSeats[#aiSeats + 1] = seatId

            local estimate, expectedTotal, poolAvg, itemCount =
                AIInfoEstimation.ComputeEstimate(
                    seatId, roundNum, room.infoCtx, InfoSystem,
                    ai.infoStates, expectedValue, items, whTypeId
                )
            ai.cachedEstimates[seatId] = estimate
            ai.cachedExpected[seatId] = { expectedTotal = expectedTotal, poolAvg = poolAvg, itemCount = itemCount }

            if ai.infoStates[seatId] then
                ai.infoStates[seatId]._itemCount = itemCount
            end

            local playerData = room.auction.players[seatId]
            print("[Server] AI " .. playerData.name .. " (seat " .. seatId .. ", round " .. roundNum ..
                ") estimate=" .. math.floor(estimate) ..
                " expectedValue=" .. expectedValue ..
                " expectedTotal=" .. math.floor(expectedTotal))
        end
    end

    for _, seatId in ipairs(aiSeats) do
        local delay = 1.0 + math.random() * 8.0
        Room.DelaySeconds(room, delay, function()
            if room.auction.state ~= Room.STATE.BIDDING or room.auction.round ~= roundNum then return end
            if room.auction.acted[seatId] then return end

            local playerData = room.auction.players[seatId]
            local p = playerData.character.personality
            local estimate = ai.cachedEstimates[seatId] or expectedValue

            local aiPlayer = {
                personality = p,
                character = playerData.character,
                money = room.auction.balances[seatId],
                name = playerData.name,
            }

            local intent
            intent, ai.pumpActive = AIStrategies.DecideIntent(
                seatId, aiPlayer, roundNum, estimate, ai.pumpActive,
                expectedValue, room.auction.roundBids
            )
            ai.lastIntents[seatId] = intent

            local aiInfoState = ai.infoStates[seatId]
            local bidAmount = AIStrategies.CalculateBid(
                intent, seatId, aiPlayer, roundNum, estimate,
                aiInfoState, expectedValue, room.auction.roundBids
            )

            if intent == INTENT.COMPETE or intent == INTENT.BLUFF or intent == INTENT.PUMP then
                bidAmount = bidAmount * (0.95 + math.random() * 0.10)
            end

            if intent == INTENT.COMPETE and expectedValue > 0 then
                local absoluteFloor = expectedValue * 0.40
                if bidAmount < absoluteFloor then
                    bidAmount = absoluteFloor
                end
            end

            bidAmount = math.min(bidAmount, room.auction.balances[seatId])
            bidAmount = math.max(bidAmount, 0)

            if intent ~= INTENT.RESIGN then
                bidAmount = AIStrategies.StylizeNumber(bidAmount, p.numberStyle)
            end

            bidAmount = math.min(bidAmount, room.auction.balances[seatId])
            bidAmount = math.max(bidAmount, 0)

            local mul = Config.GAME.Multipliers[roundNum] or 1.0
            if roundNum >= Config.GAME.MaxRounds then mul = 1.01 end
            print("[Server] AI " .. playerData.name .. " (round " .. roundNum ..
                ") intent=" .. intent ..
                " estimate=" .. math.floor(estimate) ..
                " bid=" .. bidAmount ..
                " multiplier=x" .. mul)

            room.auction.bids[seatId] = bidAmount
            room.auction.acted[seatId] = true

            local actionData = VariantMap()
            actionData["SeatId"] = Variant(seatId)
            actionData["Action"] = Variant("bid")
            Room.Broadcast(room, EVENTS_.PLAYER_ACTION, actionData)

            CheckAllActed(room)
        end)
    end
end

CheckAllActed = function(room)
    for i = 1, Config.MAX_PLAYERS do
        if not room.auction.acted[i] then
            return
        end
    end
    print("[Server] All players acted in room #" .. room.id .. ", revealing")
    RevealRound(room)
end

RevealRound = function(room)
    if room.auction.state ~= Room.STATE.BIDDING then return end

    room.auction.state = Room.STATE.REVEALING

    local roundNum = room.auction.round

    if room.auction.roundBids then
        local snapshot = {}
        for i = 1, Config.MAX_PLAYERS do
            if room.auction.bids[i] then
                snapshot[i] = room.auction.bids[i]
            end
        end
        room.auction.roundBids[roundNum] = snapshot
    end

    local result = AuctionRules.JudgeRound(room.auction.bids, roundNum)

    local bidsData = {}
    for i = 1, Config.MAX_PLAYERS do
        bidsData[i] = room.auction.bids[i] or 0
    end

    local revealData = VariantMap()
    revealData["BidsJson"] = Variant(Shared.Encode(bidsData))
    revealData["Round"] = Variant(roundNum)
    revealData["Multiplier"] = Variant(Config.ROUND_MULTIPLIERS[roundNum])

    if result.winner then
        revealData["Winner"] = Variant(result.winner)
        revealData["HasWinner"] = Variant(true)
    elseif result.tiedPlayers then
        revealData["HasWinner"] = Variant(false)
        revealData["TiedJson"] = Variant(Shared.Encode(result.tiedPlayers))
    else
        revealData["HasWinner"] = Variant(false)
    end

    Room.Broadcast(room, EVENTS_.ROUND_REVEAL, revealData)

    Room.DelaySeconds(room, Config.REVEAL_DURATION, function()
        if result.winner then
            EnterSettlement_(room, result.winner)
        elseif result.tiedPlayers then
            EnterFinalAuction(room, result.tiedPlayers)
        elseif roundNum < Config.MAX_ROUNDS then
            StartRound(room, roundNum + 1)
        else
            print("[Server] ERROR: Round 5 ended without result in room #" .. room.id)
            room.auction.state = Room.STATE.GAME_OVER
        end
    end)
end

-- ============================================================================
-- 最终竞拍
-- ============================================================================

EnterFinalAuction = function(room, tiedPlayers)
    room.auction.state = Room.STATE.FINAL_AUCTION
    room.auction.finalPlayers = {}
    for _, seatId in ipairs(tiedPlayers) do
        local seat = room.seats[seatId]
        if not (seat and seat.left) then
            table.insert(room.auction.finalPlayers, seatId)
        end
    end

    if #room.auction.finalPlayers == 0 then
        EnterSettlement_(room, tiedPlayers[1])
        return
    elseif #room.auction.finalPlayers == 1 then
        local maxBid = 0
        for _, seatId in ipairs(tiedPlayers) do
            if room.auction.bids[seatId] and room.auction.bids[seatId] > maxBid then
                maxBid = room.auction.bids[seatId]
            end
        end
        room.auction.finalPrice = maxBid
        EnterSettlement_(room, room.auction.finalPlayers[1])
        return
    end

    local maxBid = 0
    for _, seatId in ipairs(tiedPlayers) do
        if room.auction.bids[seatId] and room.auction.bids[seatId] > maxBid then
            maxBid = room.auction.bids[seatId]
        end
    end
    room.auction.finalPrice = maxBid
    room.auction.finalHighestSeat = nil
    room.auction.finalTimerVersion = 1

    print("[Server] === FINAL AUCTION (realtime) === room #" .. room.id
        .. " base price: " .. room.auction.finalPrice
        .. " players: " .. #room.auction.finalPlayers)

    local countdown = Config.GAME.TiebreakSeconds
    local data = VariantMap()
    data["PlayersJson"] = Variant(Shared.Encode(room.auction.finalPlayers))
    data["BasePrice"] = Variant(room.auction.finalPrice)
    data["Countdown"] = Variant(countdown)
    Room.Broadcast(room, EVENTS_.FINAL_START, data)

    ScheduleFinalEnd(room)
    ScheduleAIFinalBids(room)
end

ScheduleFinalEnd = function(room)
    local version = room.auction.finalTimerVersion
    Room.DelaySeconds(room, Config.GAME.TiebreakSeconds, function()
        if room.auction.finalTimerVersion ~= version then return end
        if room.auction.state ~= Room.STATE.FINAL_AUCTION then return end
        local winner = room.auction.finalHighestSeat or room.auction.finalPlayers[1]
        print("[Server] Final auction timer expired, winner: seat " .. winner
            .. " price: " .. room.auction.finalPrice .. " (room #" .. room.id .. ")")
        EnterSettlement_(room, winner)
    end)
end

BroadcastFinalBidUpdate = function(room)
    local updateData = VariantMap()
    updateData["Price"] = Variant(room.auction.finalPrice)
    updateData["HighestSeat"] = Variant(room.auction.finalHighestSeat or 0)
    updateData["PlayersJson"] = Variant(Shared.Encode(room.auction.finalPlayers))
    updateData["Countdown"] = Variant(Config.GAME.TiebreakExtend)
    Room.Broadcast(room, EVENTS_.FINAL_BID_UPDATE, updateData)
end

RemoveFinalPlayer = function(room, seatId)
    local newList = {}
    for _, sid in ipairs(room.auction.finalPlayers) do
        if sid ~= seatId then
            table.insert(newList, sid)
        end
    end
    room.auction.finalPlayers = newList

    if #room.auction.finalPlayers <= 1 then
        local winner = room.auction.finalPlayers[1]
            or room.auction.finalHighestSeat
            or seatId
        room.auction.finalTimerVersion = room.auction.finalTimerVersion + 1
        Room.DelaySeconds(room, 1.0, function()
            if room.auction.state ~= Room.STATE.FINAL_AUCTION then return end
            EnterSettlement_(room, winner)
        end)
        return true
    end
    return false
end

ScheduleAIFinalBids = function(room)
    if room.auction.state ~= Room.STATE.FINAL_AUCTION then return end

    local ai = room.ai
    local expectedValue = room.auction.expectedValue or 100000

    for _, seatId in ipairs(room.auction.finalPlayers) do
        if not Room.IsHuman(room, seatId) then
            ScheduleSingleAIFinalBid(room, seatId, ai, expectedValue, 1)
        end
    end
end

ScheduleSingleAIFinalBid = function(room, seatId, ai, expectedValue, attempt)
    if attempt > 5 then return end

    local delay = 1.0 + math.random() * 4.0
    local version = room.auction.finalTimerVersion

    Room.DelaySeconds(room, delay, function()
        if room.auction.state ~= Room.STATE.FINAL_AUCTION then return end
        local stillIn = false
        for _, sid in ipairs(room.auction.finalPlayers) do
            if sid == seatId then stillIn = true; break end
        end
        if not stillIn then return end

        local playerData = room.auction.players[seatId]
        if not playerData then return end
        local p = playerData.character.personality
        local estimate = ai.cachedEstimates[seatId] or expectedValue
        local currentBid = room.auction.finalPrice

        local maxWilling = estimate * (p and p.tiebreakMaxRatio or 1.5)
        local ratio = maxWilling > 0 and (currentBid / maxWilling) or 1.0

        local giveUpProb = AIStrategies.CalcGiveUpProb(p, ratio)
        if math.random() < giveUpProb then
            print("[Server] AI tiebreak " .. playerData.name .. " gives up"
                .. " (ratio=" .. string.format("%.2f", ratio)
                .. ", giveUp=" .. string.format("%.0f%%", giveUpProb * 100) .. ")")
            if not RemoveFinalPlayer(room, seatId) then
                BroadcastFinalBidUpdate(room)
            end
            return
        end

        local pct = AIStrategies.SelectBidPercent(p, ratio)
        local inc = Config.CalcBidIncrement(currentBid, pct)
        local nextBid = currentBid + inc

        if nextBid > maxWilling or nextBid > room.auction.balances[seatId] then
            print("[Server] AI tiebreak " .. playerData.name .. " can't afford, gives up")
            if not RemoveFinalPlayer(room, seatId) then
                BroadcastFinalBidUpdate(room)
            end
            return
        end

        room.auction.finalPrice = nextBid
        room.auction.finalHighestSeat = seatId
        room.auction.finalTimerVersion = room.auction.finalTimerVersion + 1
        ScheduleFinalEnd(room)

        print("[Server] AI tiebreak " .. playerData.name .. " bids " .. nextBid
            .. " (+" .. math.floor(pct * 100) .. "%, ratio=" .. string.format("%.2f", ratio) .. ")")

        BroadcastFinalBidUpdate(room)

        if math.random() < (0.6 / attempt) then
            ScheduleSingleAIFinalBid(room, seatId, ai, expectedValue, attempt + 1)
        end
    end)
end

-- ============================================================================
-- 客户端事件处理
-- ============================================================================

function M.HandlePlaceBid(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = GetRoomAndSeat_(connection)
    if not room then return end
    if room.auction.state ~= Room.STATE.BIDDING then return end
    if room.auction.acted[seatId] then return end

    local amount = eventData["Amount"]:GetInt()

    if amount <= 0 then return end
    if amount > room.auction.balances[seatId] then return end

    room.auction.bids[seatId] = amount
    room.auction.acted[seatId] = true

    local actionData = VariantMap()
    actionData["SeatId"] = Variant(seatId)
    actionData["Action"] = Variant("bid")
    Room.Broadcast(room, EVENTS_.PLAYER_ACTION, actionData)

    print("[Server] Player seat " .. seatId .. " bid: " .. amount .. " (room #" .. room.id .. ")")
    CheckAllActed(room)
end

function M.HandlePassRound(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = GetRoomAndSeat_(connection)
    if not room then return end
    if room.auction.state ~= Room.STATE.BIDDING then return end
    if room.auction.acted[seatId] then return end

    room.auction.acted[seatId] = true

    local actionData = VariantMap()
    actionData["SeatId"] = Variant(seatId)
    actionData["Action"] = Variant("pass")
    Room.Broadcast(room, EVENTS_.PLAYER_ACTION, actionData)

    print("[Server] Player seat " .. seatId .. " passed (room #" .. room.id .. ")")
    CheckAllActed(room)
end

function M.HandleFinalBid(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = GetRoomAndSeat_(connection)
    if not room then return end
    if room.auction.state ~= Room.STATE.FINAL_AUCTION then return end

    local inAuction = false
    for _, sid in ipairs(room.auction.finalPlayers) do
        if sid == seatId then inAuction = true; break end
    end
    if not inAuction then return end

    local tier = eventData["Tier"]:GetInt()

    local validTier = false
    for _, t in ipairs(Config.FINAL_BID_TIERS) do
        if t == tier then validTier = true; break end
    end
    if not validTier then return end

    local newBid = math.floor(room.auction.finalPrice * (1 + tier / 100))
    newBid = math.max(newBid, room.auction.finalPrice + Config.GAME.MinBidIncrement)
    if newBid > room.auction.balances[seatId] then return end

    room.auction.finalPrice = newBid
    room.auction.finalHighestSeat = seatId

    room.auction.finalTimerVersion = room.auction.finalTimerVersion + 1
    ScheduleFinalEnd(room)

    print("[Server] Player seat " .. seatId .. " final bid: " .. newBid .. " (room #" .. room.id .. ")")
    BroadcastFinalBidUpdate(room)
end

function M.HandleFinalPass(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = GetRoomAndSeat_(connection)
    if not room then return end
    if room.auction.state ~= Room.STATE.FINAL_AUCTION then return end

    local inAuction = false
    for _, sid in ipairs(room.auction.finalPlayers) do
        if sid == seatId then inAuction = true; break end
    end
    if not inAuction then return end

    print("[Server] Player seat " .. seatId .. " passed final (room #" .. room.id .. ")")

    if not RemoveFinalPlayer(room, seatId) then
        BroadcastFinalBidUpdate(room)
    end
end

function M.HandleDebugEnterFinal(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = GetRoomAndSeat_(connection)
    if not room then return end

    local state = room.auction.state
    if state ~= Room.STATE.BIDDING and state ~= Room.STATE.REVEALING
       and state ~= Room.STATE.SHOWING_LOOT then
        print("[Server] DEBUG: Cannot enter final auction from state " .. tostring(state))
        return
    end

    local tiedPlayers = {}
    for i = 1, Config.MAX_PLAYERS do
        if room.auction.players[i] then
            table.insert(tiedPlayers, i)
        end
    end

    if not room.auction.bids then room.auction.bids = {} end
    for _, sid in ipairs(tiedPlayers) do
        if not room.auction.bids[sid] then
            room.auction.bids[sid] = math.floor(Config.INITIAL_BALANCE * 0.1)
        end
    end

    print("[Server] DEBUG: Forcing final auction with " .. #tiedPlayers .. " players (room #" .. room.id .. ")")
    EnterFinalAuction(room, tiedPlayers)
end

-- ============================================================================
-- 回合超时检测（由 Server.HandleUpdate 调用）
-- ============================================================================

--- 检查房间回合是否超时，若超时则揭示
---@param room table
---@param dt number
function M.UpdateRoomTimer(room, dt)
    if room.auction.state == Room.STATE.BIDDING then
        room.auction.timer = room.auction.timer - dt
        if room.auction.timer <= 0 then
            print("[Server] Round " .. room.auction.round .. " time up in room #" .. room.id)
            RevealRound(room)
        end
    end
end

--- 供 Server.lua 中 HandlePlayerLeave 使用
function M.CheckAllActed(room)
    CheckAllActed(room)
end

--- 供 Server.lua 中 HandlePlayerLeave / HandleClientDisconnected 使用
function M.BroadcastFinalBidUpdate(room)
    BroadcastFinalBidUpdate(room)
end

--- 供 Server.lua 中 HandlePlayerLeave / HandleClientDisconnected 使用
function M.RemoveFinalPlayer(room, seatId)
    return RemoveFinalPlayer(room, seatId)
end

return M
