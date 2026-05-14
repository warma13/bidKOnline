-- ============================================================================
-- ServerLeaderboard.lua - 富豪榜：财富值更新 & 排行榜查询
-- 从 Server.lua 提取，依赖注入模式
-- ============================================================================

local Shared = require("network.Shared")

local M = {}

-- 注入的依赖
local EVENTS_
local ConnKey_
local connectionInfo_

--- 初始化模块，注入依赖
---@param deps table { EVENTS, ConnKey, connectionInfo }
function M.Init(deps)
    EVENTS_ = deps.EVENTS
    ConnKey_ = deps.ConnKey
    connectionInfo_ = deps.connectionInfo
end

--- 重新计算并更新某玩家的财富值（wealth = gold + 仓库物品总价值）
--- 写入 iscores.wealth，供 GetRankList 排序
function M.UpdateWealth(userId)
    if not userId then return end
    serverCloud:BatchGet(userId)
        :Key("gold")
        :Key("warehouse")
        :Fetch({
            ok = function(scores, iscores)
                local gold = iscores.gold or 0
                local warehouseValue = 0
                if scores.warehouse then
                    local items = Shared.Decode(scores.warehouse)
                    if items then
                        for _, item in ipairs(items) do
                            warehouseValue = warehouseValue + (item.price or 0)
                        end
                    end
                end
                local wealth = gold + warehouseValue
                serverCloud:SetInt(userId, "wealth", wealth, {
                    ok = function()
                        print("[Server] Wealth updated for " .. tostring(userId) .. ": " .. wealth .. " (gold=" .. gold .. " + warehouse=" .. warehouseValue .. ")")
                    end,
                    error = function(c, r)
                        print("[Server] Wealth update error: " .. tostring(r))
                    end,
                })
            end,
            error = function(c, r)
                print("[Server] Wealth calc error: " .. tostring(r))
            end,
        })
end

--- 客户端请求排行榜数据
function M.HandleGetLeaderboard(eventType, eventData)
    local connection = eventData["Connection"]:GetPtr("Connection")
    local key = ConnKey_(connection)
    local info = connectionInfo_[key]
    local userId = info and info.userId or nil

    -- 分页参数：Offset 从 1 开始，每页 PAGE_SIZE 条
    local PAGE_SIZE = 20
    local offset = eventData["Offset"]:GetInt()
    if offset < 1 then offset = 1 end
    local isFirstPage = (offset == 1)

    -- 获取排行榜
    serverCloud:GetRankList("wealth", offset, PAGE_SIZE, {
        ok = function(rankList)
            -- 收集所有上榜 userId，批量查昵称
            local userIds = {}
            local wealthMap = {}
            for _, item in ipairs(rankList) do
                local uid = item.userId
                userIds[#userIds + 1] = uid
                wealthMap[tostring(uid)] = item.iscore.wealth or 0
            end

            if #userIds == 0 then
                -- 空榜
                local data = VariantMap()
                data["RankJson"] = Variant("[]")
                data["Offset"] = Variant(offset)
                data["HasMore"] = Variant(false)
                data["MyRank"] = Variant(0)
                data["MyWealth"] = Variant(0)
                connection:SendRemoteEvent(EVENTS_.LEADERBOARD_DATA, true, data)
                return
            end

            -- 用 GetUserNickname 批量查询 TapTap 昵称
            GetUserNickname({
                userIds = userIds,
                onSuccess = function(nicknames)
                    local nickMap = {}
                    for _, nk in ipairs(nicknames) do
                        nickMap[tostring(nk.userId)] = nk.nickname or ""
                    end

                    local rankData = {}
                    for i, uid in ipairs(userIds) do
                        local nick = nickMap[tostring(uid)] or ""
                        if nick == "" then
                            nick = "用户" .. tostring(uid)
                        end
                        rankData[#rankData + 1] = {
                            rank = offset + i - 1,
                            nickname = nick,
                            wealth = wealthMap[tostring(uid)] or 0,
                        }
                    end

                    local data = VariantMap()
                    data["RankJson"] = Variant(Shared.Encode(rankData))
                    data["Offset"] = Variant(offset)
                    data["HasMore"] = Variant(#userIds >= PAGE_SIZE)

                    -- 仅首页查询自己的排名
                    if isFirstPage and userId then
                        serverCloud:GetUserRank(userId, "wealth", {
                            ok = function(rank, score)
                                data["MyRank"] = Variant(rank or 0)
                                data["MyWealth"] = Variant(score or 0)
                                connection:SendRemoteEvent(EVENTS_.LEADERBOARD_DATA, true, data)
                            end,
                            error = function()
                                data["MyRank"] = Variant(0)
                                data["MyWealth"] = Variant(0)
                                connection:SendRemoteEvent(EVENTS_.LEADERBOARD_DATA, true, data)
                            end,
                        })
                    else
                        data["MyRank"] = Variant(-1)
                        data["MyWealth"] = Variant(0)
                        connection:SendRemoteEvent(EVENTS_.LEADERBOARD_DATA, true, data)
                    end
                end,
                onError = function()
                    -- 查昵称失败，用 "用户+ID" 兜底
                    local rankData = {}
                    for i, uid in ipairs(userIds) do
                        rankData[#rankData + 1] = {
                            rank = offset + i - 1,
                            nickname = "用户" .. tostring(uid),
                            wealth = wealthMap[tostring(uid)] or 0,
                        }
                    end
                    local data = VariantMap()
                    data["RankJson"] = Variant(Shared.Encode(rankData))
                    data["Offset"] = Variant(offset)
                    data["HasMore"] = Variant(#userIds >= PAGE_SIZE)
                    data["MyRank"] = Variant(isFirstPage and 0 or -1)
                    data["MyWealth"] = Variant(0)
                    connection:SendRemoteEvent(EVENTS_.LEADERBOARD_DATA, true, data)
                end,
            })
        end,
        error = function(c, r)
            print("[Server] GetRankList error: " .. tostring(r))
            local data = VariantMap()
            data["RankJson"] = Variant("[]")
            data["Offset"] = Variant(offset)
            data["HasMore"] = Variant(false)
            data["MyRank"] = Variant(isFirstPage and 0 or -1)
            data["MyWealth"] = Variant(0)
            connection:SendRemoteEvent(EVENTS_.LEADERBOARD_DATA, true, data)
        end,
    })
end

return M
