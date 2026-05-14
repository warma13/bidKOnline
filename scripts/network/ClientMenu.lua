-- ============================================================================
-- ClientMenu.lua - 菜单界面（主菜单/区域选择/竞拍大厅/匹配等待）
-- ============================================================================

local ClientMenu = {}
local MenuData = require("game.MenuData")
local Config = require("game.Config")
local Shared = require("network.Shared")
local AudioManager = require("game.AudioManager")
local CommonUI = require("network.CommonUI")
local PiggyBankModule = require("network.ClientMenuPiggyBank")
local MatchDialogModule = require("network.ClientMenuMatchDialog")

---@type any
local UI = nil

-- 选择状态
local selectedRegion_ = nil
local selectedCharIdx_ = 1
local selectedCharacter_ = MenuData.CHARACTERS[1]
local selectedDiffIdx_ = 1  -- 当前选中的难度索引（对应 Config.REGIONS[].difficulties[]）

-- 卡片引用
local regionCards_ = {}

-- 竞拍大厅界面的动态控件引用
local lobbyCharTitleLabel_ = nil
local lobbyCharNameLabel_ = nil
local lobbyCharDescLabel_ = nil
local lobbyCharSkillLabel_ = nil
local lobbyPortraitPanel_ = nil
local lobbyAvatarPanels_ = {}
local lobbyWarehouseNameLabel_ = nil
local lobbyWarehouseDescLabel_ = nil
local lobbyRoundsLabel_ = nil
local lobbyPlayersLabel_ = nil
local lobbyBgPanel_ = nil
local lobbyTopTitle_ = nil
local lobbyTopSubtitle_ = nil

-- 难度选择控件引用
local diffBtns_ = {}
local diffBtnLabels_ = {}
local lobbyEntryFeeLabel_ = nil
local lobbyExpectedLabel_ = nil

-- AI 补位开关状态
local aiFillEnabled_ = true

-- 前置声明（在 CreateRegionLobby 中实现）
local RefreshLobbyCharInfo = function() end
local RefreshLobbyInfo = function() end
local RefreshDiffSelection = function() end

-- 在线人数标签引用
local onlineCountLabel_ = nil

-- 回调
ClientMenu.onStartMatch = nil       -- 由编排层设置
ClientMenu.onCancelMatch = nil      -- 由编排层设置
ClientMenu.onOpenLeaderboard = nil   -- 由编排层设置
ClientMenu.onOpenSettings = nil      -- 由编排层设置
ClientMenu.onCollectPiggyBank = nil  -- 由编排层设置

-- ============================================================================
-- 公共接口
-- ============================================================================

function ClientMenu.GetSelections()
    -- 查找当前区域对应的 Config 难度
    local configRegion = nil
    local regionId = selectedRegion_ and selectedRegion_.id or "oldtown"
    for _, r in ipairs(Config.REGIONS) do
        if r.id == regionId then configRegion = r; break end
    end
    local difficulties = configRegion and configRegion.difficulties or {}
    local diff = difficulties[selectedDiffIdx_]

    return {
        region = regionId,
        character = selectedCharacter_ and selectedCharacter_.name or "赵沐瑶",
        difficulty = diff and diff.level or "easy",
        difficultyIdx = selectedDiffIdx_,
        aiFill = aiFillEnabled_,
    }
end

function ClientMenu.ShowCharacterSelect()
    -- 保留上次选择的区域，不重置
end

-- ============================================================================
-- 通用：左上角金币面板（绝对定位包装）
-- ============================================================================

local function CreateGoldPanelAbsolute(labelId)
    local panel = CommonUI.CreateGoldPanel({
        labelId = labelId,
        onSettings = function()
            if ClientMenu.onOpenSettings then
                ClientMenu.onOpenSettings()
            end
        end,
    })
    panel:SetStyle({ position = "absolute", left = 20, top = 16 })
    return panel
end

-- ============================================================================
-- 创建所有菜单界面
-- ============================================================================

function ClientMenu.CreateScreens(uiLib)
    UI = uiLib
    CommonUI.Init(uiLib)
    PiggyBankModule.Init({
        UI = uiLib,
        getOnCollectPiggyBank = function() return ClientMenu.onCollectPiggyBank end,
    })
    MatchDialogModule.Init({
        UI = uiLib,
        getOnCancelMatch = function() return ClientMenu.onCancelMatch end,
        getSelectedRegion = function() return selectedRegion_ end,
        getSelectedCharacter = function() return selectedCharacter_ end,
        getSelectedDiffIdx = function() return selectedDiffIdx_ end,
        getAiFillEnabled = function() return aiFillEnabled_ end,
    })

    return {
        CreateMainMenu(),
        CreateRegionSelect(),
        CreateRegionLobby(),
    }
end

-- ============================================================================
-- 界面1: 主菜单
-- ============================================================================

function CreateMainMenu()
    return UI.Panel {
        id = "mainMenu",
        position = "absolute",
        left = 0, top = 0,
        width = "100%",
        height = "100%",
        backgroundColor = { 15, 18, 30, 255 },
        backgroundImage = "image/main_hall_bg.jpg",
        backgroundFit = "cover",
        borderRadius = 0,
        children = {
            -- 顶部居中：在线人数
            UI.Panel {
                position = "absolute",
                left = 0, top = 14,
                width = "100%",
                alignItems = "center",
                pointerEvents = "none",
                children = {
                    UI.Panel {
                        flexDirection = "row",
                        alignItems = "center",
                        gap = 6,
                        backgroundColor = { 0, 0, 0, 120 },
                        paddingHorizontal = 14,
                        paddingVertical = 5,
                        borderRadius = 14,
                        children = {
                            UI.Panel {
                                width = 8, height = 8,
                                borderRadius = 4,
                                backgroundColor = { 80, 220, 120, 255 },
                            },
                            UI.Label {
                                id = "onlineCountLabel",
                                text = "",
                                fontSize = 13,
                                fontColor = { 200, 210, 230, 255 },
                            },
                        },
                    },
                },
            },
            -- 左上角金币 + 存钱罐
            UI.Panel {
                position = "absolute",
                left = 20, top = 16,
                flexDirection = "row",
                alignItems = "center",
                gap = 10,
                children = {
                    CommonUI.CreateGoldPanel({
                        labelId = "menuBalanceLabel",
                    }),
                    -- 存钱罐按钮
                    UI.Panel {
                        flexDirection = "row", alignItems = "center",
                        backgroundColor = { 50, 40, 15, 200 },
                        paddingHorizontal = 10, paddingVertical = 5,
                        borderRadius = 16, borderWidth = 1,
                        borderColor = { 200, 160, 50, 150 },
                        onClick = function(self)
                            AudioManager.PlayClick()
                            ClientMenu.ShowPiggyBankDialog()
                        end,
                        children = {
                            UI.Panel { width = 22, height = 22, backgroundImage = "image/piggy_bank_icon_20260408094733.png", backgroundFit = "contain" },
                            UI.Label {
                                id = "piggyIconBadge",
                                text = "",
                                fontSize = 13,
                                fontColor = { 255, 220, 100, 255 },
                                fontWeight = "bold",
                                marginLeft = 4,
                            },
                        },
                    },
                    -- 设置按钮
                    UI.Button {
                        text = "设置", height = 30, paddingHorizontal = 12, fontSize = 13,
                        backgroundColor = { 40, 40, 55, 180 }, textColor = { 200, 200, 220, 255 },
                        borderRadius = 16, borderWidth = 1, borderColor = { 100, 100, 130, 120 },
                        onClick = function()
                            AudioManager.PlayClick()
                            if ClientMenu.onOpenSettings then
                                ClientMenu.onOpenSettings()
                            end
                        end,
                    },
                },
            },
            -- 左下角按钮区
            UI.Panel {
                position = "absolute",
                left = 24,
                bottom = 24,
                flexDirection = "row",
                gap = 10,
                children = {
                    UI.Button {
                        text = "仓库",
                        width = 120,
                        height = 44,
                        fontSize = 18,
                        backgroundColor = { 50, 45, 30, 200 },
                        textColor = { 255, 220, 140, 255 },
                        borderRadius = 6,
                        borderWidth = 1,
                        borderColor = { 160, 130, 60, 180 },
                        onClick = function(self)
                            AudioManager.PlayClick()
                            if _G._switchScreen then
                                _G._switchScreen("warehouse")
                            end
                        end,
                    },
                },
            },
            -- 右下角按钮区域
            UI.Panel {
                position = "absolute",
                right = 24,
                bottom = 24,
                alignItems = "flex-end",
                gap = 12,
                children = {
                    -- 富豪榜按钮
                    UI.Button {
                        text = "富豪榜",
                        width = 160,
                        height = 44,
                        fontSize = 18,
                        backgroundColor = { 40, 40, 40, 180 },
                        textColor = { 230, 230, 230, 255 },
                        borderRadius = 6,
                        onClick = function(self)
                            AudioManager.PlayClick()
                            if ClientMenu.onOpenLeaderboard then
                                ClientMenu.onOpenLeaderboard()
                            end
                        end,
                    },
                    -- 竞拍按钮
                    UI.Button {
                        text = "竞拍 »",
                        width = 200,
                        height = 56,
                        fontSize = 24,
                        backgroundColor = { 180, 200, 40, 230 },
                        textColor = { 30, 30, 30, 255 },
                        borderRadius = 8,
                        onClick = function(self)
                            AudioManager.PlayClick()
                            SwitchMenuScreen("regionSelect")
                        end,
                    },
                },
            },
        }
    }
end

-- ============================================================================
-- 界面2: 区域选择（地图 + 区域标签）
-- ============================================================================

function CreateRegionSelect()
    local regionLabels = {}
    regionCards_ = {}

    for _, region in ipairs(MenuData.REGIONS) do
        local leftPct = string.format("%.0f%%", region.mapX * 100)
        local topPct  = string.format("%.0f%%", region.mapY * 100)

        local label = UI.Button {
            id = "regionCard_" .. region.id,
            text = region.name,
            position = "absolute",
            left = leftPct,
            top = topPct,
            height = 40,
            paddingLeft = 20, paddingRight = 20,
            fontSize = 18,
            backgroundColor = { 30, 30, 30, 180 },
            textColor = { 240, 240, 240, 255 },
            borderRadius = 4,
            borderWidth = 1,
            borderColor = { 120, 120, 120, 150 },
            onClick = function(self)
                AudioManager.PlayClick()
                selectedRegion_ = region
                RefreshLobbyInfo()
                RefreshLobbyCharInfo()
                SwitchMenuScreen("regionLobby")
            end,
        }
        regionCards_[region.id] = label
        table.insert(regionLabels, label)
    end

    return UI.Panel {
        id = "regionSelect",
        position = "absolute",
        left = 0, top = 0,
        width = "100%",
        height = "100%",
        backgroundColor = { 10, 12, 25, 255 },
        backgroundImage = Config.WORLD_MAP_BG,
        backgroundFit = "cover",
        visible = false,
        children = {
            -- 左上角金币显示
            CreateGoldPanelAbsolute("regionBalanceLabel"),
            -- 顶部标题（居中）
            UI.Panel {
                position = "absolute",
                left = 0, top = 12,
                width = "100%",
                alignItems = "center",
                children = {
                    UI.Label {
                        text = "选择竞拍区域",
                        fontSize = 20,
                        fontColor = { 230, 230, 230, 255 },
                    },
                },
            },
            -- 左下角返回按钮
            UI.Button {
                position = "absolute",
                left = 12,
                bottom = 12,
                text = "返回",
                height = 36,
                paddingLeft = 14, paddingRight = 14,
                fontSize = 14,
                backgroundColor = { 30, 30, 30, 180 },
                textColor = { 220, 220, 220, 255 },
                borderRadius = 4,
                onClick = function() AudioManager.PlayClick() SwitchMenuScreen("mainMenu") end,
            },
            table.unpack(regionLabels),
        }
    }
end

-- ============================================================================
-- 界面3: 竞拍大厅（三栏布局：左侧角色信息 + 中间立绘 + 右侧仓库信息）
-- ============================================================================

-- 刷新角色信息
RefreshLobbyCharInfo = function()
    local ch = MenuData.CHARACTERS[selectedCharIdx_]
    if not ch then return end
    selectedCharacter_ = ch

    if lobbyCharTitleLabel_ then lobbyCharTitleLabel_:SetText(ch.ability or "") end
    if lobbyCharNameLabel_ then lobbyCharNameLabel_:SetText(ch.name) end
    if lobbyCharDescLabel_ then lobbyCharDescLabel_:SetText(ch.description or "") end
    if lobbyCharSkillLabel_ then
        lobbyCharSkillLabel_:SetText("擅长: " .. (ch.specialty or "通才"))
    end

    -- 更新立绘
    if lobbyPortraitPanel_ and ch.portrait then
        lobbyPortraitPanel_:SetStyle({ backgroundImage = ch.portrait })
    end

    -- 更新头像高亮
    for i, panel in ipairs(lobbyAvatarPanels_) do
        if i == selectedCharIdx_ then
            panel:SetStyle({
                borderColor = { 255, 200, 80, 255 }, borderWidth = 2,
            })
        else
            panel:SetStyle({
                borderColor = { 60, 65, 80, 150 }, borderWidth = 1,
            })
        end
    end
end

-- 刷新区域信息
RefreshLobbyInfo = function()
    local region = selectedRegion_
    if not region then
        region = MenuData.REGIONS[1]
        selectedRegion_ = region
    end

    if lobbyWarehouseNameLabel_ then
        local names = region.warehouseNames or {}
        lobbyWarehouseNameLabel_:SetText(table.concat(names, " / "))
    end
    if lobbyWarehouseDescLabel_ then
        lobbyWarehouseDescLabel_:SetText(region.description or "")
    end
    if lobbyRoundsLabel_ then
        lobbyRoundsLabel_:SetText(tostring(region.rounds or 5))
    end
    if lobbyPlayersLabel_ then
        lobbyPlayersLabel_:SetText(tostring(region.players or 4) .. "人")
    end

    -- 更新背景
    if lobbyBgPanel_ and region.bg then
        lobbyBgPanel_:SetStyle({ backgroundImage = region.bg })
    end
    -- 更新顶栏标题
    if lobbyTopTitle_ then lobbyTopTitle_:SetText("竞拍大厅") end
    if lobbyTopSubtitle_ then lobbyTopSubtitle_:SetText("- " .. region.name) end

    -- 切换区域时重置难度索引并刷新
    selectedDiffIdx_ = 1
    RefreshDiffSelection()
end

-- 刷新难度选择（按钮高亮、入场费、资产需求）
RefreshDiffSelection = function()
    local regionId = selectedRegion_ and selectedRegion_.id or "oldtown"
    local configRegion = nil
    for _, r in ipairs(Config.REGIONS) do
        if r.id == regionId then configRegion = r; break end
    end
    local difficulties = configRegion and configRegion.difficulties or {}

    -- 计算最大难度数（动态隐藏多余按钮）
    local maxCount = #diffBtns_
    for i = 1, maxCount do
        if i <= #difficulties then
            diffBtns_[i]:SetStyle({ display = "flex" })
            diffBtnLabels_[i]:SetText(difficulties[i].label)
            if i == selectedDiffIdx_ then
                diffBtns_[i]:SetStyle({
                    borderColor = { 255, 200, 80, 255 }, borderWidth = 2,
                    backgroundColor = { 60, 65, 90, 240 },
                })
            else
                diffBtns_[i]:SetStyle({
                    borderColor = { 60, 65, 80, 150 }, borderWidth = 1,
                    backgroundColor = { 35, 40, 60, 180 },
                })
            end
        else
            diffBtns_[i]:SetStyle({ display = "none" })
        end
    end

    -- 更新入场费和资产需求
    local diff = difficulties[selectedDiffIdx_]
    if diff and lobbyEntryFeeLabel_ then
        if diff.entryFee <= 0 then
            lobbyEntryFeeLabel_:SetText("入场费: 免费")
            lobbyEntryFeeLabel_:SetStyle({ fontColor = { 160, 220, 160, 255 } })
        else
            lobbyEntryFeeLabel_:SetText("入场费: " .. Shared.FormatMoney(diff.entryFee))
            lobbyEntryFeeLabel_:SetStyle({ fontColor = { 255, 220, 100, 255 } })
        end
    end
    if diff and lobbyExpectedLabel_ then
        local ev = diff.expectedValue or 0
        if ev > 0 then
            lobbyExpectedLabel_:SetText("期望价值: " .. Shared.FormatMoney(ev))
            lobbyExpectedLabel_:SetStyle({ display = "flex" })
        else
            lobbyExpectedLabel_:SetStyle({ display = "none" })
        end
    end
end

function CreateRegionLobby()
    local C = {
        accent = { 255, 200, 80, 255 },
        textPrimary = { 230, 235, 250, 255 },
        textSecondary = { 160, 170, 200, 255 },
        textMuted = { 120, 130, 160, 255 },
        bgDark = { 15, 18, 30, 255 },
        panelBg = { 15, 18, 28, 180 },
        cardBg = { 30, 35, 55, 220 },
        gridSlotBorder = { 60, 65, 80, 150 },
    }

    -- =========================================================================
    -- 左侧：角色详情控件
    -- =========================================================================
    lobbyCharTitleLabel_ = UI.Label {
        text = "", fontSize = 11,
        fontColor = C.accent, fontWeight = "bold",
    }
    lobbyCharNameLabel_ = UI.Label {
        text = "", fontSize = 18,
        fontColor = C.textPrimary, fontWeight = "bold",
    }
    lobbyCharDescLabel_ = UI.Label {
        text = "", fontSize = 10,
        fontColor = C.textSecondary, lineHeight = 1.5,
        whiteSpace = "normal", width = "100%", flexShrink = 1,
    }
    lobbyCharSkillLabel_ = UI.Label {
        text = "", fontSize = 10,
        fontColor = { 180, 220, 255, 255 }, lineHeight = 1.3,
        whiteSpace = "normal", width = "100%", flexShrink = 1,
    }

    -- =========================================================================
    -- 中间：角色全身立绘
    -- =========================================================================
    lobbyPortraitPanel_ = UI.Panel {
        width = "100%", height = "100%",
        backgroundImage = "",
        backgroundFit = "contain",
    }
    local centerPortraitPanel = UI.Panel {
        flexGrow = 1, flexShrink = 1,
        overflow = "hidden",
        children = { lobbyPortraitPanel_ },
    }

    -- =========================================================================
    -- 左侧：角色头像列表
    -- =========================================================================
    lobbyAvatarPanels_ = {}
    for i, ch in ipairs(MenuData.CHARACTERS) do
        local avatar = UI.Panel {
            width = 48, height = 48, flexShrink = 0,
            backgroundImage = ch.avatar or "",
            backgroundFit = "cover",
            borderRadius = 4, borderWidth = 1,
            borderColor = { 60, 65, 80, 150 },
            cursor = "pointer",
            onTap = function()
                selectedCharIdx_ = i
                RefreshLobbyCharInfo()
            end,
        }
        lobbyAvatarPanels_[#lobbyAvatarPanels_ + 1] = avatar
    end

    -- 左侧面板（头像列表 + 角色详情）
    local leftPanel = UI.Panel {
        width = 220, flexShrink = 0,
        flexDirection = "row", gap = 8,
        overflow = "hidden",
        backgroundColor = C.panelBg,
        borderRadius = 4,
        padding = 8,
        children = {
            -- 左列：头像滚动列表
            UI.ScrollView {
                width = 56, flexShrink = 0,
                scrollX = false, scrollY = true,
                showScrollbar = false,
                children = {
                    UI.Panel {
                        width = "100%",
                        flexDirection = "column", gap = 4,
                        children = lobbyAvatarPanels_,
                    },
                },
            },
            -- 右列：选中角色详情
            UI.Panel {
                flexGrow = 1, flexShrink = 1,
                flexDirection = "column", gap = 4,
                children = {
                    UI.Panel {
                        flexDirection = "row", alignItems = "center", gap = 3,
                        flexShrink = 0,
                        children = {
                            UI.Panel { width = 3, height = 12, backgroundColor = C.accent, flexShrink = 0 },
                            lobbyCharTitleLabel_,
                        },
                    },
                    lobbyCharNameLabel_,
                    lobbyCharDescLabel_,
                    lobbyCharSkillLabel_,
                },
            },
        },
    }

    -- =========================================================================
    -- 右侧：仓库信息
    -- =========================================================================
    lobbyWarehouseNameLabel_ = UI.Label {
        text = "", fontSize = 14,
        fontColor = C.accent, fontWeight = "bold",
    }
    lobbyWarehouseDescLabel_ = UI.Label {
        text = "", fontSize = 10,
        fontColor = C.textSecondary, lineHeight = 1.3,
        whiteSpace = "normal", width = "100%", flexShrink = 1,
    }
    lobbyRoundsLabel_ = UI.Label { text = "5", fontSize = 10, fontColor = C.textPrimary }
    lobbyPlayersLabel_ = UI.Label { text = "4人", fontSize = 10, fontColor = C.textPrimary }

    -- =========================================================================
    -- 难度选择按钮（动态生成）
    -- =========================================================================
    local maxDiffCount = 0
    for _, r in ipairs(Config.REGIONS) do
        local n = r.difficulties and #r.difficulties or 0
        if n > maxDiffCount then maxDiffCount = n end
    end

    diffBtns_ = {}
    diffBtnLabels_ = {}
    lobbyEntryFeeLabel_ = UI.Label {
        text = "", fontSize = 11,
        fontColor = { 160, 220, 160, 255 },
    }
    lobbyExpectedLabel_ = UI.Label {
        text = "", fontSize = 11,
        fontColor = { 180, 180, 220, 255 },
    }

    local diffRow = {}
    for i = 1, maxDiffCount do
        local label = UI.Label { text = "", fontSize = 11, fontColor = C.textPrimary, textAlign = "center" }
        diffBtnLabels_[i] = label
        local idx = i
        local btn = UI.Panel {
            height = 28, flexGrow = 1,
            backgroundColor = { 35, 40, 60, 180 },
            borderRadius = 0, borderWidth = 1,
            borderColor = C.gridSlotBorder,
            justifyContent = "center", alignItems = "center",
            cursor = "pointer",
            onClick = function()
                AudioManager.PlayClick()
                selectedDiffIdx_ = idx
                RefreshDiffSelection()
            end,
            children = { label },
        }
        diffBtns_[i] = btn
        diffRow[#diffRow + 1] = btn
    end

    local rightContent = UI.Panel {
        width = "100%",
        flexDirection = "column", gap = 8,
        children = {
            -- 仓库信息卡
            UI.Panel {
                width = "100%",
                backgroundColor = C.cardBg,
                borderRadius = 0, borderWidth = 1,
                borderColor = C.gridSlotBorder,
                padding = 8, gap = 4,
                flexDirection = "column", flexShrink = 0,
                children = {
                    UI.Label { text = "仓库信息", fontSize = 10, fontColor = C.textMuted },
                    lobbyWarehouseNameLabel_,
                    lobbyWarehouseDescLabel_,
                    UI.Panel {
                        flexDirection = "row", justifyContent = "space-between",
                        children = {
                            UI.Label { text = "拍卖轮数", fontSize = 10, fontColor = C.textMuted },
                            lobbyRoundsLabel_,
                        },
                    },
                    UI.Panel {
                        flexDirection = "row", justifyContent = "space-between",
                        children = {
                            UI.Label { text = "竞拍人数", fontSize = 10, fontColor = C.textMuted },
                            lobbyPlayersLabel_,
                        },
                    },
                },
            },
            -- 选择场次卡
            UI.Panel {
                width = "100%",
                backgroundColor = C.cardBg,
                borderRadius = 0, borderWidth = 1,
                borderColor = C.gridSlotBorder,
                padding = 8, gap = 4,
                flexDirection = "column", flexShrink = 0,
                children = {
                    UI.Label { text = "选择场次", fontSize = 10, fontColor = C.textMuted },
                    UI.Panel {
                        flexDirection = "row", gap = 4,
                        children = diffRow,
                    },
                    lobbyEntryFeeLabel_,
                    lobbyExpectedLabel_,
                },
            },
        },
    }

    -- =========================================================================
    -- 顶栏
    -- =========================================================================
    lobbyTopTitle_ = UI.Label {
        text = "竞拍大厅", fontSize = 16,
        fontColor = C.accent, fontWeight = "bold",
    }
    lobbyTopSubtitle_ = UI.Label {
        text = "", fontSize = 12,
        fontColor = C.textSecondary,
    }

    -- =========================================================================
    -- 主布局
    -- =========================================================================
    lobbyBgPanel_ = UI.Panel {
        id = "regionLobby",
        width = "100%", height = "100%",
        position = "absolute",
        left = 0, top = 0,
        backgroundColor = C.bgDark,
        backgroundImage = "",
        backgroundFit = "cover",
        flexDirection = "column",
        visible = false,
        children = {
            -- 顶部栏（金币左侧，标题居中）
            UI.Panel {
                width = "100%", height = 44, flexShrink = 0,
                paddingHorizontal = 12,
                flexDirection = "row", alignItems = "center",
                backgroundColor = { 0, 0, 0, 180 },
                children = {
                    -- 左侧：金币 + 设置（复用 CommonUI）
                    CommonUI.CreateGoldPanel({
                        labelId = "lobbyBalanceLabel",
                        onSettings = function()
                            if ClientMenu.onOpenSettings then
                                ClientMenu.onOpenSettings()
                            end
                        end,
                    }),
                    -- 中间：标题（居中）
                    UI.Panel {
                        flexGrow = 1, flexShrink = 1,
                        justifyContent = "center", alignItems = "center",
                        flexDirection = "row", gap = 6,
                        children = {
                            lobbyTopTitle_,
                            lobbyTopSubtitle_,
                        },
                    },
                    -- 右侧占位（对称）
                    UI.Panel { width = 100 },
                },
            },

            -- 中间内容区（三列）
            UI.Panel {
                width = "100%", flexGrow = 1, flexShrink = 1,
                flexDirection = "row",
                padding = 10, gap = 10,
                overflow = "hidden",
                children = {
                    leftPanel,
                    centerPortraitPanel,
                    UI.ScrollView {
                        width = 220, flexShrink = 0,
                        scrollX = false, scrollY = true,
                        showScrollbar = false,
                        children = { rightContent },
                    },
                },
            },

            -- 底部栏
            UI.Panel {
                width = "100%", height = 56, flexShrink = 0,
                paddingHorizontal = 12,
                flexDirection = "row", alignItems = "center",
                backgroundColor = { 0, 0, 0, 180 },
                gap = 8,
                children = {
                    -- 返回按钮
                    UI.Button {
                        text = "返回", fontSize = 14,
                        width = 60, height = 40,
                        backgroundColor = { 30, 30, 30, 180 },
                        textColor = { 220, 220, 220, 255 },
                        borderRadius = 4,
                        onClick = function()
                            AudioManager.PlayClick()
                            SwitchMenuScreen("regionSelect")
                        end,
                    },
                    UI.Panel { flexGrow = 1 },
                    -- AI补位开关
                    UI.Panel {
                        id = "aiFillToggle",
                        flexDirection = "row", alignItems = "center", gap = 6,
                        paddingHorizontal = 10, height = 40,
                        backgroundColor = aiFillEnabled_ and { 40, 90, 60, 220 } or { 50, 50, 60, 200 },
                        borderRadius = 4,
                        borderWidth = 1,
                        borderColor = aiFillEnabled_ and { 80, 180, 100, 180 } or { 80, 80, 100, 120 },
                        cursor = "pointer",
                        onClick = function(self)
                            aiFillEnabled_ = not aiFillEnabled_
                            AudioManager.PlayClick()
                            local labelW = self:FindById("aiFillLabel")
                            if aiFillEnabled_ then
                                self:SetStyle({
                                    backgroundColor = { 40, 90, 60, 220 },
                                    borderColor = { 80, 180, 100, 180 },
                                })
                                if labelW then labelW:SetText("AI补位: 开") end
                            else
                                self:SetStyle({
                                    backgroundColor = { 50, 50, 60, 200 },
                                    borderColor = { 80, 80, 100, 120 },
                                })
                                if labelW then labelW:SetText("AI补位: 关") end
                            end
                        end,
                        children = {
                            UI.Label {
                                id = "aiFillLabel",
                                text = aiFillEnabled_ and "AI补位: 开" or "AI补位: 关",
                                fontSize = 13,
                                fontColor = { 220, 220, 230, 255 },
                            },
                        },
                    },
                    -- 开始行动按钮
                    UI.Button {
                        text = "开始行动",
                        variant = "primary",
                        width = 140, height = 44,
                        fontSize = 15,
                        onClick = function()
                            AudioManager.PlayClick()
                            if ClientMenu.onStartMatch then
                                ClientMenu.onStartMatch(ClientMenu.GetSelections())
                            end
                        end,
                    },
                },
            },
        },
    }

    -- 初始化
    selectedRegion_ = selectedRegion_ or MenuData.REGIONS[1]
    RefreshLobbyCharInfo()
    RefreshLobbyInfo()

    return lobbyBgPanel_
end

-- ============================================================================
-- 匹配等待弹窗（委托给 MatchDialogModule）
-- ============================================================================

function ClientMenu.ShowMatchDialog()
    MatchDialogModule.ShowMatchDialog()
end

function ClientMenu.HideMatchDialog()
    MatchDialogModule.HideMatchDialog()
end

function ClientMenu.UpdateMatchInfo()
    MatchDialogModule.UpdateMatchInfo()
end

function ClientMenu.UpdateMatchStatus(playerCount, maxPlayers, elapsed, timeout)
    MatchDialogModule.UpdateMatchStatus(playerCount, maxPlayers, elapsed, timeout)
end

function ClientMenu.OnMatchFound(humanCount, aiCount)
    MatchDialogModule.OnMatchFound(humanCount, aiCount)
end

-- ============================================================================
-- 在线人数更新
-- ============================================================================

function ClientMenu.UpdateOnlineCount(count)
    if not _G._uiRoot then return end
    local label = _G._uiRoot:FindById("onlineCountLabel")
    if label then
        label:SetText(tostring(count) .. " 人在线")
    end
end

-- ============================================================================
-- 金币余额更新
-- ============================================================================

function ClientMenu.UpdateBalance(balance)
    if not _G._uiRoot then return end
    local text = Shared.FormatMoney(balance)
    for _, id in ipairs({ "menuBalanceLabel", "regionBalanceLabel", "lobbyBalanceLabel" }) do
        local label = _G._uiRoot:FindById(id)
        if label then label:SetText(text) end
    end
end

-- ============================================================================
-- Toast 提示
-- ============================================================================

function ClientMenu.ShowToast(message)
    if UI and UI.Toast then
        UI.Toast.Show({ message = message, variant = "warning" })
    else
        print("[ClientMenu] Toast: " .. message)
    end
end

-- ============================================================================
-- 内部工具函数
-- ============================================================================

function SwitchMenuScreen(screenId)
    if _G._switchScreen then
        _G._switchScreen(screenId)
    end
end

-- ============================================================================
-- 兑换码弹窗
-- ============================================================================

local redeemDialog_ = nil
local redeemInput_ = nil

function ClientMenu.ShowRedeemDialog()
    if redeemDialog_ then
        redeemDialog_:SetVisible(true)
        return
    end

    redeemInput_ = UI.TextField {
        width = 240,
        height = 40,
        placeholder = "请输入兑换码",
        fontSize = 16,
        borderRadius = 6,
    }

    redeemDialog_ = UI.Panel {
        id = "redeemDialog",
        position = "absolute",
        left = 0, top = 0,
        width = "100%", height = "100%",
        justifyContent = "center", alignItems = "center",
        backgroundColor = { 0, 0, 0, 160 },
        children = {
            UI.Panel {
                width = 320,
                paddingHorizontal = 24, paddingVertical = 20,
                backgroundColor = { 35, 35, 45, 240 },
                borderRadius = 12,
                borderWidth = 1,
                borderColor = { 100, 100, 130, 150 },
                alignItems = "center",
                gap = 16,
                children = {
                    UI.Label { text = "输入兑换码", fontSize = 18, fontColor = { 230, 230, 230 } },
                    redeemInput_,
                    UI.Panel {
                        flexDirection = "row",
                        gap = 12,
                        children = {
                            UI.Button {
                                text = "取消",
                                width = 100, height = 38,
                                fontSize = 15,
                                backgroundColor = { 60, 60, 60, 200 },
                                textColor = { 200, 200, 200 },
                                borderRadius = 6,
                                onClick = function()
                                    AudioManager.PlayClick()
                                    redeemDialog_:SetVisible(false)
                                end,
                            },
                            UI.Button {
                                text = "兑换",
                                width = 100, height = 38,
                                fontSize = 15,
                                backgroundColor = { 180, 200, 40, 230 },
                                textColor = { 30, 30, 30 },
                                borderRadius = 6,
                                onClick = function()
                                    AudioManager.PlayClick()
                                    local code = redeemInput_:GetValue()
                                    if code == "" then return end
                                    ClientMenu.SendRedeemCode(code)
                                    redeemDialog_:SetVisible(false)
                                    redeemInput_:Clear()
                                end,
                            },
                        },
                    },
                },
            },
        },
    }

    if _G._uiRoot then
        _G._uiRoot:AddChild(redeemDialog_)
    end
end

function ClientMenu.SendRedeemCode(code)
    local conn = network:GetServerConnection()
    if conn then
        local data = VariantMap()
        data["Code"] = Variant(code)
        conn:SendRemoteEvent(Config.EVENTS.REDEEM_CODE, true, data)
        print("[ClientMenu] Sent redeem code: " .. code)
    end
end

function ClientMenu.HandleRedeemResult(success, message)
    local FloatingText = _G._floatingText
    if FloatingText then
        if success then
            FloatingText.Show(message, { 100, 255, 100 })
        else
            FloatingText.Show(message, { 255, 80, 80 })
        end
    end
end

-- ============================================================================
-- 存钱罐（委托给 PiggyBankModule）
-- ============================================================================

function ClientMenu.ShowPiggyBankDialog()
    PiggyBankModule.ShowPiggyBankDialog()
end

function ClientMenu.InitPiggyBank(baseTime)
    PiggyBankModule.InitPiggyBank(baseTime)
end

function ClientMenu.OnPiggyBankResult(success, newBaseTime, collected)
    PiggyBankModule.OnPiggyBankResult(success, newBaseTime, collected)
end

function ClientMenu.Update(dt)
    PiggyBankModule.Update(dt)
end

return ClientMenu
