-- ============================================================================
-- ClientGame.lua - 竞拍对局 UI（三栏布局：玩家列表 + 信息面板 + 战利品）
-- ============================================================================

local ClientGame = {}
local Shared = require("network.Shared")
local Config = require("game.Config")
local MenuData = require("game.MenuData")
local WarehouseGenerator = require("game.WarehouseGenerator")
local ImageCache = require("urhox-libs/UI/Core/ImageCache")
local AudioManager = require("game.AudioManager")
local EstimateValue = require("game.EstimateValue")
local CommonUI = require("network.CommonUI")
local Anim = require("network.ClientGameAnimations")
local Settlement = require("network.ClientGameSettlement")
local ItemPopup = require("network.ClientGameItemPopup")

-- 纯逗号分隔的数字格式化（如 699,999）
local _fmtBuf = {}
local function FormatComma(n)
    local s = tostring(math.floor(math.abs(n)))
    local len = #s
    local bi = 0
    for i = 1, len do
        if i > 1 and (len - i + 1) % 3 == 0 then
            bi = bi + 1; _fmtBuf[bi] = ","
        end
        bi = bi + 1; _fmtBuf[bi] = s:sub(i, i)
    end
    -- 截断多余元素
    for j = bi + 1, #_fmtBuf do _fmtBuf[j] = nil end
    return table.concat(_fmtBuf)
end

-- 玩家卡片缩放（手机适配）
local cardScale_ = 1.0
local cardFontScale_ = 1.0
local function cs(v) return math.floor(v * cardScale_ + 0.5) end
local function csFont(v) return math.max(6, math.floor(v * cardFontScale_ + 0.5)) end

---@type any
local UI = nil
---@type any
local serverConnection_ = nil
---@type any
local gamePanel_ = nil

-- ── 热路径 UI 缓存（消除每帧 FindById）──────────────────
local _topBar = {}      -- balanceLabel, warehouseInfoLabel, roundTitleLabel, timerLabel, roundLabel, estimatedPriceLabel
local _finalCd = nil    -- finalCountdown label
local _debugPanel = nil -- debugPanel
local _playerWidgets = {}   -- [seatId] = { status, coinIcon, bidWrapper, slots = {[round]=slot} }

local function CacheTopBarWidgets()
    if not gamePanel_ then return end
    _topBar.balance = gamePanel_:FindById("balanceLabel")
    _topBar.warehouse = gamePanel_:FindById("warehouseInfoLabel")
    _topBar.roundTitle = gamePanel_:FindById("roundTitleLabel")
    _topBar.timer = gamePanel_:FindById("timerLabel")
    _topBar.round = gamePanel_:FindById("roundLabel")
    _topBar.estimate = gamePanel_:FindById("estimatedPriceLabel")
    _finalCd = gamePanel_:FindById("finalCountdown")
    _debugPanel = gamePanel_:FindById("debugPanel")
    -- 消息列表和动画控件已委托给 Anim 模块
    Anim.CacheMessageWidgets()
    for i = 1, Config.MAX_PLAYERS do
        local pw = {}
        pw.status = gamePanel_:FindById("playerStatus_" .. i)
        pw.coinIcon = gamePanel_:FindById("playerCoinIcon_" .. i)
        pw.bidWrapper = gamePanel_:FindById("playerBidWrapper_" .. i)
        pw.slots = {}
        for r = 1, Config.MAX_ROUNDS do
            pw.slots[r] = gamePanel_:FindById("pSlot_" .. i .. "_" .. r)
        end
        _playerWidgets[i] = pw
    end
end

-- ── 热路径 UI 缓存结束 ──────────────────────────────────

-- 自定义网格组件（在 CreateScreen 中初始化）
local GridWidget = nil

-- 游戏状态
local mySeatId_ = 0
local myBalance_ = Config.INITIAL_BALANCE

-- 金币变化时通知外部（由 Client.lua 设置）
ClientGame.onBalanceChanged = nil

local function NotifyBalanceChanged()
    if ClientGame.onBalanceChanged then
        ClientGame.onBalanceChanged(myBalance_)
    end
end
local gameState_ = "WAITING"
local currentRound_ = 0
local roundTimer_ = 0
local roundDuration_ = 0
local currentMultiplier_ = 0

-- 物品数据
local items_ = {}
local totalValue_ = 0

-- 玩家操作状态
local playerActions_ = {}
local myBidAmount_ = 0
local hasBid_ = false

-- 数字键盘输入状态
local keypadInput_ = ""

-- 角色技能浮窗
local skillPopup_ = nil
local skillPopupSeat_ = nil

-- 倒计时 tick 音效跟踪
local lastTickSecond_ = -1

-- 揭示数据
local revealBids_ = {}
local revealWinner_ = -1
local revealMultiplier_ = 0

-- 揭示动画状态
local revealAnimPlaying_ = false    -- 是否正在播放揭示动画
local revealAnimIndex_ = 0         -- 当前揭示到第几个玩家(1-based)
local revealAnimTimer_ = 0         -- 当前玩家动画计时器
local revealAnimTargetW_ = 0       -- 当前玩家金额容器目标宽度
local REVEAL_PLAYER_DURATION = 1.0 -- 每个玩家揭示时长（秒）
local REVEAL_EXPAND_DURATION = 0.6 -- 宽度展开动画时长（秒）
local REVEAL_EXPAND_DELAY = 0.15   -- 展开前延迟（秒）
local revealHasWinner_ = false     -- 本轮是否有胜者
local revealTiedJson_ = ""         -- 平局 JSON
local revealRound_ = 0             -- 本轮轮次号
local bidHistory_ = {}             -- bidHistory_[seatId][round] = bid amount

-- 最终竞拍数据
local finalPlayers_ = {}
local finalPrice_ = 0
local finalCountdown_ = 0          -- 竞拍倒计时（秒）
local finalHighestSeat_ = nil      -- 当前最高出价者 seatId
local finalImIn_ = false            -- 我是否参与竞拍
local debugPanelVisible_ = false    -- F8 调试面板可见

-- 揭示数据（物品揭示等级）
local revealLevels_ = {}       -- [itemIdx] = currentLevel (1/2/3)

-- 搜索揭示：品质 → 搜索时间(秒)
local SEARCH_DURATION = {
    white = 0.6, green = 0.8, blue = 1.0,
    purple = 1.2, gold = 1.4, red = 2.0,
}
local searchingItem_ = nil       -- 当前正在搜索的物品
local searchTimer_ = 0           -- 当前搜索已经过时间
local searchTarget_ = 0          -- 当前搜索目标时间

-- 客户端估价状态
local clientInfoState_ = nil   -- { publicInfos, skillInfos, itemRevealLevels }
local estimatedMinValue_ = 0   -- EstimateValue 计算的最低估价
local estimateItems_ = nil     -- 适配 EstimateValue 字段的 items 列表

-- 仓库存入等待
local waitingStoreResult_ = false
local storeResultTimer_ = 0

-- 流光动画
local glowTime_ = 0
local nvgPreloadPending_ = false  -- NanoVG 图片预加载标记
local GLOW_SEGMENT_COUNT = 10    -- 线段片数
local GLOW_SEG_SPACING = 3       -- 线段间距（像素）
local GLOW_SEG_THICK = 4         -- 线段粗细（像素）
local GLOW_SPEED = 80            -- 流动速度（像素/秒）



-- 玩家角色信息（从 GameStart 获取）
local playersInfo_ = {}        -- [seatId] = { name, charName, charAbility, charDesc, charAvatar }

-- 仓库信息（从 GameStart 获取）
local warehouseName_ = ""
local warehouseTypeId_ = ""
local diffLabel_ = ""

-- 仓库头像映射
local WAREHOUSE_AVATARS = {
    grocery    = "warehouse_grocery_20260319111022.png",
    repair     = "image/bg_warehouse_repair_20260322132510.png",
    storage    = "image/bg_warehouse_storage_20260322132545.png",
    techpark   = "image/warehouse_techpark_20260328213929.png",
    datacenter = "image/warehouse_datacenter_20260322110414.png",
    bondedport = "image/warehouse_bondedport_20260323083437.png",
    shipwreck  = "image/warehouse_shipwreck_20260328210723.png",
}

-- 消息/动画系统已移至 ClientGameAnimations.lua（通过 Anim 模块访问）

-- 结算面板引用（预创建但不挂载，结算时动态 AddChild）
-- settleLeftCol_ / settleCenterCol_ 已移至 ClientGameSettlement.lua

-- 物品浮窗系统已移至 ClientGameItemPopup.lua（通过 ItemPopup 模块访问）

-- 回调
ClientGame.onReturnToMenu = nil   -- 由编排层设置
ClientGame.onOpenSettings = nil   -- 由编排层设置

-- 玩家徽章色（4色）
local BADGE_COLORS = {
    { 255, 200, 80, 255 },   -- 金色（玩家1）
    { 100, 200, 255, 255 },  -- 蓝色
    { 255, 140, 180, 255 },  -- 粉色
    { 140, 220, 140, 255 },  -- 绿色
}

-- 玩家昵称（服务端随机分配，此处仅为初始占位）
local PLAYER_NICKNAMES = { "玩家1", "玩家2", "玩家3", "玩家4" }

-- 物品图片缓存（nvgCreateImage 句柄，只创建一次复用）
local imageCache_ = {}
local imageCacheVg_ = nil

local function ClearImageCache()
    if imageCacheVg_ then
        for _, handle in pairs(imageCache_) do
            nvgDeleteImage(imageCacheVg_, handle)
        end
    end
    imageCache_ = {}
    imageCacheVg_ = nil
end

local function GetCachedImage(nvg, path)
    if not path or path == "" then return nil end
    if imageCache_[path] then return imageCache_[path] end
    local handle = nvgCreateImage(nvg, path, 0)
    if handle and handle > 0 then
        imageCache_[path] = handle
        imageCacheVg_ = nvg
        return handle
    end
    return nil
end

-- ============================================================================
-- 初始化
-- ============================================================================

function ClientGame.Init(uiLib, conn, seatId, balance)
    UI = uiLib
    serverConnection_ = conn
    mySeatId_ = seatId
    myBalance_ = balance
end

function ClientGame.SetConnection(conn)
    serverConnection_ = conn
end

function ClientGame.SetSeat(seatId, balance)
    mySeatId_ = seatId
    myBalance_ = balance
    NotifyBalanceChanged()
    UpdateTopBar()
end

function ClientGame.ResetState()
    gameState_ = "WAITING"
    currentRound_ = 0
    roundTimer_ = 0
    roundDuration_ = 0
    currentMultiplier_ = 0
    items_ = {}
    totalValue_ = 0
    playerActions_ = {}
    myBidAmount_ = 0
    hasBid_ = false
    keypadInput_ = ""
    revealBids_ = {}
    bidHistory_ = {}
    revealWinner_ = -1
    revealAnimPlaying_ = false
    revealAnimIndex_ = 0
    finalPlayers_ = {}
    finalPrice_ = 0
    finalCountdown_ = 0
    finalHighestSeat_ = nil
    finalImIn_ = false
    Anim.Reset()
    Settlement.Reset()
    myBalance_ = Config.INITIAL_BALANCE
    revealLevels_ = {}
    clientInfoState_ = { publicInfos = {}, skillInfos = {}, itemRevealLevels = {} }
    estimatedMinValue_ = 0
    estimateItems_ = nil
    glowTime_ = 0
    waitingStoreResult_ = false
    storeResultTimer_ = 0
    searchingItem_ = nil
    searchTimer_ = 0
    searchTarget_ = 0
    playersInfo_ = {}
    warehouseName_ = ""
    diffLabel_ = ""
    warehouseTypeId_ = ""
    ClearImageCache()

    -- 关闭浮窗 & 清空物品池缓存
    ItemPopup.Reset()
    HideSkillPopup()

    -- 重置 UI
    if gamePanel_ then
        ShowPanel(nil)
        UpdateTopBar()
        local list = gamePanel_:FindById("messageList")
        if list then list:ClearChildren() end
    end
end

-- ============================================================================
-- 自定义网格绘制组件
-- ============================================================================

local CATEGORY_EMOJI = {
    weapon     = "⚔",
    armor      = "🛡",
    accessory  = "💍",
    material   = "💎",
    consumable = "🧪",
}

-- 周长位置 → 矩形边缘坐标 + 所在边（流光用）
local function perimeterToXY(pos, w, h)
    local p = 2 * (w + h)
    pos = pos % p
    if pos < 0 then pos = pos + p end
    if pos < w then
        return pos, 0, "top"
    elseif pos < w + h then
        return w, pos - w, "right"
    elseif pos < w + h + w then
        return w - (pos - w - h), h, "bottom"
    else
        return 0, h - (pos - w - h - w), "left"
    end
end

function InitGridWidget()
    GridWidget = UI.Panel:Extend("GridWidget")

    function GridWidget:Render(nvg)
        self:RenderFullBackground(nvg)

        local l = self:GetAbsoluteLayout()
        if not l or l.w <= 0 or l.h <= 0 then return end

        local cols = Config.GRID_COLS
        local rows = Config.GRID_ROWS
        local pad = 0

        local areaW = l.w
        local areaH = l.h
        local cellSize = areaW / cols
        local gridW = areaW
        local gridH = cellSize * rows
        local ox = l.x
        local oy = l.y

        -- 预加载所有物品图片（首次进入时批量加载，避免渲染时逐帧阻塞）
        if nvgPreloadPending_ then
            nvgPreloadPending_ = false
            for _, item in ipairs(items_) do
                if item.image and item.image ~= "" then
                    GetCachedImage(nvg, item.image)
                end
            end
        end

        nvgSave(nvg)
        nvgIntersectScissor(nvg, l.x, l.y, l.w, l.h)

        -- 绘制所有空格子背景（纯色）
        nvgBeginPath(nvg)
        nvgRect(nvg, ox, oy, gridW, gridH)
        nvgFillColor(nvg, nvgRGBA(20, 24, 38, 200))
        nvgFill(nvg)

        -- 网格线
        nvgBeginPath(nvg)
        nvgStrokeColor(nvg, nvgRGBA(40, 45, 65, 160))
        nvgStrokeWidth(nvg, 1.0)
        for c = 0, cols do
            local x = ox + c * cellSize
            nvgMoveTo(nvg, x, oy)
            nvgLineTo(nvg, x, oy + gridH)
        end
        for r = 0, rows do
            local y = oy + r * cellSize
            nvgMoveTo(nvg, ox, y)
            nvgLineTo(nvg, ox + gridW, y)
        end
        nvgStroke(nvg)

        if #items_ == 0 then
            nvgFontFace(nvg, "sans")
            nvgFontSize(nvg, 16)
            nvgTextAlign(nvg, NVG_ALIGN_CENTER + NVG_ALIGN_MIDDLE)
            nvgFillColor(nvg, nvgRGBA(100, 110, 140, 255))
            nvgText(nvg, l.x + l.w / 2, l.y + l.h / 2, "等待战利品...", nil)
            nvgRestore(nvg)
            return
        end

        -- 绘制物品（根据揭示等级分级显示）
        for _, item in ipairs(items_) do
            local gx = item.gridX
            local gy = item.gridY
            local gw = item.gridW
            local gh = item.gridH

            local ix = ox + (gx - 1) * cellSize
            local iy = oy + (gy - 1) * cellSize
            local iw = gw * cellSize
            local ih = gh * cellSize

            local m = 0
            local rx = ix + m
            local ry = iy + m
            local rw = iw - m * 2
            local rh = ih - m * 2

            local revLevel = revealLevels_[item.id] or 0
            local qc = Config.QUALITY_COLORS[item.quality] or { 180, 180, 180, 255 }

            -- L0: 不显示任何内容
            if revLevel <= 0 then
                goto continueItem
            end

            -- L1: 统一灰色格子（不显示图片、不显示品质色）
            if revLevel == 1 then
                nvgBeginPath(nvg)
                nvgRect(nvg, rx, ry, rw, rh)
                nvgFillColor(nvg, nvgRGBA(55, 58, 72, 220))
                nvgFill(nvg)
                nvgBeginPath(nvg)
                nvgRect(nvg, rx, ry, rw, rh)
                nvgStrokeColor(nvg, nvgRGBA(80, 85, 100, 200))
                nvgStrokeWidth(nvg, 1.0)
                nvgStroke(nvg)
                goto continueItem
            end

            -- L2: 搜索中（品质色背景 + NanoVG 放大镜轨道旋转动画）
            if revLevel == 2 then
                nvgBeginPath(nvg)
                nvgRect(nvg, rx, ry, rw, rh)
                nvgFillColor(nvg, nvgRGBA(qc[1], qc[2], qc[3], 50))
                nvgFill(nvg)
                nvgBeginPath(nvg)
                nvgRect(nvg, rx, ry, rw, rh)
                nvgStrokeColor(nvg, nvgRGBA(qc[1], qc[2], qc[3], 220))
                nvgStrokeWidth(nvg, 2.0)
                nvgStroke(nvg)
                -- 放大镜搜索图标（仅当前搜索物品显示，轨道旋转动画）
                if searchingItem_ and searchingItem_.id == item.id then
                    local centerX = rx + rw * 0.5
                    local centerY = ry + rh * 0.5
                    local minDim = math.min(rw, rh)
                    local iconSize = minDim * 0.28
                    local orbitR = minDim * 0.2
                    local SEARCH_ORBIT_SPEED = 1.0
                    local angle = (searchTimer_ or 0) * SEARCH_ORBIT_SPEED * math.pi * 2
                    local sx = centerX + math.cos(angle) * orbitR
                    local sy = centerY + math.sin(angle) * orbitR
                    local lensR = iconSize * 0.4
                    local handleLen = iconSize * 0.35
                    local strokeW = math.max(1.5, iconSize * 0.13)
                    -- 镜片圆环
                    nvgBeginPath(nvg)
                    nvgCircle(nvg, sx, sy, lensR)
                    nvgStrokeColor(nvg, nvgRGBA(200, 210, 220, 180))
                    nvgStrokeWidth(nvg, strokeW)
                    nvgStroke(nvg)
                    -- 手柄
                    local hAngle = math.pi * 0.25
                    local hx1 = sx + math.cos(hAngle) * lensR
                    local hy1 = sy + math.sin(hAngle) * lensR
                    local hx2 = sx + math.cos(hAngle) * (lensR + handleLen)
                    local hy2 = sy + math.sin(hAngle) * (lensR + handleLen)
                    nvgBeginPath(nvg)
                    nvgMoveTo(nvg, hx1, hy1)
                    nvgLineTo(nvg, hx2, hy2)
                    nvgStrokeColor(nvg, nvgRGBA(200, 210, 220, 180))
                    nvgStrokeWidth(nvg, strokeW * 1.2)
                    nvgStroke(nvg)
                end
                goto continueItem
            end

            -- L3: 显示图片 + 品质色边框（不显示名字和价格）
            nvgBeginPath(nvg)
            nvgRect(nvg, rx, ry, rw, rh)
            nvgFillColor(nvg, nvgRGBA(qc[1], qc[2], qc[3], 40))
            nvgFill(nvg)

            local imgHandle = GetCachedImage(nvg, item.image)
            if imgHandle then
                local padImg = math.max(2, math.min(rw, rh) * 0.08)
                local fitW = rw - padImg * 2
                local fitH = rh - padImg * 2
                local imgX = rx + padImg
                local imgY = ry + padImg
                local pattern = nvgImagePattern(nvg, imgX, imgY, fitW, fitH, 0, imgHandle, 1.0)
                nvgBeginPath(nvg)
                nvgRect(nvg, rx, ry, rw, rh)
                nvgFillPaint(nvg, pattern)
                nvgFill(nvg)
            end

            nvgBeginPath(nvg)
            nvgRect(nvg, rx, ry, rw, rh)
            nvgStrokeColor(nvg, nvgRGBA(qc[1], qc[2], qc[3], 220))
            nvgStrokeWidth(nvg, 2.0)
            nvgStroke(nvg)

            ::continueItem::
        end

        -- ====== 流光动画：已揭示品质(L2+)的物品边框流光（结算阶段不显示）======
        -- 优化：按品质颜色分组，每种颜色内按 alpha 直接绘制，减少 table 创建
        if gameState_ == "SETTLEMENT" then goto skipGlow end
        do
            for _, item in ipairs(items_) do
                local revLevel = revealLevels_[item.id] or 0
                if revLevel >= 2 then
                    local ix = ox + (item.gridX - 1) * cellSize
                    local iy = oy + (item.gridY - 1) * cellSize
                    local iw = item.gridW * cellSize
                    local ih = item.gridH * cellSize
                    local perimeter = 2 * (iw + ih)
                    if perimeter > 0 then
                        local qc = Config.QUALITY_COLORS[item.quality] or { 180, 180, 180, 255 }
                        local rc, gc_, bc_ = qc[1], qc[2], qc[3]
                        local headPos = (glowTime_ * GLOW_SPEED) % perimeter
                        for s = 1, GLOW_SEGMENT_COUNT do
                            local segPos = (headPos - (s - 1) * GLOW_SEG_SPACING) % perimeter
                            local sx, sy, edge = perimeterToXY(segPos, iw, ih)
                            local t = (s - 1) / GLOW_SEGMENT_COUNT
                            local alpha = math.floor(220 * (1 - t * t))
                            local segW, segH, segLeft, segTop
                            if edge == "top" then
                                segW = GLOW_SEG_SPACING + 2; segH = GLOW_SEG_THICK
                                segLeft = ix + sx - segW / 2; segTop = iy - GLOW_SEG_THICK / 2
                            elseif edge == "right" then
                                segW = GLOW_SEG_THICK; segH = GLOW_SEG_SPACING + 2
                                segLeft = ix + iw - GLOW_SEG_THICK / 2; segTop = iy + sy - segH / 2
                            elseif edge == "bottom" then
                                segW = GLOW_SEG_SPACING + 2; segH = GLOW_SEG_THICK
                                segLeft = ix + sx - segW / 2; segTop = iy + ih - GLOW_SEG_THICK / 2
                            else
                                segW = GLOW_SEG_THICK; segH = GLOW_SEG_SPACING + 2
                                segLeft = ix - GLOW_SEG_THICK / 2; segTop = iy + sy - segH / 2
                            end
                            -- 每个线段直接绘制（NanoVG 内部已做路径合并，单次 rect 开销极低）
                            nvgBeginPath(nvg)
                            nvgRect(nvg, segLeft, segTop, segW, segH)
                            nvgFillColor(nvg, nvgRGBA(rc, gc_, bc_, alpha))
                            nvgFill(nvg)
                        end
                    end
                end
            end
        end
        ::skipGlow::

        nvgRestore(nvg)
    end

    --- 点击命中检测：屏幕坐标(逻辑像素) → 物品, revLevel
    function GridWidget:HitTestItem(sx, sy)
        local l = self:GetAbsoluteLayoutForHitTest()
        if not l or l.w <= 0 or l.h <= 0 then return nil end

        local cols = Config.GRID_COLS
        local rows = Config.GRID_ROWS
        local cellSize = l.w / cols
        local ox = l.x
        local oy = l.y

        local gx = math.floor((sx - ox) / cellSize) + 1
        local gy = math.floor((sy - oy) / cellSize) + 1
        if gx < 1 or gx > cols or gy < 1 or gy > rows then return nil end

        for _, item in ipairs(items_) do
            local revLevel = revealLevels_[item.id] or 0
            if revLevel >= 1 then
                if gx >= item.gridX and gx <= item.gridX + item.gridW - 1
                   and gy >= item.gridY and gy <= item.gridY + item.gridH - 1 then
                    return item, revLevel
                end
            end
        end
        return nil
    end
end

-- ============================================================================
-- 创建对局界面（三栏布局）
-- ============================================================================

function ClientGame.CreateScreen(uiLib)
    UI = uiLib
    InitGridWidget()

    -- 初始化动画模块（必须在 CreateAnimOverlay 之前）
    Anim.Init({ UI = UI, gamePanel = nil })

    gamePanel_ = UI.Panel {
        id = "game",
        position = "absolute",
        left = 0, top = 0,
        width = "100%",
        height = "100%",
        backgroundColor = { 15, 18, 30, 255 },
        backgroundImage = "image/region_bg_oldtown.jpg",
        backgroundFit = "cover",
        flexDirection = "row",
        paddingVertical = "6%",
        paddingHorizontal = "2%",
        gap = 10,
        visible = false,
        children = {
            -- 底层：主三栏布局
            CreatePlayersColumn(),
            CreateCenterColumn(),
            CreateLootColumn(),
            -- 揭示/最终竞拍/结算 浮层面板（absolute）
            CreateRevealPanel(),
            CreateFinalPanel(),
            CreateDebugPanel(),
            -- 信息弹出动画浮层（absolute，初始隐藏）
            Anim.CreateAnimOverlay(),
            -- 顶部栏（absolute 覆盖在最上层）
            CreateTopBar(),
            -- 左上角返回按钮（absolute，顶部栏下方）
            UI.Panel {
                id = "topLeftBackBtn",
                position = "absolute",
                left = 8, top = 36,
                children = {
                    UI.Button {
                        text = "返回",
                        width = 56, height = 28, fontSize = 12,
                        backgroundColor = { 180, 80, 60, 200 },
                        textColor = { 255, 255, 255, 255 },
                        borderRadius = 0,
                        onClick = function()
                            AudioManager.PlayClick()
                            ShowExitConfirm()
                        end,
                    },
                },
            },
            -- 退出确认弹窗（默认隐藏）
            CreateExitConfirmOverlay(),
        }
    }

    local animOverlay = gamePanel_:FindById("animOverlay")
    Anim.Init({ UI = UI, gamePanel = gamePanel_ })
    Anim.CacheAnimWidgets(animOverlay)

    -- 初始化结算模块并预创建面板
    Settlement.Init({
        UI = UI,
        gamePanel = function() return gamePanel_ end,
        getState = function()
            return {
                mySeatId = mySeatId_,
                myBalance = myBalance_,
                gameState = gameState_,
                items = items_,
                revealLevels = revealLevels_,
                searchingItem = searchingItem_,
                searchTimer = searchTimer_,
                searchTarget = searchTarget_,
                glowTime = glowTime_,
                playersInfo = playersInfo_,
                warehouseName = warehouseName_,
                warehouseTypeId = warehouseTypeId_,
                serverConnection = serverConnection_,
                waitingStoreResult = waitingStoreResult_,
                storeResultTimer = storeResultTimer_,
                BADGE_COLORS = BADGE_COLORS,
                PLAYER_NICKNAMES = PLAYER_NICKNAMES,
                SEARCH_DURATION = SEARCH_DURATION,
            }
        end,
        setState = function(key, value)
            if key == "gameState" then gameState_ = value
            elseif key == "myBalance" then myBalance_ = value
            elseif key == "revealLevels" then revealLevels_ = value
            elseif key == "glowTime" then glowTime_ = value
            elseif key == "searchingItem" then searchingItem_ = value
            elseif key == "searchTimer" then searchTimer_ = value
            elseif key == "searchTarget" then searchTarget_ = value
            elseif key == "waitingStoreResult" then waitingStoreResult_ = value
            elseif key == "storeResultTimer" then storeResultTimer_ = value
            end
        end,
        FormatComma = FormatComma,
        NotifyBalanceChanged = NotifyBalanceChanged,
        ShowPanel = ShowPanel,
        UpdateTopBar = UpdateTopBar,
        onReturnToMenu = function() return ClientGame.onReturnToMenu end,
    })
    Settlement.CreateSettleLeftCol()
    Settlement.CreateSettleCenterCol()

    -- 物品浮窗模块初始化
    ItemPopup.Init({
        UI = UI,
        getWarehouseTypeId = function() return warehouseTypeId_ end,
    })
    gamePanel_:AddChild(ItemPopup.CreateItemDetailPanel())
    gamePanel_:AddChild(ItemPopup.CreateItemListPanel())

    -- 缓存热路径 UI 引用
    CacheTopBarWidgets()

    return gamePanel_
end

-- ============================================================================
-- 退出确认弹窗
-- ============================================================================

function CreateExitConfirmOverlay()
    return UI.Panel {
        id = "exitConfirmOverlay",
        position = "absolute",
        left = 0, top = 0, width = "100%", height = "100%",
        backgroundColor = { 0, 0, 0, 160 },
        justifyContent = "center", alignItems = "center",
        visible = false,
        children = {
            UI.Panel {
                width = 280, paddingVertical = 24, paddingHorizontal = 28,
                backgroundColor = { 30, 32, 45, 240 },
                borderRadius = 12, borderWidth = 1, borderColor = { 80, 85, 110, 180 },
                flexDirection = "column", alignItems = "center", gap = 20,
                children = {
                    UI.Label {
                        text = "确认退出",
                        fontSize = 18, fontColor = { 255, 220, 140, 255 }, fontWeight = "bold",
                    },
                    UI.Label {
                        text = "本轮已出价将正常结算，未出价则视为弃权\n后续轮次将自动弃权",
                        fontSize = 13, fontColor = { 180, 185, 200, 255 },
                        textAlign = "center",
                    },
                    UI.Panel {
                        flexDirection = "row", gap = 16,
                        children = {
                            UI.Button {
                                text = "取消", width = 100, height = 36, fontSize = 14,
                                backgroundColor = { 60, 65, 85, 220 },
                                textColor = { 200, 200, 220, 255 },
                                borderRadius = 8,
                                onClick = function()
                                    AudioManager.PlayClick()
                                    HideExitConfirm()
                                end,
                            },
                            UI.Button {
                                text = "退出", width = 100, height = 36, fontSize = 14,
                                backgroundColor = { 180, 60, 50, 220 },
                                textColor = { 255, 255, 255, 255 },
                                borderRadius = 8,
                                onClick = function()
                                    AudioManager.PlayClick()
                                    HideExitConfirm()
                                    if ClientGame.onReturnToMenu then
                                        ClientGame.onReturnToMenu()
                                    end
                                end,
                            },
                        },
                    },
                },
            },
        },
    }
end

function ShowExitConfirm()
    if not gamePanel_ then return end
    local overlay = gamePanel_:FindById("exitConfirmOverlay")
    if overlay then overlay:SetVisible(true) end
end

function HideExitConfirm()
    if not gamePanel_ then return end
    local overlay = gamePanel_:FindById("exitConfirmOverlay")
    if overlay then overlay:SetVisible(false) end
end

-- ============================================================================
-- 顶部栏（absolute）
-- ============================================================================

function CreateTopBar()
    return UI.Panel {
        id = "topBar",
        position = "absolute",
        top = 0, left = 0, right = 0,
        height = 32,
        backgroundColor = { 0, 0, 0, 140 },
        flexDirection = "row",
        alignItems = "center",
        children = {
            -- 左侧：金币余额 + 设置（复用 CommonUI）
            CommonUI.CreateGoldPanel({
                labelId = "balanceLabel",
                initialText = Shared.FormatMoney(myBalance_),
                onSettings = function()
                    if ClientGame.onOpenSettings then
                        ClientGame.onOpenSettings()
                    end
                end,
            }),
            -- 中间：仓库名 · 难度（居中）
            UI.Panel {
                flexGrow = 1, justifyContent = "center", alignItems = "center",
                children = {
                    UI.Label {
                        id = "warehouseInfoLabel",
                        text = "仓库 · 难度",
                        fontSize = 14,
                        fontColor = { 255, 215, 0, 255 },
                    },
                },
            },
            -- 右侧占位（对称）+ 倍率
            UI.Panel {
                width = 120,
                flexDirection = "row",
                justifyContent = "flex-end",
                alignItems = "center",
                paddingHorizontal = 10,
                children = {
                    UI.Label {
                        id = "roundLabel",
                        text = "",
                        fontSize = 12,
                        fontColor = { 200, 200, 220, 255 },
                    },
                },
            },
        },
    }
end

-- CreateAnimOverlay 已移至 Anim.CreateAnimOverlay()

-- ============================================================================
-- 左栏：玩家列表（22%）
-- ============================================================================

-- ============================================================================
-- 角色技能浮窗
-- ============================================================================

function HideSkillPopup()
    if skillPopup_ then
        skillPopup_:SetVisible(false)
    end
    skillPopupSeat_ = nil
end

function ShowSkillPopup(seatIdx, avatarWidget)
    -- 点击同一个头像则关闭
    if skillPopupSeat_ == seatIdx and skillPopup_ and skillPopup_:IsVisible() then
        HideSkillPopup()
        return
    end

    -- 获取角色信息
    local info = playersInfo_ and (playersInfo_[tostring(seatIdx)] or playersInfo_[seatIdx])
    local charName = info and info.charName or ""
    local charAbility = info and info.charAbility or ""
    local charDesc = info and info.charDesc or ""
    local charAvatar = info and info.charAvatar or ""

    -- 如果服务端信息为空，回退到 MenuData
    if charName == "" then
        local charIdx = ((seatIdx - 1) % #MenuData.CHARACTERS) + 1
        local ch = MenuData.CHARACTERS[charIdx]
        if ch then
            charName = ch.name or ""
            charAbility = ch.ability or ""
            charDesc = ch.description or ""
            charAvatar = ch.avatar or ""
        end
    end

    -- 计算浮窗位置（头像右侧）
    local al = avatarWidget:GetAbsoluteLayoutForHitTest()
    local scale = UI.GetScale()
    local dpr = graphics:GetDPR()
    local screenH = graphics:GetHeight() / dpr / scale
    local popLeft = (al.x + al.w + 4) / scale
    local popTop = al.y / scale
    -- 防止浮窗超出屏幕底部（预估浮窗高度约180，含多行描述）
    local popupEstH = 180
    if popTop + popupEstH > screenH then
        popTop = math.max(0, screenH - popupEstH)
    end

    skillPopupSeat_ = seatIdx

    -- 首次创建浮窗
    if not skillPopup_ then
        skillPopup_ = UI.Panel {
            id = "skillPopup",
            position = "absolute",
            left = popLeft, top = popTop,
            width = 260,
            backgroundColor = { 20, 25, 40, 240 },
            borderWidth = 1,
            borderColor = { 100, 130, 180, 150 },
            borderRadius = 0,
            padding = 8, gap = 6,
            flexDirection = "column",
            children = {
                -- 角色名 + 技能名
                UI.Panel {
                    flexDirection = "row", alignItems = "center", gap = 6,
                    children = {
                        UI.Panel {
                            id = "skillPopupAvatar",
                            width = 28, height = 28,
                            backgroundFit = "cover",
                            borderRadius = 0,
                        },
                        UI.Panel {
                            flexDirection = "column", gap = 1, flexShrink = 1,
                            children = {
                                UI.Label {
                                    id = "skillPopupName",
                                    text = "", fontSize = 12,
                                    fontColor = { 240, 240, 255, 255 },
                                    fontWeight = "bold",
                                },
                                UI.Label {
                                    id = "skillPopupAbility",
                                    text = "", fontSize = 10,
                                    fontColor = { 255, 200, 100, 255 },
                                },
                            },
                        },
                    },
                },
                -- 分割线
                UI.Panel {
                    width = "100%", height = 1,
                    backgroundColor = { 80, 90, 120, 120 },
                },
                -- 技能描述
                UI.Label {
                    id = "skillPopupDesc",
                    text = "", fontSize = 10,
                    fontColor = { 180, 190, 220, 255 },
                    lineHeight = 1.5,
                    width = "100%",
                    whiteSpace = "normal",
                },
            },
        }
        gamePanel_:AddChild(skillPopup_)
    end

    -- 更新内容和位置
    skillPopup_:SetStyle({ left = popLeft, top = popTop })
    local avatarImg = skillPopup_:FindById("skillPopupAvatar")
    if avatarImg then avatarImg:SetStyle({ backgroundImage = charAvatar }) end
    local nameLabel = skillPopup_:FindById("skillPopupName")
    if nameLabel then nameLabel:SetText(charName) end
    local abilityLabel = skillPopup_:FindById("skillPopupAbility")
    if abilityLabel then abilityLabel:SetText(charAbility) end
    local descLabel = skillPopup_:FindById("skillPopupDesc")
    if descLabel then descLabel:SetText(charDesc) end

    skillPopup_:SetVisible(true)
end

function CreatePlayersColumn()
    -- 计算卡片缩放因子
    local dpr = graphics:GetDPR()
    local baseW = graphics:GetWidth() / dpr / UI.GetScale()
    cardScale_ = math.min(1.0, baseW / 800)
    -- 字体缩放：基于单列实际像素宽度（面板22%，6等分，扣除 padding 和 gap）
    local panelW = baseW * 0.22
    local colW = (panelW - cs(6) * 2 - cs(4) * 5) / 6
    -- 基准：单列 34px 时 fontScale=1.0（确保 3 个汉字不溢出）
    cardFontScale_ = math.min(1.0, colW / 34)

    local playerCards = {}
    for i = 1, Config.MAX_PLAYERS do
        table.insert(playerCards, CreatePlayerCard(i))
    end

    return UI.Panel {
        id = "playersColumn",
        width = "22%", height = "100%",
        flexShrink = 1,
        flexDirection = "column",
        gap = cs(4),
        paddingVertical = "2%",
        overflow = "hidden",
        children = playerCards,
    }
end

function CreatePlayerCard(idx)
    local badgeColor = BADGE_COLORS[idx] or { 180, 180, 180, 255 }
    local nickname = PLAYER_NICKNAMES[idx] or ("P" .. idx)

    -- 角色信息（从 MenuData 取，循环使用）
    local charIdx = ((idx - 1) % #MenuData.CHARACTERS) + 1
    local ch = MenuData.CHARACTERS[charIdx]
    local avatarPath = ch and ch.avatar or ""
    local charName = ch and ch.name or ""

    -- 构建 6 等分网格列：头像列 + 5 个轮次列
    local gridColumns = {}

    -- 列 1：头像 + 角色名
    table.insert(gridColumns, UI.Panel {
        flexDirection = "column", alignItems = "center", gap = cs(1),
        flexGrow = 1, flexBasis = 0, flexShrink = 1,
        children = {
            UI.Panel {
                id = "playerAvatar_" .. idx,
                width = "100%", aspectRatio = 1,
                backgroundColor = { 50, 55, 80, 200 },
                borderRadius = 0,
                justifyContent = "center", alignItems = "center",
                cursor = "pointer",
                onClick = (function(seatIdx)
                    return function(self) ShowSkillPopup(seatIdx, self) end
                end)(idx),
                children = {
                    UI.Panel {
                        id = "playerAvatarImg_" .. idx,
                        width = "70%", aspectRatio = 1,
                        backgroundImage = avatarPath,
                        backgroundFit = "cover",
                        borderRadius = 0,
                    },
                },
            },
            UI.Label {
                id = "playerCharName_" .. idx,
                text = charName,
                fontSize = csFont(7),
                fontColor = { 160, 170, 200, 255 },
                numberOfLines = 1, width = "100%", textAlign = "center",
            },
        },
    })

    -- 列 2~6：轮次格 + 出价
    for r = 1, Config.MAX_ROUNDS do
        table.insert(gridColumns, UI.Panel {
            flexDirection = "column", alignItems = "center", gap = cs(1),
            flexGrow = 1, flexBasis = 0, flexShrink = 1,
            children = {
                UI.Panel {
                    id = "pSlot_" .. idx .. "_" .. r,
                    width = "100%", aspectRatio = 1,
                    backgroundColor = { 50, 55, 80, 180 },
                    borderRadius = 0,
                    justifyContent = "center", alignItems = "center",
                    children = {
                        UI.Label {
                            id = "pSlotIcon_" .. idx .. "_" .. r,
                            text = "",
                            fontSize = csFont(11), textAlign = "center",
                        },
                    },
                },
                UI.Label {
                    id = "pSlotBid_" .. idx .. "_" .. r,
                    text = "", fontSize = csFont(9),
                    fontColor = { 150, 155, 170, 255 }, textAlign = "center",
                    width = "100%", numberOfLines = 1,
                },
            },
        })
    end

    -- 高亮条（自己的玩家，由 UpdatePlayerCards 动态设置）
    local highlight = UI.Panel {
        id = "playerHighlight_" .. idx,
        position = "absolute",
        left = 0, top = 0, bottom = 0,
        width = math.max(1, cs(3)),
        backgroundColor = badgeColor,
        visible = false,
    }

    return UI.Panel {
        id = "player_" .. idx,
        flexDirection = "column",
        backgroundColor = { 15, 20, 35, 160 },
        borderRadius = 0,
        padding = cs(6),
        overflow = "hidden",
        flexShrink = 1,
        flexGrow = 1,
        flexBasis = 0,
        children = {
            highlight,
            -- 昵称行（20% 卡片高度）
            UI.Panel {
                flexDirection = "row", alignItems = "center", gap = cs(4), width = "100%",
                height = "20%",
                overflow = "hidden", flexShrink = 0, flexGrow = 0,
                children = {
                    UI.Label {
                        text = tostring(idx),
                        fontSize = csFont(11), fontColor = badgeColor,
                        fontWeight = "bold",
                        flexShrink = 0,
                    },
                    UI.Label {
                        id = "playerName_" .. idx,
                        text = nickname,
                        fontSize = csFont(12),
                        fontColor = { 220, 225, 240, 255 },
                        fontWeight = "bold",
                        flexShrink = 1, numberOfLines = 1,
                        maxWidth = "60%",
                    },
                    UI.Panel { flexGrow = 1 },
                    -- 状态容器（文字 或 金币+金额）
                    UI.Panel {
                        id = "playerStatusBox_" .. idx,
                        flexDirection = "row", alignItems = "center", gap = 0,
                        flexShrink = 0,
                        children = {
                            UI.Label {
                                id = "playerStatus_" .. idx,
                                text = "等待中",
                                fontSize = csFont(8),
                                fontColor = { 140, 140, 160, 255 },
                                numberOfLines = 1,
                            },
                            UI.Panel {
                                id = "playerCoinIcon_" .. idx,
                                width = cs(11), height = cs(11),
                                backgroundImage = "金币.png",
                                backgroundFit = "contain",
                                visible = false,
                            },
                            UI.Panel {
                                id = "playerBidWrapper_" .. idx,
                                width = 0, height = cs(11),
                                overflow = "hidden",
                                flexShrink = 0,
                                children = {
                                    UI.Label {
                                        id = "playerBidAmount_" .. idx,
                                        text = "",
                                        fontSize = csFont(8),
                                        fontColor = { 255, 215, 0, 255 },
                                        marginLeft = cs(3),
                                        numberOfLines = 1,
                                    },
                                },
                            },
                        },
                    },
                },
            },
            -- 网格区（填充剩余 80% 高度，6 等分列）
            UI.Panel {
                flexDirection = "row", gap = cs(4), width = "100%",
                flexGrow = 1, flexShrink = 1, flexBasis = 0,
                alignItems = "flex-start",
                children = gridColumns,
            },
        },
    }
end

-- ============================================================================
-- 中栏：信息面板（44%）
-- ============================================================================

function CreateCenterColumn()
    return UI.Panel {
        id = "centerColumn",
        width = "44%", height = "100%",
        flexShrink = 1,
        flexDirection = "column",
        gap = 0,
        overflow = "visible",
        children = {
            -- 信息面板（回合标题 + 信息流）
            CreateCenterPanel(),
            -- 底部出价/弃权按钮
            CreateBidToolbar(),
            -- 数字键盘浮层（absolute，出价按钮上方）
            CreateActionPanel(),
        },
    }
end

function CreateCenterPanel()
    return UI.Panel {
        id = "centerPanel",
        width = "100%",
        flexGrow = 1,
        flexShrink = 1,
        flexBasis = 0,
        flexDirection = "column",
        overflow = "hidden",
        children = {
            -- 回合标题栏
            UI.Panel {
                width = "100%",
                backgroundColor = { 0, 0, 0, 120 },
                padding = { 6, 12 },
                alignItems = "center",
                flexDirection = "column", gap = 2,
                flexShrink = 0,
                children = {
                    UI.Panel {
                        flexDirection = "row", alignItems = "center", gap = 10,
                        children = {
                            UI.Label {
                                id = "roundTitleLabel",
                                text = "等待开始",
                                fontSize = 15,
                                fontColor = { 220, 225, 240, 255 },
                                fontWeight = "bold",
                            },
                            UI.Label {
                                id = "timerLabel",
                                text = "",
                                fontSize = 16,
                                fontColor = { 255, 80, 80, 255 },
                                fontWeight = "bold",
                            },
                        },
                    },
                },
            },
            -- 信息流外层容器
            UI.Panel {
                width = "100%",
                flexGrow = 1,
                flexBasis = 0,
                flexShrink = 1,
                backgroundColor = { 20, 28, 50, 200 },
                borderRadius = 0,
                padding = 10,
                flexDirection = "column",
                overflow = "hidden",
                justifyContent = "flex-start",
                alignItems = "stretch",
                children = {
                    CreateInfoFeedPanel(),
                },
            },
        },
    }
end

function CreateInfoFeedPanel()
    return UI.ScrollView {
        id = "infoFeedScroll",
        width = "100%",
        flexGrow = 1,
        flexBasis = 0,
        scrollY = true,
        children = {
            UI.Panel {
                id = "messageList",
                width = "100%",
                flexDirection = "column",
                gap = 6,
            },
        },
    }
end

-- bidK 极简风格色板
local KB = {
    bg      = { 18, 20, 28, 250 },
    btn     = { 42, 46, 58, 255 },
    btnHov  = { 58, 62, 76, 255 },
    btnPress= { 80, 85, 100, 255 },
    accent  = { 60, 170, 130, 255 },
    accentH = { 75, 195, 150, 255 },
    accentP = { 95, 215, 170, 255 },
    txtW    = { 230, 235, 245, 255 },
    txtDim  = { 150, 155, 170, 255 },
    gap     = 2,
    radius  = 0,
}

function CreateActionPanel()
    -- 数字键按钮生成
    local function keyBtn(label, w, onPress)
        return UI.Button {
            text = label, width = w or 52, height = 42, fontSize = 15,
            backgroundColor = KB.btn,
            borderRadius = KB.radius,
            textColor = KB.txtW,
            hoverBackgroundColor = KB.btnHov,
            pressedBackgroundColor = KB.btnPress,
            onClick = function() AudioManager.PlayClick() onPress() end,
        }
    end

    return UI.Panel {
        id = "actionPanel",
        position = "absolute",
        bottom = 50,
        left = 0, right = 0,
        maxWidth = 500,
        alignSelf = "center",
        backgroundColor = KB.bg,
        borderRadius = 0,
        padding = 6, gap = 8,
        flexDirection = "row",
        visible = false,
        children = {
            -- 左栏：键盘区
            UI.Panel {
                flexDirection = "row", gap = KB.gap,
                children = {
                    -- 4×3 数字键盘
                    UI.Panel {
                        flexDirection = "column", gap = KB.gap,
                        children = {
                            UI.Panel { flexDirection = "row", gap = KB.gap, children = {
                                keyBtn("1", 52, function() OnKeypadDigit("1") end),
                                keyBtn("2", 52, function() OnKeypadDigit("2") end),
                                keyBtn("3", 52, function() OnKeypadDigit("3") end),
                            }},
                            UI.Panel { flexDirection = "row", gap = KB.gap, children = {
                                keyBtn("4", 52, function() OnKeypadDigit("4") end),
                                keyBtn("5", 52, function() OnKeypadDigit("5") end),
                                keyBtn("6", 52, function() OnKeypadDigit("6") end),
                            }},
                            UI.Panel { flexDirection = "row", gap = KB.gap, children = {
                                keyBtn("7", 52, function() OnKeypadDigit("7") end),
                                keyBtn("8", 52, function() OnKeypadDigit("8") end),
                                keyBtn("9", 52, function() OnKeypadDigit("9") end),
                            }},
                            UI.Panel { flexDirection = "row", gap = KB.gap, children = {
                                keyBtn("0", 52, function() OnKeypadDigit("0") end),
                                keyBtn("00", 52, function() OnKeypadDigit("00") end),
                                keyBtn("000", 52, function() OnKeypadDigit("000") end),
                            }},
                        }
                    },
                    -- 3个竖向功能按钮
                    UI.Panel {
                        flexDirection = "column", gap = KB.gap,
                        width = 56,
                        children = {
                            -- 退格按钮（用图标图片）
                            UI.Panel {
                                width = 56, flexGrow = 1,
                                backgroundImage = "backspace_icon_20260318061717.png",
                                backgroundFit = "contain",
                                backgroundColor = KB.btn,
                                borderRadius = KB.radius,
                                justifyContent = "center", alignItems = "center",
                                cursor = "pointer",
                                hoverStyle = { backgroundColor = KB.btnHov },
                                onClick = function() AudioManager.PlayClick() OnKeypadBackspace() end,
                                onPointerDown = function(_, w) w:SetStyle({ backgroundColor = KB.btnPress }) end,
                                onPointerUp = function(_, w) w:SetStyle({ backgroundColor = KB.btn }) end,
                                onPointerLeave = function(_, w) w:SetStyle({ backgroundColor = KB.btn }) end,
                            },
                            -- ×倍率按钮
                            UI.Panel {
                                id = "keypadMultiplyBtn",
                                width = 56, flexGrow = 2,
                                backgroundColor = KB.accent,
                                borderRadius = KB.radius,
                                justifyContent = "center", alignItems = "center",
                                cursor = "pointer",
                                hoverStyle = { backgroundColor = KB.accentH },
                                onClick = function() AudioManager.PlayClick() OnKeypadMultiply() end,
                                onPointerDown = function(_, w) w:SetStyle({ backgroundColor = KB.accentP }) end,
                                onPointerUp = function(_, w) w:SetStyle({ backgroundColor = KB.accent }) end,
                                onPointerLeave = function(_, w) w:SetStyle({ backgroundColor = KB.accent }) end,
                                children = {
                                    UI.Label {
                                        id = "keypadMultiplyLabel",
                                        text = "×1.0", fontSize = 12,
                                        fontColor = { 255, 255, 255, 255 }, fontWeight = "bold",
                                    },
                                },
                            },
                            -- 清空按钮
                            UI.Panel {
                                width = 56, flexGrow = 1,
                                backgroundColor = KB.btn,
                                borderRadius = KB.radius,
                                justifyContent = "center", alignItems = "center",
                                cursor = "pointer",
                                hoverStyle = { backgroundColor = KB.btnHov },
                                onClick = function() AudioManager.PlayClick() OnKeypadClear() end,
                                onPointerDown = function(_, w) w:SetStyle({ backgroundColor = KB.btnPress }) end,
                                onPointerUp = function(_, w) w:SetStyle({ backgroundColor = KB.btn }) end,
                                onPointerLeave = function(_, w) w:SetStyle({ backgroundColor = KB.btn }) end,
                                children = {
                                    UI.Label { text = "清空", fontSize = 12, fontColor = KB.txtDim },
                                }
                            },
                        }
                    },
                }
            },
            -- 右栏：信息 + 金额 + 确认
            UI.Panel {
                flexDirection = "column", gap = 6,
                flexGrow = 1, flexShrink = 1,
                justifyContent = "space-between",
                children = {
                    -- 倍率规则提示
                    UI.Label {
                        id = "keypadRule",
                        text = "", fontSize = 11,
                        fontColor = KB.txtDim, lineHeight = 1.4,
                    },
                    -- 金额显示
                    UI.Panel {
                        width = "100%",
                        backgroundColor = { 10, 12, 20, 255 },
                        borderRadius = KB.radius, borderWidth = 1,
                        borderColor = { 80, 90, 110, 180 },
                        padding = { 8, 10 },
                        justifyContent = "center", alignItems = "flex-end",
                        children = {
                            UI.Label {
                                id = "keypadAmount",
                                text = "0", fontSize = 22,
                                fontColor = { 255, 220, 100, 255 },
                                fontWeight = "bold",
                            },
                        },
                    },
                    -- 确认出价按钮
                    UI.Button {
                        id = "confirmBidBtn",
                        text = "确认出价",
                        width = "100%", height = 36, fontSize = 13,
                        onClick = function() AudioManager.PlayClick() OnConfirmBid() end,
                    },
                }
            },
            -- 右上角关闭按钮（最后渲染，确保在最上层）
            UI.Panel {
                position = "absolute", right = 2, top = 2,
                width = 22, height = 22,
                backgroundColor = { 60, 60, 80, 200 },
                borderRadius = 11,
                justifyContent = "center", alignItems = "center",
                cursor = "pointer",
                hoverStyle = { backgroundColor = { 100, 60, 60, 255 } },
                onClick = function()
                    local p = gamePanel_:FindById("actionPanel")
                    if p then p:SetVisible(false) end
                end,
                children = {
                    UI.Label { text = "×", fontSize = 14, fontColor = { 200, 200, 220, 255 } },
                },
            },
        },
    }
end

function CreateRevealPanel()
    return UI.Panel {
        id = "revealPanel",
        position = "absolute",
        left = "24%", width = "44%",
        top = "15%",
        flexDirection = "column",
        gap = 4,
        padding = 10,
        backgroundColor = { 35, 25, 50, 235 },
        borderRadius = 0,
        borderWidth = 1,
        borderColor = { 100, 60, 120, 255 },
        visible = false,
        children = {
            UI.Label {
                id = "revealTitle",
                text = "揭示结果",
                fontSize = 15,
                fontColor = { 255, 200, 255, 255 },
            },
            UI.Label {
                id = "revealContent",
                text = "",
                fontSize = 12,
                fontColor = { 200, 200, 220, 255 },
                whiteSpace = "normal",
                width = "100%",
            },
            UI.Label {
                id = "revealResult",
                text = "",
                fontSize = 14,
                fontColor = { 255, 255, 100, 255 },
            },
        }
    }
end

function CreateFinalPanel()
    return UI.Panel {
        id = "finalPanel",
        position = "absolute",
        left = 0, top = 0, width = "100%", height = "100%",
        justifyContent = "center",
        alignItems = "center",
        visible = false,
        children = {
            UI.Panel {
                width = 320,
                flexDirection = "column",
                alignItems = "center",
                gap = 8,
                padding = 14,
                backgroundColor = { 50, 25, 25, 235 },
                borderRadius = 0,
                borderWidth = 1,
                borderColor = { 140, 60, 60, 255 },
                children = {
                    UI.Panel {
                        width = "100%",
                        flexDirection = "row",
                        justifyContent = "space-between",
                        alignItems = "center",
                        children = {
                            UI.Label {
                                id = "finalTitle",
                                text = "最终竞拍",
                                fontSize = 15,
                                fontColor = { 255, 150, 150, 255 },
                            },
                            UI.Label {
                                id = "finalCountdown",
                                text = "倒计时: 8s",
                                fontSize = 16,
                                fontColor = { 255, 80, 80, 255 },
                            },
                        },
                    },
                    UI.Label {
                        id = "finalPrice",
                        text = "当前价: 0",
                        fontSize = 16,
                        fontColor = { 255, 200, 100, 255 },
                    },
                    UI.Label {
                        id = "finalHighBidder",
                        text = "",
                        fontSize = 13,
                        fontColor = { 100, 255, 100, 255 },
                    },
                    UI.Label {
                        id = "finalPlayers",
                        text = "",
                        fontSize = 12,
                        fontColor = { 200, 200, 220, 255 },
                    },
                    UI.Panel {
                        id = "finalBidRow",
                        width = "100%",
                        flexDirection = "row",
                        gap = 4,
                        children = {
                            UI.Button {
                                id = "finalBid1", text = "+1%", fontSize = 12, height = 34, flexGrow = 1,
                                onClick = function() AudioManager.PlayClick() OnFinalBid(1) end,
                            },
                            UI.Button {
                                id = "finalBid5", text = "+5%", fontSize = 12, height = 34, flexGrow = 1,
                                variant = "primary",
                                onClick = function() AudioManager.PlayClick() OnFinalBid(5) end,
                            },
                            UI.Button {
                                id = "finalBid10", text = "+10%", fontSize = 12, height = 34, flexGrow = 1,
                                onClick = function() AudioManager.PlayClick() OnFinalBid(10) end,
                            },
                        },
                    },
                    UI.Button {
                        id = "finalPassBtn",
                        text = "放弃竞拍",
                        width = "100%",
                        height = 32,
                        onClick = function() AudioManager.PlayClick() OnFinalPass() end,
                    },
                },
            },
        }
    }
end

function CreateDebugPanel()
    return UI.Panel {
        id = "debugPanel",
        position = "absolute",
        right = 10, top = 40,
        width = 160,
        flexDirection = "column",
        gap = 4,
        padding = 8,
        backgroundColor = { 30, 30, 30, 220 },
        borderRadius = 4,
        borderWidth = 1,
        borderColor = { 100, 100, 100, 200 },
        visible = false,
        children = {
            UI.Label {
                text = "调试面板 (F8)",
                fontSize = 11,
                fontColor = { 200, 200, 200, 255 },
            },
            UI.Button {
                text = "进入竞拍环节",
                fontSize = 11,
                height = 28,
                backgroundColor = { 180, 60, 60, 220 },
                onClick = function()
                    AudioManager.PlayClick()
                    if serverConnection_ then
                        serverConnection_:SendRemoteEvent(Config.EVENTS.DEBUG_ENTER_FINAL, true)
                        print("[Client] DEBUG: 请求进入竞拍环节")
                    end
                end,
            },
        }
    }
end

-- 结算系统已移至 ClientGameSettlement.lua（通过 Settlement 模块访问）

function CreateBidToolbar()
    return UI.Panel {
        id = "bidToolbar",
        width = "100%", height = 50, flexShrink = 0,
        backgroundColor = { 15, 20, 35, 200 },
        borderRadius = 0,
        flexDirection = "row",
        alignItems = "center",
        justifyContent = "center",
        paddingHorizontal = 12,
        gap = 12,
        children = {
            UI.Button {
                id = "bidBtn",
                text = "出价",
                width = 120, height = 42, fontSize = 14,
                variant = "primary",
                onClick = function() AudioManager.PlayClick() OnPlaceBid() end,
            },
            UI.Button {
                id = "passBtn",
                text = "弃权",
                width = 80, height = 42, fontSize = 13,
                onClick = function() AudioManager.PlayClick() OnPassRound() end,
            },
        },
    }
end

-- ============================================================================
-- 右栏：战利品（34%）
-- ============================================================================

function CreateLootColumn()
    return UI.Panel {
        id = "lootColumn",
        width = "34%", height = "100%",
        flexShrink = 1,
        backgroundColor = { 15, 20, 35, 140 },
        borderColor = { 80, 130, 170, 60 },
        borderWidth = { left = 1 },
        flexDirection = "column",
        overflow = "hidden",
        children = {
            -- 标题栏：战利品 + 预估最低价
            UI.Panel {
                width = "100%",
                flexDirection = "row",
                justifyContent = "space-between",
                alignItems = "center",
                flexShrink = 0,
                padding = { 8, 10 },
                backgroundColor = { 120, 30, 40, 160 },
                children = {
                    UI.Label {
                        text = "战利品",
                        fontSize = 13,
                        fontColor = { 255, 255, 255, 255 },
                        fontWeight = "bold",
                    },
                    UI.Label {
                        id = "estimatedPriceLabel",
                        text = "",
                        fontSize = 10,
                        fontColor = { 255, 220, 100, 255 },
                    },
                },
            },
            -- 网格区域（ScrollView 包裹）
            UI.ScrollView {
                width = "100%",
                flexGrow = 1,
                flexBasis = 0,
                scrollY = true,
                scrollbarInteractive = false,
                children = {
                    GridWidget {
                        id = "gridArea",
                        width = "100%",
                        aspectRatio = Config.GRID_COLS / Config.GRID_ROWS,
                        flexDirection = "column",
                        borderWidth = { left = 1, top = 1 },
                        borderColor = { 80, 130, 170, 60 },
                        onClick = function(self, event) ItemPopup.OnGridItemClick(self, event) end,
                    },
                },
            },
        },
    }
end

-- ============================================================================
-- UI 更新函数
-- ============================================================================

-- 重新计算客户端估价（每次信息更新后调用）
function RecalcEstimate()
    if not estimateItems_ or #estimateItems_ == 0 then return end
    if not clientInfoState_ then return end

    -- 同步 revealLevels_ 到 infoState（客户端的 revealLevels_ 用 item.id 作 key）
    clientInfoState_.itemRevealLevels = {}
    for itemId, level in pairs(revealLevels_) do
        clientInfoState_.itemRevealLevels[itemId] = level
    end

    local minVal, knownCount, totalCount = EstimateValue.Calculate(
        clientInfoState_, warehouseTypeId_, estimateItems_
    )
    estimatedMinValue_ = minVal

    -- 更新 UI
    if gamePanel_ then
        local estLabel = gamePanel_:FindById("estimatedPriceLabel")
        if estLabel then
            if estimatedMinValue_ > 0 then
                estLabel:SetText("预估最低价: " .. Shared.FormatMoney(estimatedMinValue_))
            else
                estLabel:SetText("")
            end
        end
    end
end

-- 预缓存的颜色表（避免每帧创建）
local _timerColorRed = { 255, 80, 80, 255 }
local _timerColorYellow = { 255, 200, 80, 255 }

function UpdateTopBar()
    if not gamePanel_ then return end

    if _topBar.balance then
        _topBar.balance:SetText(Shared.FormatMoney(myBalance_))
    end

    -- 仓库名 · 难度
    if _topBar.warehouse then
        local wn = warehouseName_ ~= "" and warehouseName_ or "仓库"
        local dl = diffLabel_ ~= "" and diffLabel_ or "难度"
        _topBar.warehouse:SetText(wn .. " · " .. dl)
    end

    -- 回合标题
    if _topBar.roundTitle then
        if gameState_ == "WAITING" then
            _topBar.roundTitle:SetText("等待开始")
        elseif gameState_ == "SHOWING_LOOT" then
            _topBar.roundTitle:SetText("查看战利品")
        elseif gameState_ == "BIDDING" then
            _topBar.roundTitle:SetText("第 " .. currentRound_ .. " 轮")
        elseif gameState_ == "REVEALING" then
            _topBar.roundTitle:SetText("第 " .. currentRound_ .. " 轮 揭示")
        elseif gameState_ == "FINAL_AUCTION" then
            _topBar.roundTitle:SetText("最终竞拍")
        elseif gameState_ == "SETTLEMENT" then
            _topBar.roundTitle:SetText("结算")
        end
    end

    if _topBar.timer then
        if gameState_ == "BIDDING" or gameState_ == "SHOWING_LOOT" then
            local t = math.max(0, math.ceil(roundTimer_))
            _topBar.timer:SetText(tostring(t))
            _topBar.timer:SetFontColor(t <= 10 and _timerColorRed or _timerColorYellow)
        else
            _topBar.timer:SetText("")
        end
    end

    if _topBar.round then
        if gameState_ == "BIDDING" then
            _topBar.round:SetText("倍率: " .. string.format("%.1f", currentMultiplier_) .. "x")
        else
            _topBar.round:SetText("")
        end
    end

    -- 预估价
    if _topBar.estimate then
        if estimatedMinValue_ > 0 then
            _topBar.estimate:SetText("预估最低价: " .. Shared.FormatMoney(estimatedMinValue_))
        else
            _topBar.estimate:SetText("")
        end
    end
end

-- 预缓存的样式表（避免每次调用创建）
local _statusColorWaiting = { 140, 140, 160, 255 }
local _slotBorderOff = { borderWidth = 0 }

function UpdatePlayerStatuses()
    if not gamePanel_ then return end
    for i = 1, Config.MAX_PLAYERS do
        local pw = _playerWidgets[i]
        if not pw then goto continue end

        local action = playerActions_[i]
        if action == "bid" or action == "pass" then
            if pw.status then pw.status:SetText("") end
            if pw.coinIcon then pw.coinIcon:SetVisible(true) end
            if pw.bidWrapper then pw.bidWrapper:SetStyle({ width = 0 }) end
        else
            if pw.status then
                pw.status:SetText("等待中")
                pw.status:SetFontColor(_statusColorWaiting)
            end
            if pw.coinIcon then pw.coinIcon:SetVisible(false) end
            if pw.bidWrapper then pw.bidWrapper:SetStyle({ width = 0 }) end
        end

        -- 更新轮次格边框
        if currentRound_ > 0 then
            for r = 1, Config.MAX_ROUNDS do
                local slot = pw.slots[r]
                if slot then
                    if r == currentRound_ then
                        local bc = BADGE_COLORS[i] or { 180, 180, 180, 255 }
                        slot:SetStyle({ borderWidth = 1, borderColor = { bc[1], bc[2], bc[3], 200 } })
                    else
                        slot:SetStyle(_slotBorderOff)
                    end
                end
            end
        end
        ::continue::
    end
end

function ShowPanel(panelId)
    if not gamePanel_ then return end
    local names = { "actionPanel", "revealPanel", "finalPanel" }
    for _, name in ipairs(names) do
        local panel = gamePanel_:FindById(name)
        if panel then
            panel:SetVisible(name == panelId)
        end
    end

    -- 出价/弃权工具栏：只在竞拍阶段显示
    local toolbar = gamePanel_:FindById("bidToolbar")
    if toolbar then
        toolbar:SetVisible(panelId == "actionPanel" or panelId == nil)
    end

    -- 结算面板：动态移除/插入（不用 SetVisible）
    -- 重构后 gamePanel_ 本身就是 row 容器，不再有 contentContainer
    local container = gamePanel_
    local isSettle = (panelId == "settlement")

    if isSettle then
        -- 移除竞拍面板
        local playersCol = gamePanel_:FindById("playersColumn")
        local centerCol = gamePanel_:FindById("centerColumn")
        if playersCol then container:RemoveChild(playersCol) end
        if centerCol then container:RemoveChild(centerCol) end
        -- 插入结算面板（在 lootColumn 前面，即位置 1 和 2）
        local sLeftCol = Settlement.GetSettleLeftCol()
        local sCenterCol = Settlement.GetSettleCenterCol()
        container:InsertChild(sLeftCol, 1)
        container:InsertChild(sCenterCol, 2)
    else
        -- 移除结算面板（如果存在）
        local sLeftCol = Settlement.GetSettleLeftCol()
        local sCenterCol = Settlement.GetSettleCenterCol()
        if sLeftCol and sLeftCol.parent then
            container:RemoveChild(sLeftCol)
        end
        if sCenterCol and sCenterCol.parent then
            container:RemoveChild(sCenterCol)
        end
        -- 恢复竞拍面板（如果不在树中）
        local playersCol = gamePanel_:FindById("playersColumn")
        local centerCol = gamePanel_:FindById("centerColumn")
        if not playersCol then
            container:InsertChild(CreatePlayersColumn(), 1)
        end
        if not centerCol then
            container:InsertChild(CreateCenterColumn(), 2)
        end
    end
end

-- MSG_STYLES / AddMessage / UpdateMessageList / QueueAnimMessage / UpdateInfoAnim
-- 已移至 ClientGameAnimations.lua（通过 Anim 模块访问）

-- 本地转发函数（保持旧调用点兼容）
local function AddMessage(text, msgType, title, avatar) Anim.AddMessage(text, msgType, title, avatar) end
local function QueueAnimMessage(text, msgType, title, avatar) Anim.QueueAnimMessage(text, msgType, title, avatar) end
local function UpdateMessageList() Anim.UpdateMessageList() end

-- ============================================================================
-- 出价操作
-- ============================================================================

-- ============================================================================
-- 数字键盘操作
-- ============================================================================

function OnKeypadDigit(digit)
    if keypadInput_ == "" or keypadInput_ == "0" then
        -- 当前为0，非零数字替换，零数字保持
        if digit == "0" or digit == "00" or digit == "000" then
            keypadInput_ = "0"
            UpdateKeypadDisplay()
            return
        end
        keypadInput_ = digit
    else
        keypadInput_ = keypadInput_ .. digit
    end
    -- 限制长度防溢出
    if #keypadInput_ > 10 then
        keypadInput_ = keypadInput_:sub(1, 10)
    end
    UpdateKeypadDisplay()
end

function OnKeypadBackspace()
    if #keypadInput_ > 1 then
        keypadInput_ = keypadInput_:sub(1, -2)
    else
        keypadInput_ = ""
    end
    UpdateKeypadDisplay()
end

function OnKeypadClear()
    keypadInput_ = ""
    UpdateKeypadDisplay()
end

function OnKeypadMultiply()
    local val = tonumber(keypadInput_) or 0
    if val <= 0 or currentMultiplier_ <= 0 then return end
    local newVal = math.floor(val * currentMultiplier_)
    keypadInput_ = tostring(newVal)
    UpdateKeypadDisplay()
end

function UpdateKeypadDisplay()
    if not gamePanel_ then return end
    local amountLabel = gamePanel_:FindById("keypadAmount")
    if amountLabel then
        local val = tonumber(keypadInput_) or 0
        if val == 0 then
            amountLabel:SetText("0")
        else
            amountLabel:SetText(Shared.FormatMoney(val))
        end
    end
end

function OnConfirmBid()
    if hasBid_ then return end

    local amount = tonumber(keypadInput_) or 0
    if amount <= 0 then
        print("[Client] 出价金额必须大于0")
        return
    end
    if amount > myBalance_ then
        print("[Client] 出价不能超过余额 ¥" .. Shared.FormatMoney(myBalance_))
        return
    end

    hasBid_ = true
    myBidAmount_ = amount
    AudioManager.PlaySFX("bid_place")

    local data = VariantMap()
    data["Amount"] = Variant(myBidAmount_)
    serverConnection_:SendRemoteEvent(Config.EVENTS.PLACE_BID, true, data)
    print("[Client] 你出价了 ¥" .. Shared.FormatMoney(myBidAmount_))

    -- 隐藏键盘
    local actionPanel = gamePanel_:FindById("actionPanel")
    if actionPanel then actionPanel:SetVisible(false) end

    local bidBtn = gamePanel_:FindById("bidBtn")
    if bidBtn then bidBtn:SetDisabled(true) end
    local passBtn = gamePanel_:FindById("passBtn")
    if passBtn then passBtn:SetDisabled(true) end
end

function OnPlaceBid()
    if hasBid_ then return end
    -- 切换键盘面板显示/隐藏
    local actionPanel = gamePanel_:FindById("actionPanel")
    if actionPanel then
        actionPanel:SetVisible(not actionPanel:IsVisible())
    end
end

function OnPassRound()
    if hasBid_ then return end
    hasBid_ = true
    AudioManager.PlaySFX("bid_place")

    -- 隐藏键盘
    local actionPanel = gamePanel_:FindById("actionPanel")
    if actionPanel then actionPanel:SetVisible(false) end

    serverConnection_:SendRemoteEvent(Config.EVENTS.PASS_ROUND, true)
    print("[Client] 你选择了弃权")

    local bidBtn = gamePanel_:FindById("bidBtn")
    if bidBtn then bidBtn:SetDisabled(true) end
    local passBtn = gamePanel_:FindById("passBtn")
    if passBtn then passBtn:SetDisabled(true) end
end

function OnFinalBid(tier)
    if not finalImIn_ then return end

    local data = VariantMap()
    data["Tier"] = Variant(tier)
    serverConnection_:SendRemoteEvent(Config.EVENTS.FINAL_BID, true, data)

    local newBid = math.floor(finalPrice_ * (1 + tier / 100))
    newBid = math.max(newBid, finalPrice_ + Config.GAME.MinBidIncrement)
    print("[Client] 最终竞拍加价 +" .. tier .. "% → ¥" .. Shared.FormatMoney(newBid))
    -- 按钮保持可用，允许连续出价
end

function OnFinalPass()
    if not finalImIn_ then return end

    serverConnection_:SendRemoteEvent(Config.EVENTS.FINAL_PASS, true)
    print("[Client] 你放弃了最终竞拍")

    finalImIn_ = false
    -- 禁用所有按钮（已退出竞拍）
    local ids = { "finalBid1", "finalBid5", "finalBid10", "finalPassBtn" }
    for _, id in ipairs(ids) do
        local btn = gamePanel_:FindById(id)
        if btn then btn:SetDisabled(true) end
    end
    -- 更新标题为观战模式
    local title = gamePanel_:FindById("finalTitle")
    if title then title:SetText("最终竞拍（观战）") end
end

-- ============================================================================
-- 服务端事件处理
-- ============================================================================

function ClientGame.SetDiffLabel(label)
    diffLabel_ = label or ""
end

-- 提前设置仓库和玩家信息（多仓库区域动画期间 RoundInfo 可能先到达）
function ClientGame.SetWarehouseInfo(name, typeId, playersJson)
    warehouseName_ = name or ""
    warehouseTypeId_ = typeId or ""
    if playersJson and playersJson ~= "" and not next(playersInfo_) then
        playersInfo_ = Shared.Decode(playersJson)
    end
end

function ClientGame.HandleGameStart(eventType, eventData)
    local data = {
        itemsJson = eventData:GetString("ItemsJson", ""),
        totalValue = eventData:GetInt("TotalValue", 0),
        warehouseName = eventData:GetString("WarehouseName", ""),
        warehouseType = eventData:GetString("WarehouseType", ""),
        playersJson = eventData:GetString("PlayersJson", ""),
    }
    ClientGame.HandleGameStartFromData(data)
end

-- 从纯 Lua 表启动游戏（支持延迟回调，避免 C++ VariantMap 被回收）
function ClientGame.HandleGameStartFromData(data)
    local itemsJson = data.itemsJson
    totalValue_ = data.totalValue
    items_ = Shared.Decode(itemsJson)

    -- 保存仓库信息
    warehouseName_ = data.warehouseName or ""
    warehouseTypeId_ = data.warehouseType or ""
    if data.diffLabel then diffLabel_ = data.diffLabel end

    -- 构建适配 EstimateValue 的 items 列表（字段映射）
    estimateItems_ = {}
    for _, item in ipairs(items_) do
        estimateItems_[#estimateItems_ + 1] = {
            idx = item.id,
            rarity = item.quality,
            w = item.gridW,
            h = item.gridH,
            realValue = item.price,
            name = item.name,
        }
    end
    -- 初始化客户端估价状态
    clientInfoState_ = { publicInfos = {}, skillInfos = {}, itemRevealLevels = {} }
    estimatedMinValue_ = 0
    RecalcEstimate()

    -- 解析玩家角色信息
    local playersJsonStr = data.playersJson or ""
    if playersJsonStr ~= "" then
        playersInfo_ = Shared.Decode(playersJsonStr)
        UpdatePlayerCards()
    end

    gameState_ = "BIDDING"
    nvgPreloadPending_ = true  -- 标记需要在下一帧 NanoVGRender 中预加载图片

    print("[Client] 游戏开始！仓库: " .. warehouseName_ .. " (" .. warehouseTypeId_ .. ") 战利品总价值: ¥" .. Shared.FormatMoney(totalValue_) .. " (" .. #items_ .. "件物品)")
    UpdateTopBar()
    print("[Client] Game start: " .. #items_ .. " items, value: " .. totalValue_)
end

function UpdatePlayerCards()
    if not gamePanel_ or not playersInfo_ then return end
    for seatId, info in pairs(playersInfo_) do
        local seatIdx = tonumber(seatId) or seatId
        -- 使用服务端分配的随机昵称，回退到角色名
        local displayName = info.nickname or info.charName or ("P" .. seatIdx)

        -- 更新 PLAYER_NICKNAMES 以便其他地方引用
        PLAYER_NICKNAMES[seatIdx] = displayName

        -- 更新卡片上的昵称 Label
        local nameLabel = gamePanel_:FindById("playerName_" .. seatIdx)
        if nameLabel then
            nameLabel:SetText(displayName)
        end

        -- 更新头像（设置内层图片元素）
        local avatarPath = info.charAvatar or ""
        if avatarPath ~= "" then
            local avatarImg = gamePanel_:FindById("playerAvatarImg_" .. seatIdx)
            if avatarImg then
                avatarImg:SetStyle({ backgroundImage = avatarPath })
            end
        end

        -- 更新角色名
        local charNameLabel = gamePanel_:FindById("playerCharName_" .. seatIdx)
        if charNameLabel then
            charNameLabel:SetText(info.charName or "")
        end
    end

    -- 更新高亮条：只高亮自己的座位
    for i = 1, Config.MAX_PLAYERS do
        local highlight = gamePanel_:FindById("playerHighlight_" .. i)
        if highlight then
            highlight:SetVisible(i == mySeatId_)
        end
    end
end

-- ============================================================================
-- 信息揭示处理
-- ============================================================================

function ClientGame.HandleRoundInfo(eventType, eventData)
    local infoJsonStr = eventData["InfoJson"]:GetString()
    if not infoJsonStr or infoJsonStr == "" then return end

    local info = Shared.Decode(infoJsonStr)
    if not info then return end

    local round = info.round or 0
    print("[Client] Received round " .. round .. " info")

    -- 仓库卡片标题和头像（公开信息用）
    local whTitle = warehouseName_ ~= "" and (warehouseName_ .. ":竞拍信息") or "竞拍信息"
    local whAvatar = WAREHOUSE_AVATARS[warehouseTypeId_] or ""

    -- 处理公开信息（走动画队列）
    if info.publics and #info.publics > 0 then
        for _, pub in ipairs(info.publics) do
            QueueAnimMessage(pub.text, "public", whTitle, whAvatar)
            -- 更新物品揭示等级（立即生效，不等动画结束）
            ApplyReveals(pub.reveals)
        end
    end

    -- 处理私密线索（角色能力，走动画队列）
    if info.skill then
        local charName = ""
        local charAbility = ""
        local charAvatar = ""
        local myInfo = playersInfo_ and (playersInfo_[tostring(mySeatId_)] or playersInfo_[mySeatId_])
        if myInfo then
            charName = myInfo.charName or ""
            charAbility = myInfo.charAbility or ""
            charAvatar = myInfo.charAvatar or ""
        end

        local skillTitle = charName ~= "" and (charName .. ":" .. (charAbility ~= "" and charAbility or "能力")) or "角色能力"
        QueueAnimMessage(info.skill.text, "skill", skillTitle, charAvatar)
        ApplyReveals(info.skill.reveals)

        -- 附加线索
        if info.skill.extras then
            for _, extra in ipairs(info.skill.extras) do
                QueueAnimMessage(extra.text, "skill", skillTitle, charAvatar)
                ApplyReveals(extra.reveals)
            end
        end
    end

    -- 收集信息到 clientInfoState_ 并重新计算估价
    if clientInfoState_ then
        if info.publics then
            for _, pub in ipairs(info.publics) do
                clientInfoState_.publicInfos[#clientInfoState_.publicInfos + 1] = pub
            end
        end
        if info.skill then
            clientInfoState_.skillInfos[#clientInfoState_.skillInfos + 1] = info.skill
            if info.skill.extras then
                for _, extra in ipairs(info.skill.extras) do
                    clientInfoState_.skillInfos[#clientInfoState_.skillInfos + 1] = extra
                end
            end
        end
        RecalcEstimate()
    end
end

function ApplyReveals(reveals)
    if not reveals then return end
    for _, rev in ipairs(reveals) do
        local idx = rev.itemIdx
        local level = rev.targetLevel or 0
        -- 只升级，不降级
        if not revealLevels_[idx] or revealLevels_[idx] < level then
            revealLevels_[idx] = level
        end
    end
end

function ClientGame.HandleRoundStart(eventType, eventData)
    currentRound_ = eventData["Round"]:GetInt()
    roundDuration_ = eventData["Duration"]:GetInt()
    roundTimer_ = roundDuration_
    currentMultiplier_ = eventData["Multiplier"]:GetFloat()

    gameState_ = "BIDDING"
    hasBid_ = false
    playerActions_ = {}
    revealAnimPlaying_ = false

    ShowPanel(nil)  -- 只显示工具栏，键盘默认隐藏
    keypadInput_ = ""
    UpdateKeypadDisplay()

    -- 更新键盘上的倍率信息
    local keypadMulLabel = gamePanel_:FindById("keypadMultiplyLabel")
    if keypadMulLabel then
        keypadMulLabel:SetText("×" .. string.format("%.1f", currentMultiplier_))
    end
    local keypadRule = gamePanel_:FindById("keypadRule")
    if keypadRule then
        keypadRule:SetText("胜出: 最高价 >= 第2名 ×" .. string.format("%.1f", currentMultiplier_))
    end

    local bidBtn = gamePanel_:FindById("bidBtn")
    if bidBtn then bidBtn:SetDisabled(false) end
    local passBtn = gamePanel_:FindById("passBtn")
    if passBtn then passBtn:SetDisabled(false) end

    UpdateTopBar()
    UpdatePlayerStatuses()
    lastTickSecond_ = -1
    AudioManager.PlaySFX("round_start")
    print("[Client] 第 " .. currentRound_ .. " 轮开始 (" .. roundDuration_ .. "秒) 倍率: " .. currentMultiplier_ .. "x")
end

function ClientGame.HandlePlayerAction(eventType, eventData)
    local seatId = eventData["SeatId"]:GetInt()
    local action = eventData["Action"]:GetString()

    playerActions_[seatId] = action
    UpdatePlayerStatuses()

    local name = (seatId == mySeatId_) and "你" or ("P" .. seatId)
    if seatId ~= mySeatId_ then
        print("[Client] " .. name .. " " .. action)
    end
end

function ClientGame.HandleRoundReveal(eventType, eventData)
    gameState_ = "REVEALING"

    local bidsJson = eventData["BidsJson"]:GetString()
    revealBids_ = Shared.Decode(bidsJson)
    local round = eventData["Round"]:GetInt()
    revealMultiplier_ = eventData["Multiplier"]:GetFloat()
    local hasWinner = eventData["HasWinner"]:GetBool()

    ShowPanel(nil)  -- 不显示揭示面板，回到默认状态
    UpdateTopBar()

    -- 记录胜者信息（动画完成后用）
    if hasWinner then
        revealWinner_ = eventData["Winner"]:GetInt()
    else
        revealWinner_ = -1
    end
    revealHasWinner_ = hasWinner
    revealTiedJson_ = hasWinner and "" or eventData:GetString("TiedJson", "")
    revealRound_ = round

    -- 初始化所有玩家的揭示状态：金币显示+金额容器宽度0
    for i = 1, Config.MAX_PLAYERS do
        local statusLabel = gamePanel_:FindById("playerStatus_" .. i)
        local coinIcon = gamePanel_:FindById("playerCoinIcon_" .. i)
        local bidWrapper = gamePanel_:FindById("playerBidWrapper_" .. i)
        local bidAmount = gamePanel_:FindById("playerBidAmount_" .. i)

        local bid = revealBids_[i] or 0
        -- 所有玩家：金币可见，文字清空，金额容器宽度0
        if statusLabel then statusLabel:SetText("") end
        if coinIcon then coinIcon:SetVisible(true) end
        if bidWrapper then bidWrapper:SetStyle({ width = 0 }) end
        if bid > 0 then
            -- 出价玩家：预设金额文字（金色，金币图标已在旁边）
            if bidAmount then
                bidAmount:SetText(Shared.FormatMoney(bid))
                bidAmount:SetFontColor({ 255, 215, 0, 255 })
            end
        else
            -- 弃权玩家：预设弃权文字（红色）
            if bidAmount then
                bidAmount:SetText("弃权")
                bidAmount:SetFontColor({ 255, 100, 100, 255 })
            end
        end
    end

    -- 启动从上到下依次揭示动画
    revealAnimPlaying_ = true
    revealAnimIndex_ = 0
    revealAnimTimer_ = 0

    print("[Client] 第" .. round .. "轮揭示开始 (动画)")
end

-- 揭示动画：从上到下依次，金额容器宽度平滑展开
function UpdateRevealAnim(dt)
    if not revealAnimPlaying_ then return end
    if not gamePanel_ then return end

    revealAnimTimer_ = revealAnimTimer_ + dt

    -- 还没开始第一个玩家
    if revealAnimIndex_ == 0 then
        StartRevealForNextPlayer()
        return
    end

    local i = revealAnimIndex_
    local bid = revealBids_[i] or 0

    -- 平滑展开金额容器宽度（出价和弃权都做动画）
    if revealAnimTargetW_ > 0 then
        local expandTime = revealAnimTimer_ - REVEAL_EXPAND_DELAY
        if expandTime > 0 then
            local progress = math.min(expandTime / REVEAL_EXPAND_DURATION, 1.0)
            -- easeOutCubic 缓动
            local ease = 1.0 - (1.0 - progress) ^ 3
            local currentW = math.floor(ease * revealAnimTargetW_)
            local bidWrapper = gamePanel_:FindById("playerBidWrapper_" .. i)
            if bidWrapper then
                bidWrapper:SetStyle({ width = currentW })
            end
        end
    end

    -- 当前玩家时间结束，切换到下一个
    if revealAnimTimer_ >= REVEAL_PLAYER_DURATION then
        -- 动画结束：切换为自适应宽度，避免截断
        local bidWrapper = gamePanel_:FindById("playerBidWrapper_" .. i)
        if bidWrapper then
            bidWrapper:SetStyle({ width = "auto" })
        end

        if revealAnimIndex_ >= Config.MAX_PLAYERS then
            revealAnimPlaying_ = false
            OnRevealAnimComplete()
        else
            StartRevealForNextPlayer()
        end
    end
end

-- 开始下一个玩家的揭示动画
function StartRevealForNextPlayer()
    revealAnimIndex_ = revealAnimIndex_ + 1
    revealAnimTimer_ = 0

    local i = revealAnimIndex_
    local bid = revealBids_[i] or 0

    if bid > 0 then
        -- 估算金额文字宽度：fontSize=csFont(10)，每字节约 cs(7)px + marginLeft + 余量
        local text = Shared.FormatMoney(bid)
        revealAnimTargetW_ = #text * cs(7) + cs(10)
    else
        -- 弃权玩家：估算"弃权"文字宽度（2个中文字 + margin + 余量）
        revealAnimTargetW_ = cs(36)
    end
    AudioManager.PlaySFX("timer_tick")
end

-- 揭示动画完成后的结果处理
function OnRevealAnimComplete()
    local round = revealRound_ or currentRound_

    -- 存储出价历史并更新轮次格下方的出价标签
    for i = 1, Config.MAX_PLAYERS do
        if not bidHistory_[i] then bidHistory_[i] = {} end
        local bid = revealBids_[i] or 0
        bidHistory_[i][round] = bid
        local bidLabel = gamePanel_ and gamePanel_:FindById("pSlotBid_" .. i .. "_" .. round)
        if bidLabel then
            if bid > 0 then
                bidLabel:SetText(Shared.FormatMoney(bid))
                bidLabel:SetFontColor({ 255, 220, 140, 255 })
            else
                bidLabel:SetText("弃")
                bidLabel:SetFontColor({ 255, 100, 100, 180 })
            end
        end
    end

    -- 计算最高/次高出价
    local sortedBids = {}
    for i = 1, Config.MAX_PLAYERS do
        local bid = revealBids_[i] or 0
        if bid > 0 then
            table.insert(sortedBids, bid)
        end
    end
    table.sort(sortedBids, function(a, b) return a > b end)
    local highest = sortedBids[1] or 0
    local secondHighest = sortedBids[2] or 0

    -- 更新揭示面板文本
    local lines = {}
    for i = 1, Config.MAX_PLAYERS do
        local bid = revealBids_[i] or 0
        local name = (i == mySeatId_) and "你" or ("P" .. i)
        if bid > 0 then
            local mark = (bid == highest) and " ★" or ""
            table.insert(lines, name .. ": " .. Shared.FormatMoney(bid) .. mark)
        else
            table.insert(lines, name .. ": 弃权")
        end
    end

    local content = gamePanel_:FindById("revealContent")
    if content then
        content:SetText(table.concat(lines, "\n"))
    end

    local resultLabel = gamePanel_:FindById("revealResult")
    if resultLabel then
        if revealHasWinner_ then
            local winnerName = (revealWinner_ == mySeatId_) and "你" or ("P" .. revealWinner_)
            resultLabel:SetText("胜出: " .. winnerName .. "!")
            resultLabel:SetFontColor({ 100, 255, 100, 255 })
            if revealWinner_ == mySeatId_ then
                AudioManager.PlaySFX("bid_success")
            end
            print("[Client] 第" .. round .. "轮: " .. winnerName .. " 胜出!")
        else
            if revealTiedJson_ ~= "" then
                resultLabel:SetText("平局！进入最终竞拍")
                resultLabel:SetFontColor({ 255, 150, 100, 255 })
                print("[Client] 第" .. round .. "轮平局，进入最终竞拍!")
            else
                resultLabel:SetText("无人胜出，进入下一轮")
                resultLabel:SetFontColor({ 255, 255, 100, 255 })
                if secondHighest > 0 then
                    print(string.format("[Client] 第%d轮: 最高¥%s vs 次高¥%s×%.1f=¥%s 未满足",
                        round,
                        Shared.FormatMoney(highest),
                        Shared.FormatMoney(secondHighest),
                        revealMultiplier_,
                        Shared.FormatMoney(math.floor(secondHighest * revealMultiplier_))
                    ))
                else
                    print("[Client] 第" .. round .. "轮: 无人出价")
                end
            end
        end
    end
end

function ClientGame.HandleFinalStart(eventType, eventData)
    gameState_ = "FINAL_AUCTION"

    local playersJson = eventData["PlayersJson"]:GetString()
    finalPlayers_ = Shared.Decode(playersJson)
    finalPrice_ = eventData["BasePrice"]:GetInt()
    finalCountdown_ = eventData["Countdown"]:GetInt()
    finalHighestSeat_ = nil

    ShowPanel("finalPanel")
    UpdateTopBar()

    finalImIn_ = false
    for _, seatId in ipairs(finalPlayers_) do
        if seatId == mySeatId_ then finalImIn_ = true; break end
    end

    -- 更新标题
    local title = gamePanel_:FindById("finalTitle")
    if title then
        title:SetText(finalImIn_ and "最终竞拍" or "最终竞拍（观战）")
    end

    -- 更新倒计时
    local cdLabel = gamePanel_:FindById("finalCountdown")
    if cdLabel then
        cdLabel:SetText("倒计时: " .. math.ceil(finalCountdown_) .. "s")
    end

    local priceLabel = gamePanel_:FindById("finalPrice")
    if priceLabel then
        priceLabel:SetText("当前价: " .. Shared.FormatMoney(finalPrice_))
    end

    -- 最高出价者（刚开始没有）
    local bidderLabel = gamePanel_:FindById("finalHighBidder")
    if bidderLabel then
        bidderLabel:SetText("")
    end

    local playersLabel = gamePanel_:FindById("finalPlayers")
    if playersLabel then
        local names = {}
        for _, seatId in ipairs(finalPlayers_) do
            table.insert(names, (seatId == mySeatId_) and "你" or ("P" .. seatId))
        end
        playersLabel:SetText("参与者: " .. table.concat(names, ", "))
    end

    local ids = { "finalBid1", "finalBid5", "finalBid10", "finalPassBtn" }
    for _, id in ipairs(ids) do
        local btn = gamePanel_:FindById(id)
        if btn then btn:SetDisabled(not finalImIn_) end
    end

    print("[Client] 最终竞拍开始！底价: ¥" .. Shared.FormatMoney(finalPrice_)
        .. " 倒计时: " .. finalCountdown_ .. "s")
end

function ClientGame.HandleFinalUpdate(eventType, eventData)
    -- 保留兼容旧的 FINAL_UPDATE 事件（结算前的最终更新）
    finalPrice_ = eventData["Price"]:GetInt()
    local playersJson = eventData["PlayersJson"]:GetString()
    finalPlayers_ = Shared.Decode(playersJson)

    local priceLabel = gamePanel_:FindById("finalPrice")
    if priceLabel then
        priceLabel:SetText("当前价: " .. Shared.FormatMoney(finalPrice_))
    end

    local playersLabel = gamePanel_:FindById("finalPlayers")
    if playersLabel then
        local names = {}
        for _, seatId in ipairs(finalPlayers_) do
            table.insert(names, (seatId == mySeatId_) and "你" or ("P" .. seatId))
        end
        playersLabel:SetText("参与者: " .. table.concat(names, ", "))
    end

    local imIn = false
    for _, seatId in ipairs(finalPlayers_) do
        if seatId == mySeatId_ then imIn = true; break end
    end

    local ids = { "finalBid1", "finalBid5", "finalBid10", "finalPassBtn" }
    for _, id in ipairs(ids) do
        local btn = gamePanel_:FindById(id)
        if btn then btn:SetDisabled(not imIn) end
    end

    print("[Client] 最终竞拍更新: 当前价 ¥" .. Shared.FormatMoney(finalPrice_) .. " (" .. #finalPlayers_ .. "人竞拍)")
end

function ClientGame.HandleFinalBidUpdate(eventType, eventData)
    finalPrice_ = eventData["Price"]:GetInt()
    finalHighestSeat_ = eventData["HighestSeat"]:GetInt()
    if finalHighestSeat_ == 0 then finalHighestSeat_ = nil end
    local countdown = eventData["Countdown"]:GetInt()
    finalCountdown_ = countdown  -- 重置客户端倒计时

    local playersJson = eventData["PlayersJson"]:GetString()
    finalPlayers_ = Shared.Decode(playersJson)

    -- 更新价格
    local priceLabel = gamePanel_:FindById("finalPrice")
    if priceLabel then
        priceLabel:SetText("当前价: " .. Shared.FormatMoney(finalPrice_))
    end

    -- 更新最高出价者
    local bidderLabel = gamePanel_:FindById("finalHighBidder")
    if bidderLabel then
        if finalHighestSeat_ then
            local name = (finalHighestSeat_ == mySeatId_) and "你" or ("P" .. finalHighestSeat_)
            bidderLabel:SetText("最高出价: " .. name)
            bidderLabel:SetFontColor(
                (finalHighestSeat_ == mySeatId_)
                    and { 100, 255, 100, 255 }
                    or { 255, 200, 100, 255 }
            )
        else
            bidderLabel:SetText("")
        end
    end

    -- 更新倒计时显示
    local cdLabel = gamePanel_:FindById("finalCountdown")
    if cdLabel then
        cdLabel:SetText("倒计时: " .. math.ceil(finalCountdown_) .. "s")
    end

    -- 更新参与者列表
    local playersLabel = gamePanel_:FindById("finalPlayers")
    if playersLabel then
        local names = {}
        for _, seatId in ipairs(finalPlayers_) do
            table.insert(names, (seatId == mySeatId_) and "你" or ("P" .. seatId))
        end
        playersLabel:SetText("参与者: " .. table.concat(names, ", "))
    end

    -- 检查自己是否还在竞拍中
    local stillIn = false
    for _, seatId in ipairs(finalPlayers_) do
        if seatId == mySeatId_ then stillIn = true; break end
    end
    if not stillIn and finalImIn_ then
        -- 被服务端移除（可能余额不足等）
        finalImIn_ = false
        local title = gamePanel_:FindById("finalTitle")
        if title then title:SetText("最终竞拍（观战）") end
    end

    -- 更新按钮状态
    local ids = { "finalBid1", "finalBid5", "finalBid10", "finalPassBtn" }
    for _, id in ipairs(ids) do
        local btn = gamePanel_:FindById(id)
        if btn then btn:SetDisabled(not finalImIn_) end
    end

    print("[Client] 竞拍更新: ¥" .. Shared.FormatMoney(finalPrice_)
        .. " 最高: " .. tostring(finalHighestSeat_)
        .. " 倒计时: " .. countdown .. "s"
        .. " (" .. #finalPlayers_ .. "人)")
end

-- 结算事件处理 / 揭示动画 / 回收 / 金币更新已移至 ClientGameSettlement.lua
function ClientGame.HandleSettlement(eventType, eventData)
    Settlement.HandleSettlement(eventType, eventData, Anim)
end
function ClientGame.HandleRecycleResult(eventType, eventData)
    Settlement.HandleRecycleResult(eventType, eventData)
end
function ClientGame.HandleWarehouseStoreResult(eventType, eventData)
    Settlement.HandleWarehouseStoreResult(eventType, eventData)
end
function ClientGame.HandleGoldUpdate(eventType, eventData)
    Settlement.HandleGoldUpdate(eventType, eventData)
end

-- ============================================================================
-- 更新循环
-- ============================================================================

function ClientGame.HandleUpdate(dt)
    if gameState_ == "BIDDING" or gameState_ == "SHOWING_LOOT" then
        roundTimer_ = roundTimer_ - dt
        UpdateTopBar()

        -- 倒计时 ≤5 秒时每秒播放 tick 音效
        if gameState_ == "BIDDING" then
            local sec = math.ceil(roundTimer_)
            if sec >= 1 and sec <= 5 and sec ~= lastTickSecond_ then
                lastTickSecond_ = sec
                AudioManager.PlaySFX("timer_tick")
            end
        end
    end

    -- 最终竞拍倒计时
    if gameState_ == "FINAL_AUCTION" and finalCountdown_ > 0 then
        finalCountdown_ = finalCountdown_ - dt
        if finalCountdown_ < 0 then finalCountdown_ = 0 end
        if _finalCd then
            local sec = math.ceil(finalCountdown_)
            _finalCd:SetText("倒计时: " .. sec .. "s")
            _finalCd:SetFontColor(sec <= 3 and _timerColorRed or _timerColorRed)
        end
    end

    -- F8 调试面板切换
    if input:GetKeyPress(KEY_F8) then
        debugPanelVisible_ = not debugPanelVisible_
        if _debugPanel then _debugPanel:SetVisible(debugPanelVisible_) end
    end

    -- 流光动画计时
    glowTime_ = glowTime_ + dt

    -- 驱动信息流弹出动画
    Anim.Update(dt)

    -- 驱动出价揭示动画
    UpdateRevealAnim(dt)

    -- 驱动结算揭示动画
    Settlement.Update(dt)

    -- 仓库存入结果等待（超时/显示后自动返回菜单）
    if storeResultTimer_ > 0 then
        storeResultTimer_ = storeResultTimer_ - dt
        if storeResultTimer_ <= 0 then
            storeResultTimer_ = 0
            if waitingStoreResult_ then
                -- 超时，未收到结果，强制返回
                waitingStoreResult_ = false
                print("[Client] 仓库存入超时，强制返回菜单")
            end
            if ClientGame.onReturnToMenu then
                ClientGame.onReturnToMenu()
            end
        end
    end
end

return ClientGame
