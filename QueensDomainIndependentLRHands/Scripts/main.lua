-- QueensDomainIndependentLRHands (UE4SS Lua) - Independent LR Hands
--
-- The left hand works while the right hand is busy: throw while the right
-- hand charges, swings or recovers, and wind dash while it charges.
--
-- Throw
--   * The throw input (InpActEvt_NormalDaggerThrow) refuses on
--     AreWeaponsDisabled, AttackBlocked, DaggerBlocked, NormalAttackCharging or
--     KnockedDown. AttackBlocked and NormalAttackCharging come from the right
--     hand (WeaponScriptBase.AttackStartedCharging sets both for a charge), and
--     DaggerBlocked is also set by other moves (a wind dash blocks throws for
--     0.8 s).
--   * When only those right-hand flags refuse it, this mod calls the game's own
--     DaggerThrowAction: Prepare To Fire Dagger (selection, Sticky, charge
--     use), the throw montage (LeftArm slot, so the right hand's montage keeps
--     playing) and its notify, which fires the dagger at the release frame.
--   * Spacing between throws is the thrown item's own Throw Block Time,
--     counted from every DaggerThrowAction (the game's and this mod's).
--
-- Wind dash
--   * The wind dash input (InpActEvt_WindDash) refuses on AreWeaponsDisabled,
--     QuickTeleporting or AttackBlocked, so a charge blocks it.
--   * When the charge is the only reason, this mod runs the rest of the game's
--     input path: forced wing dash, CheckPreDashGrounded, airborne dash state,
--     FlyingSwordChargeLogic TryUsingCharge, InterruptSwap, BeginWindDash.
--   * Only the offhand dash (ShouldUseOffhandFSDash: not a flying sword in
--     hand), whose montage plays in the left arm slot. With a flying sword in
--     hand the dash uses right-hand montages and stays refused while charging.
--   * Spacing is the normal dash's: BeginWindDash blocks attacks for 0.6 s
--     (DoSimpleAttackBlockDuration), and that block is what refuses the next
--     dash input. A charge already holds the block, so this mod counts the 0.6 s
--     from every BeginWindDash (the game's and this mod's) itself.
--   * Stamina is the normal dash's: it empties the power meter (or what
--     CustomizableMultipliers' FlyingSwordStaminaCost makes of it).
--   * BeginWindDash works out the dash's damage before it returns, reading the
--     right hand's charge (CalculateChargeMultiplier_Impure); charging is off
--     for that call, so the dash gets no charge bonus.
--
-- Both
--   * The game's handlers still refuse on the right-hand flags, so each press
--     acts once. This mod never clears AttackBlocked.
--   * Both moves call DoSimpleAttackBlockDuration, whose delay sets
--     AttackBlocked = false later even while the charge holds it.
--   * Every tick the player calls TickAttackKey, then CheckPreChargeAttack: with
--     an attack button held (AttackPressed, or AltAttackPressed for weapons
--     that charge on their secondary attack) and Check Attack Flags clear
--     (AttackBlocked among them), that presses the weapon's attack again, which
--     replays the charge montage from the start and restarts the charge. A
--     charge normally keeps AttackBlocked set, so this never happens in the
--     base game. While charging with the button held, AttackBlocked is put back
--     on TickAttackKey, ahead of that check, and on CheckPreChargeAttack itself.
--   * Backup for the charge itself: from a throw or dash during a charge until
--     the charging button is released (the player's AttackPressed, or
--     AltAttackPressed for weapons that charge on their secondary attack), the
--     charge's start time may only move earlier: a later one is put back.
--     Within KeepChargeSeconds, a cleared NormalAttackCharging is set again,
--     unless knocked down, grabbed or with weapons disabled.
--
-- No pak: FS_PlayerChar is left untouched.

local Config = {
    Throw     = true,   -- throw while the right hand is busy
    WindDash  = true,   -- wind dash while the right hand charges
    KeepChargeSeconds = 1.5, -- after a throw / dash, how long a cancelled charge is restored
    Verbose   = false,  -- log each throw / dash this mod starts, and each charge it keeps
}

local Base       = "/Game/Player/FS_PlayerChar.FS_PlayerChar_C:"
local ThrowInput = Base .. "InpActEvt_NormalDaggerThrow_K2Node_InputActionEvent_8"
local DashInput  = Base .. "InpActEvt_WindDash_K2Node_InputActionEvent_14"
local ThrowPath  = Base .. "DaggerThrowAction"
local DashPath   = Base .. "BeginWindDash"
local TickKeyPath   = Base .. "TickAttackKey"
local PreChargePath = Base .. "CheckPreChargeAttack"

local function Log(Message) print("[IndependentLRHands] " .. tostring(Message) .. "\n") end
local function Debug(Message) if Config.Verbose then Log(Message) end end

if type(LoopInGameThreadWithDelay) ~= "function" then
    Log("this UE4SS build has no LoopInGameThreadWithDelay; update UE4SS. Mod not running.")
    return
end

local function Valid(Object)
    if Object == nil then return false end
    local Ok, Result = pcall(function() return Object:IsValid() end)
    return Ok and Result == true
end

-- Return values and out parameters may come back wrapped.
local function Value(V)
    if type(V) ~= "userdata" then return V end
    local Ok, Inner = pcall(function() return V:get() end)
    if Ok then return Inner end
    return V
end

local function Call(Object, Name, ...)
    return Value(Object[Name](Object, ...))
end

-- Game time (pauses with the game), as the game's own timers use it.
local TimeLib = nil
local function Now(Player)
    if not Valid(TimeLib) then TimeLib = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end
    return TimeLib:GetGameTimeInSeconds(Player)
end

-- ---------------------------------------------------------------------------
-- Charge keeper: on from a throw or dash during a charge until the charging
-- button is released.

local Kept = nil -- { Player, Start = earliest charge start seen, Until = game time, Alt }

-- A charge is held by the primary attack button or, for weapons that charge
-- on their secondary attack, the alt attack button.
local function ChargeHeld(Player)
    return Player.AttackPressed or Player.AltAttackPressed
end

-- The charge as it was before a throw or dash; nil when not charging.
local function ChargeStart(Player)
    if not Player.NormalAttackCharging then return nil end
    return Player.AttackChargeStartTime
end

local function Keep(Player, Start)
    if Start == nil then return end
    Kept = {
        Player = Player,
        Start = Start,
        Until = Now(Player) + Config.KeepChargeSeconds,
        -- The button holding this charge: its release ends the keeping.
        Alt = not Player.AttackPressed and Player.AltAttackPressed == true,
    }
end

local function KeepCharge()
    if Kept == nil then return end
    local Player = Kept.Player
    -- Released: the game fires the charged attack (or the charge ended) on its own.
    local Held = Valid(Player) and (Kept.Alt and Player.AltAttackPressed or not Kept.Alt and Player.AttackPressed)
    if not Held then Kept = nil; return end
    if not Player.NormalAttackCharging then
        -- The weapon's swing clears charging as it starts (NormalAttackRunning): a real end.
        local Weapon = Player.CurrentInHandWeapon
        local Swinging = Valid(Weapon) and Weapon.NormalAttackRunning == true
        if Swinging or Now(Player) > Kept.Until or Player.KnockedDown or Player.Grabbed
            or Call(Player, "AreWeaponsDisabled") then
            Kept = nil
            return
        end
        Player.NormalAttackCharging = true
        Debug("charge was cancelled while held: restored")
    end
    local Start = Player.AttackChargeStartTime
    if Start > Kept.Start + 0.001 then
        Player.AttackChargeStartTime = Kept.Start
        Debug(string.format("charge restarted while held: start %.2f -> %.2f", Start, Kept.Start))
    elseif Start < Kept.Start then
        Kept.Start = Start -- e.g. CustomizableMultipliers' AttackChargeSpeed moves it earlier
    end
    if not Player.AttackBlocked then
        Player.AttackBlocked = true -- as the charge set it; DoSimpleAttackBlockDuration's delay cleared it
        Debug("attack block kept while charging")
    end
end

-- Before CheckPreChargeAttack: a held charge keeps attacks blocked, as
-- AttackStartedCharging set them, so the weapon's (alt) attack press is not re-run.
local function HoldChargeBlock(Player)
    if Player.AttackBlocked or not Player.NormalAttackCharging or not ChargeHeld(Player) then return end
    Player.AttackBlocked = true
    Debug("attack block kept before CheckPreChargeAttack")
end

-- ---------------------------------------------------------------------------
-- Throw

local ThrowReadyAt = -1 -- game time the next throw is allowed
local LastThrowAt = -1  -- the same press never throws twice, whatever the block time

-- Every throw, the game's or this mod's: start the item's Throw Block Time.
local function OnThrowAction(Player)
    local BlockTime = 0
    pcall(function()
        local Out = {}
        Player:GetCurrentlySelectedDaggerType(Out)
        local Comp = Call(Player, "GetDaggerChargeCompFromItem", Value(Out.DaggerType))
        if Valid(Comp) then BlockTime = Value(Comp["Throw Block Time"]) or 0 end
    end)
    LastThrowAt = Now(Player)
    ThrowReadyAt = LastThrowAt + BlockTime
end

local function OnThrowInput(Player)
    if not Config.Throw then return end
    if Player.KnockedDown or Call(Player, "AreWeaponsDisabled") then return end
    -- Not refused by the game: it throws on its own.
    if not (Player.AttackBlocked or Player.DaggerBlocked or Player.NormalAttackCharging) then return end
    local Time = Now(Player)
    if Time < ThrowReadyAt or Time - LastThrowAt < 0.05 then return end
    local WasBlocked, Start = Player.AttackBlocked, ChargeStart(Player)
    Player:DaggerThrowAction()
    -- DoSimpleAttackBlockDuration blocked attacks for the throw: not the right hand's business.
    Player.AttackBlocked = WasBlocked
    Keep(Player, Start)
    Debug("throw while the right hand is busy")
end

-- ---------------------------------------------------------------------------
-- Wind dash

-- BeginWindDash's own attack block, the game's spacing between dashes.
local DashBlockSeconds = 0.6
local LastDashAt = -1 -- game time of the last BeginWindDash

-- Every dash, the game's or this mod's.
local function OnDashAction(Player)
    LastDashAt = Now(Player)
end

-- Everything the game's input checks, except AttackBlocked (held by the charge);
-- the dash's own block is counted here instead.
local function CanDash(Player)
    if not Player.NormalAttackCharging or not Player.AttackBlocked then return false end
    if Now(Player) - LastDashAt < DashBlockSeconds then return false end
    if Player.QuickTeleporting then return false end
    if Call(Player, "AreWeaponsDisabled") then return false end
    if not Call(Player, "Flying Sword Move Is Unlocked") then return false end
    -- The input sets this before anything else; the offhand choice may read it.
    Player.CurrentAltAttackIsForcedWingDash = true
    return Call(Player, "ShouldUseOffhandFSDash") == true
end

-- TryUsingCharge(Grounded) -> Success, CursedUse. One table for both out
-- parameters (filled by name). Called once: it spends a dash charge.
local function TryUsingCharge(Logic)
    local Out = {}
    Logic:TryUsingCharge(false, Out, Out)
    return Value(Out.Success) == true, Value(Out.CursedUse) == true
end

local function OnDashInput(Player)
    if not Config.WindDash or not CanDash(Player) then return end
    pcall(function() Player:CheckPreDashGrounded({}) end)
    Player.CurrentFSMoveHasGravity = false
    Player.CurrentFSMoveIsGrounded = false
    local Logic = Player.FlyingSwordChargeLogic
    if not Valid(Logic) then return end
    local Success, Cursed = TryUsingCharge(Logic)
    Player.CurrentFSMoveIsCursed = Cursed
    if not Success then Debug("no dash charge left"); return end
    if Player.WeaponsAreSwapping then
        local Selection = Player.WeaponSelection
        if Valid(Selection) then Selection:InterruptSwap() end
    end
    -- The dash's damage is worked out inside BeginWindDash: without the charge.
    local Start = ChargeStart(Player)
    OnDashAction(Player) -- also set by the BeginWindDash hook; here in case that hook is not in yet
    Player.NormalAttackCharging = false
    local Ok, Err = pcall(function() Player:BeginWindDash() end)
    Player.NormalAttackCharging = true
    if not Ok then Log("BeginWindDash failed: " .. tostring(Err)); return end
    Keep(Player, Start)
    Debug("wind dash while charging")
end

-- ---------------------------------------------------------------------------
-- Startup

-- Blueprint functions can be reloaded with their class; hook again when the
-- UFunction's address changes.
local Hooked = {}
local function HookWhenLoaded(Path, Fn)
    local Func = StaticFindObject(Path)
    if not Valid(Func) then return end
    local Address = Func:GetAddress()
    if Hooked[Path] == Address then return end
    local Ok, Err = pcall(RegisterHook, Path, function(Context)
        local Ok2, Err2 = pcall(Fn, Context:get())
        if not Ok2 then Log(Path .. ": " .. tostring(Err2)) end
    end)
    Hooked[Path] = Address
    Log(Ok and ("hooked " .. Path) or ("could not hook " .. Path .. ": " .. tostring(Err)))
end

LoopInGameThreadWithDelay(1000, function()
    pcall(HookWhenLoaded, ThrowPath, OnThrowAction)
    pcall(HookWhenLoaded, ThrowInput, OnThrowInput)
    pcall(HookWhenLoaded, DashInput, OnDashInput)
    pcall(HookWhenLoaded, DashPath, OnDashAction)
    pcall(HookWhenLoaded, TickKeyPath, HoldChargeBlock)
    pcall(HookWhenLoaded, PreChargePath, HoldChargeBlock)
end)
-- Does nothing unless a charge this mod threw or dashed out of is held.
LoopInGameThreadWithDelay(10, function()
    local Ok, Err = pcall(KeepCharge)
    if not Ok then Kept = nil; Log("charge keeper: " .. tostring(Err)) end
end)

Log("loaded")
