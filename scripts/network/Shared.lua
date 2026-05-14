-- ============================================================================
-- Shared.lua - 共享代码（服务端和客户端通用）
-- ============================================================================
---@diagnostic disable: undefined-global

local Shared = {}
local Config = require("game.Config")

Shared.Config = Config

-- ============================================================================
-- 注册远程事件
-- ============================================================================

function Shared.RegisterEvents()
    for _, eventName in pairs(Config.EVENTS) do
        network:RegisterRemoteEvent(eventName)
    end
    print("[Shared] Remote events registered")
end

-- ============================================================================
-- JSON 工具（cjson 是引擎内置全局变量，无需 require）
-- ============================================================================

function Shared.Encode(data)
    return cjson.encode(data)
end

function Shared.Decode(str)
    return cjson.decode(str)
end

-- ============================================================================
-- 工具函数
-- ============================================================================

function Shared.FormatMoney(amount)
    if amount >= 100000000 then
        local yi = amount / 100000000
        if yi == math.floor(yi) then
            return string.format("%d亿", yi)
        end
        return string.format("%.1f亿", yi)
    elseif amount >= 10000 then
        local wan = amount / 10000
        if wan == math.floor(wan) then
            return string.format("%d万", wan)
        end
        return string.format("%.1f万", wan)
    end
    return tostring(amount)
end

function Shared.FormatTime(seconds)
    local s = math.floor(seconds)
    return string.format("%02d", s)
end

return Shared
