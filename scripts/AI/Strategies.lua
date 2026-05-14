-- ============================================================================
-- AI/Strategies.lua - AI 出价策略（多人版）
-- 从 bidK 移植，适配多房间架构
-- 意图判定 + 角色策略 + 数字风格化
-- 移除：ActiveSkill、BidBoostStacks、ValueBonus（多人版无此系统）
-- ============================================================================

local Config = require("game.Config")

local Strategies = {}

-- ============================================================================
-- 出价意图枚举
-- ============================================================================

Strategies.INTENT = {
    COMPETE     = "compete",
    RESIGN      = "resign",
    BLUFF       = "bluff",
    PUMP        = "pump",
    DESPERATION = "desperation",
}

local INTENT = Strategies.INTENT

-- ============================================================================
-- 弃权数字库
-- ============================================================================

local RESIGN_NUMBERS = {
    meme = { 886, 1314, 6666, 8888, 2333, 9999, 5555, 7777 },
    cute = { 520, 1314, 2333, 666, 888, 1024, 3344 },
    silent = { 0 },
}

local function pickResignNumber(style)
    local pool = RESIGN_NUMBERS[style] or RESIGN_NUMBERS.meme
    return pool[math.random(1, #pool)]
end

-- ============================================================================
-- 数字风格化（第三层）
-- ============================================================================

function Strategies.StylizeNumber(amount, style)
    if amount <= 0 then return 0 end

    if style == "round" then
        if amount >= 10000 then
            if math.random() < 0.7 then
                return math.floor(amount / 10000 + 0.5) * 10000
            else
                return math.floor(amount / 5000 + 0.5) * 5000
            end
        end
        return math.floor(amount / 1000 + 0.5) * 1000

    elseif style == "lucky" then
        local base = math.floor(amount / 1000) * 1000
        local choices = { base, base + 888, base - 112 }
        if amount >= 50000 and math.random() < 0.3 then
            local wan = math.floor(amount / 10000)
            local lucky = wan * 10000 + 8888
            if math.abs(lucky - amount) < amount * 0.15 then
                return lucky
            end
        end
        local best = base
        local bestDist = math.abs(base - amount)
        for _, c in ipairs(choices) do
            if c > 0 then
                local d = math.abs(c - amount)
                if d < bestDist then best = c; bestDist = d end
            end
        end
        return math.max(best, 0)

    else -- "precise"
        return math.floor(amount / 1000) * 1000
    end
end

-- ============================================================================
-- 第一层：意图判定
-- ============================================================================

--- 判定 AI 本轮的出价意图
---@param playerIdx number
---@param player table { personality, character, ... }
---@param round number
---@param estimate number
---@param pumpActive table
---@param expectedValue number
---@param roundBids table { [round] = { [playerIdx] = bid } }
---@return string intent
---@return table pumpActive
function Strategies.DecideIntent(playerIdx, player, round, estimate, pumpActive, expectedValue, roundBids)
    local p = player.personality
    if not p then return INTENT.COMPETE, pumpActive end

    local maxRounds = Config.GAME.MaxRounds
    local ev = expectedValue or 100000

    -- 弃权判定：估值远低于区域期望
    local valueRatio = estimate / ev
    if round >= 2 and valueRatio < p.resignThreshold then
        return INTENT.RESIGN, pumpActive
    end

    -- 观察前几轮出价
    if round >= 3 then
        local prevBids = roundBids[round - 1]
        if prevBids then
            local maxOtherBid = 0
            for idx, bid in pairs(prevBids) do
                if idx ~= playerIdx and bid > maxOtherBid then
                    maxOtherBid = bid
                end
            end
            if maxOtherBid > estimate * 1.2 and round < maxRounds then
                local resignChance = 0.30 - (round - 3) * 0.10
                if math.random() < math.max(resignChance, 0.10) then
                    return INTENT.RESIGN, pumpActive
                end
            end
        end
    end

    -- 孤注一掷（赌徒型最后一轮）
    if p.style == "gambler" and round >= maxRounds then
        if valueRatio > 0.5 then
            if math.random() < 0.5 then return INTENT.DESPERATION, pumpActive end
        end
    end

    -- 抬价判定
    if round <= 2 and p.pumpTendency > 0 then
        if math.random() < p.pumpTendency then
            pumpActive[playerIdx] = true
            return INTENT.PUMP, pumpActive
        end
    end
    if pumpActive[playerIdx] and round >= 3 then
        pumpActive[playerIdx] = nil
        if math.random() < 0.5 then
            return INTENT.RESIGN, pumpActive
        end
    end

    -- 恐吓判定
    if round <= 2 and p.bluffTendency > 0 then
        if math.random() < p.bluffTendency then
            return INTENT.BLUFF, pumpActive
        end
    end
    if round >= 3 and p.bluffTendency > 0 then
        if math.random() < p.bluffTendency * 0.3 then
            return INTENT.BLUFF, pumpActive
        end
    end

    return INTENT.COMPETE, pumpActive
end

-- ============================================================================
-- 倍率感知：估算最低获胜出价
-- ============================================================================

local function estimateSecondBid(round, playerIdx, expectedValue, estimate, roundBids)
    local infoRatio = estimate / math.max(expectedValue, 1)
    local infoModifier = math.max(0.6, math.min(1.5, infoRatio))
    infoModifier = 1.0 + (infoModifier - 1.0) * 0.5

    if round >= 2 and roundBids[round - 1] then
        local otherBids = {}
        for idx, bid in pairs(roundBids[round - 1]) do
            if idx ~= playerIdx and bid > 0 then
                otherBids[#otherBids + 1] = bid
            end
        end
        table.sort(otherBids, function(a, b) return a > b end)

        if #otherBids >= 1 then
            local escalation = 1.0 + 0.10 + math.random() * 0.10
            return otherBids[1] * escalation * infoModifier
        end
    end

    local typicalBidRatio = 0.55
    return expectedValue * typicalBidRatio * infoModifier
end

local function calcMinWinBid(round, playerIdx, expectedValue, estimate, roundBids)
    local multiplier = Config.GAME.Multipliers[round] or 1.0
    if round >= Config.GAME.MaxRounds then
        multiplier = 1.01
    end
    local estSecond = estimateSecondBid(round, playerIdx, expectedValue, estimate, roundBids)
    return estSecond * multiplier, multiplier, estSecond
end

-- ============================================================================
-- 梭哈决策
-- ============================================================================

local function shouldAllIn(round, multiplier, compositePrice, estimate, minWinBid, player, opts)
    opts = opts or {}
    local style = opts.style or (player.personality and player.personality.style) or "default"
    local money = opts.money or player.money or 0
    local maxRounds = Config.GAME.MaxRounds

    if minWinBid > estimate then return false end
    if minWinBid > money then return false end

    local baseProb
    if multiplier >= 2.0 then
        baseProb = 0.10
    elseif multiplier >= 1.6 then
        baseProb = 0.25
    elseif multiplier >= 1.4 then
        baseProb = 0.40
    elseif multiplier >= 1.2 then
        baseProb = 0.60
    else
        baseProb = 0.85
    end

    local roundPressure = (round - 1) / math.max(maxRounds - 1, 1)
    baseProb = baseProb + roundPressure * 0.20

    local gapRatio = minWinBid / math.max(compositePrice, 1)
    if gapRatio < 1.3 then
        baseProb = baseProb + 0.15
    elseif gapRatio > 2.0 then
        baseProb = baseProb - 0.20
    end

    if style == "gambler" then
        baseProb = baseProb + 0.20
    elseif style == "grower" then
        if round <= 2 then
            baseProb = baseProb - 0.25
        else
            baseProb = baseProb + 0.10
        end
    elseif style == "banker" then
        baseProb = baseProb - 0.15
    elseif style == "sniper" then
        if round == 3 or round >= maxRounds - 1 then
            baseProb = baseProb + 0.15
        else
            baseProb = baseProb - 0.20
        end
    end

    if money > 0 and minWinBid / money < 0.3 then
        baseProb = baseProb + 0.10
    end

    baseProb = math.max(0.0, math.min(1.0, baseProb))
    return math.random() < baseProb
end

-- ============================================================================
-- 核心出价函数：底价 -> 综合价格 -> 梭哈判断
-- ============================================================================

local function baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids, opts)
    opts = opts or {}
    local p = player.personality

    -- 第一阶段：底价
    local floorRatio = opts.floorRatio or 0.50
    local floor = expectedValue * floorRatio

    if estimate > expectedValue then
        local infoBonus = (estimate - expectedValue) * 0.30
        floor = floor + infoBonus
    end

    -- 第二阶段：综合价格
    local posLow = opts.positionLow or p.bidLow
    local posHigh = opts.positionHigh or p.bidHigh
    local position = posLow + math.random() * (posHigh - posLow)

    local compositePrice
    if estimate >= floor then
        compositePrice = floor + (estimate - floor) * position
    else
        compositePrice = floor * (0.90 + position * 0.10)
    end

    -- 第三阶段：梭哈判断
    if expectedValue > 0 and playerIdx then
        local minWinBid, multiplier, estSecond = calcMinWinBid(round, playerIdx, expectedValue, estimate, roundBids)

        local allIn = shouldAllIn(round, multiplier, compositePrice, estimate, minWinBid, player, {
            style = opts.allInStyle or p.style,
            money = player.money,
        })

        if allIn then
            local margin = 1.02 + math.random() * 0.06
            local allInBid = minWinBid * margin
            allInBid = math.min(allInBid, estimate)
            return math.max(allInBid, compositePrice)
        end
    end

    -- 不梭哈：参考他人出价微调
    if round >= 2 and roundBids[round - 1] then
        local otherBids = {}
        for idx, bid in pairs(roundBids[round - 1]) do
            if idx ~= playerIdx and bid > 0 then
                otherBids[#otherBids + 1] = bid
            end
        end
        if #otherBids > 0 then
            table.sort(otherBids, function(a, b) return a > b end)
            local avgOther = 0
            for _, b in ipairs(otherBids) do avgOther = avgOther + b end
            avgOther = avgOther / #otherBids
            if compositePrice < avgOther * 0.70 then
                compositePrice = compositePrice * (1.05 + math.random() * 0.10)
            end
        end
    end

    return compositePrice
end

-- ============================================================================
-- 角色策略表（多人版：移除 ActiveSkill/BidBoostStacks/ValueBonus 依赖）
-- ============================================================================

local strategyMap = {}

-- 信息驱动型（多人版：移除 reveal_top3 主动技能）
strategyMap["info_driven"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    local bid = baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids)

    if aiInfoState then
        local knownCount = 0
        for _ in pairs(aiInfoState.itemRevealLevels) do knownCount = knownCount + 1 end
        local total = aiInfoState._itemCount or 1
        local knownRatio = knownCount / total
        if knownRatio > 0.5 then
            bid = bid * (1 + (knownRatio - 0.5) * 0.5)
        end
    end

    return bid
end

-- 博弈型（多人版：移除 all_in 主动技能）
strategyMap["gambler"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    local bid = baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids)

    if round >= 2 and roundBids[round - 1] then
        local maxOtherBid = 0
        for idx, b in pairs(roundBids[round - 1]) do
            if idx ~= playerIdx and b > maxOtherBid then
                maxOtherBid = b
            end
        end
        if maxOtherBid > 0 then
            local targetBid = maxOtherBid * (1.05 + math.random() * 0.10)
            bid = math.max(bid, targetBid * 0.9)
            bid = math.min(bid, targetBid * 1.1)
        end
    end

    return bid
end

-- 套利型
strategyMap["arbitrage"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    local bid = baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids)

    local pe = player.character.passiveEffect
    if pe and pe.type == "discount" then
        bid = bid * (1 + pe.discountRate)
    end

    return bid
end

-- 银行家型
strategyMap["banker"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    local floorRatio
    if round <= 2 then
        floorRatio = 0.42
    elseif round == 3 then
        floorRatio = 0.48
    else
        floorRatio = 0.55
    end

    local bid = baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids, {
        floorRatio = floorRatio,
        allInStyle = "banker",
    })

    local pe = player.character.passiveEffect
    if pe and pe.type == "interest" and round <= 2 then
        local interestGain = player.money * (pe.interestRate or 0)
        if interestGain > bid * 0.1 then
            bid = bid * 0.94
        end
    end

    return bid
end

-- 成长型
strategyMap["grower"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    local floorRatio
    if round <= 1 then
        floorRatio = 0.38
    elseif round == 2 then
        floorRatio = 0.44
    elseif round == 3 then
        floorRatio = 0.50
    elseif round == 4 then
        floorRatio = 0.58
    else
        floorRatio = 0.65
    end

    return baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids, {
        floorRatio = floorRatio,
        allInStyle = "grower",
    })
end

-- 老手型（多人版：无 BidBoostStacks，简化处理）
strategyMap["veteran"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    return baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids)
end

-- 狙击手型（多人版：无 ValueBonus，简化处理）
strategyMap["sniper"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    return baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids)
end

-- 专精型（多人版：无 ValueBonus，简化处理）
strategyMap["specialist"] = function(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    return baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids, {
        floorRatio = 0.50,
        allInStyle = "specialist",
    })
end

-- ============================================================================
-- 第二层入口
-- ============================================================================

--- 根据意图和角色策略计算出价金额
---@param intent string
---@param playerIdx number
---@param player table { personality, character, money, ... }
---@param round number
---@param estimate number
---@param aiInfoState table|nil
---@param expectedValue number|nil
---@param roundBids table 出价历史
---@return number
function Strategies.CalculateBid(intent, playerIdx, player, round, estimate, aiInfoState, expectedValue, roundBids)
    local p = player.personality
    if not p then return 0 end

    if intent == INTENT.RESIGN then
        return pickResignNumber(p.resignStyle)
    end

    if intent == INTENT.BLUFF then
        local safeMax = estimate * (0.70 + math.random() * 0.20)
        local bluffMin = estimate * 0.50
        local bluffBid = bluffMin + math.random() * (safeMax - bluffMin)
        return math.max(bluffBid, 0)
    end

    if intent == INTENT.PUMP then
        if expectedValue and expectedValue > 0 then
            local minWinBid, multiplier, estSecond = calcMinWinBid(round, playerIdx, expectedValue, estimate, roundBids)
            if multiplier >= 1.6 then
                local pumpBid = estSecond * (0.60 + math.random() * 0.20)
                return math.max(pumpBid, 0)
            end
        end
        local pumpBid = estimate * (0.55 + math.random() * 0.25)
        return math.max(pumpBid, 0)
    end

    if intent == INTENT.DESPERATION then
        if expectedValue and expectedValue > 0 then
            local minWinBid = calcMinWinBid(round, playerIdx, expectedValue, estimate, roundBids)
            local desperationBid = estimate * (0.90 + math.random() * 0.30)
            return math.max(desperationBid, minWinBid * 1.05)
        end
        local desperationRatio = 0.90 + math.random() * 0.30
        return estimate * desperationRatio
    end

    -- 正常竞争
    local strategyFn = strategyMap[p.style]
    local baseBid
    if strategyFn then
        baseBid = strategyFn(estimate, player, round, playerIdx, aiInfoState, expectedValue, roundBids)
    else
        baseBid = baseCompeteBid(estimate, player, round, expectedValue, playerIdx, roundBids)
    end

    return baseBid
end

-- ============================================================================
-- Tiebreak 辅助函数（从 AIPlayer.lua 提取）
-- ============================================================================

--- 根据性格和价格接近度选择加价百分比
function Strategies.SelectBidPercent(personality, ratio)
    local style = personality and personality.style or "info_driven"
    local r = math.random()

    if style == "gambler" then
        if r < 0.2 then return 0.01
        elseif r < 0.5 then return 0.05
        else return 0.10 end
    elseif style == "sniper" then
        if ratio < 0.7 then
            return r < 0.7 and 0.01 or 0.05
        else
            return 0.01
        end
    elseif style == "banker" then
        if ratio < 0.5 then
            return r < 0.4 and 0.01 or 0.05
        else
            return 0.01
        end
    elseif style == "veteran" then
        if ratio < 0.5 then
            if r < 0.3 then return 0.01
            elseif r < 0.7 then return 0.05
            else return 0.10 end
        else
            return r < 0.7 and 0.01 or 0.05
        end
    elseif style == "grower" then
        return r < 0.7 and 0.01 or 0.05
    elseif style == "specialist" then
        if r < 0.5 then return 0.01
        elseif r < 0.85 then return 0.05
        else return 0.10 end
    elseif style == "arbitrage" then
        return r < 0.6 and 0.01 or 0.05
    else
        if r < 0.5 then return 0.01
        elseif r < 0.85 then return 0.05
        else return 0.10 end
    end
end

--- 计算渐进式放弃概率
function Strategies.CalcGiveUpProb(personality, ratio)
    local resignTendency = personality and personality.resignThreshold or 0.25

    if ratio < 0.5 then
        return 0.05
    elseif ratio < 0.7 then
        return 0.10 + resignTendency * 0.3
    elseif ratio < 0.85 then
        return 0.25 + resignTendency * 0.5
    elseif ratio < 0.95 then
        return 0.45 + resignTendency * 0.4
    else
        return 0.75 + resignTendency * 0.25
    end
end

--- 计算下次出价间隔
function Strategies.CalcNextTimer(personality, ratio, remainingTime)
    local style = personality and personality.style or "info_driven"
    local baseMin, baseMax

    if style == "gambler" then
        baseMin, baseMax = 1.0, 3.0
    elseif style == "sniper" then
        baseMin, baseMax = 2.5, 5.0
        if remainingTime < 3.0 then
            baseMin, baseMax = 0.3, 1.0
        end
    elseif style == "banker" then
        baseMin, baseMax = 2.0, 4.5
    elseif style == "veteran" then
        baseMin, baseMax = 1.5, 4.0
    elseif style == "grower" then
        baseMin, baseMax = 2.0, 5.0
    elseif style == "specialist" then
        baseMin, baseMax = 1.5, 3.5
    elseif style == "arbitrage" then
        baseMin, baseMax = 1.0, 3.0
    else
        baseMin, baseMax = 1.5, 4.0
    end

    if ratio > 0.7 then
        local slowdown = 1.0 + (ratio - 0.7) * 3.0
        baseMin = baseMin * slowdown
        baseMax = baseMax * slowdown
    end

    return baseMin + math.random() * (baseMax - baseMin)
end

-- ============================================================================
-- 质量乘数（保留供外部使用）
-- ============================================================================

function Strategies.ComputeQualityMultiplier(expectedTotal, poolAvg, itemCount, personality)
    if poolAvg <= 0 or itemCount <= 0 then return 1.0 end

    local qualityRatio = expectedTotal / (itemCount * poolAvg)
    local sensUp = personality.qualitySensUp or 0.3
    local sensDown = personality.qualitySensDown or 0.3

    local multiplier
    if qualityRatio >= 1.0 then
        multiplier = 1.0 + sensUp * (qualityRatio - 1.0)
    else
        multiplier = 1.0 + sensDown * (qualityRatio - 1.0)
    end

    return math.max(0.5, math.min(1.5, multiplier))
end

return Strategies
