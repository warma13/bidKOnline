-- ============================================================================
-- ClientNickname.lua - 首次进入的起名界面
-- ============================================================================

local ClientNickname = {}
local Config = require("game.Config")

---@type any
local nicknameScreen_ = nil
---@type any
local nicknameLabel_ = nil
---@type any
local startBtn_ = nil

local currentNickname_ = ""
local serverConnection_ = nil
local UI_ = nil
local submitting_ = false

-- 回调：昵称确认完成，进入大厅
ClientNickname.onConfirmed = nil

-- ============================================================================
-- 随机生成三段式昵称（纯客户端）
-- ============================================================================

local function RandomNickname()
    local pool = Config.NICKNAME_POOL
    local adj = pool.adjectives[math.random(1, #pool.adjectives)]
    local mod = pool.modifiers[math.random(1, #pool.modifiers)]
    local title = pool.titles[math.random(1, #pool.titles)]
    return adj .. mod .. title
end

-- ============================================================================
-- UI 创建
-- ============================================================================

function ClientNickname.CreateScreen(UI)
    UI_ = UI

    nicknameScreen_ = UI.Panel {
        id = "nicknameScreen",
        width = "100%",
        height = "100%",
        position = "absolute",
        visible = false,
        -- 背景图用主页背景
        backgroundImage = "image/main_hall_bg.jpg",
        backgroundFit = "cover",
        justifyContent = "center",
        alignItems = "center",
        children = {
            -- 中央卡片
            UI.Panel {
                width = 420,
                height = 220,
                backgroundColor = { 20, 20, 30, 230 },
                borderRadius = 12,
                borderWidth = 1,
                borderColor = { 180, 160, 120, 180 },
                flexDirection = "column",
                justifyContent = "center",
                alignItems = "center",
                gap = 20,
                paddingLeft = 30, paddingRight = 30,
                paddingTop = 24, paddingBottom = 24,
                children = {
                    -- 标题
                    UI.Label {
                        text = "取个名号",
                        fontSize = 22,
                        fontColor = { 220, 200, 160, 255 },
                    },
                    -- 昵称行：昵称 + 骰子按钮
                    UI.Panel {
                        flexDirection = "row",
                        alignItems = "center",
                        gap = 12,
                        children = {
                            -- 昵称显示框
                            UI.Panel {
                                width = 280,
                                height = 44,
                                backgroundColor = { 40, 38, 50, 255 },
                                borderRadius = 8,
                                borderWidth = 1,
                                borderColor = { 120, 110, 90, 180 },
                                justifyContent = "center",
                                alignItems = "center",
                                children = {
                                    UI.Label {
                                        id = "nicknameDisplay",
                                        text = "",
                                        fontSize = 20,
                                        fontColor = { 255, 240, 200, 255 },
                                    },
                                },
                            },
                            -- 骰子按钮
                            UI.Button {
                                id = "nicknameDiceBtn",
                                text = "🎲",
                                width = 44,
                                height = 44,
                                fontSize = 22,
                                onClick = function()
                                    currentNickname_ = RandomNickname()
                                    if nicknameLabel_ then
                                        nicknameLabel_:SetText(currentNickname_)
                                    end
                                end,
                            },
                        },
                    },
                    -- 开始游戏按钮
                    UI.Button {
                        id = "nicknameStartBtn",
                        text = "开始游戏",
                        variant = "primary",
                        width = 200,
                        height = 46,
                        fontSize = 18,
                        onClick = function()
                            ClientNickname.OnStartGame()
                        end,
                    },
                },
            },
        },
    }

    return nicknameScreen_
end

-- ============================================================================
-- 显示 / 隐藏
-- ============================================================================

function ClientNickname.Show(connection)
    serverConnection_ = connection
    if nicknameScreen_ then
        nicknameScreen_:SetVisible(true)
    end
    -- 查找子控件引用
    if nicknameScreen_ then
        nicknameLabel_ = nicknameScreen_:FindById("nicknameDisplay")
        startBtn_ = nicknameScreen_:FindById("nicknameStartBtn")
    end
    -- 初始随机一个昵称
    currentNickname_ = RandomNickname()
    if nicknameLabel_ then
        nicknameLabel_:SetText(currentNickname_)
    end
end

function ClientNickname.Hide()
    if nicknameScreen_ then
        nicknameScreen_:SetVisible(false)
    end
end

-- ============================================================================
-- 点击"开始游戏"
-- ============================================================================

function ClientNickname.OnStartGame()
    if not serverConnection_ then return end
    if currentNickname_ == "" then return end
    if submitting_ then return end

    -- 标记提交中，防重复点击
    submitting_ = true
    if startBtn_ then
        startBtn_:SetText("确认中...")
    end

    -- 发送给服务端查重+保存
    local data = VariantMap()
    data["Nickname"] = Variant(currentNickname_)
    serverConnection_:SendRemoteEvent(Config.EVENTS.SET_NICKNAME, true, data)
end

-- ============================================================================
-- 收到服务端确认
-- ============================================================================

function ClientNickname.HandleResult(eventType, eventData)
    local nickname = eventData["Nickname"]:GetString()
    local success = eventData["Success"]:GetBool()

    if success and nickname ~= "" then
        currentNickname_ = nickname
        -- 更新显示（可能被服务端加了数字后缀）
        if nicknameLabel_ then
            nicknameLabel_:SetText(nickname)
        end
        -- 隐藏起名界面，进入大厅
        ClientNickname.Hide()
        if ClientNickname.onConfirmed then
            ClientNickname.onConfirmed(nickname)
        end
    else
        -- 失败，恢复按钮
        submitting_ = false
        if startBtn_ then
            startBtn_:SetText("开始游戏")
        end
    end
end

return ClientNickname
