-- ============================================================================
-- ClientWarehouseSell.lua - 仓库出售确认弹窗 + 结果处理
-- 从 ClientWarehouse.lua 提取，依赖注入模式
-- ============================================================================

local Config = require("game.Config")
local Shared = require("network.Shared")

local M = {}

-- 注入的依赖（通过 Init 设置）
local UI_                -- UI 库引用
local getConnection_     -- function(): connection|nil
local getPanel_          -- function(): panel|nil
local getSelectedInfo_   -- function(): count, value, indices
local getSelectedItems_  -- function(): table
local setSelectedItems_  -- function(t)
local setSelectMode_     -- function(b)
local getWarehouseItems_ -- function(): table
local setWarehouseItems_ -- function(t)
local setBalance_        -- function(gold)
local onBalanceChanged_  -- function(): callback|nil
local renderGrid_        -- function()
local updateToolbar_     -- function()

--- 初始化模块，注入依赖
---@param deps table
function M.Init(deps)
    UI_                = deps.UI
    getConnection_     = deps.getConnection
    getPanel_          = deps.getPanel
    getSelectedInfo_   = deps.getSelectedInfo
    getSelectedItems_  = deps.getSelectedItems
    setSelectedItems_  = deps.setSelectedItems
    setSelectMode_     = deps.setSelectMode
    getWarehouseItems_ = deps.getWarehouseItems
    setWarehouseItems_ = deps.setWarehouseItems
    setBalance_        = deps.setBalance
    onBalanceChanged_  = deps.onBalanceChanged
    renderGrid_        = deps.renderGrid
    updateToolbar_     = deps.updateToolbar
end

-- ============================================================================
-- 出售确认弹窗
-- ============================================================================

local sellConfirmPopup_ = nil

local function hideSellConfirm()
    if sellConfirmPopup_ then
        sellConfirmPopup_:SetVisible(false)
        sellConfirmPopup_:Remove()
        sellConfirmPopup_ = nil
    end
end

local function doSell()
    local conn = getConnection_()
    if not conn then return end
    local count, value, indices = getSelectedInfo_()
    if count <= 0 then return end

    local data = VariantMap()
    data["IndicesJson"] = Variant(Shared.Encode(indices))
    conn:SendRemoteEvent(Config.EVENTS.WAREHOUSE_SELL, true, data)
    print("[Warehouse] Sending sell request: " .. count .. " items, value ¥" .. Shared.FormatMoney(value))

    hideSellConfirm()
end

local function showSellConfirm()
    local count, value = getSelectedInfo_()
    if count <= 0 then return end

    local confirmBtn = UI_.Button {
        text = "确认出售",
        width = 110, height = 34,
        fontSize = 13,
        fontWeight = "bold",
        backgroundColor = { 180, 50, 50, 240 },
        fontColor = { 255, 255, 255, 255 },
        borderRadius = 0,
        borderWidth = 1,
        borderColor = { 220, 80, 80, 200 },
        onClick = function()
            doSell()
        end,
    }

    local cancelBtn = UI_.Button {
        text = "取消",
        width = 80, height = 34,
        fontSize = 13,
        backgroundColor = { 55, 60, 72, 220 },
        fontColor = { 180, 185, 200, 255 },
        borderRadius = 0,
        borderWidth = 1,
        borderColor = { 80, 85, 100, 160 },
        onClick = function()
            hideSellConfirm()
        end,
    }

    local card = UI_.Panel {
        width = 280,
        backgroundColor = { 30, 34, 44, 250 },
        borderRadius = 0,
        borderWidth = 1,
        borderColor = { 180, 80, 80, 200 },
        padding = { 20, 16 },
        flexDirection = "column",
        gap = 10,
        alignItems = "center",
        children = {
            UI_.Label {
                text = "确认出售",
                fontSize = 16,
                fontColor = { 255, 100, 100, 255 },
                fontWeight = "bold",
                textAlign = "center",
                width = "100%",
            },
            UI_.Panel {
                width = "100%", height = 1,
                backgroundColor = { 60, 65, 80, 200 },
            },
            UI_.Label {
                text = "确定要出售选中的 " .. count .. " 件物品吗？",
                fontSize = 13,
                fontColor = { 200, 205, 215, 255 },
                textAlign = "center",
                width = "100%",
            },
            UI_.Panel {
                flexDirection = "row",
                alignItems = "center",
                justifyContent = "center",
                gap = 4,
                children = {
                    UI_.Label {
                        text = "可获得 ¥",
                        fontSize = 13,
                        fontColor = { 180, 185, 200, 220 },
                    },
                    UI_.Label {
                        text = Shared.FormatMoney(value),
                        fontSize = 15,
                        fontColor = { 255, 220, 100, 255 },
                        fontWeight = "bold",
                    },
                },
            },
            UI_.Panel {
                width = "100%", height = 1,
                backgroundColor = { 60, 65, 80, 200 },
            },
            UI_.Panel {
                width = "100%",
                flexDirection = "row",
                justifyContent = "center",
                gap = 12,
                children = { cancelBtn, confirmBtn },
            },
        },
    }

    hideSellConfirm()

    sellConfirmPopup_ = UI_.Panel {
        position = "absolute",
        left = 0, top = 0, right = 0, bottom = 0,
        backgroundColor = { 0, 0, 0, 160 },
        justifyContent = "center",
        alignItems = "center",
        visible = true,
        onClick = function()
            hideSellConfirm()
        end,
        children = {
            UI_.Panel {
                onClick = function() end, -- 阻止点击穿透
                children = { card },
            },
        },
    }

    local panel = getPanel_()
    if panel then
        panel:AddChild(sellConfirmPopup_)
    end
end

--- 批量出售选中物品（弹出确认弹窗）
function M.SellSelected()
    local count = 0
    for _ in pairs(getSelectedItems_()) do count = count + 1 end
    if count <= 0 then return end
    showSellConfirm()
end

--- 出售结果处理
function M.HandleSellResult(eventType, eventData)
    local gold = eventData["Gold"]:GetInt()
    local soldCount = eventData["SoldCount"]:GetInt()
    local addedValue = eventData["AddedValue"]:GetInt()

    -- 从本地列表中移除已出售的物品
    local soldJson = eventData["SoldJson"]:GetString()
    local soldIndices = Shared.Decode(soldJson)
    if soldIndices then
        local removeSet = {}
        for _, idx in ipairs(soldIndices) do
            removeSet[idx] = true
        end
        local newItems = {}
        local items = getWarehouseItems_()
        for i, item in ipairs(items) do
            if not removeSet[i] then
                newItems[#newItems + 1] = item
            end
        end
        setWarehouseItems_(newItems)
    end

    -- 清空选中
    setSelectedItems_({})
    setSelectMode_(false)

    -- 通知余额变化
    setBalance_(gold)
    local cb = onBalanceChanged_()
    if cb then cb(gold) end

    renderGrid_()
    updateToolbar_()
    print("[Warehouse] Sold " .. soldCount .. " items, +¥" .. Shared.FormatMoney(addedValue) .. ", balance: ¥" .. Shared.FormatMoney(gold))
end

return M
