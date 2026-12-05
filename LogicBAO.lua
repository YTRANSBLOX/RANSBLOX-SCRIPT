-- ============================================================
-- BuildAnOffice_Core.lua
-- Logic module, NO UI. Di-host terpisah (GitHub raw / RANSBLOX CDN)
-- dan di-require lewat loadstring dari loader script.
--
-- Return value: function(WindUI) -> API table
-- WindUI dipass dari loader karena Core masih butuh WindUI:Notify()
-- buat notifikasi "not enough cash". Semua fungsi lain pure logic,
-- gak nyentuh GUI elements sama sekali.
-- ============================================================

return function(WindUI)

local Connections = {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end

local alive = true
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local LP = Players.LocalPlayer

local Office = RS:WaitForChild("Office")
local Jobs = require(Office:WaitForChild("Jobs"))
local Rolls = require(Office:WaitForChild("Rolls"))
local Store = require(Office:WaitForChild("Store"))
local Items = require(Office:WaitForChild("Items"))
local Grid = require(Office:WaitForChild("Grid"))
local RollRemote = Office:WaitForChild("Roll")
local HireRemote = Office:WaitForChild("HireWorker")
local PlaceWorker = Office:WaitForChild("PlaceWorker")
local BuyUpgrade = Office:WaitForChild("BuyUpgrade")
local BuyItem = Office:WaitForChild("BuyItem")
local PlaceItem = Office:WaitForChild("PlaceItem")
local Rebirths = require(Office:WaitForChild("Rebirths"))
local RebirthRemote = Office:WaitForChild("Rebirth")
local Printer = require(Office:WaitForChild("Printer"))
local Upgrades = require(Office:WaitForChild("Upgrades"))
local Growth = require(Office:WaitForChild("Growth"))
local OfficeLevels = require(Office:WaitForChild("OfficeLevels"))

local UPGRADE_KINDS = {
    ["Roll Luck"]      = "Luck",
    ["Worker Rolls"]   = "Platforms",
    ["Expand Office"]  = "Expand",
    ["Upgrade Office"] = "Office",
    ["Printer Speed"]  = "Printer",
}
local UPGRADE_NAMES = { "Roll Luck", "Worker Rolls", "Expand Office", "Upgrade Office", "Printer Speed" }

local RARITY_NAMES = {}
do
    local seen = {}
    for name, idx in pairs(Jobs.rarityIndex) do
        if not seen[name] then
            seen[name] = true
            table.insert(RARITY_NAMES, name)
        end
    end
    table.sort(RARITY_NAMES, function(a, b)
        return (Jobs.rarityIndex[a] or 0) < (Jobs.rarityIndex[b] or 0)
    end)
end

local CONFIG = {
    enabled = false,
    allowedRarities = {},
    rollDelay = 0.6,
    hireDelay = 0.2,

    placeEnabled = false,
    placeDelay = 0.15,
    placeLoopInterval = 1.0,

    officeFlowEnabled = false,
    officeFlowPauseAfterPaper = 1.0,
    officeFlowPauseAfterFeed  = 1.0,
    officeFlowPauseAfterCash  = 1.0,

    upgradeEnabled = false,
    allowedUpgrades = {},
    upgradeLoopInterval = 1.0,

    buyDeskEnabled = false,
    allowedDeskRarities = {},
    buyDecorEnabled = false,
    allowedDecorRarities = {},
    buyLoopInterval = 1.0,
    buyAttemptDelay = 0.3,

    placeDeskEnabled = false,
    allowedPlaceDeskRarities = {},
    placeDeskLoopInterval = 1.0,
    placeDeskAttemptDelay = 0.2,

    placeDecorEnabled = false,
    allowedPlaceDecorRarities = {},

    presentEnabled = false,
    presentLoopInterval = 1.5,

    rebirthEnabled = false,
}

local REBIRTH_POLL_INTERVAL = 2.0

local PAPER_PER_DESK_POLL     = 0.1
local PAPER_PER_DESK_MAX_WAIT = 1.0

local FEED_PRINTER_INTERVAL = 2.5

local CASH_POLL_INTERVAL = 0.25
local CASH_STABLE_TIME   = 2.0
local CASH_MAX_WAIT      = 20.0

for _, rName in ipairs(RARITY_NAMES) do
    CONFIG.allowedRarities[rName] = true
end

local function getMyPlot()
    local plotsFolder = workspace:FindFirstChild("Plots")
    if not plotsFolder then return nil end
    for _, plot in ipairs(plotsFolder:GetChildren()) do
        if plot:GetAttribute("OwnerId") == LP.UserId then
            return plot
        end
    end
    return nil
end

local function getRoller(plot)
    return plot:FindFirstChild("Roller")
end

local function teleportToCF(cf)
    local char = LP.Character
    if not char then return end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    if not hrp then return end

    -- Set CFrame doang kadang ke-override balik sama physics simulation
    -- (momentum/collision lama, state ragdoll) — PivotTo + reset velocity
    -- lebih tahan terhadap itu.
    local hum = char:FindFirstChildOfClass("Humanoid")
    if hum then
        pcall(function() hum:ChangeState(Enum.HumanoidStateType.GettingUp) end)
    end

    char:PivotTo(cf)
    hrp.AssemblyLinearVelocity = Vector3.zero
    hrp.AssemblyAngularVelocity = Vector3.zero
end

local function teleportNear(pivotCF, offset)
    -- Y=3 kekecilan: nabrak collision board/model & karakter keragdoll jatuh
    -- (kejadian nyata di board Worker Rolls dekat Roller). Y=10 aman di atas
    -- kebanyakan model plot.
    offset = offset or Vector3.new(0, 10, 5)
    teleportToCF(pivotCF * CFrame.new(offset))
end

local function teleportNearPos(pos, yOffset)
    teleportToCF(CFrame.new(pos + Vector3.new(0, yOffset or 5, 0)))
end

local function getPrinterFeedPos(plot)
    local printer = plot:FindFirstChild("Printer")
    if not printer then return nil end
    local collider = printer:FindFirstChild("Collider")
    if not collider then return nil end
    return collider.Position
end

local function getCash()
    local ls = LP:FindFirstChild("leaderstats")
    local cashVal = ls and ls:FindFirstChild("Cash")
    return cashVal and cashVal.Value or 0
end

local RebirthsVal = LP:WaitForChild("leaderstats"):WaitForChild("Rebirths")

local function getCashPadPos(plot)
    local printer = plot:FindFirstChild("Printer")
    if not printer then return nil end
    local cashPad = printer:FindFirstChild("CashPad")
    if not cashPad then return nil end
    local top = cashPad:FindFirstChild("Top")
    if not top then return nil end
    return top.Position + Vector3.new(0, top.Size.Y / 2 + 0.2, 0)
end

-- Auto Collect Present: present muncul global di workspace.Presents (confirmed via decomp PresentsClient),
-- tiap present model punya ProximityPrompt bernama "OpenPrompt" (dicari recursive).
-- Present milik orang lain promptnya di-disable oleh game, jadi cukup filter Enabled.
local function findOpenPresentPrompts()
    local prompts = {}
    local presentsFolder = workspace:FindFirstChild("Presents")
    if not presentsFolder then return prompts end
    for _, presentModel in ipairs(presentsFolder:GetChildren()) do
        local prompt = presentModel:FindFirstChild("OpenPrompt", true)
        if prompt and prompt:IsA("ProximityPrompt") and prompt.Enabled then
            table.insert(prompts, prompt)
        end
    end
    return prompts
end

local function getPromptPivotPos(prompt)
    local parent = prompt.Parent
    if not parent then return nil end
    if parent:IsA("BasePart") then
        return parent.Position
    end
    local ok, pivot = pcall(function() return parent:GetPivot() end)
    if ok then return pivot.Position end
    return nil
end

local setPresentStatus = function() end

local function collectPresent(prompt)
    local pos = getPromptPivotPos(prompt)
    if not pos then return false end
    teleportNearPos(pos, 3)
    task.wait(0.2)

    if typeof(fireproximityprompt) == "function" then
        local ok = pcall(fireproximityprompt, prompt)
        return ok
    end

    -- Fallback kalau executor tidak punya fireproximityprompt: simulasi hold manual.
    local ok = pcall(function()
        prompt:InputHoldBegin()
        task.wait(prompt.HoldDuration + 0.05)
        prompt:InputHoldEnd()
    end)
    return ok
end

local function autoCollectPresentLoop()
    setPresentStatus("Running...")
    while CONFIG.presentEnabled and alive do
        local prompts = findOpenPresentPrompts()
        if #prompts == 0 then
            setPresentStatus("Waiting for present...")
        else
            for _, prompt in ipairs(prompts) do
                if not (CONFIG.presentEnabled and alive) then break end
                setPresentStatus("Collecting present...")
                collectPresent(prompt)
                task.wait(0.3)
            end
        end
        task.wait(CONFIG.presentLoopInterval)
    end
    setPresentStatus("Stopped")
end

local function rarityNameOf(job)
    if not job then return nil end
    local r = Jobs.RARITIES[job.rarity]
    return r and r.name
end

local function waitForRevealDone(plot)
    local doneAt = Rolls.doneAt(plot)
    if not doneAt then return end
    local now = workspace:GetServerTimeNow()
    local remaining = doneAt - now
    if remaining > 0 then
        task.wait(remaining + 0.1)
    end
end

local function unequipHeldTool()
    local char = LP.Character
    if not char then return end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if hum then hum:UnequipTools() end
end

local function pullLever(plot, roller)
    teleportNear(roller:GetPivot(), Vector3.new(0, 10, 5))
    task.wait(0.2)
    return RollRemote:InvokeServer()
end

local robuxOnlySeen = {}

local function looksLikeRobuxMessage(msg)
    if type(msg) ~= "string" then return false end
    local lower = msg:lower()
    return lower:find("robux") ~= nil
end

local function hireSlot(plot, roller, slotIndex, jobName)
    local platform = Rolls.platform(roller, slotIndex)
    if platform then
        local pivotOk, pivot = pcall(function() return platform:GetPivot() end)
        if pivotOk then
            teleportNear(pivot, Vector3.new(0, 10, 3))
            task.wait(0.15)
        end
    end
    local success, message = HireRemote:InvokeServer(slotIndex)
    if success then
        task.wait(0.1)
        unequipHeldTool()
    elseif looksLikeRobuxMessage(message) and jobName then
        robuxOnlySeen[jobName] = true
    end
    return success, message
end

local setWorkerStatus = function() end

local function priceOfJobName(jobName)
    local job = jobName and Jobs.byName[jobName]
    return job and job.price or 0
end

-- Notif sekali per job name (cooldown), biar user ngeh ini "nunggu cash", bukan freeze/bug.
local WORKER_CASH_NOTIFY_COOLDOWN = 5.0
local workerCashNotifiedAt = {}

local function notifyWorkerNotEnoughCash(jobName, rName, price)
    local lastNotified = workerCashNotifiedAt[jobName] or 0
    if os.clock() - lastNotified >= WORKER_CASH_NOTIFY_COOLDOWN then
        workerCashNotifiedAt[jobName] = os.clock()
        local cash = getCash()
        pcall(function()
            WindUI:Notify({
                Title = "Not enough cash",
                Content = "Found a " .. rName .. " (" .. jobName .. "), need " .. price .. " cash (you have " .. cash .. "). Pausing rolls until you can afford it.",
                Icon = "circle-dollar-sign",
                Duration = 3,
            })
        end)
    end
end

-- Return value: "pause" kalau ada job match rarity tapi cash kurang (stop pull lever,
-- tunggu cash cukup lalu hire job INI juga, jangan roll baru dulu).
local function processRollResult(plot, roller)
    local jobsByIndex = Rolls.state(plot)
    local needCashPause = false

    for slotIndex, job in pairs(jobsByIndex) do
        if job then
            local rName = rarityNameOf(job)
            local jobName = job.name
            local price = priceOfJobName(jobName)

            if robuxOnlySeen[jobName] then
                setWorkerStatus("Skipping " .. (jobName or "?") .. " (Robux-only)")
            elseif rName and CONFIG.allowedRarities[rName] then
                if price > 0 and getCash() < price then
                    setWorkerStatus("Not enough cash for " .. (jobName or "?") .. " (" .. rName .. "), saving up...")
                    notifyWorkerNotEnoughCash(jobName or "?", rName, price)
                    needCashPause = true
                else
                    setWorkerStatus("Hiring " .. (jobName or "?") .. " (" .. rName .. ")...")
                    local success, message = hireSlot(plot, roller, slotIndex, jobName)
                    if success then
                        setWorkerStatus("Hired " .. (jobName or "?"))
                    elseif looksLikeRobuxMessage(message) then
                        setWorkerStatus("Skipped " .. (jobName or "?") .. " (Robux-only)")
                    else
                        setWorkerStatus("Hire failed: " .. tostring(message))
                    end
                    task.wait(CONFIG.hireDelay)
                end
            end
        end
    end

    return needCashPause
end

-- Dipanggil sewaktu nunggu cash cukup (TANPA pull lever baru): cek ulang slot yang
-- sama, kalau job yang tadi ketunda sekarang udah affordable, langsung hire.
-- Return true kalau MASIH ada job match rarity yang belum kehire (lanjut nunggu),
-- false kalau semuanya udah beres (boleh lanjut roll lagi).
local function retryPendingHires(plot, roller)
    local jobsByIndex = Rolls.state(plot)
    local stillPending = false

    for slotIndex, job in pairs(jobsByIndex) do
        if job then
            local rName = rarityNameOf(job)
            local jobName = job.name
            local price = priceOfJobName(jobName)

            if not robuxOnlySeen[jobName] and rName and CONFIG.allowedRarities[rName] then
                if price > 0 and getCash() < price then
                    stillPending = true
                    notifyWorkerNotEnoughCash(jobName or "?", rName, price)
                else
                    setWorkerStatus("Cash ready, hiring " .. (jobName or "?") .. " (" .. rName .. ")...")
                    local success, message = hireSlot(plot, roller, slotIndex, jobName)
                    if success then
                        setWorkerStatus("Hired " .. (jobName or "?"))
                    elseif looksLikeRobuxMessage(message) then
                        setWorkerStatus("Skipped " .. (jobName or "?") .. " (Robux-only)")
                    else
                        setWorkerStatus("Hire failed: " .. tostring(message))
                    end
                    task.wait(CONFIG.hireDelay)
                end
            end
        end
    end

    return stillPending
end

local RemoveItemRemote = Office:WaitForChild("RemoveItem")

-- jobOf: ambil job table lengkap { name, pay, price, rarity, weight } dari Jobs.byName
local function jobOf(jobName)
    return jobName and Jobs.byName[jobName]
end

-- compareWorkerQuality: true kalau jobA "lebih baik" dari jobB.
-- Layer 1: rarity (index lebih besar = lebih langka = lebih baik).
-- Layer 2 (tie-break kalau rarity sama): pay, yaitu cash per second.
local function compareWorkerQuality(jobA, jobB)
    if not jobA then return false end
    if not jobB then return true end
    if jobA.rarity ~= jobB.rarity then
        return jobA.rarity > jobB.rarity
    end
    return (jobA.pay or 0) > (jobB.pay or 0)
end

local function scanDesks(plot)
    local empty, filled = {}, {}
    local items = plot:FindFirstChild("Items")
    if not items then return empty, filled end
    for _, item in ipairs(items:GetChildren()) do
        if item:IsA("Model") and item:GetAttribute("Desk") ~= nil then
            if item:GetAttribute("WorkerSeed") == nil then
                table.insert(empty, item)
            else
                table.insert(filled, { desk = item, job = jobOf(item:GetAttribute("WorkerJob")) })
            end
        end
    end
    return empty, filled
end

local function getUnplacedWorkerTools()
    local tools = {}
    local char = LP.Character
    local backpack = LP:FindFirstChild("Backpack")
    if char then
        for _, t in ipairs(char:GetChildren()) do
            if t:IsA("Tool") and t:GetAttribute("Worker") then
                table.insert(tools, t)
            end
        end
    end
    if backpack then
        for _, t in ipairs(backpack:GetChildren()) do
            if t:IsA("Tool") and t:GetAttribute("Worker") then
                table.insert(tools, t)
            end
        end
    end
    table.sort(tools, function(a, b)
        return compareWorkerQuality(jobOf(a.Name), jobOf(b.Name))
    end)
    return tools
end

local function findHammerTool()
    local char = LP.Character
    local backpack = LP:FindFirstChild("Backpack")
    if char then
        for _, t in ipairs(char:GetChildren()) do
            if t:IsA("Tool") and t:GetAttribute("Hammer") then
                return t, true
            end
        end
    end
    if backpack then
        for _, t in ipairs(backpack:GetChildren()) do
            if t:IsA("Tool") and t:GetAttribute("Hammer") then
                return t, false
            end
        end
    end
    return nil
end

local function removeWorkerFromDesk(desk)
    local hammer, alreadyEquipped = findHammerTool()
    if not hammer then
        return false, "No hammer tool found"
    end

    local okPivot, pivot = pcall(function() return desk:GetPivot() end)
    if okPivot then
        teleportNear(pivot, Vector3.new(0, 10, 5))
        task.wait(0.2)
    end

    local char = LP.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then return false, "No humanoid" end

    if not alreadyEquipped then
        hum:EquipTool(hammer)
        task.wait(0.3)
    end

    local ok, result = pcall(function()
        return RemoveItemRemote:InvokeServer(desk)
    end)

    if not alreadyEquipped then
        task.wait(0.1)
        hum:UnequipTools()
    end

    return ok and result
end

local function placeWorkerOnDesk(tool, desk)
    local seed = tool:GetAttribute("Worker")
    local ok, result = pcall(function()
        return PlaceWorker:InvokeServer(seed, desk)
    end)
    return ok and result
end

local setPlaceStatus = function() end

local function autoPlaceBestLoop()
    setPlaceStatus("Running...")
    while CONFIG.placeEnabled and alive do
        local plot = getMyPlot()
        if not plot then
            setPlaceStatus("Plot not found")
            task.wait(CONFIG.placeLoopInterval)
            continue
        end

        local tools = getUnplacedWorkerTools()
        if #tools == 0 then
            setPlaceStatus("Waiting for workers...")
            task.wait(CONFIG.placeLoopInterval)
            continue
        end

        local empty, filled = scanDesks(plot)

        for _, desk in ipairs(empty) do
            if not CONFIG.placeEnabled then break end
            if #tools == 0 then break end
            local best = table.remove(tools, 1)
            local success = placeWorkerOnDesk(best, desk)
            if success then
                setPlaceStatus("Filled " .. desk.Name .. " with " .. best.Name)
            else
                table.insert(tools, 1, best)
                break
            end
            task.wait(CONFIG.placeDelay)
        end

        if CONFIG.placeEnabled and #tools > 0 then
            local _, filledNow = scanDesks(plot)
            table.sort(filledNow, function(a, b)
                return compareWorkerQuality(b.job, a.job)
            end)

            for _, tool in ipairs(tools) do
                if not CONFIG.placeEnabled then break end
                if #filledNow == 0 then break end
                local newJob = jobOf(tool.Name)
                local weakest = filledNow[1]
                if compareWorkerQuality(newJob, weakest.job) then
                    setPlaceStatus("Upgrading " .. weakest.desk.Name .. " -> " .. tool.Name .. "...")
                    local removed = removeWorkerFromDesk(weakest.desk)
                    if removed then
                        task.wait(0.3)
                        local placed = placeWorkerOnDesk(tool, weakest.desk)
                        if placed then
                            table.remove(filledNow, 1)
                            setPlaceStatus("Upgraded " .. weakest.desk.Name .. " to " .. tool.Name)
                        else
                            setPlaceStatus("Place after remove failed on " .. weakest.desk.Name)
                        end
                    else
                        setPlaceStatus("Remove failed on " .. weakest.desk.Name .. ", skipping")
                    end
                    task.wait(0.3)
                end

            end
        end

        task.wait(CONFIG.placeLoopInterval)
    end
    setPlaceStatus("Stopped")
end

local CASH_PAUSE_POLL_INTERVAL = 1.0

local function autoRollLoop()
    local plot = getMyPlot()
    if not plot then
        setWorkerStatus("Plot not found")
        return
    end
    local roller = getRoller(plot)
    if not roller then
        setWorkerStatus("Roller not found")
        return
    end

    setWorkerStatus("Running...")
    while CONFIG.enabled and alive do
        local ok2 = pullLever(plot, roller)
        if ok2 then
            waitForRevealDone(plot)
            local needCashPause = processRollResult(plot, roller)

            -- Rarity target ketemu tapi cash belum cukup: JANGAN pull lever lagi.
            -- Cukup polling cash sambil nyoba hire ulang slot yang sama tiap kali
            -- cash berubah, sampai beneran ke-hire (atau user matiin togglenya).
            while needCashPause and CONFIG.enabled and alive do
                task.wait(CASH_PAUSE_POLL_INTERVAL)
                needCashPause = retryPendingHires(plot, roller)
            end
        else
            setWorkerStatus("Roll failed, cooling down...")
            task.wait(1.5)
        end
        task.wait(CONFIG.rollDelay)
    end
    setWorkerStatus("Stopped")
end

local setOfficeFlowStatus = function() end

local function carriedPaper()
    return LP:GetAttribute("Paper") or 0
end

local collectMinSeconds = 0

local function findCollectMinSeconds()
    local okM, mods = pcall(getloadedmodules)
    if not okM or type(mods) ~= "table" then return 0 end
    local ps = LP:FindFirstChild("PlayerScripts")
    for _, m in ipairs(mods) do
        if m:IsDescendantOf(Office) or (ps and m:IsDescendantOf(ps)) then
            local ok, r = pcall(require, m)
            if ok and type(r) == "table" then
                local v = rawget(r, "COLLECT_MIN_SECONDS")
                if type(v) == "number" then
                    return v
                end
            end
        end
    end
    return 0
end

local function livePaper(model, now)
    local rate = model:GetAttribute("PaperRate") or 0
    local paper = model:GetAttribute("Paper") or 0
    local at = model:GetAttribute("PaperAt") or now
    return paper + rate * (now - at), rate
end

local FLOW_IDLE_MIN = 0.5
local FLOW_IDLE_MAX = 5.0

local function flowCollectPaper(plot)
    local items = plot:FindFirstChild("Items")
    if not items then
        setOfficeFlowStatus("Items folder not found")
        return false
    end

    local now = workspace:GetServerTimeNow()
    local queue, soonest = {}, math.huge
    for _, item in ipairs(items:GetChildren()) do
        if item:IsA("Model") and item:GetAttribute("Desk") ~= nil and item:GetAttribute("PaperSpot") ~= nil then
            local live, rate = livePaper(item, now)
            local minLive = rate * collectMinSeconds
            if live > 0 and live + 1e-6 >= minLive then
                local ok, pivot = pcall(function() return item:GetPivot() end)
                if ok then
                    table.insert(queue, { model = item, pivot = pivot, live = live })
                end
            elseif rate > 0 then
                soonest = math.min(soonest, (minLive - live) / rate)
            end
        end
    end

    if #queue == 0 then
        return 0, soonest ~= math.huge and soonest or nil
    end
    table.sort(queue, function(x, y) return x.live > y.live end)

    local visited = 0
    for i, t in ipairs(queue) do
        if not (CONFIG.officeFlowEnabled and alive) then break end

        local beforePaper = t.model:GetAttribute("Paper")
        local beforeAt = t.model:GetAttribute("PaperAt")
        local carriedBefore = carriedPaper()
        teleportNearPos(t.pivot.Position, 5)
        setOfficeFlowStatus("Collecting paper (" .. i .. "/" .. #queue .. ")...")

        local startedAt = os.clock()
        while CONFIG.officeFlowEnabled and alive do
            task.wait(PAPER_PER_DESK_POLL)
            if carriedPaper() > carriedBefore then break end
            if t.model:GetAttribute("Paper") ~= beforePaper or t.model:GetAttribute("PaperAt") ~= beforeAt then break end
            if os.clock() - startedAt >= PAPER_PER_DESK_MAX_WAIT then break end
        end
        visited += 1

    end

    setOfficeFlowStatus("Paper collected (" .. tostring(carriedPaper()) .. ")")
    return visited, nil
end

local function flowFeedPrinter(plot)
    local feedPos = getPrinterFeedPos(plot)
    if not feedPos then
        setOfficeFlowStatus("Printer collider not found")
        return false
    end
    teleportNearPos(feedPos, 3)
    setOfficeFlowStatus("Feeding printer...")
    local fedAt = os.clock()
    while CONFIG.officeFlowEnabled and alive and carriedPaper() > 0
        and os.clock() - fedAt < FEED_PRINTER_INTERVAL do
        task.wait(0.1)
    end
    return true
end

local function flowCollectCash(plot)
    local cashPos = getCashPadPos(plot)
    if not cashPos then
        setOfficeFlowStatus("CashPad not found")
        return false
    end
    teleportNearPos(cashPos, 3)
    setOfficeFlowStatus("Collecting cash...")

    local startedAt = os.clock()
    local lastValue = getCash()
    local lastChangeAt = os.clock()

    while CONFIG.officeFlowEnabled and alive do
        task.wait(CASH_POLL_INTERVAL)
        local current = getCash()
        if current ~= lastValue then
            lastValue = current
            lastChangeAt = os.clock()
        end
        local stableFor = os.clock() - lastChangeAt
        local totalWait = os.clock() - startedAt
        if stableFor >= CASH_STABLE_TIME or totalWait >= CASH_MAX_WAIT then
            break
        end
    end
    setOfficeFlowStatus("Cash collected (stable at " .. tostring(lastValue) .. ")")
    return true
end

local function autoOfficeFlowLoop()
    collectMinSeconds = findCollectMinSeconds()
    setOfficeFlowStatus("Running...")
    while CONFIG.officeFlowEnabled and alive do
        local plot = getMyPlot()
        if not plot then
            setOfficeFlowStatus("Plot not found")
            task.wait(2)
            continue
        end

        local visited, retryIn = flowCollectPaper(plot)
        if not visited then
            task.wait(2)
            continue
        end
        if visited == 0 and carriedPaper() <= 0 then

            local waitFor = math.clamp(retryIn or FLOW_IDLE_MAX, FLOW_IDLE_MIN, FLOW_IDLE_MAX)
            setOfficeFlowStatus(("Waiting for paper (%.1fs)..."):format(waitFor))
            task.wait(waitFor)
            continue
        end
        task.wait(CONFIG.officeFlowPauseAfterPaper)
        if not (CONFIG.officeFlowEnabled and alive) then break end

        if flowFeedPrinter(plot) then
            task.wait(CONFIG.officeFlowPauseAfterFeed)
        end
        if not (CONFIG.officeFlowEnabled and alive) then break end

        if flowCollectCash(plot) then
            task.wait(CONFIG.officeFlowPauseAfterCash)
        end

    end
    setOfficeFlowStatus("Stopped")
end

local UPGRADE_LOOP_DELAY = 0.3

local function getPrinterUpgradePivot(plot)
    local printer = plot:FindFirstChild("Printer")
    local pad = printer and printer:FindFirstChild("UpgradePad")
    local disc = pad and pad:FindFirstChild("Disc")
    if not disc then return nil end
    local ok, pivot = pcall(function() return disc:GetPivot() end)
    if ok then return pivot end

    if disc:IsA("BasePart") then return disc.CFrame end
    return nil
end

local setUpgradeStatus = function() end

-- getNextUpgradePrice: harga buat beli upgrade "kind" berikutnya, atau nil
-- kalau sudah max level/tidak ada data harga untuk kind tersebut.
local function getNextUpgradePrice(plot, kind)
    if kind == "Printer" then
        local printer = plot:FindFirstChild("Printer")
        if not printer then return nil end
        return Printer.price(Printer.level(printer))
    elseif kind == "Luck" then
        return Upgrades.luckPrice(Upgrades.luck(plot))
    elseif kind == "Platforms" then
        return Upgrades.platformPrice(Upgrades.platforms(plot))
    elseif kind == "Expand" then
        return Growth.nextPrice(plot)
    elseif kind == "Office" then
        return OfficeLevels.nextPrice(plot)
    end
    return nil
end

local function tryBuyUpgrade(plot, kind, label)
    local nextPrice = getNextUpgradePrice(plot, kind)
    if nextPrice == nil then
        setUpgradeStatus(label .. ": maxed out")
        return false
    end
    if getCash() < nextPrice then
        setUpgradeStatus(label .. ": need " .. nextPrice .. " cash (have " .. getCash() .. ")")
        return false
    end

    -- Titik di atas: nextPrice udah dicek affordable (getCash() >= nextPrice lolos
    -- sebelum baris ini). Jadi teleport di bawah ini CUMA kejadian kalau emang mau
    -- beneran invoke beli sekarang juga — kalau cash kurang, function ini udah
    -- return false duluan di atas, teleport nggak pernah kepanggil sama sekali.
    if kind == "Printer" then
        local pivot = getPrinterUpgradePivot(plot)
        if not pivot then
            setUpgradeStatus(label .. ": pad not found")
            return false
        end
        -- Offset dinaikin jauh di atas disc (bukan cuma 5 studs) biar karakter
        -- ga nyangkut/ketabrak collision pad terus keragdoll pas landing.
        teleportToCF(pivot * CFrame.new(0, 12, 0))
        task.wait(0.4)
    end

    setUpgradeStatus("Buying " .. label .. "...")
    local ok, success, message = pcall(function()
        return BuyUpgrade:InvokeServer(kind)
    end)
    if ok and success then
        setUpgradeStatus(label .. " upgraded!")
        return true
    elseif ok then
        setUpgradeStatus(label .. ": " .. tostring(message))
        return false
    else
        setUpgradeStatus(label .. ": invoke failed")
        return false
    end
end

local function autoUpgradeLoop()
    setUpgradeStatus("Running...")
    while CONFIG.upgradeEnabled and alive do
        local plot = getMyPlot()
        if not plot then
            setUpgradeStatus("Plot not found")
            task.wait(CONFIG.upgradeLoopInterval)
            continue
        end

        local didAny = false
        local anyNotEnoughCash = false

        for _, name in ipairs(UPGRADE_NAMES) do
            if not CONFIG.upgradeEnabled then break end
            if CONFIG.allowedUpgrades[name] then
                local kind = UPGRADE_KINDS[name]

                -- Keep buying this kind selama memang affordable (level naik bikin
                -- harga naik juga, jadi dicek ulang tiap kali). Begitu cash kurang,
                -- stop di sini, JANGAN retry dulu kind yang sama berkali-kali.
                while CONFIG.upgradeEnabled and alive do
                    local bought = tryBuyUpgrade(plot, kind, name)
                    if bought then
                        didAny = true
                        task.wait(UPGRADE_LOOP_DELAY)
                    else
                        break
                    end
                end
            end
        end

        if didAny then
            task.wait(CONFIG.upgradeLoopInterval)
        else
            -- Nggak ada yang ke-upgrade sama sekali putaran ini: kemungkinan besar
            -- cash kurang buat semua kind yang dicentang. Backoff lebih lama biar
            -- nggak spam-cek harga/cash tiap 1 detik selagi nunggu cash naik.
            setUpgradeStatus("Not enough cash for any upgrade, saving up...")
            task.wait(math.max(CONFIG.upgradeLoopInterval, 5))
        end
    end
    setUpgradeStatus("Stopped")
end

local storeRobuxOnlySeen = {}

local function scanFurnitureStore()
    local deskItems, decorItems = {}, {}
    local store = workspace:FindFirstChild("FurnitureStore")
    if not store then return deskItems, decorItems end

    local stock = store:FindFirstChild("Stock")
    if not stock then return deskItems, decorItems end
    for _, item in ipairs(stock:GetChildren()) do
        if item:IsA("Model") then

            local rName = Store.RARITY[item.Name]
            if rName and not storeRobuxOnlySeen[item.Name] then
                local ok, offer = pcall(Store.offer, item)
                local price = ok and offer and offer.price or 0
                local kind = ok and offer and offer.kind
                if kind == "Desk" then
                    table.insert(deskItems, { model = item, rarity = rName, price = price })
                elseif kind == "Decor" then
                    table.insert(decorItems, { model = item, rarity = rName, price = price })
                end
            end
        end
    end

    table.sort(deskItems, function(a, b) return a.price < b.price end)
    table.sort(decorItems, function(a, b) return a.price < b.price end)
    return deskItems, decorItems
end

local NOT_ENOUGH_CASH_NOTIFY_COOLDOWN = 5.0
local notEnoughCashNotifiedAt = {}

local function notifyNotEnoughCash(entry)
    local lastNotified = notEnoughCashNotifiedAt[entry.model.Name] or 0
    if os.clock() - lastNotified >= NOT_ENOUGH_CASH_NOTIFY_COOLDOWN then
        notEnoughCashNotifiedAt[entry.model.Name] = os.clock()
        local cash = getCash()
        pcall(function()
            WindUI:Notify({
                Title = "Not enough cash",
                Content = "Can't afford " .. entry.model.Name .. " (" .. entry.rarity .. ") yet - need " .. tostring(entry.price) .. ", you have " .. cash .. ". Time to grind harder!",
                Icon = "circle-dollar-sign",
                Duration = 3,
            })
        end)
    end
end

local function buyItem(entry)

    local cash = getCash()
    if entry.price and entry.price > 0 and cash < entry.price then
        notifyNotEnoughCash(entry)
        return false, "Not enough cash (need " .. tostring(entry.price) .. ", have " .. tostring(cash) .. ")", true
    end

    local okPivot, pivot = pcall(function() return entry.model:GetPivot() end)
    if not okPivot then
        return false, "GetPivot failed: " .. tostring(pivot)
    end
    teleportNear(pivot, Vector3.new(0, 10, 5))
    task.wait(0.25)

    local ok, success, message = pcall(function()
        return BuyItem:InvokeServer(entry.model)
    end)
    if not ok then
        return false, "InvokeServer failed: " .. tostring(success)
    end
    local notEnoughCash = false
    if not success then
        if looksLikeRobuxMessage(message) then
            storeRobuxOnlySeen[entry.model.Name] = true
        else

            notEnoughCash = true
            notifyNotEnoughCash(entry)
        end
    end
    return success, message, notEnoughCash
end

local setBuyDeskStatus = function() end

local function autoBuyDeskLoop()
    setBuyDeskStatus("Running...")
    while CONFIG.buyDeskEnabled and alive do
        local deskItems = scanFurnitureStore()
        local boughtAny = false
        local anyNotEnoughCash = false

        for _, entry in ipairs(deskItems) do
            if not CONFIG.buyDeskEnabled then break end
            if CONFIG.allowedDeskRarities[entry.rarity] then

                -- cek cash dulu SEBELUM teleport, biar ga buang waktu kalau emang kurang.
                -- harga dinamis, jadi ini dicek fresh tiap entry, bukan asumsi dari sort.
                local cash = getCash()
                if entry.price and entry.price > 0 and cash < entry.price then
                    anyNotEnoughCash = true
                    notifyNotEnoughCash(entry) -- sudah ada cooldown sendiri, aman dipanggil tiap iterasi
                else
                    setBuyDeskStatus("Buying " .. entry.model.Name .. " (" .. entry.rarity .. ")...")
                    local success, message = buyItem(entry)
                    if success then
                        boughtAny = true
                        setBuyDeskStatus("Bought " .. entry.model.Name)
                        task.wait(CONFIG.buyAttemptDelay)
                    else
                        setBuyDeskStatus(entry.model.Name .. ": " .. tostring(message))
                        task.wait(CONFIG.buyAttemptDelay)
                    end
                end
            end
        end

        if boughtAny then
            task.wait(CONFIG.buyLoopInterval)
        elseif anyNotEnoughCash then
            setBuyDeskStatus("Not enough cash, grinding harder...")
            task.wait(3)
        else
            setBuyDeskStatus("Waiting (no matching desks in stock)...")
            task.wait(CONFIG.buyLoopInterval)
        end
    end
    setBuyDeskStatus("Stopped")
end

local setBuyDecorStatus = function() end

local function autoBuyDecorLoop()
    setBuyDecorStatus("Running...")
    while CONFIG.buyDecorEnabled and alive do
        local _, decorItems = scanFurnitureStore()
        local boughtAny = false
        local anyNotEnoughCash = false

        for _, entry in ipairs(decorItems) do
            if not CONFIG.buyDecorEnabled then break end
            if CONFIG.allowedDecorRarities[entry.rarity] then

                local cash = getCash()
                if entry.price and entry.price > 0 and cash < entry.price then
                    anyNotEnoughCash = true
                    notifyNotEnoughCash(entry)
                else
                    setBuyDecorStatus("Buying " .. entry.model.Name .. " (" .. entry.rarity .. ")...")
                    local success, message = buyItem(entry)
                    if success then
                        boughtAny = true
                        setBuyDecorStatus("Bought " .. entry.model.Name)
                        task.wait(CONFIG.buyAttemptDelay)
                    else
                        setBuyDecorStatus(entry.model.Name .. ": " .. tostring(message))
                        task.wait(CONFIG.buyAttemptDelay)
                    end
                end
            end
        end

        if boughtAny then
            task.wait(CONFIG.buyLoopInterval)
        elseif anyNotEnoughCash then
            setBuyDecorStatus("Not enough cash, grinding harder...")
            task.wait(3)
        else
            setBuyDecorStatus("Waiting (no matching decor in stock)...")
            task.wait(CONFIG.buyLoopInterval)
        end
    end
    setBuyDecorStatus("Stopped")
end

local setPlaceDeskStatus = function() end
local setPlaceDecorStatus = function() end

local function getUnplacedTools(kind, allowedRarities)
    local tools = {}
    local function scan(container)
        if not container then return end
        for _, t in ipairs(container:GetChildren()) do
            if t:IsA("Tool") then
                local itemId = t:GetAttribute("Item")
                local catEntry = itemId and Items.catalog[itemId]
                if catEntry and catEntry.kind == kind then
                    local rName = Store.RARITY[itemId]
                    if rName and allowedRarities[rName] then
                        table.insert(tools, { tool = t, itemId = itemId, rarity = rName })
                    end
                end
            end
        end
    end
    scan(LP.Character)
    scan(LP:FindFirstChild("Backpack"))
    return tools
end

local FLOOR_FULL_MSG = "No empty slot (floor full)"
local MAX_FLOORS = 10

local function locateDesk(plot, catEntry)
    local itemsFolder = plot:FindFirstChild("Items")
    if not itemsFolder then
        return nil, "Items folder not found"
    end

    local rot = 0
    local footW, footH = Grid.footprint(catEntry, rot)

    for floor = 1, MAX_FLOORS do
        local floorPart = Grid.floor(plot, floor)
        if floorPart then
            local cellsX, cellsZ = Grid.cells(floorPart)
            for cz = 0, cellsZ - footH do
                for cx = 0, cellsX - footW do
                    if Grid.isFree(itemsFolder, floor, cx, cz, footW, footH) then
                        return floor, cx, cz, rot
                    end
                end
            end
        end
    end
    return nil, FLOOR_FULL_MSG
end

local function collectPlaced(plot, kind)
    local rects = {}
    local folder = plot:FindFirstChild("Items")
    if not folder then return rects end
    for _, m in ipairs(folder:GetChildren()) do
        local id = m:GetAttribute("ItemId")
        local cat = id and Items.catalog[id]
        local cx, cz = m:GetAttribute("Cx"), m:GetAttribute("Cz")
        if cat and cat.kind == kind and cx and cz then
            local rot = m:GetAttribute("Rot") or 0
            local w, h = Grid.footprint(cat, rot)
            table.insert(rects, {
                id = id, floor = m:GetAttribute("Floor") or 1,
                cx = cx, cz = cz, w = w, h = h, rot = rot,
            })
        end
    end
    return rects
end

local function rectGap(cx, cz, fw, fh, r)
    local dx = math.max(r.cx - (cx + fw), cx - (r.cx + r.w), 0)
    local dz = math.max(r.cz - (cz + fh), cz - (r.cz + r.h), 0)
    return dx + dz
end

local function locateDecor(plot, catEntry, itemId)
    local itemsFolder = plot:FindFirstChild("Items")
    if not itemsFolder then
        return nil, "Items folder not found"
    end
    local placed = collectPlaced(plot, "Decor")

    local count, order = {}, {}
    for _, r in ipairs(placed) do
        if not count[r.floor] then
            count[r.floor] = 0
            table.insert(order, r.floor)
        end
        count[r.floor] += 1
    end
    table.sort(order, function(x, y) return count[x] > count[y] end)
    for f = 1, MAX_FLOORS do
        if not count[f] then table.insert(order, f) end
    end

    local prefRot
    for _, r in ipairs(placed) do
        if r.id == itemId then prefRot = r.rot break end
    end
    if not prefRot then
        local tally, bestN = {}, 0
        prefRot = 0
        for _, r in ipairs(placed) do
            tally[r.rot] = (tally[r.rot] or 0) + 1
            if tally[r.rot] > bestN then
                prefRot, bestN = r.rot, tally[r.rot]
            end
        end
    end
    local altRot = prefRot % 2 == 0 and prefRot + 1 or prefRot - 1

    for _, floor in ipairs(order) do
        local floorPart = Grid.floor(plot, floor)
        if floorPart then
            local anchors = {}
            for _, r in ipairs(placed) do
                if r.floor == floor then table.insert(anchors, r) end
            end
            local cellsX, cellsZ = Grid.cells(floorPart)
            for _, rot in ipairs({ prefRot, altRot }) do
                local fw, fh = Grid.footprint(catEntry, rot)
                local bestCx, bestCz, bestD
                for cz = 0, cellsZ - fh do
                    for cx = 0, cellsX - fw do
                        if Grid.isFree(itemsFolder, floor, cx, cz, fw, fh) then
                            local d
                            if #anchors == 0 then

                                d = -(cz * 1000 + cx)
                            else
                                d = math.huge
                                for _, r in ipairs(anchors) do
                                    d = math.min(d, rectGap(cx, cz, fw, fh, r))
                                end
                                if d == 0 then
                                    return floor, cx, cz, rot
                                end
                            end
                            if not bestD or d < bestD then
                                bestCx, bestCz, bestD = cx, cz, d
                            end
                        end
                    end
                end
                if bestCx then
                    return floor, bestCx, bestCz, rot
                end
            end
        end
    end
    return nil, FLOOR_FULL_MSG
end

local function placeItemTool(entry, plot, locate)
    local catEntry = Items.catalog[entry.itemId]
    if not catEntry then
        return false, "Unknown item in catalog: " .. tostring(entry.itemId)
    end

    local floor, cx, cz, rot = locate(plot, catEntry, entry.itemId)
    if not floor then
        return false, cx
    end

    local ok, success, message = pcall(function()
        return PlaceItem:InvokeServer(entry.itemId, floor, cx, cz, rot)
    end)
    if not ok then
        return false, "InvokeServer failed: " .. tostring(success)
    end
    return success, message
end

local function makePlaceLoop(opts)
    return function()
        opts.setStatus("Running...")
        while opts.isEnabled() and alive do
            local plot = getMyPlot()
            if not plot then
                opts.setStatus("Plot not found")
                task.wait(CONFIG.placeDeskLoopInterval)
                continue
            end

            local tools = getUnplacedTools(opts.kind, opts.allowed())
            if #tools == 0 then
                opts.setStatus("Waiting for " .. opts.noun .. " tools...")
                task.wait(CONFIG.placeDeskLoopInterval)
                continue
            end

            local placedAny, stoppedFull = false, false
            for _, entry in ipairs(tools) do
                if not opts.isEnabled() then break end
                opts.setStatus("Placing " .. entry.tool.Name .. " (" .. entry.rarity .. ")...")
                local success, message = placeItemTool(entry, plot, opts.locate)
                if success then
                    placedAny = true
                    opts.setStatus("Placed " .. entry.tool.Name)
                    task.wait(CONFIG.placeDeskAttemptDelay)
                elseif message == FLOOR_FULL_MSG then

                    opts.setStatus("Floor full, waiting...")
                    stoppedFull = true
                    break
                else
                    opts.setStatus(entry.tool.Name .. ": " .. tostring(message))
                    task.wait(CONFIG.placeDeskAttemptDelay)
                end
            end
            if not placedAny and not stoppedFull then
                opts.setStatus("Waiting (no matching " .. opts.noun .. " tools)...")
            end
            task.wait(CONFIG.placeDeskLoopInterval)
        end
        opts.setStatus("Stopped")
    end
end

local autoPlaceDeskLoop = makePlaceLoop({
    kind = "Desk", noun = "desk",
    locate = locateDesk,
    isEnabled = function() return CONFIG.placeDeskEnabled end,
    allowed = function() return CONFIG.allowedPlaceDeskRarities end,
    setStatus = function(t) setPlaceDeskStatus(t) end,
})

local autoPlaceDecorLoop = makePlaceLoop({
    kind = "Decor", noun = "decor",
    locate = locateDecor,
    isEnabled = function() return CONFIG.placeDecorEnabled end,
    allowed = function() return CONFIG.allowedPlaceDecorRarities end,
    setStatus = function(t) setPlaceDecorStatus(t) end,
})

local setRebirthStatus = function() end

local function tryRebirth()
    local currentCount = RebirthsVal.Value
    local nextLevel = Rebirths.LEVELS[currentCount + 1]

    if not nextLevel then
        setRebirthStatus("Max rebirth reached (" .. currentCount .. ")")
        return false
    end

    local cash = getCash()
    if cash < nextLevel.cash then
        setRebirthStatus(("Need %d cash (have %d)"):format(nextLevel.cash, cash))
        return true
    end

    setRebirthStatus("Affordable! Invoking Rebirth...")
    local ok, success, result = pcall(function()
        return RebirthRemote:InvokeServer()
    end)

    if not ok then
        setRebirthStatus("InvokeServer error: " .. tostring(success))
    elseif success then
        setRebirthStatus("Rebirth success! Now #" .. tostring(result))
    else
        setRebirthStatus("Rejected: " .. tostring(result))
    end

    return true
end

local function autoRebirthLoop()
    setRebirthStatus("Running...")
    while CONFIG.rebirthEnabled and alive do
        local keepGoing = tryRebirth()
        if not keepGoing then
            CONFIG.rebirthEnabled = false
            break
        end
        task.wait(REBIRTH_POLL_INTERVAL)
    end
    setRebirthStatus("Stopped")
end

-- ============================================================
-- Public API buat GUI loader
-- ============================================================
local API = {
    CONFIG        = CONFIG,
    RARITY_NAMES  = RARITY_NAMES,
    UPGRADE_NAMES = UPGRADE_NAMES,
    UPGRADE_KINDS = UPGRADE_KINDS,

    getCash = getCash,

    autoRollLoop           = autoRollLoop,
    autoPlaceBestLoop      = autoPlaceBestLoop,
    autoOfficeFlowLoop     = autoOfficeFlowLoop,
    autoCollectPresentLoop = autoCollectPresentLoop,
    autoUpgradeLoop        = autoUpgradeLoop,
    autoBuyDeskLoop        = autoBuyDeskLoop,
    autoBuyDecorLoop       = autoBuyDecorLoop,
    autoPlaceDeskLoop      = autoPlaceDeskLoop,
    autoPlaceDecorLoop     = autoPlaceDecorLoop,
    autoRebirthLoop        = autoRebirthLoop,
}

-- shutdown: dipanggil loader pas unload. Mati-in semua loop (via alive=false
-- + semua CONFIG.*Enabled=false) dan disconnect semua signal connection,
-- biar gak ada loop/connection nyangkut di memory pas script di-unload.
function API.shutdown()
    alive = false
    CONFIG.enabled           = false
    CONFIG.placeEnabled      = false
    CONFIG.officeFlowEnabled = false
    CONFIG.upgradeEnabled    = false
    CONFIG.buyDeskEnabled    = false
    CONFIG.buyDecorEnabled   = false
    CONFIG.placeDeskEnabled  = false
    CONFIG.placeDecorEnabled = false
    CONFIG.presentEnabled    = false
    CONFIG.rebirthEnabled    = false
    for _, c in ipairs(Connections) do
        pcall(function() c:Disconnect() end)
    end
    table.clear(Connections)
end

return API

end
