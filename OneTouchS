--[[
    One Touch Soccer — Full Auto Bot
    - Auto Serve (prioritas tertinggi, bypass reach-check)
    - Auto Kick (predictive timing + smart aim ke tile musuh terdekat yang masih hidup)
    - Auto Ability (fire duluan sebelum kick kalau AbilityReadyAt sudah lewat & tidak sedang Juggling, generik ngikut skill apapun yang di-equip)
    - Auto Ultimate (charge-based via Actions.Charge(), generik ngikut ult apapun yang di-equip) -- now gated by inReach
    - Auto Move/Guard Tile (kejar bola kalau landing di tile sendiri, balik ke tile kalau idle)
    - Emergency Dash (kalau bola rebound tembok balik ke tile sendiri -> speed boost + dash)
    - Post-Kick Recovery Teleport (kalau abis kick bola masih kedetect di tile sendiri, teleport ke bola biar bisa nendang ulang)
    - Ball ESP (Highlight orange tembus wall di Workspace.SoccerBall.Ball + info jarak & waktu landing)
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local RS = game:GetService("ReplicatedStorage")
local LP = Players.LocalPlayer

local SoccerClient = LP:WaitForChild("PlayerScripts"):WaitForChild("SoccerClient")
local ClientState = require(SoccerClient:WaitForChild("ClientState"))
local Actions = require(SoccerClient:WaitForChild("Actions"))
local Moves = require(RS.Shared.Moves)
local SoccerConfig = require(RS.Shared.SoccerConfig)
local BallFlight = require(RS.Shared.BallFlight)
local Tiles = require(RS.Shared.Tiles)

local AbilityRegistry = require(RS.Abilities.AbilityRegistry)
local BallSkinConfig = require(RS.Shared.BallSkinConfig)
local Ultimates = require(RS.Shared.Ultimates)
local SharedAbilities = require(RS.Shared.Abilities)

local RARITY_ORDER = { Common = 1, Rare = 2, Epic = 3, Legendary = 4 }

local LoadoutRemotes = RS.Remotes
local AbilityEquipRemote = LoadoutRemotes:WaitForChild("AbilityEquip")
local AbilityBuyRemote = LoadoutRemotes:WaitForChild("AbilityBuy")
local LoadoutEquipRemote = LoadoutRemotes.Loadout:WaitForChild("Equip")

local ULT_CHOICES = { "MeteorHeader", "ScorpionStrike", "CycloneVolley", "CurveMaestro", "JogaBonito" }

local LoadoutConfig = {
    BuyAbilities = false,
    EquipAbility = false,
    EquipBall = false,
    EquipUltimate = false,
    PreferredUltimate = "MeteorHeader",
}

local LoadoutStatus = {
    Abilities = "Idle",
    Ultimates = "Idle",
    Balls = "Idle",
}
local LoadoutStatusParagraph = {}

local function loadoutLog(key, msg)
    LoadoutStatus[key] = msg
    if LoadoutStatusParagraph[key] then
        pcall(function() LoadoutStatusParagraph[key]:SetDesc(msg) end)
    end
end

local function isAbilityOwned(id)
    return (id == "Juggle") or (LP:GetAttribute("Ability_" .. id) == true)
end

local function nextUnownedInLadder()
    for _, id in ipairs(SharedAbilities.Ladder) do
        if not isAbilityOwned(id) then
            return id
        end
    end
    return nil
end

local function buyAbilitiesLoop()
    while true do
        local nextId = nextUnownedInLadder()
        if not nextId then
            loadoutLog("Abilities", "Ladder fully owned, nothing left to buy.")
            break
        end
        local price = SharedAbilities.Price(nextId)
        local coins = LP:GetAttribute("Coins") or 0
        if not price then
            loadoutLog("Abilities", ("No price found for %s, stopped."):format(nextId))
            break
        end
        if coins < price then
            loadoutLog("Abilities", ("Need $%d for %s, have $%d."):format(price, nextId, coins))
            break
        end
        local ok, result = pcall(function()
            return AbilityBuyRemote:InvokeServer(nextId)
        end)
        if ok and type(result) == "table" and result.Ok == true then
            loadoutLog("Abilities", ("Bought %s for $%d"):format(nextId, price))
            task.wait(0.3)
        else
            local reason = (ok and type(result) == "table" and result.Reason) or tostring(result)
            loadoutLog("Abilities", ("FAILED to buy %s -- %s"):format(nextId, tostring(reason)))
            break
        end
    end
end

local function pickBestAbility()
    local best, bestRarity = nil, -1
    for _, def in ipairs(AbilityRegistry.List()) do
        if isAbilityOwned(def.Id) then
            local r = RARITY_ORDER[def.Rarity] or 0
            if r > bestRarity then
                bestRarity = r
                best = def
            end
        end
    end
    return best
end

local function equipBestAbility()
    local best = pickBestAbility()
    if not best then
        loadoutLog("Abilities", "Nothing owned?! (shouldn't happen)")
        return
    end
    if LP:GetAttribute("Ability") == best.Id then
        loadoutLog("Abilities", ("Already equipped best (%s, %s)"):format(best.Name, best.Rarity))
        return
    end
    local ok, result = pcall(function()
        return AbilityEquipRemote:InvokeServer(best.Id)
    end)
    if ok and type(result) == "table" and result.Ok == true then
        loadoutLog("Abilities", ("Equipped %s (%s)"):format(best.Name, best.Rarity))
    else
        local reason = (ok and type(result) == "table" and result.Reason) or tostring(result)
        loadoutLog("Abilities", ("FAILED to equip %s -- %s"):format(best.Name, tostring(reason)))
    end
end

local function pickBestBall()
    local best, bestRarity = nil, -1
    for _, item in ipairs(BallSkinConfig.List) do
        local owned = (item.Id == BallSkinConfig.Default) or (LP:GetAttribute("Ball_" .. item.Id) == true)
        if owned then
            local r = RARITY_ORDER[item.Rarity] or 0
            if r > bestRarity then
                bestRarity = r
                best = item
            end
        end
    end
    return best
end

local function equipBestBall()
    local best = pickBestBall()
    if not best then
        loadoutLog("Balls", "Nothing owned?!")
        return
    end
    if LP:GetAttribute("EquippedBall") == best.Id then
        loadoutLog("Balls", ("Already equipped best (%s, %s)"):format(best.Name, best.Rarity))
        return
    end
    local ok, result = pcall(function()
        return LoadoutEquipRemote:InvokeServer("Ball", best.Id)
    end)
    if ok and type(result) == "table" and result.Ok == true then
        loadoutLog("Balls", ("Equipped %s (%s)"):format(best.Name, best.Rarity))
    else
        local reason = (ok and type(result) == "table" and result.Reason) or tostring(result)
        loadoutLog("Balls", ("FAILED to equip %s -- %s"):format(best.Name, tostring(reason)))
    end
end

local function equipPreferredUltimate()
    local id = LoadoutConfig.PreferredUltimate
    local def = Ultimates.Get(id)
    if not def then
        loadoutLog("Ultimates", ("Unknown ultimate: %s"):format(tostring(id)))
        return
    end
    if LP:GetAttribute("Ult") == id then
        loadoutLog("Ultimates", ("Already equipped (%s)"):format(def.Label or id))
        return
    end
    local ok, result = pcall(function()
        return LoadoutEquipRemote:InvokeServer("Ultimate", id)
    end)
    if ok and type(result) == "table" and result.Ok == true then
        loadoutLog("Ultimates", ("Equipped %s"):format(def.Label or id))
    else
        local reason = (ok and type(result) == "table" and result.Reason) or tostring(result)
        loadoutLog("Ultimates", ("FAILED to equip %s -- %s"):format(id, tostring(reason)))
    end
end

_G.ONETOUCHSOCCER_RunAbilityBuy = buyAbilitiesLoop
_G.ONETOUCHSOCCER_RunAbilityEquip = equipBestAbility
_G.ONETOUCHSOCCER_RunBallEquip = equipBestBall
_G.ONETOUCHSOCCER_RunUltEquip = equipPreferredUltimate

-- ===== CONFIG =====
local CONFIG = {
    AutoServe = true,
    AutoKick = true,
    AutoAbility = true,
    AutoUltimate = true,
    AutoMove = true,
    AutoEmergencyDash = true,
    Quality = "Perfect", -- "Perfect" atau "Good"
    MoveRepathGap = 0.25,
    EmergencyMaxMult = 3,       -- cap speed multiplier biar gak absurd/exploit-looking
    EmergencyBoostDuration = 0.8, -- fallback duration kalau impact time gak kehitung
    BallESP = true,
    ESPColor = Color3.fromRGB(255, 140, 0), -- orange
    Debug = false,

    -- margin buat toleransi landing di garis tile sendiri (studs).
    -- positif = tile kita "melebar" sedikit, jadi landing yg nyerempet garis
    -- tetep kehitung punya kita duluan (menghindari misclassify ke musuh
    -- gara2 floating point pas bola jatuh persis di garis)
    OwnTileLandMargin = 1.0,

    -- abis kick, balik ke tengah tile sendiri (biar siap jaga kalau musuh serve maju)
    ReturnToCenterAfterKick = true,
    ReturnToCenterDelay = 0.15, -- jeda dikit abis kick sebelum mulai jalan balik, biar animasi kick kelar dulu

    -- "Legit" = jalan kaki natural (MoveTo + walk speed boost + Dash kalau kepepet, ngikut arah hadap).
    -- "Teleport" = langsung CFrame instan ke target, gak natural tapi gak pernah ketinggalan bola.
    MovementMode = "Legit",

    -- abis kick fire, cek lagi beberapa saat kemudian apakah bola masih kedetect
    -- di tile sendiri (gak nyampe tile musuh). Kalau iya, teleport instan
    -- ke posisi bola biar bisa langsung nendang ulang (gak nyangkut diem).
    PostKickRecoveryTeleport = true,
    PostKickRecoveryCheckDelay = 0.35, -- jeda abis kick sebelum cek posisi bola (biar animasi/replikasi kelar)
}

local PERFECT_GAP = SoccerConfig.Moves.PerfectGap
local GOOD_GAP     = SoccerConfig.Moves.GoodGap
-- function, bukan konstanta -- biar dropdown Quality di GUI efektif langsung (bukan cuma kebaca sekali di awal)
local function getKickThreshold()
    return (CONFIG.Quality == "Perfect") and PERFECT_GAP or GOOD_GAP
end

local lastKickAttempt = 0
local KICK_RETRY_GAP = 0.02
local lastUltAttempt = 0
local lastMoveAttempt = 0
local SLOW_CHECK_GAP = 0.1
local lastMoveTarget = nil

local baseWalkSpeed = nil
local speedBoostUntil = 0
local lastDashAttempt = 0
local DASH_RETRY_GAP = 0.5

local returnToCenterAt = 0 -- timestamp kapan boleh mulai jalan balik ke center abis kick
local pendingReturnToCenter = false

-- post-kick recovery teleport state
local pendingPostKickCheck = false
local postKickCheckAt = 0

-- ===== HELPERS: TILE LOGIC =====
local function getMyTiles()
    local myId = ClientState.LocalId
    local myTeam = ClientState.MyTeam()
    local mine = {}
    for _, part in ipairs(Tiles.Parts()) do
        local owner = part:GetAttribute("TileOwner")
        if owner == myId or (myTeam ~= nil and owner == myTeam) then
            table.insert(mine, part)
        end
    end
    return mine
end

local function getEnemyTiles()
    local myId = ClientState.LocalId
    local myTeam = ClientState.MyTeam()
    local round = ClientState.Round
    local aliveSet = {}

    if round and round.Roster then
        for _, entry in ipairs(round.Roster) do
            if entry.Alive then
                aliveSet[entry.Id] = true
            end
        end
    end

    local enemies = {}
    for _, part in ipairs(Tiles.Parts()) do
        local owner = part:GetAttribute("TileOwner")
        local state = part:GetAttribute("TileState")
        local isMine = (owner == myId) or (myTeam ~= nil and owner == myTeam)
        local isActive = (state == "Active" or state == "Assigned" or state == "Warning")
        local ownerAlive = owner ~= nil and aliveSet[owner] == true

        if not isMine and isActive and ownerAlive then
            table.insert(enemies, part)
        end
    end
    return enemies
end

local function pickNearestEnemyTile(fromPos)
    local enemies = getEnemyTiles()
    local best, bestDist = nil, math.huge
    for _, part in ipairs(enemies) do
        local d = (part.Position - fromPos).Magnitude
        if d < bestDist then
            bestDist = d
            best = part
        end
    end
    return best
end

-- ===== ESP SETUP =====
local ballPart = workspace:FindFirstChild("SoccerBall") and workspace.SoccerBall:FindFirstChild("Ball")
local espGui = nil
local espDistLabel = nil
local espTimeLabel = nil
local lastEspCheck = 0
local ESP_CHECK_GAP = 0.5 -- interval cek apakah ballPart masih valid / perlu re-attach

local function resolveBallPart()
    local folder = workspace:FindFirstChild("SoccerBall")
    return folder and folder:FindFirstChild("Ball")
end

local function setupBallESP()
    if not ballPart or not CONFIG.BallESP then
        return
    end

    -- Highlight: ngasih efek "xray" tembus wall/player (DepthMode AlwaysOnTop)
    local existingHighlight = ballPart:FindFirstChild("ESP_Highlight")
    if not existingHighlight then
        local highlight = Instance.new("Highlight")
        highlight.Name = "ESP_Highlight"
        highlight.FillColor = CONFIG.ESPColor
        highlight.OutlineColor = CONFIG.ESPColor
        highlight.FillTransparency = 0.5
        highlight.OutlineTransparency = 0
        highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
        highlight.Parent = ballPart
    end

    -- BillboardGui buat info jarak + waktu landing
    local existingGui = ballPart:FindFirstChild("ESP_Info")
    if existingGui then
        existingGui:Destroy()
    end

    espGui = Instance.new("BillboardGui")
    espGui.Name = "ESP_Info"
    espGui.Size = UDim2.new(0, 160, 0, 50)
    espGui.StudsOffset = Vector3.new(0, 2, 0)
    espGui.AlwaysOnTop = true
    espGui.Parent = ballPart

    local container = Instance.new("Frame")
    container.Size = UDim2.fromScale(1, 1)
    container.BackgroundTransparency = 1
    container.Parent = espGui

    espDistLabel = Instance.new("TextLabel")
    espDistLabel.Size = UDim2.new(1, 0, 0.5, 0)
    espDistLabel.Position = UDim2.new(0, 0, 0, 0)
    espDistLabel.BackgroundTransparency = 1
    espDistLabel.TextColor3 = CONFIG.ESPColor
    espDistLabel.TextStrokeTransparency = 0
    espDistLabel.TextScaled = true
    espDistLabel.Font = Enum.Font.GothamBold
    espDistLabel.Text = "-- studs"
    espDistLabel.Parent = container

    espTimeLabel = Instance.new("TextLabel")
    espTimeLabel.Size = UDim2.new(1, 0, 0.5, 0)
    espTimeLabel.Position = UDim2.new(0, 0, 0.5, 0)
    espTimeLabel.BackgroundTransparency = 1
    espTimeLabel.TextColor3 = CONFIG.ESPColor
    espTimeLabel.TextStrokeTransparency = 0
    espTimeLabel.TextScaled = true
    espTimeLabel.Font = Enum.Font.GothamBold
    espTimeLabel.Text = "landing: --s"
    espTimeLabel.Parent = container
end

setupBallESP()

-- ===== MAIN LOOP =====
local mainLoopConn -- di-assign di bawah, disimpan biar bisa di-Disconnect() pas unload
mainLoopConn = RunService.Heartbeat:Connect(function()
    if not ClientState.Playing() then
        return
    end

    local now = os.clock()
    local char = LP.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local humanoid = char and char:FindFirstChildOfClass("Humanoid")

    if humanoid and not baseWalkSpeed then
        baseWalkSpeed = humanoid.WalkSpeed
    end

    -- ================= BALL ESP RE-ATTACH WATCHER =================
    -- bola bisa di-destroy/recreate tiap round baru (serve ulang dsb), jadi
    -- ballPart yang di-capture sekali di awal script bisa jadi stale/invalid.
    -- cek berkala & re-attach Highlight + GUI ke part yang aktif sekarang.
    if CONFIG.BallESP and now - lastEspCheck >= ESP_CHECK_GAP then
        lastEspCheck = now
        local freshBall = resolveBallPart()
        if freshBall and freshBall ~= ballPart then
            ballPart = freshBall
            setupBallESP()
        elseif ballPart and not ballPart.Parent then
            -- part lama destroyed tapi belum ketemu gantinya
            ballPart = resolveBallPart()
            if ballPart then
                setupBallESP()
            end
        end
    end

    -- ================= AUTO SERVE (prioritas tertinggi, bypass reach-check) =================
    if CONFIG.AutoServe then
        local okServing, isServing = pcall(Actions.Serving)
        if okServing and isServing then
            if now - lastKickAttempt >= KICK_RETRY_GAP then
                lastKickAttempt = now
                pcall(Actions.Kick)
                if CONFIG.Debug then
                    warn("[Bot][Serve] FIRED")
                end
            end
            return -- skip semua logic lain selama masih fase serve
        end
    end

    -- ================= AUTO ABILITY (fire duluan kalau ready, SEBELUM kick) =================
    local abilityFiredThisFrame = false
    if CONFIG.AutoAbility then
        local abilityReadyAt = Actions.AbilityReadyAt or 0
        local isAbilityReady = now >= abilityReadyAt
        local okJuggling, isJuggling = pcall(Actions.Juggling)
        local safeToUseAbility = isAbilityReady and not (okJuggling and isJuggling)

        if safeToUseAbility then
            local okReadA, moveA, inReachA = pcall(Actions.Reading)
            if okReadA and moveA and inReachA then
                pcall(Actions.Ability)
                abilityFiredThisFrame = true
                if CONFIG.Debug then
                    warn("[Bot][Ability] FIRED (ready, not juggling, in reach)")
                end
            end
        end
    end

    -- ================= AUTO KICK (predictive timing + smart aim) =================
    if CONFIG.AutoKick and not abilityFiredThisFrame then
        local okRead, move, inReach = pcall(Actions.Reading)
        if okRead and move and inReach then
            local plan = ClientState.Plan
            if root and plan then
                local function ballAt(t)
                    return BallFlight.Sample(plan, t)
                end
                local gameNow = ClientState.Now()

                -- set aim ke tile musuh terdekat SEBELUM hitung Strike (aim mempengaruhi Strike)
                local enemyTile = pickNearestEnemyTile(root.Position)
                if enemyTile then
                    local dir = enemyTile.Position - root.Position
                    Actions.AimOverride = Vector3.new(dir.X, 0, dir.Z)
                else
                    Actions.AimOverride = nil
                end

                local okCT, contactTime = pcall(Moves.ContactTime, move, root.Position.Y, ballAt, gameNow)
                if okCT then
                    -- Reading() ulang biar aim yang baru dipakai di Strike()
                    local okRead2, move2, inReach2, _, aim2 = pcall(Actions.Reading)
                    if okRead2 and inReach2 then
                        local okStrike, strikeData = pcall(Moves.Strike, move2, root.CFrame, ballAt(contactTime), aim2)
                        if okStrike and strikeData then
                            local gap = strikeData.Gap
                            local kickThreshold = getKickThreshold()
                            if CONFIG.Debug then
                                warn(string.format("[Bot][Kick] gap=%.3f threshold=%.2f", gap, kickThreshold))
                            end
                            if gap <= kickThreshold then
                                if now - lastKickAttempt >= KICK_RETRY_GAP then
                                    lastKickAttempt = now
                                    pcall(Actions.Kick)
                                    Actions.AimOverride = nil -- reset abis kick, biar gak nyangkut di gerakan biasa

                                    if CONFIG.ReturnToCenterAfterKick then
                                        pendingReturnToCenter = true
                                        returnToCenterAt = now + CONFIG.ReturnToCenterDelay
                                    end

                                    if CONFIG.PostKickRecoveryTeleport then
                                        pendingPostKickCheck = true
                                        postKickCheckAt = now + CONFIG.PostKickRecoveryCheckDelay
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- ================= AUTO MOVE / GUARD TILE + EMERGENCY DASH =================
    if CONFIG.AutoMove and humanoid and root
        and now - lastMoveAttempt >= CONFIG.MoveRepathGap then
        lastMoveAttempt = now

        local plan = ClientState.Plan
        local targetPos = nil
        local isEmergency = false
        local emergencyImpactTime = nil
        local pendingReturnToCenterTrigger = false

        local myTilesForReturn = nil -- cache biar gak panggil getMyTiles() dobel

        if plan then
            local okLand, landPos = pcall(BallFlight.NextLanding, plan, ClientState.Now())
            if okLand and landPos then
                local myTiles = getMyTiles()
                myTilesForReturn = myTiles
                local landingInMyTile = false
                for _, part in ipairs(myTiles) do
                    local state = part:GetAttribute("TileState")
                    -- margin positif: tile sendiri "melebar" dikit biar landing yg nyerempet
                    -- garis batas gak gampang misclassify jadi milik musuh (floating point edge-case)
                    if (state == "Active" or state == "Assigned" or state == "Warning")
                        and Tiles.Over(part, landPos, CONFIG.OwnTileLandMargin) then
                        landingInMyTile = true
                        break
                    end
                end

                if landingInMyTile then
                    targetPos = landPos

                    local okBounce, bounces, firstBounceAt = pcall(BallFlight.Rebounds, plan.Air)
                    if okBounce and type(bounces) == "number" and bounces > 0 then
                        isEmergency = true
                        -- firstBounceAt = waktu bounce pertama (timestamp absolut, Air.T0 + offset)
                        -- fallback ke T0+Dur (estimasi landing final) kalau firstBounceAt gak ada
                        emergencyImpactTime = firstBounceAt or (plan.Air.T0 + plan.Air.Dur)
                    end
                elseif #myTiles > 0 then
                    targetPos = myTiles[1].Position
                end
            end
        end

        if not myTilesForReturn then
            myTilesForReturn = getMyTiles()
        end

        -- RETURN-TO-CENTER: independen dari hasil landing check di atas. Sebelumnya logic ini
        -- cuma ke-trigger kalau landingInMyTile FALSE -- padahal abis kick, bola sering kali
        -- justru balik ngarah tile sendiri lagi (landingInMyTile true terus), jadi return-to-center
        -- gak pernah sempet jalan. Sekarang: selama gak ada emergency (urusan darurat beneran),
        -- return-to-center dicek duluan dan override targetPos ke center kalau delay udah lewat.
        if pendingReturnToCenter and now >= returnToCenterAt and not isEmergency then
            if #myTilesForReturn > 0 then
                targetPos = myTilesForReturn[1].Position
                pendingReturnToCenterTrigger = true
            end
        end

        -- begitu target ketentuan (apapun sumbernya), anggap return-to-center selesai
        -- supaya gak nge-stuck mencoba balik terus padahal udah ada target lain yg lebih prioritas
        if targetPos and pendingReturnToCenter and pendingReturnToCenterTrigger then
            pendingReturnToCenter = false
        end

        if targetPos then
            local dist = (Vector3.new(targetPos.X, root.Position.Y, targetPos.Z) - root.Position).Magnitude
            -- return-to-center butuh threshold lebih presisi (0.5 stud) dibanding ball-chase (2 studs),
            -- soalnya abis kick karakter biasanya udah "deket" center menurut threshold lama,
            -- padahal masih nyempil di tepi tile -- dengan threshold 2 studs itu, MoveTo gak pernah fire
            local isReturnToCenterMove = (not isEmergency) and pendingReturnToCenterTrigger
            local moveThreshold = isReturnToCenterMove and 0.5 or 2
            if dist > moveThreshold then
                if not lastMoveTarget or (lastMoveTarget - targetPos).Magnitude > 1.5 or isEmergency or isReturnToCenterMove then
                    lastMoveTarget = targetPos
                    local moveGoal = Vector3.new(targetPos.X, root.Position.Y, targetPos.Z)

                    if CONFIG.MovementMode == "Teleport" then
                        -- instan, skip semua logic walk/dash -- udah nyampe duluan
                        root.CFrame = CFrame.new(moveGoal)
                        if CONFIG.Debug then
                            warn(string.format("[Bot][Teleport] -> %.1f,%.1f,%.1f", moveGoal.X, moveGoal.Y, moveGoal.Z))
                        end
                    else
                        humanoid:MoveTo(moveGoal)
                    end

                    if CONFIG.MovementMode ~= "Teleport" and isEmergency then
                        local nowGame = ClientState.Now()
                        local impactAt = emergencyImpactTime or (nowGame + CONFIG.EmergencyBoostDuration)
                        local timeRemaining = math.max(impactAt - nowGame, 0.05) -- clamp biar gak div-by-zero/negatif
                        local requiredSpeed = baseWalkSpeed and (dist / timeRemaining) or 0
                        local rawMult = baseWalkSpeed and (requiredSpeed / baseWalkSpeed) or 1
                        local dynamicMult = math.clamp(rawMult, 1, CONFIG.EmergencyMaxMult)

                        -- dash cuma perlu kalau JALAN KAKI + speed boost aja GAK CUKUP buat sampe tepat waktu
                        -- (rawMult udah mentok/ngelewatin cap EmergencyMaxMult). Kalau rawMult masih di
                        -- bawah cap, artinya walk+boost biasa udah cukup -> skip dash, jangan maksa dash
                        -- tiap kali wall-rebound kedetect walau jaraknya deket.
                        local needsDash = rawMult >= CONFIG.EmergencyMaxMult

                        if baseWalkSpeed then
                            humanoid.WalkSpeed = baseWalkSpeed * dynamicMult
                            speedBoostUntil = now + math.min(timeRemaining, CONFIG.EmergencyBoostDuration)

                            if CONFIG.Debug then
                                warn(string.format("[Bot][EMERGENCY] dist=%.1f timeLeft=%.2f rawMult=%.2f needsDash=%s",
                                    dist, timeRemaining, rawMult, tostring(needsDash)))
                            end
                        end

                        if needsDash and CONFIG.AutoEmergencyDash then
                            -- paksa hadap ke arah target DULU sebelum dash fire,
                            -- soalnya dash kemungkinan ngikut arah hadap char (LookVector),
                            -- bukan ngikut MoveTo goal. Kalau gak di-face duluan, dash bisa
                            -- nembak ke arah lama (misal depan) padahal target ada di belakang.
                            local dirToTarget = moveGoal - root.Position
                            dirToTarget = Vector3.new(dirToTarget.X, 0, dirToTarget.Z)
                            if dirToTarget.Magnitude > 0.05 then
                                root.CFrame = CFrame.new(root.Position, root.Position + dirToTarget)
                            end

                            if now - lastDashAttempt >= DASH_RETRY_GAP then
                                lastDashAttempt = now
                                pcall(Actions.Dash)
                            end

                            if CONFIG.Debug then
                                warn("[Bot][EMERGENCY] walk+boost gak cukup -> dash!")
                            end
                        end
                    end
                end
            end
        end
    end

    -- reset speed boost setelah durasi habis
    if humanoid and baseWalkSpeed and now >= speedBoostUntil and humanoid.WalkSpeed ~= baseWalkSpeed then
        humanoid.WalkSpeed = baseWalkSpeed
    end

    -- ================= POST-KICK RECOVERY TELEPORT =================
    -- abis kick fire, cek lagi sesudah delay singkat: kalau bola ternyata masih
    -- kedetect di tile sendiri (gak nyampe ke tile musuh), teleport
    -- instan ke posisi bola biar bot langsung bisa nendang ulang -- bukan diem
    -- nunggu. Kick yang sukses (bola udah pindah ke tile musuh) tidak disentuh sama sekali.
    if CONFIG.PostKickRecoveryTeleport and pendingPostKickCheck and now >= postKickCheckAt then
        pendingPostKickCheck = false
        if root then
            local freshBall = resolveBallPart()
            if freshBall then
                local myTiles = getMyTiles()
                local ballStillMine = false
                for _, part in ipairs(myTiles) do
                    local state = part:GetAttribute("TileState")
                    if (state == "Active" or state == "Assigned" or state == "Warning")
                        and Tiles.Over(part, freshBall.Position, CONFIG.OwnTileLandMargin) then
                        ballStillMine = true
                        break
                    end
                end

                if ballStillMine then
                    root.CFrame = CFrame.new(freshBall.Position.X, root.Position.Y, freshBall.Position.Z)
                    if CONFIG.Debug then
                        warn("[Bot][PostKickRecovery] bola masih di tile sendiri -> teleport ke bola")
                    end
                end
            end
        end
    end

    -- ================= AUTO ULTIMATE (gated: hanya saat bola di reach) =================
    if CONFIG.AutoUltimate and now - lastUltAttempt >= SLOW_CHECK_GAP then
        local okRead, _, inReach = pcall(Actions.Reading)
        if okRead and inReach then
            local okCharge, charge = pcall(Actions.Charge)
            local ultMax = SoccerConfig.Ult and SoccerConfig.Ult.Max or 100
            if okCharge and type(charge) == "number" and charge >= ultMax then
                lastUltAttempt = now
                pcall(Actions.Ult)
            end
        end
    end

    -- ================= BALL ESP (jarak + waktu landing) =================
    if CONFIG.BallESP and ballPart and espDistLabel and espTimeLabel and root then
        local dist = (ballPart.Position - root.Position).Magnitude
        espDistLabel.Text = string.format("%.1f studs", dist)

        local plan = ClientState.Plan
        if plan and plan.Air then
            local nowGame = ClientState.Now()
            local landAt = plan.Air.T0 + plan.Air.Dur
            local timeLeft = landAt - nowGame
            if timeLeft > 0 then
                espTimeLabel.Text = string.format("landing: %.2fs", timeLeft)
            else
                espTimeLabel.Text = "landed"
            end
        else
            espTimeLabel.Text = "landing: --s"
        end
    end
end)

print(string.format("[Bot] One Touch Soccer — FULL AUTO (Serve+Kick+Move+Ability+Ult+EmergencyDash), quality=%s",
    CONFIG.Quality))

-- =====================================================================
-- GUI (WindUI)
-- =====================================================================
local HUB_NAME = "One Touch Soccer"
local VERSION  = "v1.0"
local YT_LINK  = "https://www.youtube.com/@RansbloxScript"
local WEB_LINK = "https://ransblox.net"

-- Re-execute safety: unload the previous instance first
if _G.ONETOUCHSOCCER_Unload then pcall(_G.ONETOUCHSOCCER_Unload) end

pcall(function() setclipboard(YT_LINK) end)

local okWin, WindUI = pcall(function()
    return loadstring(game:HttpGet("https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"))()
end)
if not okWin or not WindUI then return end

-- CONNECTION MANAGER (buat GUI-side signals aja; main loop Heartbeat udah connect sendiri di atas)
local Connections = {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end

-- picks the first icon name that really exists in WindUI's icon set
local function icon(...)
    for _, name in ipairs({ ... }) do
        local okI, found = pcall(WindUI.Creator.Icon, name)
        if okI and found then return name end
    end
    return "info"
end

WindUI:AddTheme({
    Name = "RansBlox",
    Accent = Color3.fromHex("#FF8200"),
    Background = Color3.fromHex("#0B0B0D"),
    BackgroundTransparency = 0.02,
    Text = Color3.fromHex("#F5F5F5"),
    Outline = Color3.fromHex("#27272A"),
    Placeholder = Color3.fromHex("#FFB066"),
    Button = Color3.fromHex("#EA6F00"),
    Icon = Color3.fromHex("#FF8200"),
    Hover = Color3.fromHex("#1F1F23"),
    WindowBackground = WindUI:Gradient({
        ["0"]   = { Color = Color3.fromHex("#1C1006"), Transparency = 0 },
        ["100"] = { Color = Color3.fromHex("#0B0B0D"), Transparency = 0 },
    }, { Rotation = 135 }),
    WindowShadow = Color3.fromHex("#000000"),
    WindowTopbarTitle = Color3.fromHex("#FFFFFF"),
    WindowTopbarAuthor = Color3.fromHex("#FF9F40"),
    WindowTopbarIcon = Color3.fromHex("#FF8200"),
    WindowTopbarButtonIcon = Color3.fromHex("#FF8200"),
    TabBackground = Color3.fromHex("#18181B"),
    TabTitle = Color3.fromHex("#F5F5F5"),
    TabIcon = Color3.fromHex("#FF8200"),
    ElementBackground = Color3.fromHex("#161618"),
    ElementTitle = Color3.fromHex("#F5F5F5"),
    ElementDesc = Color3.fromHex("#A8A29E"),
    ElementIcon = Color3.fromHex("#FF8200"),
    Toggle = Color3.fromHex("#FF8200"),
    ToggleBar = Color3.fromHex("#2A2A2E"),
    Slider = Color3.fromHex("#FF8200"),
    SliderThumb = Color3.fromHex("#FFFFFF"),
})

local Window = WindUI:CreateWindow({
    Title = HUB_NAME,
    Author = "Ransblox Scripts",
    Icon = "youtube",
    Theme = "RansBlox",
    NewElements = true,
    Folder = HUB_NAME, -- needed for ConfigManager (auto-save settings)
    Size = UDim2.fromOffset(560, 360),
    Radius = 20,
    ElementsRadius = 16,
    ShadowTransparency = 0.6,
    User = { Enabled = true },
    Topbar = { Height = 44, ButtonsType = "Mac" },
    HideSearchBar = false,
    OpenButton = {
        Title = HUB_NAME,
        CornerRadius = UDim.new(1, 0),
        StrokeThickness = 3,
        Enabled = true,
        Draggable = true,
        OnlyMobile = false,
        Scale = 0.5,
        Color = ColorSequence.new(Color3.fromHex("#FF9A1F"), Color3.fromHex("#FF6A00")),
    },
    ToggleKey = Enum.KeyCode.RightControl,
})

Window:Tag({ Title = VERSION, Icon = "youtube", Color = Color3.fromHex("#FF8200"), Border = true })
Window:Tag({ Title = "FREE", Icon = "badge-check", Color = Color3.fromHex("#22C55E"), Border = true })

local Tabs = {}
Tabs.Home     = Window:Tab({ Title = "Home",     Icon = icon("house", "home"),     IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Combat   = Window:Tab({ Title = "Combat",   Icon = icon("sword", "zap"),      IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Loadout  = Window:Tab({ Title = "Loadout",  Icon = icon("shopping-bag", "shirt"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Movement = Window:Tab({ Title = "Movement", Icon = icon("footprints", "move"),IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Visual   = Window:Tab({ Title = "Visual",   Icon = icon("eye"),               IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Misc     = Window:Tab({ Title = "Misc",     Icon = icon("info"),              IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })

local function section(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = false })
end

local function openSection(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = true })
end

local function pickValue(v)
    if type(v) == "table" then v = v.Title or v.Name or v[1] end
    return tostring(v)
end

local function copyLink(name, link)
    pcall(function() setclipboard(link) end)
    WindUI:Notify({ Title = name, Content = "Link copied to clipboard!", Icon = "check", Duration = 2 })
end

-- ===== HOME TAB =====
local AboutBox = openSection(Tabs.Home, "Ransblox Scripts", "user")
AboutBox:Paragraph({
    Title = "Welcome!",
    Desc = "I make Roblox script showcases on YouTube and run a free script hub. "
        .. "New scripts drop on the channel and the website, so subscribe to catch them first.",
})

local FreeBox = openSection(Tabs.Home, "100% Free Script", "shield-check")
FreeBox:Paragraph({
    Title = "This script is free",
    Desc = "No key system, no payments, no subscription. It was never sold and it never will be.",
})
FreeBox:Paragraph({
    Title = "Found a version with a key? It's a scam",
    Desc = "If someone is asking you for a key, money, or to complete tasks to use this script, "
        .. "you're looking at a fake copy. Don't pay, don't enter your info. "
        .. "Only trust the official links below.",
})

local LinkBox = openSection(Tabs.Home, "Official Links", "link")
local LinkGroup = LinkBox:Group()
LinkGroup:Button({
    Title = "YouTube", Desc = "Ransblox Scripts - subscribe for more scripts", Icon = "youtube",
    Color = "Red",
    Callback = function() copyLink("YouTube", YT_LINK) end,
})
LinkGroup:Button({
    Title = "Website", Desc = "ransblox.net - script hub & request page", Icon = "globe",
    Callback = function() copyLink("Website", WEB_LINK) end,
})

-- ===== COMBAT TAB =====
local CombatBox = section(Tabs.Combat, "Auto Combat", "sword")

CombatBox:Toggle({
    Title = "Auto Serve", Desc = "Auto-fires the serve, bypasses the reach-check",
    Value = CONFIG.AutoServe,
    Callback = function(v) CONFIG.AutoServe = v end,
})
CombatBox:Toggle({
    Title = "Auto Kick", Desc = "Predictive timing with smart aim toward the nearest alive enemy tile",
    Value = CONFIG.AutoKick,
    Callback = function(v) CONFIG.AutoKick = v end,
})
CombatBox:Toggle({
    Title = "Auto Ability", Desc = "Fires your equipped skill automatically when ready and not juggling",
    Value = CONFIG.AutoAbility,
    Callback = function(v) CONFIG.AutoAbility = v end,
})
CombatBox:Toggle({
    Title = "Auto Ultimate", Desc = "Fires your ultimate automatically once charge is full and the ball is in reach",
    Value = CONFIG.AutoUltimate,
    Callback = function(v) CONFIG.AutoUltimate = v end,
})
CombatBox:Dropdown({
    Title = "Kick Quality",
    Flag = "KickQuality",
    Desc = "Perfect = stricter timing window, Good = more forgiving",
    Values = { "Perfect", "Good" },
    Value = CONFIG.Quality,
    Callback = function(v)
        CONFIG.Quality = pickValue(v)
    end,
})

-- ===== LOADOUT TAB =====
local LAbilitiesBox = section(Tabs.Loadout, "Abilities", "sword")
LoadoutStatusParagraph.Abilities = LAbilitiesBox:Paragraph({
    Title = "Status", Desc = LoadoutStatus.Abilities,
})
LAbilitiesBox:Toggle({
    Title = "Auto Buy", Desc = "Buys the next ladder ability while you can afford it (buys repeatedly until coins run out)",
    Value = LoadoutConfig.BuyAbilities,
    Callback = function(v)
        LoadoutConfig.BuyAbilities = v
        if v then task.spawn(buyAbilitiesLoop) end
    end,
})
LAbilitiesBox:Toggle({
    Title = "Auto Equip Best", Desc = "Equips the highest-rarity ability you own",
    Value = LoadoutConfig.EquipAbility,
    Callback = function(v)
        LoadoutConfig.EquipAbility = v
        if v then task.spawn(equipBestAbility) end
    end,
})

local LUltimatesBox = section(Tabs.Loadout, "Ultimates", "flame")
LoadoutStatusParagraph.Ultimates = LUltimatesBox:Paragraph({
    Title = "Status", Desc = LoadoutStatus.Ultimates,
})
LUltimatesBox:Dropdown({
    Title = "Preferred Ultimate",
    Flag = "PreferredUltimate",
    Desc = "Which ultimate to equip when Auto Equip is on",
    Values = ULT_CHOICES,
    Value = LoadoutConfig.PreferredUltimate,
    Callback = function(v)
        LoadoutConfig.PreferredUltimate = pickValue(v)
        if LoadoutConfig.EquipUltimate then task.spawn(equipPreferredUltimate) end
    end,
})
LUltimatesBox:Toggle({
    Title = "Auto Equip", Desc = "Equips your preferred ultimate above",
    Value = LoadoutConfig.EquipUltimate,
    Callback = function(v)
        LoadoutConfig.EquipUltimate = v
        if v then task.spawn(equipPreferredUltimate) end
    end,
})

local LBallsBox = section(Tabs.Loadout, "Balls", "circle")
LoadoutStatusParagraph.Balls = LBallsBox:Paragraph({
    Title = "Status", Desc = LoadoutStatus.Balls,
})
LBallsBox:Toggle({
    Title = "Auto Equip Best", Desc = "Equips the highest-rarity ball skin you own",
    Value = LoadoutConfig.EquipBall,
    Callback = function(v)
        LoadoutConfig.EquipBall = v
        if v then task.spawn(equipBestBall) end
    end,
})

local LEffectsBox = section(Tabs.Loadout, "Effects", "sparkles")
LEffectsBox:Paragraph({
    Title = "Coming Soon", Desc = "Kill effect auto-equip isn't wired up yet.",
})

-- ===== MOVEMENT TAB =====
local MoveBox = section(Tabs.Movement, "Movement & Positioning", "footprints")

MoveBox:Toggle({
    Title = "Auto Guard Tile", Desc = "Chases the ball when it lands on your tile, returns to your tile when idle",
    Value = CONFIG.AutoMove,
    Callback = function(v) CONFIG.AutoMove = v end,
})
MoveBox:Toggle({
    Title = "Emergency Dash", Desc = "Dashes automatically when walking plus speed boost isn't enough to reach the ball in time",
    Value = CONFIG.AutoEmergencyDash,
    Callback = function(v) CONFIG.AutoEmergencyDash = v end,
})
MoveBox:Toggle({
    Title = "Return to Center", Desc = "Walks back to the center of your tile after kicking, ready to defend",
    Value = CONFIG.ReturnToCenterAfterKick,
    Callback = function(v) CONFIG.ReturnToCenterAfterKick = v end,
})
MoveBox:Toggle({
    Title = "Post-Kick Recovery Teleport",
    Desc = "If the ball is still stuck on your own tile right after you kick, instantly teleport to it so you can kick again instead of standing still",
    Value = CONFIG.PostKickRecoveryTeleport,
    Callback = function(v) CONFIG.PostKickRecoveryTeleport = v end,
})
MoveBox:Dropdown({
    Title = "Movement Mode",
    Flag = "MovementMode",
    Desc = "Legit = natural walking (MoveTo + Dash). Teleport = instant snap to position.",
    Values = { "Legit", "Teleport" },
    Value = CONFIG.MovementMode,
    Callback = function(v)
        CONFIG.MovementMode = pickValue(v)
    end,
})

-- ===== VISUAL TAB =====
local VisualBox = section(Tabs.Visual, "Ball ESP", "eye")

VisualBox:Toggle({
    Title = "Ball ESP", Desc = "Wallhack highlight plus live distance and landing-time info for the ball",
    Value = CONFIG.BallESP,
    Callback = function(v)
        CONFIG.BallESP = v
        if v then
            setupBallESP()
        else
            pcall(function()
                if ballPart then
                    local hl = ballPart:FindFirstChild("ESP_Highlight")
                    local gui = ballPart:FindFirstChild("ESP_Info")
                    if hl then hl:Destroy() end
                    if gui then gui:Destroy() end
                end
            end)
        end
    end,
})

-- ===== MISC TAB =====
local DebugBox = section(Tabs.Misc, "Debug", "bug")
DebugBox:Toggle({
    Title = "Debug Logs", Desc = "Prints detailed info to console (kick gap, emergency calc, etc.)",
    Value = CONFIG.Debug,
    Callback = function(v) CONFIG.Debug = v end,
})

local UIBox = section(Tabs.Misc, "Interface", "palette")
UIBox:Toggle({
    Title = "Glass Mode", Desc = "Makes the window slightly transparent",
    Value = false,
    Callback = function(v) Window:ToggleTransparency(v) end,
})
UIBox:Slider({
    Title = "UI Scale", Desc = "Lower it if the GUI is too big on mobile", Step = 0.05,
    Value = { Min = 0.7, Max = 1.2, Default = 1 },
    Callback = function(v) Window:SetUIScale(v) end,
})
UIBox:Keybind({
    Title = "Toggle GUI",
    Desc = "Key to show/hide the window",
    Value = "RightControl",
    Callback = function(key)
        local ok2, kc = pcall(function() return Enum.KeyCode[key] end)
        if ok2 and kc then Window:Toggle() end
    end,
})

-- ===== CONFIG SAVE/LOAD =====
local ConfigBox = section(Tabs.Misc, "Config", "save")
local ConfigStatusP = ConfigBox:Paragraph({
    Title = "Auto-save",
    Desc = "Dropdowns with a Flag are saved automatically whenever you change them, and loaded back next time you join.",
})

local ConfigGroup = ConfigBox:Group()
ConfigGroup:Button({
    Title = "Save Now", Desc = "Save your current settings", Icon = "save",
    Callback = function()
        if Window.CurrentConfig then
            local ok2 = pcall(function() Window.CurrentConfig:Save() end)
            if ok2 then
                WindUI:Notify({ Title = "Config", Content = "Settings saved!", Icon = "check", Duration = 2 })
                pcall(function() ConfigStatusP:SetDesc("Last saved just now.") end)
            else
                WindUI:Notify({ Title = "Config", Content = "Couldn't save settings.", Icon = "x", Duration = 3 })
            end
        end
    end,
})
ConfigGroup:Button({
    Title = "Load Saved", Desc = "Load your last saved settings", Icon = "upload",
    Callback = function()
        if Window.CurrentConfig then
            local ok2 = pcall(function() Window.CurrentConfig:Load() end)
            if ok2 then
                WindUI:Notify({ Title = "Config", Content = "Settings loaded!", Icon = "check", Duration = 2 })
            else
                WindUI:Notify({ Title = "Config", Content = "No saved settings found.", Icon = "x", Duration = 3 })
            end
        end
    end,
})

-- ===== UNLOAD =====
local function unload()
    if _G.ONETOUCHSOCCER_Unloaded == Window then return end
    _G.ONETOUCHSOCCER_Unloaded = Window
    if mainLoopConn then pcall(function() mainLoopConn:Disconnect() end) end
    for _, c in ipairs(Connections) do pcall(function() c:Disconnect() end) end
    pcall(function()
        if ballPart then
            local hl = ballPart:FindFirstChild("ESP_Highlight")
            local gui = ballPart:FindFirstChild("ESP_Info")
            if hl then hl:Destroy() end
            if gui then gui:Destroy() end
        end
    end)
    pcall(function() Window:Destroy() end)
    _G.ONETOUCHSOCCER_Unload = nil
end
_G.ONETOUCHSOCCER_Unload = unload

local DangerBox = section(Tabs.Misc, "Script", "power")
DangerBox:Button({
    Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x",
    Callback = unload,
})

Tabs.Misc:Paragraph({ Title = HUB_NAME, Desc = "Made by Ransblox Scripts • " .. VERSION })

-- auto-save: register the Flag'd dropdowns + autoload last saved values
if Window.Folder and Window.ConfigManager then
    Window.ConfigManager:CreateConfig("default", true)
end
