-- Build An Engine - LOGIC (tanpa GUI), dipanggil lewat loadstring
if getgenv().AutoRev then pcall(getgenv().AutoRev.stop) end

local hooks = {} -- diisi GUI: notify, revState, raceOff, tuneStatus

-- =====================================================================
-- GAME (Build An Engine)
-- =====================================================================
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local engineSim = ReplicatedStorage:WaitForChild("EngineSim", 10)
local sessionModule = engineSim and engineSim:WaitForChild("EngineSession", 10)
if not sessionModule then return nil end -- bukan game Build An Engine

local EngineSession = require(sessionModule)

local CRANK_TIMEOUT = 5   -- max seconds to hold the starter
local CRANK_COOLDOWN = 1  -- pause before retrying

local throttle = 1        -- 0..1
local originalUpdate = nil

local smartThrottle = false
local maxRpmRatio = 0.88        -- fraction of redline
local RESUME_MARGIN = 0.05      -- hysteresis to avoid flip-flopping

local autoRecover = true
local RECOVER_MARGIN = 0.5      -- extra wait after the damage timer ends
local tickEvent = ReplicatedStorage:WaitForChild("CrankNet"):WaitForChild("Tick")
local tickConnection = nil
local damagedUntil = 0

-- the server sends the remaining damage time as the 9th Tick argument
local function onTick(...)
    local raw = select(9, ...)
    local down = tonumber(raw) or 0
    damagedUntil = down > 0 and os.clock() + down + RECOVER_MARGIN or 0
end

local function throttleFor(session, state)
    if not smartThrottle then
        state.feathering = false
        return throttle
    end

    local ratio = session.S.rpm / session.E.redline
    if ratio >= maxRpmRatio then
        state.feathering = true
    elseif ratio <= maxRpmRatio - RESUME_MARGIN then
        state.feathering = false
    end

    return state.feathering and 0 or throttle
end

-- weak keys: old instances can still be garbage-collected
local states = setmetatable({}, { __mode = "k" })

local function drive(session)
    local state = states[session]
    if not state then
        state = { crankStart = nil, retryAt = 0, feathering = false, damaged = false }
        states[session] = state
    end

    local controls = session.c
    local now = os.clock()

    if now < damagedUntil then
        state.damaged = true
    end

    -- damaged: let go of everything until the engine is fixed
    if state.damaged and (now < damagedUntil or not autoRecover) then
        controls.starter = false
        session.throttleWanted = 0
        state.crankStart, state.retryAt, state.feathering = nil, 0, false
        return
    end
    state.damaged = false
    controls.ignition = true

    if session.S.running then
        state.crankStart = nil
        state.retryAt = 0
        controls.starter = false
        session.throttleWanted = throttleFor(session, state)
        return
    end

    session.throttleWanted = 0

    if now < state.retryAt then
        controls.starter = false
        return
    end

    state.crankStart = state.crankStart or now

    if now - state.crankStart > CRANK_TIMEOUT then
        controls.starter = false
        state.crankStart = nil
        state.retryAt = now + CRANK_COOLDOWN
    else
        controls.starter = true
    end
end

local function startAutoRev()
    if originalUpdate then return end

    local original = EngineSession.update
    originalUpdate = original
    tickConnection = tickEvent.OnClientEvent:Connect(onTick)

    EngineSession.update = function(session, dt)
        if session.M then
            drive(session)
        end
        return original(session, dt)
    end
end

local function stopAutoRev()
    if not originalUpdate then return end

    EngineSession.update = originalUpdate
    originalUpdate = nil

    tickConnection:Disconnect()
    tickConnection = nil
    damagedUntil = 0

    for session in pairs(states) do
        session.c.starter = false
        session.throttleWanted = 0
    end
    table.clear(states)
end

-- =====================================================================
-- AUTO RACE (career rivals)
-- =====================================================================
local RunService = game:GetService("RunService")
local Race = require(engineSim:WaitForChild("Race"))
local RaceSim = require(engineSim:WaitForChild("RaceSim"))
local Career = require(engineSim:WaitForChild("Career"))
local Preview = require(engineSim:WaitForChild("Preview"))
local CarShop = require(engineSim:WaitForChild("CarShop"))
local raceRemote = ReplicatedStorage:WaitForChild("CrankNet"):WaitForChild("Race")

local SHIFT_AT = 0.96     -- game counts >= 0.94 of the best point as PERFECT
local RACE_DEBOUNCE = 4
local RACE_TIMEOUT = 120
local MAX_FAILS = 3

local WATCH_INTERVAL = 3    -- jeda cek upgrade selama blocked
local PREVIEW_TIMEOUT = 10
local EPSILON = 0.5         -- abaikan selisih float HP/NM

local raceEnabled = false
local raceToken = 0
local knownBeat = 0       -- rival tertinggi yang udah dikalahin
local usedRematch = {}
local raceBlocked = false
local lastFailedPower = nil -- { rival, hp, nm, car }
local startedRev = false    -- Auto Rev dinyalain sama Auto Race
local inRace, engineBusy = false, false -- lock antara Auto Race dan Auto Buy Engine

local function notify(text, duration)
    if hooks.notify then pcall(hooks.notify, text, duration or 4) end
end

local function rivalLabel(index)
    local rival = Career.RIVALS[index]
    return rival and "#" .. tostring(index) .. " (" .. tostring(rival.name) .. ")" or "#" .. tostring(index)
end

-- the game's private "current race" table (tap, live sim, server result)
local function findRun()
    for _, value in pairs(debug.getupvalues(Race.play)) do
        if type(value) == "table" and rawget(value, "front") and rawget(value, "back") then
            return value
        end
    end
    return nil
end

local function shouldTap(live)
    local gear = live.gear
    if gear == 0 then return true end -- launch on green

    local car = live.car
    if car.jet or gear >= RaceSim.top(car) then return false end
    return live.v / car.k[gear] >= car.best[gear] * SHIFT_AT
end

-- interface internal game: state() = data player (engine, career, coins)
local function findLab()
    for _, value in pairs(debug.getupvalues(Race.play)) do
        if type(value) == "table" and type(rawget(value, "state")) == "function"
            and type(rawget(value, "open")) == "function" then
            return value
        end
    end
    return nil
end

-- belum tamat: rival berikutnya. Tamat: rival tertinggi yang rematch-nya masih ada
local function pickRival(career)
    local beat = math.max(career.beat or 0, knownBeat)
    if beat < Career.COUNT then return beat + 1 end

    for index = Career.COUNT, 1, -1 do
        if not usedRematch[index] and Career.rematchLeft(career, index) then
            return index
        end
    end
    return nil
end

local function findCloseButton(root)
    for _, item in ipairs(root:GetDescendants()) do
        if (item:IsA("TextButton") or item:IsA("TextLabel")) and item.Text:lower() == "close" then
            return item:IsA("GuiButton") and item or item:FindFirstAncestorWhichIsA("GuiButton")
        end
    end
    return nil
end

local function pressButton(button)
    if firesignal then
        pcall(firesignal, button.Activated)
        return
    end
    pcall(function()
        for _, connection in ipairs(getconnections(button.Activated)) do
            connection:Fire()
        end
    end)
end

-- close 1: layar hasil (game lalu buka menu Career). close 2: menu itu, balik ke garasi
local function closeRaceScreens(run)
    local front, back = run.front, run.back

    -- layar hasil baru muncul ~0.8 detik setelah run.res ada
    local button = nil
    local deadline = os.clock() + 8
    while front.Parent and os.clock() < deadline do
        button = findCloseButton(front)
        if button then break end
        task.wait(0.2)
    end

    if button then
        task.wait(0.4)
        pressButton(button)
        task.wait(0.4)
    end
    if front.Parent then -- tombol gagal: buang layarnya langsung
        front:Destroy()
        back:Destroy()
    end

    local lab = findLab()
    if lab and lab.shown() then
        pcall(lab.close)
        task.wait(0.4)
    end
end

-- HP/NM sama persis kayak yang ditampilin game (Preview), plus total level part mobil
local function readPower(state)
    local engine = state.engines and state.engines[state.engine]
    if not engine then return nil end

    local done, late = false, nil
    local stats = Preview.get(state.engine, Preview.of(engine), function(result)
        done, late = true, result
    end)
    if not stats then
        local deadline = os.clock() + PREVIEW_TIMEOUT
        while not done and os.clock() < deadline do
            task.wait(0.1)
        end
        stats = late
    end
    if not (stats and stats.hp) then return nil end

    local car = CarShop.clean(state.car)
    local carLevel = 0
    for _, slot in ipairs(CarShop.SLOTS) do
        carLevel += car[slot.id] or 0
    end
    return { hp = stats.hp, nm = stats.nm or 0, car = carLevel }
end

local function isStronger(power, old)
    if power.car < old.car then return false end
    if power.hp > old.hp + EPSILON then return true end
    return power.hp >= old.hp - EPSILON
        and (power.nm > old.nm + EPSILON or power.car > old.car)
end

-- return "upgrade" | "reset" | nil
local function checkUpgrade()
    local lab = findLab()
    local state = lab and lab.state()
    if not (state and state.career) then return nil end

    -- New Garage: progress mundur, flag lama nggak berlaku
    if (state.career.beat or 0) + 1 < lastFailedPower.rival then
        knownBeat = 0
        table.clear(usedRematch)
        return "reset"
    end

    local power = readPower(state)
    return power and isStronger(power, lastFailedPower) and "upgrade" or nil
end

-- return: success, message, signal ("done" | "blocked" | nil)
local function raceOnce(token)
    local lab = findLab()
    local state = lab and lab.state()
    local career = state and state.career
    if not career then return false, "Game state not found" end

    local target = pickRival(career)
    if not target then
        return true, "[Auto Race] All rivals beaten and no rematches left. Stopping.", "done"
    end

    local power = readPower(state)
    if token ~= raceToken then return false end
    if not power then return false, "Engine stats not ready" end

    notify("[Auto Race] Racing Rival " .. tostring(rivalLabel(target)) .. " with " .. tostring(math.floor(power.hp)) .. " HP")
    local response = raceRemote:InvokeServer("career", target, state.engine, Race.mem.track)
    if token ~= raceToken then return false end
    if type(response) ~= "table" or not response.ok then
        return false, (type(response) == "table" and response.err) or "No answer from server"
    end

    local info = response.info
    Race.play(info)

    local run = findRun()
    if not (run and run.tap and run.live) then
        return false, "Race controller not found"
    end

    local tappedGear, tappedAt = -1, 0
    local deadline = os.clock() + RACE_TIMEOUT

    while token == raceToken and not run.res do
        if not run.front.Parent or os.clock() > deadline then
            return false, "Race closed or timed out"
        end

        local live = run.live
        if workspace:GetServerTimeNow() >= info.go and live.time == math.huge and shouldTap(live) then
            -- one tap per gear, retry only if the shift did not register
            if live.gear ~= tappedGear or os.clock() - tappedAt > 0.25 then
                tappedGear, tappedAt = live.gear, os.clock()
                run.tap("up")
            end
        end
        RunService.Heartbeat:Wait()
    end

    local result = run.res
    if not result then return false end
    if not result.ok then
        return false, result.err or "Race was not counted"
    end

    if token ~= raceToken then return false end

    if result.result ~= "win" then
        power.rival = target
        raceBlocked, lastFailedPower = true, power
        notify("[Auto Race] Race Flagged! Waiting for a stronger part or engine upgrade to beat Rival " .. tostring(rivalLabel(target)) .. ". Switching to Auto Rev...", 8)
        closeRaceScreens(run)
        return true, nil, "blocked"
    end

    knownBeat = math.max(knownBeat, tonumber(result.beat) or target)
    if not result.first then usedRematch[target] = true end
    return true, "[Auto Race] Victory over Rival " .. tostring(rivalLabel(target)) .. "! +" .. tostring(result.coins or 0) .. " coins"
end

local function enterGarage()
    startedRev = originalUpdate == nil
    startAutoRev()
    if hooks.revState then pcall(hooks.revState, true) end
end

local function leaveGarage()
    if not startedRev then return end
    startedRev = false
    stopAutoRev()
    if hooks.revState then pcall(hooks.revState, false) end
end

-- matiin Auto Race manual juga nge-reset flag (buat paksa retry)
local function stopRace()
    raceEnabled = false
    raceToken += 1
    raceBlocked, lastFailedPower = false, nil
    leaveGarage()
end

local function startRace()
    if raceEnabled then return end

    raceEnabled = true
    raceToken += 1
    local token = raceToken
    knownBeat = 0
    table.clear(usedRematch)

    -- satu loop doang: balapan dan watcher nggak pernah jalan barengan
    task.spawn(function()
        local fails = 0
        while token == raceToken do
            if raceBlocked then
                local ran, ready = pcall(checkUpgrade)
                if token ~= raceToken then return end
                if ran and ready then
                    local rival = lastFailedPower.rival
                    raceBlocked, lastFailedPower = false, nil
                    leaveGarage()
                    if ready == "reset" then
                        notify("[Auto Race] New Garage detected. Flag cleared, restarting the career ladder...", 6)
                    else
                        notify("[Auto Race] Stronger setup detected! Flag cleared, resuming the race against Rival " .. tostring(rivalLabel(rival)) .. "...", 6)
                    end
                    task.wait(1)
                else
                    task.wait(WATCH_INTERVAL)
                end
                continue
            end

            if engineBusy then
                task.wait(0.5)
                continue
            end

            inRace = true
            local ran, success, message, signal = pcall(raceOnce, token)
            inRace = false
            if token ~= raceToken then return end
            if not ran then
                success, message = false, "Error: " .. tostring(success)
            end

            fails = success and 0 or fails + 1
            if signal ~= "blocked" then
                notify(message or "[Auto Race] Race failed")
            end

            if signal == "done" then
                stopRace()
                if hooks.raceOff then pcall(hooks.raceOff) end
                return
            elseif signal == "blocked" then
                enterGarage()
            elseif fails >= MAX_FAILS then
                notify("[Auto Race] Paused after repeated failures. Toggle it on again to retry.")
                stopRace()
                if hooks.raceOff then pcall(hooks.raceOff) end
                return
            end
            task.wait(RACE_DEBOUNCE)
        end
    end)
end

-- =====================================================================
-- ENGINES (auto buy & equip)
-- =====================================================================
local CrankData = require(engineSim:WaitForChild("CrankData"))

local ENGINE_INTERVAL = 2
local ENGINE_FAIL_DELAY = 10

local TABS = { "4-Stroke", "2-Stroke", "Diesel", "Jet" } -- sama kayak tab di game

local selectedTabs = {}
for _, tab in ipairs(TABS) do selectedTabs[tab] = true end

local engineToken = 0
local shopLab = nil
local SCAN_COOLDOWN = 15 -- jeda antar getgc kalau Shop belum ketemu
local nextScanAt = 0

local function tabOf(def)
    if def.id:find("^turbo") then return "Jet" end
    if def.id:find("^two") then return "2-Stroke" end
    if def.diesel then return "Diesel" end
    return "4-Stroke"
end

-- interface Shop game (punya act/state/toast). getgc berat, jadi di-cache
local function findShopLab()
    if shopLab then return shopLab end
    if os.clock() < nextScanAt then return nil end
    nextScanAt = os.clock() + SCAN_COOLDOWN
    for _, value in ipairs(getgc(true)) do
        if type(value) == "table" and type(rawget(value, "act")) == "function"
            and type(rawget(value, "state")) == "function"
            and type(rawget(value, "toast")) == "function" then
            shopLab = value
            break
        end
    end
    return shopLab
end

-- CrankData.ENGINES urut termurah -> termahal, jadi index terbesar = terbaik.
-- return: engine terbaik yang dimiliki, engine lebih bagus yang kebeli
local function pickEngines(state)
    local bestOwned, upgrade = nil, nil
    for _, def in ipairs(CrankData.ENGINES) do
        if selectedTabs[tabOf(def)] then
            if state.owned[def.id] then
                bestOwned, upgrade = def, nil
            elseif state.coins >= def.price then
                upgrade = def
            end
        end
    end
    return bestOwned, upgrade
end

-- return false kalau server nolak / nggak jawab
local function engineStep()
    local lab = findShopLab()
    local state = lab and lab.state()
    if not (state and state.owned) then return false end

    local target, upgrade = pickEngines(state)
    if upgrade then
        local response = lab.act("buyEngine", upgrade.id)
        if not (response and response.ok) then return false end
        notify("[Engines] Bought " .. tostring(upgrade.name))
        target = upgrade
        state = lab.state()
    end

    if not target or state.engine == target.id then return true end

    local response = lab.act("select", target.id)
    if not (response and response.ok) then return false end
    notify("[Engines] Equipped " .. tostring(target.name))
    return true
end

local function stopAutoBuy()
    engineToken += 1
end

local function startAutoBuy()
    engineToken += 1
    local token = engineToken

    task.spawn(function()
        while token == engineToken do
            local delayTime = ENGINE_INTERVAL
            if not inRace and not engineBusy then
                engineBusy = true
                local ran, success = pcall(engineStep)
                engineBusy = false
                if not (ran and success) then delayTime = ENGINE_FAIL_DELAY end
            end
            task.wait(delayTime)
        end
    end)
end

-- =====================================================================
-- DAILY (auto claim)
-- =====================================================================
local Daily = require(engineSim:WaitForChild("Daily"))

local CLAIM_INTERVAL = 10
local claimToken = 0

local function isGroupMember()
    local player = game:GetService("Players").LocalPlayer
    local ok2, member = pcall(player.IsInGroup, player, Daily.GROUP_ID)
    return ok2 and member
end

local function claimStep(token, flags)
    local lab = findShopLab()
    if not lab then return end

    lab.act("get") -- progres mission baru ke-update kalau di-poll
    if token ~= claimToken then return end

    local state = lab.state()
    if not (state and state.daily and state.today) then return end

    local ids = { "login" }
    for _, mission in ipairs(Daily.MISSIONS) do
        table.insert(ids, mission.id)
    end

    for _, id in ipairs(ids) do
        if token ~= claimToken then return end
        state = lab.state()
        if Daily.can(state.daily, id, state.today) then
            local response = lab.act("daily", id)
            if response and response.ok then
                notify("[Daily] Claimed " .. tostring(Daily.BY[id] and Daily.BY[id].text or "Daily reward"))
            end
            task.wait(1)
        end
    end

    -- reward community: cuma kalau udah join, dicoba sekali aja
    if not flags.groupTried and not (state.extra and state.extra.group) and isGroupMember() then
        flags.groupTried = true
        lab.act("group")
    end
end

local function stopAutoClaim()
    claimToken += 1
end

local function startAutoClaim()
    claimToken += 1
    local token = claimToken
    local flags = { groupTried = false }

    task.spawn(function()
        while token == claimToken do
            pcall(claimStep, token, flags)
            task.wait(CLAIM_INTERVAL)
        end
    end)
end

-- =====================================================================
-- SMART AUTO TUNE (pakai simulator bawaan game)
-- =====================================================================
local EngineCore = require(engineSim:WaitForChild("EngineCore"))

local SAFE_KNOCK = 0.95     -- 1.0 = batas knock game
local TUNE_SLICE = 0.006    -- detik komputasi per frame
local TUNE_MAX_EVALS = 60
local TUNE_MOVES = { -- boost, timing, mix (diagonal biar bisa jalan di tepi knock)
    { 1, 0, 0 }, { -1, 0, 0 }, { 0, 1, 0 }, { 0, -1, 0 }, { 0, 0, 1 }, { 0, 0, -1 },
    { 1, -1, 0 }, { -1, 1, 0 }, { 1, 0, -1 }, { -1, 0, 1 }, { 0, 1, -1 }, { 0, -1, 1 },
}

local tunePreset = "coins"
local tuneRun, autoTuneToken = 0, 0
local tuning = false
local lastTuned = nil

local function setTuneStatus(text)
    if hooks.tuneStatus then pcall(hooks.tuneStatus, text) end
end

local function currentSetup()
    local lab = findShopLab()
    local state = lab and lab.state()
    local engine = state and state.engines and state.engines[state.engine]
    if not engine then return nil end

    local save = Preview.of(engine)
    save.tune = {} -- signature cuma engine + part
    return lab, state.engine, engine, Preview.key(state.engine, save)
end

local function maxSafeRev(parts, fit)
    local def = CrankData.TUNE.rev
    local safe = CrankData.revSafe(parts, fit)
    local result = def.stock
    for i = 0, math.floor((def.max - def.min) / def.step + 0.5) do
        local rev = CrankData.tuneValue("rev", def.min + i * def.step)
        if CrankData.revRisk(safe, rev - 1) < 1e-9 then
            result = rev
        end
    end
    return result
end

local function isBetter(a, b)
    if not b then return true end
    local safeA, safeB = a.knock <= SAFE_KNOCK, b.knock <= SAFE_KNOCK
    if safeA ~= safeB then return safeA end
    if not safeA then return a.knock < b.knock end
    return a.value > b.value * (1 + 1e-9)
end

local function searchTune(id, engine, mode, cancelled)
    local parts, fit = engine.parts, engine.fit
    local cc = engine.cc or CrankData.midCc(id, parts.cylinder or 1)
    local current = CrankData.tuneClean(engine.tune)
    local hasTurbo = (CrankData.def(id, parts, cc, fit).turbo or 0) > 0
    local maxRev = maxSafeRev(parts, fit)
    local TUNE = CrankData.TUNE
    local cache, evals = {}, 0

    local function yield()
        RunService.Heartbeat:Wait()
    end

    local function evaluate(boost, timing, mix)
        local key = tostring(boost) .. "|" .. tostring(timing) .. "|" .. tostring(mix)
        if cache[key] then return cache[key] end
        if evals >= TUNE_MAX_EVALS or cancelled() then return nil end
        evals += 1
        setTuneStatus("Simulating combo " .. tostring(evals) .. " (max " .. tostring(TUNE_MAX_EVALS) .. ")...")

        local tune = table.clone(current)
        tune.boost, tune.timing, tune.mix = boost, timing, mix
        tune.cam, tune.rev = TUNE.cam.stock, maxRev

        local E, M = EngineSession.make(CrankData.def(id, parts, cc, fit, tune), TUNE_SLICE, yield, cancelled)
        if not E then return nil end

        local best = nil
        -- cam & rev nggak ngubah map, jadi murah dites di map yang sama
        local function try(cam, rev)
            if cancelled() then return end
            local copy = table.clone(E)
            copy.cam, copy.camLo, copy.camHi = cam, nil, nil
            copy.redline = copy.payRed * rev

            local dyno = EngineCore.dyno(copy, M)
            local coins = CrankData.rate(id, dyno.base, cc) * CrankData.revPay(copy.redline, copy.payRed)
            local candidate = {
                value = mode == "coins" and coins or dyno.hp + dyno.nm * 0.001,
                coins = coins, hp = dyno.hp, nm = dyno.nm, knock = dyno.knock,
                tune = table.clone(tune),
            }
            candidate.tune.cam, candidate.tune.rev = cam, rev
            if isBetter(candidate, best) then best = candidate end
            yield()
        end

        for i = 0, math.floor((maxRev - TUNE.rev.stock) / TUNE.rev.step + 0.5) do
            try(TUNE.cam.stock, CrankData.tuneValue("rev", TUNE.rev.stock + i * TUNE.rev.step))
        end
        if mode == "power" and best then
            local bestRev = best.tune.rev
            for cam = TUNE.cam.min, TUNE.cam.max, TUNE.cam.step do
                if cam ~= TUNE.cam.stock then try(cam, bestRev) end
            end
        end
        -- setelan sekarang ikut diadu, biar hasilnya nggak lebih jelek
        if boost == current.boost and timing == current.timing and mix == current.mix
            and current.rev <= maxRev then
            try(current.cam, current.rev)
        end

        if not cancelled() then cache[key] = best end
        return best
    end

    local stockBoost = TUNE.boost.stock
    local best = evaluate(hasTurbo and current.boost or stockBoost, current.timing, current.mix)
    local stock = evaluate(stockBoost, TUNE.timing.stock, TUNE.mix.stock)
    if stock and isBetter(stock, best) then best = stock end

    local improved = best ~= nil
    while improved and not cancelled() do
        improved = false
        for _, move in ipairs(TUNE_MOVES) do
            if move[1] == 0 or hasTurbo then
                local result = evaluate(
                    CrankData.tuneValue("boost", best.tune.boost + move[1] * TUNE.boost.step),
                    CrankData.tuneValue("timing", best.tune.timing + move[2] * TUNE.timing.step),
                    CrankData.tuneValue("mix", best.tune.mix + move[3] * TUNE.mix.step))
                if result and isBetter(result, best) then
                    best, improved = result, true
                end
            end
        end
    end
    return best
end

local function sameTune(a, b)
    for _, key in ipairs(CrankData.TUNE_ORDER) do
        if a[key] ~= b[key] then return false end
    end
    return true
end

local function tuneStep(token)
    local lab, id, engine, signature = currentSetup()
    if not lab then return false end
    local mode = tunePreset

    local function cancelled()
        return token ~= tuneRun or lab.state().engine ~= id
    end

    local best = searchTune(id, engine, mode, cancelled)
    if not best or cancelled() then return false end

    -- jangan save kalau part ganti di tengah simulasi
    local _, _, latest, latestSignature = currentSetup()
    if latestSignature ~= signature then return false end
    if best.knock > SAFE_KNOCK then
        setTuneStatus("No safe combination found, nothing saved")
        return false
    end

    if not sameTune(best.tune, CrankData.tuneClean(latest.tune)) then
        while (inRace or engineBusy) and not cancelled() do task.wait(0.5) end
        if cancelled() then return false end

        engineBusy = true
        local ran, response = pcall(lab.act, "tune", table.clone(best.tune), id)
        engineBusy = false
        if not (ran and response and response.ok) then return false end

        -- biar slider Tuning bench nggak nampilin setelan lama
        if lab.memory and lab.memory.tune then lab.memory.tune[id] = nil end
    end

    lastTuned = tostring(signature) .. "|" .. tostring(mode)
    local summary = string.format("%.1f hp, %.1f Nm, %.1f coins/s, knock %d%%",
        best.hp, best.nm, best.coins, math.floor(best.knock * 100 + 0.5))
    setTuneStatus("Saved: " .. tostring(summary))
    notify("[Auto Tune] " .. tostring(summary), 6)
    return true
end

local function runTune()
    if tuning then return false end
    tuning = true
    tuneRun += 1
    local ran, success = pcall(tuneStep, tuneRun)
    tuning = false
    if not ran then
        setTuneStatus("Error: " .. tostring(success))
    end
    return ran and success
end

local function stopAutoTune()
    autoTuneToken += 1
    tuneRun += 1 -- batalin simulasi yang lagi jalan
end

local function startAutoTune()
    autoTuneToken += 1
    local token = autoTuneToken

    task.spawn(function()
        while token == autoTuneToken do
            local delayTime = 3
            local ran, lab, _, _, signature = pcall(currentSetup)
            if ran and lab and not tuning and tostring(signature) .. "|" .. tostring(tunePreset) ~= lastTuned then
                if not runTune() then delayTime = 30 end
            end
            task.wait(delayTime)
        end
    end)
end

-- =====================================================================
-- API buat GUI
-- =====================================================================
local Logic = {
    hooks = hooks,
    startAutoRev = startAutoRev,
    stopAutoRev = stopAutoRev,
    startRace = startRace,
    stopRace = stopRace,
    startAutoBuy = startAutoBuy,
    stopAutoBuy = stopAutoBuy,
    startAutoClaim = startAutoClaim,
    stopAutoClaim = stopAutoClaim,
    startAutoTune = startAutoTune,
    stopAutoTune = stopAutoTune,
}

function Logic.setThrottle(value) throttle = value end
function Logic.setSmartThrottle(value) smartThrottle = value end
function Logic.setMaxRpmRatio(value) maxRpmRatio = value end
function Logic.setAutoRecover(value) autoRecover = value end
function Logic.setTunePreset(value) tunePreset = value end

function Logic.setEngineTabs(list)
    table.clear(selectedTabs)
    for _, tab in ipairs(list) do
        selectedTabs[tab] = true
    end
end

-- return false kalau tune lain masih jalan
function Logic.tuneNow()
    if tuning then return false end
    task.spawn(runTune)
    return true
end

-- buat dashboard: engineName, coins, rev, race
function Logic.getInfo()
    local info = { rev = originalUpdate ~= nil, race = raceEnabled }
    local lab = findLab()
    local state = lab and lab.state()
    if state and state.engine then
        local def = CrankData.ENGINE[state.engine]
        info.engineName = def and def.name or state.engine
        info.coins = state.coins or 0
    end
    return info
end

function Logic.unload()
    stopAutoBuy()
    stopAutoClaim()
    stopAutoTune()
    stopRace()
    stopAutoRev()
end

return Logic
