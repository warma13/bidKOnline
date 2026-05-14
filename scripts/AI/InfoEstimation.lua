-- ============================================================================
-- AI/InfoEstimation.lua - AI 信息状态管理 + 揭示等级更新（多人版）
-- 从 bidK 移植，适配多房间架构
-- 移除 AntiCheat 依赖，使用 ctx-based InfoSystem
-- ============================================================================

local EstimateValue = require("game.EstimateValue")

local InfoEstimation = {}

-- ============================================================================
-- 揭示等级更新
-- ============================================================================

--- 根据信息中的 reveals 字段更新 itemRevealLevels
---@param infoState table { publicInfos, skillInfos, itemRevealLevels }
function InfoEstimation.UpdateRevealLevels(infoState)
    local levels = infoState.itemRevealLevels

    local function applyReveals(info)
        if info.reveals then
            for _, r in ipairs(info.reveals) do
                local cur = levels[r.itemIdx] or 0
                if r.targetLevel > cur then
                    levels[r.itemIdx] = r.targetLevel
                end
            end
        end
        if info.revealedItem and info.revealedItem.idx then
            local cur = levels[info.revealedItem.idx] or 0
            if 3 > cur then levels[info.revealedItem.idx] = 3 end
        end
    end

    local function applyAll(info)
        applyReveals(info)
        if info.extraInfos then
            for _, extra in ipairs(info.extraInfos) do
                applyReveals(extra)
            end
        end
    end

    for _, info in ipairs(infoState.publicInfos) do applyAll(info) end
    for _, info in ipairs(infoState.skillInfos) do applyAll(info) end
end

-- ============================================================================
-- 估值计算（多人版：使用 ctx-based InfoSystem，无 AntiCheat）
-- ============================================================================

--- 为某个 AI 构建/更新信息状态并计算估值
---@param playerIdx number
---@param round number
---@param infoCtx table InfoSystem 的 ctx（room.infoCtx）
---@param InfoSystem table InfoSystem 模块引用
---@param infoStates table 所有 AI 的 infoStates 引用
---@param expectedValue number 区域/难度的期望仓库价值
---@param items table 仓库物品列表（room.auction.items）
---@param warehouseTypeId string|nil 当前仓库类型
---@return number estimate 估值（用于出价）
---@return number expectedTotal 期望总价值（用于质量判断）
---@return number poolAvg 池均价
---@return number itemCount 物品总数
function InfoEstimation.ComputeEstimate(playerIdx, round, infoCtx, InfoSystem, infoStates, expectedValue, items, warehouseTypeId)
    local state = infoStates[playerIdx]
    if not state then
        state = { publicInfos = {}, skillInfos = {}, itemRevealLevels = {} }
        infoStates[playerIdx] = state
    end

    -- 使用 ctx-based InfoSystem API
    state.publicInfos = InfoSystem.GetAllPublicInfos(infoCtx, round)
    state.skillInfos = InfoSystem.GetPlayerSkillInfos(infoCtx, playerIdx, round)
    InfoEstimation.UpdateRevealLevels(state)

    -- 用 EstimateValue 算法计算（传入 items）
    local infoMin, knownCount, totalCount = EstimateValue.Calculate(state, warehouseTypeId, items)
    local expectedTotal, poolAvg, itemCount = EstimateValue.CalculateExpected(state, warehouseTypeId, items)

    -- 先验：AI 对这个区域/难度的仓库行情认知
    local prior = expectedValue or 100000

    -- 信息置信度
    local confidence = 0
    if totalCount > 0 and knownCount > 0 then
        confidence = knownCount / totalCount
    end

    -- 基于已知物品外推总价值
    local projected = prior
    if confidence > 0 then
        projected = infoMin / confidence
    end

    -- 混合：低置信度信先验，高置信度信外推
    local blend = math.sqrt(confidence)
    local estimate = prior * (1 - blend) + projected * blend

    -- 估价波动
    local uncertainty = 0.20 - (round - 1) * 0.03 - confidence * 0.10
    uncertainty = math.max(uncertainty, 0.02)
    estimate = estimate * (1 + (math.random() * 2 - 1) * uncertainty)
    estimate = math.max(estimate, prior * 0.1)

    return estimate, expectedTotal, poolAvg, itemCount
end

return InfoEstimation
