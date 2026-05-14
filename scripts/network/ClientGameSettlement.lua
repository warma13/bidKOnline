-- ============================================================================
-- ClientGameSettlement.lua - 结算系统模块（从 ClientGame.lua 提取）
-- 包含：结算面板UI创建、结算事件处理、揭示动画、回收/存入/金币更新
-- ============================================================================

local Config = require("game.Config")
local Shared = require("network.Shared")
local AudioManager = require("game.AudioManager")

local M = {}

-- ── 依赖（由 Init 注入） ────────────────────────────────
---@type table
local UI_ = nil
---@type table
local gamePanel_ = nil     -- getter: 返回当前 gamePanel
local getState_ = nil      -- getter: 返回 { mySeatId, myBalance, gameState, items, revealLevels, searchingItem, searchTimer, searchTarget, glowTime, playersInfo, warehouseName, warehouseTypeId, serverConnection, waitingStoreResult, storeResultTimer, BADGE_COLORS, PLAYER_NICKNAMES, WAREHOUSE_AVATARS, SEARCH_DURATION }
local setState_ = nil      -- setter: 设置 state 字段
local FormatComma_ = nil   -- 数字格式化
local NotifyBalanceChanged_ = nil
local ShowPanel_ = nil
local UpdateTopBar_ = nil
local onReturnToMenu_ = nil  -- getter

-- ── 结算状态变量 ─────────────────────────────────────────
local settlementItems_ = {}       -- 解析后的物品列表
local settlementRevealed_ = 0     -- 已揭示数量
local settlementTimer_ = 0        -- 揭示计时器
local settlementDone_ = false     -- 是否揭示完毕
local settlementCost_ = 0
local settlementProfit_ = 0
local settlementTotalValue_ = 0
local settlementAccumValue_ = 0   -- 已揭示物品累计价值
local settlementWinnerSeat_ = -1
local settlementClaimAmount_ = 0  -- 输家可领取补偿金额
local settlementBackReady_ = false -- 按钮是否已变为"返回"状态
local recycledSet_ = {}           -- 已回收物品 {[itemId] = true}
local SETTLE_REVEAL_INTERVAL = 0.18  -- 每个物品揭示间隔（秒）

-- 品质菱形选中状态（默认全选）
local settleQualitySelected_ = { white = true, green = true, blue = true, purple = true, gold = true, red = true }

-- ── 结算 UI 缓存变量 ─────────────────────────────────────
local settleLeftCol_ = nil
local settleCenterCol_ = nil

-- ============================================================================
-- 结算辅助函数
-- ============================================================================

--- 根据当前品质选中状态，计算选中物品的件数和总价值（排除已回收）
function M.GetSelectedRecycleInfo()
    local count = 0
    local value = 0
    local indices = {}
    for _, item in ipairs(settlementItems_) do
        local q = item.quality or "white"
        if settleQualitySelected_[q] and not recycledSet_[item.id] then
            count = count + 1
            value = value + (item.price or 0)
            table.insert(indices, item.id)
        end
    end
    return count, value, indices
end

--- 更新快捷回收按钮文字（件数跟随品质选中状态）
function M.UpdateSettleRecycleBtn()
    if not settlementDone_ then return end
    local gp = gamePanel_()
    if not gp then return end
    local actionBtn = gp:FindById("settleActionBtn")
    if not actionBtn then return end

    local state = getState_()
    local isWinner = (settlementWinnerSeat_ == state.mySeatId)
    if isWinner then
        local count, value = M.GetSelectedRecycleInfo()
        actionBtn:SetText("快捷回收(" .. count .. "件)")
        actionBtn:SetDisabled(count <= 0)
    end
end

-- ============================================================================
-- 结算面板 UI 创建
-- ============================================================================

--- 创建结算左栏
function M.CreateSettleLeftCol()
    local qualityOrder = { "white", "green", "blue", "purple", "gold", "red" }
    local qualityDiamonds = {}
    for _, qName in ipairs(qualityOrder) do
        local qColor = Config.QUALITY_COLORS[qName] or { 180, 180, 180, 255 }
        table.insert(qualityDiamonds, UI_.Button {
            id = "settleQDiamond_" .. qName,
            text = "◆",
            width = 22, height = 22,
            fontSize = 16,
            textColor = qColor,
            backgroundColor = { 0, 0, 0, 0 },
            borderRadius = 0,
            borderWidth = 1,
            borderColor = { 0, 0, 0, 255 },
            onClick = function(self)
                settleQualitySelected_[qName] = not settleQualitySelected_[qName]
                if settleQualitySelected_[qName] then
                    self:SetStyle({ textColor = qColor })
                else
                    self:SetStyle({ textColor = { qColor[1], qColor[2], qColor[3], 50 } })
                end
                M.UpdateSettleRecycleBtn()
            end,
        })
    end

    local qualityRowChildren = {}
    for _, diamond in ipairs(qualityDiamonds) do
        table.insert(qualityRowChildren, diamond)
    end

    settleLeftCol_ = UI_.Panel {
        id = "settleLeftCol",
        width = "40%", height = "100%",
        flexShrink = 1,
        flexDirection = "column",
        alignItems = "flex-start",
        justifyContent = "center",
        overflow = "hidden",
        paddingLeft = 10,
        children = {
            UI_.Label {
                id = "settleWarehouse",
                text = "",
                fontSize = 12,
                fontColor = { 160, 170, 195, 255 },
            },
            UI_.Label {
                id = "settleTitle",
                text = "对局结束",
                fontSize = 26,
                fontColor = { 255, 255, 255, 255 },
                marginTop = "1%",
                marginBottom = "2%",
            },
            UI_.Label {
                text = "拍得者:",
                fontSize = 11,
                fontColor = { 130, 140, 170, 255 },
                marginBottom = "1%",
            },
            UI_.Label {
                id = "settleWinnerName",
                text = "",
                fontSize = 15,
                fontColor = { 255, 255, 255, 255 },
                marginBottom = "3%",
            },
            UI_.Label {
                text = "拍得花费",
                fontSize = 11,
                fontColor = { 130, 140, 170, 255 },
            },
            UI_.Label {
                id = "settleCostNum",
                text = "0",
                fontSize = 22,
                fontColor = { 255, 255, 255, 255 },
                marginBottom = "2%",
            },
            UI_.Label {
                text = "战利品价格",
                fontSize = 11,
                fontColor = { 130, 140, 170, 255 },
            },
            UI_.Label {
                id = "settleValueNum",
                text = "0",
                fontSize = 22,
                fontColor = { 80, 220, 120, 255 },
                marginBottom = "2%",
            },
            UI_.Label {
                text = "利润",
                fontSize = 11,
                fontColor = { 130, 140, 170, 255 },
            },
            UI_.Label {
                id = "settleProfitNum",
                text = "0",
                fontSize = 26,
                fontColor = { 100, 255, 100, 255 },
                marginBottom = "3%",
            },
            UI_.Panel {
                id = "settleBottomArea",
                flexDirection = "row",
                alignItems = "center",
                gap = 8,
                children = {
                    UI_.Button {
                        id = "settleActionBtn",
                        text = "快捷回收(0件)",
                        paddingHorizontal = 16,
                        height = 28,
                        fontSize = 12,
                        backgroundColor = { 55, 60, 75, 220 },
                        borderRadius = 0,
                        borderWidth = 1,
                        borderColor = { 80, 90, 110, 255 },
                        textColor = { 220, 230, 255, 255 },
                        visible = false,
                        onClick = function() AudioManager.PlayClick() M.OnSettleRecycle() end,
                    },
                    UI_.Panel {
                        id = "settleQualityRow",
                        flexDirection = "row",
                        alignItems = "center",
                        gap = 2,
                        height = 28,
                        visible = false,
                        children = qualityRowChildren,
                    },
                },
            },
        },
    }
    return settleLeftCol_
end

--- 创建结算中栏
function M.CreateSettleCenterCol()
    settleCenterCol_ = UI_.Panel {
        id = "settleCenterCol",
        flexGrow = 1, flexShrink = 1, flexBasis = 0,
        height = "100%",
        flexDirection = "column",
        justifyContent = "flex-end",
        alignItems = "center",
        children = {
            UI_.Panel {
                id = "settleCompensationInfo",
                flexDirection = "row",
                alignItems = "center",
                justifyContent = "center",
                gap = 4,
                marginBottom = 6,
                visible = false,
                children = {
                    UI_.Panel {
                        width = 20, height = 20,
                        backgroundImage = "金币.png",
                        backgroundFit = "contain",
                    },
                    UI_.Label {
                        id = "settleCompensationAmount",
                        text = "0",
                        fontSize = 18,
                        fontColor = { 255, 220, 100, 255 },
                    },
                },
            },
            UI_.Button {
                id = "settleBackBtn",
                text = "跳过动画",
                width = 140, height = 42,
                fontSize = 14,
                backgroundColor = { 55, 60, 75, 220 },
                borderRadius = 0,
                borderWidth = 1,
                borderColor = { 80, 90, 110, 255 },
                textColor = { 220, 230, 255, 255 },
                marginBottom = 6,
                onClick = function() AudioManager.PlayClick() M.OnSettleBack() end,
            },
        },
    }
    return settleCenterCol_
end

--- 获取结算左栏 widget（供 ShowPanel 使用）
function M.GetSettleLeftCol()
    return settleLeftCol_
end

--- 获取结算中栏 widget（供 ShowPanel 使用）
function M.GetSettleCenterCol()
    return settleCenterCol_
end

-- ============================================================================
-- 结算揭示动画
-- ============================================================================

--- 开始搜索下一个物品
local function RevealNextItem()
    if settlementRevealed_ >= #settlementItems_ then
        M.FinishSettlementReveal()
        return
    end

    settlementRevealed_ = settlementRevealed_ + 1
    local item = settlementItems_[settlementRevealed_]
    if not item then
        M.FinishSettlementReveal()
        return
    end

    local state = getState_()
    if item.id then
        state.revealLevels[item.id] = 2
    end
    setState_("searchingItem", item)
    setState_("searchTimer", 0)
    local q = item.quality or "white"
    setState_("searchTarget", state.SEARCH_DURATION[q] or 0.6)
end

--- 完成当前物品搜索（揭示到 L3 + 播放音效）
local function FinishSearchItem()
    local state = getState_()
    local item = state.searchingItem
    if not item then return end

    if item.id then
        state.revealLevels[item.id] = 3
    end

    local q = item.quality or "white"
    if q == "gold" or q == "red" then
        AudioManager.PlaySFX("reveal_rare")
    else
        AudioManager.PlaySFX("reveal_normal")
    end

    settlementAccumValue_ = settlementAccumValue_ + (item.price or 0)
    local currentProfit = settlementAccumValue_ - settlementCost_
    M.UpdateSettleValueLabels(settlementAccumValue_, currentProfit)

    setState_("searchingItem", nil)
    setState_("searchTimer", 0)
end

--- 更新结算面板的价值和利润标签
function M.UpdateSettleValueLabels(accumValue, profit)
    local gp = gamePanel_()
    if not gp then return end
    local valueNum = gp:FindById("settleValueNum")
    if valueNum then
        valueNum:SetText(FormatComma_(accumValue))
    end

    local profitNum = gp:FindById("settleProfitNum")
    if profitNum then
        if profit >= 0 then
            profitNum:SetText("+" .. FormatComma_(profit))
            profitNum:SetFontColor({ 100, 255, 100, 255 })
        else
            profitNum:SetText("-" .. FormatComma_(profit))
            profitNum:SetFontColor({ 255, 100, 100, 255 })
        end
    end
end

--- 全部揭示完毕
function M.FinishSettlementReveal()
    if settlementDone_ then return end
    settlementDone_ = true

    local state = getState_()

    -- 确保所有物品都揭示到 L3
    for _, item in ipairs(state.items) do
        if item.id then
            state.revealLevels[item.id] = 3
        end
    end

    settlementAccumValue_ = settlementTotalValue_
    M.UpdateSettleValueLabels(settlementTotalValue_, settlementProfit_)

    local isWinner = (settlementWinnerSeat_ == state.mySeatId)
    local gp = gamePanel_()
    if not gp then return end
    local backBtn = gp:FindById("settleBackBtn")

    settlementBackReady_ = true

    local bottomArea = gp:FindById("settleBottomArea")
    local actionBtn = gp:FindById("settleActionBtn")
    local qualityRow = gp:FindById("settleQualityRow")

    if isWinner then
        if backBtn then backBtn:SetText("返回") end
        settleQualitySelected_ = { white = true, green = true, blue = true, purple = true, gold = true, red = true }
        if bottomArea then bottomArea:SetVisible(true) end
        if qualityRow then qualityRow:SetVisible(true) end
        local qualityOrder = { "white", "green", "blue", "purple", "gold", "red" }
        for _, qName in ipairs(qualityOrder) do
            local diamond = gp:FindById("settleQDiamond_" .. qName)
            if diamond then
                local qColor = Config.QUALITY_COLORS[qName] or { 180, 180, 180, 255 }
                diamond:SetText("◆")
                diamond:SetStyle({ textColor = qColor })
                diamond:SetVisible(true)
            end
        end
        if actionBtn then
            actionBtn:SetVisible(true)
            M.UpdateSettleRecycleBtn()
        end
    else
        if settlementClaimAmount_ > 0 then
            if backBtn then backBtn:SetText("领取并返回") end
            local compInfo = gp:FindById("settleCompensationInfo")
            local compAmount = gp:FindById("settleCompensationAmount")
            if compInfo then compInfo:SetVisible(true) end
            if compAmount then compAmount:SetText(FormatComma_(settlementClaimAmount_)) end
        else
            if backBtn then backBtn:SetText("返回") end
        end
        if bottomArea then bottomArea:SetVisible(false) end
    end
end

--- 跳过动画：立即揭示所有物品
local function SkipSettlementReveal()
    local state = getState_()

    if state.searchingItem then
        if state.searchingItem.id then
            state.revealLevels[state.searchingItem.id] = 3
        end
        settlementAccumValue_ = settlementAccumValue_ + (state.searchingItem.price or 0)
        setState_("searchingItem", nil)
        setState_("searchTimer", 0)
    end
    for i = settlementRevealed_ + 1, #settlementItems_ do
        local item = settlementItems_[i]
        if item then
            if item.id then
                state.revealLevels[item.id] = 3
            end
            settlementAccumValue_ = settlementAccumValue_ + (item.price or 0)
        end
    end
    settlementRevealed_ = #settlementItems_
    M.FinishSettlementReveal()
end

-- ============================================================================
-- 结算按钮操作
-- ============================================================================

--- 快捷回收按钮点击
function M.OnSettleRecycle()
    local state = getState_()
    if not state.serverConnection then return end
    local isWinner = (settlementWinnerSeat_ == state.mySeatId)
    if isWinner then
        local count, value, indices = M.GetSelectedRecycleInfo()
        if count <= 0 then return end
        local data = VariantMap()
        data["IndicesJson"] = Variant(Shared.Encode(indices))
        state.serverConnection:SendRemoteEvent(Config.EVENTS.QUICK_RECYCLE, true, data)
        print("[Client] 发送快捷回收请求: " .. count .. "件")
    end
end

--- 跳过动画 / 返回 / 领取并返回 按钮点击
function M.OnSettleBack()
    if not settlementDone_ then
        SkipSettlementReveal()
        return
    end

    local state = getState_()
    if state.waitingStoreResult then return end

    local isWinner = (settlementWinnerSeat_ == state.mySeatId)

    if not isWinner then
        if settlementClaimAmount_ > 0 and state.serverConnection then
            state.serverConnection:SendRemoteEvent(Config.EVENTS.CLAIM_COMPENSATION, true)
            print("[Client] 发送领取补偿请求")
        end
        if state.serverConnection then
            state.serverConnection:SendRemoteEvent(Config.EVENTS.RETURN_TO_MENU, true)
        end
        local cb = onReturnToMenu_()
        if cb then cb() end
        return
    end

    local gp = gamePanel_()
    local backBtn = gp and gp:FindById("settleBackBtn")
    if backBtn then
        backBtn:SetText("存入仓库中...")
        backBtn:SetDisabled(true)
    end
    local bottomArea = gp and gp:FindById("settleBottomArea")
    if bottomArea then bottomArea:SetVisible(false) end

    setState_("waitingStoreResult", true)
    setState_("storeResultTimer", 5.0)
    if state.serverConnection then
        state.serverConnection:SendRemoteEvent(Config.EVENTS.RETURN_TO_MENU, true)
    end
    print("[Client] 赢家返回，等待仓库存入结果...")
end

-- ============================================================================
-- 事件处理
-- ============================================================================

--- 处理服务端结算数据
function M.HandleSettlement(eventType, eventData, Anim)
    setState_("gameState", "SETTLEMENT")

    settlementWinnerSeat_ = eventData["WinnerSeat"]:GetInt()
    settlementCost_ = eventData["Cost"]:GetInt()
    settlementTotalValue_ = eventData["TotalValue"]:GetInt()
    settlementProfit_ = eventData["Profit"]:GetInt()
    local winnerBalance = eventData["WinnerBalance"]:GetInt()
    settlementClaimAmount_ = eventData["CompensationAmount"]:GetInt()
    recycledSet_ = {}

    local state = getState_()

    -- 构建按位置排序的揭示顺序
    settlementItems_ = {}
    for _, item in ipairs(state.items) do
        table.insert(settlementItems_, item)
    end
    table.sort(settlementItems_, function(a, b)
        if (a.gridY or 0) ~= (b.gridY or 0) then
            return (a.gridY or 0) < (b.gridY or 0)
        end
        return (a.gridX or 0) < (b.gridX or 0)
    end)
    settlementRevealed_ = 0
    settlementTimer_ = 0
    settlementDone_ = false
    settlementAccumValue_ = 0
    settlementBackReady_ = false

    -- 更新余额
    local playerBalance = eventData["PlayerBalance"]:GetInt()
    if playerBalance > 0 then
        setState_("myBalance", playerBalance)
    elseif settlementWinnerSeat_ == state.mySeatId then
        setState_("myBalance", winnerBalance)
    end
    NotifyBalanceChanged_()

    -- 重置仓库
    setState_("revealLevels", {})
    setState_("glowTime", 0)

    -- 清空信息流
    Anim.ClearMessages()

    -- 显示结算面板
    ShowPanel_("settlement")
    UpdateTopBar_()

    -- 填充结算面板信息
    local gp = gamePanel_()
    if not gp then return end

    local isMe = (settlementWinnerSeat_ == state.mySeatId)
    local seatIdx = settlementWinnerSeat_
    local badgeColor = state.BADGE_COLORS[seatIdx] or { 180, 180, 180, 255 }

    local winnerName
    if isMe then
        winnerName = "你"
    else
        local info = state.playersInfo and (state.playersInfo[tostring(seatIdx)] or state.playersInfo[seatIdx])
        if info and (info.nickname or info.charName) then
            winnerName = info.nickname or info.charName
        else
            winnerName = state.PLAYER_NICKNAMES[seatIdx] or ("P" .. seatIdx)
        end
    end

    local warehouse = gp:FindById("settleWarehouse")
    if warehouse then warehouse:SetText(state.warehouseName ~= "" and state.warehouseName or "未知仓库") end

    local nameLabel = gp:FindById("settleWinnerName")
    if nameLabel then nameLabel:SetText(winnerName) end

    local costNum = gp:FindById("settleCostNum")
    if costNum then costNum:SetText(FormatComma_(settlementCost_)) end

    local valueNum = gp:FindById("settleValueNum")
    if valueNum then valueNum:SetText("0") end

    local profitNum = gp:FindById("settleProfitNum")
    if profitNum then
        profitNum:SetText("0")
        profitNum:SetFontColor({ 200, 210, 240, 255 })
    end

    local topLeftBack = gp:FindById("topLeftBackBtn")
    if topLeftBack then topLeftBack:SetVisible(false) end

    local bottomArea = gp:FindById("settleBottomArea")
    if bottomArea then bottomArea:SetVisible(false) end

    local backBtn = gp:FindById("settleBackBtn")
    if backBtn then
        backBtn:SetText("跳过动画")
        backBtn:SetDisabled(false)
    end

    local compInfo = gp:FindById("settleCompensationInfo")
    if compInfo then compInfo:SetVisible(false) end

    print("[Client] 结算: " .. winnerName .. " 花费¥" .. Shared.FormatMoney(settlementCost_) .. " 获得价值¥" .. Shared.FormatMoney(settlementTotalValue_) .. "的物品 (" .. #settlementItems_ .. "件)")
end

--- 服务端回收结果处理
function M.HandleRecycleResult(eventType, eventData)
    local gold = eventData["Gold"]:GetInt()
    local addedValue = eventData["AddedValue"]:GetInt()
    local recycledJson = eventData["RecycledJson"]:GetString()

    local recycledIndices = Shared.Decode(recycledJson)
    if recycledIndices then
        for _, idx in ipairs(recycledIndices) do
            recycledSet_[idx] = true
        end
    end

    setState_("myBalance", gold)
    NotifyBalanceChanged_()
    UpdateTopBar_()
    M.UpdateSettleRecycleBtn()
    print("[Client] 回收完成: +¥" .. FormatComma_(addedValue) .. " 当前金币: ¥" .. Shared.FormatMoney(gold))
end

--- 仓库存入结果处理
function M.HandleWarehouseStoreResult(eventType, eventData)
    local storedCount = eventData["StoredCount"]:GetInt()
    local autoRecycledCount = eventData["AutoRecycledCount"]:GetInt()
    local autoRecycledGold = eventData["AutoRecycledGold"]:GetInt()

    print("[Client] 仓库存入结果: 存入" .. storedCount .. "件, 自动回收" .. autoRecycledCount .. "件, 回收金额" .. autoRecycledGold)

    local state = getState_()
    if not state.waitingStoreResult then return end
    setState_("waitingStoreResult", false)

    if autoRecycledGold > 0 then
        setState_("myBalance", state.myBalance + autoRecycledGold)
        NotifyBalanceChanged_()
    end

    local gp = gamePanel_()
    local backBtn = gp and gp:FindById("settleBackBtn")
    if backBtn then
        local msg
        if autoRecycledCount > 0 then
            msg = "存入" .. storedCount .. "件，回收" .. autoRecycledCount .. "件(+" .. FormatComma_(autoRecycledGold) .. ")"
        elseif storedCount > 0 then
            msg = "已存入仓库(" .. storedCount .. "件)"
        else
            msg = "无物品需要存入"
        end
        backBtn:SetText(msg)
        backBtn:SetDisabled(true)
    end

    setState_("storeResultTimer", 1.5)
end

--- 服务端金币更新处理（补偿领取等）
function M.HandleGoldUpdate(eventType, eventData)
    local gold = eventData:GetInt("Gold", 0)
    local compensation = eventData:GetInt("CompensationAmount", 0)

    setState_("myBalance", gold)
    NotifyBalanceChanged_()
    if compensation > 0 then
        settlementClaimAmount_ = 0
    end
    UpdateTopBar_()
    M.UpdateSettleRecycleBtn()
    if compensation > 0 then
        print("[Client] 领取补偿: +¥" .. FormatComma_(compensation) .. " 当前金币: ¥" .. Shared.FormatMoney(gold))
    else
        print("[Client] 金币更新: ¥" .. Shared.FormatMoney(gold))
    end
end

-- ============================================================================
-- 更新循环
-- ============================================================================

--- 结算揭示更新（在 HandleUpdate 中调用）
function M.Update(dt)
    if not getState_ then return end
    local state = getState_()
    if state.gameState ~= "SETTLEMENT" then return end
    if settlementDone_ then return end

    if state.searchingItem then
        local t = state.searchTimer + dt
        setState_("searchTimer", t)
        if t >= state.searchTarget then
            FinishSearchItem()
        end
    else
        settlementTimer_ = settlementTimer_ + dt
        if settlementTimer_ >= SETTLE_REVEAL_INTERVAL then
            settlementTimer_ = settlementTimer_ - SETTLE_REVEAL_INTERVAL
            RevealNextItem()
        end
    end
end

-- ============================================================================
-- 状态重置
-- ============================================================================

function M.Reset()
    settlementItems_ = {}
    settlementRevealed_ = 0
    settlementTimer_ = 0
    settlementDone_ = false
    settlementCost_ = 0
    settlementProfit_ = 0
    settlementTotalValue_ = 0
    settlementAccumValue_ = 0
    settlementWinnerSeat_ = -1
    settlementClaimAmount_ = 0
    settlementBackReady_ = false
    recycledSet_ = {}
    settleQualitySelected_ = { white = true, green = true, blue = true, purple = true, gold = true, red = true }
end

-- ============================================================================
-- 初始化
-- ============================================================================

--- 初始化依赖注入
--- @param deps table { UI, gamePanel (getter), getState (getter), setState (setter), FormatComma, NotifyBalanceChanged, ShowPanel, UpdateTopBar, onReturnToMenu (getter) }
function M.Init(deps)
    UI_ = deps.UI
    gamePanel_ = deps.gamePanel          -- function() return gamePanel_ end
    getState_ = deps.getState            -- function() return { ... } end
    setState_ = deps.setState            -- function(key, value) ... end
    FormatComma_ = deps.FormatComma
    NotifyBalanceChanged_ = deps.NotifyBalanceChanged
    ShowPanel_ = deps.ShowPanel
    UpdateTopBar_ = deps.UpdateTopBar
    onReturnToMenu_ = deps.onReturnToMenu  -- function() return ClientGame.onReturnToMenu end
end

return M
