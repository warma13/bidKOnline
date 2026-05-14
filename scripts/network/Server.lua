-- ============================================================================
-- Server.lua - 竞拍游戏服务端（多房间 + 权威逻辑 + AI）
-- v2: 房间隔离架构，支持多房间并发
-- ============================================================================

local Server = {}
local Shared = require("network.Shared")
local Config = require("game.Config")
local Room = require("network.Room")
local MatchQueue = require("network.MatchQueue")
local Leaderboard = require("network.ServerLeaderboard")
local Warehouse = require("network.ServerWarehouse")
local Settlement = require("network.ServerSettlement")
local GameFlow = require("network.ServerGameFlow")

require "LuaScripts/Utilities/Sample"

-- ============================================================================
-- Mock graphics（服务端无头模式）
-- ============================================================================

if GetGraphics() == nil then
    local mockGraphics = {
        SetWindowIcon = function() end,
        SetWindowTitleAndIcon = function() end,
        GetWidth = function() return 1920 end,
        GetHeight = function() return 1080 end,
    }
    function GetGraphics() return mockGraphics end
    graphics = mockGraphics
    console = { background = {} }
    function GetConsole() return console end
    debugHud = {}
    function GetDebugHud() return debugHud end
end

-- ============================================================================
-- 服务端全局状态（房间管理）
-- ============================================================================

local scene_ = nil
local EVENTS = Config.EVENTS

-- 房间管理
local rooms_ = {}                   -- { [roomId] = room }
local connectionToRoom_ = {}        -- { [connKey] = { roomId=, seatId= } }

-- 连接信息缓存（在分配房间前暂存连接的 userId 和 gold）
local connectionInfo_ = {}          -- { [connKey] = { connection=, userId=, gold= } }

-- ASSIGN_SEAT 异步超时追踪
-- serverCloud:Get 的回调可能永远不触发（云服务超时/无响应），
-- pcall 只捕获同步异常，无法兜底异步回调丢失的情况。
-- 因此在 HandleUpdate 中检查超时，强制用默认值发送 ASSIGN_SEAT。
local ASSIGN_TIMEOUT = 8            -- 异步链超时秒数
local pendingAssign_ = {}           -- { [connKey] = { connection, userId, timer, sent } }

-- 模块前向引用（初始化在 Server.Start 中完成）
local UpdateWealth = function(userId) Leaderboard.UpdateWealth(userId) end

-- ============================================================================
-- 诊断工具：将服务端日志通过远程事件发回客户端（调试用）
-- ============================================================================

local function SendDiag(connection, msg)
    local ok2, err2 = pcall(function()
        local data = VariantMap()
        data["Msg"] = Variant(tostring(msg))
        connection:SendRemoteEvent(EVENTS.SERVER_DIAG, true, data)
    end)
    if not ok2 then
        print("[Server] SendDiag failed: " .. tostring(err2))
    end
    print("[ServerDiag] " .. tostring(msg))
end

-- ============================================================================
-- 连接键（用于映射表）
-- ============================================================================

local function ConnKey(connection)
    return tostring(connection)
end

-- ============================================================================
-- 辅助：通过 connection 查找房间和座位
-- ============================================================================

---@return table|nil room, number seatId
local function GetRoomAndSeat(connection)
    local key = ConnKey(connection)
    local mapping = connectionToRoom_[key]
    if not mapping then return nil, 0 end
    local room = rooms_[mapping.roomId]
    if not room then return nil, 0 end
    return room, mapping.seatId
end

-- ============================================================================
-- 入口
-- ============================================================================

function Server.Start()
    print("[Server] Start() BEGIN")

    local ok, err = pcall(function()
        SampleStart()
        print("[Server] SampleStart OK")
    end)
    if not ok then
        print("[Server] ERROR: SampleStart failed: " .. tostring(err))
    end

    Shared.RegisterEvents()
    print("[Server] RegisterEvents OK")

    scene_ = Scene()
    scene_:CreateComponent("Octree", LOCAL)
    print("[Server] Scene created OK")

    -- 初始化提取的子模块
    local sharedDeps = { EVENTS = EVENTS, ConnKey = ConnKey, connectionInfo = connectionInfo_ }
    local initOk, initErr = pcall(function()
        Leaderboard.Init(sharedDeps)
        Warehouse.Init({
            EVENTS = EVENTS, ConnKey = ConnKey, connectionInfo = connectionInfo_,
            UpdateWealth = function(uid) Leaderboard.UpdateWealth(uid) end,
        })
        Settlement.Init({
            EVENTS = EVENTS, rooms = rooms_,
            UpdateWealth = function(uid) Leaderboard.UpdateWealth(uid) end,
            SaveUnrecycledToWarehouse = function(room, seatId, conn) Warehouse.SaveUnrecycledToWarehouse(room, seatId, conn) end,
        })
        Settlement.SetGetRoomAndSeat(function(conn) return GetRoomAndSeat(conn) end)
        GameFlow.Init({
            EVENTS = EVENTS,
            EnterSettlement = function(room, winner) Settlement.EnterSettlement(room, winner) end,
            GetRoomAndSeat = function(conn) return GetRoomAndSeat(conn) end,
        })
    end)
    if not initOk then
        print("[Server] ERROR: Module Init failed: " .. tostring(initErr))
    else
        print("[Server] Module Init OK")
    end

    -- 监听网络事件
    SubscribeToEvent(EVENTS.CLIENT_READY, "HandleClientReady")
    SubscribeToEvent(EVENTS.CLIENT_MATCH_REQUEST, "HandleMatchRequest")
    SubscribeToEvent(EVENTS.CANCEL_MATCH, "HandleCancelMatch")
    SubscribeToEvent(EVENTS.RETURN_TO_MENU, "HandleReturnToMenu")
    SubscribeToEvent(EVENTS.PLACE_BID, "HandlePlaceBid")
    SubscribeToEvent(EVENTS.PASS_ROUND, "HandlePassRound")
    SubscribeToEvent(EVENTS.FINAL_BID, "HandleFinalBid")
    SubscribeToEvent(EVENTS.FINAL_PASS, "HandleFinalPass")
    SubscribeToEvent(EVENTS.DEBUG_ENTER_FINAL, "HandleDebugEnterFinal")
    SubscribeToEvent("ClientDisconnected", "HandleClientDisconnected")
    SubscribeToEvent("ClientIdentity", "HandleClientIdentity")
    SubscribeToEvent(EVENTS.QUICK_RECYCLE, "HandleQuickRecycle")
    SubscribeToEvent(EVENTS.CLAIM_COMPENSATION, "HandleClaimCompensation")
    SubscribeToEvent(EVENTS.LOAD_WAREHOUSE, "HandleLoadWarehouse")
    SubscribeToEvent(EVENTS.WAREHOUSE_SELL, "HandleWarehouseSell")
    SubscribeToEvent(EVENTS.WAREHOUSE_SORT, "HandleWarehouseSort")
    SubscribeToEvent(EVENTS.WAREHOUSE_UPGRADE, "HandleWarehouseUpgrade")
    SubscribeToEvent(EVENTS.REDEEM_CODE, "HandleRedeemCode")
    -- SET_NICKNAME 已移除（改用 TapTap 平台昵称）
    SubscribeToEvent(EVENTS.GET_LEADERBOARD, "HandleGetLeaderboard")
    SubscribeToEvent(EVENTS.PIGGY_BANK_COLLECT, "HandlePiggyBankCollect")
    SubscribeToEvent("Update", "HandleUpdate")
    print("[Server] SubscribeToEvent OK")

    print("[Server] Auction server started (multi-room), waiting for players...")
end

function Server.Stop()
end

-- ============================================================================
-- 辅助：玩家离开对局（标记为已离开，自动弃权）
-- ============================================================================

--- 处理对局中玩家离开：标记为已离开，当前回合自动弃权，后续回合也自动弃权
---@param room table
---@param seatId number
local function HandlePlayerLeave(room, seatId)
    local seat = room.seats[seatId]
    if not seat then return end

    -- 标记为已离开（保留座位，但断开连接并标记）
    seat.connection = nil
    seat.left = true
    room.humanCount = room.humanCount - 1

    print("[Server] Seat " .. seatId .. " left the game (room #" .. room.id
        .. ", " .. room.humanCount .. " humans left)")

    -- 处理当前回合：如果尚未行动，自动弃权
    local state = room.auction.state
    if state == Room.STATE.BIDDING then
        if not room.auction.acted[seatId] then
            room.auction.acted[seatId] = true
            local actionData = VariantMap()
            actionData["SeatId"] = Variant(seatId)
            actionData["Action"] = Variant("pass")
            Room.Broadcast(room, EVENTS.PLAYER_ACTION, actionData)
            print("[Server] Auto-pass for left seat " .. seatId)
            GameFlow.CheckAllActed(room)
        end
    elseif state == Room.STATE.FINAL_AUCTION then
        -- 从竞拍中移除断线玩家
        local wasIn = false
        for _, sid in ipairs(room.auction.finalPlayers or {}) do
            if sid == seatId then wasIn = true; break end
        end
        if wasIn then
            print("[Server] Auto-remove final for left seat " .. seatId)
            if not GameFlow.RemoveFinalPlayer(room, seatId) then
                GameFlow.BroadcastFinalBidUpdate(room)
            end
        end
    end

    -- 如果没有真人了，根据游戏状态决定是否立即销毁
    if room.humanCount <= 0 then
        local st = room.auction.state
        if st == Room.STATE.WAITING or st == Room.STATE.GAME_OVER then
            -- 等待中或已结算完毕：直接销毁
            print("[Server] Room #" .. room.id .. " has no humans left, destroying")
            rooms_[room.id] = nil
        else
            -- 游戏进行中：保留房间让 AI 继续完成对局，
            -- 结算时 Fix1 会自动存入离开玩家的物品，结算超时会销毁房间
            print("[Server] Room #" .. room.id .. " has no humans left, game will auto-complete")
        end
    end
end

-- ============================================================================
-- 在线人数广播
-- ============================================================================

local function BroadcastOnlineCount()
    local count = 0
    for _ in pairs(connectionInfo_) do
        count = count + 1
    end
    for _, info in pairs(connectionInfo_) do
        if info.connection then
            local data = VariantMap()
            data["Count"] = Variant(count)
            info.connection:SendRemoteEvent(EVENTS.ONLINE_COUNT, true, data)
        end
    end
end

-- ============================================================================
-- 连接管理
-- ============================================================================

function HandleClientIdentity(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local identityUid = connection.identity["user_id"]
    local key = ConnKey(connection)
    if identityUid then
        local userId = identityUid:GetInt64()
        if not connectionInfo_[key] then
            connectionInfo_[key] = { connection = connection }
        end
        connectionInfo_[key].userId = userId
        print("[Server] Player userId: " .. tostring(userId))
    end
end

function HandleClientReady(eventType, eventData)
    local topOk, topErr = pcall(function()
        local connection = eventData["Connection"]:GetPtr("Connection")
        local key = ConnKey(connection)
        print("[Server] Client connected and ready")
        SendDiag(connection, "HandleClientReady entered")

        connection.scene = scene_
        SendDiag(connection, "scene assigned")

        -- 初始化连接信息
        if not connectionInfo_[key] then
            connectionInfo_[key] = { connection = connection }
        end
        connectionInfo_[key].connection = connection

        -- 广播在线人数（新连接已计入）
        local bcOk, bcErr = pcall(BroadcastOnlineCount)
        if not bcOk then
            SendDiag(connection, "BroadcastOnlineCount ERROR: " .. tostring(bcErr))
        end

        -- 尝试从 identity 获取 userId
        if not connectionInfo_[key].userId then
            local idOk, idErr = pcall(function()
                local identityUid = connection.identity["user_id"]
                if identityUid then
                    connectionInfo_[key].userId = identityUid:GetInt64()
                    SendDiag(connection, "userId from identity: " .. tostring(connectionInfo_[key].userId))
                else
                    SendDiag(connection, "identity user_id is nil")
                end
            end)
            if not idOk then
                SendDiag(connection, "identity access ERROR: " .. tostring(idErr))
            end
        else
            SendDiag(connection, "userId already cached: " .. tostring(connectionInfo_[key].userId))
        end

        local userId = connectionInfo_[key].userId
        SendDiag(connection, "userId=" .. tostring(userId))

        -- 防止重复发送的标记
        local assignSent = false

        -- 注册异步超时追踪（防止 serverCloud 回调永远不触发）
        pendingAssign_[key] = { connection = connection, userId = userId, timer = ASSIGN_TIMEOUT, sent = false }

        -- 发送座位分配（含存钱罐基准时间）
        local function SendAssignSeat(conn, gold, nickname, piggyBaseTime)
            if assignSent then return end
            assignSent = true
            -- 标记超时追踪为已完成
            if pendingAssign_[key] then pendingAssign_[key].sent = true end
            local assignData = VariantMap()
            assignData["SeatId"] = Variant(0)
            assignData["Balance"] = Variant(gold)
            assignData["UserId"] = Variant(tostring(userId))
            assignData["Nickname"] = Variant(nickname)
            assignData["PiggyBankBaseTime"] = Variant(piggyBaseTime)
            conn:SendRemoteEvent(EVENTS.ASSIGN_SEAT, true, assignData)
            SendDiag(conn, "ASSIGN_SEAT sent: gold=" .. gold .. ", nickname=" .. nickname)
            print("[Server] Sent ASSIGN_SEAT: gold=" .. gold .. ", piggyBaseTime=" .. piggyBaseTime .. ", nickname=" .. nickname)
        end

        -- 兜底：使用默认值立即发送（当异步链意外失败时）
        local function SendAssignSeatFallback(conn, reason)
            SendDiag(conn, "FALLBACK triggered: " .. tostring(reason))
            print("[Server] WARN: SendAssignSeat fallback triggered: " .. tostring(reason))
            local fbOk, fbErr = pcall(function()
                local fallbackGold = Config.INITIAL_BALANCE
                local fallbackNickname = "用户" .. tostring(userId or "")
                local fallbackBaseTime = os.time()
                if connectionInfo_[key] then
                    connectionInfo_[key].gold = fallbackGold
                    connectionInfo_[key].nickname = fallbackNickname
                    connectionInfo_[key].piggyBankBaseTime = fallbackBaseTime
                end
                SendAssignSeat(conn, fallbackGold, fallbackNickname, fallbackBaseTime)
            end)
            if not fbOk then
                SendDiag(conn, "FALLBACK also CRASHED: " .. tostring(fbErr))
                print("[Server] ERROR: Fallback also crashed: " .. tostring(fbErr))
            end
        end

        -- 加载存钱罐基准时间，然后发送座位
        local function LoadPiggyBankThenSend(conn, gold, nickname)
            SendDiag(conn, "LoadPiggyBank start")
            local ok, err = pcall(function()
                serverCloud:Get(userId, "piggyBankBaseTime", {
                    ok = function(_, iscores)
                        SendDiag(conn, "piggyBank cloud OK callback")
                        local ok2, err2 = pcall(function()
                            local baseTime = iscores.piggyBankBaseTime
                            if baseTime == nil or baseTime == 0 then
                                baseTime = os.time()
                                serverCloud:SetInt(userId, "piggyBankBaseTime", baseTime)
                                print("[Server] New user piggyBank initialized: " .. baseTime)
                            end
                            if connectionInfo_[key] then
                                connectionInfo_[key].piggyBankBaseTime = baseTime
                            end
                            SendAssignSeat(conn, gold, nickname, baseTime)
                        end)
                        if not ok2 then
                            print("[Server] ERROR in piggyBank ok callback: " .. tostring(err2))
                            SendAssignSeatFallback(conn, "piggyBank ok error: " .. tostring(err2))
                        end
                    end,
                    error = function()
                        SendDiag(conn, "piggyBank cloud ERROR callback")
                        local ok2, err2 = pcall(function()
                            local baseTime = os.time()
                            if connectionInfo_[key] then
                                connectionInfo_[key].piggyBankBaseTime = baseTime
                            end
                            SendAssignSeat(conn, gold, nickname, baseTime)
                        end)
                        if not ok2 then
                            print("[Server] ERROR in piggyBank error callback: " .. tostring(err2))
                            SendAssignSeatFallback(conn, "piggyBank error callback: " .. tostring(err2))
                        end
                    end,
                })
            end)
            if not ok then
                print("[Server] ERROR calling serverCloud:Get piggyBank: " .. tostring(err))
                SendAssignSeatFallback(conn, "piggyBank Get call: " .. tostring(err))
            else
                SendDiag(conn, "piggyBank cloud:Get dispatched (async)")
            end
        end

        -- 检查关键全局变量
        SendDiag(connection, "serverCloud type=" .. type(serverCloud))
        SendDiag(connection, "GetUserNickname type=" .. type(GetUserNickname))
        SendDiag(connection, "time type=" .. type(time))

        -- 从云端加载金币
        if userId then
            SendDiag(connection, "starting cloud:Get gold for userId=" .. tostring(userId))
            local ok, err = pcall(function()
                serverCloud:Get(userId, "gold", {
                    ok = function(scores, iscores)
                        SendDiag(connection, "gold cloud OK callback, gold=" .. tostring(iscores.gold))
                        local ok2, err2 = pcall(function()
                            local gold = iscores.gold
                            if gold == nil then
                                gold = Config.INITIAL_BALANCE
                                serverCloud:SetInt(userId, "gold", gold)
                                serverCloud:SetInt(userId, "wealth", gold)
                                print("[Server] New user, initialized gold: " .. gold)
                            end
                            if connectionInfo_[key] then
                                connectionInfo_[key].gold = gold
                            end

                            -- 老用户可能从未写入过 wealth，登录时同步一次
                            UpdateWealth(userId)

                            -- 用 GetUserNickname 获取 TapTap 昵称
                            SendDiag(connection, "calling GetUserNickname")
                            GetUserNickname({
                                userIds = { userId },
                                onSuccess = function(nicknames)
                                    SendDiag(connection, "GetUserNickname onSuccess")
                                    local ok3, err3 = pcall(function()
                                        local nickname = ""
                                        if nicknames and #nicknames > 0 then
                                            nickname = nicknames[1].nickname or ""
                                        end
                                        if nickname == "" then
                                            nickname = "用户" .. tostring(userId)
                                        end
                                        if connectionInfo_[key] then
                                            connectionInfo_[key].nickname = nickname
                                        end
                                        LoadPiggyBankThenSend(connection, gold, nickname)
                                    end)
                                    if not ok3 then
                                        print("[Server] ERROR in GetUserNickname onSuccess: " .. tostring(err3))
                                        SendAssignSeatFallback(connection, "nickname onSuccess: " .. tostring(err3))
                                    end
                                end,
                                onError = function(errCode)
                                    SendDiag(connection, "GetUserNickname onError: " .. tostring(errCode))
                                    local ok3, err3 = pcall(function()
                                        local nickname = "用户" .. tostring(userId)
                                        if connectionInfo_[key] then
                                            connectionInfo_[key].nickname = nickname
                                        end
                                        LoadPiggyBankThenSend(connection, gold, nickname)
                                    end)
                                    if not ok3 then
                                        print("[Server] ERROR in GetUserNickname onError: " .. tostring(err3))
                                        SendAssignSeatFallback(connection, "nickname onError: " .. tostring(err3))
                                    end
                                end,
                            })
                        end)
                        if not ok2 then
                            print("[Server] ERROR in gold ok callback: " .. tostring(err2))
                            SendAssignSeatFallback(connection, "gold ok: " .. tostring(err2))
                        end
                    end,
                    error = function(code, reason)
                        SendDiag(connection, "gold cloud ERROR callback: " .. tostring(reason))
                        local ok2, err2 = pcall(function()
                            print("[Server] Cloud load failed: " .. tostring(reason) .. ", using default")
                            if connectionInfo_[key] then
                                connectionInfo_[key].gold = Config.INITIAL_BALANCE
                            end
                            local nickname = "用户" .. tostring(userId)
                            if connectionInfo_[key] then
                                connectionInfo_[key].nickname = nickname
                            end
                            LoadPiggyBankThenSend(connection, Config.INITIAL_BALANCE, nickname)
                        end)
                        if not ok2 then
                            print("[Server] ERROR in gold error callback: " .. tostring(err2))
                            SendAssignSeatFallback(connection, "gold error: " .. tostring(err2))
                        end
                    end,
                })
            end)
            if not ok then
                print("[Server] ERROR calling serverCloud:Get gold: " .. tostring(err))
                SendDiag(connection, "serverCloud:Get gold SYNC ERROR: " .. tostring(err))
                SendAssignSeatFallback(connection, "gold Get call: " .. tostring(err))
            else
                SendDiag(connection, "serverCloud:Get gold dispatched (async)")
            end
        else
            SendDiag(connection, "no userId, sending defaults")
            print("[Server] No userId, using default balance")
            connectionInfo_[key].gold = Config.INITIAL_BALANCE
            connectionInfo_[key].nickname = "用户"
            local nowTime = os.time()
            connectionInfo_[key].piggyBankBaseTime = nowTime
            SendAssignSeat(connection, Config.INITIAL_BALANCE, "用户", nowTime)
        end
    end) -- end of top-level pcall

    if not topOk then
        print("[Server] CRITICAL: HandleClientReady top-level crash: " .. tostring(topErr))
    end
end

function HandleMatchRequest(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey(connection)

    -- 检查该连接是否已在房间中
    if connectionToRoom_[key] then
        print("[Server] Player already in a room, ignoring match request")
        return
    end

    -- 检查是否已在匹配队列中
    if MatchQueue.IsQueued(key) then
        print("[Server] Player already in match queue, ignoring")
        return
    end

    local region = eventData["Region"]:GetString()
    local difficulty = eventData["Difficulty"]:GetString()
    local character = eventData["Character"]:GetString()
    local aiFill = eventData["AIFill"]:GetBool()

    print("[Server] Match request: region=" .. region .. " difficulty=" .. difficulty .. " character=" .. character .. " aiFill=" .. tostring(aiFill))

    -- 获取连接信息
    local info = connectionInfo_[key]
    if not info then
        print("[Server] ERROR: No connection info for match request")
        return
    end

    local gold = info.gold or Config.INITIAL_BALANCE

    -- 从 Config.REGIONS 查找入场费和期望价值
    local entryFee = 0
    local expectedValue = 0
    for _, r in ipairs(Config.REGIONS) do
        if r.id == region then
            for _, d in ipairs(r.difficulties or {}) do
                if d.level == difficulty then
                    entryFee = d.entryFee or 0
                    expectedValue = d.expectedValue or 0
                    break
                end
            end
            break
        end
    end

    -- 校验：玩家资金 >= 入场费 + 期望价值
    local minRequired = entryFee + expectedValue
    if gold < minRequired then
        print("[Server] Match rejected: gold=" .. gold .. " < required=" .. minRequired
            .. " (entryFee=" .. entryFee .. " + expected=" .. expectedValue .. ")")
        local rejectData = VariantMap()
        rejectData["Reason"] = Variant("资金不足，需要至少 " .. Shared.FormatMoney(minRequired) .. " 金币")
        rejectData["Required"] = Variant(minRequired)
        rejectData["Current"] = Variant(gold)
        connection:SendRemoteEvent(EVENTS.MATCH_REJECTED, true, rejectData)
        return
    end

    -- 扣除入场费
    if entryFee > 0 and info.userId then
        serverCloud:Add(info.userId, "gold", -entryFee, {
            ok = function()
                print("[Server] Entry fee deducted: " .. entryFee .. " from user " .. info.userId)
                UpdateWealth(info.userId)
            end,
            error = function(c, r)
                print("[Server] WARNING: Failed to deduct entry fee: " .. tostring(r))
            end,
        })
        info.gold = gold - entryFee
        -- 通知客户端余额变动（兼容 ClientGame.HandleGoldUpdate 字段格式）
        local goldData = VariantMap()
        goldData["Gold"] = Variant(info.gold)
        goldData["CompensationAmount"] = Variant(0)
        connection:SendRemoteEvent(EVENTS.GOLD_UPDATE, true, goldData)
    end

    -- 加入匹配队列（传入云端昵称和AI补位偏好）
    MatchQueue.Enqueue(key, connection, info.userId, info.gold, region, difficulty, character, info.nickname, aiFill)
end

function HandleCancelMatch(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey(connection)

    if MatchQueue.Remove(key) then
        print("[Server] Player " .. key .. " cancelled match")
        local data = VariantMap()
        connection:SendRemoteEvent(EVENTS.MATCH_CANCELLED, true, data)
    end
end

--- 匹配就绪后创建房间并开局
---@param match table { region, difficulty, players, filledWithAI }
local function OnMatchReady(match)
    local room = Room.Create(match.region, match.difficulty)
    rooms_[room.id] = room

    -- 真人玩家加入座位
    local seatId = 0
    local avgGold = 0
    for _, p in ipairs(match.players) do
        seatId = seatId + 1
        Room.AddHuman(room, seatId, p.connection, p.userId, p.gold, p.character, p.nickname)
        connectionToRoom_[p.connKey] = { roomId = room.id, seatId = seatId }
        avgGold = avgGold + p.gold
    end
    local humanCount = #match.players
    avgGold = humanCount > 0 and math.floor(avgGold / humanCount) or Config.INITIAL_BALANCE

    -- AI 填充剩余座位
    for i = humanCount + 1, Config.MAX_PLAYERS do
        Room.AddAI(room, i, avgGold)
    end

    -- 通知每位真人玩家座位分配 + 匹配成功
    for i, p in ipairs(match.players) do
        local assignData = VariantMap()
        assignData["SeatId"] = Variant(i)
        assignData["Balance"] = Variant(p.gold)
        assignData["UserId"] = Variant(tostring(p.userId or ""))
        p.connection:SendRemoteEvent(EVENTS.ASSIGN_SEAT, true, assignData)

        local foundData = VariantMap()
        foundData["HumanCount"] = Variant(humanCount)
        foundData["AICount"] = Variant(Config.MAX_PLAYERS - humanCount)
        p.connection:SendRemoteEvent(EVENTS.MATCH_FOUND, true, foundData)
    end

    print("[Server] Match ready → Room #" .. room.id .. " (" .. humanCount .. " humans, "
        .. (Config.MAX_PLAYERS - humanCount) .. " AI)")

    -- 开始游戏
    GameFlow.StartGame(room, match.region, match.difficulty)
end

function HandleReturnToMenu(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local room, seatId = GetRoomAndSeat(connection)
    if not room then return end

    print("[Server] Player seat " .. seatId .. " returned to menu in room #" .. room.id)

    -- 保存未回收物品到云端仓库（传递 connection 以发送结果）
    Warehouse.SaveUnrecycledToWarehouse(room, seatId, connection)

    -- 从房间移除连接映射
    local key = ConnKey(connection)
    connectionToRoom_[key] = nil

    -- 标记该玩家为已离开，自动弃权
    HandlePlayerLeave(room, seatId)
end

function HandleClientDisconnected(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey(connection)
    print("[Server] Client disconnected")

    -- 从匹配队列移除（如果在排队中）
    MatchQueue.CleanupConnection(key)

    -- 从房间中处理：将断线玩家转为 AI 接管
    local mapping = connectionToRoom_[key]
    if mapping then
        local room = rooms_[mapping.roomId]
        if room then
            local seatId = mapping.seatId
            local seat = room.seats[seatId]
            if seat and seat.isHuman then
                -- 保存未回收物品到云端仓库（断线时无法发送结果，传 nil）
                Warehouse.SaveUnrecycledToWarehouse(room, seatId, nil)

                -- 输家掉线时自动领取补偿金
                if room.auction.state == Room.STATE.GAME_OVER then
                    local winnerSeat = room.auction.settlementWinner or -1
                    if winnerSeat ~= seatId
                        and not room.compensationClaimed
                        and room.compensationAmount and room.compensationAmount > 0
                    then
                        room.compensationClaimed = true
                        Room.AddGold(room, seatId, room.compensationAmount)
                        room.auction.balances[seatId] = room.auction.balances[seatId] + room.compensationAmount
                        local userId = Room.GetUserId(room, seatId)
                        if userId then
                            serverCloud:Add(userId, "gold", room.compensationAmount, {
                                ok = function()
                                    print("[Server] Cloud gold +compensation (disconnect): +" .. room.compensationAmount)
                                    UpdateWealth(userId)
                                end,
                                error = function(c, r) print("[Server] Cloud compensation error: " .. tostring(r)) end,
                            })
                        end
                        print("[Server] Auto-claimed compensation for disconnected seat " .. seatId .. ": " .. room.compensationAmount)
                    end
                end

                -- 标记该玩家为已离开，自动弃权
                HandlePlayerLeave(room, seatId)
            end
        end
        connectionToRoom_[key] = nil
    end

    -- 清理连接信息
    connectionInfo_[key] = nil
    pendingAssign_[key] = nil

    -- 广播在线人数（已移除断开的连接）
    BroadcastOnlineCount()
end

-- ============================================================================
-- 游戏流程代理（委托给 GameFlow 模块）
-- ============================================================================

function StartGame(room, region, difficulty)
    GameFlow.StartGame(room, region, difficulty)
end

function StartRound(room, roundNum)
    GameFlow.StartRound(room, roundNum)
end

function AIPlaceBids(room, roundNum)
    GameFlow.AIPlaceBids(room, roundNum)
end

function CheckAllActed(room)
    GameFlow.CheckAllActed(room)
end

function RevealRound(room)
    GameFlow.RevealRound(room)
end

function EnterFinalAuction(room, tiedPlayers)
    GameFlow.EnterFinalAuction(room, tiedPlayers)
end

function ScheduleFinalEnd(room)
    GameFlow.ScheduleFinalEnd(room)
end

BroadcastFinalBidUpdate = function(room)
    GameFlow.BroadcastFinalBidUpdate(room)
end

RemoveFinalPlayer = function(room, seatId)
    return GameFlow.RemoveFinalPlayer(room, seatId)
end

function ScheduleAIFinalBids(room)
    GameFlow.ScheduleAIFinalBids(room)
end

function ScheduleSingleAIFinalBid(room, seatId, ai, expectedValue, attempt)
    GameFlow.ScheduleSingleAIFinalBid(room, seatId, ai, expectedValue, attempt)
end

function HandlePlaceBid(eventType, eventData)
    GameFlow.HandlePlaceBid(eventType, eventData)
end

function HandlePassRound(eventType, eventData)
    GameFlow.HandlePassRound(eventType, eventData)
end

function HandleFinalBid(eventType, eventData)
    GameFlow.HandleFinalBid(eventType, eventData)
end

function HandleFinalPass(eventType, eventData)
    GameFlow.HandleFinalPass(eventType, eventData)
end

function HandleDebugEnterFinal(eventType, eventData)
    GameFlow.HandleDebugEnterFinal(eventType, eventData)
end

-- ============================================================================
-- 结算代理（委托给 Settlement 模块）
-- ============================================================================

function EnterSettlement(room, winnerSeat)
    Settlement.EnterSettlement(room, winnerSeat)
end

function HandleQuickRecycle(eventType, eventData)
    Settlement.HandleQuickRecycle(eventType, eventData)
end

function HandleClaimCompensation(eventType, eventData)
    Settlement.HandleClaimCompensation(eventType, eventData)
end

-- ============================================================================
-- 仓库代理（委托给 Warehouse 模块）
-- ============================================================================

function SaveUnrecycledToWarehouse(room, seatId, connection)
    Warehouse.SaveUnrecycledToWarehouse(room, seatId, connection)
end

function HandleLoadWarehouse(eventType, eventData)
    Warehouse.HandleLoadWarehouse(eventType, eventData)
end

function HandleWarehouseSell(eventType, eventData)
    Warehouse.HandleWarehouseSell(eventType, eventData)
end

function HandleWarehouseSort(eventType, eventData)
    Warehouse.HandleWarehouseSort(eventType, eventData)
end

function HandleWarehouseUpgrade(eventType, eventData)
    Warehouse.HandleWarehouseUpgrade(eventType, eventData)
end

-- ============================================================================
-- 排行榜代理（委托给 Leaderboard 模块）
-- ============================================================================

UpdateWealth = function(userId)
    Leaderboard.UpdateWealth(userId)
end

function HandleGetLeaderboard(eventType, eventData)
    Leaderboard.HandleGetLeaderboard(eventType, eventData)
end

-- ============================================================================
-- 更新循环
-- ============================================================================

function HandleUpdate(eventType, eventData)
    local dt = eventData:GetFloat("TimeStep")

    -- 0. ASSIGN_SEAT 异步超时检查
    -- 当 serverCloud:Get 的回调永远不触发时，不发默认值（避免存档数据错误），
    -- 仅清理超时记录，等客户端超时后点重试重新发 CLIENT_READY 走完整链路。
    for key, pending in pairs(pendingAssign_) do
        if pending.sent then
            pendingAssign_[key] = nil
        else
            pending.timer = pending.timer - dt
            if pending.timer <= 0 then
                pendingAssign_[key] = nil
                print("[Server] WARN: ASSIGN_SEAT async chain timed out for " .. key
                    .. " (cloud callback never fired). Waiting for client retry.")
            end
        end
    end

    -- 1. 更新匹配队列
    local readyMatches = MatchQueue.Update(dt)
    for _, match in ipairs(readyMatches) do
        OnMatchReady(match)
    end

    -- 2. 推送匹配状态
    local statusUpdates = MatchQueue.GetStatusUpdates()
    for _, update in ipairs(statusUpdates) do
        for _, p in ipairs(update.players) do
            local statusData = VariantMap()
            statusData["PlayerCount"] = Variant(update.count)
            statusData["MaxPlayers"] = Variant(update.maxPlayers)
            statusData["Elapsed"] = Variant(math.floor(update.elapsed))
            statusData["Timeout"] = Variant(Config.MATCH_TIMEOUT)
            p.connection:SendRemoteEvent(EVENTS.MATCH_STATUS, true, statusData)
        end
    end

    -- 3. 遍历所有活跃房间
    for roomId, room in pairs(rooms_) do
        Room.ProcessDelayedCallbacks(room, dt)

        if room.auction.state == Room.STATE.BIDDING then
            room.auction.timer = room.auction.timer - dt
            if room.auction.timer <= 0 then
                print("[Server] Round " .. room.auction.round .. " time up in room #" .. roomId)
                RevealRound(room)
            end
        end
    end
end

-- ============================================================================
-- 兑换码
-- ============================================================================

local REDEEM_CODES = {
    ["VIP2026"] = { gold = 800000000, desc = "8亿金币礼包" },
}

function HandleRedeemCode(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local code = eventData["Code"]:GetString()
    local key = ConnKey(connection)
    local info = connectionInfo_[key]
    local userId = info and info.userId or nil

    local resultData = VariantMap()

    -- 校验兑换码
    local reward = REDEEM_CODES[code]
    if not reward then
        resultData["Success"] = Variant(false)
        resultData["Message"] = Variant("无效的兑换码")
        connection:SendRemoteEvent(EVENTS.REDEEM_RESULT, true, resultData)
        return
    end

    if not userId then
        resultData["Success"] = Variant(false)
        resultData["Message"] = Variant("用户未登录")
        connection:SendRemoteEvent(EVENTS.REDEEM_RESULT, true, resultData)
        return
    end

    -- 用 serverCloud 检查是否已兑换过（key: "redeemed_<code>"）
    local redeemKey = "redeemed_" .. code
    serverCloud:Get(userId, redeemKey, {
        ok = function(scores, iscores)
            if iscores[redeemKey] and iscores[redeemKey] == 1 then
                resultData["Success"] = Variant(false)
                resultData["Message"] = Variant("该兑换码已使用过")
                connection:SendRemoteEvent(EVENTS.REDEEM_RESULT, true, resultData)
                return
            end

            -- 标记为已兑换
            serverCloud:SetInt(userId, redeemKey, 1)

            -- 加金币（使用相对增量 Add，避免覆盖并发写入）
            serverCloud:Add(userId, "gold", reward.gold, {
                ok = function()
                    -- Add 完成后获取最新余额，避免本地 info.gold 与云端不一致
                    serverCloud:Get(userId, "gold", {
                        ok = function(_, goldIscores)
                            local latestGold = goldIscores.gold or 0
                            info.gold = latestGold
                            UpdateWealth(userId)

                            -- 通知客户端兑换成功
                            resultData["Success"] = Variant(true)
                            resultData["Message"] = Variant("兑换成功：" .. reward.desc)
                            resultData["Gold"] = Variant(math.floor(latestGold))
                            connection:SendRemoteEvent(EVENTS.REDEEM_RESULT, true, resultData)

                            -- 同步金币到客户端
                            local goldData = VariantMap()
                            goldData["Gold"] = Variant(math.floor(latestGold))
                            connection:SendRemoteEvent(EVENTS.GOLD_UPDATE, true, goldData)

                            print("[Server] Redeem success: user=" .. tostring(userId) .. " code=" .. code .. " gold+" .. reward.gold .. " balance=" .. latestGold)
                        end,
                        error = function()
                            -- Get 失败，用本地估算值
                            local estGold = (info.gold or 0) + reward.gold
                            info.gold = estGold
                            UpdateWealth(userId)

                            resultData["Success"] = Variant(true)
                            resultData["Message"] = Variant("兑换成功：" .. reward.desc)
                            resultData["Gold"] = Variant(math.floor(estGold))
                            connection:SendRemoteEvent(EVENTS.REDEEM_RESULT, true, resultData)

                            local goldData = VariantMap()
                            goldData["Gold"] = Variant(math.floor(estGold))
                            connection:SendRemoteEvent(EVENTS.GOLD_UPDATE, true, goldData)

                            print("[Server] Redeem success (Get failed, estimated): gold+" .. reward.gold)
                        end,
                    })
                end,
                error = function(c, r)
                    print("[Server] Redeem Add gold failed: " .. tostring(r))
                    resultData["Success"] = Variant(false)
                    resultData["Message"] = Variant("金币增加失败，请稍后再试")
                    connection:SendRemoteEvent(EVENTS.REDEEM_RESULT, true, resultData)
                end,
            })
        end,
        error = function(code2, reason)
            resultData["Success"] = Variant(false)
            resultData["Message"] = Variant("服务器错误，请稍后再试")
            connection:SendRemoteEvent(EVENTS.REDEEM_RESULT, true, resultData)
            print("[Server] Redeem cloud error: " .. tostring(reason))
        end,
    })
end

-- ============================================================================
-- 存钱罐领取
-- ============================================================================

function HandlePiggyBankCollect(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey(connection)
    local info = connectionInfo_[key]
    if not info then return end

    local userId = info.userId
    if not userId then
        print("[Server] PiggyBankCollect: no userId")
        return
    end

    local baseTime = info.piggyBankBaseTime or 0
    local now = os.time()
    local elapsed = now - baseTime
    local hours = math.min(Config.PIGGY_BANK.MAX_HOURS, math.floor(elapsed / 3600))

    if hours < 1 then
        print("[Server] PiggyBankCollect: not enough time, elapsed=" .. elapsed)
        -- 通知客户端领取失败（时间不足）
        local result = VariantMap()
        result["Success"] = Variant(false)
        result["PiggyBankBaseTime"] = Variant(baseTime)
        result["Gold"] = Variant(info.gold or 0)
        connection:SendRemoteEvent(EVENTS.PIGGY_BANK_RESULT, true, result)
        return
    end

    local coins = hours * Config.PIGGY_BANK.COINS_PER_HOUR
    -- 未满上限：保留不足一小时的零头；已满上限：丢弃溢出时间，从当前时刻重新计时
    local newBaseTime = (hours >= Config.PIGGY_BANK.MAX_HOURS) and now or (baseTime + hours * 3600)

    -- 加金币
    serverCloud:Add(userId, "gold", coins, {
        ok = function()
            info.piggyBankBaseTime = newBaseTime

            -- 持久化新基准时间
            serverCloud:SetInt(userId, "piggyBankBaseTime", newBaseTime, {
                ok = function() end,
                error = function(c2, r2)
                    print("[Server] PiggyBank SetInt baseTime failed: " .. tostring(r2))
                end,
            })

            -- Add 完成后获取最新余额（避免与其他并发操作的 info.gold 冲突）
            serverCloud:Get(userId, "gold", {
                ok = function(_, goldIscores)
                    local latestGold = goldIscores.gold or 0
                    info.gold = latestGold
                    UpdateWealth(userId)

                    local result = VariantMap()
                    result["Success"] = Variant(true)
                    result["PiggyBankBaseTime"] = Variant(newBaseTime)
                    result["Gold"] = Variant(math.floor(latestGold))
                    result["Collected"] = Variant(coins)
                    connection:SendRemoteEvent(EVENTS.PIGGY_BANK_RESULT, true, result)

                    local goldData = VariantMap()
                    goldData["Gold"] = Variant(math.floor(latestGold))
                    connection:SendRemoteEvent(EVENTS.GOLD_UPDATE, true, goldData)

                    print("[Server] PiggyBank collected: hours=" .. hours .. ", coins=" .. coins .. ", balance=" .. latestGold)
                end,
                error = function()
                    -- Get 失败，用本地估算
                    local estGold = (info.gold or 0) + coins
                    info.gold = estGold
                    UpdateWealth(userId)

                    local result = VariantMap()
                    result["Success"] = Variant(true)
                    result["PiggyBankBaseTime"] = Variant(newBaseTime)
                    result["Gold"] = Variant(math.floor(estGold))
                    result["Collected"] = Variant(coins)
                    connection:SendRemoteEvent(EVENTS.PIGGY_BANK_RESULT, true, result)

                    local goldData = VariantMap()
                    goldData["Gold"] = Variant(math.floor(estGold))
                    connection:SendRemoteEvent(EVENTS.GOLD_UPDATE, true, goldData)

                    print("[Server] PiggyBank collected (Get failed, estimated): coins=" .. coins)
                end,
            })
        end,
        error = function(c, r)
            print("[Server] PiggyBank add gold failed: " .. tostring(r))
            local result = VariantMap()
            result["Success"] = Variant(false)
            result["PiggyBankBaseTime"] = Variant(baseTime)
            result["Gold"] = Variant(info.gold or 0)
            connection:SendRemoteEvent(EVENTS.PIGGY_BANK_RESULT, true, result)
        end,
    })
end

-- ============================================================================
-- 全局入口（引擎要求 entry_server 文件有全局 Start）
-- ============================================================================

function Start()
    Server.Start()
end

function Stop()
    Server.Stop()
end

return Server
