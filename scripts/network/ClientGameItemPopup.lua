-- ============================================================================
-- ClientGameItemPopup.lua - 物品浮窗系统（L3 详情 / L1-L2 筛选列表）
-- 从 ClientGame.lua 提取，保持所有功能不变
-- ============================================================================

local M = {}
local Shared = require("network.Shared")
local Config = require("game.Config")
local WarehouseGenerator = require("game.WarehouseGenerator")
local ImageCache = require("urhox-libs/UI/Core/ImageCache")

-- 依赖注入（由 M.Init 设置）
local UI = nil
---@type fun():string
local getWarehouseTypeId_ = nil

function M.Init(deps)
    UI = deps.UI
    getWarehouseTypeId_ = deps.getWarehouseTypeId
end

-- ============================================================================
-- 内部状态
-- ============================================================================

-- 详情面板
local detailPanel_ = nil
local detailCurrentItem_ = nil
local detailTitleDiamond_ = nil
local detailTitleLabel_ = nil
local detailValueLabel_ = nil
local detailCategoryLabel_ = nil
local detailImagePanel_ = nil
local detailDescLabel_ = nil
local detailGridThumb_ = nil

-- 列表面板
local listPanel_ = nil
local listFilterKey_ = nil
local listTitleLabel_ = nil
local listCountLabel_ = nil

-- 筛选面板内部状态
local listQualityBtns_ = {}
local listCategoryBtns_ = {}
local listSizeBtns_ = {}
local listBaseQuality_ = nil
local listBaseCategory_ = nil
local listBaseSizeKey_ = nil
local listVirtualList_ = nil
local listQualityLabel_ = nil
local listCategoryLabel_ = nil
local listSizeLabel_ = nil
local listPriceRangeLabel_ = nil
local listItemPool_ = {}   -- 当前仓库类型的完整物品池（缓存）

-- ============================================================================
-- 内部工具函数
-- ============================================================================

--- 创建 W×H 网格缩略图控件（复用自 bidK Utils.CreateGridThumb）
--- @return table { widget, update(w, h, color?) }
local function CreateGridThumb(maxCols, maxRows, cellSize, cellGap, opts)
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
            flexDirection = "row",
            gap = cellGap,
            children = rowChildren,
        }
    end

    local widget = UI.Panel {
        position = opts.position,
        right = opts.right,
        bottom = opts.bottom,
        flexDirection = "column",
        gap = cellGap,
        children = rowWidgets,
    }

    local function update(w, h, color)
        local fc = color or fillColor
        for r = 1, maxRows do
            for c = 1, maxCols do
                if r <= h and c <= w then
                    cells[r][c]:SetStyle({ backgroundColor = fc })
                else
                    cells[r][c]:SetStyle({ backgroundColor = emptyColor })
                end
            end
        end
    end

    return { widget = widget, update = update }
end

-- ============================================================================
-- 详情面板（L3）
-- ============================================================================

local function HideItemDetail()
    if detailPanel_ then detailPanel_:SetVisible(false) end
    detailCurrentItem_ = nil
end

local function HideItemList()
    if listPanel_ then listPanel_:SetVisible(false) end
    listFilterKey_ = nil
end

local function ShowItemDetail(item)
    if not detailPanel_ or not item then return end
    detailCurrentItem_ = item

    local rar = Config.GetRarity(item.quality)
    local cat = Config.GetCategory(item.category)

    detailTitleDiamond_:SetStyle({ fontColor = rar.color })
    detailTitleLabel_:SetText(item.name or "???")
    detailValueLabel_:SetText(Shared.FormatMoney(item.price or 0))
    detailCategoryLabel_:SetText("| " .. (cat and cat.name or ""))

    if item.image and item.image ~= "" then
        detailImagePanel_._imagePath = item.image
        detailImagePanel_:SetStyle({ backgroundColor = { 25, 28, 35, 255 } })
    else
        detailImagePanel_._imagePath = nil
        detailImagePanel_:SetStyle({ backgroundColor = { 35, 40, 52, 255 } })
    end

    detailDescLabel_:SetText(item.desc or "")

    -- 更新占格缩略图
    if detailGridThumb_ then
        detailGridThumb_.update(item.gridW or 1, item.gridH or 1)
    end

    HideItemList()
    detailPanel_:SetVisible(true)
end

--- 创建 L3 物品详情浮窗
function M.CreateItemDetailPanel()
    detailTitleDiamond_ = UI.Label {
        text = "◆", fontSize = 16,
        fontColor = { 180, 180, 180, 255 },
    }
    detailTitleLabel_ = UI.Label {
        text = "", fontSize = 14,
        fontColor = { 230, 230, 235, 255 },
        fontWeight = "bold",
        flexGrow = 1, flexShrink = 1,
    }
    local headerBar = UI.Panel {
        width = "100%",
        backgroundColor = { 48, 50, 58, 255 },
        borderRadius = 0,
        flexDirection = "row",
        alignItems = "center",
        padding = "3%",
        gap = 0,
        children = {
            detailTitleDiamond_,
            detailTitleLabel_,
            UI.Panel {
                width = 24, height = 24,
                borderRadius = 0,
                justifyContent = "center", alignItems = "center",
                onClick = function() HideItemDetail() end,
                children = {
                    UI.Label { text = "✕", fontSize = 13, fontColor = { 140, 145, 155, 200 } },
                },
            },
        },
    }

    detailValueLabel_ = UI.Label {
        text = "", fontSize = 12,
        fontColor = { 255, 220, 100, 255 },
    }
    detailCategoryLabel_ = UI.Label {
        text = "", fontSize = 11,
        fontColor = { 120, 125, 135, 200 },
    }
    -- 5×5 占格缩略图
    detailGridThumb_ = CreateGridThumb(5, 5, 6, 1, {
        position = "absolute", right = 1, bottom = 1,
    })
    detailImagePanel_ = UI.Panel {
        width = "100%", aspectRatio = 3,
        backgroundColor = { 25, 28, 35, 255 },
        borderRadius = 0,
        justifyContent = "center", alignItems = "center",
        overflow = "hidden",
        children = { detailGridThumb_.widget },
    }
    -- 自定义 Render：contain 居中图片（渲染时读取实时布局，避免首次 GetLayout 为 0 的问题）
    detailImagePanel_._imagePath = nil
    function detailImagePanel_:Render(nvg)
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
            fitW = maxW
            fitH = maxW / imgRatio
        else
            fitH = maxH
            fitW = maxH * imgRatio
        end
        if nativeW < fitW then
            fitW = nativeW
            fitH = nativeH
        end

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
        padding = "3%",
        gap = 0,
        children = {
            UI.Panel {
                width = "100%",
                borderRadius = 0,
                flexDirection = "row", alignItems = "center", gap = 0,
                children = {
                    UI.Label { text = "¥", fontSize = 12, fontColor = { 255, 220, 100, 255 } },
                    detailValueLabel_,
                    detailCategoryLabel_,
                },
            },
            detailImagePanel_,
        },
    }

    detailDescLabel_ = UI.Label {
        text = "", fontSize = 10,
        fontColor = { 120, 125, 135, 180 },
        width = "100%",
    }

    detailPanel_ = UI.Panel {
        position = "absolute",
        right = "36%", top = "10%",
        width = "22%",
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
                children = { detailDescLabel_ },
            },
        },
    }
    return detailPanel_
end

-- ============================================================================
-- 列表面板（L1/L2 筛选列表）
-- ============================================================================

--- VirtualList 常量
local LIST_COLS = 2

--- 基准卡片宽度（PC 1920 下约 354px），用于计算文字缩放系数
local CARD_BASE_W = 354

--- 根据屏幕尺寸动态计算卡片行高（高度 = 宽度 × 2/3）及文字缩放系数
local cardFontScale_ = 1.0
local function ComputeCardRowHeight()
    local dpr = graphics:GetDPR()
    local screenW = graphics:GetWidth() / dpr
    local listW = screenW * 0.55
    local contentW = listW * 0.67
    local cardW = contentW / 2  -- 两列各50%，无间距
    cardFontScale_ = math.max(0.6, math.min(1.0, cardW / CARD_BASE_W))
    return math.floor(cardW * 2 / 3)
end

--- 将 flat 列表转为行数据（每行 LIST_COLS 个）
local function makeRowData(items)
    local rows = {}
    for i = 1, #items, LIST_COLS do
        local row = {}
        for c = 0, LIST_COLS - 1 do
            row[c + 1] = items[i + c]  -- 末行不足时为 nil
        end
        rows[#rows + 1] = row
    end
    return rows
end

--- 创建单张卡片 widget（供 VirtualList createItem 复用）
local function createCardWidget()
    local s = cardFontScale_
    local fallbackLabel = UI.Label {
        text = "", fontSize = math.floor(11 * s),
        fontColor = { 100, 110, 130, 160 },
        textAlign = "center",
        pointerEvents = "none",
        visible = false,
    }

    local sizeThumb = CreateGridThumb(5, 5, 4, 1, {
        fillColor  = { 180, 195, 215, 200 },
        emptyColor = { 60, 70, 90, 80 },
        position = "absolute", right = 1, bottom = 1,
    })

    local imagePanel = UI.Panel {
        width = "100%",
        flexGrow = 1, flexBasis = 0, flexShrink = 1,
        backgroundColor = { 25, 28, 35, 255 },
        borderRadius = 0,
        justifyContent = "center", alignItems = "center",
        overflow = "hidden",
        children = { fallbackLabel, sizeThumb.widget },
    }

    local nameLabel = UI.Label {
        text = "", fontSize = math.floor(11 * s),
        fontColor = { 220, 225, 235, 255 },
        maxLines = 1, width = "100%", textAlign = "center",
        pointerEvents = "none",
    }

    local priceLabel = UI.Label {
        text = "", fontSize = math.floor(10 * s),
        fontColor = { 255, 220, 100, 255 },
        pointerEvents = "none",
    }

    local card = UI.Panel {
        width = "50%",
        borderWidth = 1,
        borderColor = { 65, 75, 95, 140 },
        borderRadius = 0,
        backgroundColor = { 36, 40, 50, 240 },
        flexDirection = "column",
        overflow = "hidden",
        children = {
            imagePanel,
            UI.Panel {
                width = "100%", padding = { math.floor(4 * s), math.floor(5 * s) }, gap = math.floor(2 * s),
                flexDirection = "column", alignItems = "center",
                children = { nameLabel, priceLabel },
            },
        },
    }

    return {
        panel      = card,
        imagePanel = imagePanel,
        fallbackLabel = fallbackLabel,
        nameLabel  = nameLabel,
        priceLabel = priceLabel,
        sizeThumb  = sizeThumb,
        _item      = nil,  -- 当前绑定的 item 引用
    }
end

--- 绑定单张卡片数据（始终显示完整信息）
local function bindCard(cw, item)
    if not item then
        cw.panel:SetVisible(false)
        cw._item = nil
        return
    end
    cw._item = item

    local rar = Config.GetRarity(item.quality)

    -- 图片：直接用 backgroundImage + backgroundFit contain（避免 GetLayout 首次为 0 的问题）
    if item.image and item.image ~= "" then
        cw.imagePanel:SetStyle({
            backgroundImage = item.image,
            backgroundFit = "contain",
            backgroundColor = { 25, 28, 35, 255 },
        })
        cw.fallbackLabel:SetVisible(false)
    else
        cw.imagePanel:SetStyle({
            backgroundImage = "",
            backgroundColor = { rar.color[1], rar.color[2], rar.color[3], 30 },
        })
        cw.fallbackLabel:SetText(item.name or "")
        cw.fallbackLabel:SetStyle({ fontColor = { rar.color[1], rar.color[2], rar.color[3], 120 } })
        cw.fallbackLabel:SetVisible(true)
    end

    -- 品质色边框
    cw.panel:SetStyle({
        borderColor = { rar.color[1], rar.color[2], rar.color[3], 140 },
    })

    -- 名称
    cw.nameLabel:SetText(item.name or "")
    cw.nameLabel:SetStyle({ fontColor = rar.color })

    -- 价格
    cw.priceLabel:SetText("¥" .. Shared.FormatMoney(item.price or 0))

    -- 占格缩略图
    cw.sizeThumb.update(item.gridW or 1, item.gridH or 1)

    cw.panel:SetVisible(true)
end

--- 刷新筛选列表内容
local function RefreshItemList()
    if not listVirtualList_ then return end

    local filtered = {}
    for _, item in ipairs(listItemPool_) do
        local pass = true
        if listBaseSizeKey_ then
            local sk = item.gridW .. "x" .. item.gridH
            if sk ~= listBaseSizeKey_ then pass = false end
        end
        if listBaseQuality_ and item.quality ~= listBaseQuality_ then
            pass = false
        end
        if listBaseCategory_ and item.category ~= listBaseCategory_ then
            pass = false
        end
        if pass then filtered[#filtered + 1] = item end
    end

    listCountLabel_:SetText(#filtered .. " 件")

    -- 价格区间
    if listPriceRangeLabel_ then
        if #filtered > 0 then
            local minP, maxP = math.huge, -math.huge
            for _, it in ipairs(filtered) do
                local p = it.price or 0
                if p < minP then minP = p end
                if p > maxP then maxP = p end
            end
            listPriceRangeLabel_:SetText(Shared.FormatMoney(minP) .. " ~ " .. Shared.FormatMoney(maxP))
        else
            listPriceRangeLabel_:SetText("")
        end
    end

    -- 标题回显
    if listQualityLabel_ then
        if listBaseQuality_ then
            local rar = Config.GetRarity(listBaseQuality_)
            listQualityLabel_:SetText("品质：" .. rar.name)
            listQualityLabel_:SetStyle({ fontColor = rar.color })
        else
            listQualityLabel_:SetText("品质")
            listQualityLabel_:SetStyle({ fontColor = { 110, 118, 135, 180 } })
        end
    end
    if listCategoryLabel_ then
        if listBaseCategory_ then
            local cat = Config.GetCategory(listBaseCategory_)
            listCategoryLabel_:SetText("类型：" .. (cat and cat.name or ""))
        else
            listCategoryLabel_:SetText("类型")
        end
    end
    if listSizeLabel_ then
        if listBaseSizeKey_ then
            listSizeLabel_:SetText("轮廓：" .. listBaseSizeKey_)
        else
            listSizeLabel_:SetText("轮廓")
        end
    end

    -- 更新品质按钮样式
    for id, btn in pairs(listQualityBtns_) do
        if id == listBaseQuality_ then
            btn:SetStyle({ borderColor = { 255, 255, 255, 200 }, borderWidth = 2 })
        else
            btn:SetStyle({ borderColor = { 70, 75, 88, 120 }, borderWidth = 1 })
        end
    end
    -- 更新类别按钮样式
    for id, btn in pairs(listCategoryBtns_) do
        if id == listBaseCategory_ then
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
    -- 更新尺寸按钮样式
    for key, btn in pairs(listSizeBtns_) do
        if key == listBaseSizeKey_ then
            btn:SetStyle({ borderColor = { 255, 255, 255, 200 }, borderWidth = 2 })
        else
            btn:SetStyle({ borderColor = { 65, 72, 85, 120 }, borderWidth = 1 })
        end
    end

    listVirtualList_:SetData(makeRowData(filtered))
end

--- 加载当前仓库类型的完整物品池（懒加载，字段映射为统一格式）
local function EnsureItemPool()
    if #listItemPool_ > 0 then return end
    local warehouseTypeId = getWarehouseTypeId_()
    if warehouseTypeId == "" then return end

    local raw = WarehouseGenerator.GetItemPool(warehouseTypeId)
    for _, r in ipairs(raw) do
        listItemPool_[#listItemPool_ + 1] = {
            name     = r.name,
            gridW    = r.w or 1,
            gridH    = r.h or 1,
            quality  = r.rarity,
            price    = r.value or 0,
            image    = r.image or "",
            desc     = r.desc or "",
            category = r.category,
        }
    end
    -- 按面积升序，同面积按价格升序
    table.sort(listItemPool_, function(a, b)
        local areaA = a.gridW * a.gridH
        local areaB = b.gridW * b.gridH
        if areaA ~= areaB then return areaA < areaB end
        return a.price < b.price
    end)

    -- 预加载所有物品图片到 UI ImageCache，避免渲染时逐帧阻塞
    for _, item in ipairs(listItemPool_) do
        if item.image and item.image ~= "" then
            ImageCache.Get(item.image)
        end
    end
end

local function ShowItemList(filterQuality, sizeKey)
    if not listPanel_ then return end
    EnsureItemPool()
    listBaseQuality_ = filterQuality
    listBaseCategory_ = nil   -- 每次打开重置类别筛选
    listBaseSizeKey_ = sizeKey

    if filterQuality then
        local rar = Config.GetRarity(filterQuality)
        listTitleLabel_:SetText(rar.name .. "品质 " .. (sizeKey or ""))
        listTitleLabel_:SetStyle({ fontColor = rar.color })
    else
        listTitleLabel_:SetText("尺寸 " .. (sizeKey or "") .. " 的物品")
        listTitleLabel_:SetStyle({ fontColor = { 225, 228, 235, 255 } })
    end

    RefreshItemList()
    HideItemDetail()
    listPanel_:SetVisible(true)
    listFilterKey_ = (filterQuality or "") .. "|" .. (sizeKey or "")
end

local function ToggleItemList(filterQuality, sizeKey)
    local newKey = (filterQuality or "") .. "|" .. (sizeKey or "")
    if listFilterKey_ == newKey then
        HideItemList()
    else
        ShowItemList(filterQuality, sizeKey)
    end
end

--- 创建 L1/L2 筛选列表面板
function M.CreateItemListPanel()
    local LIST_CARD_ROW_HEIGHT = ComputeCardRowHeight()

    listTitleLabel_ = UI.Label {
        text = "匹配物品", fontSize = 14,
        fontColor = { 225, 228, 235, 255 },
        fontWeight = "bold",
    }
    listCountLabel_ = UI.Label {
        text = "", fontSize = 11,
        fontColor = { 150, 158, 170, 200 },
        flexGrow = 1, flexShrink = 1,
    }
    local headerBar = UI.Panel {
        width = "100%",
        backgroundColor = { 40, 43, 52, 255 },
        borderRadius = 0,
        flexDirection = "row", alignItems = "center",
        padding = "2.5%", gap = 0,
        children = {
            listTitleLabel_, listCountLabel_,
            UI.Panel {
                width = 26, height = 26,
                borderRadius = 0,
                justifyContent = "center", alignItems = "center",
                onClick = function() HideItemList() end,
                children = {
                    UI.Label { text = "✕", fontSize = 14, fontColor = { 150, 155, 168, 220 } },
                },
            },
        },
    }

    -- 价格区间信息条（在 header 和主体之间）
    listPriceRangeLabel_ = UI.Label {
        text = "", fontSize = 10,
        fontColor = { 180, 190, 160, 200 },
    }
    local priceBar = UI.Panel {
        width = "100%",
        backgroundColor = { 35, 38, 46, 255 },
        borderRadius = 0,
        paddingHorizontal = "2.5%", paddingVertical = "1%",
        children = { listPriceRangeLabel_ },
    }

    -- 品质筛选按钮
    local qualityChildren = {}
    listQualityBtns_ = {}
    for _, rar in ipairs(Config.RARITY) do
        local rarId = rar.id
        local btn = UI.Panel {
            width = 26, height = 26,
            borderWidth = 1,
            borderColor = { 70, 75, 88, 120 },
            backgroundColor = { rar.color[1], rar.color[2], rar.color[3], 35 },
            justifyContent = "center", alignItems = "center",
            onClick = function()
                if listBaseQuality_ == rarId then
                    listBaseQuality_ = nil
                else
                    listBaseQuality_ = rarId
                end
                RefreshItemList()
            end,
            children = {
                UI.Label { text = "◆", fontSize = 13, fontColor = rar.color, pointerEvents = "none" },
            },
        }
        listQualityBtns_[rarId] = btn
        qualityChildren[#qualityChildren + 1] = btn
    end

    -- 类别筛选按钮（首字方块）
    local categoryChildren = {}
    listCategoryBtns_ = {}
    for _, cat in ipairs(Config.CATEGORIES) do
        local catId = cat.id
        local twoChars = cat.name:sub(1, 6)  -- UTF-8 中文两字 6 bytes
        local btn = UI.Panel {
            width = "25%", height = 26,
            borderWidth = 1,
            borderColor = { 65, 72, 85, 120 },
            backgroundColor = { 42, 47, 58, 180 },
            justifyContent = "center", alignItems = "center",
            onClick = function()
                if listBaseCategory_ == catId then
                    listBaseCategory_ = nil
                else
                    listBaseCategory_ = catId
                end
                RefreshItemList()
            end,
            children = {
                UI.Label {
                    text = twoChars, fontSize = 11,
                    fontColor = { 180, 185, 200, 220 },
                    pointerEvents = "none",
                },
            },
        }
        listCategoryBtns_[catId] = btn
        categoryChildren[#categoryChildren + 1] = btn
    end

    -- 尺寸筛选按钮（网格缩略图，按行分组：同高度一行）
    local ALL_SIZES = {}
    for h = 1, 5 do
        for w = 1, 5 do
            ALL_SIZES[#ALL_SIZES + 1] = w .. "x" .. h
        end
    end
    local sizeChildren = {}
    listSizeBtns_ = {}
    for _, sk in ipairs(ALL_SIZES) do
        local w, h = sk:match("(%d+)x(%d+)")
        w, h = tonumber(w), tonumber(h)
        local thumb = CreateGridThumb(5, 5, 4, 1, {
            fillColor = { 180, 190, 210, 220 },
            emptyColor = { 40, 45, 55, 100 },
        })
        thumb.update(w, h)
        local btn = UI.Panel {
            width = "20%", aspectRatio = 1,
            padding = 3,
            borderWidth = 1,
            borderColor = { 65, 72, 85, 120 },
            backgroundColor = { 42, 47, 58, 180 },
            justifyContent = "center", alignItems = "center",
            onClick = function()
                if listBaseSizeKey_ == sk then
                    listBaseSizeKey_ = nil
                else
                    listBaseSizeKey_ = sk
                end
                RefreshItemList()
            end,
            children = { thumb.widget },
        }
        listSizeBtns_[sk] = btn
        sizeChildren[#sizeChildren + 1] = btn
    end

    -- 筛选标题 labels（回显当前选中值）
    listQualityLabel_ = UI.Label { text = "品质", fontSize = 10, fontColor = { 110, 118, 135, 180 } }
    listCategoryLabel_ = UI.Label { text = "类型", fontSize = 10, fontColor = { 110, 118, 135, 180 } }
    listSizeLabel_ = UI.Label { text = "轮廓", fontSize = 10, fontColor = { 110, 118, 135, 180 } }

    -- 左侧筛选栏
    local filterSidebar = UI.Panel {
        width = "33%",
        flexShrink = 0,
        flexDirection = "column",
        backgroundColor = { 30, 33, 42, 255 },
        borderRadius = 0,
        padding = "3%", gap = 0,
        children = {
            -- 品质区域
            listQualityLabel_,
            UI.Panel {
                width = "100%",
                flexDirection = "row", flexWrap = "wrap",
                borderRadius = 0,
                gap = 0,
                children = qualityChildren,
            },
            -- 分隔线
            UI.Panel { width = "100%", height = 1, backgroundColor = { 55, 60, 72, 120 } },
            -- 类别区域
            listCategoryLabel_,
            UI.Panel {
                width = "100%",
                flexDirection = "row", flexWrap = "wrap",
                borderRadius = 0,
                gap = 0,
                children = categoryChildren,
            },
            -- 分隔线
            UI.Panel { width = "100%", height = 1, backgroundColor = { 55, 60, 72, 120 } },
            -- 尺寸区域
            listSizeLabel_,
            UI.ScrollView {
                width = "100%",
                flexGrow = 1, flexBasis = 0,
                borderRadius = 0,
                children = {
                    UI.Panel {
                        width = "100%",
                        flexDirection = "row", flexWrap = "wrap",
                        borderRadius = 0,
                        gap = 0,
                        children = sizeChildren,
                    },
                },
            },
        },
    }

    -- 右侧卡片列表
    listVirtualList_ = UI.VirtualList {
        flexGrow = 1, flexBasis = 0,
        backgroundColor = { 26, 29, 36, 255 },
        data = {},
        itemHeight = LIST_CARD_ROW_HEIGHT,
        itemGap = 0,
        poolBuffer = 3,
        createItem = function()
            local card1 = createCardWidget()
            local card2 = createCardWidget()
            local row = UI.Panel {
                width = "100%", height = LIST_CARD_ROW_HEIGHT,
                flexDirection = "row",
                borderRadius = 0,
                children = { card1.panel, card2.panel },
            }
            row._cards = { card1, card2 }
            return row
        end,
        bindItem = function(widget, rowData, index)
            local cards = widget._cards
            for c = 1, LIST_COLS do
                local cw = cards[c]
                local item = rowData[c]
                bindCard(cw, item)
                -- 点击跳转详情
                if item then
                    local capturedItem = item
                    cw.panel.onClick = function()
                        ShowItemDetail(capturedItem)
                    end
                else
                    cw.panel.onClick = nil
                end
            end
        end,
    }

    -- 主体区：左筛选 + 右列表，一行两列
    local bodyRow = UI.Panel {
        width = "100%",
        flexGrow = 1, flexBasis = 0,
        flexDirection = "row",
        borderRadius = 0,
        overflow = "hidden",
        children = {
            filterSidebar,
            UI.Panel { width = 1, backgroundColor = { 50, 55, 68, 180 } },
            listVirtualList_,
        },
    }

    listPanel_ = UI.Panel {
        position = "absolute",
        right = "36%", top = "6%",
        width = "55%", height = "84%",
        borderWidth = 2,
        borderColor = { 55, 60, 72, 220 },
        borderRadius = 0,
        flexDirection = "column",
        overflow = "hidden",
        visible = false,
        children = {
            headerBar,
            UI.Panel { width = "100%", height = 1, backgroundColor = { 50, 55, 68, 200 } },
            priceBar,
            bodyRow,
        },
    }
    return listPanel_
end

-- ============================================================================
-- 网格点击分发
-- ============================================================================

--- 网格物品点击分发
function M.OnGridItemClick(gridWidget, event)
    -- event.x/y 经过 screenToWidgetLocal 处理；对于无 transform 的 widget，
    -- 它就是屏幕 base pixels 坐标，与 input.mousePosition / dpr 等价。
    local sx, sy
    if event and event.x then
        sx, sy = event.x, event.y
    else
        local dpr = graphics:GetDPR()
        sx = input.mousePosition.x / dpr
        sy = input.mousePosition.y / dpr
    end
    local item, revLevel = gridWidget:HitTestItem(sx, sy)
    if not item then
        HideItemDetail()
        HideItemList()
        return
    end

    local sizeKey = item.gridW .. "x" .. item.gridH

    if revLevel >= 3 then
        HideItemList()
        if detailCurrentItem_ and detailCurrentItem_.id == item.id then
            HideItemDetail()
        else
            ShowItemDetail(item)
        end
    elseif revLevel == 2 then
        HideItemDetail()
        ToggleItemList(item.quality, sizeKey)
    elseif revLevel == 1 then
        HideItemDetail()
        ToggleItemList(nil, sizeKey)
    end
end

-- ============================================================================
-- 重置
-- ============================================================================

function M.Reset()
    HideItemDetail()
    HideItemList()
    listItemPool_ = {}
end

return M
