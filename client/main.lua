local config = require 'config.client'

local currentGear = {
    mask = 0,
    tank = 0,
    enabled = false
}

local gearSession = 0
local oxygenLevel = 0
local oxygenLevels = {}
local oxygenOwner = QBX.PlayerData.citizenid
local breathIntervalMs = 2000
local breathSoundId

local function enableScuba()
    SetEnableScuba(cache.ped, true)
    SetPedMaxTimeUnderwater(cache.ped, 2000.00)
end

local function disableScuba()
    SetEnableScuba(cache.ped, false)
    SetPedMaxTimeUnderwater(cache.ped, 1.00)
end

lib.callback.register('qbx_divegear:client:fillTank', function()
    if IsPedSwimmingUnderWater(cache.ped) then
        exports.qbx_core:Notify(locale('error.underwater', {oxygenlevel = oxygenLevel}), 'error')
        return false
    end

    if lib.progressBar({
        duration = config.refillTankTimeMs,
        label = locale('info.filling_air'),
        useWhileDead = false,
        canCancel = true,
        anim = {
            dict = 'clothingshirt',
            clip = 'try_shirt_positive_d',
            blendIn = 8.0
        }
    }) then
        oxygenLevel = config.startingOxygenLevel
        exports.qbx_core:Notify(locale('success.tube_filled'), 'success')
        if currentGear.enabled then
            enableScuba()
        end
        return true
    end
end)

local function deleteGear()
	if currentGear.mask ~= 0 then
        DetachEntity(currentGear.mask, false, true)
        DeleteEntity(currentGear.mask)
		currentGear.mask = 0
    end

	if currentGear.tank ~= 0 then
        DetachEntity(currentGear.tank, false, true)
        DeleteEntity(currentGear.tank)
		currentGear.tank = 0
	end
end

local function attachGear()
    local maskModel = `p_d_scuba_mask_s`
    local tankModel = `p_s_scuba_tank_s`
    lib.requestModel(maskModel)
    lib.requestModel(tankModel)
    deleteGear()

    currentGear.tank = CreateObject(tankModel, 1.0, 1.0, 1.0, true, true, false)
    SetEntityCollision(currentGear.tank, false, false) --- Disable collision for the tank so it doesn't block bullets
    local bone1 = GetPedBoneIndex(cache.ped, 24818)
    AttachEntityToEntity(currentGear.tank, cache.ped, bone1, -0.25, -0.25, 0.0, 180.0, 90.0, 0.0, true, true, false, false, 2, true)

    currentGear.mask = CreateObject(maskModel, 1.0, 1.0, 1.0, true, true, false)
    SetEntityCollision(currentGear.mask, false, false) --- Disable collision for the mask so it doesn't block bullets
    local bone2 = GetPedBoneIndex(cache.ped, 12844)
    AttachEntityToEntity(currentGear.mask, cache.ped, bone2, 0.0, 0.0, 0.0, 180.0, 90.0, 0.0, true, true, false, false, 2, true)
    SetModelAsNoLongerNeeded(maskModel)
    SetModelAsNoLongerNeeded(tankModel)
end

local function removeGear()
    gearSession += 1
    if not currentGear.enabled then return end

    currentGear.enabled = false
    SetEnableScuba(cache.ped, false)
    SetPedMaxTimeUnderwater(cache.ped, 50.00)
    deleteGear()
end

local function takeOffSuit()
    if lib.progressBar({
        duration = config.takeOffSuitTimeMs,
        label = locale('info.pullout_suit'),
        useWhileDead = false,
        canCancel = true,
        anim = {
            dict = 'clothingshirt',
            clip = 'try_shirt_positive_d',
            blendIn = 8.0
        }
    }) and currentGear.enabled then
        removeGear()
        exports.qbx_core:Notify(locale('success.took_out'))
    end
end

local function startOxygenLevelDrawTextThread(session)
    CreateThread(function()
        while session == gearSession do
            if IsPedSwimmingUnderWater(cache.ped) then
                qbx.drawText2d({
                    text = oxygenLevel..'⏱',
                    coords = vec2(1.0, 1.42),
                    scale = 0.45
                })
            end
            Wait(0)
        end
    end)
end

local function isDown()
    local metadata = QBX.PlayerData.metadata
    -- A missing ped counts as dead, and cache.ped points to one for a moment after a model change
    return (DoesEntityExist(cache.ped) and IsEntityDead(cache.ped)) or metadata?.isdead or metadata?.inlaststand
end

local function startOxygenLevelDecrementerThread(session)
    CreateThread(function()
        while session == gearSession do
            if isDown() then
                removeGear()
                return
            end

            if IsPedSwimmingUnderWater(cache.ped) and oxygenLevel > 0 then
                oxygenLevel = math.max(oxygenLevel - config.decayRate, 0)
                if oxygenLevel == 0 then
                    disableScuba()
                end
            end
            Wait(1000)
        end
    end)
end

local function stopBreathing()
    if not breathSoundId then return end
    StopSound(breathSoundId)
    ReleaseSoundId(breathSoundId)
    breathSoundId = nil
end

local function isBreathingUnderwater()
    if oxygenLevel <= 0 or not IsPedSwimmingUnderWater(cache.ped) then return false end

    return LocalPlayer.state.isLoggedIn and QBX.PlayerData.metadata and not isDown()
end

local function startBreathingThread(session)
    if not config.breathingSound then return end

    CreateThread(function()
        local inhale = true
        local nextBreath = 0

        -- The game already plays these sounds for peds dressed in a scuba mask
        SetAudioFlag('SuppressPlayerScubaBreathing', true)

        while session == gearSession do
            local now = GetGameTimer()
            if not isBreathingUnderwater() then
                stopBreathing()
                inhale = true
                nextBreath = now + breathIntervalMs
            elseif now >= nextBreath and (not breathSoundId or HasSoundFinished(breathSoundId)) then
                breathSoundId = breathSoundId or GetSoundId()
                PlaySoundFromEntity(breathSoundId, inhale and 'SCUBA_BREATHE_IN' or 'SCUBA_BREATHE_OUT', cache.ped, nil, false, 0)
                inhale = not inhale
                nextBreath = now + breathIntervalMs
            end
            Wait(200)
        end

        if currentGear.enabled then return end
        stopBreathing()
        SetAudioFlag('SuppressPlayerScubaBreathing', false)
    end)
end

local function putOnSuit()
    if oxygenLevel <= 0 then
        exports.qbx_core:Notify(locale('error.need_otube'), 'error')
        return
    end

    if IsPedSwimming(cache.ped) or cache.vehicle then
        exports.qbx_core:Notify(locale('error.not_standing_up'), 'error')
        return
    end

    local session = gearSession

    if lib.progressBar({
        duration = config.putOnSuitTimeMs,
        label = locale('info.put_suit'),
        useWhileDead = false,
        canCancel = true,
        anim = {
            dict = 'clothingshirt',
            clip = 'try_shirt_positive_d',
            blendIn = 8.0
        }
    }) and session == gearSession then
        attachGear()

        if session ~= gearSession then
            deleteGear()
            return
        end

        enableScuba()
        currentGear.enabled = true
        gearSession += 1
        startBreathingThread(gearSession)
        startOxygenLevelDecrementerThread(gearSession)
        startOxygenLevelDrawTextThread(gearSession)
    end
end

RegisterNetEvent('qbx_divegear:client:useGear', function()
    if lib.progressActive() then return end

    if currentGear.enabled then
        takeOffSuit()
    else
        putOnSuit()
    end
end)

lib.onCache('ped', function()
    if not currentGear.enabled then return end

    local session = gearSession
    Wait(0) -- cache.ped still holds the old ped during this event
    attachGear()

    if session ~= gearSession then
        deleteGear()
        return
    end

    if oxygenLevel > 0 then
        enableScuba()
    else
        disableScuba()
    end
end)

RegisterNetEvent('QBCore:Client:OnPlayerUnload', removeGear)

RegisterNetEvent('QBCore:Client:OnPlayerLoaded', function()
    if oxygenOwner then oxygenLevels[oxygenOwner] = oxygenLevel end
    oxygenOwner = QBX.PlayerData.citizenid
    oxygenLevel = oxygenLevels[oxygenOwner] or 0
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= cache.resource then return end
    removeGear()
    stopBreathing()
    SetAudioFlag('SuppressPlayerScubaBreathing', false)
end)
