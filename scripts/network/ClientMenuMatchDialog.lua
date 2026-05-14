-- ============================================================================
-- ClientMenuMatchDialog.lua - 匹配弹窗模块（从 ClientMenu.lua 提取）
-- 功能：匹配等待弹窗、状态更新、匹配成功通知
-- ============================================================================

local M = {}
local Config = require("game.Config")
local Shared = require("network.Shared")
local AudioManager = require("game.AudioManager")

-- 依赖注入（由 Init 设置）
local UI_
local getOnCancelMatch_    -- function() return ClientMenu.onCancelMatch end
local getSelectedRegion_   -- function() return selectedRegion_ end
local getSelectedCharacter_ -- function() return selectedCharacter_ end
local getSelectedDiffIdx_  -- function() return selectedDiffIdx_ end
local getAiFillEnabled_    -- function() return aiFillEnabled_ end

-- 弹窗引用
local matchDialog_ = nil

-- ============================================================================
-- 初始化
-- ============================================================================

function M.Init(deps)
    UI_                    = deps.UI
    getOnCancelMatch_      = deps.getOnCancelMatch
    getSelectedRegion_     = deps.getSelectedRegion
    getSelectedCharacter_  = deps.getSelectedCharacter
    getSelectedDiffIdx_    = deps.getSelectedDiffIdx
    getAiFillEnabled_      = deps.getAiFillEnabled
end

-- ============================================================================
-- 内部：创建弹窗 UI
-- ============================================================================

local function CreateMatchDialog()
    matchDialog_ = UI_.Panel {
        id = "matchDialog",
        position = "absolute",
        left = 0, top = 0,
        width = "100%", height = "100%",
        justifyContent = "center",
        alignItems = "center",
        backgroundColor = { 0, 0, 0, 140 },
        visible = false,
        children = {
            UI_.Panel {
                width = 320,
                paddingHorizontal = 28,
                paddingVertical = 24,
                backgroundColor = { 25, 28, 42, 245 },
                borderRadius = 14,
                borderWidth = 1,
                borderColor = { 80, 90, 140, 150 },
                alignItems = "center",
                gap = 14,
                children = {
                    UI_.Panel {
                        id = "matchEmoji",
                        width = 40, height = 40,
                    },
                    UI_.Label {
                        id = "matchTitle",
                        text = "正在匹配对手...",
                        fontSize = 18,
                        fontColor = { 200, 210, 240, 255 },
                    },
                    UI_.Label {
                        id = "matchPlayerCount",
                        text = "等待玩家加入...",
                        fontSize = 15,
                        fontColor = { 255, 210, 80, 255 },
                    },
                    -- 倒计时进度条
                    UI_.Panel {
                        width = 240, height = 6, flexShrink = 0,
                        backgroundColor = { 40, 45, 60, 200 },
                        borderRadius = 3,
                        overflow = "hidden",
                        children = {
                            UI_.Panel {
                                id = "matchProgressBar",
                                width = "0%", height = "100%",
                                backgroundColor = { 100, 180, 255, 255 },
                                borderRadius = 3,
                            },
                        },
                    },
                    UI_.Label {
                        id = "matchCountdown",
                        text = "",
                        fontSize = 12,
                        fontColor = { 140, 150, 180, 255 },
                    },
                    UI_.Label {
                        id = "matchInfo",
                        text = "",
                        fontSize = 12,
                        fontColor = { 130, 140, 170, 255 },
                    },
                    UI_.Panel { height = 4 },
                    UI_.Button {
                        id = "cancelMatchBtn",
                        text = "取消匹配",
                        height = 40,
                        width = 150,
                        fontSize = 14,
                        backgroundColor = { 60, 50, 50, 200 },
                        textColor = { 220, 180, 180, 255 },
                        borderRadius = 6,
                        onClick = function()
                            AudioManager.PlayClick()
                            local cb = getOnCancelMatch_ and getOnCancelMatch_()
                            if cb then cb() end
                        end,
                    },
                },
            },
        },
    }
    return matchDialog_
end

-- ============================================================================
-- 公共接口
-- ============================================================================

function M.ShowMatchDialog()
    if not matchDialog_ then
        CreateMatchDialog()
        if _G._uiRoot then
            _G._uiRoot:AddChild(matchDialog_)
        end
    end
    -- 重置弹窗内容
    if _G._uiRoot then
        local title = _G._uiRoot:FindById("matchTitle")
        if title then title:SetText("正在匹配对手...") end
        local count = _G._uiRoot:FindById("matchPlayerCount")
        if count then count:SetText("等待玩家加入...") end
        local countdown = _G._uiRoot:FindById("matchCountdown")
        if countdown then countdown:SetText("") end
        local info = _G._uiRoot:FindById("matchInfo")
        if info then info:SetText("") end
        local bar = _G._uiRoot:FindById("matchProgressBar")
        if bar then bar:SetStyle({ width = "0%", backgroundColor = { 100, 180, 255, 255 } }) end
        local cancelBtn = _G._uiRoot:FindById("cancelMatchBtn")
        if cancelBtn then cancelBtn:SetVisible(true) end
    end
    matchDialog_:SetVisible(true)
    M.UpdateMatchInfo()
end

function M.HideMatchDialog()
    if matchDialog_ then
        matchDialog_:SetVisible(false)
    end
end

function M.UpdateMatchInfo()
    local selectedRegion = getSelectedRegion_ and getSelectedRegion_()
    local selectedCharacter = getSelectedCharacter_ and getSelectedCharacter_()
    local selectedDiffIdx = getSelectedDiffIdx_ and getSelectedDiffIdx_()

    local regionName = selectedRegion and selectedRegion.name or "未选择"
    local charName = selectedCharacter and selectedCharacter.name or "未选择"
    local diffName = "未选择"
    local regionId = selectedRegion and selectedRegion.id or "oldtown"
    for _, r in ipairs(Config.REGIONS) do
        if r.id == regionId then
            local diff = r.difficulties and r.difficulties[selectedDiffIdx]
            if diff then diffName = diff.label end
            break
        end
    end

    if _G._uiRoot then
        local info = _G._uiRoot:FindById("matchInfo")
        if info then
            info:SetText(regionName .. " · " .. charName .. " · " .. diffName)
        end
    end
end

function M.UpdateMatchStatus(playerCount, maxPlayers, elapsed, timeout)
    if not _G._uiRoot then return end

    local aiFillEnabled = getAiFillEnabled_ and getAiFillEnabled_()

    -- 更新人数
    local countLabel = _G._uiRoot:FindById("matchPlayerCount")
    if countLabel then
        countLabel:SetText("已找到 " .. playerCount .. "/" .. maxPlayers .. " 位玩家")
    end

    -- 更新倒计时
    local remaining = math.max(0, timeout - elapsed)
    local countdownLabel = _G._uiRoot:FindById("matchCountdown")
    if countdownLabel then
        if aiFillEnabled then
            if remaining > 0 then
                countdownLabel:SetText(remaining .. "秒后自动开始（AI补位）")
            else
                countdownLabel:SetText("即将开始...")
            end
        else
            countdownLabel:SetText("等待真人玩家加入...")
        end
    end

    -- 更新进度条
    local progressBar = _G._uiRoot:FindById("matchProgressBar")
    if progressBar then
        if aiFillEnabled then
            local pct = math.min(100, math.floor(elapsed / timeout * 100))
            progressBar:SetStyle({ width = pct .. "%" })
        else
            local pct = math.floor(playerCount / maxPlayers * 100)
            progressBar:SetStyle({ width = pct .. "%" })
        end
    end
end

function M.OnMatchFound(humanCount, aiCount)
    if not _G._uiRoot then return end

    local titleLabel = _G._uiRoot:FindById("matchTitle")
    if titleLabel then
        titleLabel:SetText("匹配成功!")
    end

    local countLabel = _G._uiRoot:FindById("matchPlayerCount")
    if countLabel then
        local text = humanCount .. " 位玩家"
        if aiCount > 0 then
            text = text .. " + " .. aiCount .. " AI"
        end
        countLabel:SetText(text)
    end

    local countdownLabel = _G._uiRoot:FindById("matchCountdown")
    if countdownLabel then
        countdownLabel:SetText("正在加载对局...")
    end

    local cancelBtn = _G._uiRoot:FindById("cancelMatchBtn")
    if cancelBtn then
        cancelBtn:SetVisible(false)
    end

    local progressBar = _G._uiRoot:FindById("matchProgressBar")
    if progressBar then
        progressBar:SetStyle({ width = "100%", backgroundColor = { 80, 200, 120, 255 } })
    end
end

return M
