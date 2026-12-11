local HUB_NAME = "My Gun Store"
local VERSION  = "v1.0"
local YT_LINK  = "https://www.youtube.com/@RansbloxScript"
local WEB_LINK = "https://ransblox.net"

-- thread identity executor di awal script; dipulihin sebelum bikin elemen GUI yang
-- datanya dari game (error "lacking capability Plugin" = identity thread turun)
local getId = getthreadidentity or getidentity
local setId = setthreadidentity or setidentity
local function currentId()
    if not getId then return nil end
    local okI, v = pcall(getId)
    return okI and type(v) == "number" and v or nil
end
local BASE_ID = currentId()
local function restoreIdentity()
    if setId and BASE_ID then pcall(setId, BASE_ID) end
end

-- Re-execute safety: unload the previous instance first
if _G.MYGUNSTORE_Unload then pcall(_G.MYGUNSTORE_Unload) end

pcall(function() setclipboard(YT_LINK) end)

local WINDUI_URL = "https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"

local httpOk, httpBody = pcall(game.HttpGet, game, WINDUI_URL)
if not httpOk then
    warn("[MyGunStore] HttpGet gagal (cek koneksi/VPN/firewall): " .. tostring(httpBody))
    return
end
if type(httpBody) ~= "string" or #httpBody == 0 then
    warn("[MyGunStore] HttpGet balikin response kosong -- kemungkinan diblokir jaringan/VPN atau URL-nya mati")
    return
end

local compileOk, compileResult = pcall(loadstring, httpBody)
if not compileOk or type(compileResult) ~= "function" then
    warn("[MyGunStore] loadstring gagal compile maingui.lua: " .. tostring(compileResult))
    return
end

local ok, WindUI = pcall(compileResult)
if not ok or not WindUI then
    warn("[MyGunStore] maingui.lua jalan tapi gagal/return nil: " .. tostring(WindUI))
    return
end

-- =====================================================================
-- GAME (My Gun Store)
-- =====================================================================
local alive = true

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local LocalPlayer = Players.LocalPlayer

-- ---------------------------------------------------------------------
-- DEPENDENCY LOADER -- tiap item (WaitForChild / require) dibungkus pcall +
-- timeout 10s, dan kalau gagal langsung warn() SPESIFIK item mana yang
-- hilang (path + nama), terus abort. Tanpa ini, satu WaitForChild yang
-- nyangkut/instance hilang bikin SELURUH script mati mendadak tanpa jejak
-- (persis kasus "GUI gak muncul, console kosong").
-- ---------------------------------------------------------------------
local depFatal = false

local function waitDep(parent, name, label)
    if depFatal then return nil end
    local okW, inst = pcall(function() return parent:WaitForChild(name, 10) end)
    if not okW then
        warn(("[MyGunStore] Dependency ERROR (%s): WaitForChild('%s') threw: %s"):format(label, name, tostring(inst)))
        depFatal = true
        return nil
    end
    if not inst then
        warn(("[MyGunStore] Dependency MISSING (%s): '%s' tidak ditemukan dalam 10s -- game mungkin update/path berubah"):format(label, name))
        depFatal = true
        return nil
    end
    return inst
end

local function requireDep(inst, label)
    if depFatal or not inst then return nil end
    local okR, mod = pcall(require, inst)
    if not okR then
        warn(("[MyGunStore] Dependency ERROR (%s): require('%s') gagal: %s"):format(label, inst.Name, tostring(mod)))
        depFatal = true
        return nil
    end
    return mod
end

local Prices = requireDep(waitDep(ReplicatedStorage, "GunAssembly", "GunAssembly") and ReplicatedStorage.GunAssembly:WaitForChild("Prices", 10), "Prices")

-- dependencies buat Auto Paint
local GunAssembly = waitDep(ReplicatedStorage, "GunAssembly", "GunAssembly")
local Skins = requireDep(waitDep(GunAssembly, "Skins", "Skins"), "Skins")
local PaintSkin = waitDep(GunAssembly, "PaintSkin", "PaintSkin")

-- dependencies buat Auto Attachment
local Attachments = requireDep(waitDep(GunAssembly, "Attachments", "Attachments"), "Attachments")
local ApplyAttachment = waitDep(GunAssembly, "ApplyAttachment", "ApplyAttachment")
local RemoveAttachment = waitDep(GunAssembly, "RemoveAttachment", "RemoveAttachment")

-- dependencies buat Auto Roll Attachment
local RollAttachment = waitDep(GunAssembly, "RollAttachment", "RollAttachment")

-- dependencies buat Auto Display
local DisplayGun = waitDep(GunAssembly, "DisplayGun", "DisplayGun")

-- dependencies buat Auto Collect Cash (confirmed via Tier 3 decomp
-- SettingsClient: DartsAction:InvokeServer("setting", key, value) adalah
-- remote umum buat semua setting, bukan cuma darts)
local FoamDarts = waitDep(ReplicatedStorage, "FoamDarts", "FoamDarts")
local DartsAction = waitDep(FoamDarts, "DartsAction", "DartsAction")

-- dependencies buat Auto Order crate flow (sealing/delivery/paid). Di-require
-- SEKALI di sini, dipake bareng getToyCrate/getCrateLoadPrompt -- sebelumnya
-- di-require ulang tiap attempt, boros
local Plots = requireDep(waitDep(ReplicatedStorage, "Plots", "Plots"), "Plots")
local CrateAction = waitDep(ReplicatedStorage, "CrateAction", "CrateAction")

if depFatal then
    warn("[MyGunStore] Satu atau lebih dependency gagal dimuat (lihat pesan di atas). Script dihentikan sebelum GUI dibuat.")
    return
end

local function money(n)
    n = math.floor(tonumber(n) or 0)
    local neg = n < 0
    if neg then n = -n end
    local s = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    s = s:gsub("^,", "")
    return (neg and "-$" or "$") .. s
end

----------------------------------------------------------------
-- AUTO BUILD (gun_workshop_bot logic)
----------------------------------------------------------------
local autoBuildEnabled = false
local patchedStages = {}
local autoBuildStatus = "Stopped"
local setAutoBuildStatus = function() end

local function updateStatus(text)
    autoBuildStatus = text
    setAutoBuildStatus(text)
    if text:find("stopped", 1, true) then -- cuma alasan auto-stop, bukan manual OFF ("Stopped")
        pcall(function() WindUI:Notify({ Title = "Auto Build", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local function patchAllStages()
    local bench = LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("AssemblyBenchClient")
    local stagesFolder = bench:WaitForChild("Stages")
    for _, stageModule in ipairs(stagesFolder:GetChildren()) do
        if stageModule:IsA("ModuleScript") and not patchedStages[stageModule] then
            local okS, stageTable = pcall(require, stageModule)
            if okS and type(stageTable) == "table" and type(stageTable.new) == "function" then
                patchedStages[stageModule] = true
                local originalNew = stageTable.new
                stageTable.new = function(ctx, ...)
                    local instance = originalNew(ctx, ...)
                    task.spawn(function()
                        task.wait(0.05)
                        pcall(ctx.finishStage, ctx)
                    end)
                    return instance
                end
            end
        end
    end
end

local function getBenchAndPrompt()
    local plotId = LocalPlayer:GetAttribute("PlotId")
    local plot = workspace.Plots:FindFirstChild("Plot" .. tostring(plotId))
    if not plot then return nil, nil end
    local bench = plot:FindFirstChild("AssemblyBench", true)
    if not bench then return nil, nil end
    return bench, bench:FindFirstChildWhichIsA("ProximityPrompt", true)
end

local function clickButton(button)
    return pcall(firesignal, button.Activated)
end

local function findButtonByNameAndText(root, name, textContains)
    for _, inst in ipairs(root:GetDescendants()) do
        if inst:IsA("TextButton") and inst.Name == name then
            if not textContains or inst.Text:upper():find(textContains:upper(), 1, true) then
                return inst
            end
        end
    end
    return nil
end

-- popup "GUN COMPLETE!" (bintang + tombol FINISH) muncul abis BuildResult
-- fire -- belum collect kalau FINISH belum diklik. Cari by TEXT doang (bukan
-- Name), soalnya kita gak tau nama instance-nya pasti apa; retry beberapa
-- kali karena popup kadang kerender sepersekian detik setelah event fire.
local function findButtonByText(root, textContains)
    for _, inst in ipairs(root:GetDescendants()) do
        if inst:IsA("TextButton") and inst.Text:upper():find(textContains:upper(), 1, true) then
            return inst
        end
    end
    return nil
end

local function clickFinishButton()
    for _ = 1, 10 do
        local assemblyUI = LocalPlayer.PlayerGui:FindFirstChild("AssemblyUI")
        local finishBtn = assemblyUI and findButtonByText(assemblyUI, "FINISH")
        if finishBtn then
            clickButton(finishBtn)
            task.wait(0.4)
            return true
        end
        task.wait(0.2)
    end
    return false
end

local function closeStaleSession(assemblyUI)
    local collectBtn = findButtonByNameAndText(assemblyUI, "TextButton", "COLLECT")
    if collectBtn then
        clickButton(collectBtn)
        task.wait(0.4)
    end
    local leaveBtn = assemblyUI:FindFirstChild("LEAVE", true)
        or findButtonByNameAndText(assemblyUI, "TextButton", "LEAVE")
    if leaveBtn then
        clickButton(leaveBtn)
        task.wait(0.4)
    end
end

local function hasDoneTitle(assemblyUI)
    return assemblyUI:FindFirstChild("DoneTitle", true) ~= nil
end

local function openBench()
    local bench, prompt = getBenchAndPrompt()
    if not (bench and prompt) then
        updateStatus("Bench/prompt not found")
        return false
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    local anchorPart = bench:IsA("BasePart") and bench or bench:FindFirstChildWhichIsA("BasePart", true)
    if not (hrp and anchorPart) then
        updateStatus("HRP/anchor not found")
        return false
    end
    hrp.CFrame = anchorPart.CFrame * CFrame.new(0, 0, 3)
    task.wait(0.3)

    if not pcall(fireproximityprompt, prompt) then
        updateStatus("fireproximityprompt failed")
        return false
    end
    task.wait(0.6)

    local assemblyUI = LocalPlayer.PlayerGui:FindFirstChild("AssemblyUI")
    if not (assemblyUI and assemblyUI.Enabled) then
        updateStatus("AssemblyUI didn't open")
        return false
    end

    if hasDoneTitle(assemblyUI) then
        closeStaleSession(assemblyUI)
        task.wait(0.4)
        pcall(fireproximityprompt, prompt)
        task.wait(0.6)
    end

    return true
end

----------------------------------------------------------------
local skippedGuns = {} -- gunId -> true, for guns whose card couldn't be found this session
local RECOMMEND_SUFFIX = " (recommend)"

-- gun ids yang sengaja di-exclude dari seluruh sistem (dropdown, recommend,
-- auto build) -- contoh: harga di Prices.Base/Book_Best_ nggak akurat
local EXCLUDED_GUN_IDS = {
    RifleFlame = true,
}

local function ownedGunValue(gunId)
    -- prefer the catalog base price; Book_Best_<id> is only a fallback for guns
    -- missing from Prices.Base (e.g. event guns) -- using it first was wrong because
    -- Book_Best_ is 0 (truthy in Lua) for guns never built yet, hiding their real price
    return Prices.Base[gunId] or LocalPlayer:GetAttribute("Book_Best_" .. gunId) or 0
end

local function listOwnedGunIds()
    local ids = {}
    for attrName, owned in pairs(LocalPlayer:GetAttributes()) do
        local gunId = attrName:match("^GunOwned_(.+)$")
        if gunId and owned == true and not EXCLUDED_GUN_IDS[gunId] then
            table.insert(ids, gunId)
        end
    end
    table.sort(ids)
    return ids
end

-- the gun with the highest ownedGunValue right now (used to tag "(recommend)"
-- on the dropdown and as the default selection)
local function mostExpensiveOwnedGunId()
    local bestId, bestValue = nil, -1
    for _, gunId in ipairs(listOwnedGunIds()) do
        local value = ownedGunValue(gunId)
        if value > bestValue then
            bestValue, bestId = value, gunId
        end
    end
    return bestId
end

-- which gun Auto Build should target; read by the dropdown below, and exposed
-- globally so a future "Auto Order" feature can know which gun the user wants
-- without re-asking (see _G.MyGunStore_GetTargetGun at the bottom)
local selectedGunId = mostExpensiveOwnedGunId()

local function getTargetGunId()
    if selectedGunId
        and LocalPlayer:GetAttribute("GunOwned_" .. selectedGunId) == true
        and not skippedGuns[selectedGunId]
    then
        return selectedGunId, ownedGunValue(selectedGunId)
    end
    return nil
end

-- gun list is split into tabs (e.g. "guns" / "events"); only the active tab's
-- cards actually exist in PlayerGui, so switching tabs is needed for gun ids
-- that live in a tab other than the currently active one (e.g. event-exclusive guns)
local function switchGunTab(tabName)
    local assemblyUI = LocalPlayer.PlayerGui:FindFirstChild("AssemblyUI")
    if not assemblyUI then return false end
    local tabsFrame = assemblyUI:FindFirstChild("Tabs", true)
    if not tabsFrame then return false end
    local tabFrame = tabsFrame:FindFirstChild(tabName)
    if not tabFrame then return false end
    local btn = tabFrame:FindFirstChild("Button")
    if not btn then return false end
    return clickButton(btn)
end

local function findGunCard(gunId)
    local function search()
        local gunFolder = LocalPlayer.PlayerGui:FindFirstChild(gunId, true)
        if gunFolder then
            return gunFolder:FindFirstChild("Card")
        end
        return nil
    end

    local card = search()
    if card then return card end

    -- not in the current tab: try the other known tabs
    for _, tabName in ipairs({ "events", "guns" }) do
        if switchGunTab(tabName) then
            task.wait(0.3)
            card = search()
            if card then return card end
        end
    end
    return nil
end

local function findActionButton()
    return findButtonByNameAndText(LocalPlayer.PlayerGui, "TextButton", "START BUILDING")
        or LocalPlayer.PlayerGui:FindFirstChild("Action", true)
end

local function startBuildForGun(gunId)
    local card = findGunCard(gunId)
    if not card then
        updateStatus("Card not found: " .. tostring(gunId))
        return false
    end
    clickButton(card)
    task.wait(0.4)

    local actionBtn = findActionButton()
    if not actionBtn then
        updateStatus("START BUILDING button not found")
        return false
    end
    return clickButton(actionBtn)
end

----------------------------------------------------------------
-- Nunggu BuildResult.OnClientEvent, max timeoutSec -- dipanggil fresh tiap
-- attempt (connect lalu langsung disconnect), jadi gak numpuk koneksi kayak
-- versi sebelumnya yang bind sekali terus hidup selamanya.
local function waitForBuildResult(timeoutSec)
    local done = false
    local conn
    conn = ReplicatedStorage.GunAssembly.BuildResult.OnClientEvent:Connect(function()
        done = true
    end)

    local elapsed = 0
    while not done and elapsed < timeoutSec do
        task.wait(0.1)
        elapsed += 0.1
    end

    conn:Disconnect()
    return done
end

-- SATU kali build attempt doang (gak loop sendiri). Dipanggil oleh master
-- cycle tiap putaran selama autoBuildEnabled true.
local function doOneBuildAttempt()
    local invFullGui = LocalPlayer.PlayerGui:FindFirstChild("InventoryFull")
    if invFullGui and invFullGui.Enabled then
        updateStatus("Inventory full")
        return
    end

    local gunId, value = getTargetGunId()
    if not gunId then
        updateStatus("Selected gun unavailable")
        return
    end

    patchAllStages()
    updateStatus("Building: " .. gunId .. " (" .. money(value) .. ")")

    if not openBench() then return end
    local built = startBuildForGun(gunId)
    if not built then
        -- card/button not found for the selected gun: skip gun ini ke depannya,
        -- bukan matiin toggle Auto Build
        skippedGuns[gunId] = true
        updateStatus("Card not found for " .. gunId)
        return
    end

    waitForBuildResult(8) -- tunggu hasil build selesai sebelum cycle lanjut ke Paint
    clickFinishButton() -- collect gun-nya -- tanpa ini gun gak masuk inventory, nyangkut di popup GUN COMPLETE
end

----------------------------------------------------------------
-- AUTO PAINT
-- Cuma 1 dropdown (skin). doOnePaintAttempt dipanggil master cycle
-- (lihat MASTER CYCLE di bawah Auto Attachment) tiap putaran selama
-- autoPaintEnabled true -- bukan loop sendiri.
----------------------------------------------------------------
local PAINT_BOOTH_PATH = {
    "Shop",
    "ToyPaintStation_Parts",
    "ToyPaintStation_Turntable",
    "PaintPoint",
    "PaintPrompt",
}

local autoPaintEnabled = false
local autoPaintStatus = "Stopped"
local setAutoPaintStatus = function() end
local selectedSkinId = nil

local function updatePaintStatus(text)
    autoPaintStatus = text
    setAutoPaintStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Paint", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local function isPaintableTool(tool)
    if not tool:IsA("Tool") then return false end
    local recipeId = tool:GetAttribute("RecipeId")
    if not recipeId then return false end
    if tool:GetAttribute("Skin") ~= nil then return false end
    return Skins.allowed(recipeId)
end

local function collectPaintableTools()
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local character = LocalPlayer.Character

    local tools = {}
    if backpack then
        for _, inst in ipairs(backpack:GetChildren()) do
            if isPaintableTool(inst) then
                table.insert(tools, inst)
            end
        end
    end
    if character then
        for _, inst in ipairs(character:GetChildren()) do
            if isPaintableTool(inst) then
                table.insert(tools, inst)
            end
        end
    end
    return tools
end

-- Salinan PERSIS FoamDarts.skinOwned (hasil decompile). Dipanggil lokal supaya thread
-- GUI nggak manggil closure milik game (dropdown skin sebelumnya gagal tepat setelah
-- pemanggilan ini, dgn error capability).
local function skinOwned(player, skin)
    if skin and (skin.Group or (skin.Premium or skin.Streak)) then
        return player:GetAttribute("SkinOwned_" .. skin.Id) == true
    end
    return skin == nil
        or ((skin.Tier or "Common") == "Common" or not skin.Price)
        or player:GetAttribute("SkinOwned_" .. skin.Id) == true
end

-- semua skin di game + status owned-nya. Urutan: owned dulu, lalu locked, masing2 A-Z.
-- pairs, bukan ipairs: game sendiri iterasi `for _, v in Skins.List do`
-- (lihat WorkerOrders.ownedSkins), jadi aman buat array maupun dictionary
local function collectAllSkins()
    local all = {}
    for _, skin in pairs(Skins.List) do
        if type(skin) == "table" then
            local okO, isOwned = pcall(skinOwned, LocalPlayer, skin)
            table.insert(all, { skin = skin, owned = okO and isOwned == true })
        end
    end
    table.sort(all, function(x, y)
        if x.owned ~= y.owned then return x.owned end
        return tostring(x.skin.Name or x.skin.Id) < tostring(y.skin.Name or y.skin.Id)
    end)
    return all
end

local function collectOwnedSkins()
    local owned = {}
    for _, e in ipairs(collectAllSkins()) do
        if e.owned then table.insert(owned, e.skin) end
    end
    return owned
end

-- cache: id -> skin table. Dibangun sekali pas buildSkinOptions jalan, jadi
-- doOnePaintAttempt tinggal lookup O(1), bukan rescan+sort seluruh Skins.List
-- tiap putaran master cycle (dulu dipanggil ulang tiap 0.3 detik, berat)
local ownedSkinById = {}

local function rebuildOwnedSkinCache()
    ownedSkinById = {}
    for _, skin in ipairs(collectOwnedSkins()) do
        ownedSkinById[skin.Id] = skin
    end
end

local function findOwnedSkinById(id)
    return id and ownedSkinById[id] or nil
end

-- nama skin -> skin table. Dibangun SEKALI per scan dari data yang sama, jadi nama
-- kembar nggak bikin dropdown error / salah pilih skin.
local skinByName = {}

-- values dropdown = SEMUA skin; yang belum kebuka dikasih icon gembok (lockIcon).
-- return: daftar values + nama skin owned pertama (buat default)
local function buildSkinOptions(lockIcon)
    local values, map, used = {}, {}, {}
    local firstOwned
    for _, e in ipairs(collectAllSkins()) do
        local skin = e.skin
        local name = tostring(skin.Name or skin.Id)
        if used[name] then name = name .. " [" .. tostring(skin.Id) .. "]" end
        used[name] = true
        map[name] = skin
        table.insert(values, e.owned and { Title = name } or { Title = name, Icon = lockIcon })
        if e.owned and not firstOwned then firstOwned = name end
    end
    skinByName = map
    rebuildOwnedSkinCache()
    return values, firstOwned
end

local function applySkinLabel(name)
    local skin = name and skinByName[name]
    selectedSkinId = skin and skin.Id or nil
end

local function equipPaintTool(tool)
    local character = LocalPlayer.Character
    if not character then return false end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if not humanoid then return false end

    if tool.Parent == character then
        return true
    end

    humanoid:EquipTool(tool)

    for _ = 1, 20 do
        if tool.Parent == character then
            return true
        end
        task.wait(0.1)
    end
    return false
end

local function getOwnPlot()
    local plotsFolder = workspace:FindFirstChild("Plots")
    if not plotsFolder then return nil end

    for _, plot in ipairs(plotsFolder:GetChildren()) do
        local ownerId = plot:GetAttribute("OwnerId") or plot:GetAttribute("Owner") or plot:GetAttribute("PlayerId")
        if ownerId and tostring(ownerId) == tostring(LocalPlayer.UserId) then
            return plot
        end

        local ownerValueInst = plot:FindFirstChild("Owner") or plot:FindFirstChild("OwnerId")
        if ownerValueInst then
            local v = ownerValueInst.Value
            if v == LocalPlayer or tostring(v) == tostring(LocalPlayer.UserId) or v == LocalPlayer.Name then
                return plot
            end
        end
    end

    local plotId = LocalPlayer:GetAttribute("PlotId")
    if plotId then
        return plotsFolder:FindFirstChild("Plot" .. tostring(plotId))
    end
    return nil
end

local function getPaintPrompt()
    local plot = getOwnPlot()
    if not plot then return nil end

    local current = plot
    for _, childName in ipairs(PAINT_BOOTH_PATH) do
        current = current:WaitForChild(childName, 5)
        if not current then return nil end
    end
    return current
end

local function openPaintBooth()
    local prompt = getPaintPrompt()
    if not prompt then
        updatePaintStatus("PaintPrompt not found")
        return false
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    local turntable = prompt.Parent.Parent
    if not (hrp and turntable and turntable:IsA("BasePart")) then
        updatePaintStatus("HRP/turntable not found")
        return false
    end

    hrp.CFrame = turntable.CFrame * CFrame.new(0, 0, 3)
    task.wait(0.3)

    if not pcall(fireproximityprompt, prompt) then
        updatePaintStatus("fireproximityprompt failed")
        return false
    end
    task.wait(0.6)

    local boothUI = LocalPlayer.PlayerGui:FindFirstChild("PaintBoothUI")
    if not (boothUI and boothUI.Enabled) then
        updatePaintStatus("PaintBoothUI didn't open")
        return false
    end
    return true
end

local function leavePaintBooth()
    local boothUI = LocalPlayer.PlayerGui:FindFirstChild("PaintBoothUI")
    if not boothUI then return end
    local leaveBtn = findButtonByNameAndText(boothUI, "TextButton", "LEAVE")
    if leaveBtn then
        clickButton(leaveBtn)
        task.wait(0.4)
    end
end

local function paintTool(tool, skin)
    if not equipPaintTool(tool) then
        updatePaintStatus("Failed to equip " .. tool.Name)
        return false
    end
    if not openPaintBooth() then
        return false
    end

    local okI, success = pcall(function()
        return PaintSkin:InvokeServer(skin.Id)
    end)

    task.wait(0.6) -- jeda biar hasil paint sempet keproses/ke-render sebelum leave
    leavePaintBooth()
    return okI and success
end

-- SATU tool doang per attempt. Dipanggil master cycle tiap putaran selama
-- autoPaintEnabled true; scan ulang tiap kali dipanggil jadi gun baru otomatis kecover.
local function doOnePaintAttempt()
    local skin = findOwnedSkinById(selectedSkinId)
    if not skin then
        updatePaintStatus(selectedSkinId and "Selected skin is locked" or "No skin selected")
        return
    end

    local tools = collectPaintableTools()
    if #tools == 0 then
        updatePaintStatus("No paintable gun right now")
        return
    end

    local tool = tools[1]
    updatePaintStatus("Painting " .. tool.Name .. " with " .. skin.Name .. "...")
    local success = paintTool(tool, skin)
    updatePaintStatus((success and "Painted " or "Failed on ") .. tool.Name)
end

----------------------------------------------------------------
-- AUTO ATTACHMENT
-- Standalone kayak Auto Paint: cukup equip Tool yang mau dikasih attachment,
-- server baca recipeId dari Tool yang lagi di-hold -- gak perlu jalan ke AttachRig.
-- Loop terus (auto-grinding), tapi cuma equip gun yang ADA kerjaan yang bisa
-- diselesaikan sekarang (ada stock yang cocok buat slot kosongnya). Gun yang
-- slot kosongnya gak ada stock yang match di-skip, gak di-equip percuma.
----------------------------------------------------------------
local autoAttachEnabled = false
local autoAttachStatus = "Stopped"
local setAutoAttachStatus = function() end

local RARITY_RANK = { Epic = 3, Rare = 2, Common = 1 }
local RARITY_ORDER = { "Common", "Rare", "Epic" }

-- default "Common" = pasang apa aja yang match
local selectedMinRarity = "Common"

local function updateAttachStatus(text)
    autoAttachStatus = text
    setAutoAttachStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Attachment", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

-- attachment rarity tertinggi yang: cocok ke recipeId (fits), slot-nya bener,
-- rarity-nya >= selectedMinRarity, dan masih ada stock
local function bestAttachmentForSlot(recipeId, slotName, stock)
    local minRank = RARITY_RANK[selectedMinRarity] or 1
    local bestId, bestRank = nil, -1
    for id, count in pairs(stock) do
        if count > 0 then
            local info = Attachments.List[id]
            if info and info.Slot == slotName and Attachments.fits(recipeId, id) then
                local rank = RARITY_RANK[info.Rarity] or 0
                if rank >= minRank and rank > bestRank then
                    bestRank, bestId = rank, id
                end
            end
        end
    end
    return bestId
end

-- gun ini punya slot kosong yang BISA diisi SEKARANG dengan stock yang ada?
-- (bukan "udah full apa belum" -- itu yang bikin gun ber-stock abis equip terus)
local function hasActionableSlot(tool, stock)
    local recipeId = tool:GetAttribute("RecipeId")
    local mounts = recipeId and Attachments.Mounts[recipeId]
    if not mounts then return false end
    for _, slotName in ipairs(Attachments.Slots) do
        if mounts[slotName] ~= nil and tool:GetAttribute(slotName) == nil then
            if bestAttachmentForSlot(recipeId, slotName, stock) then
                return true
            end
        end
    end
    return false
end

local function isAttachableTool(tool, stock)
    return tool:IsA("Tool")
        and tool:GetAttribute("RecipeId") ~= nil
        and hasActionableSlot(tool, stock)
end

local function collectAttachableTools(stock)
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local character = LocalPlayer.Character

    local tools = {}
    if backpack then
        for _, inst in ipairs(backpack:GetChildren()) do
            if isAttachableTool(inst, stock) then
                table.insert(tools, inst)
            end
        end
    end
    if character then
        for _, inst in ipairs(character:GetChildren()) do
            if isAttachableTool(inst, stock) then
                table.insert(tools, inst)
            end
        end
    end
    return tools
end

-- id -> jumlah stock, dari LocalPlayer.Attachments (IntValue per id, Value > 0)
local function ownedAttachmentStock()
    local folder = LocalPlayer:FindFirstChild("Attachments")
    local stock = {}
    if folder then
        for _, inst in ipairs(folder:GetChildren()) do
            if inst:IsA("IntValue") and inst.Value > 0 then
                stock[inst.Name] = inst.Value
            end
        end
    end
    return stock
end

-- pasangin attachment terbaik yang available ke semua slot kosong gun yang lagi di-hold
local function attachAllSlots(tool, stock)
    local recipeId = tool:GetAttribute("RecipeId")
    local mounts = Attachments.Mounts[recipeId]
    if not (recipeId and mounts) then return end

    for _, slotName in ipairs(Attachments.Slots) do
        if mounts[slotName] ~= nil and tool:GetAttribute(slotName) == nil then
            local bestId = bestAttachmentForSlot(recipeId, slotName, stock)
            if bestId then
                local ok, success = pcall(function()
                    return ApplyAttachment:InvokeServer(bestId)
                end)
                if ok and success then
                    stock[bestId] = (stock[bestId] or 1) - 1
                    updateAttachStatus(("Fitted %s to %s"):format(bestId, slotName))
                else
                    updateAttachStatus(("Failed to fit %s"):format(bestId))
                end
                task.wait(0.35)
            end
        end
    end
end

-- SATU tool doang per attempt. Dipanggil master cycle tiap putaran selama
-- autoAttachEnabled true.
local function doOneAttachAttempt()
    local stock = ownedAttachmentStock()
    local tools = collectAttachableTools(stock)

    if #tools == 0 then
        updateAttachStatus("Nothing to attach right now")
        return
    end

    local tool = tools[1]
    if equipPaintTool(tool) then
        attachAllSlots(tool, stock)
    else
        updateAttachStatus("Failed to equip " .. tool.Name)
    end
end

----------------------------------------------------------------
-- AUTO ROLL ATTACHMENT
-- Invoke RollAttachment langsung (confirmed working, gak perlu teleport/UI).
-- Hasil roll langsung masuk inventory tiap sukses invoke. Pakai cooldown
-- dari Attachments.rollTime(RollSpeed) biar gak spam remote percuma pas
-- masih cooldown di server -- nge-invoke lebih cepat dari itu gak bikin
-- hasil lebih cepat juga, cuma buang-buang request.
----------------------------------------------------------------
local autoRollEnabled = false
local autoRollStatus = "Stopped"
local setAutoRollStatus = function() end
local nextRollAt = 0

local function updateRollStatus(text)
    autoRollStatus = text
    setAutoRollStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Roll", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local ROLL_BLOCKED_RETRY = 5 -- detik, jeda retry pas lagi "full"/"cash" -- lebih
-- jarang dari cooldown normal biar gak spam invoke sia-sia selagi masih
-- kejadian yang sama, tapi toggle TETEP nyala jadi otomatis lanjut sendiri
-- begitu kondisinya berubah (misal attachment-nya kepake, slot kebuka lagi)

local function currentRollCooldown()
    local speed = LocalPlayer:GetAttribute("RollSpeed") or 0
    local okT, t = pcall(Attachments.rollTime, speed, 1)
    return (okT and t) or 4.5 -- fallback aman kalau rollTime gagal
end

-- return true kalau nextRollAt di-set sendiri di sini (kasus blocked),
-- false kalau caller yang harus nentuin jeda normal (sukses/invoke gagal)
local function doOneRollAttempt()
    local okI, r1, r2 = pcall(function() return RollAttachment:InvokeServer() end)
    if not okI then
        updateRollStatus("Invoke failed, retrying")
        return false -- gagal invoke doang (network hiccup dll), tetep lanjut loop
    end

    if r2 == "cash" then
        updateRollStatus("Not enough cash, waiting...")
        nextRollAt = os.clock() + ROLL_BLOCKED_RETRY
        return true
    end
    if r2 == "full" then
        updateRollStatus("Inventory full, waiting...")
        nextRollAt = os.clock() + ROLL_BLOCKED_RETRY
        return true
    end

    local items = type(r1) == "string" and { r1 } or r1
    if type(items) == "table" and #items > 0 then
        updateRollStatus("Rolled: " .. table.concat(items, ", "))
        return false
    end

    -- response gak match pola yang kita duga tapi BUKAN cash/full -- tetep
    -- anggep sukses & lanjut loop, cuma log diagnostik buat ditelusuri nanti
    updateRollStatus("Rolled (unrecognized response)")
    warn("[AutoRoll] Unrecognized response r1=" .. tostring(r1) .. " r2=" .. tostring(r2))
    return false
end

----------------------------------------------------------------
-- AUTO DISPLAY
-- DisplayGun:InvokeServer(slot, tool) -> bool. slot = ProximityPrompt
-- milik stand, child ObjectValue "Slot", .Value -- BUKAN stand instance-nya
-- langsung (confirmed dari decompile StandButtonsClient.onDisplay). Tool
-- CUKUP dari Backpack, gak perlu di-equip ke Character dulu (confirmed via
-- debug invoke langsung -- dugaan awal soal "server baca dari Character" salah).
-- Ownership stand: attribute "BoughtBy" (userId) di stand itu sendiri -- stand
-- hidup global di Workspace.ShopFixtures/StaffFixtures, BUKAN child plot, jadi
-- getOwnPlot() gak relevan di sini.
----------------------------------------------------------------
local autoDisplayEnabled = false
local autoDisplayStatus = "Stopped"
local setAutoDisplayStatus = function() end
local DISPLAY_RETRY_INTERVAL = 2
local nextDisplayAt = 0

local FavoriteGun = GunAssembly:WaitForChild("FavoriteGun")

local function updateDisplayStatus(text)
    autoDisplayStatus = text
    setAutoDisplayStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Display", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

-- gun ini masih belum dipaint, DAN Auto Paint lagi dinyalain user? kalau iya,
-- jangan display dulu. Kalau togglenya off (user belum unlock / emang gak
-- dipake), ini selalu return false -- gak nge-block apa-apa, auto display
-- langsung gas, no hardcode.
--
-- Attachment SENGAJA gak dijadiin syarat: attach bisa aja gak "memungkinkan"
-- sekarang (stock abis buat slot yang kosong), dan kalau itu dijadiin
-- blocker, gun bisa nyangkut gak pernah ke-display padahal paint-nya udah
-- kelar. Auto Attach tetep jalan sendiri di background tiap cycle (lihat
-- MASTER CYCLE) -- kalau pas kebetulan ke-attach duluan sebelum ke-display,
-- ya bagus; kalau enggak, gun tetep didisplay begitu paint-nya selesai.
local function toolNeedsPaintFirst(tool)
    return autoPaintEnabled and isPaintableTool(tool)
end

local function toolReadyToDisplay(tool)
    return not toolNeedsPaintFirst(tool)
end

local function collectDisplayableTools()
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local tools = {}
    if backpack then
        for _, inst in ipairs(backpack:GetChildren()) do
            if inst:IsA("Tool") and inst:GetAttribute("RecipeId") then
                if not inst:GetAttribute("Favorite") and toolReadyToDisplay(inst) then
                    table.insert(tools, inst)
                end
            end
        end
    end
    return tools
end

-- stand instances are CollectionService-tagged "GunDisplay"; ownership-nya
-- di attribute "BoughtBy" (userId) milik stand sendiri, bukan hierarki plot
local function ownDisplayStands()
    local stands = {}
    local okTag, tagged = pcall(function()
        return game:GetService("CollectionService"):GetTagged("GunDisplay")
    end)
    if okTag and tagged then
        for _, stand in ipairs(tagged) do
            if stand:GetAttribute("BoughtBy") == LocalPlayer.UserId then
                table.insert(stands, stand)
            end
        end
    end
    return stands
end

-- mirrors the game's own fits()/Accepts check (Pistol/Long/Any + edge case
-- Pistol-ke-stand-Long kalau orientasinya horizontal), dari StandButtonsClient
local function standAccepts(tool, stand)
    local recipeId = tool:GetAttribute("RecipeId")
    if typeof(recipeId) ~= "string" then return false end
    local accepts = stand:GetAttribute("Accepts")
    local toolType = recipeId:sub(1, 6) == "Pistol" and "Pistol" or "Long"
    if accepts == "Any" or toolType == accepts then
        return true
    elseif toolType == "Pistol" and accepts == "Long" then
        return math.abs(stand.WorldCFrame.XVector.Y) < 0.5
    else
        return false
    end
end

-- argumen asli DisplayGun bukan stand, tapi .Value dari ObjectValue "Slot"
-- yang nempel di ProximityPrompt milik stand (confirmed dari onDisplay)
local function resolveDisplaySlot(stand)
    local prompt = stand:FindFirstChildWhichIsA("ProximityPrompt", true)
    if not prompt then return nil end
    local slotObj = prompt:FindFirstChild("Slot")
    if not slotObj or not slotObj:IsA("ObjectValue") then return nil end
    return slotObj.Value
end

local function displayOneTool(tool, stand)
    local slot = resolveDisplaySlot(stand)
    if not slot then return false end

    -- confirmed via debug: server nerima tool langsung dari Backpack, gak
    -- butuh equip ke Character dulu -- gak kayak dugaan awal
    if tool:GetAttribute("Favorite") then
        local okUnfav, unfavOk = pcall(function() return FavoriteGun:InvokeServer(tool, false) end)
        if not (okUnfav and unfavOk) then
            return false
        end
    end

    local okD, success = pcall(function() return DisplayGun:InvokeServer(slot, tool) end)
    return okD and success == true
end

-- no client-side "is this stand occupied" tracking on purpose: the server is
-- the only source of truth for that (InvokeServer returns false if taken), so
-- we just try the next stand instead of caching stale occupancy state.
--
-- standAccepts (client-side Pistol/Long/Any guess) dibuang dari sini --
-- confirmed selalu salah baca attribute Accepts (selalu false), padahal
-- invoke langsung tanpa filter itu confirmed jalan. Server sendiri yang
-- validasi cocok/gaknya, jadi kita coba semua kombinasi tool x stand dan
-- biarkan InvokeServer yang mutusin.
local function doOneDisplayAttempt()
    local tools = collectDisplayableTools()
    if #tools == 0 then
        updateDisplayStatus("Nothing to display")
        return
    end

    local stands = ownDisplayStands()
    if #stands == 0 then
        updateDisplayStatus("No display stands found on your plot")
        return
    end

    for _, tool in ipairs(tools) do
        for _, stand in ipairs(stands) do
            if displayOneTool(tool, stand) then
                updateDisplayStatus("Displayed " .. tool.Name)
                return
            end
        end
    end
    updateDisplayStatus("No open stand fits your guns right now")
end

----------------------------------------------------------------
-- AUTO ORDER
-- Baca attribute "BulkOrderSave" (JSON: {Gun, Skin, Count, Loaded, Phase}).
-- Dipecah jadi 4 toggle independen, masing2 tanggung jawab 1 fase doang,
-- biar gak nyangkut bareng-bareng kalau salah satu error:
--   1. Auto Accept Call  -- jawab telpon + terima deal order
--   2. Auto Fulfill      -- build -> paint -> deliver tool ke crate sampai Loaded>=Count
--   3. Auto Seal Crate   -- fase sealing/delivery/shipped (CrateAction begin+close/open)
--   4. Auto Collect Payment -- fase paid, collect duit di CollectPrompt
-- Semua tetap SATU attempt per panggilan, dipanggil master cycle -- bukan
-- loop sendiri, biar konsisten sama section lain.
----------------------------------------------------------------
local autoAcceptCallEnabled = false
local autoAcceptCallStatus = "Stopped"
local setAutoAcceptCallStatus = function() end

local autoFulfillEnabled = false
local autoFulfillStatus = "Stopped"
local setAutoFulfillStatus = function() end

local autoSealEnabled = false
local autoSealStatus = "Stopped"
local setAutoSealStatus = function() end

local autoCollectPaymentEnabled = false
local autoCollectPaymentStatus = "Stopped"
local setAutoCollectPaymentStatus = function() end

local function updateAcceptCallStatus(text)
    autoAcceptCallStatus = text
    setAutoAcceptCallStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Accept Call", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local function updateFulfillStatus(text)
    autoFulfillStatus = text
    setAutoFulfillStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Fulfill", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local function updateSealStatus(text)
    autoSealStatus = text
    setAutoSealStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Seal Crate", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local function updateCollectPaymentStatus(text)
    autoCollectPaymentStatus = text
    setAutoCollectPaymentStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Collect Payment", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local function getBulkOrder()
    local raw = LocalPlayer:GetAttribute("BulkOrderSave")
    if not raw then return nil end
    local okJ, data = pcall(HttpService.JSONDecode, HttpService, raw)
    return (okJ and type(data) == "table") and data or nil
end

local function countCarriedMatching(gunId, skinId)
    local count = 0
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local character = LocalPlayer.Character
    for _, container in ipairs({ backpack, character }) do
        if container then
            for _, inst in ipairs(container:GetChildren()) do
                if inst:IsA("Tool") and inst:GetAttribute("RecipeId") == gunId
                    and inst:GetAttribute("Skin") == skinId then
                    count += 1
                end
            end
        end
    end
    return count
end

local function findUnpaintedToolFor(gunId)
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local character = LocalPlayer.Character
    for _, container in ipairs({ backpack, character }) do
        if container then
            for _, inst in ipairs(container:GetChildren()) do
                if inst:IsA("Tool") and inst:GetAttribute("RecipeId") == gunId
                    and inst:GetAttribute("Skin") == nil then
                    return inst
                end
            end
        end
    end
    return nil
end

local function getToyCrate()
    local plot = Plots.mine()
    local root = plot and Plots.root(plot)
    return root and root:FindFirstChild("ToyCrate", true)
end

local function getCrateLoadPrompt()
    local crate = getToyCrate()
    local frame = crate and crate:FindFirstChild("ToyCrate_Frame")
    -- CONFIRMED via decompile CrateClient: real prompt name is "CratePrompt",
    -- not "LoadPrompt" -- old name never existed, so delivery never found the prompt
    return frame and frame:FindFirstChild("CratePrompt"), crate
end

local function teleportToCrate(toyCrate)
    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    if not hrp then return false end
    hrp.CFrame = toyCrate:GetPivot() * CFrame.new(0, 0, 3)
    task.wait(0.3)
    return true
end

-- cooldown state buat fase sealing/delivery/shipped -- jangan spam
-- begin/InvokeServer tiap master cycle tick (0.3s) abis sukses. begin kedua
-- dst emang wajar di-reject server (session udah abis), tapi spam-nya
-- sendiri kemungkinan ganggu server pas lagi proses transisi Phase ke step
-- berikutnya (confirmed: kalau dispam, Phase "shipped" bisa stuck gak
-- kunjung pindah ke "paid")
local crateLastActedPhase = nil
local crateNextRetryAt = 0
local CRATE_ACTION_COOLDOWN = 6 -- detik, kasih waktu server proses transisi phase

-- fase "sealing"/"delivery"/"shipped": begin lalu close/open sesuai mode yang
-- dikembaliin server. CONFIRMED via decompile CrateClient/CrateMinigame
-- (Players.<name>.PlayerScripts.CrateClient): minigame nail (sealing) / crowbar
-- (delivery, DAN shipped/pry-open -- sama-sama lewat module minigame yang
-- sama) itu 100% cosmetic di client (sound, confetti, animasi tool doang,
-- lihat popNail/fire/lidOff) -- SERVER CUMA PEDULI dua invoke ini: "begin"
-- buat mulai sesi, lalu "close" (kalau mode "nail", v320 == true) atau "open"
-- (kalau mode "pry", v320 == false) buat nutup sesinya. Progress per-titik
-- nail/paku/drag sama sekali gak di-report ke server, jadi kita skip seluruh
-- simulasi UI dan langsung invoke dua-duanya. TIDAK PERLU fireproximityprompt
-- sama sekali di fase ini -- CratePrompt.Triggered di client cuma manggil
-- InvokeServer("begin") juga, yang udah kita panggil langsung.
--
-- PENTING: mode-nya ditentuin dari v320 (return value KEDUA dari "begin"),
-- BUKAN dari v319 (return value pertama, cuma bool sukses/gagal begin-nya).
local function doOneCrateActionAttempt()
    local toyCrate = getToyCrate()
    if not toyCrate then
        updateSealStatus("ToyCrate not found")
        return false
    end
    if not teleportToCrate(toyCrate) then
        updateSealStatus("HRP not found")
        return false
    end

    local okBegin, startedOk, closeMode = pcall(function()
        return CrateAction:InvokeServer("begin")
    end)
    if not okBegin then
        warn("[AutoSeal] Crate begin failed: " .. tostring(startedOk))
        updateSealStatus("Crate begin failed")
        return false
    end
    if not startedOk then
        -- server nolak "begin" (misal crate lagi dipake orang lain / state gak sesuai)
        updateSealStatus("Crate begin rejected")
        return false
    end

    -- closeMode true -> minigame "nail" (sealing), closeMode false -> minigame "pry" (delivery/shipped)
    local nextAction = closeMode and "close" or "open"
    local okNext, result = pcall(function()
        return CrateAction:InvokeServer(nextAction)
    end)
    updateSealStatus(("Crate %s -> %s"):format(nextAction, tostring(okNext and result)))
    return okNext and result
end

-- fase "paid": collect duit di CollectPrompt. Cari by Enabled + ActionText
-- match "collect", BUKAN nebak nama instance (nama "CollectPrompt" ternyata
-- gak reliable -- confirmed gagal kalau dicari by name doang)
local function doOneCrateCollectAttempt()
    local toyCrate = getToyCrate()
    if not toyCrate then
        updateCollectPaymentStatus("ToyCrate not found")
        return false
    end
    local prompt = nil
    for _, desc in ipairs(toyCrate:GetDescendants()) do
        if desc:IsA("ProximityPrompt") and desc.Enabled then
            local text = (desc.ActionText or "") .. " " .. (desc.ObjectText or "")
            if text:lower():find("collect", 1, true) then
                prompt = desc
                break
            end
        end
    end
    if not prompt then
        updateCollectPaymentStatus("Waiting for CollectPrompt")
        return false
    end
    if not teleportToCrate(toyCrate) then
        updateCollectPaymentStatus("HRP not found")
        return false
    end
    pcall(fireproximityprompt, prompt)
    task.wait(0.4)
    updateCollectPaymentStatus("Collected payment")
    return true
end

-- FIX: debounce biar prompt yang punya HoldDuration > 0 (beda sama prompt
-- di bench yang instant) gak kena re-fire tiap master cycle tick (0.3s)
-- sebelum hold sebelumnya kelar -- re-fire di tengah hold nge-reset
-- progress-nya, delivery gak pernah confirm.
local deliverInFlight = false

local function deliverOneToCrate()
    if deliverInFlight then
        return false -- attempt sebelumnya masih jalan, jangan numpuk fire baru
    end

    local prompt, crate = getCrateLoadPrompt()
    if not (prompt and crate) then
        updateFulfillStatus("CratePrompt/ToyCrate not found")
        return false
    end
    if not prompt.Enabled then
        updateFulfillStatus("CratePrompt not enabled yet (crate mungkin lagi dipake/full)")
        return false
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    if not hrp then
        updateFulfillStatus("HRP not found")
        return false
    end

    deliverInFlight = true
    hrp.CFrame = crate:GetPivot() * CFrame.new(0, 0, 3)
    task.wait(0.3)
    local okP = pcall(fireproximityprompt, prompt)
    task.wait(math.max(prompt.HoldDuration or 0, 0) + 0.5)
    deliverInFlight = false

    return okP
end

-- nentuin SATU langkah yang perlu diambil sekarang buat order ini -- gak
-- pernah ngegabungin build+paint dalam satu panggilan, biar step-nya rapi
-- dan kebaca jelas di status (build dulu sampai selesai, baru paint,
-- baru deliver -- bukan loncat-loncat dalam satu attempt)
local function orderStep(gunId, skinId)
    if countCarriedMatching(gunId, skinId) > 0 then
        return "deliver"
    end

    local tool = findUnpaintedToolFor(gunId)
    if tool then
        if skinId and findOwnedSkinById(skinId) then
            return "paint"
        end
        return "skin_missing"
    end

    return "build"
end

-- fase "sealing"/"delivery"/"shipped" dibungkus cooldown biar gak spam
-- begin/InvokeServer tiap master cycle tick (0.3s)
local function handleCratePhaseWithCooldown(phase)
    if phase ~= crateLastActedPhase then
        -- phase baru/berubah -> reset, boleh langsung coba
        crateLastActedPhase = nil
        crateNextRetryAt = 0
    end

    if os.clock() < crateNextRetryAt then
        updateSealStatus(("Crate action cooldown (%.0fs)"):format(crateNextRetryAt - os.clock()))
        return
    end

    local success = doOneCrateActionAttempt()
    if success then
        crateLastActedPhase = phase
        crateNextRetryAt = os.clock() + CRATE_ACTION_COOLDOWN
    end
end

-- AUTO FULFILL: build -> paint -> deliver sampai Loaded>=Count. Toggle
-- terpisah dari Seal/Collect -- begitu order full, dia cuma lapor "filled,
-- waiting for seal" dan berhenti sendiri, GAK ikut nge-invoke CrateAction;
-- itu kerjaan toggle Auto Seal Crate yang independen.
local function doOneFulfillAttempt()
    local order = getBulkOrder()
    if not order then
        updateFulfillStatus("No active order")
        return
    end

    local phase = order.Phase
    if phase ~= "load" and phase ~= "pickup" then
        updateFulfillStatus("Phase: " .. tostring(phase) .. " (not load)")
        return
    end

    if (order.Loaded or 0) >= (order.Count or 0) then
        updateFulfillStatus(("Order filled (%d/%d), waiting for seal"):format(order.Loaded or 0, order.Count or 0))
        return
    end

    local gunId, skinId = order.Gun, order.Skin
    local step = orderStep(gunId, skinId)

    if step == "deliver" then
        updateFulfillStatus(("Delivering %s (%d/%d)"):format(gunId, order.Loaded or 0, order.Count or 0))
        deliverOneToCrate()
    elseif step == "paint" then
        local tool = findUnpaintedToolFor(gunId)
        local skin = findOwnedSkinById(skinId)
        updateFulfillStatus(("Painting %s -> %s"):format(gunId, skinId))
        paintTool(tool, skin)
    elseif step == "skin_missing" then
        updateFulfillStatus(("Skin '%s' not owned"):format(tostring(skinId)))
    else -- "build"
        updateFulfillStatus(("Building %s (%s)"):format(gunId, tostring(skinId)))
        patchAllStages()
        if openBench() then
            startBuildForGun(gunId)
            waitForBuildResult(8)
            clickFinishButton() -- collect gun-nya, sama kayak Auto Build Main
        end
    end
end

-- AUTO SEAL CRATE: fase sealing/delivery/shipped doang (CrateAction
-- begin+close/open). Independen dari Fulfill -- jalan sendiri begitu order
-- udah full, gak peduli siapa yang ngisi crate-nya.
local function doOneSealAttempt()
    local order = getBulkOrder()
    if not order then
        updateSealStatus("No active order")
        return
    end

    local phase = order.Phase
    if phase == "sealing" or phase == "delivery" or phase == "shipped" then
        handleCratePhaseWithCooldown(phase)
    else
        updateSealStatus("Phase: " .. tostring(phase) .. " (not seal-ready)")
    end
end

-- AUTO COLLECT PAYMENT: fase paid doang.
local function doOneCollectPaymentAttempt()
    local order = getBulkOrder()
    if not order then
        updateCollectPaymentStatus("No active order")
        return
    end

    if order.Phase == "paid" then
        doOneCrateCollectAttempt()
    else
        updateCollectPaymentStatus("Phase: " .. tostring(order.Phase) .. " (not paid yet)")
    end
end

----------------------------------------------------------------
-- AUTO ACCEPT CALL (sebelumnya "Auto Call")
-- "BulkOrder" DI SINI itu INSTANCE telepon (attribute "State":
-- ringing/talking), BEDA sama attribute "BulkOrderSave" di atas yang cuma
-- snapshot JSON order yang LAGI AKTIF. Alurnya: telpon masuk (State=
-- "ringing") -> jawab -> "talking" -> terima deal -> abis itu baru
-- BulkOrderSave keisi dan doOneFulfillAttempt yang eksekusi. Toggle-nya
-- SENDIRI (autoAcceptCallEnabled), independen dari 3 toggle order lainnya.
--
-- GUESS, BELUM PERNAH DITES IN-GAME: path remote ini (instance "BulkOrder"
-- di bawah Plots.mine(), remote "BulkOrderAction" dengan action string
-- "answer"/"accept") hasil Tier 3 decompile doang, beda sama
-- DisplayGun/RollAttachment di atas yang udah "confirmed via debug". Makanya
-- dibungkus pcall ketat + warn kalau hookup-nya gagal, dan fulfillment Auto
-- Fulfill di atas tetep jalan normal walau Auto Accept Call gagal connect/invoke.
--
-- WaitForChild TANPA timeout di top-level bisa nge-hang SELAMANYA kalau
-- instance BulkOrder belum ada pas plot baru di-assign -- bukan cuma lambat,
-- bikin seluruh script gak pernah nyampe ke GUI. Makanya: (1) semua
-- WaitForChild di-kasih timeout 10s, (2) seluruh hookup dibungkus task.spawn
-- biar GUI tetep muncul normal gak peduli hookup ini sukses, gagal, atau
-- masih nunggu.
----------------------------------------------------------------
local callConn = nil
local callBusy = false -- debounce per-invoke, pola sama kayak guard lain di script ini
local checkCallStateNow = function() end -- no-op sampai hookup selesai; toggle Auto Accept Call aman manggil ini kapan aja

task.spawn(function()
    local okBO, BulkOrderCall = pcall(function()
        local plot = Plots.mine()
        return plot and plot:WaitForChild("BulkOrder", 10)
    end)
    local okBOA, BulkOrderAction = pcall(function()
        return ReplicatedStorage:WaitForChild("BulkOrderAction", 10)
    end)

    if not (okBO and BulkOrderCall and okBOA and BulkOrderAction) then
        warn(("[AutoAcceptCall] BulkOrder call hookup gagal (BO ok=%s inst=%s, BOA ok=%s inst=%s) -- Auto Accept Call nonaktif, order fulfillment tetep jalan normal")
            :format(tostring(okBO), tostring(BulkOrderCall ~= nil), tostring(okBOA), tostring(BulkOrderAction ~= nil)))
        return
    end

    local function invokeCallAction(action)
        if callBusy then return false end
        callBusy = true
        local ok, success = pcall(function()
            return BulkOrderAction:InvokeServer(action)
        end)
        callBusy = false
        return ok and success == true
    end

    local function onBulkOrderStateChanged()
        if not autoAcceptCallEnabled then return end -- Auto Accept Call toggle-nya sendiri
        local state = BulkOrderCall:GetAttribute("State")

        if state == "ringing" then
            updateAcceptCallStatus("Incoming call, answering...")
            updateAcceptCallStatus(invokeCallAction("answer") and "Call answered, waiting for offer..." or "Answer failed")
        elseif state == "talking" and BulkOrderCall:GetAttribute("Talking") == LocalPlayer.UserId then
            updateAcceptCallStatus("Accepting deal...")
            updateAcceptCallStatus(invokeCallAction("accept") and "Deal accepted" or "Accept failed")
        end
    end

    checkCallStateNow = onBulkOrderStateChanged
    callConn = BulkOrderCall:GetAttributeChangedSignal("State"):Connect(onBulkOrderStateChanged)
end)

----------------------------------------------------------------
-- AUTO COLLECT CASH
-- Bukan loop/polling -- cukup satu InvokeServer dan server nyimpen attribute
-- Setting_NoAutoCollect persisten. Key-nya "Inverted" (lihat SettingsClient),
-- jadi value false = Auto Collect ON, true = OFF. Toggle manual di GUI,
-- bukan auto-enable saat load.
----------------------------------------------------------------
local function setAutoCollectCash(enabled)
    local ok, result = pcall(function()
        return DartsAction:InvokeServer("setting", "NoAutoCollect", not enabled)
    end)
    return ok and result == true
end

----------------------------------------------------------------
-- AUTO COLLECT TILL
-- Teleport ke ToyTill lalu fireproximityprompt, TAPI cuma kalau Cash >=
-- threshold (default 1000). Dikasih cooldown sendiri (bukan tiap 0.3s
-- cycle) biar gak nyentak-nyentak posisi karakter/fire prompt
-- berkali-kali padahal cash belum nambah signifikan.
----------------------------------------------------------------
local autoCollectTillEnabled = false
local autoCollectTillStatus = "Stopped"
local setAutoCollectTillStatus = function() end
local COLLECT_CASH_THRESHOLD = 1000
local COLLECT_RETRY_INTERVAL = 5 -- jeda antar attempt, biar gak spam tiap 0.3s cycle
local nextCollectAt = 0

-- cache ToyTill per plot -- deep search (FindFirstChild recursive) gak perlu
-- diulang tiap 5 detik selama plotId sama & instance-nya masih hidup
local cachedTill, cachedTillPlotId = nil, nil

local function updateCollectTillStatus(text)
    autoCollectTillStatus = text
    setAutoCollectTillStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Collect Till", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

local function currentCash()
    local leaderstats = LocalPlayer:FindFirstChild("leaderstats")
    local cashStat = leaderstats and leaderstats:FindFirstChild("Cash")
    return cashStat and cashStat.Value or 0
end

local function getTill(plot, plotId)
    if cachedTill and cachedTillPlotId == plotId and cachedTill.Parent then
        return cachedTill
    end
    cachedTill = plot:FindFirstChild("ToyTill", true)
    cachedTillPlotId = plotId
    return cachedTill
end

local function doOneCollectTillAttempt()
    local cash = currentCash()
    if cash < COLLECT_CASH_THRESHOLD then
        updateCollectTillStatus("Waiting (" .. money(cash) .. " / " .. money(COLLECT_CASH_THRESHOLD) .. ")")
        return
    end

    local plotId = LocalPlayer:GetAttribute("PlotId")
    local plot = workspace.Plots:FindFirstChild("Plot" .. tostring(plotId))
    if not plot then
        updateCollectTillStatus("Plot not found")
        return
    end

    local till = getTill(plot, plotId)
    if not till then
        updateCollectTillStatus("ToyTill not found")
        return
    end

    local prompt = till:FindFirstChildWhichIsA("ProximityPrompt", true)
    if not prompt then
        updateCollectTillStatus("Prompt not found")
        return
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    if not hrp then
        updateCollectTillStatus("HRP not found")
        return
    end

    -- skip kalau karakter lagi gerak (dikontrol manual atau fitur lain lagi
    -- jalanin movement) -- jangan teleport di atas aksi yang lagi berlangsung
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid and humanoid.MoveDirection.Magnitude > 0 then
        updateCollectTillStatus("Skipped (character moving)")
        return
    end

    hrp.CFrame = till:GetPivot() * CFrame.new(0, 0, 3)
    task.wait(0.3)
    pcall(fireproximityprompt, prompt)
    updateCollectTillStatus("Collected at " .. money(cash))
end

----------------------------------------------------------------
-- MASTER CYCLE
-- Build & Fulfill DIBAGI SATU guard yang sama (benchBusy), bukan dua guard
-- terpisah -- keduanya make resource yang sama persis (AssemblyBench +
-- teleport HRP ke sana), jadi kalau Auto Build (Main) sama Auto Fulfill
-- dinyalain BARENGAN, dua thread beda itu bisa nabrak: sama-sama teleport
-- HRP ke bench, buka AssemblyUI, klik card gun yang beda, dalam waktu
-- hampir bersamaan -- bukan cuma starvation, tapi race condition beneran di
-- UI/posisi karakter. Dengan satu guard, siapa yang dapet duluan yang jalan,
-- yang satu lagi nunggu attempt itu kelar (max ~8 detik, dari
-- waitForBuildResult) baru jalan. Paint/Attach/Display/Roll/Seal/Collect
-- Payment aman tetep di loop utama karena masing-masing udah SATU attempt
-- pendek per panggilan, bukan nunggu hasil server lama, dan gak nyentuh bench.
----------------------------------------------------------------
local benchBusy = false

local function spawnBuildAttempt()
    if benchBusy then return end -- bench lagi dipake (entah sama Build sendiri atau Fulfill), jangan numpuk thread baru
    benchBusy = true
    task.spawn(function()
        local okB, errB = pcall(doOneBuildAttempt)
        if not okB then
            warn("[AutoBuild] " .. tostring(errB))
        end
        benchBusy = false
    end)
end

local function spawnFulfillAttempt()
    if benchBusy then return end -- bench lagi dipake (entah sama Fulfill sendiri atau Build Main), jangan numpuk thread baru
    benchBusy = true
    task.spawn(function()
        local okF, errF = pcall(doOneFulfillAttempt)
        if not okF then
            warn("[AutoFulfill] " .. tostring(errF))
        end
        benchBusy = false
    end)
end

local function runMasterCycle()
    while alive do
        if autoBuildEnabled or autoPaintEnabled or autoAttachEnabled or autoRollEnabled or autoDisplayEnabled
            or autoFulfillEnabled or autoSealEnabled or autoCollectPaymentEnabled or autoCollectTillEnabled then
            if autoBuildEnabled then spawnBuildAttempt() end
            if autoFulfillEnabled then spawnFulfillAttempt() end
            if autoSealEnabled then doOneSealAttempt() end
            if autoCollectPaymentEnabled then doOneCollectPaymentAttempt() end
            if autoPaintEnabled then doOnePaintAttempt() end
            if autoAttachEnabled then doOneAttachAttempt() end
            if autoRollEnabled and os.clock() >= nextRollAt then
                local selfManaged = doOneRollAttempt()
                if not selfManaged then
                    nextRollAt = os.clock() + currentRollCooldown()
                end
            end
            if autoDisplayEnabled and os.clock() >= nextDisplayAt then
                doOneDisplayAttempt()
                nextDisplayAt = os.clock() + DISPLAY_RETRY_INTERVAL
            end
            -- skip kalau bench lagi dipake (Build/Fulfill) -- jangan teleport
            -- nabrak sesi assembly yang lagi jalan
            if autoCollectTillEnabled and not benchBusy and os.clock() >= nextCollectAt then
                doOneCollectTillAttempt()
                nextCollectAt = os.clock() + COLLECT_RETRY_INTERVAL
            end
            task.wait(0.3)
        else
            task.wait(1) -- idle, gak ada fase yang nyala, gak usah kerja sia-sia
        end
    end
end
task.spawn(runMasterCycle)

-- =====================================================================
-- GUI
-- =====================================================================

-- picks the first icon name that really exists in WindUI's icon set
local function icon(...)
    for _, name in ipairs({ ... }) do
        local okI, found = pcall(WindUI.Creator.Icon, name)
        if okI and found then return name end
    end
    return "info"
end

local function pickValue(v)
    if type(v) == "table" then v = v.Title or v.Name or v[1] end
    return tostring(v)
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

print("[MyGunStore] Checkpoint: dependencies OK, membuat window...")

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

-- version tag + a green "FREE" tag next to it
Window:Tag({ Title = VERSION, Icon = "youtube", Color = Color3.fromHex("#FF8200"), Border = true })
Window:Tag({ Title = "FREE", Icon = "badge-check", Color = Color3.fromHex("#22C55E"), Border = true })

local Tabs = {}
Tabs.Home  = Window:Tab({ Title = "Home",  Icon = icon("house", "home"),         IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Auto  = Window:Tab({ Title = "Main",  Icon = icon("wrench", "hammer", "house"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Order = Window:Tab({ Title = "Order", Icon = icon("package", "box"),        IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Misc  = Window:Tab({ Title = "Misc",  Icon = icon("info"),                  IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })

-- sections start closed (Main / Order / Misc)
local function section(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = false })
end

-- sections start open (Home, info that should be read)
local function openSection(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = true })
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

-- ===== MAIN TAB =====
local AutoBuildBox = section(Tabs.Auto, "Auto Build", "wrench")

local recommendedGunId = selectedGunId -- selectedGunId still == the initial recommendation here

local function gunDropdownValues()
    local values = {}
    for _, gunId in ipairs(listOwnedGunIds()) do
        table.insert(values, gunId == recommendedGunId and (gunId .. RECOMMEND_SUFFIX) or gunId)
    end
    return values
end

-- plain substring strip (RECOMMEND_SUFFIX has parens, which are Lua pattern
-- magic chars, so gsub/match would need escaping -- plain sub is simpler)
local function stripRecommendSuffix(s)
    if s:sub(-#RECOMMEND_SUFFIX) == RECOMMEND_SUFFIX then
        return s:sub(1, -#RECOMMEND_SUFFIX - 1)
    end
    return s
end

AutoBuildBox:Dropdown({
    Title = "Target Gun",
    Flag = "AutoBuildTargetGun", -- auto-saved by config, reloaded next join
    Desc = "Gun to build.",
    Values = gunDropdownValues(),
    Value = recommendedGunId and (recommendedGunId .. RECOMMEND_SUFFIX) or nil,
    Callback = function(v)
        selectedGunId = stripRecommendSuffix(pickValue(v))
        skippedGuns = {} -- picking a new target clears any previous skip
    end,
})

AutoBuildBox:Toggle({
    Title = "Auto Build",
    Desc = "Builds the gun selected above.",
    Value = false,
    Callback = function(v)
        autoBuildEnabled = v
        updateStatus(v and "Queued" or "Stopped")
    end,
})

-- ===== AUTO PAINT =====
local AutoPaintBox = section(Tabs.Auto, "Auto Paint", "palette")

local EMPTY_LABEL = "No skin found"
local LOCK_ICON = icon("lock", "lock-keyhole")
local skinLabels, defaultLabel = {}, nil
local okSkins, skinErr = pcall(function() skinLabels, defaultLabel = buildSkinOptions(LOCK_ICON) end)
local shownLabels = #skinLabels > 0 and skinLabels or { EMPTY_LABEL }
restoreIdentity()

-- dibungkus pcall: kalau dropdown gagal dibuat, Toggle tetap kebentuk dan
-- error aslinya di-toast + masuk clipboard (lihat bawah)
local okDD, PaintSkinDropdown = pcall(function()
    return AutoPaintBox:Dropdown({
        Title = "Target Skin",
        Flag = "AutoPaintTargetSkin",
        Desc = "Skins with a lock icon are locked.",
        Values = shownLabels,
        Value = defaultLabel or pickValue(shownLabels[1]), -- selalu ada default, sama kayak dropdown Target Gun
        Callback = function(v)
            applySkinLabel(pickValue(v))
        end,
    })
end)
local ddErr
if not okDD then
    ddErr = tostring(PaintSkinDropdown) .. " (identity " .. tostring(currentId()) .. ", base " .. tostring(BASE_ID) .. ")"
    warn("[AutoPaint] Target Skin dropdown failed: " .. ddErr)
    PaintSkinDropdown = nil
end
if defaultLabel and not selectedSkinId then applySkinLabel(defaultLabel) end

AutoPaintBox:Toggle({
    Title = "Auto Paint",
    Desc = "Paints unpainted guns with the selected skin.",
    Value = false,
    Callback = function(v)
        autoPaintEnabled = v
        updatePaintStatus(v and "Queued" or "Stopped")
    end,
})

-- kalau scan skin / dropdown gagal: toast + errornya auto-copy ke clipboard
local paintInitErr = (not okSkins and ("Skin scan: " .. tostring(skinErr)))
    or (ddErr and ("Dropdown: " .. ddErr))
    or nil
if paintInitErr then
    WindUI:Notify({ Title = "Auto Paint", Content = "Skin list failed (error copied to clipboard)", Icon = "x", Duration = 4 })
    pcall(setclipboard, "[AutoPaint] " .. paintInitErr)
end

-- ===== AUTO ATTACHMENT =====
local AutoAttachBox = section(Tabs.Auto, "Auto Attachment", "wrench")

AutoAttachBox:Dropdown({
    Title = "Minimum Rarity",
    Flag = "AutoAttachMinRarity", -- auto-saved by config, reloaded next join
    Desc = "Lowest rarity to use.",
    Values = RARITY_ORDER,
    Value = selectedMinRarity,
    Callback = function(v)
        selectedMinRarity = pickValue(v)
    end,
})

AutoAttachBox:Toggle({
    Title = "Auto Attachment",
    Desc = "Fits attachments onto your guns.",
    Value = false,
    Callback = function(v)
        autoAttachEnabled = v
        updateAttachStatus(v and "Queued" or "Stopped")
    end,
})

-- ===== AUTO ROLL =====
local AutoRollBox = section(Tabs.Auto, "Auto Roll Attachment", "sparkles")

AutoRollBox:Paragraph({
    Title = "Heads up",
    Desc = "No teleport on purpose, it rolls via direct invoke. For auto-burn by rarity, use the game's own Case Upgrades menu.",
})

AutoRollBox:Toggle({
    Title = "Auto Roll",
    Desc = "Rolls the attachment case repeatedly.",
    Value = false,
    Callback = function(v)
        autoRollEnabled = v
        if v then nextRollAt = 0 end -- biar langsung roll sekali, bukan nunggu cooldown lama
        updateRollStatus(v and "Queued" or "Stopped")
    end,
})

-- ===== AUTO DISPLAY =====
local AutoDisplayBox = section(Tabs.Auto, "Auto Display", "layout-grid")

AutoDisplayBox:Toggle({
    Title = "Auto Display",
    Desc = "Displays owned guns on your empty display stands.",
    Value = false,
    Callback = function(v)
        autoDisplayEnabled = v
        if v then nextDisplayAt = 0 end -- biar langsung coba sekali, bukan nunggu interval lama
        updateDisplayStatus(v and "Queued" or "Stopped")
    end,
})

-- ===== AUTO COLLECT TILL =====
local AutoCollectTillBox = section(Tabs.Auto, "Auto Collect Till", "coins")

AutoCollectTillBox:Paragraph({
    Title = "Heads up",
    Desc = "Collects at " .. money(COLLECT_CASH_THRESHOLD) .. "+, every " .. COLLECT_RETRY_INTERVAL .. "s. Skips while bench is busy (Build/Fulfill).",
})

local AutoCollectTillStatusP = AutoCollectTillBox:Paragraph({
    Title = "Status",
    Desc = autoCollectTillStatus,
})
setAutoCollectTillStatus = function(text)
    pcall(function() AutoCollectTillStatusP:SetDesc(text) end)
end

AutoCollectTillBox:Toggle({
    Title = "Auto Collect Till",
    Desc = "Collects cash at the till.",
    Value = false,
    Callback = function(v)
        autoCollectTillEnabled = v
        if v then nextCollectAt = 0 end -- biar langsung dicek sekali, bukan nunggu interval lama
        updateCollectTillStatus(v and "Queued" or "Stopped")
    end,
})

-- ===== ORDER TAB =====
local AutoAcceptCallBox = section(Tabs.Order, "Auto Accept Call", "phone")

local AutoAcceptCallStatusP = AutoAcceptCallBox:Paragraph({
    Title = "Status",
    Desc = autoAcceptCallStatus,
})
setAutoAcceptCallStatus = function(text)
    pcall(function() AutoAcceptCallStatusP:SetDesc(text) end)
end

AutoAcceptCallBox:Toggle({
    Title = "Auto Accept Call",
    Desc = "Auto-answers incoming order calls and accepts the deal.",
    Value = false,
    Callback = function(v)
        autoAcceptCallEnabled = v
        updateAcceptCallStatus(v and "Queued" or "Stopped")
        if v then checkCallStateNow() end -- cek state telpon SEKARANG kalau pas toggle nyala lagi ringing, jangan nunggu signal berikutnya
    end,
})

local AutoFulfillBox = section(Tabs.Order, "Auto Fulfill", "hammer")

local AutoFulfillStatusP = AutoFulfillBox:Paragraph({
    Title = "Status",
    Desc = autoFulfillStatus,
})
setAutoFulfillStatus = function(text)
    pcall(function() AutoFulfillStatusP:SetDesc(text) end)
end

AutoFulfillBox:Toggle({
    Title = "Auto Fulfill",
    Desc = "Builds+paints the requested gun and delivers it to the crate.",
    Value = false,
    Callback = function(v)
        autoFulfillEnabled = v
        updateFulfillStatus(v and "Queued" or "Stopped")
    end,
})

local AutoSealBox = section(Tabs.Order, "Auto Seal Crate", "package")

local AutoSealStatusP = AutoSealBox:Paragraph({
    Title = "Status",
    Desc = autoSealStatus,
})
setAutoSealStatus = function(text)
    pcall(function() AutoSealStatusP:SetDesc(text) end)
end

AutoSealBox:Toggle({
    Title = "Auto Seal Crate",
    Desc = "Handles the sealing/delivery/shipped minigame phases.",
    Value = false,
    Callback = function(v)
        autoSealEnabled = v
        updateSealStatus(v and "Queued" or "Stopped")
    end,
})

local AutoCollectPaymentBox = section(Tabs.Order, "Auto Collect Payment", "coins")

local AutoCollectPaymentStatusP = AutoCollectPaymentBox:Paragraph({
    Title = "Status",
    Desc = autoCollectPaymentStatus,
})
setAutoCollectPaymentStatus = function(text)
    pcall(function() AutoCollectPaymentStatusP:SetDesc(text) end)
end

AutoCollectPaymentBox:Toggle({
    Title = "Auto Collect Payment",
    Desc = "Collects payment once the order is paid.",
    Value = false,
    Callback = function(v)
        autoCollectPaymentEnabled = v
        updateCollectPaymentStatus(v and "Queued" or "Stopped")
    end,
})

-- ===== MISC TAB =====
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
    if _G.MYGUNSTORE_Unloaded == Window then return end
    _G.MYGUNSTORE_Unloaded = Window
    alive = false -- ini yang nyetop runMasterCycle (while alive do ... end)
    autoBuildEnabled = false
    autoPaintEnabled = false
    autoAttachEnabled = false
    autoRollEnabled = false
    autoDisplayEnabled = false
    autoAcceptCallEnabled = false
    autoFulfillEnabled = false
    autoSealEnabled = false
    autoCollectPaymentEnabled = false
    autoCollectTillEnabled = false
    pcall(function() if callConn then callConn:Disconnect() end end) -- Auto Accept Call connection, numpuk tiap re-execute kalau kelupaan
    pcall(function() Window:Destroy() end)
    _G.MYGUNSTORE_Unload = nil
end
_G.MYGUNSTORE_Unload = unload

-- for a future feature: lets it read which gun the user picked in the
-- "Target Gun" dropdown, without needing its own UI to ask again
_G.MyGunStore_GetTargetGun = function()
    return selectedGunId
end

local DangerBox = section(Tabs.Misc, "Script", "power")
DangerBox:Button({
    Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x",
    Callback = unload,
})

Tabs.Misc:Paragraph({ Title = HUB_NAME, Desc = "Made by Ransblox Scripts - " .. VERSION })

print("[MyGunStore] Checkpoint: GUI selesai dibuat, script fully loaded.")

-- auto-save: register the Flag'd dropdowns + autoload last saved values
if Window.Folder and Window.ConfigManager then
    Window.ConfigManager:CreateConfig("default", true)
end
