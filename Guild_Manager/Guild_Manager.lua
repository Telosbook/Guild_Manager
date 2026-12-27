-- Создаем базу данных для сохранения дат вступления, рас, имен и баланса с гильдбанком[cite: 1]

-- ==========================================
-- КОДИРОВАНИЕ ЛОКАЛЬНОЙ БАЗЫ GUILDMANAGER
-- ==========================================

-- Преобразование таблицы в текст Lua
local function GM_SerializeValue(value)
    local valueType = type(value)

    if valueType == "table" then
        local parts = {"{"}

        for k, v in pairs(value) do
            local keyType = type(k)

            if keyType == "string" or keyType == "number" then
                parts[#parts + 1] =
                    "[" .. GM_SerializeValue(k) .. "]=" ..
                    GM_SerializeValue(v) .. ","
            end
        end

        parts[#parts + 1] = "}"
        return table.concat(parts)

    elseif valueType == "string" then
        return string.format("%q", value)

    elseif valueType == "number" or valueType == "boolean" then
        return tostring(value)
    end

    return "nil"
end

-- Кодирование таблицы в нечитаемую строку
local function GM_EncodeDatabase(database)
    local raw = GM_SerializeValue(database)
    local result = {"GMX1"}

    for i = 1, #raw do
        local byte = string.byte(raw, i)
        local encoded = (byte + i * 17 + 73) % 256
        result[#result + 1] = string.format("%02X", encoded)
    end

    return table.concat(result)
end

-- Обратное преобразование строки в таблицу
local function GM_DecodeDatabase(encoded)
    if type(encoded) ~= "string" or
       string.sub(encoded, 1, 4) ~= "GMX1" then
        return encoded
    end

    local hex = string.sub(encoded, 5)

    if #hex % 2 ~= 0 then
        return {}
    end

    local result = {}

    for i = 1, #hex, 2 do
        local byte = tonumber(string.sub(hex, i, i + 1), 16)

        if not byte then
            return {}
        end

        local position = (i + 1) / 2
        local decoded = (byte - position * 17 - 73) % 256

        result[#result + 1] = string.char(decoded)
    end

    local raw = table.concat(result)
    local loader = loadstring("return " .. raw)

    if not loader then
        return {}
    end

    local success, database = pcall(loader)

    if success and type(database) == "table" then
        return database
    end

    return {}
end

-- При запуске автоматически расшифровываем базу
if type(GuildManagerDB) == "string" then
    GuildManagerDB = GM_DecodeDatabase(GuildManagerDB)
end

GuildManagerDB = GuildManagerDB or {}

-- ==========================================
-- РАСЧЁТ УРОВНЯ В ГИЛЬДИИ (GuildLVL)
-- ==========================================

-- Настройки этапов 1..80
local WEIGHT_DUNGEON_80 = 1000
local WEIGHT_GOLD_80    = 1
local WEIGHT_TIME_80    = 40
local LEVEL_FACTOR_80   = 0.20398
local ACHIEV_BASE_80    = 6.7
local ACHIEV_EXP_80     = 1.25

local CAP_LEVEL         = 80
local CAP_XP            = 150000

-- Линейные веса для роста после 80 уровня (1 уровень = 1000 XP)
local POST80_XP_PER_LEVEL = 1000
local POST80_XP_DUNGEON   = POST80_XP_PER_LEVEL / 5        -- 200 XP за 1 ПП (5 ПП = 1 ур.)
local POST80_XP_GOLD      = POST80_XP_PER_LEVEL / 1000     -- 1 XP за 1 голд (1000 голд = 1 ур.)
local POST80_XP_ACHIEV    = POST80_XP_PER_LEVEL / 10       -- 100 XP за 1 очко ачивок (10 очков = 1 ур.)
local POST80_XP_TIME_MIN  = POST80_XP_PER_LEVEL / (120 * 60) -- ~0.6944 XP за 1 мин (24ч = 1 ур.)

-- Расчёт уровня при общих показателях игрока (dungeons, totalAchievPoints, gold, onlineMinutes)
function CalculateGuildMemberLevel(dungeons, totalAchievPoints, gold, onlineMinutes)
    dungeons          = math.max(0, dungeons or 0)
    totalAchievPoints = math.max(0, totalAchievPoints or 0)
    gold              = math.max(0, gold or 0)
    onlineMinutes     = math.max(0, onlineMinutes or 0)

    local xpDungeons = dungeons * WEIGHT_DUNGEON_80
    local xpGold     = gold * WEIGHT_GOLD_80
    local xpAchiev   = ACHIEV_BASE_80 * math.pow(totalAchievPoints, ACHIEV_EXP_80)
    local xpTime     = math.sqrt(onlineMinutes) * WEIGHT_TIME_80

    local totalXP = xpDungeons + xpGold + xpAchiev + xpTime

    -- До 80 уровня включительно
    if totalXP < CAP_XP then
        local currentLevel = math.floor(LEVEL_FACTOR_80 * math.sqrt(totalXP)) + 1
        currentLevel = math.min(CAP_LEVEL - 1, currentLevel)

        local currentLevelXP = math.pow((currentLevel - 1) / LEVEL_FACTOR_80, 2)
        local nextLevelXP    = math.pow(currentLevel / LEVEL_FACTOR_80, 2)

        local progressPercent = 0
        if nextLevelXP > currentLevelXP then
            progressPercent = ((totalXP - currentLevelXP) / (nextLevelXP - currentLevelXP)) * 100
        end

        return currentLevel, math.floor(totalXP), math.floor(progressPercent)
    end

    -- После 80 уровня: ровный линейный шаг 1000 XP за уровень (81, 82, 83...)
    local extraXP      = totalXP - CAP_XP
    local extraLevels  = math.floor(extraXP / POST80_XP_PER_LEVEL)
    local currentLevel = CAP_LEVEL + extraLevels

    local remainderXP     = extraXP - (extraLevels * POST80_XP_PER_LEVEL)
    local progressPercent = (remainderXP / POST80_XP_PER_LEVEL) * 100

    return currentLevel, math.floor(totalXP), math.floor(progressPercent)
end

-- Вспомогательная функция: сколько уровней сверх 80-го даёт прирост активностей ПОСЛЕ достижения 80 ур.
function CalculatePost80LevelsFromDelta(deltaDungeons, deltaGold, deltaAchievPoints, deltaMinutes)
    deltaDungeons     = math.max(0, deltaDungeons or 0)
    deltaGold         = math.max(0, deltaGold or 0)
    deltaAchievPoints = math.max(0, deltaAchievPoints or 0)
    deltaMinutes      = math.max(0, deltaMinutes or 0)

    local gainedXP = (deltaDungeons * POST80_XP_DUNGEON)
                   + (deltaGold * POST80_XP_GOLD)
                   + (deltaAchievPoints * POST80_XP_ACHIEV)
                   + (deltaMinutes * POST80_XP_TIME_MIN)

    local gainedLevels    = math.floor(gainedXP / POST80_XP_PER_LEVEL)
    local progressPercent = ((gainedXP % POST80_XP_PER_LEVEL) / POST80_XP_PER_LEVEL) * 100

    return gainedLevels, math.floor(gainedXP), math.floor(progressPercent)
end

-- Переменные состояния сортировки и отслеживания запроса
local currentSortColumn = 1
local sortAscending = true
local lastRequestedName = nil -- Имя игрока, по которому был отправлен последний запрос
local GM_OpenNameInputWindow
local GuildManager_EnsurePlayerData
local GM_RecalculatePlayerGuildLVL
local gmLevelTrackingReady = false
local gmLastAnnouncedSelfLVL = nil

-- Переменные отслеживания операций с деньгами гильдбанка
local gmPlayerMoneyBefore = nil
local gmBankMoneyBefore = nil
local gmPendingPlayerMoneyDelta = 0
local gmPendingBankMoneyDelta = 0
local gmPendingMoneyChangeAt = nil
local GM_BANK_ACTION_CONFIRM_TIMEOUT = 3

-- Префикс и функции синхронизации очков достижений через канал гильдии
local GM_POINTS_PREFIX = "GM_POINTS"
local GM_POINTS_REQUEST_DELAY = 2.0
local gmPointsRequestQueue = {}
local gmPointsRequestElapsed = 0
-- Задержка отправки ответов
local GM_POINTS_ANSWER_DELAY = 1.0
local gmPointsAnswerQueue = {}
local gmPointsAnswerElapsed = 0

local function GM_RegisterPointsPrefix()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        C_ChatInfo.RegisterAddonMessagePrefix(GM_POINTS_PREFIX)
    elseif RegisterAddonMessagePrefix then
        RegisterAddonMessagePrefix(GM_POINTS_PREFIX)
    end
end

local function GM_SendGuildAddonMessage(payload)
    if not IsInGuild() or not payload or payload == "" then return end
    GM_RegisterPointsPrefix()
    if C_ChatInfo and C_ChatInfo.SendAddonMessage then
        C_ChatInfo.SendAddonMessage(GM_POINTS_PREFIX, payload, "GUILD")
    elseif SendAddonMessage then
        SendAddonMessage(GM_POINTS_PREFIX, payload, "GUILD")
    end
end

local function GM_SendMyPointsToGuild()
    if not IsInGuild() then return end
    local playerName = UnitName("player")
    if not playerName then return end

    local data = GuildManager_EnsurePlayerData(playerName)
    local points = tonumber(data.myPoints) or 0
    GM_SendGuildAddonMessage(tostring(points))
end
local GM_Log
local function GM_SendSinglePointsRequest(targetName)
    if not IsInGuild() or not targetName or targetName == "" then return end
    local shortTarget = string.match(targetName, "^([^%-]+)") or targetName
    GM_SendGuildAddonMessage("REQ:" .. shortTarget)
--GM_Log("Отправлен запрос очков: " .. targetName)
end

local function GM_SendPointsAnswer(targetName)
    if not IsInGuild() or not targetName or targetName == "" then return end
    local shortTarget = string.match(targetName, "^([^%-]+)") or targetName
    local data = GuildManager_EnsurePlayerData(shortTarget)
    local points = tonumber(data.myPoints) or 0
    GM_SendGuildAddonMessage("ANS:" .. shortTarget .. ":" .. tostring(points))
end

local function GM_QueueOnlinePointsRequests()
    wipe(gmPointsRequestQueue)
    gmPointsRequestElapsed = GM_POINTS_REQUEST_DELAY

    if not IsInGuild() then return end

    local currentPlayer = UnitName("player")
    local shortSelf = currentPlayer and (string.match(currentPlayer, "^([^%-]+)") or currentPlayer) or ""
    local seen = {}
    local numMembers = GetNumGuildMembers()

    for i = 1, numMembers do
        local name, _, _, _, _, _, _, _, isOnline = GetGuildRosterInfo(i)
        if name then
            local shortName = string.match(name, "^([^%-]+)") or name
            local onlineStatus = (isOnline == true or isOnline == 1)
            if onlineStatus and shortName ~= "" and shortName ~= shortSelf and not seen[shortName] then
                seen[shortName] = true
                table.insert(gmPointsRequestQueue, shortName)
            end
        end
    end
end

-- Создаем главное окно аддона (ширина увеличена на 80px: было 1140, стало 1220)[cite: 1]
local f = CreateFrame("Frame", "GuildManagerFrame", UIParent)
f:SetSize(1220, 550)
f:SetPoint("CENTER")
f:SetMovable(true)
f:EnableMouse(true)
f:RegisterForDrag("LeftButton")
f:SetScript("OnDragStart", f.StartMoving)
f:SetScript("OnDragStop", f.StopMovingOrSizing)
f:SetFrameStrata("HIGH")
f:SetToplevel(true)
f:Hide()

-- Оформление главного окна
f:SetBackdrop({
    bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 8, right = 8, top = 8, bottom = 8 }
})
f:SetBackdropColor(0.08, 0.08, 0.12, 0.8)
f:SetBackdropBorderColor(0.4, 0.4, 0.4, 0.8)

-- СОЗДАЕМ ОКНО ДЛЯ ОТЛАДОЧНОГО ЛОГА С ВЫДЕЛЯЕМЫМ ТЕКСТОМ (EditBox)[cite: 1]
local logFrame = CreateFrame("Frame", "GuildManagerLogFrame", UIParent)
logFrame:SetSize(480, 300)
logFrame:SetPoint("TOPLEFT", f, "TOPRIGHT", 5, 0)
logFrame:SetMovable(true)
logFrame:EnableMouse(true)
logFrame:RegisterForDrag("LeftButton")
logFrame:SetScript("OnDragStart", logFrame.StartMoving)
logFrame:SetScript("OnDragStop", logFrame.StopMovingOrSizing)
logFrame:SetFrameStrata("DIALOG")
logFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 }
})
logFrame:Hide()

-- ==========================================
-- УВЕДОМЛЕНИЕ О НОВОМ УРОВНЕ В ГИЛЬДИИ
-- ==========================================
local guildBanner = CreateFrame("Frame", "GuildManagerLevelUpBanner", UIParent)
guildBanner:SetSize(420, 90)
guildBanner:SetPoint("CENTER", UIParent, "CENTER", 0, -150)
guildBanner:SetFrameStrata("DIALOG")
guildBanner:SetFrameLevel(10)
guildBanner:EnableMouse(false)
guildBanner:Hide()

local guildBannerBackFX = CreateFrame("Frame", nil, guildBanner)
guildBannerBackFX:SetSize(440, 820)
guildBannerBackFX:SetPoint("CENTER", guildBanner, "CENTER", 0, 0)
guildBannerBackFX:SetFrameStrata("DIALOG")
guildBannerBackFX:SetFrameLevel(8)
guildBannerBackFX:EnableMouse(false)

local gmGlowTex = guildBannerBackFX:CreateTexture(nil, "BACKGROUND")
gmGlowTex:SetSize(400, 400)
gmGlowTex:SetPoint("CENTER", guildBannerBackFX, "CENTER", 0, 0)
gmGlowTex:SetTexture("Interface\\Cooldown\\star4")
--gmGlowTex:SetTexture("Interface\\Glues\\Models\\UI_MainMenu\\sword_glow")

gmGlowTex:SetBlendMode("ADD")
--gmGlowTex:SetVertexColor(1.0, 0.82, 0.2, 0.65)

--gmGlowTex:SetVertexColor(0.15, 1.0, 0.35, 1.0) -- насыщенный изумрудно-зелёный
gmGlowTex:SetVertexColor(0.02, 0.72, 0.12, 1.0) -- глубокий сочный зелёный
local gmGlowAnimGroup = gmGlowTex:CreateAnimationGroup()
local gmGlowRotate = gmGlowAnimGroup:CreateAnimation("Rotation")
gmGlowRotate:SetDegrees(360)
gmGlowRotate:SetDuration(12)
gmGlowAnimGroup:SetLooping("REPEAT")

local gmGlowTex2 = guildBannerBackFX:CreateTexture(nil, "BACKGROUND")
gmGlowTex2:SetSize(280, 280)
gmGlowTex2:SetPoint("CENTER", guildBannerBackFX, "CENTER", 0, 0)
gmGlowTex2:SetTexture("Interface\\Cooldown\\star4")
--gmGlowTex:SetTexture("Interface\\Glues\\Models\\UI_MainMenu\\sword_glow")

gmGlowTex2:SetBlendMode("ADD")
--gmGlowTex2:SetVertexColor(0.55, 1.0, 0.65, 1.0) -- более светлый салатово-зелёный центр
gmGlowTex2:SetVertexColor(0.05, 0.88, 0.20, 1.0) -- яркий насыщенный зелёный акцент
--gmGlowTex2:SetVertexColor(1.0, 0.95, 0.55, 0.45)

local gmGlowAnimGroup2 = gmGlowTex2:CreateAnimationGroup()
local gmGlowRotate2 = gmGlowAnimGroup2:CreateAnimation("Rotation")
gmGlowRotate2:SetDegrees(-360)
gmGlowRotate2:SetDuration(8)
gmGlowAnimGroup2:SetLooping("REPEAT")

local GM_SPARK_COUNT = 60
local gmSparks = {}

for i = 1, GM_SPARK_COUNT do
    local s = guildBannerBackFX:CreateTexture(nil, "ARTWORK")
    s:SetTexture("Interface\\Cooldown\\star4")
    s:SetBlendMode("ADD")
    s:Hide()
    gmSparks[i] = {
        tex = s,
        x = 0,
        y = 0,
        vx = 0,
        vy = 0,
        age = 0,
        life = 1,
        size = 16,
    }
end

local guildBannerTitle = guildBanner:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
guildBannerTitle:SetPoint("CENTER", 0, 400)
guildBannerTitle:SetFont("Fonts\\FRIZQT__.TTF", 28, "OUTLINE") -- поменяй 28 на нужный размер шрифта
--guildBannerTitle:SetTextColor(1.0, 0.84, 0.0)
-- Насыщенный изумрудно-зелёный (хорошо читается и гармонирует с искрами)
--guildBannerTitle:SetTextColor(0.20, 1.0, 0.35, 1.0)
-- Глубокий тёмно-изумрудный (плотный, сочный зелёный)
guildBannerTitle:SetTextColor(0.10, 0.82, 0.22, 1.0)
guildBannerTitle:SetShadowOffset(2, -2)
guildBannerTitle:SetShadowColor(0, 0, 0, 0.95)
guildBannerTitle:SetText("НОВЫЙ УРОВЕНЬ В ГИЛЬДИИ!")

local guildBannerSub = guildBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
guildBannerSub:SetPoint("TOP", guildBannerTitle, "BOTTOM", 0, -6)
guildBannerSub:SetShadowOffset(1.5, -1.5)
guildBannerSub:SetShadowColor(0, 0, 0, 0.9)
--guildBannerSub:SetText("Ваш уровень в гильдии повышен!")

local gmCelebrationFrame = CreateFrame("Frame")
local gmCelebTime = 0
local GM_CELEB_DURATION = 8.0

local function GM_ResetSpark(spark, initialBurst)
    spark.angle = math.rad(math.random(0, 360))
    spark.radius = initialBurst and math.random(25, 70) or math.random(20, 55)
    spark.y = initialBurst and math.random(-65, -20) or math.random(-70, -35)
    spark.vy = initialBurst and math.random(65, 115) or math.random(55, 95)
    spark.angularSpeed = 5.5 -- отрицательное значение крутит в обратную сторону (против часовой)
--    spark.angularSpeed = math.random(4, 7) * (math.random(0, 1) == 0 and -1 or 1)
    spark.spiralExpand = math.random(8, 22)
    spark.age = 0
    spark.life = math.random(16, 30) / 10
    spark.size = math.random(12, 22)

    local startX = math.cos(spark.angle) * spark.radius
    local startY = spark.y + math.sin(spark.angle) * 10

    spark.tex:SetSize(spark.size, spark.size)
    if math.random(0, 1) == 0 then
    --    spark.tex:SetVertexColor(1.0, 0.85, 0.25, 1.0)
        --  spark.tex:SetVertexColor(0.20, 1.0, 0.35, 1.0)
spark.tex:SetVertexColor(0.05, 0.85, 0.18, 1.0) -- глубокий сочный зелёный
    else
spark.tex:SetVertexColor(0.18, 1.0, 0.35, 1.0)  -- яркий изумрудный акцент
--spark.tex:SetVertexColor(0.65, 1.0, 0.70, 1.0)       
-- spark.tex:SetVertexColor(1.0, 0.96, 0.70, 1.0)
    end
    spark.tex:ClearAllPoints()
    spark.tex:SetPoint("CENTER", guildBannerBackFX, "CENTER", startX, startY)
    spark.tex:Show()
end

local function TriggerGuildLevelUpCelebration(level)
    guildBannerTitle:SetText(string.format("УРОВЕНЬ В ГИЛЬДИИ %d", level))
    --guildBannerSub:SetText("Ваш уровень в гильдии повышен!")

    gmCelebTime = 0
    guildBanner:SetAlpha(0)
    guildBanner:Show()

    gmGlowAnimGroup:Play()
    gmGlowAnimGroup2:Play()

    for i = 1, GM_SPARK_COUNT do
        GM_ResetSpark(gmSparks[i], true)
        -- Равномерно распределяем стартовый возраст по всему циклу жизни
        local sp = gmSparks[i]
        sp.age = (i / GM_SPARK_COUNT) * sp.life
        -- Сдвигаем начальную позицию так, чтобы искры уже были распределены по высоте столба
        sp.y = sp.y + sp.vy * sp.age
        sp.angle = sp.angle + sp.angularSpeed * sp.age
        sp.radius = math.max(8, sp.radius + sp.spiralExpand * sp.age)
    end

    if PlaySound then
        pcall(PlaySound, "LevelUp")
    end

   gmCelebrationFrame:SetScript("OnUpdate", function(self, elapsed)
        gmCelebTime = gmCelebTime + elapsed

        local bannerAlpha = 1
        if gmCelebTime <= 0.4 then
            bannerAlpha = gmCelebTime / 0.4
            guildBanner:SetAlpha(bannerAlpha)
        elseif gmCelebTime <= 3.8 then
            bannerAlpha = 1
            guildBanner:SetAlpha(1)
        elseif gmCelebTime <= GM_CELEB_DURATION then
            bannerAlpha = math.max(0, 1 - ((gmCelebTime - 3.8) / (GM_CELEB_DURATION - 3.8)))
            guildBanner:SetAlpha(bannerAlpha)
        else
            bannerAlpha = 0
            guildBanner:Hide()
        end

        -- Ровное свечение без мерцания с плавным движением вверх
        local initBoost = math.max(0, 1 - (gmCelebTime / 1.1))
        local glowBoost = initBoost * initBoost * 0.9
        --local glowDriftY = gmCelebTime * 50
        local glowDriftY = -20 + gmCelebTime * 50
        gmGlowTex:SetAlpha(math.min(1, (0.55 + glowBoost) * bannerAlpha))
        gmGlowTex2:SetAlpha(math.min(1, (0.38 + glowBoost * 0.9) * bannerAlpha))
        --gmGlowTex:SetAlpha(0.85 * bannerAlpha)
        --gmGlowTex2:SetAlpha(0.38 * bannerAlpha)

        gmGlowTex:ClearAllPoints()
        gmGlowTex:SetPoint("CENTER", guildBannerBackFX, "CENTER", 0, glowDriftY)

        gmGlowTex2:ClearAllPoints()
        gmGlowTex2:SetPoint("CENTER", guildBannerBackFX, "CENTER", 0, glowDriftY * 0.85)

        for i = 1, GM_SPARK_COUNT do
            local sp = gmSparks[i]
            sp.age = sp.age + elapsed
            if sp.age >= sp.life then
                if gmCelebTime < 3.6 then
                    GM_ResetSpark(sp, false)
                else
                    sp.tex:Hide()
                end
            else
                sp.angle = sp.angle + sp.angularSpeed * elapsed
                sp.radius = math.max(8, sp.radius + sp.spiralExpand * elapsed)
                sp.y = sp.y + sp.vy * elapsed

                local spiralX = math.cos(sp.angle) * sp.radius
                local spiralY = sp.y + math.sin(sp.angle) * 10

                local progress = sp.age / sp.life
                local fade = progress < 0.7 and 1 or (1 - (progress - 0.7) / 0.3)
                local alpha = fade * bannerAlpha
                local currentSize = sp.size * (1 - 0.25 * (progress * progress))

                sp.tex:SetSize(currentSize, currentSize)
                sp.tex:SetAlpha(math.max(0, alpha))
                sp.tex:ClearAllPoints()
                sp.tex:SetPoint("CENTER", guildBannerBackFX, "CENTER", spiralX, spiralY)
            end
        end

        if gmCelebTime >= GM_CELEB_DURATION then
            guildBanner:Hide()
            gmGlowAnimGroup:Stop()
            gmGlowAnimGroup2:Stop()
            gmGlowTex:ClearAllPoints()
            gmGlowTex:SetPoint("CENTER", guildBannerBackFX, "CENTER", 0, 0)
            gmGlowTex2:ClearAllPoints()
            gmGlowTex2:SetPoint("CENTER", guildBannerBackFX, "CENTER", 0, 0)
            for i = 1, GM_SPARK_COUNT do
                gmSparks[i].tex:Hide()
            end
            self:SetScript("OnUpdate", nil)
        end
    end)
end

local gmLastLfgRewardTime = 0
local GM_LFG_COOLDOWN_SECONDS = 10
local logTitle = logFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
logTitle:SetPoint("TOP", logFrame, "TOP", 0, -12)
logTitle:SetText("Guild Manager — Отладочный лог")

local logCloseBtn = CreateFrame("Button", nil, logFrame, "UIPanelCloseButton")
logCloseBtn:SetPoint("TOPRIGHT", logFrame, "TOPRIGHT", -5, -5)

local logScrollArea = CreateFrame("ScrollFrame", "GuildManagerLogScroll", logFrame, "UIPanelScrollFrameTemplate")
logScrollArea:SetPoint("TOPLEFT", logFrame, "TOPLEFT", 15, -35)
logScrollArea:SetPoint("BOTTOMRIGHT", logFrame, "BOTTOMRIGHT", -30, 15)

local logEditBox = CreateFrame("EditBox", "GuildManagerLogEditBox", logScrollArea)
logEditBox:SetMultiLine(true)
logEditBox:SetMaxLetters(99999)
logEditBox:SetFontObject("GameFontNormalSmall")
logEditBox:SetWidth(425)
logEditBox:SetAutoFocus(false)
logEditBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
logScrollArea:SetScrollChild(logEditBox)

local logHistory = ""
GM_Log = function(msg)
    local text = tostring(msg)
    logHistory = logHistory .. "\n" .. text
    logEditBox:SetText(logHistory)
    logEditBox:SetCursorPosition(string.len(logHistory))
end

local function GM_PrintChat(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99[GBGold]|r " .. tostring(msg))
end

local function GM_Trim(str)
    if not str then return "" end
    return string.match(tostring(str), "^%s*(.-)%s*$") or ""
end

local function GM_FormatGoldPlain(copper)
    copper = tonumber(copper) or 0
    local sign = ""
    if copper < 0 then
        sign = "-"
        copper = math.abs(copper)
    end
    local gold = math.floor(copper / 10000)
    return sign .. gold .. "g"
end

local function GM_FormatNoteOnlineTimeForDisplay(timeStr)
    local clean = GM_Trim(timeStr or "")
    if clean == "" then
        return ""
    end

    local d, h, m = string.match(clean, "^(%d+)%s*д%s*(%d+)%s*ч%s*(%d+)%s*м")
    if d and h and m then
        return string.format("%dд %dч %dмин", tonumber(d) or 0, tonumber(h) or 0, tonumber(m) or 0)
    end

    return clean
end

local function GM_FormatGoldColored(copper)
    copper = tonumber(copper) or 0
    local sign = ""
    if copper < 0 then
        sign = "-"
        copper = math.abs(copper)
    end
    local gold = math.floor(copper / 10000)
    return sign .. gold .. "|cffffd700g|r"
end

local function GM_ParseGoldToNumber(goldStr)
    local clean = GM_Trim(goldStr or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    local sign, num = string.match(clean, "^([+-]?)%s*(%d+)%s*[gG]?$")
    if not num then return 0 end
    local val = tonumber(num) or 0
    if sign == "-" then val = -val end
    return val
end

local function GM_ParseOnlineTimeToMinutes(timeStr)
    local clean = GM_Trim(timeStr or "")
    if clean == "" then return -1 end
    local d, h, m = string.match(clean, "^(%d+)д(%d+)ч(%d+)м$")
    if d and h and m then
        return (tonumber(d) or 0) * 1440 + (tonumber(h) or 0) * 60 + (tonumber(m) or 0)
    end
    return -1
end

-- Разбирает обычную гильдейскую заметку вида: playername, вклад, время_онлайн[cite: 1]
local function GM_ParsePublicNoteParams(note)
    local raw = tostring(note or "")
    if raw == "" then
        return nil, nil, nil
    end

    local parts = {}
    for part in string.gmatch(raw, "([^,]+)") do
        table.insert(parts, GM_Trim(part))
    end

    local pName = parts[1]
    local pContribution = parts[2]
    local pOnlineTime = parts[3]

    return pName, pContribution, pOnlineTime
end

-- Извлекает 4-е значение из офицерской заметки (количество пройденных ПП)[cite: 1]
local function GM_ParseOfficerNoteLfgCount(officerNote)
    local raw = tostring(officerNote or "")
    if raw == "" then
        return "", 0
    end

    local parts = {}
    for part in string.gmatch(raw, "([^,]+)") do
        table.insert(parts, GM_Trim(part))
    end

    local fourthValue = parts[4] or ""
    local numValue = tonumber(fourthValue) or 0
    return fourthValue, numValue
end

-- Извлекает 5-е значение из офицерской заметки (GuildLVL); если пустое — возвращает "1" и 1
local function GM_ParseOfficerNoteGuildLVL(officerNote)
    local raw = tostring(officerNote or "")
    if raw == "" then
        return "1", 1
    end

    local parts = {}
    for part in string.gmatch(raw, "([^,]+)") do
        table.insert(parts, GM_Trim(part))
    end

    local fifthValue = GM_Trim(parts[5] or "")
    local numValue = tonumber(fifthValue)
    if fifthValue == "" or not numValue or numValue < 1 then
        return "1", 1
    end

    local cleanInt = math.floor(numValue)
    return tostring(cleanInt), cleanInt
end

-- Вспомогательные функции для формирования строки "Проф1, Проф2, ОсновнаяВетка, ПП, GuildLVL"[cite: 1]
local function GM_TruncateUtf8(str, maxChars)
    if not str or maxChars <= 0 then return "" end
    local out = {}
    local i = 1
    local len = string.len(str)
    local count = 0

    while i <= len and count < maxChars do
        local b = string.byte(str, i)
        local charBytes = 1
        if b >= 240 then
            charBytes = 4
        elseif b >= 224 then
            charBytes = 3
        elseif b >= 192 then
            charBytes = 2
        end
        table.insert(out, string.sub(str, i, i + charBytes - 1))
        i = i + charBytes
        count = count + 1
    end

    return table.concat(out)
end

local function GM_GetTopTalentTabName()
    local group = GetActiveTalentGroup and GetActiveTalentGroup() or 1
    local numTabs = GetNumTalentTabs(false, false, group) or 0
    local bestName = "Нет"
    local bestPoints = -1

    for tab = 1, numTabs do
        local tabName, _, pointsSpent = GetTalentTabInfo(tab, false, false, group)
        local pts = pointsSpent or 0
        if pts > bestPoints then
            bestPoints = pts
            bestName = tabName or ("Ветка " .. tab)
        end
    end

    if bestPoints <= 0 then
        return "Нет"
    end

    return bestName
end

-- Шаг 2 цепочки: берёт актуальный GuildLVL из базы игрока и формирует строку заметки
local function GM_BuildProfAndSpecString(playerName)
    local collapsedHeaders = {}
    local i = 1
    while i <= GetNumSkillLines() do
        local name, isHeader, isExpanded = GetSkillLineInfo(i)
        if isHeader and not isExpanded then
            collapsedHeaders[name] = true
            ExpandSkillHeader(i)
        end
        i = i + 1
    end

    local professions = {}
    for idx = 1, GetNumSkillLines() do
        local skillName, isHeader, _, _, _, _, _, isAbandonable = GetSkillLineInfo(idx)
        if not isHeader and isAbandonable and skillName then
            table.insert(professions, skillName)
        end
    end

    for idx = GetNumSkillLines(), 1, -1 do
        local name, isHeader, isExpanded = GetSkillLineInfo(idx)
        if isHeader and isExpanded and collapsedHeaders[name] then
            CollapseSkillHeader(idx)
        end
    end

    local prof1 = professions[1] and GM_TruncateUtf8(professions[1], 5) or "Нет"
    local prof2 = professions[2] and GM_TruncateUtf8(professions[2], 5) or "Нет"
    local mainSpec = GM_TruncateUtf8(GM_GetTopTalentTabName(), 5)

    local lfgCount = 0
    local guildLvl = 1
    if playerName then
        local data = GuildManager_EnsurePlayerData(playerName)
        lfgCount = data.lfgCompletedCount or 0
        guildLvl = tonumber(data.GuildLVL) or 1
    end

    return prof1 .. ", " .. prof2 .. ", " .. mainSpec .. ", " .. tostring(lfgCount) .. ", " .. tostring(guildLvl)
end

-- Записывает сформированную строку (с GuildLVL на 5-й позиции) в офицерскую заметку текущего персонажа[cite: 1]
local function GM_SyncOfficerNoteWithProfAndSpec()
    if not IsInGuild() then
        GM_Log("Ошибка: Персонаж не в гильдии.")
        return
    end
    if not CanEditOfficerNote or not CanEditOfficerNote() then
        GM_Log("Ошибка: Недостаточно прав для редактирования офицерской заметки.")
        return
    end

    local playerName = UnitName("player")
    if not playerName then
        GM_Log("Ошибка: Не удалось определить имя текущего персонажа.")
        return
    end

    GuildRoster()
    local numMembers = GetNumGuildMembers()
    local playerIndex = nil

    for i = 1, numMembers do
        local name = GetGuildRosterInfo(i)
        if name == playerName then
            playerIndex = i
            break
        end
    end

    if not playerIndex then
        GM_Log("Ошибка: Персонаж " .. playerName .. " не найден в списке гильдии.")
        return
    end

    local noteValue = GM_BuildProfAndSpecString(playerName)
    GuildRosterSetOfficerNote(playerIndex, noteValue)
    GuildRoster()
end

-- ОКНО ИНФОРМАЦИИ О ГИЛЬДИИ[cite: 1]
local guildInfoFrame = CreateFrame("Frame", "GuildManagerInfoFrame", UIParent)
guildInfoFrame:SetSize(500, 350)
guildInfoFrame:SetPoint("CENTER")
guildInfoFrame:SetMovable(true)
guildInfoFrame:EnableMouse(true)
guildInfoFrame:RegisterForDrag("LeftButton")
guildInfoFrame:SetScript("OnDragStart", guildInfoFrame.StartMoving)
guildInfoFrame:SetScript("OnDragStop", guildInfoFrame.StopMovingOrSizing)
guildInfoFrame:SetFrameStrata("DIALOG")
guildInfoFrame:SetToplevel(true)
guildInfoFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 }
})
guildInfoFrame:Hide()

local guildInfoTitle = guildInfoFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
guildInfoTitle:SetPoint("TOP", guildInfoFrame, "TOP", 0, -14)
guildInfoTitle:SetText("Информация гильдии")

local guildInfoCloseBtn = CreateFrame("Button", nil, guildInfoFrame, "UIPanelCloseButton")
guildInfoCloseBtn:SetPoint("TOPRIGHT", guildInfoFrame, "TOPRIGHT", -4, -4)

local guildInfoScrollArea = CreateFrame("ScrollFrame", "GuildManagerInfoScroll", guildInfoFrame, "UIPanelScrollFrameTemplate")
guildInfoScrollArea:SetPoint("TOPLEFT", guildInfoFrame, "TOPLEFT", 16, -38)
guildInfoScrollArea:SetPoint("BOTTOMRIGHT", guildInfoFrame, "BOTTOMRIGHT", -32, 18)

local guildInfoContent = CreateFrame("Frame", nil, guildInfoScrollArea)
guildInfoContent:SetSize(365, 200)
guildInfoScrollArea:SetScrollChild(guildInfoContent)

local guildInfoText = guildInfoContent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
guildInfoText:SetPoint("TOPLEFT", guildInfoContent, "TOPLEFT", 0, 0)
guildInfoText:SetWidth(365)
guildInfoText:SetJustifyH("LEFT")
guildInfoText:SetJustifyV("TOP")
guildInfoText:SetFont("Fonts\\FRIZQT__.TTF", 14, "")

local function GM_OpenGuildInfoWindow()
    if guildInfoTitle then
        guildInfoTitle:SetFont("Fonts\\FRIZQT__.TTF", 14, "")
        guildInfoTitle:SetText("Информация")
    end

    if not IsInGuild() then
        guildInfoText:SetText("|cffffffffВы не состоите в гильдии.|r")
        guildInfoContent:SetHeight(200)
        guildInfoFrame:Show()
        return
    end

    if GuildRoster then
        GuildRoster()
    end

    local infoText = GetGuildInfoText and GetGuildInfoText() or ""
    local displayText

    if GM_Trim(infoText) ~= "" then
        displayText = "|cffffffff" .. infoText .. "|r"
    else
        displayText = "|cffffffffИнформация о гильдии не задана.|r"
    end

    guildInfoText:SetText(displayText)
    local textHeight = guildInfoText:GetStringHeight() or 0
    guildInfoContent:SetHeight(math.max(200, textHeight + 20))
    guildInfoFrame:Show()
end

-- ОКНО ПРИГЛАШЕНИЯ ИГРОКА В ГИЛЬДИЮ[cite: 1]
local inviteFrame = CreateFrame("Frame", "GuildManagerInviteFrame", UIParent)
inviteFrame:SetSize(270, 130)
inviteFrame:SetPoint("CENTER")
inviteFrame:SetMovable(true)
inviteFrame:EnableMouse(true)
inviteFrame:RegisterForDrag("LeftButton")
inviteFrame:SetScript("OnDragStart", inviteFrame.StartMoving)
inviteFrame:SetScript("OnDragStop", inviteFrame.StopMovingOrSizing)
inviteFrame:SetFrameStrata("DIALOG")
inviteFrame:SetToplevel(true)
inviteFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 }
})
inviteFrame:Hide()

local inviteTitle = inviteFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
inviteTitle:SetPoint("TOP", inviteFrame, "TOP", 0, -14)
inviteTitle:SetText("Пригласить в гильдию")

local inviteCloseBtn = CreateFrame("Button", nil, inviteFrame, "UIPanelCloseButton")
inviteCloseBtn:SetPoint("TOPRIGHT", inviteFrame, "TOPRIGHT", -4, -4)

local inviteEditBox = CreateFrame("EditBox", "GuildManagerInviteEditBox", inviteFrame, "InputBoxTemplate")
inviteEditBox:SetSize(180, 22)
inviteEditBox:SetPoint("TOP", inviteTitle, "BOTTOM", 0, -12)
inviteEditBox:SetMaxLetters(24)
inviteEditBox:SetAutoFocus(false)

local function GM_ConfirmGuildInvite()
    local targetName = GM_Trim(inviteEditBox:GetText() or "")
    if targetName ~= "" and GuildInvite then
        GuildInvite(targetName)
        GM_Log("Отправлено приглашение в гильдию игроку: " .. targetName)
    end

    inviteEditBox:ClearFocus()
    inviteFrame:Hide()
end

inviteEditBox:SetScript("OnEnterPressed", function(self)
    GM_ConfirmGuildInvite()
end)

inviteEditBox:SetScript("OnEscapePressed", function(self)
    self:ClearFocus()
    inviteFrame:Hide()
end)

local inviteAcceptBtn = CreateFrame("Button", "GuildManagerInviteAcceptButton", inviteFrame, "UIPanelButtonTemplate")
inviteAcceptBtn:SetSize(80, 22)
inviteAcceptBtn:SetPoint("TOPLEFT", inviteEditBox, "BOTTOMLEFT", 0, -12)
inviteAcceptBtn:SetText("Принять")
inviteAcceptBtn:SetScript("OnClick", function()
    GM_ConfirmGuildInvite()
end)

local inviteCancelBtn = CreateFrame("Button", "GuildManagerInviteCancelButton", inviteFrame, "UIPanelButtonTemplate")
inviteCancelBtn:SetSize(80, 22)
inviteCancelBtn:SetPoint("TOPRIGHT", inviteEditBox, "BOTTOMRIGHT", 0, -12)
inviteCancelBtn:SetText("Отмена")
inviteCancelBtn:SetScript("OnClick", function()
    inviteEditBox:ClearFocus()
    inviteFrame:Hide()
end)

local function GM_OpenInviteWindow()
    if inviteFrame:IsVisible() then
        inviteFrame:Hide()
        return
    end

    inviteEditBox:SetText("")
    inviteFrame:Show()
    inviteEditBox:SetFocus()
end

-- Заголовок главного окна[cite: 1]
local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
title:SetPoint("TOP", f, "TOP", 0, -15)
title:SetText("Guild Manager — Список гильдии")

-- Функция динамического обновления названия гильдии в заголовке[cite: 1]
local function UpdateGuildTitle()
    if IsInGuild() then
        local guildName = GetGuildInfo("player")
        if guildName and guildName ~= "" then
            title:SetText("Guild Manager — " .. guildName)
            return
        end
    end
    title:SetText("Guild Manager — Не в гильдии")
end

local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -5, -5)

-- СТРОКА СТАТИСТИКИ (Членов гильдии: Ххх (В игре: Ххх)) СЛЕВА ВНИЗУ[cite: 1]
local guildStatsText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
guildStatsText:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 20, 18)
guildStatsText:SetText("Членов гильдии: 0 (|cff00ff00в игре|r: 0)")

-- Галочка "Показывать отсутствующих" (сдвинута правее статистики)[cite: 1]
local offlineCheckbox = CreateFrame("CheckButton", "GuildManagerOfflineCheckbox", f, "OptionsCheckButtonTemplate")
offlineCheckbox:SetPoint("LEFT", guildStatsText, "RIGHT", 20, 1)
offlineCheckbox:SetChecked(false)

local cbText = offlineCheckbox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
cbText:SetPoint("LEFT", offlineCheckbox, "RIGHT", 0, 1)
cbText:SetText("Показать оффлайн")

offlineCheckbox:SetScript("OnClick", function(self)
    f.scrollOffset = 0
    GuildManager_UpdateList()
end)

-- Кнопка "Заполнить расу" (сдвинута еще правее)[cite: 1]
local fillRaceBtn = CreateFrame("Button", "GuildManagerFillRaceButton", f, "UIPanelButtonTemplate")
fillRaceBtn:SetSize(115, 25)
fillRaceBtn:SetPoint("LEFT", cbText, "RIGHT", 15, -1)
fillRaceBtn:SetText("Заполнить расу")

fillRaceBtn:SetScript("OnClick", function()
    if not IsInGuild() then
        GM_Log("Ошибка: Персонаж не в гильдии.")
        return
    end
    GuildRoster()
    local numMembers = GetNumGuildMembers()
    local requested = false

    GM_Log("--- Клик 'Заполнить расу'. Всего в гильдии: " .. numMembers)

    for i = 1, numMembers do
        local name, _, _, _, _, _, _, _, isOnline = GetGuildRosterInfo(i)
        if name then
            local onlineStatus = (isOnline == true or isOnline == 1)
            local currentRace = GuildManagerDB[name] and (type(GuildManagerDB[name]) == "table" and GuildManagerDB[name].race or "") or ""

            if onlineStatus and (currentRace == "" or currentRace == nil) then
                lastRequestedName = name
                GM_Log("Отправляем SendWho для: " .. name)
                SetWhoToUI(true)
                SendWho(name)
                GM_Log("Отправлен простой WHO-запрос: " .. name)
                requested = true
                break
            end
        end
    end

    if not requested then
        GM_Log("Все онлайн-игроки уже имеют расу!")
    end
end)

-- Кнопка "Заполнить имя" (справа от "Заполнить расу")[cite: 1]
local fillNameBtn = CreateFrame("Button", "GuildManagerFillNameButton", f, "UIPanelButtonTemplate")
fillNameBtn:SetSize(115, 25)
fillNameBtn:SetPoint("LEFT", fillRaceBtn, "RIGHT", 8, 0)
fillNameBtn:SetText("Заполнить имя")
fillNameBtn:SetScript("OnClick", function()
    GM_OpenNameInputWindow()
end)

-- Кнопка "Информация" (справа от "Заполнить имя")
local guildInfoBtn = CreateFrame("Button", "GuildManagerInfoButton", f, "UIPanelButtonTemplate")
guildInfoBtn:SetSize(105, 25)
guildInfoBtn:SetPoint("LEFT", fillNameBtn, "RIGHT", 8, 0)
guildInfoBtn:SetText("Информация")
guildInfoBtn:SetScript("OnClick", function()
    if guildInfoFrame:IsVisible() then
        guildInfoFrame:Hide()
    else
        GM_OpenGuildInfoWindow()
    end
end)

-- Кнопка "Пригласить игрока" (справа от "Информация")[cite: 1]
local invitePlayerBtn = CreateFrame("Button", "GuildManagerInviteButton", f, "UIPanelButtonTemplate")
invitePlayerBtn:SetSize(130, 25)
invitePlayerBtn:SetPoint("LEFT", guildInfoBtn, "RIGHT", 8, 0)
invitePlayerBtn:SetText("Пригласить игрока")
invitePlayerBtn:SetScript("OnClick", function()
    GM_OpenInviteWindow()
end)

-- Кнопка "Лог" (сдвинута правее кнопки "Пригласить игрока")[cite: 1]
local toggleLogBtn = CreateFrame("Button", "GuildManagerToggleLogBtn", f, "UIPanelButtonTemplate")
toggleLogBtn:SetSize(55, 25)
toggleLogBtn:SetPoint("LEFT", invitePlayerBtn, "RIGHT", 8, 0)
toggleLogBtn:SetText("Лог")
toggleLogBtn:SetScript("OnClick", function()
    if logFrame:IsVisible() then
        logFrame:Hide()
    else
        logFrame:Show()
    end
end)

-- Инициализация выпадающего меню[cite: 1]
local dropdownFrame = CreateFrame("Frame", "GuildManagerDropDownMenu", f, "UIDropDownMenuTemplate")
UIDropDownMenu_Initialize(dropdownFrame, function(self, level)
    local playerName = dropdownFrame.unitName
    if not playerName then return end

    local info = UIDropDownMenu_CreateInfo()
    info.text = playerName
    info.isTitle = 1
    info.notCheckable = 1
    UIDropDownMenu_AddButton(info, level)

    info = UIDropDownMenu_CreateInfo()
    info.text = "Шепнуть"
    info.notCheckable = 1
    info.func = function() ChatFrame_OpenChat("/w " .. playerName .. " ") end
    UIDropDownMenu_AddButton(info, level)

    info = UIDropDownMenu_CreateInfo()
    info.text = "Добавить в друзья"
    info.notCheckable = 1
    info.func = function() AddFriend(playerName) end
    UIDropDownMenu_AddButton(info, level)

    info = UIDropDownMenu_CreateInfo()
    info.text = "Пригласить в группу"
    info.notCheckable = 1
    info.func = function() InviteUnit(playerName) end
    UIDropDownMenu_AddButton(info, level)
end, "MENU")

-- Конфигурация столбцов ("Ур.в.гилд." шириной 40 сразу после "Звание", ширина окна 1220 сохранена)[cite: 1]
local headers = {
    {text = "Имя", width = 90},
    {text = "Звание", width = 75},
    {text = "Ур. в гилд.", width = 60},
    {text = " ПП", width = 40},
    {text = "Вклад золота", width = 75},
    {text = "Очки дост.", width = 60},
    {text = "Игровая зона", width = 95},
    {text = "Ур.", width = 30},
    {text = "Раса", width = 70},
    {text = "Класс", width = 95},
    {text = "Онлайн", width = 100},
    {text = "Заметка", width = 140},
    {text = "Профы, спек", width = 135},
    --{text = "Вступление", width = 80},
    {text = "В игре", width = 90},
}

local totalTableWidth = 0
for _, h in ipairs(headers) do
    totalTableWidth = totalTableWidth + h.width
end

local headerFrame = CreateFrame("Frame", nil, f)
headerFrame:SetSize(totalTableWidth, 25)
headerFrame:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -45)

local xOffset = 0
for j, h in ipairs(headers) do
    local headerBtn = CreateFrame("Button", nil, headerFrame)
    headerBtn:SetSize(h.width, 25)
    headerBtn:SetPoint("TOPLEFT", headerFrame, "TOPLEFT", xOffset, 0)

    local hText = headerBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hText:SetPoint("LEFT", headerBtn, "LEFT", 0, 0)
    hText:SetText(h.text)

    headerBtn:SetScript("OnClick", function()
        if currentSortColumn == j then
            sortAscending = not sortAscending
        else
            currentSortColumn = j
            sortAscending = true
        end
        f.scrollOffset = 0
        GuildManager_UpdateList()
    end)
    xOffset = xOffset + h.width
end

-- Создаем строки списка[cite: 1]
local MAX_ROWS = 17
local rowHeight = 22
local rows = {}

local listContainer = CreateFrame("Frame", nil, f)
listContainer:SetSize(totalTableWidth, MAX_ROWS * rowHeight)
listContainer:SetPoint("TOPLEFT", headerFrame, "BOTTOMLEFT", 0, -5)

local scrollBar = CreateFrame("Slider", "GuildManagerScrollBar", f, "UIPanelScrollBarTemplate")
scrollBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -25, -75)
scrollBar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -25, 50)
scrollBar:SetMinMaxValues(0, 1)
scrollBar:SetValueStep(1)
scrollBar:SetWidth(16)

local function GM_FormatOnlineStatusText(status)
    local clean = GM_Trim(status or "")
    if clean == "" then
        return "Онлайн"
    end

    local upper = string.upper(clean)
    if string.find(upper, "DND", 1, true) or string.find(clean, "Не беспокоить", 1, true) then
        return "<Не беспокоить>"
    end
    if string.find(upper, "AFK", 1, true) or string.find(clean, "Отсутствует", 1, true) then
        return "<Отсутствует>"
    end

    if string.sub(clean, 1, 1) ~= "<" then
        return "<" .. clean .. ">"
    end
    return clean
end

local function GetLastOnlineData(index, isOnline, status)
    if isOnline then
        return GM_FormatOnlineStatusText(status), 0
    end
    local years, months, days, hours = GetGuildRosterLastOnline(index)
    years, months, days, hours = years or 0, months or 0, days or 0, hours or 0
    local totalHours = (years * 365 * 24) + (months * 30 * 24) + (days * 24) + hours
    local text = "Только что"
    if years > 0 then text = years .. " г. назад"
    elseif months > 0 then text = months .. " мес. назад"
    elseif days > 0 then text = days .. " дн. назад"
    elseif hours > 0 then text = hours .. " ч. назад" end
    return text, totalHours
end

-- Функция для перевода строки даты "ДД.ММ.ГГГГ" в число для сортировки[cite: 1]
local function ParseDateToNumber(dateStr)
    if not dateStr or dateStr == "" then return 99999999 end
    local d, m, y = string.match(dateStr, "(%d%d?)%.(%d%d?)%.(%d%d%d%d)")
    if d and m and y then
        local dayNum = tonumber(d)
        local monthNum = tonumber(m)
        local yearNum = tonumber(y)
        if dayNum and monthNum and yearNum then
            return tonumber(string.format("%04d%02d%02d", yearNum, monthNum, dayNum))
        end
    end
    return 99999999
end

-- Создает/обновляет запись участника в базе, включая поле GuildLVL.[cite: 1]
function GuildManager_EnsurePlayerData(name)
    if not GuildManagerDB[name] or type(GuildManagerDB[name]) ~= "table" then
        local oldDate = type(GuildManagerDB[name]) == "string" and GuildManagerDB[name] or date("%d.%m.%Y")
        GuildManagerDB[name] = {
            joinDate = oldDate,
            joinDateNum = ParseDateToNumber(oldDate),
            race = "",
            playername = " ",
            bankNetCopper = 0,
            lfgCompletedCount = 0,
            myPoints = 0,
            GuildLVL = 1
        }
    end

    local data = GuildManagerDB[name]
    if not data.joinDate or data.joinDate == "" then data.joinDate = date("%d.%m.%Y") end
    if not data.joinDateNum then data.joinDateNum = ParseDateToNumber(data.joinDate) end
    if data.race == nil then data.race = "" end
    if type(data.playername) ~= "string" then data.playername = " " end
    if type(data.bankNetCopper) ~= "number" then data.bankNetCopper = 0 end
    if type(data.onlineTotal) ~= "number" then data.onlineTotal = 0 end
    if type(data.lfgCompletedCount) ~= "number" then data.lfgCompletedCount = 0 end
    if type(data.myPoints) ~= "number" then data.myPoints = 0 end
    if type(data.GuildLVL) ~= "number" then data.GuildLVL = 1 end
    return data
end

-- Шаг 1 цепочки: пересчитывает и сохраняет GuildLVL в базе текущего игрока
GM_RecalculatePlayerGuildLVL = function(playerName)
    if not playerName or playerName == "" then return 1 end
    local data = GuildManager_EnsurePlayerData(playerName)

    local dungeons = tonumber(data.lfgCompletedCount) or 0
    local achievPoints = tonumber(data.myPoints) or 0
    local gold = math.floor((tonumber(data.bankNetCopper) or 0) / 10000)

    local activeSeconds = data.onlineSince and math.max(0, time() - data.onlineSince) or 0
    local totalSeconds = (tonumber(data.onlineTotal) or 0) + activeSeconds
    local onlineMinutes = math.floor(totalSeconds / 60)

    local guildLvl, _, progressPercent =
    CalculateGuildMemberLevel(dungeons, achievPoints, gold, onlineMinutes)

data.GuildLVL = guildLvl
data.GuildProgressPercent = progressPercent

    local currentPlayer = UnitName("player")
    if currentPlayer and playerName == currentPlayer then
        if not gmLevelTrackingReady then
            gmLastAnnouncedSelfLVL = guildLvl
        elseif gmLastAnnouncedSelfLVL == nil then
            gmLastAnnouncedSelfLVL = guildLvl
        elseif guildLvl > gmLastAnnouncedSelfLVL then
            gmLastAnnouncedSelfLVL = guildLvl
            TriggerGuildLevelUpCelebration(guildLvl)
        elseif guildLvl < gmLastAnnouncedSelfLVL then
            gmLastAnnouncedSelfLVL = guildLvl
        end
    end

    return guildLvl
end

-- Обновляет переменную очков достижений текущего игрока и пересчитывает его GuildLVL в базе
local function GM_UpdatePlayerAchievementPoints(announceEarned)
    if not GetTotalAchievementPoints then return end
    local playerName = UnitName("player")
    if not playerName then return end

    local data = GuildManager_EnsurePlayerData(playerName)
    data.myPoints = tonumber(GetTotalAchievementPoints()) or 0
    GM_RecalculatePlayerGuildLVL(playerName)

    if announceEarned then
        print("|cff00ff00[MyAchiPoints]|r Новое достижение! Теперь у вас |cffffff00" .. data.myPoints .. "|r очков.")
    end
end

-- Форматирует накопленное игровое время: дни, часы и минуты без пробелов и запятых.[cite: 1]
local function GuildManager_FormatOnlineTime(seconds)
    seconds = math.max(0, tonumber(seconds) or 0)
    local totalMinutes = math.floor(seconds / 60)
    local minutesInDay = 24 * 60
    local days = math.floor(totalMinutes / minutesInDay)
    local remainderMinutes = totalMinutes - days * minutesInDay
    local hours = math.floor(remainderMinutes / 60)
    local minutes = remainderMinutes - hours * 60
    return string.format("%dд%dч%02dм", days, hours, minutes)
end

-- Формирует строку для обычной гильдейской заметки: playername, вклад, время_онлайн[cite: 1]
local function GM_BuildPublicNoteString(playerName, onlineTimeText)
    local data = GuildManager_EnsurePlayerData(playerName)
    local customName = (data.playername and data.playername ~= "") and data.playername or " "
    local goldPart = GM_FormatGoldPlain(data.bankNetCopper or 0)
    local timePart = onlineTimeText or GuildManager_FormatOnlineTime(0)
    return customName .. ", " .. goldPart .. ", " .. timePart
end

-- Обновляет обычную гильдейскую заметку текущего персонажа во время обновления времени онлайн[cite: 1]
local lastSentPublicNote = nil
local function GM_SyncPublicNoteWithOnlineTime(playerName, onlineTimeText)
    if not IsInGuild() or not playerName then return end
    if not CanEditPublicNote or not CanEditPublicNote() then return end

    local numMembers = GetNumGuildMembers()
    local playerIndex = nil
    local currentPublicNote = nil

    for i = 1, numMembers do
        local name, _, _, _, _, _, note = GetGuildRosterInfo(i)
        if name == playerName then
            playerIndex = i
            currentPublicNote = note or ""
            break
        end
    end

    if not playerIndex then return end

    local targetNote = GM_BuildPublicNoteString(playerName, onlineTimeText)
    if currentPublicNote ~= targetNote and lastSentPublicNote ~= targetNote then
        lastSentPublicNote = targetNote
        GuildRosterSetPublicNote(playerIndex, targetNote)
    end
end

for i = 1, MAX_ROWS do
    local row = CreateFrame("Button", nil, listContainer)
    row:SetSize(totalTableWidth, rowHeight)
    row:SetPoint("TOPLEFT", listContainer, "TOPLEFT", 0, - (i - 1) * rowHeight)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(row)
    bg:SetTexture("Interface\\ChatFrame\\ChatFrameBackground")
    if i % 2 == 0 then bg:SetVertexColor(0.2, 0.2, 0.3, 0.25) else bg:SetVertexColor(0, 0, 0, 0.0) end

    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(row)
    hl:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    hl:SetBlendMode("ADD")

    row.columns = {}
    local colX = 0
    for j = 1, #headers do
        local h = headers[j]
        local col = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        col:SetPoint("TOPLEFT", row, "TOPLEFT", colX, -4)
        col:SetWidth(h.width)
        col:SetHeight(rowHeight)
        col:SetJustifyH("LEFT")
        row.columns[j] = col
        colX = colX + h.width
    end

    row:SetScript("OnClick", function(self, button)
        if self.playerName and button == "RightButton" then
            dropdownFrame.unitName = self.playerName
            ToggleDropDownMenu(1, nil, dropdownFrame, "cursor", 0, 0)
        end
    end)
    rows[i] = row
end

function GuildManager_UpdateList()
    if not IsInGuild() then return end
    local numMembers = GetNumGuildMembers()
    local showOffline = GuildManagerOfflineCheckbox:GetChecked()
    local currentPlayerName = UnitName("player")

    local members = {}
    local realOnlineCount = 0 -- Счётчик игроков онлайн

    for i = 1, numMembers do
        local name, rank, _, level, class, zone, note, officerNote, isOnline, status, classFileName = GetGuildRosterInfo(i)
        if name then
            local onlineStatus = (isOnline == true or isOnline == 1)

            -- Считаем каждого реально находящегося в сети игрока
            if onlineStatus then
                realOnlineCount = realOnlineCount + 1
            end

            local playerData = GuildManager_EnsurePlayerData(name)
            local localOnlineSeconds = playerData.onlineTotal + (playerData.onlineSince and math.max(0, time() - playerData.onlineSince) or 0)
            local localOnlineText = GuildManager_FormatOnlineTime(localOnlineSeconds)

            local _, noteContribution, noteOnlineTime = GM_ParsePublicNoteParams(note)
            local contributionText = noteContribution or ""
            local contributionWeight = GM_ParseGoldToNumber(contributionText)

            local myPointsValue = tonumber(playerData.myPoints) or 0

            local officerLfgText, officerLfgWeight = GM_ParseOfficerNoteLfgCount(officerNote)

            local onlineTimeText = ""
            local onlineTimeWeight = -1

            -- Для своего персонажа: 1) обновляем GuildLVL в базе, 2) синхронизируем заметки
            if currentPlayerName and name == currentPlayerName then
                GM_RecalculatePlayerGuildLVL(currentPlayerName)
                GM_SyncPublicNoteWithOnlineTime(currentPlayerName, localOnlineText)
            end

            -- Время для столбца всегда берём из третьего значения гильдейской заметки
            if noteOnlineTime and noteOnlineTime ~= "" then
                onlineTimeText = GM_FormatNoteOnlineTimeForDisplay(noteOnlineTime)

                local parsedMinutes = GM_ParseOnlineTimeToMinutes(noteOnlineTime)
                if parsedMinutes >= 0 then
                    onlineTimeWeight = parsedMinutes
                end
            end

            -- Шаг 3 цепочки: берём значение из 5-го параметра офицерской заметки (или "1" / 1, если пусто)
            local noteGuildLvlText, noteGuildLvlNum = GM_ParseOfficerNoteGuildLVL(officerNote)
local guildLvlDisplayText = noteGuildLvlText
if currentPlayerName and name == currentPlayerName then
    guildLvlDisplayText = string.format(
        "%s(%d%%)",
        noteGuildLvlText,
        tonumber(playerData.GuildProgressPercent) or 0
    )
end            
if not (currentPlayerName and name == currentPlayerName) then
                playerData.GuildLVL = noteGuildLvlNum
            end

            local lastOnlineText, lastOnlineWeight = GetLastOnlineData(i, onlineStatus, status)

            if showOffline or onlineStatus then
                table.insert(members, {
                    name = name,
                    rank = rank or "",
                    guildLvlText = guildLvlDisplayText,
                    guildLvlWeight = noteGuildLvlNum,
                    officerLfgText = officerLfgText,
                    officerLfgWeight = officerLfgWeight,
                    contributionText = contributionText,
                    contributionWeight = contributionWeight,
                    myPoints = myPointsValue,
                    GuildLVL = tonumber(playerData.GuildLVL) or noteGuildLvlNum,
                    zone = zone or "",
                    level = level or 0,
                    race = playerData.race,
                    class = class or "",
                    classFileName = classFileName,
                    lastOnlineText = lastOnlineText,
                    lastOnlineWeight = lastOnlineWeight,
                    note = note or "",
                    officerNote = officerNote or "",
                    --joinDate = playerData.joinDate,
                    --joinDateNum = playerData.joinDateNum,
                    onlineTimeWeight = onlineTimeWeight,
                    onlineTimeText = onlineTimeText,
                    isOnline = onlineStatus
                })
            end
        end
    end

    -- Выводим посчитанное вручную точное число онлайн
    guildStatsText:SetText(string.format("Членов гильдии: %d (|cff00ff00в игре|r: %d)", numMembers, realOnlineCount))

    table.sort(members, function(a, b)
        if not a or not b then return false end
        local valA, valB
        if currentSortColumn == 1 then valA, valB = a.name, b.name
        elseif currentSortColumn == 2 then valA, valB = a.rank, b.rank
        elseif currentSortColumn == 3 then valA, valB = a.guildLvlWeight, b.guildLvlWeight
        elseif currentSortColumn == 4 then valA, valB = a.officerLfgWeight, b.officerLfgWeight
        elseif currentSortColumn == 5 then valA, valB = a.contributionWeight, b.contributionWeight
        elseif currentSortColumn == 6 then valA, valB = a.myPoints, b.myPoints
        elseif currentSortColumn == 7 then valA, valB = a.zone, b.zone
        elseif currentSortColumn == 8 then valA, valB = a.level, b.level
        elseif currentSortColumn == 9 then valA, valB = a.race, b.race
        elseif currentSortColumn == 10 then valA, valB = a.class, b.class
        elseif currentSortColumn == 11 then
            if a.isOnline ~= b.isOnline then return a.isOnline end
            valA, valB = a.lastOnlineWeight, b.lastOnlineWeight
        elseif currentSortColumn == 12 then valA, valB = a.note, b.note
        elseif currentSortColumn == 13 then valA, valB = a.officerNote, b.officerNote
        --elseif currentSortColumn == 14 then valA, valB = a.joinDateNum, b.joinDateNum
        elseif currentSortColumn == 14 then valA, valB = a.onlineTimeWeight, b.onlineTimeWeight end

        if valA == valB then return (a.name or "") < (b.name or "") end
        if valA == nil then return not sortAscending end
        if valB == nil then return sortAscending end
        if sortAscending then return valA < valB else return valA > valB end
    end)

    if not f.scrollOffset then f.scrollOffset = 0 end
    local totalFiltered = table.getn(members)
    local maxScroll = math.max(0, totalFiltered - MAX_ROWS)
    if f.scrollOffset > maxScroll then f.scrollOffset = maxScroll end

    scrollBar:SetMinMaxValues(0, maxScroll)
    scrollBar:SetValue(f.scrollOffset)

    for i = 1, MAX_ROWS do
        local dataIndex = i + f.scrollOffset
        local row = rows[i]

        if dataIndex <= totalFiltered then
            local data = members[dataIndex]
            row.playerName = data.name
            row.columns[1]:SetText(data.name)
            row.columns[2]:SetText(data.rank)
            row.columns[3]:SetText(data.guildLvlText)
            row.columns[4]:SetText(data.officerLfgText)
            row.columns[5]:SetText(data.contributionText)
            row.columns[6]:SetText(tostring(data.myPoints))
            row.columns[7]:SetText(data.zone)
            row.columns[8]:SetText(tostring(data.level))
            row.columns[9]:SetText(data.race)
            row.columns[10]:SetText(data.class)
            row.columns[11]:SetText(data.lastOnlineText)
            row.columns[12]:SetText(data.note)
            row.columns[13]:SetText(data.officerNote)
            --row.columns[14]:SetText(data.joinDate)
            row.columns[14]:SetText(data.onlineTimeText)

            for j, col in ipairs(row.columns) do
                if data.isOnline then
                    if j == 10 and data.classFileName and RAID_CLASS_COLORS and RAID_CLASS_COLORS[data.classFileName] then
                        local c = RAID_CLASS_COLORS[data.classFileName]
                        col:SetTextColor(c.r, c.g, c.b)
                    else
                        col:SetTextColor(0.1, 1.0, 0.1)
                    end
                else
                    col:SetTextColor(0.5, 0.5, 0.5)
                end
            end
            row:Show()
        else
            row:Hide()
        end
    end
end

scrollBar:SetScript("OnValueChanged", function(self, value)
    f.scrollOffset = math.floor(value + 0.5)
    GuildManager_UpdateList()
end)

listContainer:EnableMouseWheel(true)
listContainer:SetScript("OnMouseWheel", function(self, delta)
    local numMembers = GetNumGuildMembers()
    if delta > 0 then
        if f.scrollOffset > 0 then f.scrollOffset = f.scrollOffset - 1 end
    else
        if f.scrollOffset < numMembers - MAX_ROWS then f.scrollOffset = f.scrollOffset + 1 end
    end
    scrollBar:SetValue(f.scrollOffset)
    GuildManager_UpdateList()
end)

-- ФОНОВОЕ ОТСЛЕЖИВАНИЕ ВРЕМЕНИ ОНЛАЙН (работает и при закрытом окне)[cite: 1]
local function GuildManager_UpdateOnlineTracking()
    if not IsInGuild() then return end

    local currentPlayerName = UnitName("player")
    if not currentPlayerName then return end

    local now = time()
    local numMembers = GetNumGuildMembers()
    local foundSelf = false

    for i = 1, numMembers do
        local name, _, _, _, _, _, _, _, isOnline = GetGuildRosterInfo(i)
        if name == currentPlayerName then
            foundSelf = true
            local data = GuildManager_EnsurePlayerData(name)
            local online = (isOnline == true or isOnline == 1)

            if online then
                if not data.onlineSince then
                    data.onlineSince = now
                end
            elseif data.onlineSince then
                data.onlineTotal = (data.onlineTotal or 0) + math.max(0, now - data.onlineSince)
                data.onlineSince = nil
            end

            -- Обновляем GuildLVL в базе и обычную заметку даже при закрытом окне аддона
            local onlineSeconds = (data.onlineTotal or 0) +
                (data.onlineSince and math.max(0, now - data.onlineSince) or 0)

            GM_RecalculatePlayerGuildLVL(currentPlayerName)

            local onlineText = GuildManager_FormatOnlineTime(onlineSeconds)
            GM_SyncPublicNoteWithOnlineTime(currentPlayerName, onlineText)

            break
        end
    end

    if not foundSelf then
        local data = GuildManager_EnsurePlayerData(currentPlayerName)
        if data.onlineSince then
            data.onlineTotal = (data.onlineTotal or 0) + math.max(0, now - data.onlineSince)
            data.onlineSince = nil
        end
        GM_RecalculatePlayerGuildLVL(currentPlayerName)
    end
end

local function GuildManager_FinishOnlineSessions()
    local now = time()
    for playerName, data in pairs(GuildManagerDB) do
        if type(data) == "table" then
            if data.onlineSince then
                data.onlineTotal = (data.onlineTotal or 0) + math.max(0, now - data.onlineSince)
                data.onlineSince = nil
            end
            if type(playerName) == "string" then
                GM_RecalculatePlayerGuildLVL(playerName)
            end
        end
    end
end

-- Отдельный невидимый для интерфейса фрейм: OnUpdate работает, даже когда окно аддона скрыто.[cite: 1]
local officerNoteSyncDelay = nil
local guildTrackerFrame = CreateFrame("Frame")
guildTrackerFrame:Show()
local rosterRefreshElapsed = 0
local displayRefreshElapsed = 0
guildTrackerFrame:SetScript("OnUpdate", function(self, elapsed)
    rosterRefreshElapsed = rosterRefreshElapsed + elapsed
    displayRefreshElapsed = displayRefreshElapsed + elapsed

if officerNoteSyncDelay then
    officerNoteSyncDelay = officerNoteSyncDelay - elapsed
    if officerNoteSyncDelay <= 0 then
        officerNoteSyncDelay = nil
        GM_SyncOfficerNoteWithProfAndSpec()
    end
end

    -- Отправка ответов на запросы очков с интервалом 1 секунда
    if #gmPointsAnswerQueue > 0 then
        gmPointsAnswerElapsed = gmPointsAnswerElapsed + elapsed

        if gmPointsAnswerElapsed >= GM_POINTS_ANSWER_DELAY then
            gmPointsAnswerElapsed = 0

            local nextTarget = table.remove(gmPointsAnswerQueue, 1)

            if nextTarget and IsInGuild() then
                GM_SendPointsAnswer(nextTarget)
            end
        end
    else
        gmPointsAnswerElapsed = 0
    end

    if #gmPointsRequestQueue > 0 then
        gmPointsRequestElapsed = gmPointsRequestElapsed + elapsed
        if gmPointsRequestElapsed >= GM_POINTS_REQUEST_DELAY then
            gmPointsRequestElapsed = 0
            local nextTarget = table.remove(gmPointsRequestQueue, 1)
            if nextTarget and IsInGuild() then
                GM_SendSinglePointsRequest(nextTarget)
            end
        end
    end

    -- Запрашиваем свежий список гильдии раз в 2 минуты.
    if rosterRefreshElapsed >= 120 then
        rosterRefreshElapsed = 0
        if IsInGuild() then GuildRoster() end
    end

    -- Обновляем отображаемый счетчик времени раз в минуту, только если окно открыто.
    if displayRefreshElapsed >= 60 then
        displayRefreshElapsed = 0
        if f:IsVisible() then GuildManager_UpdateList() end
    end
end)

-- Принудительно включаем получение полного списка гильдии[cite: 1]
local function GM_EnsureOfflineRosterEnabled()
    if not IsInGuild() then return end

    if GetGuildRosterShowOffline and
       not GetGuildRosterShowOffline() then

        SetGuildRosterShowOffline(true)
        GuildRoster()
    end
end

-- СИСТЕМНЫЕ СОБЫТИЯ И ПЕРЕХВАТ WHO_LIST_UPDATE / ОПЕРАЦИЙ БАНКА / ДОСТИЖЕНИЙ / КАНАЛА ГИЛЬДИИ[cite: 1]
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("ACHIEVEMENT_EARNED")
f:RegisterEvent("CHAT_MSG_ADDON")
f:RegisterEvent("GUILD_ROSTER_UPDATE")
f:RegisterEvent("LFG_COMPLETION_REWARD")
f:RegisterEvent("WHO_LIST_UPDATE")
f:RegisterEvent("PLAYER_LOGOUT")
f:RegisterEvent("PLAYER_MONEY")
f:RegisterEvent("UI_ERROR_MESSAGE")
f:RegisterEvent("GUILDBANKFRAME_OPENED")
f:RegisterEvent("GUILDBANKBAGSLOTS_CHANGED")
f:RegisterEvent("GUILDBANK_UPDATE_MONEY")
f:RegisterEvent("GUILDBANKFRAME_CLOSED")
f:SetScript("OnEvent", function(self, event, arg1, arg2, arg3, arg4)
    if event == "PLAYER_LOGIN" then
        GM_RegisterPointsPrefix()

        -- Расшифровываем базу, если она сохранена в виде строки.
        if type(GuildManagerDB) == "string" then
            GuildManagerDB = GM_DecodeDatabase(GuildManagerDB)
        end

        if type(GuildManagerDB) ~= "table" then
            GuildManagerDB = {}
        end

        -- Не переносим активные сессии между игровыми сессиями.
        for playerName, data in pairs(GuildManagerDB) do
            if type(data) == "table" then
                data.onlineSince = nil
                if type(data.myPoints) ~= "number" then
                    data.myPoints = 0
                end
                if type(playerName) == "string" then
                    GM_RecalculatePlayerGuildLVL(playerName)
                end
            end
        end

        GM_UpdatePlayerAchievementPoints(false)
        GM_EnsureOfflineRosterEnabled()
        GuildRoster()
        UpdateGuildTitle()

    elseif event == "PLAYER_ENTERING_WORLD" then
        GM_UpdatePlayerAchievementPoints(false)
        local playerName = UnitName("player")
        if playerName then
            GM_RecalculatePlayerGuildLVL(playerName)
        end
        officerNoteSyncDelay = 2
        gmLevelTrackingReady = true
        if self:IsVisible() then
            GuildManager_UpdateList()
        end

    elseif event == "ACHIEVEMENT_EARNED" then
        GM_UpdatePlayerAchievementPoints(true)
        if IsInGuild() then
            GM_SendMyPointsToGuild()
            if CanEditOfficerNote and CanEditOfficerNote() then
                GM_SyncOfficerNoteWithProfAndSpec()
            end
        end
        if self:IsVisible() then
            GuildManager_UpdateList()
        end

    elseif event == "CHAT_MSG_ADDON" then
        local prefix, message, channel, sender = arg1, arg2, arg3, arg4
        if prefix == GM_POINTS_PREFIX and channel == "GUILD" and type(message) == "string" then
            local reqTarget = string.match(message, "^REQ:([^:]+)$")
            if reqTarget and IsInGuild() then
                local currentPlayer = UnitName("player")
                local shortSelf = currentPlayer and (string.match(currentPlayer, "^([^%-]+)") or currentPlayer) or ""
                local shortReq = string.match(reqTarget, "^([^%-]+)") or reqTarget
                if shortSelf ~= "" and shortReq == shortSelf then
    table.insert(gmPointsAnswerQueue, shortSelf)
end
                return
            end

            local ansName, ansPointsStr = string.match(message, "^ANS:([^:]+):([%-]?%d+)$")
            if ansName and ansPointsStr then
                local shortName = string.match(ansName, "^([^%-]+)") or ansName
                local points = tonumber(ansPointsStr)
                if shortName ~= "" and points then
                    local playerData = GuildManager_EnsurePlayerData(shortName)
                    playerData.myPoints = points
                    if self:IsVisible() then
                        GuildManager_UpdateList()
                    end
                end
                return
            end

            if sender and sender ~= "" then
                local shortSender = string.match(sender, "^([^%-]+)") or sender
                local points = tonumber(message)
                if points then
                    local playerData = GuildManager_EnsurePlayerData(shortSender)
                    playerData.myPoints = points
                    if self:IsVisible() then
                        GuildManager_UpdateList()
                    end
                end
            end
        end

    elseif event == "LFG_COMPLETION_REWARD" then
        local now = GetTime()
        if (now - gmLastLfgRewardTime) > GM_LFG_COOLDOWN_SECONDS then
            gmLastLfgRewardTime = now
            local playerName = UnitName("player")
            if playerName then
                local playerData = GuildManager_EnsurePlayerData(playerName)
                playerData.lfgCompletedCount = (playerData.lfgCompletedCount or 0) + 1
                GM_RecalculatePlayerGuildLVL(playerName)
                if IsInGuild() and CanEditOfficerNote and CanEditOfficerNote() then
                    GM_SyncOfficerNoteWithProfAndSpec()
                end
            end
        end

    elseif event == "PLAYER_LOGOUT" then
        GuildManager_FinishOnlineSessions()

        -- Кодируем базу перед сохранением WoW.
        if type(GuildManagerDB) == "table" then
            GuildManagerDB = GM_EncodeDatabase(GuildManagerDB)
        end

    elseif event == "GUILDBANKFRAME_OPENED" then
        gmPlayerMoneyBefore = GetMoney()
        gmBankMoneyBefore = GetGuildBankMoney and GetGuildBankMoney() or nil
        gmPendingPlayerMoneyDelta = 0
        gmPendingBankMoneyDelta = 0
        gmPendingMoneyChangeAt = nil

    elseif event == "GUILDBANKBAGSLOTS_CHANGED" or event == "GUILDBANK_UPDATE_MONEY" or event == "PLAYER_MONEY" then
        local nowMoney = GetMoney()
        local nowBankMoney = GetGuildBankMoney and GetGuildBankMoney() or nil
        local playerName = UnitName("player")
        local confirmed = false
        local delta = 0

        if gmPendingMoneyChangeAt and (GetTime() - gmPendingMoneyChangeAt) > GM_BANK_ACTION_CONFIRM_TIMEOUT then
            gmPendingPlayerMoneyDelta = 0
            gmPendingBankMoneyDelta = 0
            gmPendingMoneyChangeAt = nil
        end

        if gmPlayerMoneyBefore then
            local playerMoneyDelta = nowMoney - gmPlayerMoneyBefore
            if playerMoneyDelta ~= 0 then
                gmPendingPlayerMoneyDelta = gmPendingPlayerMoneyDelta + playerMoneyDelta
                gmPendingMoneyChangeAt = gmPendingMoneyChangeAt or GetTime()
            end
        end

        if gmBankMoneyBefore and nowBankMoney then
            local bankMoneyDelta = nowBankMoney - gmBankMoneyBefore
            if bankMoneyDelta ~= 0 then
                gmPendingBankMoneyDelta = gmPendingBankMoneyDelta + bankMoneyDelta
                gmPendingMoneyChangeAt = gmPendingMoneyChangeAt or GetTime()
            end
        end

        gmPlayerMoneyBefore = nowMoney
        if nowBankMoney then
            gmBankMoneyBefore = nowBankMoney
        end

        if gmPendingPlayerMoneyDelta ~= 0 and gmPendingBankMoneyDelta ~= 0 then
            if gmPendingPlayerMoneyDelta + gmPendingBankMoneyDelta == 0 then
                confirmed = true
                delta = gmPendingBankMoneyDelta
            end
            gmPendingPlayerMoneyDelta = 0
            gmPendingBankMoneyDelta = 0
            gmPendingMoneyChangeAt = nil
        end

        if confirmed and playerName and delta ~= 0 then
            local playerData = GuildManager_EnsurePlayerData(playerName)
            playerData.bankNetCopper = (playerData.bankNetCopper or 0) + delta
            GM_RecalculatePlayerGuildLVL(playerName)
            lastSentPublicNote = nil

            if IsInGuild() and CanEditOfficerNote and CanEditOfficerNote() then
                GM_SyncOfficerNoteWithProfAndSpec()
            end

            local actionText = delta >= 0 and "Внесено" or "Снято"
            GM_PrintChat(actionText .. ": " .. GM_FormatGoldColored(math.abs(delta)) .. " | Итого: " .. GM_FormatGoldColored(playerData.bankNetCopper))
            GM_Log(actionText .. " в гильдбанк: " .. GM_FormatGoldPlain(math.abs(delta)) .. " | Баланс у " .. playerName .. ": " .. GM_FormatGoldPlain(playerData.bankNetCopper))

            if self:IsVisible() then
                GuildManager_UpdateList()
            end
        end

    elseif event == "GUILDBANKFRAME_CLOSED" then
        gmPlayerMoneyBefore = nil
        gmBankMoneyBefore = nil
        gmPendingPlayerMoneyDelta = 0
        gmPendingBankMoneyDelta = 0
        gmPendingMoneyChangeAt = nil

    elseif event == "WHO_LIST_UPDATE" then
        local numWho = GetNumWhoResults()

        GM_Log("--> WHO_LIST_UPDATE! Найдено: " ..
            tostring(numWho) ..
            " | Запрос: " .. tostring(lastRequestedName))

        if lastRequestedName then
            if numWho > 0 then
                local name, guild, level, race, class, zone, classFileName =
                    GetWhoInfo(1)

                GM_Log("WHO: name=" .. tostring(name) ..
                    " | race=" .. tostring(race))

                if name and race and name == lastRequestedName then

                    local playerData = GuildManager_EnsurePlayerData(name)
                    playerData.race = race

                    GM_Log("УСПЕХ! Раса сохранена: " ..
                        name .. " -> " .. race)

                else
                    GM_Log("ОШИБКА: имя не совпало или раса пуста!")
                end
            else
                GM_Log("WHO не нашел персонажа: " .. lastRequestedName)
            end

            lastRequestedName = nil
        end

        if self:IsVisible() then
            GuildManager_UpdateList()
        end

    elseif event == "GUILD_ROSTER_UPDATE" then
        -- Если стандартное окно отключило оффлайн, возвращаем полный список.
        GM_EnsureOfflineRosterEnabled()

        UpdateGuildTitle()
        GuildManager_UpdateOnlineTracking()

        if self:IsVisible() then
            GuildManager_UpdateList()
        end
    end
end)

-- Регистрация команды для вызова в чат[cite: 1]
SLASH_NEWGM1 = "/newgm"
SLASH_NEWGM2 = "/guildmanager"
SlashCmdList["NEWGM"] = function(msg)
    if f:IsVisible() then
        f:Hide()
    else
        UpdateGuildTitle()
        GM_UpdatePlayerAchievementPoints(false)
        f:Show()
        GM_SendMyPointsToGuild()
        GM_QueueOnlinePointsRequests()
        GM_SyncOfficerNoteWithProfAndSpec()
        GuildRoster()
        GuildManager_UpdateList()
    end
end

-- Тестовая команда для проверки уведомления о новом уровне в гильдии
SLASH_GMLVLTEST1 = "/gmlvltest"
SlashCmdList["GMLVLTEST"] = function()
    local playerName = UnitName("player")
    local lvl = 1
    if playerName then
        local data = GuildManager_EnsurePlayerData(playerName)
        lvl = tonumber(data.GuildLVL) or 1
    end
    TriggerGuildLevelUpCelebration(lvl > 0 and lvl or 1)
end

-- Команды для проверки переменной myPoints
SLASH_MYACHIPOINTS1 = "/ap"
SLASH_MYACHIPOINTS2 = "/achipoints"
SlashCmdList["MYACHIPOINTS"] = function()
    local playerName = UnitName("player")
    local points = 0
    if playerName then
        local data = GuildManager_EnsurePlayerData(playerName)
        points = tonumber(data.myPoints) or 0
    end
    print("|cff00ff00[MyAchiPoints]|r Текущее значение в переменной: |cffffff00" .. points .. "|r")
end

-- Команда для ручного изменения даты вступления: /gmdate Имя Дата[cite: 1]
SLASH_GUILDMANAGERDATE1 = "/gmdate"
SlashCmdList["GUILDMANAGERDATE"] = function(msg)
    local name, dateStr = string.match(msg, "^%s*(%S+)%s+(%S+)%s*$")

    if not name or not dateStr then
        print("|cffffff00GuildManager:|r Ошибка. Используй: /gmdate [Имя] [ДД.ММ.ГГГГ]")
        return
    end

    name = name:sub(1,1):upper() .. name:sub(2):lower()

    if type(GuildManagerDB[name]) == "table" then
        GuildManagerDB[name].joinDate = dateStr
        GuildManagerDB[name].joinDateNum = ParseDateToNumber(dateStr)
        print(string.format("|cffffff00GuildManager:|r Успешно! Дата для игрока %s изменена на: %s", name, dateStr))

        if f:IsVisible() then
            GuildManager_UpdateList()
        end
    else
        print(string.format("|cffff3333GuildManager:|r Игрок '%s' не найден в базе данных!", name))
    end
end

-- Команда для просмотра/сброса баланса с гильдбанком: /gbgold или /gbgold reset[cite: 1]
SLASH_GBGOLD1 = "/gbgold"
SlashCmdList["GBGOLD"] = function(msg)
    msg = string.lower(string.trim and string.trim(msg or "") or (msg or ""))
    local playerName = UnitName("player")
    if not playerName then return end
    local data = GuildManager_EnsurePlayerData(playerName)

    if msg == "reset" then
        data.bankNetCopper = 0
        GM_RecalculatePlayerGuildLVL(playerName)
        lastSentPublicNote = nil
        GM_PrintChat("Счётчик для " .. playerName .. " сброшен.")
        if f:IsVisible() then
            GuildManager_UpdateList()
        end
    else
        GM_PrintChat("Текущий баланс с гильдбанком у " .. playerName .. ": " .. GM_FormatGoldColored(data.bankNetCopper or 0))
    end
end

-- СОЗДАЕМ ОКНО ДЛЯ ВВОДА ИМЕНИ (МАКС. 7 СИМВОЛОВ)[cite: 1]
local nameInputFrame = CreateFrame("Frame", "GuildManagerNameInputFrame", UIParent)
nameInputFrame:SetSize(250, 115)
nameInputFrame:SetPoint("CENTER")
nameInputFrame:SetMovable(true)
nameInputFrame:EnableMouse(true)
nameInputFrame:RegisterForDrag("LeftButton")
nameInputFrame:SetScript("OnDragStart", nameInputFrame.StartMoving)
nameInputFrame:SetScript("OnDragStop", nameInputFrame.StopMovingOrSizing)
nameInputFrame:SetFrameStrata("DIALOG")
nameInputFrame:SetToplevel(true)
nameInputFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 }
})
nameInputFrame:Hide()

local nameInputTitle = nameInputFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
nameInputTitle:SetPoint("TOP", nameInputFrame, "TOP", 0, -14)
nameInputTitle:SetText("Введите имя")

local nameInputCloseBtn = CreateFrame("Button", nil, nameInputFrame, "UIPanelCloseButton")
nameInputCloseBtn:SetPoint("TOPRIGHT", nameInputFrame, "TOPRIGHT", -4, -4)

local nameEditBox = CreateFrame("EditBox", "GuildManagerNameEditBox", nameInputFrame, "InputBoxTemplate")
nameEditBox:SetSize(160, 22)
nameEditBox:SetPoint("TOP", nameInputTitle, "BOTTOM", 0, -12)
nameEditBox:SetMaxLetters(7)
nameEditBox:SetAutoFocus(false)

local function GM_ConfirmCustomPlayerName()
    local currentPlayer = UnitName("player")
    if not currentPlayer then
        GM_Log("Ошибка: Не удалось определить имя текущего персонажа.")
        nameInputFrame:Hide()
        return
    end

    local data = GuildManager_EnsurePlayerData(currentPlayer)
    local rawText = nameEditBox:GetText() or ""
    local trimmed = GM_TruncateUtf8(rawText, 7)
    data.playername = (trimmed ~= "") and trimmed or " "
    lastSentPublicNote = nil

    GM_Log("Сохранено playername для " .. currentPlayer .. ": '" .. data.playername .. "'")
    nameInputFrame:Hide()

    if f:IsVisible() then
        GuildManager_UpdateList()
    end
end

nameEditBox:SetScript("OnEnterPressed", function(self)
    GM_ConfirmCustomPlayerName()
end)

nameEditBox:SetScript("OnEscapePressed", function(self)
    self:ClearFocus()
    nameInputFrame:Hide()
end)

local nameOkBtn = CreateFrame("Button", "GuildManagerNameOkButton", nameInputFrame, "UIPanelButtonTemplate")
nameOkBtn:SetSize(60, 22)
nameOkBtn:SetPoint("TOP", nameEditBox, "BOTTOM", 0, -10)
nameOkBtn:SetText("Ок")
nameOkBtn:SetScript("OnClick", function()
    GM_ConfirmCustomPlayerName()
end)

GM_OpenNameInputWindow = function()

  if nameInputFrame:IsVisible() then
        nameInputFrame:Hide()
        return
    end

    local currentPlayer = UnitName("player")
    local currentVal = ""
    if currentPlayer then
        local data = GuildManager_EnsurePlayerData(currentPlayer)
        if data.playername and data.playername ~= " " then
            currentVal = GM_TruncateUtf8(data.playername, 7)
        end
    end
    nameEditBox:SetText(currentVal)
    nameInputFrame:Show()
    nameEditBox:SetFocus()
end

-- Защита стандартного окна "Управление гильдией" от ошибки nil-индекса в GuildControlGetRankName[cite: 1]
if type(GuildControlPopupframe_Update) == "function" then
    local origGuildControlUpdate = GuildControlPopupframe_Update
    GuildControlPopupframe_Update = function(...)
        if IsInGuild() then
            local numRanks = GuildControlGetNumRanks and GuildControlGetNumRanks() or 0
            if numRanks <= 0 and type(GuildRoster) == "function" then
                GuildRoster()
            end
        end
        local ok, err = pcall(origGuildControlUpdate, ...)
        if not ok then
            if type(GM_Log) == "function" then
                GM_Log("Предотвращена ошибка в GuildControlPopupframe_Update: " .. tostring(err))
            end
        end
    end
end