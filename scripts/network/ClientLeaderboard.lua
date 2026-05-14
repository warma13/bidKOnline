-- ============================================================================
-- ClientLeaderboard.lua - 富豪榜弹窗界面（分页加载）
-- ============================================================================

local ClientLeaderboard = {}
local Config = require("game.Config")
local Shared = require("network.Shared")

---@type any
local UI_ = nil
---@type any
local overlay_ = nil
---@type any
local listContainer_ = nil
---@type any
local myRankLabel_ = nil
---@type any
local loadingLabel_ = nil
---@type any
local loadMorePanel_ = nil

local serverConnection_ = nil
local isVisible_ = false

-- 分页状态
local currentOffset_ = 1
local isLoading_ = false
local hasMore_ = false

-- 排名奖牌颜色
local RANK_COLORS = {
    [1] = { 255, 215, 0, 255 },    -- 金
    [2] = { 192, 192, 192, 255 },  -- 银
    [3] = { 205, 127, 50, 255 },   -- 铜
}

-- 已加载的行数（用于交替背景色）
local loadedRowCount_ = 0

-- ============================================================================
-- 创建界面
-- ============================================================================

function ClientLeaderboard.CreateOverlay(UI)
    UI_ = UI

    overlay_ = UI.Panel {
        id = "leaderboardOverlay",
        width = "100%",
        height = "100%",
        position = "absolute",
        visible = false,
        backgroundColor = { 0, 0, 0, 160 },
        justifyContent = "center",
        alignItems = "center",
        onClick = function()
            ClientLeaderboard.Hide()
        end,
        children = {
            -- 主面板
            UI.Panel {
                width = 440,
                height = 520,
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
                        height = 52,
                        backgroundColor = { 40, 35, 55, 255 },
                        flexDirection = "row",
                        justifyContent = "center",
                        alignItems = "center",
                        paddingLeft = 16, paddingRight = 16,
                        children = {
                            UI.Label {
                                text = "富豪榜",
                                fontSize = 22,
                                fontColor = { 255, 220, 140, 255 },
                            },
                            -- 关闭按钮
                            UI.Panel {
                                position = "absolute",
                                right = 8, top = 8,
                                children = {
                                    UI.Button {
                                        text = "✕",
                                        width = 36, height = 36,
                                        fontSize = 18,
                                        backgroundColor = { 0, 0, 0, 0 },
                                        textColor = { 180, 180, 180, 255 },
                                        onClick = function()
                                            ClientLeaderboard.Hide()
                                        end,
                                    },
                                },
                            },
                        },
                    },
                    -- 表头
                    UI.Panel {
                        height = 36,
                        backgroundColor = { 35, 30, 50, 255 },
                        flexDirection = "row",
                        alignItems = "center",
                        paddingLeft = 16, paddingRight = 16,
                        children = {
                            UI.Label { text = "排名  名号", fontSize = 13, fontColor = { 160, 150, 130, 255 }, flexGrow = 1 },
                            UI.Label { text = "总资产", fontSize = 13, fontColor = { 160, 150, 130, 255 }, width = 90, textAlign = "right" },
                        },
                    },
                    -- 加载提示
                    UI.Panel {
                        id = "lbLoading",
                        height = 40,
                        justifyContent = "center",
                        alignItems = "center",
                        children = {
                            UI.Label {
                                id = "lbLoadingText",
                                text = "加载中...",
                                fontSize = 14,
                                fontColor = { 140, 140, 140, 255 },
                            },
                        },
                    },
                    -- 排行列表容器（ScrollView）
                    UI.ScrollView {
                        id = "lbListScroll",
                        flexGrow = 1,
                        flexShrink = 1,
                        width = "100%",
                        children = {
                            UI.Panel {
                                id = "lbListContainer",
                                width = "100%",
                                flexDirection = "column",
                            },
                        },
                    },
                    -- 底部：我的排名
                    UI.Panel {
                        height = 48,
                        backgroundColor = { 35, 30, 50, 255 },
                        borderTopWidth = 1,
                        borderColor = { 80, 70, 60, 180 },
                        flexDirection = "row",
                        alignItems = "center",
                        paddingLeft = 16, paddingRight = 16,
                        children = {
                            UI.Label {
                                id = "lbMyRank",
                                text = "我的排名: -",
                                fontSize = 14,
                                fontColor = { 220, 200, 160, 255 },
                                flexGrow = 1,
                            },
                            UI.Label {
                                id = "lbMyWealth",
                                text = "",
                                fontSize = 14,
                                fontColor = { 255, 220, 100, 255 },
                                textAlign = "right",
                            },
                        },
                    },
                },
            },
        },
    }

    return overlay_
end

-- ============================================================================
-- 请求排行榜数据（带 offset）
-- ============================================================================

local function RequestLeaderboard(offset)
    if not serverConnection_ then return end
    isLoading_ = true
    local data = VariantMap()
    data["Offset"] = Variant(offset)
    serverConnection_:SendRemoteEvent(Config.EVENTS.GET_LEADERBOARD, true, data)
end

-- ============================================================================
-- 创建 "加载更多" 按钮
-- ============================================================================

local function CreateLoadMorePanel()
    if not UI_ then return nil end
    return UI_.Panel {
        id = "lbLoadMore",
        height = 44,
        justifyContent = "center",
        alignItems = "center",
        cursor = "pointer",
        onClick = function()
            if not isLoading_ and hasMore_ then
                RequestLeaderboard(currentOffset_)
                -- 更新按钮文字为加载中
                if loadMorePanel_ then
                    local label = loadMorePanel_:FindById("lbLoadMoreText")
                    if label then label:SetText("加载中...") end
                end
            end
        end,
        children = {
            UI_.Label {
                id = "lbLoadMoreText",
                text = "加载更多",
                fontSize = 14,
                fontColor = { 180, 170, 140, 255 },
            },
        },
    }
end

-- ============================================================================
-- 显示 / 隐藏
-- ============================================================================

function ClientLeaderboard.Show(connection)
    serverConnection_ = connection
    if overlay_ then
        overlay_:SetVisible(true)
    end
    isVisible_ = true

    -- 查找控件引用
    if overlay_ then
        listContainer_ = overlay_:FindById("lbListContainer")
        myRankLabel_ = overlay_:FindById("lbMyRank")
        loadingLabel_ = overlay_:FindById("lbLoading")
    end

    -- 重置分页状态
    currentOffset_ = 1
    hasMore_ = false
    isLoading_ = false
    loadedRowCount_ = 0
    loadMorePanel_ = nil

    -- 清空旧数据
    if listContainer_ then
        listContainer_:RemoveAllChildren()
    end
    -- 显示加载
    if loadingLabel_ then
        loadingLabel_:SetVisible(true)
        loadingLabel_:SetStyle({ height = 40 })
    end

    -- 请求第一页
    RequestLeaderboard(1)
end

function ClientLeaderboard.Hide()
    if overlay_ then
        overlay_:SetVisible(false)
    end
    isVisible_ = false
end

function ClientLeaderboard.IsVisible()
    return isVisible_
end

-- ============================================================================
-- 格式化财富数值
-- ============================================================================

local function FormatWealth(wealth)
    if wealth >= 10000 then
        return string.format("%.1f万", wealth / 10000)
    else
        return tostring(wealth)
    end
end

-- ============================================================================
-- 创建一行排名条目
-- ============================================================================

local function CreateRankRow(rank, nickname, wealth, rowIndex)
    local isTop3 = rank <= 3
    local rankText = tostring(rank)
    local wealthText = FormatWealth(wealth)

    local rowBg = (rowIndex % 2 == 0)
        and { 30, 28, 42, 255 }
        or { 25, 22, 35, 0 }

    return UI_.Panel {
        height = 42,
        flexDirection = "row",
        alignItems = "center",
        paddingLeft = 16, paddingRight = 16,
        backgroundColor = rowBg,
        children = {
            -- 排名 + 昵称
            UI_.Label {
                text = (isTop3 and (rank == 1 and "🥇 " or rank == 2 and "🥈 " or "🥉 ") or (rankText .. "  ")) .. nickname,
                fontSize = 15,
                fontColor = isTop3 and { 255, 240, 200, 255 } or { 210, 210, 210, 255 },
                flexGrow = 1,
                flexShrink = 1,
            },
            -- 财富
            UI_.Label {
                text = wealthText,
                fontSize = 15,
                fontColor = { 255, 220, 100, 255 },
                width = 90,
                textAlign = "right",
            },
        },
    }
end

-- ============================================================================
-- 接收排行榜数据
-- ============================================================================

function ClientLeaderboard.HandleData(eventType, eventData)
    local rankJson = eventData["RankJson"]:GetString()
    local myRank = eventData["MyRank"]:GetInt()
    local myWealth = eventData["MyWealth"]:GetInt()
    local offset = eventData["Offset"]:GetInt()
    local serverHasMore = eventData["HasMore"]:GetBool()

    isLoading_ = false
    hasMore_ = serverHasMore

    -- 隐藏首次加载提示
    if loadingLabel_ then
        loadingLabel_:SetVisible(false)
        loadingLabel_:SetStyle({ height = 0 })
    end

    local rankList = Shared.Decode(rankJson) or {}

    if listContainer_ then
        -- 先移除旧的 "加载更多" 按钮（如果有）
        if loadMorePanel_ then
            listContainer_:RemoveChild(loadMorePanel_)
            loadMorePanel_ = nil
        end

        -- 首页且无数据
        if offset == 1 and #rankList == 0 then
            listContainer_:RemoveAllChildren()
            listContainer_:AddChild(UI_.Panel {
                height = 60,
                justifyContent = "center",
                alignItems = "center",
                children = {
                    UI_.Label {
                        text = "暂无数据",
                        fontSize = 14,
                        fontColor = { 120, 120, 120, 255 },
                    },
                },
            })
        else
            -- 追加新行
            for _, entry in ipairs(rankList) do
                loadedRowCount_ = loadedRowCount_ + 1
                local rank = entry.rank or loadedRowCount_
                local nickname = entry.nickname or "???"
                local wealth = entry.wealth or 0
                listContainer_:AddChild(CreateRankRow(rank, nickname, wealth, loadedRowCount_))
            end

            -- 更新下一页 offset
            currentOffset_ = offset + #rankList

            -- 如果还有更多，显示 "加载更多" 按钮
            if hasMore_ then
                loadMorePanel_ = CreateLoadMorePanel()
                listContainer_:AddChild(loadMorePanel_)
            end
        end
    end

    -- 更新我的排名（仅首页返回有效值，非首页 MyRank=-1 表示不更新）
    if myRank >= 0 then
        if myRankLabel_ then
            if myRank > 0 then
                myRankLabel_:SetText("我的排名: #" .. myRank)
            else
                myRankLabel_:SetText("我的排名: 未上榜")
            end
        end
        local myWealthLabel = overlay_ and overlay_:FindById("lbMyWealth")
        if myWealthLabel then
            if myRank > 0 then
                myWealthLabel:SetText(FormatWealth(myWealth))
            else
                myWealthLabel:SetText("")
            end
        end
    end
end

return ClientLeaderboard
