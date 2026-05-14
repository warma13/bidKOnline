-- ============================================================================
-- AuctionRules.lua - 拍卖规则判定
-- ============================================================================

local Config = require("game.Config")

local AuctionRules = {}

--- 判定一轮结果
--- @param bids table [seatId] = amount or nil (nil表示弃权/未出价)
--- @param roundIndex number 轮次 1-5
--- @return table { winner = seatId or nil, tiedPlayers = {} or nil }
function AuctionRules.JudgeRound(bids, roundIndex)
    local multiplier = Config.ROUND_MULTIPLIERS[roundIndex]

    -- 收集有效出价，按金额降序排列
    local validBids = {}
    for seatId, amount in pairs(bids) do
        if amount and amount > 0 then
            table.insert(validBids, { seat = seatId, amount = amount })
        end
    end

    -- 无人出价
    if #validBids == 0 then
        return { winner = nil, tiedPlayers = nil }
    end

    -- 只有一人出价
    if #validBids == 1 then
        -- 只有一人出价，次高价视为0，highest >= 0 * multiplier 恒成立
        return { winner = validBids[1].seat, tiedPlayers = nil }
    end

    -- 按金额降序排列
    table.sort(validBids, function(a, b) return a.amount > b.amount end)

    local highest = validBids[1].amount
    local secondHighest = validBids[2].amount

    -- 检查是否有多人并列最高
    local tiedAtTop = {}
    for _, bid in ipairs(validBids) do
        if bid.amount == highest then
            table.insert(tiedAtTop, bid.seat)
        end
    end

    -- 第5轮特殊处理
    if roundIndex == 5 then
        if #tiedAtTop > 1 then
            -- 多人并列最高→进最终竞拍
            return { winner = nil, tiedPlayers = tiedAtTop }
        else
            -- 唯一最高→直接赢（倍率1.0, highest >= secondHighest * 1.0 必然满足）
            return { winner = tiedAtTop[1], tiedPlayers = nil }
        end
    end

    -- 多人并列最高→无人胜出
    if #tiedAtTop > 1 then
        return { winner = nil, tiedPlayers = nil }
    end

    -- 判定：最高价 >= 次高价 * 倍率
    if highest >= secondHighest * multiplier then
        return { winner = tiedAtTop[1], tiedPlayers = nil }
    end

    return { winner = nil, tiedPlayers = nil }
end

return AuctionRules
