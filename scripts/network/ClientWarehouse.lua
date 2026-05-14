-- ============================================================================
-- ClientWarehouse.lua - 仓库页面（30×N 网格，展示持久收藏品）
-- 功能：筛选（品质/类别）、出售（单个/批量）、整理（重排）
-- 渲染模式：slot grid + image panel pool + checkbox pool + custom NanoVG Render
-- ============================================================================

local ClientWarehouse = {}
local Config = require("game.Config")
local Shared = require("network.Shared")
local ImageCache = require("urhox-libs/UI/Core/ImageCache")
local CommonUI = require("network.CommonUI")
local UpgradeModule = require("network.ClientWarehouseUpgrade")
local SellModule = require("network.ClientWarehouseSell")

local UI  -- UI 库引用（CreateScreen 时传入）

-- ============================================================================
-- 状态
-- ============================================================================

local warehousePanel_ = nil
local warehouseItems_ = {}  -- 从云端加载的物品列表
local COLS = Config.WAREHOUSE.Cols   -- 30

-- 品质颜色
local QUALITY_COLORS = Config.QUALITY_COLORS
local QUALITY_ORDER = { "white", "green", "blue", "purple", "gold", "red" }

-- 仓库等级状态
local warehouseLevel_ = 1
local warehouseRows_ = Config.GetWarehouseRows(1)

-- 筛选状态
local filterQuality_ = nil    -- nil = 全部，否则品质 id
local filterCategory_ = nil   -- nil = 全部，否则类别 id

-- 选中状态（用于批量出售）
local selectedItems_ = {}     -- {[gridIndex] = true}  gridIndex = item 在 warehouseItems_ 中的索引
local selectMode_ = false     -- 是否处于选择模式（出售模式）

-- 服务端连接引用
local serverConnection_ = nil

-- 侧边栏 UI 引用
local sellModeBtn_ = nil      -- 出售模式按钮
local sellModeBtnLabel_ = nil -- 出售模式按钮文本
local sellBar_ = nil          -- 底部出售操作栏
local sellCountLabel_ = nil   -- 已选数量
local sellValueLabel_ = nil   -- 已选总价
local levelLabel_ = nil       -- 等级标签
local capacityLabel_ = nil    -- 容量标签

local currentBalance_ = 0     -- 当前余额
local rarityBtns_ = {}        -- 品质筛选按钮
local categoryBtns_ = {}      -- 类别筛选按钮

-- 格子系统（池化方案）
local gridSlots = {}          -- slotIdx → UI.Panel
local gridContainer_ = nil    -- 格子网格容器
local itemImages = {}         -- 图片叠加层面板池
local imageToItem = {}        -- 图片面板 idx → itemIndex
local MAX_ITEM_IMAGES = 120
local gridMap_ = nil          -- gridMap[r][c] = {item, index} 或 nil
local gridRowWidgets_ = {}    -- r → 行容器 UI.Panel
local displayRows_ = 0        -- 当前显示行数

-- 勾选框面板池（出售模式）
local MAX_CHECKBOXES = 120
local checkboxPanels = {}     -- idx → UI.Panel
local checkboxToItem = {}     -- idx → itemIndex
local needPositionUpdate_ = true  -- 图片位置需要更新标记

-- 物品详情面板（非出售模式下点击物品显示）
local whDetailPanel_ = nil
local whDetailCurrentIdx_ = nil   -- 当前显示详情的物品索引
local whDetailTitleDiamond_ = nil
local whDetailTitleLabel_ = nil
local whDetailValueLabel_ = nil
local whDetailCategoryLabel_ = nil
local whDetailImagePanel_ = nil
local whDetailDescLabel_ = nil
local whDetailGridThumb_ = nil
local whDetailScrollY_ = 0        -- 显示详情时的滚动位置（用于检测滚动后自动隐藏）
local whScrollView_ = nil         -- ScrollView 缓存引用

-- 滑动选择状态（出售模式下按住拖动批量选中）
local isDragSelecting_ = false      -- 是否正在滑动选择
local dragSelectAction_ = nil       -- true = 选中, false = 取消选中（由首个触碰物品决定）
local dragVisited_ = {}             -- {[idx] = true} 本次拖动已处理的物品
local dragSkipped_ = false          -- 按下在空白区域，跳过本次拖动
local wasMouseDown_ = false         -- 上一帧鼠标按下状态
local cellToItem_ = {}              -- {[cellKey] = itemIndex} 网格单元格到物品索引的映射
local filteredSetCache_ = {}        -- 筛选集合缓存（RenderGrid 时更新）

-- ============================================================================
-- 回调（由 Client.lua 设置）
-- ============================================================================

ClientWarehouse.onBack = nil
ClientWarehouse.onBalanceChanged = nil

-- ============================================================================
-- 前向声明
-- ============================================================================

local refreshGridDisplay
local updateImagePositions
local updateCheckboxVisuals
local onSlotClick
local updateToolbar
local ShowWarehouseItemDetail
local HideWarehouseItemDetail

-- ============================================================================
-- 滑动选择：命中检测（将鼠标/触摸位置转换为网格物品索引）
-- ============================================================================

---@return number|nil itemIndex 命中的物品索引，nil 表示未命中
local function hitTestGridItem()
    if not warehousePanel_ or not UI then return nil end

    local scale = UI.Scale(1)
    if scale <= 0 then return nil end

    local mx = input.mousePosition.x / scale
    local my = input.mousePosition.y / scale

    local scrollView = warehousePanel_:FindById("warehouseScrollView")
    if not scrollView or not gridContainer_ then return nil end

    -- 检查鼠标是否在 ScrollView 可见区域内
    local svAbs = scrollView:GetAbsoluteLayout()
    if mx < svAbs.x or mx >= svAbs.x + svAbs.w
       or my < svAbs.y or my >= svAbs.y + svAbs.h then
        return nil
    end

    local gridAbs = gridContainer_:GetAbsoluteLayout()
    local _, scrollY = scrollView:GetScroll()

    -- 转换为 gridContainer_ 内部坐标（考虑滚动偏移）
    local relX = mx - gridAbs.x
    local relY = my - gridAbs.y + scrollY

    -- 从第一个 slot 获取单元格尺寸
    local slot1 = gridSlots[1]
    if not slot1 then return nil end
    local slot1L = slot1:GetAbsoluteLayout()
    local cellSize = slot1L.w  -- slots have aspectRatio=1, so w=h
    if cellSize <= 0 then return nil end

    local col = math.floor(relX / cellSize) + 1
    local row = math.floor(relY / cellSize) + 1

    if col < 1 or col > COLS or row < 1 then return nil end

    local cellKey = (row - 1) * COLS + col
    local itemIdx = cellToItem_[cellKey]

    -- 被筛选掉的物品不可选
    if itemIdx and filteredSetCache_ and not filteredSetCache_[itemIdx] then
        return nil
    end

    return itemIdx
end

-- ============================================================================
-- 筛选逻辑
-- ============================================================================

local function matchesFilter(item)
    if filterQuality_ and item.quality ~= filterQuality_ then
        return false
    end
    if filterCategory_ and item.category ~= filterCategory_ then
        return false
    end
    return true
end

-- 获取筛选后的物品列表（带原始索引）
local function getFilteredItems()
    local result = {}
    for i, item in ipairs(warehouseItems_) do
        if matchesFilter(item) then
            result[#result + 1] = { item = item, index = i }
        end
    end
    return result
end

-- ============================================================================
-- 选中物品统计
-- ============================================================================

local function getSelectedInfo()
    local count = 0
    local totalValue = 0
    local indices = {}
    for idx, _ in pairs(selectedItems_) do
        local item = warehouseItems_[idx]
        if item then
            count = count + 1
            totalValue = totalValue + (item.price or 0)
            indices[#indices + 1] = idx
        end
    end
    return count, totalValue, indices
end

-- ============================================================================
-- 更新显示
-- ============================================================================

updateToolbar = function()
    if not warehousePanel_ then return end

    -- 更新等级标签
    if levelLabel_ then
        levelLabel_:SetText("Lv." .. warehouseLevel_)
    end

    -- 更新容量标签（统计占用格数，而非物品数量）
    if capacityLabel_ then
        local capacity = Config.GetWarehouseCapacity(warehouseLevel_)
        local rows = Config.GetWarehouseRows(warehouseLevel_)
        local usedCells = 0
        for _, item in ipairs(warehouseItems_) do
            usedCells = usedCells + (item.gridW or 1) * (item.gridH or 1)
        end
        if filterQuality_ or filterCategory_ then
            local filtered = getFilteredItems()
            capacityLabel_:SetText("筛选: " .. #filtered .. "/" .. #warehouseItems_ .. " (" .. rows .. "行)")
        else
            capacityLabel_:SetText(usedCells .. "/" .. capacity .. " 格 (" .. rows .. "行)")
        end
    end

    -- 升级按钮（满级时隐藏）
    local upgradeBtn = warehousePanel_:FindById("whUpgradeBtn")
    if upgradeBtn then
        if warehouseLevel_ >= Config.WAREHOUSE_UPGRADE.MAX_LEVEL then
            upgradeBtn:SetVisible(false)
        else
            upgradeBtn:SetVisible(true)
        end
    end

    -- 出售模式按钮样式
    if sellModeBtn_ then
        if selectMode_ then
            sellModeBtn_:SetStyle({ backgroundColor = { 140, 60, 60, 220 } })
            if sellModeBtnLabel_ then sellModeBtnLabel_:SetText("取消出售") end
        else
            sellModeBtn_:SetStyle({ backgroundColor = { 52, 56, 68, 180 } })
            if sellModeBtnLabel_ then sellModeBtnLabel_:SetText("出售物品") end
        end
    end

    -- 底部出售栏
    if sellBar_ then
        if selectMode_ then
            sellBar_:SetVisible(true)
            local count, value = getSelectedInfo()
            if sellCountLabel_ then sellCountLabel_:SetText("已选 " .. count .. " 件") end
            if sellValueLabel_ then sellValueLabel_:SetText("¥" .. Shared.FormatMoney(value)) end
        else
            sellBar_:SetVisible(false)
        end
    end
end

-- ============================================================================
-- 更新筛选按钮样式
-- ============================================================================

local function updateFilterButtons()
    -- 品质按钮
    for qName, btn in pairs(rarityBtns_) do
        if filterQuality_ == qName then
            btn:SetStyle({ borderWidth = 2, borderColor = { 255, 255, 255, 220 } })
        else
            btn:SetStyle({ borderWidth = 1, borderColor = { 70, 75, 88, 120 } })
        end
    end

    -- 类别按钮
    for catId, btn in pairs(categoryBtns_) do
        if filterCategory_ == catId then
            btn:SetStyle({
                backgroundColor = { 75, 85, 115, 220 },
                borderColor = { 140, 155, 185, 220 },
            })
        else
            btn:SetStyle({
                backgroundColor = { 42, 47, 58, 180 },
                borderColor = { 65, 72, 85, 120 },
            })
        end
    end
end

-- ============================================================================
-- 格子点击处理
-- ============================================================================

onSlotClick = function(slotIdx)
    if not gridMap_ then return end
    local r = math.ceil(slotIdx / COLS)
    local c = slotIdx - (r - 1) * COLS
    local entry = gridMap_[r] and gridMap_[r][c]
    if entry then
        local idx = entry.index
        if selectMode_ then
            -- 滑动选择期间由 Update 处理，跳过 onClick 避免双切换
            if isDragSelecting_ then return end
            -- 检查是否被筛选掉
            local isFiltered = filteredSetCache_ and not filteredSetCache_[idx]
            if isFiltered then return end
            -- 切换选中状态
            if selectedItems_[idx] then
                selectedItems_[idx] = nil
            else
                selectedItems_[idx] = true
            end
            refreshGridDisplay()
            updateToolbar()
        else
            -- 非出售模式：显示物品详情
            if whDetailCurrentIdx_ == idx then
                HideWarehouseItemDetail()
            else
                ShowWarehouseItemDetail(idx)
            end
        end
    else
        -- 点击空白处：隐藏详情面板
        if not selectMode_ then
            HideWarehouseItemDetail()
        end
    end
end

-- ============================================================================
-- 物品详情面板（非出售模式下点击物品显示）
-- ============================================================================

--- 创建 W×H 网格缩略图控件
local function CreateDetailGridThumb(maxCols, maxRows, cellSize, cellGap, opts)
    opts = opts or {}
    local fillColor = opts.fillColor or { 200, 210, 220, 220 }
    local emptyColor = opts.emptyColor or { 60, 70, 90, 120 }
    local cells = {}
    local rowWidgets = {}
    for r = 1, maxRows do
        cells[r] = {}
        local rowChildren = {}
        for c = 1, maxCols do
            local cell = UI.Panel {
                width = cellSize, height = cellSize,
                borderRadius = 0,
                backgroundColor = emptyColor,
            }
            cells[r][c] = cell
            rowChildren[c] = cell
        end
        rowWidgets[r] = UI.Panel {
            flexDirection = "row", gap = cellGap,
            children = rowChildren,
        }
    end
    local widget = UI.Panel {
        position = opts.position,
        right = opts.right, bottom = opts.bottom,
        flexDirection = "column", gap = cellGap,
        children = rowWidgets,
    }
    local function update(w, h)
        for r = 1, maxRows do
            for c = 1, maxCols do
                cells[r][c]:SetStyle({
                    backgroundColor = (r <= h and c <= w) and fillColor or emptyColor,
                })
            end
        end
    end
    return { widget = widget, update = update }
end

HideWarehouseItemDetail = function()
    if whDetailPanel_ then whDetailPanel_:SetVisible(false) end
    whDetailCurrentIdx_ = nil
end

ShowWarehouseItemDetail = function(itemIdx)
    if not whDetailPanel_ or not warehousePanel_ then return end
    local item = warehouseItems_[itemIdx]
    if not item then return end
    whDetailCurrentIdx_ = itemIdx

    local rar = Config.GetRarity(item.quality)
    local cat = Config.GetCategory(item.category)

    whDetailTitleDiamond_:SetStyle({ fontColor = rar.color })
    whDetailTitleLabel_:SetText(item.name or "???")
    whDetailValueLabel_:SetText(Shared.FormatMoney(item.price or 0))
    whDetailCategoryLabel_:SetText("| " .. (cat and cat.name or ""))

    if item.image and item.image ~= "" then
        whDetailImagePanel_._imagePath = item.image
        whDetailImagePanel_:SetStyle({ backgroundColor = { 25, 28, 35, 255 } })
    else
        whDetailImagePanel_._imagePath = nil
        whDetailImagePanel_:SetStyle({ backgroundColor = { 35, 40, 52, 255 } })
    end

    whDetailDescLabel_:SetText(item.desc or "")

    if whDetailGridThumb_ then
        whDetailGridThumb_.update(item.gridW or 1, item.gridH or 1)
    end

    -- ── 动态定位：显示在物品旁边 ──────────────────
    local gx = item.gridX or 1
    local gy = item.gridY or 1
    local gw = item.gridW or 1
    local gh = item.gridH or 1

    local originSlotIdx = (gy - 1) * COLS + gx
    local endSlotIdx = (gy + gh - 1 - 1) * COLS + (gx + gw - 1)
    local originSlot = gridSlots[originSlotIdx]
    local endSlot = gridSlots[endSlotIdx]

    if originSlot and endSlot then
        local oL = originSlot:GetAbsoluteLayout()
        local eL = endSlot:GetAbsoluteLayout()
        local wpL = warehousePanel_:GetAbsoluteLayout()

        local itemLeft = oL.x - wpL.x
        local itemRight = eL.x + eL.w - wpL.x
        local itemTop = oL.y - wpL.y
        local itemBottom = eL.y + eL.h - wpL.y
        local itemCenterY = (itemTop + itemBottom) / 2

        local panelW = wpL.w * 0.20
        local panelH = panelW * 1.8  -- 估算高度
        local gap = 8
        local topBarH = 46           -- 顶栏高度

        -- 水平：优先右侧，空间不够则左侧
        local panelLeft
        if itemRight + gap + panelW < wpL.w then
            panelLeft = itemRight + gap
        else
            panelLeft = itemLeft - gap - panelW
            if panelLeft < 0 then panelLeft = gap end
        end

        -- 垂直：与物品居中对齐，夹紧在屏幕内
        local panelTop = itemCenterY - panelH / 3
        if panelTop < topBarH then panelTop = topBarH end
        if panelTop + panelH > wpL.h - 10 then
            panelTop = wpL.h - panelH - 10
        end

        whDetailPanel_:SetStyle({ left = panelLeft, top = panelTop })
    end

    -- 记录当前滚动位置，用于滚动时自动隐藏
    if whScrollView_ then
        local _, sy = whScrollView_:GetScroll()
        whDetailScrollY_ = sy
    end

    whDetailPanel_:SetVisible(true)
end

--- 创建仓库物品详情面板
local function CreateWarehouseDetailPanel()
    whDetailTitleDiamond_ = UI.Label {
        text = "◆", fontSize = 16,
        fontColor = { 180, 180, 180, 255 },
    }
    whDetailTitleLabel_ = UI.Label {
        text = "", fontSize = 14,
        fontColor = { 230, 230, 235, 255 },
        fontWeight = "bold",
        flexGrow = 1, flexShrink = 1,
    }
    local headerBar = UI.Panel {
        width = "100%",
        backgroundColor = { 48, 50, 58, 255 },
        borderRadius = 0,
        flexDirection = "row", alignItems = "center",
        padding = "3%", gap = 0,
        children = {
            whDetailTitleDiamond_,
            whDetailTitleLabel_,
            UI.Panel {
                width = 24, height = 24,
                borderRadius = 0,
                justifyContent = "center", alignItems = "center",
                onClick = function() HideWarehouseItemDetail() end,
                children = {
                    UI.Label { text = "✕", fontSize = 13, fontColor = { 140, 145, 155, 200 } },
                },
            },
        },
    }

    whDetailValueLabel_ = UI.Label {
        text = "", fontSize = 12,
        fontColor = { 255, 220, 100, 255 },
    }
    whDetailCategoryLabel_ = UI.Label {
        text = "", fontSize = 11,
        fontColor = { 120, 125, 135, 200 },
    }
    whDetailGridThumb_ = CreateDetailGridThumb(5, 5, 6, 1, {
        position = "absolute", right = 1, bottom = 1,
    })
    whDetailImagePanel_ = UI.Panel {
        width = "100%", aspectRatio = 3,
        backgroundColor = { 25, 28, 35, 255 },
        borderRadius = 0,
        justifyContent = "center", alignItems = "center",
        overflow = "hidden",
        children = { whDetailGridThumb_.widget },
    }
    whDetailImagePanel_._imagePath = nil
    function whDetailImagePanel_:Render(nvg)
        local imgPath = self._imagePath
        if not imgPath then return end
        local imgHandle = ImageCache.Get(imgPath)
        if not imgHandle or imgHandle <= 0 then return end
        local nativeW, nativeH = ImageCache.GetSize(imgPath)
        if nativeW <= 0 or nativeH <= 0 then return end
        local layout = self:GetAbsoluteLayout()
        local boxX, boxY = layout.x, layout.y
        local boxW, boxH = layout.w, layout.h
        if boxW <= 0 or boxH <= 0 then return end
        local maxW = boxW * 0.80
        local maxH = boxH * 0.85
        local imgRatio = nativeW / nativeH
        local fitW, fitH
        if imgRatio > (maxW / maxH) then
            fitW = maxW; fitH = maxW / imgRatio
        else
            fitH = maxH; fitW = maxH * imgRatio
        end
        if nativeW < fitW then fitW = nativeW; fitH = nativeH end
        local drawX = boxX + (boxW - fitW) / 2
        local drawY = boxY + (boxH - fitH) / 2
        local paint = nvgImagePattern(nvg, drawX, drawY, fitW, fitH, 0, imgHandle, 1)
        nvgBeginPath(nvg)
        nvgRect(nvg, drawX, drawY, fitW, fitH)
        nvgFillPaint(nvg, paint)
        nvgFill(nvg)
    end

    local contentArea = UI.Panel {
        width = "100%",
        backgroundColor = { 35, 38, 44, 255 },
        borderRadius = 0,
        flexDirection = "column",
        padding = "3%", gap = 0,
        children = {
            UI.Panel {
                width = "100%", borderRadius = 0,
                flexDirection = "row", alignItems = "center", gap = 0,
                children = {
                    UI.Label { text = "¥", fontSize = 12, fontColor = { 255, 220, 100, 255 } },
                    whDetailValueLabel_,
                    whDetailCategoryLabel_,
                },
            },
            whDetailImagePanel_,
        },
    }

    whDetailDescLabel_ = UI.Label {
        text = "", fontSize = 10,
        fontColor = { 120, 125, 135, 180 },
        width = "100%",
    }

    whDetailPanel_ = UI.Panel {
        position = "absolute",
        left = 0, top = 0,
        width = "20%",
        borderWidth = 2,
        borderColor = { 58, 62, 72, 220 },
        borderRadius = 0,
        flexDirection = "column",
        overflow = "hidden",
        visible = false,
        children = {
            headerBar,
            UI.Panel { width = "100%", height = 2, backgroundColor = { 58, 62, 72, 220 } },
            contentArea,
            UI.Panel {
                width = "100%",
                backgroundColor = { 26, 28, 32, 255 },
                borderRadius = 0,
                padding = "3%",
                children = { whDetailDescLabel_ },
            },
        },
    }
    return whDetailPanel_
end

-- ============================================================================
-- 更新勾选框视觉状态
-- ============================================================================

updateCheckboxVisuals = function()
    for i = 1, MAX_CHECKBOXES do
        local cb = checkboxPanels[i]
        if cb and cb:IsVisible() then
            local itemIdx = checkboxToItem[i]
            if itemIdx and selectedItems_[itemIdx] then
                cb:SetStyle({
                    backgroundColor = { 50, 180, 80, 230 },
                    borderColor = { 80, 220, 120, 255 },
                })
                if cb._checkLabel then cb._checkLabel:SetText("✓") end
            else
                cb:SetStyle({
                    backgroundColor = { 0, 0, 0, 120 },
                    borderColor = { 150, 160, 180, 180 },
                })
                if cb._checkLabel then cb._checkLabel:SetText("") end
            end
        end
    end
end

-- ============================================================================
-- 更新图片面板和勾选框的位置（基于 slot 布局）
-- ============================================================================

updateImagePositions = function()
    local gridLayout = gridContainer_ and gridContainer_:GetAbsoluteLayout() or nil
    if not gridLayout then return end

    for i = 1, MAX_ITEM_IMAGES do
        local img = itemImages[i]
        if not img or not img:IsVisible() then goto nextImg end
        local oSlot = img._originSlot
        local eSlot = img._endSlot
        if not oSlot or not eSlot then goto nextImg end

        local oL = oSlot:GetAbsoluteLayout()
        local eL = eSlot:GetAbsoluteLayout()
        local pad = 2
        local imgX = oL.x - gridLayout.x
        local imgY = oL.y - gridLayout.y
        local imgW = eL.x + eL.w - oL.x
        local imgH = eL.y + eL.h - oL.y
        img:SetStyle({
            left = imgX + pad,
            top = imgY + pad,
            width = imgW - pad * 2,
            height = imgH - pad * 2,
        })
        ::nextImg::
    end

    -- 更新勾选框位置（右上角）
    if selectMode_ then
        for i = 1, MAX_CHECKBOXES do
            local cb = checkboxPanels[i]
            if cb and cb:IsVisible() then
                local itemIdx = checkboxToItem[i]
                if itemIdx then
                    local item = warehouseItems_[itemIdx]
                    if item and item.gridX and item.gridY then
                        local w = item.gridW or 1
                        local rightCol = item.gridX + w - 1
                        local slotIdx = (item.gridY - 1) * COLS + rightCol
                        local slot = gridSlots[slotIdx]
                        if slot then
                            local sL = slot:GetAbsoluteLayout()
                            local cbSize = 14
                            cb:SetStyle({
                                left = (sL.x - gridLayout.x) + (sL.w - cbSize) - 1,
                                top = (sL.y - gridLayout.y) + 1,
                                width = cbSize,
                                height = cbSize,
                            })
                        end
                    end
                end
            end
        end
    end
end

-- ============================================================================
-- 刷新格子显示（样式 + 图片绑定 + 勾选框）
-- ============================================================================

refreshGridDisplay = function()
    if not gridContainer_ or not gridMap_ then return end

    local filteredSet = filteredSetCache_

    -- 隐藏多余行容器（避免空行占据布局高度）
    for r, rowPanel in ipairs(gridRowWidgets_) do
        rowPanel:SetVisible(r <= displayRows_)
    end

    -- 重置所有格子外观
    for slotIdx, slot in pairs(gridSlots) do
        local r = math.ceil(slotIdx / COLS)
        if r <= displayRows_ then
            slot:SetVisible(true)
            slot:SetStyle({
                borderColor = { 80, 130, 170, 60 },
                borderWidth = { right = 1, bottom = 1 },
                backgroundColor = { 0, 0, 0, 0 },
            })
        else
            slot:SetVisible(false)
        end
    end

    -- 重置图片层
    imageToItem = {}
    for i = 1, MAX_ITEM_IMAGES do
        if itemImages[i] then
            itemImages[i]:SetVisible(false)
            itemImages[i]._imagePath = nil
            itemImages[i]._originSlot = nil
            itemImages[i]._endSlot = nil
        end
    end

    -- 设置有物品的格子样式 + 绑定图片
    local imgIdx = 0
    local processedItems = {}

    for r = 1, displayRows_ do
        for c = 1, COLS do
            local slotIdx = (r - 1) * COLS + c
            local slot = gridSlots[slotIdx]
            if not slot then goto nextCell end

            local entry = gridMap_[r] and gridMap_[r][c]
            if not entry then goto nextCell end

            local item = entry.item
            local idx = entry.index
            local qColor = QUALITY_COLORS[item.quality or "white"] or { 180, 180, 180, 255 }
            local gw = item.gridW or 1
            local gh = item.gridH or 1
            local isOrigin = (item.gridX == c and item.gridY == r)
            local isFiltered = filteredSet and not filteredSet[idx]

            -- 计算外轮廓边框（隐藏物品内部共享边）
            local bTop = (r == item.gridY) and 1 or 0
            local bBottom = (r == item.gridY + gh - 1) and 1 or 0
            local bLeft = (c == item.gridX) and 1 or 0
            local bRight = (c == item.gridX + gw - 1) and 1 or 0

            local borderAlpha = isFiltered and 60 or 180
            slot:SetStyle({
                borderColor = { qColor[1], qColor[2], qColor[3], borderAlpha },
                borderWidth = { top = bTop * 2, right = bRight * 2, bottom = bBottom * 2, left = bLeft * 2 },
                backgroundColor = { qColor[1], qColor[2], qColor[3], isFiltered and 10 or 30 },
            })

            -- 原点格子绑定图片
            if isOrigin and not processedItems[idx] then
                processedItems[idx] = true
                if item.image and item.image ~= "" then
                    imgIdx = imgIdx + 1
                    if imgIdx <= MAX_ITEM_IMAGES then
                        local endSlotIdx = (item.gridY + gh - 2) * COLS + (item.gridX + gw - 1)
                        local originSlot = gridSlots[slotIdx]
                        local endSlot = gridSlots[endSlotIdx]
                        if originSlot and endSlot then
                            imageToItem[imgIdx] = idx
                            itemImages[imgIdx]._imagePath = item.image
                            itemImages[imgIdx]._originSlot = originSlot
                            itemImages[imgIdx]._endSlot = endSlot
                            itemImages[imgIdx]:SetVisible(true)
                        end
                    end
                end
            end

            ::nextCell::
        end
    end

    -- 重置勾选框
    checkboxToItem = {}
    for i = 1, MAX_CHECKBOXES do
        if checkboxPanels[i] then
            checkboxPanels[i]:SetVisible(false)
        end
    end

    -- 出售模式时显示勾选框
    if selectMode_ then
        local cbIdx = 0
        local processedCb = {}
        for r = 1, displayRows_ do
            for c = 1, COLS do
                local entry = gridMap_[r] and gridMap_[r][c]
                if entry and not processedCb[entry.index] then
                    local item = entry.item
                    local isOrigin = (item.gridX == c and item.gridY == r)
                    local isFiltered = filteredSet and not filteredSet[entry.index]
                    if isOrigin and not isFiltered then
                        processedCb[entry.index] = true
                        cbIdx = cbIdx + 1
                        if cbIdx <= MAX_CHECKBOXES and checkboxPanels[cbIdx] then
                            checkboxToItem[cbIdx] = entry.index
                            checkboxPanels[cbIdx]:SetVisible(true)
                        end
                    end
                end
            end
        end
        updateCheckboxVisuals()
    end

    -- 触发位置更新
    needPositionUpdate_ = true
end

-- ============================================================================
-- 界面创建
-- ============================================================================

function ClientWarehouse.CreateScreen(uiLib)
    UI = uiLib

    -- 初始化子模块
    UpgradeModule.Init({
        UI = uiLib,
        getLevel = function() return warehouseLevel_ end,
        setLevel = function(v) warehouseLevel_ = v end,
        getRows = function() return warehouseRows_ end,
        setRows = function(v) warehouseRows_ = v end,
        getCOLS = function() return COLS end,
        getBalance = function() return currentBalance_ end,
        getConnection = function() return serverConnection_ end,
        getPanel = function() return warehousePanel_ end,
        setBalance = function(g) ClientWarehouse.SetBalance(g) end,
        onBalanceChanged = function() return ClientWarehouse.onBalanceChanged end,
        renderGrid = function() ClientWarehouse.RenderGrid() end,
        updateToolbar = function() updateToolbar() end,
    })
    SellModule.Init({
        UI = uiLib,
        getConnection = function() return serverConnection_ end,
        getPanel = function() return warehousePanel_ end,
        getSelectedInfo = function() return getSelectedInfo() end,
        getSelectedItems = function() return selectedItems_ end,
        setSelectedItems = function(t) selectedItems_ = t end,
        setSelectMode = function(b) selectMode_ = b end,
        getWarehouseItems = function() return warehouseItems_ end,
        setWarehouseItems = function(t) warehouseItems_ = t end,
        setBalance = function(g) ClientWarehouse.SetBalance(g) end,
        onBalanceChanged = function() return ClientWarehouse.onBalanceChanged end,
        renderGrid = function() ClientWarehouse.RenderGrid() end,
        updateToolbar = function() updateToolbar() end,
    })

    -- 重置引用
    rarityBtns_ = {}
    categoryBtns_ = {}
    gridSlots = {}
    itemImages = {}
    imageToItem = {}
    checkboxPanels = {}
    checkboxToItem = {}
    gridContainer_ = nil
    gridMap_ = nil

    -- ── 品质筛选按钮 ────────────────────────────────
    local qualityChildren = {}
    for _, qName in ipairs(QUALITY_ORDER) do
        local qColor = QUALITY_COLORS[qName] or { 180, 180, 180, 255 }
        local btn = UI.Panel {
            width = 26, height = 26, flexShrink = 1,
            borderRadius = 0,
            borderWidth = 1,
            borderColor = { 70, 75, 88, 120 },
            backgroundColor = { qColor[1], qColor[2], qColor[3], 35 },
            justifyContent = "center", alignItems = "center",
            onClick = function()
                if filterQuality_ == qName then
                    filterQuality_ = nil
                else
                    filterQuality_ = qName
                end
                selectedItems_ = {}
                updateFilterButtons()
                ClientWarehouse.RenderGrid()
                updateToolbar()
            end,
            children = {
                UI.Label { text = "◆", fontSize = 12, fontColor = qColor, pointerEvents = "none" },
            },
        }
        rarityBtns_[qName] = btn
        qualityChildren[#qualityChildren + 1] = btn
    end

    local qualitySection = UI.Panel {
        width = "100%", flexShrink = 1,
        flexDirection = "column", gap = 4,
        alignItems = "center",
        children = {
            UI.Label { text = "品质", fontSize = 10, fontColor = { 110, 118, 135, 180 } },
            UI.Panel {
                flexDirection = "row", flexWrap = "wrap", gap = 3,
                justifyContent = "center",
                children = qualityChildren,
            },
        },
    }

    -- ── 类别筛选按钮 ────────────────────────────────
    local categoryChildren = {}
    for _, cat in ipairs(Config.CATEGORIES) do
        local catId = cat.id
        local btn = UI.Panel {
            width = "46%", flexShrink = 1,
            paddingVertical = 3,
            borderRadius = 0,
            borderWidth = 1,
            borderColor = { 65, 72, 85, 120 },
            backgroundColor = { 42, 47, 58, 180 },
            justifyContent = "center", alignItems = "center",
            onClick = function()
                if filterCategory_ == catId then
                    filterCategory_ = nil
                else
                    filterCategory_ = catId
                end
                selectedItems_ = {}
                updateFilterButtons()
                ClientWarehouse.RenderGrid()
                updateToolbar()
            end,
            children = {
                UI.Label {
                    text = cat.name, fontSize = 10,
                    fontColor = { 170, 178, 192, 220 },
                    pointerEvents = "none",
                },
            },
        }
        categoryBtns_[catId] = btn
        categoryChildren[#categoryChildren + 1] = btn
    end

    local categorySection = UI.Panel {
        width = "100%", flexShrink = 1,
        flexDirection = "column", gap = 4,
        alignItems = "center",
        children = {
            UI.Label { text = "分类", fontSize = 10, fontColor = { 110, 118, 135, 180 } },
            UI.Panel {
                width = "100%",
                flexDirection = "row", flexWrap = "wrap", gap = 3,
                justifyContent = "center",
                children = categoryChildren,
            },
        },
    }

    -- ── 侧边栏操作按钮（用 padding 撑高，允许 flexShrink） ──
    local clearBtn = UI.Panel {
        width = "100%", flexShrink = 1,
        paddingVertical = 5,
        borderRadius = 0,
        backgroundColor = { 52, 56, 68, 180 },
        justifyContent = "center", alignItems = "center",
        onClick = function()
            filterQuality_ = nil
            filterCategory_ = nil
            selectedItems_ = {}
            updateFilterButtons()
            ClientWarehouse.RenderGrid()
            updateToolbar()
        end,
        children = {
            UI.Label {
                text = "清除筛选", fontSize = 10,
                fontColor = { 150, 158, 170, 200 },
                pointerEvents = "none",
            },
        },
    }

    local organizeBtn = UI.Panel {
        width = "100%", flexShrink = 1,
        paddingVertical = 5,
        borderRadius = 0,
        backgroundColor = { 52, 56, 68, 180 },
        justifyContent = "center", alignItems = "center",
        onClick = function()
            ClientWarehouse.RequestSort()
        end,
        children = {
            UI.Label {
                text = "整理仓库", fontSize = 10,
                fontColor = { 180, 200, 255, 220 },
                pointerEvents = "none",
            },
        },
    }

    sellModeBtnLabel_ = UI.Label {
        text = "出售物品", fontSize = 10,
        fontColor = { 255, 180, 180, 220 },
        pointerEvents = "none",
    }
    sellModeBtn_ = UI.Panel {
        width = "100%", flexShrink = 1,
        paddingVertical = 5,
        borderRadius = 0,
        backgroundColor = { 52, 56, 68, 180 },
        justifyContent = "center", alignItems = "center",
        onClick = function()
            selectMode_ = not selectMode_
            selectedItems_ = {}
            HideWarehouseItemDetail()
            ClientWarehouse.RenderGrid()
            updateToolbar()
        end,
        children = { sellModeBtnLabel_ },
    }

    -- ── 左侧边栏 ───────────────────────────────────
    local sidebar = UI.Panel {
        width = 90,
        flexDirection = "column",
        alignItems = "center",
        gap = 6,
        padding = { 6, 6 },
        backgroundColor = { 26, 29, 36, 255 },
        children = {
            qualitySection,
            categorySection,
            clearBtn,
            organizeBtn,
            sellModeBtn_,
            -- 弹簧：把返回按钮推到底部
            UI.Panel { flexGrow = 1, flexShrink = 1 },
            -- 返回按钮（左下角）
            UI.Button {
                text = "< 返回",
                width = "100%",
                paddingVertical = 6,
                fontSize = 11,
                backgroundColor = { 40, 44, 55, 220 },
                fontColor = { 190, 195, 210, 255 },
                borderWidth = 1,
                borderColor = { 80, 85, 100, 160 },
                borderRadius = 0,
                onClick = function()
                    if ClientWarehouse.onBack then
                        ClientWarehouse.onBack()
                    end
                end,
            },
        },
    }

    -- ── 顶栏 ───────────────────────────────────────
    levelLabel_ = UI.Label {
        text = "Lv.1", fontSize = 14,
        fontColor = { 255, 220, 100, 255 },
        fontWeight = "bold",
    }

    capacityLabel_ = UI.Label {
        text = "0/0", fontSize = 12,
        fontColor = { 160, 170, 190, 220 },
    }

    local topBar = UI.Panel {
        width = "100%",
        height = 44,
        backgroundColor = { 30, 33, 40, 255 },
        flexDirection = "row",
        alignItems = "center",
        paddingHorizontal = 12,
        gap = 12,
        children = {
            -- 金币显示（复用 CommonUI）
            CommonUI.CreateGoldPanel({ labelId = "warehouseBalanceLabel" }),
            UI.Label {
                text = "我的仓库", fontSize = 18,
                fontColor = { 225, 228, 235, 255 },
                fontWeight = "bold",
            },
            levelLabel_,
            UI.Panel { width = 1, height = 20, backgroundColor = { 60, 65, 80, 150 } },
            capacityLabel_,
            UI.Panel {
                id = "whUpgradeBtn",
                height = 26,
                paddingHorizontal = 10,
                borderRadius = 0,
                backgroundColor = { 50, 110, 70, 220 },
                borderWidth = 1,
                borderColor = { 80, 180, 110, 200 },
                justifyContent = "center", alignItems = "center",
                onClick = function()
                    ClientWarehouse.ShowUpgradePopup()
                end,
                children = {
                    UI.Label {
                        text = "升级仓库 ↑", fontSize = 11,
                        fontColor = { 220, 255, 230, 255 },
                        fontWeight = "bold",
                        pointerEvents = "none",
                    },
                },
            },
            UI.Panel { flexGrow = 1 },
        },
    }

    -- ── 底部出售操作栏 ─────────────────────────────
    sellCountLabel_ = UI.Label {
        text = "已选 0 件",
        fontSize = 12,
        fontColor = { 200, 205, 220, 255 },
    }
    sellValueLabel_ = UI.Label {
        text = "¥0",
        fontSize = 13,
        fontColor = { 255, 220, 100, 255 },
        fontWeight = "bold",
    }
    sellBar_ = UI.Panel {
        width = "100%",
        height = 36,
        flexShrink = 0,
        backgroundColor = { 30, 33, 42, 250 },
        borderWidth = { top = 1 },
        borderColor = { 180, 80, 80, 150 },
        flexDirection = "row",
        alignItems = "center",
        paddingHorizontal = 10,
        gap = 8,
        visible = false,
        children = {
            sellCountLabel_,
            UI.Panel { flexGrow = 1 },
            sellValueLabel_,
            UI.Panel { width = 8 },
            UI.Panel {
                paddingHorizontal = 14,
                paddingVertical = 5,
                borderRadius = 0,
                backgroundColor = { 180, 50, 50, 230 },
                borderWidth = 1,
                borderColor = { 220, 80, 80, 200 },
                justifyContent = "center", alignItems = "center",
                onClick = function()
                    ClientWarehouse.SellSelected()
                end,
                children = {
                    UI.Label {
                        text = "出售",
                        fontSize = 12,
                        fontColor = { 255, 255, 255, 255 },
                        fontWeight = "bold",
                        pointerEvents = "none",
                    },
                },
            },
        },
    }

    -- ── 创建格子网格（池化方案） ────────────────────
    local maxRows = math.max(warehouseRows_, 30)  -- 预分配足够行数

    gridRowWidgets_ = {}
    for r = 1, maxRows do
        local rowChildren = {}
        for c = 1, COLS do
            local slotIdx = (r - 1) * COLS + c
            local capturedSlotIdx = slotIdx
            local slot = UI.Panel {
                aspectRatio = 1,
                flexGrow = 1,
                flexBasis = 0,
                borderRadius = 0,
                backgroundColor = { 0, 0, 0, 0 },
                borderWidth = { right = 1, bottom = 1 },
                borderColor = { 80, 130, 170, 60 },
                justifyContent = "center",
                alignItems = "center",
                onClick = function()
                    onSlotClick(capturedSlotIdx)
                end,
            }
            gridSlots[slotIdx] = slot
            rowChildren[c] = slot
        end
        gridRowWidgets_[r] = UI.Panel {
            width = "100%",
            flexDirection = "row",
            children = rowChildren,
        }
    end

    -- 图片叠加面板池
    local itemImageWidgets = {}
    for i = 1, MAX_ITEM_IMAGES do
        local idx = i
        local imgPanel = UI.Panel {
            position = "absolute",
            width = 32, height = 32,
            visible = false,
            onClick = function()
                local itemIdx = imageToItem[idx]
                if itemIdx then
                    local item = warehouseItems_[itemIdx]
                    if not item then return end
                    if selectMode_ then
                        -- 检查是否被筛选掉
                        local isFiltered = filteredSetCache_ and not filteredSetCache_[itemIdx]
                        if isFiltered then return end
                        -- 滑动选择期间由 Update 处理
                        if isDragSelecting_ then return end
                        -- 切换选中状态
                        if selectedItems_[itemIdx] then
                            selectedItems_[itemIdx] = nil
                        else
                            selectedItems_[itemIdx] = true
                        end
                        refreshGridDisplay()
                        updateToolbar()
                    else
                        -- 非出售模式：显示物品详情
                        if whDetailCurrentIdx_ == itemIdx then
                            HideWarehouseItemDetail()
                        else
                            ShowWarehouseItemDetail(itemIdx)
                        end
                    end
                end
            end,
        }
        imgPanel._imagePath = nil
        imgPanel._originSlot = nil
        imgPanel._endSlot = nil

        -- NanoVG 自定义渲染图片（contain 模式）
        function imgPanel:Render(nvg)
            local imgPath = self._imagePath
            local oSlot = self._originSlot
            local eSlot = self._endSlot
            if not imgPath or not oSlot or not eSlot then return end

            local oL = oSlot:GetAbsoluteLayout()
            local eL = eSlot:GetAbsoluteLayout()
            local fullX = oL.x
            local fullY = oL.y
            local fullW = eL.x + eL.w - oL.x
            local fullH = eL.y + eL.h - oL.y
            if fullW <= 0 or fullH <= 0 then return end

            -- 画品质色底色矩形（覆盖整个多格区域，盖住 slot 间的亚像素缝隙）
            local itemIdx = imageToItem[idx]
            if itemIdx then
                local item = warehouseItems_[itemIdx]
                if item then
                    local qColor = QUALITY_COLORS[item.quality or "white"] or { 180, 180, 180, 255 }
                    nvgBeginPath(nvg)
                    nvgRect(nvg, fullX, fullY, fullW, fullH)
                    nvgFillColor(nvg, nvgRGBA(qColor[1], qColor[2], qColor[3], 30))
                    nvgFill(nvg)
                end
            end

            local imgHandle = ImageCache.Get(imgPath)
            if not imgHandle or imgHandle <= 0 then return end
            local nativeW, nativeH = ImageCache.GetSize(imgPath)
            if nativeW <= 0 or nativeH <= 0 then return end

            local pad = 2
            local x = fullX + pad
            local y = fullY + pad
            local w = fullW - pad * 2
            local h = fullH - pad * 2
            if w <= 0 or h <= 0 then return end

            -- contain 缩放
            local imgRatio = nativeW / nativeH
            local boxRatio = w / h
            local drawX, drawY, drawW, drawH = x, y, w, h
            if imgRatio > boxRatio then
                drawW = w
                drawH = w / imgRatio
                drawY = y + (h - drawH) / 2
            else
                drawH = h
                drawW = h * imgRatio
                drawX = x + (w - drawW) / 2
            end

            local paint = nvgImagePattern(nvg, drawX, drawY, drawW, drawH, 0, imgHandle, 1)
            nvgBeginPath(nvg)
            nvgRect(nvg, x, y, w, h)
            nvgFillPaint(nvg, paint)
            nvgFill(nvg)
        end

        itemImages[i] = imgPanel
        itemImageWidgets[#itemImageWidgets + 1] = imgPanel
    end

    -- 勾选框面板池
    local checkboxWidgets = {}
    for i = 1, MAX_CHECKBOXES do
        local cbIdx = i
        local checkLabel = UI.Label {
            text = "",
            fontSize = 10,
            fontColor = { 255, 255, 255, 255 },
            fontWeight = "bold",
            pointerEvents = "none",
        }
        local cbPanel = UI.Panel {
            position = "absolute",
            width = 14, height = 14,
            visible = false,
            backgroundColor = { 0, 0, 0, 120 },
            borderWidth = 1,
            borderColor = { 150, 160, 180, 180 },
            borderRadius = 2,
            justifyContent = "center",
            alignItems = "center",
            onClick = function()
                local itemIdx = checkboxToItem[cbIdx]
                if itemIdx then
                    if selectedItems_[itemIdx] then
                        selectedItems_[itemIdx] = nil
                    else
                        selectedItems_[itemIdx] = true
                    end
                    updateCheckboxVisuals()
                    updateToolbar()
                end
            end,
            children = { checkLabel },
        }
        cbPanel._checkLabel = checkLabel
        checkboxPanels[i] = cbPanel
        checkboxWidgets[#checkboxWidgets + 1] = cbPanel
    end

    -- 组合格子 + 图片层 + 勾选框层
    local gridChildren = {}
    for _, row in ipairs(gridRowWidgets_) do
        gridChildren[#gridChildren + 1] = row
    end
    for _, img in ipairs(itemImageWidgets) do
        gridChildren[#gridChildren + 1] = img
    end
    for _, cb in ipairs(checkboxWidgets) do
        gridChildren[#gridChildren + 1] = cb
    end

    gridContainer_ = UI.Panel {
        id = "warehouseGridContainer",
        width = "100%",
        flexDirection = "column",
        borderWidth = { left = 1, top = 1 },
        borderColor = { 80, 130, 170, 60 },
        children = gridChildren,
    }

    -- gridContainer_ 的 Render：更新图片位置
    needPositionUpdate_ = true
    function gridContainer_:Render(nvg)
        self:RenderFullBackground(nvg)
        if needPositionUpdate_ then
            needPositionUpdate_ = false
            updateImagePositions()
        end
    end

    -- ── 内容区域（网格 + 底部出售栏） ───────────────
    whScrollView_ = UI.ScrollView {
        id = "warehouseScrollView",
        width = "100%",
        flexGrow = 1,
        flexBasis = 0,
        scrollX = false,
        scrollY = true,
        showScrollbar = true,
        children = { gridContainer_ },
    }
    local contentArea = UI.Panel {
        flexGrow = 1,
        flexShrink = 1,
        flexBasis = 0,
        flexDirection = "column",
        backgroundColor = { 22, 25, 32, 255 },
        children = {
            whScrollView_,
            sellBar_,
        },
    }

    -- ── 主体区域（sidebar | divider | content） ────
    local body = UI.Panel {
        width = "100%",
        flexGrow = 1,
        flexBasis = 0,
        flexDirection = "row",
        overflow = "hidden",
        children = {
            sidebar,
            UI.Panel { width = 1, backgroundColor = { 50, 55, 68, 200 } },
            contentArea,
        },
    }

    -- ── 物品详情浮窗 ────────────────────────────────
    local detailOverlay = CreateWarehouseDetailPanel()

    -- ── 全屏根 ──────────────────────────────────────
    warehousePanel_ = UI.Panel {
        id = "warehouse",
        position = "absolute",
        left = 0, top = 0,
        width = "100%",
        height = "100%",
        backgroundColor = { 18, 20, 32, 255 },
        visible = false,
        flexDirection = "column",
        children = {
            topBar,
            UI.Panel { width = "100%", height = 1, backgroundColor = { 50, 55, 68, 200 } },
            body,
            detailOverlay,
        },
    }

    return warehousePanel_
end

-- ============================================================================
-- 设置服务端连接
-- ============================================================================

function ClientWarehouse.SetConnection(conn)
    serverConnection_ = conn
end

function ClientWarehouse.SetBalance(balance)
    currentBalance_ = balance or 0
    if warehousePanel_ then
        local lbl = warehousePanel_:FindById("warehouseBalanceLabel")
        if lbl then lbl:SetText(Shared.FormatMoney(currentBalance_)) end
    end
end

-- ============================================================================
-- 接收服务端仓库数据
-- ============================================================================

function ClientWarehouse.HandleWarehouseData(eventType, eventData)
    local itemsJson = eventData["ItemsJson"]:GetString()
    local items = Shared.Decode(itemsJson)
    if not items then items = {} end

    -- 更新仓库等级
    local lvVal = eventData:GetInt("WarehouseLevel", 0)
    if lvVal > 0 then
        warehouseLevel_ = lvVal
    end
    local rowsVal = eventData:GetInt("WarehouseRows", 0)
    if rowsVal > 0 then
        warehouseRows_ = rowsVal
    else
        warehouseRows_ = Config.GetWarehouseRows(warehouseLevel_)
    end

    warehouseItems_ = items
    selectedItems_ = {}
    print("[Warehouse] Received " .. #items .. " items, Lv" .. warehouseLevel_ .. " (" .. warehouseRows_ .. " rows)")

    ClientWarehouse.RenderGrid()
    updateToolbar()
end

-- ============================================================================
-- 渲染物品网格
-- ============================================================================

function ClientWarehouse.RenderGrid()
    if not warehousePanel_ or not gridContainer_ then return end

    local filtered = getFilteredItems()
    local filteredSet = {}
    for _, entry in ipairs(filtered) do
        filteredSet[entry.index] = true
    end
    filteredSetCache_ = filteredSet

    -- 计算显示行数
    displayRows_ = warehouseRows_
    for _, item in ipairs(warehouseItems_) do
        local gy = item.gridY or 1
        local gh = item.gridH or 1
        local bottom = gy + gh - 1
        if bottom > displayRows_ then displayRows_ = bottom end
    end

    -- 构建 gridMap_[r][c] = {item=item, index=idx}
    gridMap_ = {}
    cellToItem_ = {}
    for r = 1, displayRows_ do
        gridMap_[r] = {}
    end
    for idx, item in ipairs(warehouseItems_) do
        local gx = item.gridX or 1
        local gy = item.gridY or 1
        local gw = item.gridW or 1
        local gh = item.gridH or 1
        for r = gy, gy + gh - 1 do
            for c = gx, gx + gw - 1 do
                if gridMap_[r] then
                    gridMap_[r][c] = { item = item, index = idx }
                end
                local key = (r - 1) * COLS + c
                cellToItem_[key] = idx
            end
        end
    end

    refreshGridDisplay()
    updateToolbar()
end

-- ============================================================================
-- 出售操作
-- ============================================================================

-- 批量出售选中物品（弹出确认弹窗）
function ClientWarehouse.SellSelected()
    SellModule.SellSelected()
end

-- 出售结果处理
function ClientWarehouse.HandleSellResult(eventType, eventData)
    SellModule.HandleSellResult(eventType, eventData)
end

-- ============================================================================
-- 整理操作（发送服务端，服务端重排后返回新数据）
-- ============================================================================

function ClientWarehouse.RequestSort()
    if not serverConnection_ then return end
    serverConnection_:SendRemoteEvent(Config.EVENTS.WAREHOUSE_SORT, true)
    print("[Warehouse] Sending sort request")
end

-- ============================================================================
-- 仓库升级（参考 bidK MyWarehousePanel.showUpgradePopup）
-- ============================================================================

function ClientWarehouse.ShowUpgradePopup()
    UpgradeModule.ShowUpgradePopup()
end

-- ============================================================================
-- 升级结果处理
-- ============================================================================

function ClientWarehouse.HandleUpgradeResult(eventType, eventData)
    UpgradeModule.HandleUpgradeResult(eventType, eventData)
end

-- ============================================================================
-- 每帧更新：滑动选择逻辑
-- ============================================================================

--- 每帧更新，处理滑动选择
---@param dt number
function ClientWarehouse.Update(dt)
    -- ── 滑动选择逻辑 ─────────────────────────────────
    if selectMode_ and warehousePanel_ and warehousePanel_:IsVisible() then
        local mouseDown = input:GetMouseButtonDown(MOUSEB_LEFT)
        local justPressed = mouseDown and not wasMouseDown_
        wasMouseDown_ = mouseDown

        if mouseDown then
            if justPressed and not isDragSelecting_ then
                -- 刚按下：检测是否按在物品上，决定是否启动滑动选择
                local itemIdx = hitTestGridItem()
                if itemIdx then
                    isDragSelecting_ = true
                    dragVisited_ = {}
                    dragSkipped_ = false
                    -- 根据首个物品的当前状态决定操作方向
                    dragSelectAction_ = not selectedItems_[itemIdx]
                    -- 处理首个物品
                    dragVisited_[itemIdx] = true
                    if dragSelectAction_ then
                        selectedItems_[itemIdx] = true
                    else
                        selectedItems_[itemIdx] = nil
                    end
                    refreshGridDisplay()
                    updateToolbar()
                else
                    -- 按在空白处，跳过本次拖动（留给 ScrollView 滚动）
                    dragSkipped_ = true
                end
            elseif isDragSelecting_ then
                -- 拖动中：检测新物品并应用操作
                local itemIdx = hitTestGridItem()
                if itemIdx and not dragVisited_[itemIdx] then
                    dragVisited_[itemIdx] = true
                    if dragSelectAction_ then
                        selectedItems_[itemIdx] = true
                    else
                        selectedItems_[itemIdx] = nil
                    end
                    refreshGridDisplay()
                    updateToolbar()
                end
            end
        else
            -- 松开：结束滑动选择
            if isDragSelecting_ or dragSkipped_ then
                isDragSelecting_ = false
                dragSelectAction_ = nil
                dragVisited_ = {}
                dragSkipped_ = false
            end
            wasMouseDown_ = false
        end
    else
        -- 非出售模式或仓库不可见：重置状态
        if isDragSelecting_ or dragSkipped_ then
            isDragSelecting_ = false
            dragSelectAction_ = nil
            dragVisited_ = {}
            dragSkipped_ = false
            wasMouseDown_ = false
        end
    end

    -- ── 详情面板：滚动时自动隐藏 ─────────────────────
    if whDetailCurrentIdx_ and whScrollView_ then
        local _, sy = whScrollView_:GetScroll()
        if math.abs(sy - whDetailScrollY_) > 2 then
            HideWarehouseItemDetail()
        end
    end
end

return ClientWarehouse
