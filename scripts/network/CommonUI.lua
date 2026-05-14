-- ============================================================================
-- CommonUI.lua - 跨页面复用的 UI 组件
-- ============================================================================

local CommonUI = {}
local AudioManager = require("game.AudioManager")

---@type any
local UI_ = nil

local COIN_ICON = "image/coin_icon_20260406085221.png"

--- 初始化（传入 UI 库引用）
function CommonUI.Init(uiLib)
    UI_ = uiLib
end

--- 创建金币显示面板（胶囊样式：金币图标 + 余额）
--- @param opts table|nil 选项
---   labelId:     string   余额 Label 的 id（用于 FindById 更新）
---   initialText: string   初始文字（默认 "0"）
---   onSettings:  function 设置按钮回调（nil 则不显示设置按钮）
--- @return any UI.Panel
function CommonUI.CreateGoldPanel(opts)
    opts = opts or {}
    local labelId = opts.labelId or "balanceLabel"
    local initialText = opts.initialText or "0"
    local onSettings = opts.onSettings

    local children = {
        -- 金币胶囊
        UI_.Panel {
            flexDirection = "row",
            alignItems = "center",
            gap = 6,
            backgroundColor = { 20, 18, 12, 180 },
            paddingHorizontal = 12,
            paddingVertical = 5,
            borderRadius = 16,
            borderWidth = 1,
            borderColor = { 160, 130, 60, 120 },
            children = {
                UI_.Panel { width = 20, height = 20, backgroundImage = COIN_ICON, backgroundFit = "contain" },
                UI_.Label {
                    id = labelId,
                    text = initialText,
                    fontSize = 15,
                    fontColor = { 255, 220, 140, 255 },
                    fontWeight = "bold",
                },
            },
        },
    }

    if onSettings then
        table.insert(children, UI_.Button {
            text = "设置",
            height = 30,
            paddingHorizontal = 12,
            fontSize = 13,
            backgroundColor = { 40, 40, 55, 180 },
            textColor = { 200, 200, 220, 255 },
            borderRadius = 16,
            borderWidth = 1,
            borderColor = { 100, 100, 130, 120 },
            onClick = function()
                AudioManager.PlayClick()
                onSettings()
            end,
        })
    end

    return UI_.Panel {
        flexDirection = "row",
        alignItems = "center",
        gap = 8,
        children = children,
    }
end

return CommonUI
