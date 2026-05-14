-- ============================================================================
-- FloatingText.lua - 屏幕中上方浮动文本提示
-- 文本从屏幕中上方出现，向上漂浮，逐渐淡出消失
-- ============================================================================

local FloatingText = {}

-- 当前活跃的浮动文本列表
local items_ = {}
local nextId_ = 1

-- 动画参数
local FLOAT_SPEED   = 40   -- 向上漂浮速度 (像素/秒)
local FADE_DURATION = 1.5  -- 总持续时间 (秒)
local FADE_START    = 0.6  -- 开始淡出的时间点 (占总时长比例)
local FONT_SIZE     = 22
local START_Y_RATIO = 0.18 -- 起始 Y 位置（屏幕高度的比例）

-- UI 库引用（延迟初始化）
---@type any
local overlayWidget_ = nil
---@type any
local UI_ = nil

-- ============================================================================
-- 初始化 - 创建覆盖层 Widget
-- ============================================================================

function FloatingText.Init(UI)
    UI_ = UI

    -- 创建自定义 Widget 用于 NanoVG 渲染浮动文本
    local FloatingTextOverlay = UI.Panel:Extend("FloatingTextOverlay")

    function FloatingTextOverlay:Render(nvg)
        if #items_ == 0 then return end

        local screenW = UI_.GetWidth and UI_.GetWidth() or 800

        nvgSave(nvg)

        nvgFontFace(nvg, "sans")
        nvgFontSize(nvg, FONT_SIZE)
        nvgTextAlign(nvg, NVG_ALIGN_CENTER + NVG_ALIGN_MIDDLE)

        for _, item in ipairs(items_) do
            local alpha = item.alpha
            if alpha <= 0 then goto continue end

            local x = screenW / 2
            local y = item.y
            local a = math.floor(255 * alpha)

            -- 文字阴影
            nvgFillColor(nvg, nvgRGBA(0, 0, 0, math.floor(120 * alpha)))
            nvgText(nvg, x + 1, y + 1, item.text)

            -- 文字本体
            nvgFillColor(nvg, nvgRGBA(
                item.color[1], item.color[2], item.color[3], a
            ))
            nvgText(nvg, x, y, item.text)

            ::continue::
        end

        nvgRestore(nvg)
    end

    -- 创建覆盖层实例（绝对定位，铺满屏幕，不阻挡交互）
    overlayWidget_ = FloatingTextOverlay {
        id = "floatingTextOverlay",
        position_ = "absolute",
        left = 0, top = 0,
        width = "100%", height = "100%",
        pointerEvents = "none",
    }

    return overlayWidget_
end

-- ============================================================================
-- 显示浮动文本
-- ============================================================================

---@param text string 要显示的文本
---@param color? table {r, g, b} 颜色，默认白色
function FloatingText.Show(text, color)
    local screenH = 600
    if UI_ and UI_.GetHeight then
        screenH = UI_.GetHeight() or 600
    end

    local item = {
        id     = nextId_,
        text   = text,
        color  = color or { 255, 230, 100 },  -- 默认暖黄色
        y      = screenH * START_Y_RATIO,
        alpha  = 1.0,
        age    = 0,
    }
    nextId_ = nextId_ + 1
    table.insert(items_, item)
end

-- ============================================================================
-- 每帧更新动画
-- ============================================================================

function FloatingText.Update(dt)
    local i = 1
    while i <= #items_ do
        local item = items_[i]
        item.age = item.age + dt
        item.y = item.y - FLOAT_SPEED * dt

        -- 计算淡出
        local progress = item.age / FADE_DURATION
        if progress >= 1.0 then
            table.remove(items_, i)
        else
            if progress > FADE_START then
                item.alpha = 1.0 - (progress - FADE_START) / (1.0 - FADE_START)
            else
                item.alpha = 1.0
            end
            i = i + 1
        end
    end
end

return FloatingText
