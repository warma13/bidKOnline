-- ============================================================================
-- ClientGameAnimations.lua - 信息流消息 + 弹出动画系统
-- 从 ClientGame.lua 提取的独立模块
-- ============================================================================

local M = {}

-- ── 依赖（通过 Init 注入）──────────────────────────────
local UI = nil
local gamePanel_ = nil

-- ── 消息日志 ──────────────────────────────────────────
local messages_ = {}
local MAX_MESSAGES = 30

-- ── 热路径 UI 缓存 ──────────────────────────────────
local _animWidgets = {}     -- card, avatar, icon, title, text, centerColumn
local _messageList = nil
local _messageScroll = nil
local _msgRenderedCount = 0

-- ── 动画状态 ──────────────────────────────────────────
local animQueue_ = {}
local animState_ = "idle"
local animTimer_ = 0
local animCurrent_ = nil
local animOverlay_ = nil

-- ── 动画时间参数 ──────────────────────────────────────
local ANIM_SCALE_IN  = 0.35
local ANIM_HOLD      = 0.6
local ANIM_MOVE_OUT  = 0.3

-- ── 消息样式 ──────────────────────────────────────────
local MSG_CARD_BG = { 25, 30, 45, 180 }
local MSG_CARD_BORDER = { 45, 55, 75, 140 }
local MSG_STYLES = {
    normal = { color = { 170, 180, 210, 255 }, prefix = "", bg = MSG_CARD_BG },
    system = { color = { 255, 220, 100, 255 }, prefix = "", bg = MSG_CARD_BG },
    public = { color = { 140, 210, 255, 255 }, prefix = "\xF0\x9F\x93\x8B ", bg = MSG_CARD_BG },
    skill  = { color = { 255, 180, 100, 255 }, prefix = "\xF0\x9F\x94\xAE ", bg = MSG_CARD_BG },
}

-- ── 预分配动画 style 表（消除每帧临时表创建）──────────
local _animCardStyle = {
    width = 0, height = 0, left = 0, top = 0,
    paddingHorizontal = 0, paddingVertical = 0,
    gap = 0, borderRadius = 0, borderWidth = 0,
    backgroundColor = { 0, 0, 0, 0 },
}
local _animAvatarStyle = { width = 0, height = 0, borderRadius = 0 }
local _animIconStyle = { fontSize = 0 }
local _animTitleStyle = { fontSize = 0 }
local _animTextStyle = { fontSize = 0 }

-- ============================================================================
-- 初始化
-- ============================================================================

--- 初始化模块（由 ClientGame 调用）
--- @param deps table { UI, gamePanel }
function M.Init(deps)
    UI = deps.UI
    gamePanel_ = deps.gamePanel
end

--- 缓存动画浮层内部控件引用
function M.CacheAnimWidgets(overlay)
    animOverlay_ = overlay
    if not animOverlay_ then return end
    _animWidgets.card = animOverlay_:FindById("animCard")
    _animWidgets.avatar = animOverlay_:FindById("animAvatar")
    _animWidgets.icon = animOverlay_:FindById("animIcon")
    _animWidgets.title = animOverlay_:FindById("animTitle")
    _animWidgets.text = animOverlay_:FindById("animText")
end

--- 缓存消息列表 + centerColumn 引用
function M.CacheMessageWidgets()
    if not gamePanel_ then return end
    _messageList = gamePanel_:FindById("messageList")
    _messageScroll = gamePanel_:FindById("infoFeedScroll")
    _animWidgets.centerColumn = gamePanel_:FindById("centerColumn")
end

-- ============================================================================
-- 动画浮层 UI 创建
-- ============================================================================

function M.CreateAnimOverlay()
    return UI.Panel {
        id = "animOverlay",
        position = "absolute",
        left = "50%", top = "50%",
        width = 0, height = 0,
        visible = false,
        children = {
            UI.Panel {
                id = "animCard",
                position = "absolute",
                width = 320, height = 72,
                backgroundColor = { 25, 35, 65, 240 },
                borderRadius = 8,
                borderWidth = 2,
                borderColor = { 100, 160, 255, 200 },
                flexDirection = "row",
                alignItems = "center",
                paddingHorizontal = 10,
                paddingVertical = 8,
                gap = 10,
                children = {
                    UI.Panel {
                        id = "animAvatar",
                        width = 44, height = 44, flexShrink = 0,
                        borderRadius = 6,
                        backgroundColor = { 40, 50, 80, 200 },
                        justifyContent = "center", alignItems = "center",
                        children = {
                            UI.Label {
                                id = "animIcon",
                                text = "\xF0\x9F\x93\x8B",
                                fontSize = 20,
                            },
                        },
                    },
                    UI.Panel {
                        flexGrow = 1, flexShrink = 1,
                        flexDirection = "column",
                        gap = 2,
                        children = {
                            UI.Label {
                                id = "animTitle",
                                text = "",
                                fontSize = 12,
                                fontColor = { 200, 210, 240, 255 },
                            },
                            UI.Label {
                                id = "animText",
                                text = "",
                                fontSize = 12,
                                fontColor = { 220, 230, 255, 255 },
                                whiteSpace = "normal",
                                width = "100%",
                            },
                        },
                    },
                },
            },
        },
    }
end

-- ============================================================================
-- 消息列表
-- ============================================================================

--- 创建单条消息 UI 控件
local function CreateMessageWidget(msg)
    local style = MSG_STYLES[msg.msgType] or MSG_STYLES.normal
    local hasCard = msg.avatar ~= "" or msg.title ~= ""

    if hasCard then
        local avatarPanel = nil
        if msg.avatar ~= "" then
            avatarPanel = UI.Panel {
                width = 36, height = 36, flexShrink = 0,
                backgroundImage = msg.avatar,
                backgroundFit = "cover",
                borderRadius = 0,
            }
        else
            avatarPanel = UI.Panel {
                width = 36, height = 36, flexShrink = 0,
                backgroundColor = { 35, 40, 55, 120 },
                borderRadius = 0,
                justifyContent = "center", alignItems = "center",
                children = {
                    UI.Label {
                        text = style.prefix ~= "" and style.prefix or "\xF0\x9F\x93\x8B",
                        fontSize = 16,
                    },
                },
            }
        end

        local rightChildren = {}
        if msg.title ~= "" then
            table.insert(rightChildren, UI.Label {
                text = msg.title,
                fontSize = 11,
                fontColor = { 220, 225, 240, 255 },
                width = "100%",
            })
        end
        table.insert(rightChildren, UI.Label {
            text = msg.text,
            fontSize = 11,
            fontColor = { 180, 185, 200, 220 },
            whiteSpace = "normal",
            width = "100%",
        })

        return UI.Panel {
            width = "100%",
            flexDirection = "row",
            gap = 8,
            padding = 6,
            backgroundColor = { 25, 30, 45, 180 },
            borderRadius = 0,
            alignItems = "center",
            children = {
                avatarPanel,
                UI.Panel {
                    flexGrow = 1, flexShrink = 1,
                    flexDirection = "column",
                    gap = 2,
                    children = rightChildren,
                },
            },
        }
    else
        return UI.Panel {
            width = "100%",
            backgroundColor = { 25, 30, 45, 180 },
            borderRadius = 0,
            paddingHorizontal = 6,
            paddingVertical = 2,
            children = {
                UI.Label {
                    text = style.prefix .. msg.text,
                    fontSize = 11,
                    fontColor = { 180, 185, 200, 220 },
                    whiteSpace = "normal",
                    width = "100%",
                },
            },
        }
    end
end

function M.UpdateMessageList()
    local list = _messageList
    if not list then return end

    local total = #messages_

    if total > _msgRenderedCount then
        for i = _msgRenderedCount + 1, total do
            list:AddChild(CreateMessageWidget(messages_[i]))
        end
        _msgRenderedCount = total
    else
        list:ClearChildren()
        for i = 1, total do
            list:AddChild(CreateMessageWidget(messages_[i]))
        end
        _msgRenderedCount = total
    end

    local scroll = _messageScroll
    if scroll and scroll.ScrollToEnd then
        scroll:ScrollToEnd()
    end
end

function M.AddMessage(text, msgType, title, avatar)
    msgType = msgType or "normal"
    table.insert(messages_, { text = text, msgType = msgType, title = title or "", avatar = avatar or "" })
    if #messages_ > MAX_MESSAGES then
        table.remove(messages_, 1)
    end
    M.UpdateMessageList()
end

-- ============================================================================
-- 缓动函数
-- ============================================================================

local function EaseOutBack(t)
    local c1 = 1.70158
    local c3 = c1 + 1
    return 1 + c3 * math.pow(t - 1, 3) + c1 * math.pow(t - 1, 2)
end

local function EaseInQuad(t)
    return t * t
end

-- ============================================================================
-- 动画变换
-- ============================================================================

local function UpdateAnimTransform(progress)
    if not animOverlay_ then return end
    local card = _animWidgets.card
    if not card then return end

    local centerCol = _animWidgets.centerColumn
    local centerLayout = centerCol and centerCol:GetAbsoluteLayout()
    local cardW = (centerLayout and centerLayout.w > 0) and math.floor(centerLayout.w) or 320
    local cardH = 72

    local style = animCurrent_ and (MSG_STYLES[animCurrent_.msgType] or MSG_STYLES.normal) or MSG_STYLES.normal
    local bgR, bgG, bgB = style.bg[1], style.bg[2], style.bg[3]

    local function ApplyScale(scale, left, top, alpha)
        local w = math.floor(cardW * scale)
        local h = math.floor(cardH * scale)
        _animCardStyle.width = w; _animCardStyle.height = h
        _animCardStyle.left = left; _animCardStyle.top = top
        _animCardStyle.paddingHorizontal = math.max(2, math.floor(10 * scale))
        _animCardStyle.paddingVertical = math.max(2, math.floor(8 * scale))
        _animCardStyle.gap = math.max(2, math.floor(10 * scale))
        _animCardStyle.borderRadius = math.max(2, math.floor(8 * scale))
        _animCardStyle.borderWidth = math.max(1, math.floor(2 * scale))
        _animCardStyle.backgroundColor[1] = bgR; _animCardStyle.backgroundColor[2] = bgG
        _animCardStyle.backgroundColor[3] = bgB; _animCardStyle.backgroundColor[4] = alpha
        card:SetStyle(_animCardStyle)

        local avatarPanel = _animWidgets.avatar
        if avatarPanel then
            local aSize = math.max(8, math.floor(44 * scale))
            _animAvatarStyle.width = aSize; _animAvatarStyle.height = aSize
            _animAvatarStyle.borderRadius = math.max(2, math.floor(6 * scale))
            avatarPanel:SetStyle(_animAvatarStyle)
        end

        local icon = _animWidgets.icon
        if icon then
            _animIconStyle.fontSize = math.max(8, math.floor(20 * scale))
            icon:SetStyle(_animIconStyle)
        end

        local titleLabel = _animWidgets.title
        if titleLabel then
            _animTitleStyle.fontSize = math.max(6, math.floor(12 * scale))
            titleLabel:SetStyle(_animTitleStyle)
        end

        local textLabel = _animWidgets.text
        if textLabel then
            _animTextStyle.fontSize = math.max(6, math.floor(12 * scale))
            textLabel:SetStyle(_animTextStyle)
        end
    end

    if animState_ == "scale_in" then
        local t = EaseOutBack(math.min(progress / ANIM_SCALE_IN, 1.0))
        local scale = 0.5 + 0.5 * t
        local w = math.floor(cardW * scale)
        local h = math.floor(cardH * scale)
        local alpha = math.floor(math.min(t * 1.5, 1.0) * 240)
        ApplyScale(scale, -math.floor(w / 2), -math.floor(h / 2), alpha)

    elseif animState_ == "hold" then
        ApplyScale(1.0, -math.floor(cardW / 2), -math.floor(cardH / 2), 240)

    elseif animState_ == "move_out" then
        local t = EaseInQuad(math.min(progress / ANIM_MOVE_OUT, 1.0))
        local scale = 1.0 - 0.5 * t
        local w = math.floor(cardW * scale)
        local h = math.floor(cardH * scale)

        local targetX = -math.floor(cardW * 0.6)
        local targetY = -math.floor(cardH * 2.5)
        local cx = math.floor(targetX * t) - math.floor(w / 2)
        local cy = math.floor(targetY * t) - math.floor(h / 2)

        local alpha = math.floor((1.0 - t) * 240)
        ApplyScale(scale, cx, cy, alpha)
    end
end

-- ============================================================================
-- 动画队列
-- ============================================================================

local function StartNextAnim()
    if #animQueue_ == 0 then
        animState_ = "idle"
        animCurrent_ = nil
        return
    end

    animCurrent_ = table.remove(animQueue_, 1)
    animState_ = "scale_in"
    animTimer_ = 0

    if not animOverlay_ then
        M.AddMessage(animCurrent_.text, animCurrent_.msgType)
        animState_ = "idle"
        animCurrent_ = nil
        StartNextAnim()
        return
    end

    local style = MSG_STYLES[animCurrent_.msgType] or MSG_STYLES.normal
    local avatarPanel = animOverlay_:FindById("animAvatar")
    local icon = animOverlay_:FindById("animIcon")
    local titleLabel = animOverlay_:FindById("animTitle")
    local textLabel = animOverlay_:FindById("animText")
    local card = animOverlay_:FindById("animCard")

    if avatarPanel and icon then
        if animCurrent_.avatar and animCurrent_.avatar ~= "" then
            avatarPanel:SetStyle({ backgroundImage = animCurrent_.avatar, backgroundScaleMode = "cover" })
            icon:SetText("")
        else
            avatarPanel:SetStyle({ backgroundImage = "" })
            if animCurrent_.msgType == "public" then
                icon:SetText("\xF0\x9F\x93\x8B")
            elseif animCurrent_.msgType == "skill" then
                icon:SetText("\xF0\x9F\x94\xAE")
            else
                icon:SetText("\xF0\x9F\x93\xA2")
            end
        end
    end

    if titleLabel then
        titleLabel:SetText(animCurrent_.title or "")
    end

    if textLabel then
        textLabel:SetText(animCurrent_.text)
        textLabel:SetFontColor(style.color)
    end

    if card then
        card:SetStyle({
            backgroundColor = { style.bg[1], style.bg[2], style.bg[3], 240 },
            borderColor = { style.bg[1] + 30, style.bg[2] + 30, style.bg[3] + 30, 200 },
        })
    end

    animOverlay_:SetVisible(true)
    UpdateAnimTransform(0)
end

function M.QueueAnimMessage(text, msgType, title, avatar)
    table.insert(animQueue_, { text = text, msgType = msgType or "normal", title = title or "", avatar = avatar or "" })
    if animState_ == "idle" then
        StartNextAnim()
    end
end

-- ============================================================================
-- 每帧更新
-- ============================================================================

function M.Update(dt)
    if animState_ == "idle" then return end

    animTimer_ = animTimer_ + dt
    UpdateAnimTransform(animTimer_)

    if animState_ == "scale_in" and animTimer_ >= ANIM_SCALE_IN then
        animState_ = "hold"
        animTimer_ = 0
    elseif animState_ == "hold" and animTimer_ >= ANIM_HOLD then
        animState_ = "move_out"
        animTimer_ = 0
    elseif animState_ == "move_out" and animTimer_ >= ANIM_MOVE_OUT then
        if animOverlay_ then
            animOverlay_:SetVisible(false)
        end
        if animCurrent_ then
            M.AddMessage(animCurrent_.text, animCurrent_.msgType, animCurrent_.title, animCurrent_.avatar)
        end
        animState_ = "idle"
        animCurrent_ = nil
        StartNextAnim()
    end
end

-- ============================================================================
-- 状态重置
-- ============================================================================

function M.Reset()
    messages_ = {}
    _msgRenderedCount = 0
    animQueue_ = {}
    animState_ = "idle"
    animCurrent_ = nil
    animTimer_ = 0
end

--- 获取当前消息数组引用（供结算等外部模块清空用）
function M.GetMessages()
    return messages_
end

--- 直接设置消息数组（供结算重置用）
function M.ClearMessages()
    messages_ = {}
    _msgRenderedCount = 0
    animQueue_ = {}
    animState_ = "idle"
    animCurrent_ = nil
    M.UpdateMessageList()
end

return M
