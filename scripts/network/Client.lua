-- ============================================================================
-- Client.lua - 客户端编排层（菜单 + 对局切换）
-- ============================================================================

local Client = {}
local Shared = require("network.Shared")
local Config = require("game.Config")
local AudioManager = require("game.AudioManager")
local ClientMenu = require("network.ClientMenu")
local ClientGame = require("network.ClientGame")
local ClientWarehouse = require("network.ClientWarehouse")

local UI = require("urhox-libs/UI")
local FloatingText = require("game.FloatingText")
local MapSelectionScreen = require("game.MapSelectionScreen")
local InfoHUD = require("game.InfoHUD")
local ClientLeaderboard = require("network.ClientLeaderboard")
local ClientSettings = require("network.ClientSettings")

-- ============================================================================
-- 状态
-- ============================================================================

local scene_ = nil
local serverConnection_ = nil
local mySeatId_ = 0
local myBalance_ = Config.INITIAL_BALANCE
local currentRegionId_ = nil  -- 当前选择的区域 ID（用于抽选动画）
local currentDiffLabel_ = nil -- 当前选择的难度标签

---@type any
local uiRoot_ = nil
---@type any
local loadingScreen_ = nil        -- 加载界面（连接等待时显示）
---@type any
local loadingLabel_ = nil         -- 加载文字标签（动态更新省略号）
local loadingDots_ = 0            -- 省略号动画计数
local loadingDotTimer_ = 0        -- 省略号动画计时

-- 所有界面 id 列表
local ALL_SCREENS = { "mainMenu", "regionSelect", "regionLobby", "game", "warehouse" }
local myNickname_ = ""  -- 持久昵称（从服务端加载）
local initialAssignDone_ = false  -- 首次座位分配标志（用于区分初始连接和匹配重分配）
local assignSeatTimer_ = 0        -- ASSIGN_SEAT 超时计时器
local ASSIGN_SEAT_TIMEOUT = 10    -- 超时秒数

-- ============================================================================
-- 入口
-- ============================================================================

function Client.Start()
    Shared.RegisterEvents()

    scene_ = Scene()
    scene_:CreateComponent("Octree", LOCAL)

    -- 连接服务器
    serverConnection_ = network:GetServerConnection()
    if serverConnection_ then
        serverConnection_.scene = scene_
        serverConnection_:SendRemoteEvent(Config.EVENTS.CLIENT_READY, true)
        print("[Client] Connected, sent CLIENT_READY")
        assignSeatTimer_ = ASSIGN_SEAT_TIMEOUT  -- 启动超时计时
    end

    -- lobby 就绪后刷新用户ID显示
    InfoHUD.RefreshUserId()

    -- 监听服务端事件
    SubscribeToEvent(Config.EVENTS.ASSIGN_SEAT, "HandleAssignSeat")
    SubscribeToEvent(Config.EVENTS.MATCH_STATUS, "HandleMatchStatus")
    SubscribeToEvent(Config.EVENTS.MATCH_FOUND, "HandleMatchFound")
    SubscribeToEvent(Config.EVENTS.MATCH_CANCELLED, "HandleMatchCancelled")
    SubscribeToEvent(Config.EVENTS.MATCH_REJECTED, "HandleMatchRejected")
    SubscribeToEvent(Config.EVENTS.GAME_START, "HandleGameStart")
    SubscribeToEvent(Config.EVENTS.ROUND_START, "HandleRoundStart")
    SubscribeToEvent(Config.EVENTS.PLAYER_ACTION, "HandlePlayerAction")
    SubscribeToEvent(Config.EVENTS.ROUND_REVEAL, "HandleRoundReveal")
    SubscribeToEvent(Config.EVENTS.FINAL_START, "HandleFinalStart")
    SubscribeToEvent(Config.EVENTS.FINAL_UPDATE, "HandleFinalUpdate")
    SubscribeToEvent(Config.EVENTS.FINAL_BID_UPDATE, "HandleFinalBidUpdate")
    SubscribeToEvent(Config.EVENTS.SETTLEMENT, "HandleSettlement")
    SubscribeToEvent(Config.EVENTS.ROUND_INFO, "HandleRoundInfo")
    SubscribeToEvent(Config.EVENTS.RECYCLE_RESULT, "HandleRecycleResult")
    SubscribeToEvent(Config.EVENTS.GOLD_UPDATE, "HandleGoldUpdate")
    SubscribeToEvent(Config.EVENTS.WAREHOUSE_DATA, "HandleWarehouseData")
    SubscribeToEvent(Config.EVENTS.WAREHOUSE_SELL_RESULT, "HandleWarehouseSellResult")
    SubscribeToEvent(Config.EVENTS.WAREHOUSE_UPGRADE_RESULT, "HandleWarehouseUpgradeResult")
    SubscribeToEvent(Config.EVENTS.WAREHOUSE_STORE_RESULT, "HandleWarehouseStoreResult")
    SubscribeToEvent(Config.EVENTS.REDEEM_RESULT, "HandleRedeemResult")
    -- NICKNAME_RESULT 已移除（改用 TapTap 平台昵称）
    SubscribeToEvent(Config.EVENTS.LEADERBOARD_DATA, "HandleLeaderboardData")
    SubscribeToEvent(Config.EVENTS.PIGGY_BANK_RESULT, "HandlePiggyBankResult")
    SubscribeToEvent(Config.EVENTS.ONLINE_COUNT, "HandleOnlineCount")
    SubscribeToEvent(Config.EVENTS.SERVER_DIAG, "HandleServerDiag")
    SubscribeToEvent("Update", "HandleUpdate")

    InitUI()
end

function Client.Stop()
end

-- ============================================================================
-- UI 初始化 & 界面编排
-- ============================================================================

function InitUI()
    UI.Init({
        fonts = {
            { family = "sans", weights = { normal = "Fonts/MiSans-Regular.ttf" } }
        },
        scale = UI.Scale.DEFAULT,
    })

    -- DWP 图片尺寸修复：占位纹理热替换后需要重新查询真实尺寸，
    -- 否则 cover/contain 会使用占位图的错误宽高比导致拉伸。
    -- ImageCache 首次加载时缓存了占位图的尺寸（如 1x1），热替换后缓存不更新。
    -- 补丁：当缓存尺寸可疑时，直接调用 nvgImageSize 查询真实尺寸。
    do
        local ImageCache = require("urhox-libs/UI/Core/ImageCache")
        local origGetSize = ImageCache.GetSize
        ImageCache.GetSize = function(path)
            local w, h = origGetSize(path)
            if w <= 1 or h <= 1 then
                local nvg = ImageCache.GetContext()
                local handle = ImageCache.Get(path)
                if nvg and handle and handle > 0 then
                    local rw, rh = nvgImageSize(nvg, handle)
                    if rw and rw > 1 and rh and rh > 1 then
                        return rw, rh
                    end
                end
            end
            return w, h
        end
    end

    -- 创建各模块界面
    local menuScreens = ClientMenu.CreateScreens(UI)
    local gameScreen = ClientGame.CreateScreen(UI)
    local warehouseScreen = ClientWarehouse.CreateScreen(UI)

    -- 组装根节点（菜单界面 + 对局界面层叠，各屏幕已设 position=absolute）
    local rootChildren = {}
    for _, s in ipairs(menuScreens) do
        table.insert(rootChildren, s)
    end
    table.insert(rootChildren, gameScreen)
    table.insert(rootChildren, warehouseScreen)

    -- 富豪榜弹窗（覆盖层，默认隐藏）
    local leaderboardOverlay = ClientLeaderboard.CreateOverlay(UI)
    table.insert(rootChildren, leaderboardOverlay)

    -- 设置弹窗（覆盖层，默认隐藏）
    local settingsOverlay = ClientSettings.CreateOverlay(UI)
    table.insert(rootChildren, settingsOverlay)

    -- 浮动文本覆盖层（不阻挡交互）
    local floatingOverlay = FloatingText.Init(UI)
    table.insert(rootChildren, floatingOverlay)

    -- 常驻 HUD：用户ID + 版本号（最顶层，不阻挡交互）
    table.insert(rootChildren, InfoHUD.CreateHUD())

    uiRoot_ = UI.Panel {
        id = "root",
        width = "100%",
        height = "100%",
        children = rootChildren,
    }

    UI.SetRoot(uiRoot_)

    -- 全局引用供子模块 FindById
    _G._uiRoot = uiRoot_
    -- 全局浮动文本供子模块调用
    _G._floatingText = FloatingText

    -- 全局切换函数供子模块调用
    _G._switchScreen = function(screenId)
        SwitchScreen(screenId)
    end

    -- 设置模块回调
    ClientMenu.onStartMatch = function(selections)
        OnStartMatch(selections)
    end

    ClientMenu.onCancelMatch = function()
        OnCancelMatch()
    end

    ClientGame.onReturnToMenu = function()
        OnReturnToMenu()
    end

    ClientMenu.onOpenLeaderboard = function()
        ClientLeaderboard.Show(serverConnection_)
    end

    ClientMenu.onOpenSettings = function()
        ClientSettings.Show()
    end

    ClientGame.onOpenSettings = function()
        ClientSettings.Show()
    end

    ClientWarehouse.onBack = function()
        SwitchScreen("mainMenu")
    end

    ClientMenu.onCollectPiggyBank = function()
        if serverConnection_ then
            serverConnection_:SendRemoteEvent(Config.EVENTS.PIGGY_BANK_COLLECT, true)
            print("[Client] PiggyBank collect request sent")
        end
    end

    ClientWarehouse.SetConnection(serverConnection_)

    ClientWarehouse.onBalanceChanged = function(balance)
        myBalance_ = balance
        ClientMenu.UpdateBalance(balance)
    end

    ClientGame.onBalanceChanged = function(balance)
        myBalance_ = balance
        ClientMenu.UpdateBalance(balance)
    end

    -- 初始化对局模块（先传连接，座位在 AssignSeat 后再设）
    ClientGame.Init(UI, serverConnection_, mySeatId_, myBalance_)

    -- 初始化音频系统
    AudioManager.Init()
    AudioManager.PlayMenuBGM()

    -- 初始化金币显示
    ClientMenu.UpdateBalance(myBalance_)

    -- 隐藏所有界面，等 ASSIGN_SEAT 返回昵称状态后决定
    for _, id in ipairs(ALL_SCREENS) do
        local panel = uiRoot_:FindById(id)
        if panel then panel:SetVisible(false) end
    end

    -- 创建加载界面（连接等待时替代黑屏）
    loadingLabel_ = UI.Label {
        id = "loadingText",
        text = "加载中",
        fontSize = 22,
        fontColor = { 255, 255, 255, 200 },
    }

    local retryBtn = UI.Button {
        id = "loadingRetryBtn",
        text = "重试",
        variant = "primary",
        width = 120,
        height = 44,
        fontSize = 18,
        marginTop = 14,
        visible = false,
        onClick = function(self)
            -- 隐藏重试按钮，重新发送 CLIENT_READY
            self:SetVisible(false)
            loadingLabel_:SetText("加载中")
            loadingDots_ = 0
            loadingDotTimer_ = 0
            if serverConnection_ then
                serverConnection_:SendRemoteEvent(Config.EVENTS.CLIENT_READY, true)
                print("[Client] Retry: resent CLIENT_READY")
            end
            assignSeatTimer_ = ASSIGN_SEAT_TIMEOUT
        end,
    }

    loadingScreen_ = UI.Panel {
        id = "loadingScreen",
        position = "absolute",
        left = 0, top = 0,
        width = "100%", height = "100%",
        backgroundImage = "image/loading_bg.png",
        backgroundFit = "cover",
        justifyContent = "center",
        alignItems = "center",
        children = {
            UI.Panel {
                paddingHorizontal = 28,
                paddingVertical = 16,
                backgroundColor = { 0, 0, 0, 140 },
                borderRadius = 12,
                justifyContent = "center",
                alignItems = "center",
                children = { loadingLabel_, retryBtn },
            },
        },
    }

    -- 插入到根节点最上层
    uiRoot_:AddChild(loadingScreen_)
end

-- ============================================================================
-- 界面切换
-- ============================================================================

function SwitchScreen(screenId)
    -- 隐藏加载界面
    if loadingScreen_ then
        loadingScreen_:SetVisible(false)
    end

    for _, id in ipairs(ALL_SCREENS) do
        local panel = uiRoot_:FindById(id)
        if panel then
            panel:SetVisible(id == screenId)
        end
    end

    -- 切换屏幕时关闭匹配弹窗（如果开着）
    ClientMenu.HideMatchDialog()

    -- 切换到仓库时从服务端加载数据，并同步余额
    if screenId == "warehouse" then
        ClientWarehouse.SetBalance(myBalance_)
        if serverConnection_ then
            serverConnection_:SendRemoteEvent(Config.EVENTS.LOAD_WAREHOUSE, true)
        end
    end

    print("[Client] Screen → " .. screenId)
end

-- ============================================================================
-- 菜单回调
-- ============================================================================

function OnStartMatch(selections)
    -- 客户端预检查：资金是否满足入场条件
    local regionId = selections.region
    local diffLevel = selections.difficulty
    for _, r in ipairs(Config.REGIONS) do
        if r.id == regionId then
            for _, d in ipairs(r.difficulties or {}) do
                if d.level == diffLevel then
                    local minRequired = (d.entryFee or 0) + (d.expectedValue or 0)
                    if myBalance_ < minRequired then
                        FloatingText.Show("资金不足，需要至少 " .. Shared.FormatMoney(minRequired) .. " 金币", {255, 80, 80})
                        return
                    end
                    break
                end
            end
            break
        end
    end

    -- 保存当前区域和难度（用于抽选动画和游戏界面标题）
    currentRegionId_ = regionId
    currentDiffLabel_ = nil
    for _, r in ipairs(Config.REGIONS) do
        if r.id == regionId then
            for _, d in ipairs(r.difficulties or {}) do
                if d.level == diffLevel then
                    currentDiffLabel_ = d.label or diffLevel
                    break
                end
            end
            break
        end
    end

    -- 显示匹配等待弹窗（保持在当前大厅界面上）
    ClientMenu.ShowMatchDialog()

    -- 发送匹配请求
    if serverConnection_ then
        local data = VariantMap()
        data["Region"] = Variant(selections.region)
        data["Difficulty"] = Variant(selections.difficulty)
        data["Character"] = Variant(selections.character)
        data["AIFill"] = Variant(selections.aiFill and true or false)
        serverConnection_:SendRemoteEvent(Config.EVENTS.CLIENT_MATCH_REQUEST, true, data)
        print("[Client] Match request: " .. selections.region .. "/" .. selections.difficulty .. "/" .. selections.character .. " aiFill=" .. tostring(selections.aiFill))
    end
end

function OnCancelMatch()
    if serverConnection_ then
        serverConnection_:SendRemoteEvent(Config.EVENTS.CANCEL_MATCH, true)
        print("[Client] Cancel match sent")
    end
    ClientMenu.HideMatchDialog()
end

function OnReturnToMenu()
    -- 通知服务端（结算赢家已在 OnSettleBack 中提前发送，重复发送无副作用）
    if serverConnection_ then
        serverConnection_:SendRemoteEvent(Config.EVENTS.RETURN_TO_MENU, true)
    end

    -- 重置对局状态（保留当前真实金币，不重置为初始值）
    ClientGame.ResetState()
    ClientMenu.UpdateBalance(myBalance_)

    -- 恢复菜单 BGM
    AudioManager.PlayMenuBGM()

    -- 回到竞拍大厅界面（保留区域选择）
    SwitchScreen("regionLobby")
end

-- ============================================================================
-- 服务端事件 → 分发
-- ============================================================================

function HandleAssignSeat(eventType, eventData)
    assignSeatTimer_ = 0  -- 收到了，取消超时
    mySeatId_ = eventData["SeatId"]:GetInt()
    myBalance_ = eventData["Balance"]:GetInt()
    local userId = eventData:GetString("UserId", "")
    local nickname = eventData:GetString("Nickname", "")
    local piggyBaseTime = eventData:GetInt("PiggyBankBaseTime", 0)
    ClientGame.SetSeat(mySeatId_, myBalance_)
    ClientMenu.UpdateBalance(myBalance_)
    -- 更新右上角用户ID显示
    if userId ~= "" then
        InfoHUD.SetUserId(userId)
    end

    -- 初始化存钱罐（传入服务端基准时间）
    ClientMenu.InitPiggyBank(piggyBaseTime)

    -- 仅首次连接时进主菜单；匹配重分配座位时不切换页面（保持 regionLobby）
    myNickname_ = nickname
    if not initialAssignDone_ then
        initialAssignDone_ = true
        SwitchScreen("mainMenu")
    end
    print("[Client] Assigned seat: " .. mySeatId_ .. ", nickname: " .. nickname .. ", piggyBase: " .. piggyBaseTime)
end

function HandleMatchStatus(eventType, eventData)
    local playerCount = eventData["PlayerCount"]:GetInt()
    local maxPlayers = eventData["MaxPlayers"]:GetInt()
    local elapsed = eventData["Elapsed"]:GetInt()
    local timeout = eventData["Timeout"]:GetInt()
    ClientMenu.UpdateMatchStatus(playerCount, maxPlayers, elapsed, timeout)
end

function HandleMatchFound(eventType, eventData)
    local humanCount = eventData["HumanCount"]:GetInt()
    local aiCount = eventData["AICount"]:GetInt()
    ClientMenu.OnMatchFound(humanCount, aiCount)
    print("[Client] Match found: " .. humanCount .. " humans, " .. aiCount .. " AI")
end

function HandleMatchCancelled(eventType, eventData)
    print("[Client] Match cancelled by server")
    ClientMenu.HideMatchDialog()
end

function HandleMatchRejected(eventType, eventData)
    local reason = eventData["Reason"]:GetString()
    print("[Client] Match rejected: " .. reason)
    ClientMenu.HideMatchDialog()
    FloatingText.Show(reason, {255, 80, 80})
end

function HandleGameStart(eventType, eventData)
    local warehouseType = eventData:GetString("WarehouseType", "")

    -- 检查当前区域是否有多个仓库类型
    local hasMultipleTypes = false
    if currentRegionId_ then
        for _, r in ipairs(Config.REGIONS) do
            if r.id == currentRegionId_ and r.warehouseTypes and #r.warehouseTypes > 1 then
                hasMultipleTypes = true
                break
            end
        end
    end

    if hasMultipleTypes and warehouseType ~= "" then
        -- 多仓库区域：先播放抽选动画，结束后再进入游戏
        -- 必须在回调前提取所有字段到 Lua 表（C++ VariantMap 会被引擎回收）
        local savedData = {
            itemsJson = eventData:GetString("ItemsJson", ""),
            totalValue = eventData:GetInt("TotalValue", 0),
            warehouseName = eventData:GetString("WarehouseName", ""),
            warehouseType = eventData:GetString("WarehouseType", ""),
            playersJson = eventData:GetString("PlayersJson", ""),
            diffLabel = currentDiffLabel_,
        }

        -- 提前设置仓库和玩家信息，避免动画期间 RoundInfo 先到达时仓库名、头像为空
        ClientGame.SetWarehouseInfo(savedData.warehouseName, savedData.warehouseType, savedData.playersJson)

        -- 关闭匹配弹窗，保持 regionLobby 页面作为抽选动画的背景
        ClientMenu.HideMatchDialog()

        MapSelectionScreen.Show(currentRegionId_, warehouseType, function(selectedTypeId)
            -- 动画结束，正式进入游戏
            SwitchScreen("game")
            AudioManager.PlayBGM(warehouseType)
            ClientGame.HandleGameStartFromData(savedData)
        end)
    else
        -- 单仓库区域：直接进入游戏
        SwitchScreen("game")
        AudioManager.PlayBGM(warehouseType ~= "" and warehouseType or nil)
        ClientGame.SetDiffLabel(currentDiffLabel_)
        ClientGame.HandleGameStart(eventType, eventData)
    end
end

function HandleRoundStart(eventType, eventData)
    ClientGame.HandleRoundStart(eventType, eventData)
end

function HandlePlayerAction(eventType, eventData)
    ClientGame.HandlePlayerAction(eventType, eventData)
end

function HandleRoundReveal(eventType, eventData)
    ClientGame.HandleRoundReveal(eventType, eventData)
end

function HandleFinalStart(eventType, eventData)
    ClientGame.HandleFinalStart(eventType, eventData)
end

function HandleFinalUpdate(eventType, eventData)
    ClientGame.HandleFinalUpdate(eventType, eventData)
end

function HandleFinalBidUpdate(eventType, eventData)
    ClientGame.HandleFinalBidUpdate(eventType, eventData)
end

function HandleSettlement(eventType, eventData)
    ClientGame.HandleSettlement(eventType, eventData)
end

function HandleRoundInfo(eventType, eventData)
    ClientGame.HandleRoundInfo(eventType, eventData)
end

function HandleRecycleResult(eventType, eventData)
    ClientGame.HandleRecycleResult(eventType, eventData)
end

function HandleGoldUpdate(eventType, eventData)
    local gold = eventData["Gold"]:GetInt()
    myBalance_ = gold
    ClientMenu.UpdateBalance(gold)
    ClientGame.HandleGoldUpdate(eventType, eventData)
end

function HandlePiggyBankResult(eventType, eventData)
    local success = eventData["Success"]:GetBool()
    local baseTime = eventData["PiggyBankBaseTime"]:GetInt()
    local gold = eventData["Gold"]:GetInt()
    local collected = success and eventData["Collected"]:GetInt() or 0

    if success then
        myBalance_ = gold
        ClientMenu.UpdateBalance(gold)
    end
    ClientMenu.OnPiggyBankResult(success, baseTime, collected)
end

function HandleOnlineCount(eventType, eventData)
    local count = eventData["Count"]:GetInt()
    ClientMenu.UpdateOnlineCount(count)
end

function HandleWarehouseData(eventType, eventData)
    ClientWarehouse.HandleWarehouseData(eventType, eventData)
end

function HandleWarehouseSellResult(eventType, eventData)
    ClientWarehouse.HandleSellResult(eventType, eventData)
end

function HandleWarehouseUpgradeResult(eventType, eventData)
    ClientWarehouse.HandleUpgradeResult(eventType, eventData)
end

function HandleWarehouseStoreResult(eventType, eventData)
    ClientGame.HandleWarehouseStoreResult(eventType, eventData)
end

function HandleRedeemResult(eventType, eventData)
    local success = eventData["Success"]:GetBool()
    local message = eventData["Message"]:GetString()
    -- 兑换结果通知（兼容旧入口和新设置面板）
    ClientMenu.HandleRedeemResult(success, message)
end

-- HandleNicknameResult 已移除（改用 TapTap 平台昵称）

function HandleLeaderboardData(eventType, eventData)
    ClientLeaderboard.HandleData(eventType, eventData)
end

function HandleServerDiag(eventType, eventData)
    local msg = eventData:GetString("Msg", "")
    print("[ServerDiag] " .. msg)
end

-- ============================================================================
-- 更新循环
-- ============================================================================

function HandleUpdate(eventType, eventData)
    local dt = eventData:GetFloat("TimeStep")

    -- ASSIGN_SEAT 超时：显示重试按钮（不自动兜底，等服务端超时机制保障）
    if assignSeatTimer_ > 0 then
        assignSeatTimer_ = assignSeatTimer_ - dt
        if assignSeatTimer_ <= 0 then
            assignSeatTimer_ = 0
            if not initialAssignDone_ then
                print("[Client] WARN: ASSIGN_SEAT timeout, showing retry button")
                loadingLabel_:SetText("连接超时")
                local retryBtn = loadingScreen_:FindById("loadingRetryBtn")
                if retryBtn then retryBtn:SetVisible(true) end
            end
        end
    end

    -- 加载界面省略号动画（仅在等待响应时播放，超时后停止）
    if assignSeatTimer_ > 0 and loadingScreen_ and loadingLabel_ and loadingScreen_:IsVisible() then
        loadingDotTimer_ = loadingDotTimer_ + dt
        if loadingDotTimer_ >= 0.5 then
            loadingDotTimer_ = 0
            loadingDots_ = (loadingDots_ + 1) % 4
            local dots = string.rep(".", loadingDots_)
            loadingLabel_:SetText("加载中" .. dots)
        end
    end

    AudioManager.Update(dt)
    ClientGame.HandleUpdate(dt)
    FloatingText.Update(dt)
    ClientWarehouse.Update(dt)
    ClientMenu.Update(dt)
end

-- ============================================================================
-- 全局入口（引擎要求 entry_client 文件有全局 Start）
-- ============================================================================

function Start()
    Client.Start()
end

function Stop()
    Client.Stop()
end

return Client
