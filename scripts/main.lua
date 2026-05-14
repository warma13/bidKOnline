-- ============================================================================
-- 竞拍游戏 - 主入口
-- 支持: Server / Client 模式
-- ============================================================================

local Module = nil

function Start()
    if IsServerMode() then
        print("[Main] Starting in SERVER mode")
        Module = require("network.Server")
    elseif IsNetworkMode() then
        print("[Main] Starting in CLIENT mode")
        Module = require("network.Client")
    else
        -- 单机模式回退到客户端（不会实际连接）
        print("[Main] Starting in STANDALONE mode (fallback to client)")
        Module = require("network.Client")
    end
    Module.Start()
end

function Stop()
    if Module and Module.Stop then
        Module.Stop()
    end
end
