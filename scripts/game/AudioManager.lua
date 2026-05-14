-- ============================================================================
-- game/AudioManager.lua - 音效管理模块
-- BGM 切换（淡入淡出）、SFX 播放（预加载+自动回收）、语音播放（单通道）
-- ============================================================================

local AudioManager = {}

-- ============================================================================
-- 内部状态
-- ============================================================================

---@type Scene
local scene_ = nil

-- SFX 预加载缓存 { [name] = Sound }
local sfxCache_ = {}

-- BGM 状态
local bgmNode_ = nil         -- 当前 BGM 节点
local bgmSource_ = nil       -- 当前 BGM 音源
local currentBgmPath_ = nil  -- 当前播放的 BGM 路径（去重用）
local bgmTargetGain_ = 0.3   -- BGM 目标音量

-- 淡入淡出
local fadeState_ = "none"    -- "none" | "fade_out" | "fade_in"
local fadeTimer_ = 0
local fadeDuration_ = 0.5    -- 淡入淡出时长（秒）
local pendingBgmPath_ = nil  -- 淡出完成后要播放的新 BGM
local retryBgmPath_ = nil    -- 资源加载失败时待重试的 BGM 路径
local retryTimer_ = 0        -- 重试计时器

-- 语音状态（单通道）
local voiceNode_ = nil
local voiceSource_ = nil

-- 区域 → BGM 文件映射
local REGION_BGM = {
    oldtown    = "audio/bgm_oldtown.ogg",
    techpark   = "audio/bgm_techpark.ogg",
    bondedport = "audio/bgm_bondedport.ogg",
}
local DEFAULT_BGM = "audio/bgm_grocery.ogg"
local MENU_BGM = "audio/music_1774276389099.ogg"

-- 角色 id → 语音文件前缀映射
local CHAR_VOICE_PREFIX = {
    fang_yichen    = "fyc",
    gu_qingyun     = "gqy",
    han_moli       = "hml",
    he_qiming      = "hqm",
    lin_yuanzhou   = "lyz",
    qian_siyuan    = "qsy",
    sun_yichen     = "syc",
    shen_yuke      = "syk",
    wu_jianzhi     = "wjz",
    zhao_muyao     = "zmy",
    zhou_zhengting = "zzt",
}

-- SFX 默认音量
local SFX_GAIN = 0.6
local VOICE_GAIN = 0.8

-- ============================================================================
-- 内部：启动新 BGM（前置声明）
-- ============================================================================

local function StartBGM(bgmPath, fadeIn)
    -- 移除旧节点
    if bgmNode_ then
        if bgmSource_ then bgmSource_:Stop() end
        bgmNode_:Remove()
        bgmNode_ = nil
        bgmSource_ = nil
    end

    local bgmSound = cache:GetResource("Sound", bgmPath)
    if not bgmSound or not scene_ then
        print("[AudioManager] BGM not found (will retry): " .. tostring(bgmPath))
        retryBgmPath_ = bgmPath
        retryTimer_ = 0
        return
    end
    retryBgmPath_ = nil

    bgmSound.looped = true
    bgmNode_ = scene_:CreateChild("BGM")
    bgmSource_ = bgmNode_:CreateComponent("SoundSource")
    bgmSource_.soundType = SOUND_MUSIC
    bgmSource_:SetGain(fadeIn and 0 or bgmTargetGain_)
    bgmSource_:Play(bgmSound)

    currentBgmPath_ = bgmPath

    if fadeIn then
        fadeState_ = "fade_in"
        fadeTimer_ = 0
    else
        fadeState_ = "none"
    end
end

-- ============================================================================
-- 初始化
-- ============================================================================

--- 初始化音频系统，预加载音效资源
function AudioManager.Init()
    -- 清理旧状态（热重载安全）
    if bgmNode_ then
        bgmNode_:Remove()
        bgmNode_ = nil
        bgmSource_ = nil
    end
    currentBgmPath_ = nil
    fadeState_ = "none"

    if voiceNode_ then
        voiceNode_:Remove()
        voiceNode_ = nil
        voiceSource_ = nil
    end

    -- 创建音频专用 Scene（独立于游戏场景，不受场景切换影响）
    scene_ = Scene()

    -- 预加载所有 SFX
    local sfxNames = {
        "bid_place", "bid_success",
        "round_start", "timer_tick", "ui_click",
        "reveal_normal", "reveal_rare",
    }
    for _, name in ipairs(sfxNames) do
        local sound = cache:GetResource("Sound", "audio/sfx/" .. name .. ".ogg")
        if sound then
            sfxCache_[name] = sound
        else
            print("[AudioManager] Warning: SFX not found: " .. name)
        end
    end

    -- 创建语音专用节点（复用，新语音自动打断旧语音）
    voiceNode_ = scene_:CreateChild("Voice")
    voiceSource_ = voiceNode_:CreateComponent("SoundSource")
    voiceSource_.soundType = SOUND_VOICE
    voiceSource_:SetGain(VOICE_GAIN)

    -- 注意：不再独立订阅 Update 事件！
    -- 由 Client.lua 的 HandleUpdate 统一调用 AudioManager.Update(dt)
    -- 避免覆盖全局 Update 处理函数

    print("[AudioManager] Initialized, " .. #sfxNames .. " SFX loaded")
end

-- ============================================================================
-- BGM 播放（支持淡入淡出）
-- ============================================================================

--- 根据区域 ID 播放对应 BGM，自动淡入淡出
---@param regionId string|nil nil 表示默认大厅 BGM
function AudioManager.PlayBGM(regionId)
    local bgmPath = (regionId and REGION_BGM[regionId]) or DEFAULT_BGM
    AudioManager.PlayBGMByPath(bgmPath)
end

--- 播放菜单主题 BGM
function AudioManager.PlayMenuBGM()
    AudioManager.PlayBGMByPath(MENU_BGM)
end

--- 按路径播放 BGM（内部方法，支持去重和淡入淡出）
---@param bgmPath string
function AudioManager.PlayBGMByPath(bgmPath)
    -- 去重：已经在播放同一首
    if currentBgmPath_ == bgmPath then return end

    -- 如果当前有 BGM 在播放，先淡出再切换
    if bgmSource_ and bgmSource_:IsPlaying() then
        pendingBgmPath_ = bgmPath
        fadeState_ = "fade_out"
        fadeTimer_ = 0
        return
    end

    -- 无旧 BGM，直接播放新的（从 0 淡入）
    StartBGM(bgmPath, true)
end

--- 停止 BGM（淡出）
---@param fadeOut number|nil 淡出时长，默认 0.5s
function AudioManager.StopBGM(fadeOut)
    if not bgmSource_ or not bgmSource_:IsPlaying() then return end
    fadeDuration_ = fadeOut or 0.5
    pendingBgmPath_ = nil
    fadeState_ = "fade_out"
    fadeTimer_ = 0
end

-- ============================================================================
-- SFX 播放（预加载 + 自动回收）
-- ============================================================================

--- 播放音效
---@param name string 音效名（不含路径和后缀）
---@param gain number|nil 音量覆盖，默认 0.6
function AudioManager.PlaySFX(name, gain)
    local sound = sfxCache_[name]
    if not sound or not scene_ then return end

    local node = scene_:CreateChild("SFX")
    local source = node:CreateComponent("SoundSource")
    source.soundType = SOUND_EFFECT
    source:SetGain(gain or SFX_GAIN)
    source.autoRemoveMode = REMOVE_NODE  -- 播完自动销毁节点
    source:Play(sound)
end

--- 播放 UI 点击音效（快捷方法）
function AudioManager.PlayClick()
    AudioManager.PlaySFX("ui_click", 0.4)
end

-- ============================================================================
-- 语音播放（单通道，新语音自动打断旧语音）
-- ============================================================================

--- 播放角色语音
---@param charId string 角色 ID（如 "fang_yichen"）
---@param action string 动作类型（"bid" / "bluff" / "forfeit" / "win"）
function AudioManager.PlayVoice(charId, action)
    if not voiceSource_ then return end

    local prefix = CHAR_VOICE_PREFIX[charId]
    if not prefix then return end

    local charNames = {
        fyc = "方逸尘", gqy = "顾清韵", hml = "韩墨璃", hqm = "何启明",
        lyz = "林远舟", qsy = "钱思远", syc = "孙弈辰", syk = "沈玉珂",
        wjz = "吴鉴之", zmy = "赵沐瑶", zzt = "周正霆",
    }
    local charName = charNames[prefix]
    if not charName then return end

    local fullPath = "audio/voice/char_" .. prefix .. "_" .. action .. "_1_" .. charName .. ".ogg"
    local sound = cache:GetResource("Sound", fullPath)
    if not sound then return end

    -- 单通道：自动打断旧语音
    voiceSource_:Stop()
    voiceSource_:Play(sound)
end

--- 播放庆祝语音（按角色编号）
---@param charIndex number 角色编号 1~11
function AudioManager.PlayCelebrate(charIndex)
    if not voiceSource_ then return end

    local charNames = {
        "林远舟", "赵沐瑶", "钱思远", "顾清韵", "沈玉珂",
        "周正霆", "方逸尘", "韩墨璃", "孙弈辰", "吴鉴之", "何启明",
    }
    local name = charNames[charIndex]
    if not name then return end

    local fullPath = "audio/voice/celebrate_" .. charIndex .. "_" .. name .. ".ogg"
    local sound = cache:GetResource("Sound", fullPath)
    if not sound then return end

    voiceSource_:Stop()
    voiceSource_:Play(sound)
end

-- ============================================================================
-- 音量控制
-- ============================================================================

--- 设置音乐音量（0~100）
function AudioManager.SetMusicVolume(percent)
    local gain = math.max(0, math.min(100, percent)) / 100
    audio:SetMasterGain(SOUND_MUSIC, gain)
end

--- 设置音效音量（0~100），同时影响语音
function AudioManager.SetSFXVolume(percent)
    local gain = math.max(0, math.min(100, percent)) / 100
    audio:SetMasterGain(SOUND_EFFECT, gain)
    audio:SetMasterGain(SOUND_VOICE, gain)
end

--- 获取音乐音量（0~100）
function AudioManager.GetMusicVolume()
    return math.floor(audio:GetMasterGain(SOUND_MUSIC) * 100 + 0.5)
end

--- 获取音效音量（0~100）
function AudioManager.GetSFXVolume()
    return math.floor(audio:GetMasterGain(SOUND_EFFECT) * 100 + 0.5)
end

-- ============================================================================
-- Update 驱动淡入淡出（由外部 HandleUpdate 调用）
-- ============================================================================

--- 每帧更新，驱动 BGM 淡入淡出
---@param dt number 帧间隔时间
function AudioManager.Update(dt)
    -- BGM 资源加载失败重试（每 0.5 秒尝试一次）
    if retryBgmPath_ then
        retryTimer_ = retryTimer_ + dt
        if retryTimer_ >= 0.5 then
            retryTimer_ = 0
            StartBGM(retryBgmPath_, true)
        end
    end

    if fadeState_ == "none" then return end

    fadeTimer_ = fadeTimer_ + dt
    local t = math.min(fadeTimer_ / fadeDuration_, 1.0)

    if fadeState_ == "fade_out" then
        -- 淡出旧 BGM
        if bgmSource_ then
            bgmSource_:SetGain(bgmTargetGain_ * (1.0 - t))
        end
        if t >= 1.0 then
            -- 淡出完成
            if pendingBgmPath_ then
                local path = pendingBgmPath_
                pendingBgmPath_ = nil
                StartBGM(path, true)
                -- StartBGM 已设置 fadeState_ = "fade_in"，下一帧开始淡入
            else
                -- 纯停止
                if bgmSource_ then bgmSource_:Stop() end
                if bgmNode_ then bgmNode_:Remove() end
                bgmNode_ = nil
                bgmSource_ = nil
                currentBgmPath_ = nil
                fadeState_ = "none"
            end
        end

    elseif fadeState_ == "fade_in" then
        -- 淡入新 BGM
        if bgmSource_ then
            bgmSource_:SetGain(bgmTargetGain_ * t)
        end
        if t >= 1.0 then
            fadeState_ = "none"
        end
    end
end

return AudioManager
