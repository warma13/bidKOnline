-- ============================================================================
-- game/InfoHUD.lua - 常驻 HUD（右上角用户ID + 左下角版本号）
-- ============================================================================
---@diagnostic disable: undefined-global

local UI = require("urhox-libs/UI")

local InfoHUD = {}

local VERSION = "v1.0.152"

local hudRoot_ = nil
local userIdLabel_ = nil

-- ============================================================================
-- 创建 HUD
-- ============================================================================

function InfoHUD.CreateHUD()
    local myUserId = lobby and lobby:GetMyUserId() or 0
    local userId = myUserId ~= 0 and tostring(myUserId) or "Guest"

    hudRoot_ = UI.Panel {
        position = "absolute",
        left = 0, top = 0,
        width = "100%", height = "100%",
        pointerEvents = "none",
        children = {
            -- 右上角：用户ID
            UI.Panel {
                position = "absolute",
                right = 8, top = 6,
                backgroundColor = { 0, 0, 0, 100 },
                borderRadius = 0,
                paddingHorizontal = 8, paddingVertical = 3,
                children = {
                    UI.Label {
                        id = "infoHudUserIdLabel",
                        text = userId,
                        fontSize = 10, fontColor = { 180, 185, 200, 180 },
                    },
                },
            },
            -- 左下角：版本号
            UI.Panel {
                position = "absolute",
                left = 8, bottom = 6,
                backgroundColor = { 0, 0, 0, 100 },
                borderRadius = 0,
                paddingHorizontal = 8, paddingVertical = 3,
                children = {
                    UI.Label {
                        text = VERSION,
                        fontSize = 10, fontColor = { 180, 185, 200, 180 },
                    },
                },
            },
        },
    }
    userIdLabel_ = hudRoot_:FindById("infoHudUserIdLabel")
    return hudRoot_
end

-- ============================================================================
-- 刷新用户ID（lobby 延迟可用时调用）
-- ============================================================================

function InfoHUD.RefreshUserId()
    local myUserId = lobby and lobby:GetMyUserId() or 0
    local userId = myUserId ~= 0 and tostring(myUserId) or "Guest"
    if userIdLabel_ then
        userIdLabel_:SetText(userId)
    end
end

-- 直接设置用户ID（服务端下发时调用）
function InfoHUD.SetUserId(userId)
    if userIdLabel_ and userId and userId ~= "" then
        userIdLabel_:SetText(userId)
    end
end

return InfoHUD
