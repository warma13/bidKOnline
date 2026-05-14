-- ============================================================================
-- ClientWarehouseUpgrade.lua - 仓库升级弹窗 UI + 结果处理
-- 从 ClientWarehouse.lua 提取，依赖注入模式
-- ============================================================================

local Config = require("game.Config")
local Shared = require("network.Shared")

local M = {}

-- 注入的依赖（通过 Init 设置）
local UI_               -- UI 库引用
local getLevel_         -- function(): number
local setLevel_         -- function(level)
local getRows_          -- function(): number
local setRows_          -- function(rows)
local getCOLS_          -- function(): number
local getBalance_       -- function(): number
local getConnection_    -- function(): connection|nil
local getPanel_         -- function(): panel|nil
local setBalance_       -- function(gold)
local onBalanceChanged_ -- function(): callback|nil
local renderGrid_       -- function()
local updateToolbar_    -- function()

--- 初始化模块，注入依赖
---@param deps table
function M.Init(deps)
    UI_               = deps.UI
    getLevel_         = deps.getLevel
    setLevel_         = deps.setLevel
    getRows_          = deps.getRows
    setRows_          = deps.setRows
    getCOLS_          = deps.getCOLS
    getBalance_       = deps.getBalance
    getConnection_    = deps.getConnection
    getPanel_         = deps.getPanel
    setBalance_       = deps.setBalance
    onBalanceChanged_ = deps.onBalanceChanged
    renderGrid_       = deps.renderGrid
    updateToolbar_    = deps.updateToolbar
end

-- ============================================================================
-- 升级弹窗
-- ============================================================================

local upgradePopup_ = nil
local upgradeTipLabel_ = nil

local function hideUpgradePopup()
    if upgradePopup_ then
        upgradePopup_:SetVisible(false)
        upgradePopup_:Remove()
        upgradePopup_ = nil
    end
end

function M.ShowUpgradePopup()
    local warehouseLevel = getLevel_()
    if warehouseLevel >= Config.WAREHOUSE_UPGRADE.MAX_LEVEL then return end

    local cost = Config.GetWarehouseUpgradeCost(warehouseLevel)
    if not cost then return end

    local COLS = getCOLS_()
    local currentBalance = getBalance_()
    local curRows = Config.GetWarehouseRows(warehouseLevel)
    local nextRows = Config.GetWarehouseRows(warehouseLevel + 1)
    local curCapacity = curRows * COLS
    local nextCapacity = nextRows * COLS
    local addRows = nextRows - curRows
    local canAfford = currentBalance >= cost

    upgradeTipLabel_ = UI_.Label {
        text = "",
        fontSize = 11,
        fontColor = { 255, 90, 80, 255 },
        textAlign = "center",
        width = "100%",
        visible = false,
    }

    local card = UI_.Panel {
        width = 300,
        backgroundColor = { 30, 34, 44, 250 },
        borderRadius = 0,
        borderWidth = 1,
        borderColor = { 80, 160, 100, 200 },
        padding = { 20, 16 },
        flexDirection = "column",
        gap = 10,
        alignItems = "center",
        children = {
            UI_.Label {
                text = "仓库升级",
                fontSize = 16,
                fontColor = { 100, 220, 130, 255 },
                fontWeight = "bold",
                textAlign = "center",
                width = "100%",
            },
            UI_.Panel {
                width = "100%", height = 1,
                backgroundColor = { 60, 65, 80, 200 },
            },
            -- 当前等级
            UI_.Panel {
                width = "100%",
                flexDirection = "row",
                justifyContent = "space-between",
                children = {
                    UI_.Label { text = "当前等级", fontSize = 12, fontColor = { 160, 165, 180, 220 } },
                    UI_.Label {
                        text = "Lv." .. warehouseLevel,
                        fontSize = 12, fontColor = { 255, 220, 100, 255 }, fontWeight = "bold",
                    },
                },
            },
            -- 升级后
            UI_.Panel {
                width = "100%",
                flexDirection = "row",
                justifyContent = "space-between",
                children = {
                    UI_.Label { text = "升级后", fontSize = 12, fontColor = { 160, 165, 180, 220 } },
                    UI_.Label {
                        text = "Lv." .. (warehouseLevel + 1),
                        fontSize = 12, fontColor = { 100, 220, 130, 255 }, fontWeight = "bold",
                    },
                },
            },
            -- 容量变化
            UI_.Panel {
                width = "100%",
                flexDirection = "row",
                justifyContent = "space-between",
                children = {
                    UI_.Label { text = "容量", fontSize = 12, fontColor = { 160, 165, 180, 220 } },
                    UI_.Label {
                        text = curCapacity .. " → " .. nextCapacity .. " (+" .. (addRows * COLS) .. "格)",
                        fontSize = 12, fontColor = { 200, 210, 230, 255 },
                    },
                },
            },
            UI_.Panel {
                width = "100%", height = 1,
                backgroundColor = { 60, 65, 80, 200 },
            },
            -- 费用
            UI_.Panel {
                flexDirection = "row",
                alignItems = "center",
                justifyContent = "center",
                gap = 4,
                children = {
                    UI_.Label { text = "费用:", fontSize = 13, fontColor = { 180, 185, 200, 220 } },
                    UI_.Panel { width = 16, height = 16, backgroundImage = "image/coin_icon_20260406085221.png", backgroundFit = "contain" },
                    UI_.Label {
                        text = Shared.FormatMoney(cost),
                        fontSize = 15, fontColor = { 255, 220, 100, 255 }, fontWeight = "bold",
                    },
                },
            },
            -- 当前余额
            UI_.Panel {
                flexDirection = "row",
                alignItems = "center",
                justifyContent = "center",
                gap = 4,
                children = {
                    UI_.Label { text = "余额:", fontSize = 12, fontColor = { 140, 145, 160, 200 } },
                    UI_.Panel { width = 14, height = 14, backgroundImage = "image/coin_icon_20260406085221.png", backgroundFit = "contain" },
                    UI_.Label {
                        text = Shared.FormatMoney(currentBalance),
                        fontSize = 13, fontWeight = "bold",
                        fontColor = currentBalance >= cost
                            and { 100, 220, 130, 255 }
                            or  { 255, 90, 80, 255 },
                    },
                },
            },
            UI_.Panel {
                width = "100%", height = 1,
                backgroundColor = { 60, 65, 80, 200 },
            },
            -- 提示文本（初始隐藏）
            upgradeTipLabel_,
            -- 按钮
            UI_.Panel {
                width = "100%",
                flexDirection = "row",
                justifyContent = "center",
                gap = 12,
                children = {
                    UI_.Button {
                        text = "取消",
                        width = 80, height = 34,
                        fontSize = 13,
                        backgroundColor = { 55, 60, 72, 220 },
                        fontColor = { 180, 185, 200, 255 },
                        borderRadius = 0,
                        borderWidth = 1,
                        borderColor = { 80, 85, 100, 160 },
                        onClick = function() hideUpgradePopup() end,
                    },
                    UI_.Button {
                        text = "确认升级",
                        width = 110, height = 34,
                        fontSize = 13, fontWeight = "bold",
                        backgroundColor = canAfford
                            and { 50, 140, 70, 240 }
                            or  { 60, 65, 75, 200 },
                        fontColor = canAfford
                            and { 255, 255, 255, 255 }
                            or  { 100, 105, 120, 180 },
                        borderRadius = 0,
                        borderWidth = 1,
                        borderColor = canAfford
                            and { 80, 200, 100, 200 }
                            or  { 70, 75, 90, 140 },
                        onClick = function()
                            if not canAfford then
                                upgradeTipLabel_:SetText("金币不足，还需 " .. Shared.FormatMoney(cost - currentBalance))
                                upgradeTipLabel_:SetVisible(true)
                                return
                            end
                            local conn = getConnection_()
                            if not conn then return end
                            conn:SendRemoteEvent(Config.EVENTS.WAREHOUSE_UPGRADE, true)
                            hideUpgradePopup()
                            print("[Warehouse] Sending upgrade request")
                        end,
                    },
                },
            },
        },
    }

    hideUpgradePopup()

    upgradePopup_ = UI_.Panel {
        position = "absolute",
        left = 0, top = 0, right = 0, bottom = 0,
        backgroundColor = { 0, 0, 0, 160 },
        justifyContent = "center",
        alignItems = "center",
        visible = true,
        onClick = function() hideUpgradePopup() end,
        children = {
            UI_.Panel {
                onClick = function() end, -- 阻止穿透
                children = { card },
            },
        },
    }

    local panel = getPanel_()
    if panel then
        panel:AddChild(upgradePopup_)
    end
end

-- ============================================================================
-- 升级结果处理
-- ============================================================================

function M.HandleUpgradeResult(eventType, eventData)
    local success = eventData["Success"]:GetBool()
    local level = eventData["Level"]:GetInt()
    local gold = eventData["Gold"]:GetInt()

    if success then
        setLevel_(level)
        setRows_(Config.GetWarehouseRows(level))

        -- 通知余额变化
        setBalance_(gold)
        local cb = onBalanceChanged_()
        if cb then cb(gold) end

        local cost = eventData["Cost"]:GetInt()
        print("[Warehouse] Upgraded to Lv." .. level .. ", cost ¥" .. Shared.FormatMoney(cost) .. ", balance ¥" .. Shared.FormatMoney(gold))

        renderGrid_()
        updateToolbar_()
    else
        local reason = eventData["Reason"]:GetString()
        if reason == "already_max" then
            print("[Warehouse] Already max level")
        elseif reason == "not_enough_gold" then
            local costNeeded = eventData["Cost"]:GetInt()
            print("[Warehouse] Not enough gold. Need " .. Shared.FormatMoney(costNeeded) .. ", have " .. Shared.FormatMoney(gold))
        end

        -- 更新余额（服务端返回的最新值）
        setBalance_(gold)
        updateToolbar_()
    end
end

return M
