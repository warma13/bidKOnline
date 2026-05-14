-- ============================================================================
-- MatchQueue.lua - 匹配队列管理
-- 按 "region:difficulty" 维护等待队列，超时后用 AI 填充空位
-- ============================================================================

local Config = require("game.Config")

local MatchQueue = {}

-- ============================================================================
-- 内部状态
-- ============================================================================

-- queues_[queueKey] = { players = { {connKey, connection, userId, gold, character}, ... }, elapsed = 0 }
local queues_ = {}

-- connKey → queueKey 反查（用于取消匹配）
local connToQueue_ = {}

-- ============================================================================
-- 队列键
-- ============================================================================

local function MakeKey(region, difficulty)
    return region .. ":" .. difficulty
end

-- ============================================================================
-- 加入队列
-- ============================================================================

---@param connKey string
---@param connection userdata
---@param userId number|nil
---@param gold number
---@param region string
---@param difficulty string
---@param character string
---@param nickname string|nil
---@param aiFill boolean|nil 是否允许AI补位（默认true）
---@return boolean added
function MatchQueue.Enqueue(connKey, connection, userId, gold, region, difficulty, character, nickname, aiFill)
    -- 如果已在某队列中，先移出
    if connToQueue_[connKey] then
        MatchQueue.Remove(connKey)
    end

    local key = MakeKey(region, difficulty)
    if not queues_[key] then
        queues_[key] = {
            region = region,
            difficulty = difficulty,
            players = {},
            elapsed = 0,
            statusTimer = 0,
            aiFill = true,  -- 默认允许AI补位
        }
    end

    local q = queues_[key]

    -- 任意一个玩家开启AI补位，则整个队列允许AI补位
    -- 只有所有玩家都关闭时才不补位
    if aiFill == false then
        -- 检查是否所有玩家都关闭了AI补位
        local anyAiFill = false
        for _, p in ipairs(q.players) do
            if p.aiFill ~= false then
                anyAiFill = true
                break
            end
        end
        if not anyAiFill then
            q.aiFill = false
        end
    else
        q.aiFill = true
    end

    q.players[#q.players + 1] = {
        connKey = connKey,
        connection = connection,
        userId = userId,
        gold = gold,
        character = character,
        nickname = nickname or "",
        aiFill = aiFill ~= false,
    }
    connToQueue_[connKey] = key

    print("[MatchQueue] Player " .. connKey .. " enqueued → " .. key
        .. " (" .. #q.players .. "/" .. Config.MAX_PLAYERS .. ", aiFill=" .. tostring(q.aiFill) .. ")")

    return true
end

-- ============================================================================
-- 从队列中移除某玩家
-- ============================================================================

---@param connKey string
---@return boolean removed
function MatchQueue.Remove(connKey)
    local key = connToQueue_[connKey]
    if not key then return false end

    local q = queues_[key]
    if q then
        for i, p in ipairs(q.players) do
            if p.connKey == connKey then
                table.remove(q.players, i)
                break
            end
        end
        -- 队列空了就销毁
        if #q.players == 0 then
            queues_[key] = nil
        end
    end

    connToQueue_[connKey] = nil
    print("[MatchQueue] Player " .. connKey .. " removed from queue")
    return true
end

-- ============================================================================
-- 检查玩家是否正在排队
-- ============================================================================

function MatchQueue.IsQueued(connKey)
    return connToQueue_[connKey] ~= nil
end

-- ============================================================================
-- 更新（每帧调用），返回就绪的匹配列表
-- ============================================================================

---@param dt number
---@return table[] readyMatches  { {region, difficulty, players={...}} , ... }
function MatchQueue.Update(dt)
    local readyMatches = {}

    for key, q in pairs(queues_) do
        q.elapsed = q.elapsed + dt
        q.statusTimer = q.statusTimer + dt

        -- 检查是否满员
        local isFull = #q.players >= Config.MAX_PLAYERS

        -- 检查是否超时（仅在允许AI补位时才触发超时）
        local isTimeout = q.aiFill and q.elapsed >= Config.MATCH_TIMEOUT

        if isFull or isTimeout then
            -- 提取该队列为一个匹配结果
            local match = {
                region = q.region,
                difficulty = q.difficulty,
                players = q.players,
                filledWithAI = not isFull and q.aiFill,  -- 超时且允许AI补位
            }
            readyMatches[#readyMatches + 1] = match

            -- 清理反查
            for _, p in ipairs(q.players) do
                connToQueue_[p.connKey] = nil
            end

            -- 销毁队列
            queues_[key] = nil

            if isFull then
                print("[MatchQueue] Queue " .. key .. " FULL → match ready (" .. #match.players .. " humans)")
            else
                print("[MatchQueue] Queue " .. key .. " TIMEOUT → match ready (" .. #match.players .. " humans, filling AI)")
            end
        end
    end

    return readyMatches
end

-- ============================================================================
-- 获取需要推送状态的队列列表（用于定期推送 MatchStatus）
-- ============================================================================

---@return table[] statusUpdates  { {queueKey, region, difficulty, count, maxPlayers, elapsed, players={...}} , ... }
function MatchQueue.GetStatusUpdates()
    local updates = {}
    for key, q in pairs(queues_) do
        if q.statusTimer >= Config.MATCH_STATUS_INTERVAL then
            q.statusTimer = q.statusTimer - Config.MATCH_STATUS_INTERVAL

            updates[#updates + 1] = {
                queueKey = key,
                region = q.region,
                difficulty = q.difficulty,
                count = #q.players,
                maxPlayers = Config.MAX_PLAYERS,
                elapsed = q.elapsed,
                players = q.players,
            }
        end
    end
    return updates
end

-- ============================================================================
-- 清理断线玩家（供 Server.lua 在断线时调用）
-- ============================================================================

function MatchQueue.CleanupConnection(connKey)
    return MatchQueue.Remove(connKey)
end

return MatchQueue
