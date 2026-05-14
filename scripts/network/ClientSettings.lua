-- ============================================================================
-- ClientSettings.lua - 设置弹窗（音量控制 + 兑换码入口）
-- ============================================================================

local ClientSettings = {}
local AudioManager = require("game.AudioManager")
local Config = require("game.Config")

---@type any
local UI_ = nil
---@type any
local overlay_ = nil
local isVisible_ = false

-- 控件引用
local musicSlider_ = nil
local sfxSlider_ = nil
local musicValueLabel_ = nil
local sfxValueLabel_ = nil
local redeemInput_ = nil

-- ============================================================================
-- 创建界面
-- ============================================================================

function ClientSettings.CreateOverlay(UI)
    UI_ = UI

    overlay_ = UI.Panel {
        id = "settingsOverlay",
        width = "100%",
        height = "100%",
        position = "absolute",
        visible = false,
        backgroundColor = { 0, 0, 0, 160 },
        justifyContent = "center",
        alignItems = "center",
        onClick = function()
            ClientSettings.Hide()
        end,
        children = {
            -- 主面板
            UI.Panel {
                width = 380,
                backgroundColor = { 25, 22, 35, 245 },
                borderRadius = 14,
                borderWidth = 1,
                borderColor = { 180, 160, 120, 200 },
                flexDirection = "column",
                overflow = "hidden",
                onClick = function() end,  -- 阻止穿透关闭
                children = {
                    -- 标题栏
                    UI.Panel {
                        height = 48,
                        backgroundColor = { 40, 35, 55, 255 },
                        flexDirection = "row",
                        justifyContent = "center",
                        alignItems = "center",
                        children = {
                            UI.Label {
                                text = "设置",
                                fontSize = 20,
                                fontColor = { 255, 220, 140, 255 },
                            },
                            UI.Panel {
                                position = "absolute",
                                right = 8, top = 6,
                                children = {
                                    UI.Button {
                                        text = "✕",
                                        width = 36, height = 36,
                                        fontSize = 18,
                                        backgroundColor = { 0, 0, 0, 0 },
                                        textColor = { 180, 180, 180, 255 },
                                        onClick = function()
                                            ClientSettings.Hide()
                                        end,
                                    },
                                },
                            },
                        },
                    },
                    -- 内容区
                    UI.Panel {
                        padding = 20,
                        flexDirection = "column",
                        gap = 20,
                        children = {
                            -- 音乐音量
                            CreateVolumeRow(UI, "音乐", "musicSlider", "musicValueLabel",
                                AudioManager.GetMusicVolume(),
                                function(value)
                                    AudioManager.SetMusicVolume(value)
                                    if musicValueLabel_ then
                                        musicValueLabel_:SetText(tostring(math.floor(value)))
                                    end
                                end
                            ),
                            -- 音效音量
                            CreateVolumeRow(UI, "音效", "sfxSlider", "sfxValueLabel",
                                AudioManager.GetSFXVolume(),
                                function(value)
                                    AudioManager.SetSFXVolume(value)
                                    if sfxValueLabel_ then
                                        sfxValueLabel_:SetText(tostring(math.floor(value)))
                                    end
                                end
                            ),
                            -- 分隔线
                            UI.Panel {
                                width = "100%", height = 1,
                                backgroundColor = { 80, 70, 60, 120 },
                            },
                            -- 兑换码
                            CreateRedeemRow(UI),
                        },
                    },
                },
            },
        },
    }

    return overlay_
end

-- ============================================================================
-- 音量行
-- ============================================================================

function CreateVolumeRow(UI, label, sliderId, labelId, initValue, onChange)
    local valueLabel = UI.Label {
        id = labelId,
        text = tostring(math.floor(initValue)),
        fontSize = 14,
        fontColor = { 255, 220, 100, 255 },
        width = 32,
        textAlign = "right",
    }

    if sliderId == "musicSlider" then
        musicValueLabel_ = valueLabel
    else
        sfxValueLabel_ = valueLabel
    end

    local slider = UI.Slider {
        id = sliderId,
        value = initValue,
        min = 0,
        max = 100,
        flexGrow = 1,
        onChange = function(self, value)
            onChange(value)
        end,
    }

    if sliderId == "musicSlider" then
        musicSlider_ = slider
    else
        sfxSlider_ = slider
    end

    return UI.Panel {
        width = "100%",
        flexDirection = "row",
        alignItems = "center",
        gap = 12,
        children = {
            UI.Label {
                text = label,
                fontSize = 15,
                fontColor = { 200, 200, 210, 255 },
                width = 40,
            },
            slider,
            valueLabel,
        },
    }
end

-- ============================================================================
-- 兑换码行
-- ============================================================================

function CreateRedeemRow(UI)
    redeemInput_ = UI.TextField {
        width = "100%",
        height = 38,
        placeholder = "请输入兑换码",
        fontSize = 15,
        borderRadius = 6,
    }

    return UI.Panel {
        width = "100%",
        flexDirection = "column",
        gap = 10,
        children = {
            UI.Label {
                text = "兑换码",
                fontSize = 15,
                fontColor = { 200, 200, 210, 255 },
            },
            UI.Panel {
                width = "100%",
                flexDirection = "row",
                gap = 8,
                children = {
                    UI.Panel {
                        flexGrow = 1, flexShrink = 1,
                        children = { redeemInput_ },
                    },
                    UI.Button {
                        text = "兑换",
                        width = 70, height = 38,
                        fontSize = 15,
                        backgroundColor = { 180, 200, 40, 230 },
                        textColor = { 30, 30, 30, 255 },
                        borderRadius = 6,
                        onClick = function()
                            AudioManager.PlayClick()
                            local code = redeemInput_:GetValue()
                            if code == "" then return end
                            ClientSettings.SendRedeemCode(code)
                            redeemInput_:Clear()
                        end,
                    },
                },
            },
        },
    }
end

-- ============================================================================
-- 显示 / 隐藏
-- ============================================================================

function ClientSettings.Show()
    if overlay_ then
        -- 刷新滑块到当前音量
        if musicSlider_ then
            musicSlider_:SetValue(AudioManager.GetMusicVolume())
        end
        if sfxSlider_ then
            sfxSlider_:SetValue(AudioManager.GetSFXVolume())
        end
        if musicValueLabel_ then
            musicValueLabel_:SetText(tostring(AudioManager.GetMusicVolume()))
        end
        if sfxValueLabel_ then
            sfxValueLabel_:SetText(tostring(AudioManager.GetSFXVolume()))
        end
        overlay_:SetVisible(true)
    end
    isVisible_ = true
end

function ClientSettings.Hide()
    if overlay_ then
        overlay_:SetVisible(false)
    end
    isVisible_ = false
end

function ClientSettings.IsVisible()
    return isVisible_
end

-- ============================================================================
-- 兑换码发送（复用 ClientMenu 的逻辑）
-- ============================================================================

function ClientSettings.SendRedeemCode(code)
    local conn = network:GetServerConnection()
    if conn then
        local data = VariantMap()
        data["Code"] = Variant(code)
        conn:SendRemoteEvent(Config.EVENTS.REDEEM_CODE, true, data)
        print("[ClientSettings] Sent redeem code: " .. code)
    end
end

return ClientSettings
