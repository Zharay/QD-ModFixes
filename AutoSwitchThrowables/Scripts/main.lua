print("[AutoSwitchThrowables] Lua script loaded.\n")

local preparePath = "/Game/Player/FS_PlayerChar.FS_PlayerChar_C:Prepare To Fire Dagger"
local failures = {}
local hookRegistered = false
local lastHookError = nil
local loggedFailures = 0

local function nextRetry(count)
    if count >= 2 then
        return nil
    end
    return count + 1
end

assert(nextRetry(0) == 1 and nextRetry(1) == 2 and nextRetry(2) == nil)

local function onPrepare(context, success)
    local player = context:get()
    if not player:IsValid() then
        return
    end

    local address = player:GetAddress()
    if success:get() then
        failures[address] = nil
        return
    end

    local retry = nextRetry(failures[address] or 0)
    if loggedFailures < 12 then
        loggedFailures = loggedFailures + 1
        print(string.format("[AutoSwitchThrowables] unavailable dagger slot; retry %s\n", tostring(retry)))
    end
    if not retry then
        failures[address] = nil
        return
    end

    failures[address] = retry
    player["Select Next Dagger Type"](player)
    player["DaggerThrowAction"](player)
end

local function registerWhenLoaded()
    if hookRegistered then
        return
    end

    local prepare = StaticFindObject(preparePath)
    if not prepare:IsValid() then
        return
    end

    -- A valid Blueprint UFunction can exist before its executable pointer is bound.
    local ok, preId = pcall(RegisterHook, preparePath, onPrepare)
    if not ok then
        if preId ~= lastHookError then
            print("[AutoSwitchThrowables] Hook not ready; will retry on BeginPlay: " .. tostring(preId) .. "\n")
            lastHookError = preId
        end
        return
    end

    hookRegistered = preId ~= nil
    if hookRegistered then
        print("[AutoSwitchThrowables] Prepare To Fire Dagger hook registered.\n")
    else
        print("[AutoSwitchThrowables] Failed to register Prepare To Fire Dagger hook.\n")
    end
end

RegisterBeginPlayPostHook(function()
    registerWhenLoaded()
end)
registerWhenLoaded()

