-- ============================================================================
-- ClientMenuPiggyBank.lua - 存钱罐模块（从 ClientMenu.lua 提取）
-- 功能：存钱罐弹窗、计时、领取、图标徽章
-- ============================================================================

local M = {}
local Config = require("game.Config")
local Shared = require("network.Shared")
local AudioManager = require("game.AudioManager")

-- 依赖注入（由 Init 设置）
local UI_
local getOnCollectPiggyBank_  -- function() return ClientMenu.onCollectPiggyBank end

-- 存钱罐状态
local piggyBaseTime_ = 0
local piggyUpdateTimer_ = 0
local piggyCollecting_ = false
local piggyDialog_ = nil
local piggyCoinsLabel_ = nil
local piggyTimerLabel_ = nil
local piggyCollectBtn_ = nil
local piggyProgressBar_ = nil

-- ============================================================================
-- 初始化
-- ============================================================================

function M.Init(deps)
    UI_                     = deps.UI
    getOnCollectPiggyBank_  = deps.getOnCollectPiggyBank
end

-- ============================================================================
-- 内部工具
-- ============================================================================

--- 计算存钱罐当前状态
local function CalcPiggyState()
    local now = os.time()
    local elapsed = math.max(0, now - piggyBaseTime_)
    local totalHours = math.min(Config.PIGGY_BANK.MAX_HOURS, math.floor(elapsed / 3600))
    local coins = totalHours * Config.PIGGY_BANK.COINS_PER_HOUR
    local secsInCurrentHour = elapsed - totalHours * 3600
    local secsToNext = 3600 - secsInCurrentHour
    local canCollect = totalHours >= 1
    local isFull = totalHours >= Config.PIGGY_BANK.MAX_HOURS
    return {
        hours = totalHours,
        coins = coins,
        canCollect = canCollect,
        isFull = isFull,
        secsToNext = secsToNext,
        progress = isFull and 1.0 or (secsInCurrentHour / 3600),
    }
end

--- 格式化秒为 MM:SS
local function FormatTimer(secs)
    secs = math.max(0, math.floor(secs))
    local m = math.floor(secs / 60)
    local s = secs % 60
    return string.format("%02d:%02d", m, s)
end

--- 刷新弹窗内显示
local function RefreshPiggyDialog()
    if not piggyDialog_ then return end
    local st = CalcPiggyState()

    if piggyCoinsLabel_ then
        piggyCoinsLabel_:SetText(Shared.FormatMoney(st.coins))
    end
    if piggyTimerLabel_ then
        if st.isFull then
            piggyTimerLabel_:SetText("已满！快来领取")
        elseif st.canCollect then
            piggyTimerLabel_:SetText("可领取  |  下一小时 " .. FormatTimer(st.secsToNext))
        else
            piggyTimerLabel_:SetText("距可领取 " .. FormatTimer(st.secsToNext))
        end
    end
    if piggyCollectBtn_ then
        if st.canCollect and not piggyCollecting_ then
            piggyCollectBtn_:SetStyle({
                backgroundColor = { 220, 180, 40, 255 },
            })
            piggyCollectBtn_:SetText("领取 " .. Shared.FormatMoney(st.coins))
        else
            piggyCollectBtn_:SetStyle({
                backgroundColor = { 80, 80, 80, 180 },
            })
            if piggyCollecting_ then
                piggyCollectBtn_:SetText("领取中...")
            else
                piggyCollectBtn_:SetText("未满1小时")
            end
        end
    end
    if piggyProgressBar_ then
        local pct = string.format("%.0f%%", (st.hours / Config.PIGGY_BANK.MAX_HOURS) * 100)
        piggyProgressBar_:SetStyle({ width = pct })
    end
end

--- 刷新主页图标上的提示
local function RefreshPiggyIconBadge()
    if not _G._uiRoot then return end
    local badge = _G._uiRoot:FindById("piggyIconBadge")
    if not badge then return end
    local st = CalcPiggyState()
    badge:SetText(Shared.FormatMoney(st.coins))
end

-- ============================================================================
-- 公共接口
-- ============================================================================

function M.ShowPiggyBankDialog()
    if piggyDialog_ then
        piggyDialog_:SetVisible(true)
        RefreshPiggyDialog()
        return
    end

    local st = CalcPiggyState()

    piggyCoinsLabel_ = UI_.Label {
        id = "piggyCoinsLabel",
        text = Shared.FormatMoney(st.coins),
        fontSize = 28,
        fontColor = { 255, 220, 100, 255 },
        fontWeight = "bold",
    }

    piggyTimerLabel_ = UI_.Label {
        id = "piggyTimerLabel",
        text = "",
        fontSize = 13,
        fontColor = { 180, 180, 200, 255 },
    }

    piggyCollectBtn_ = UI_.Button {
        id = "piggyCollectBtn",
        text = "领取",
        width = 200, height = 44,
        fontSize = 16,
        fontWeight = "bold",
        backgroundColor = { 80, 80, 80, 180 },
        textColor = { 30, 30, 30, 255 },
        borderRadius = 8,
        onClick = function(self)
            local cst = CalcPiggyState()
            if not cst.canCollect or piggyCollecting_ then return end
            piggyCollecting_ = true
            RefreshPiggyDialog()
            AudioManager.PlayClick()
            local cb = getOnCollectPiggyBank_ and getOnCollectPiggyBank_()
            if cb then cb() end
        end,
    }

    -- 进度条背景
    piggyProgressBar_ = UI_.Panel {
        height = "100%",
        width = "0%",
        backgroundColor = { 220, 180, 40, 200 },
        borderRadius = 4,
    }

    piggyDialog_ = UI_.Panel {
        id = "piggyBankDialog",
        position = "absolute",
        left = 0, top = 0,
        width = "100%", height = "100%",
        justifyContent = "center", alignItems = "center",
        backgroundColor = { 0, 0, 0, 160 },
        onClick = function(self)
            piggyDialog_:SetVisible(false)
        end,
        children = {
            UI_.Panel {
                width = 340,
                paddingHorizontal = 24, paddingVertical = 20,
                backgroundColor = { 35, 30, 20, 245 },
                borderRadius = 16,
                borderWidth = 2,
                borderColor = { 200, 160, 50, 180 },
                alignItems = "center",
                gap = 14,
                onClick = function(self) end,  -- 阻止点击穿透关闭
                children = {
                    -- 标题
                    UI_.Panel {
                        flexDirection = "row", alignItems = "center", gap = 8,
                        children = {
                            UI_.Panel { width = 32, height = 32, backgroundImage = "image/piggy_bank_icon_20260408094733.png", backgroundFit = "contain" },
                            UI_.Label {
                                text = "存钱罐",
                                fontSize = 22,
                                fontColor = { 255, 220, 140, 255 },
                                fontWeight = "bold",
                            },
                        },
                    },
                    -- 说明
                    UI_.Label {
                        text = "每小时自动积攒 " .. Shared.FormatMoney(Config.PIGGY_BANK.COINS_PER_HOUR) .. "，最多存 " .. Config.PIGGY_BANK.MAX_HOURS .. " 小时",
                        fontSize = 12,
                        fontColor = { 150, 150, 170, 255 },
                        textAlign = "center",
                    },
                    -- 已积攒金币
                    UI_.Panel {
                        flexDirection = "row", alignItems = "center", gap = 6,
                        children = {
                            UI_.Panel { width = 22, height = 22, backgroundImage = "image/coin_icon_20260406085221.png", backgroundFit = "contain" },
                            piggyCoinsLabel_,
                        },
                    },
                    -- 进度条
                    UI_.Panel {
                        width = "100%", height = 12,
                        backgroundColor = { 60, 55, 40, 200 },
                        borderRadius = 6,
                        overflow = "hidden",
                        children = { piggyProgressBar_ },
                    },
                    -- 小时刻度标签
                    UI_.Panel {
                        width = "100%",
                        flexDirection = "row", justifyContent = "space-between",
                        children = {
                            UI_.Label { text = "0h", fontSize = 10, fontColor = { 120, 120, 140, 200 } },
                            UI_.Label { text = Config.PIGGY_BANK.MAX_HOURS .. "h", fontSize = 10, fontColor = { 120, 120, 140, 200 } },
                        },
                    },
                    -- 倒计时
                    piggyTimerLabel_,
                    -- 领取按钮
                    piggyCollectBtn_,
                },
            },
        },
    }

    -- 挂到全局根节点
    if _G._uiRoot then
        _G._uiRoot:AddChild(piggyDialog_)
    end
    RefreshPiggyDialog()
end

--- 初始化存钱罐（由 Client.lua HandleAssignSeat 调用）
function M.InitPiggyBank(baseTime)
    piggyBaseTime_ = baseTime
    piggyCollecting_ = false
    print("[ClientMenu] PiggyBank init, baseTime=" .. baseTime)
    RefreshPiggyIconBadge()
end

--- 领取结果回调（由 Client.lua HandlePiggyBankResult 调用）
function M.OnPiggyBankResult(success, newBaseTime, collected)
    piggyCollecting_ = false
    if success then
        piggyBaseTime_ = newBaseTime
        local FloatingText = _G._floatingText
        if FloatingText then
            FloatingText.Show("领取 " .. Shared.FormatMoney(collected) .. " 金币！", { 255, 220, 100 })
        end
    else
        local FloatingText = _G._floatingText
        if FloatingText then
            FloatingText.Show("领取失败，时间不足", { 255, 80, 80 })
        end
    end
    RefreshPiggyDialog()
    RefreshPiggyIconBadge()
end

--- 每帧更新（由 ClientMenu.Update 调用）
function M.Update(dt)
    piggyUpdateTimer_ = piggyUpdateTimer_ + dt
    if piggyUpdateTimer_ >= 1.0 then
        piggyUpdateTimer_ = piggyUpdateTimer_ - 1.0
        if piggyDialog_ and piggyDialog_:IsVisible() then
            RefreshPiggyDialog()
        end
        RefreshPiggyIconBadge()
    end
end

return M
