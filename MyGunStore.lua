local HUB_NAME = "My Gun Store"
local VERSION  = "v1.0"
local YT_LINK  = "https://www.youtube.com/@RansbloxScript"
local WEB_LINK = "https://ransblox.net"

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

if _G.MYGUNSTORE_Unload then pcall(_G.MYGUNSTORE_Unload) end

pcall(function() setclipboard(YT_LINK) end)

local ok, WindUI = pcall(function()
    return loadstring(game:HttpGet("https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"))()
end)
if not ok or not WindUI then return end

local alive = true

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local LocalPlayer = Players.LocalPlayer
local Prices = require(ReplicatedStorage.GunAssembly.Prices)

local GunAssembly = ReplicatedStorage:WaitForChild("GunAssembly")
local Skins = require(GunAssembly:WaitForChild("Skins"))
local PaintSkin = GunAssembly:WaitForChild("PaintSkin")

local Attachments = require(GunAssembly:WaitForChild("Attachments"))
local ApplyAttachment = GunAssembly:WaitForChild("ApplyAttachment")
local RemoveAttachment = GunAssembly:WaitForChild("RemoveAttachment")

local RollAttachment = GunAssembly:WaitForChild("RollAttachment")

local DisplayGun = GunAssembly:WaitForChild("DisplayGun")

local DartsAction = ReplicatedStorage:WaitForChild("FoamDarts"):WaitForChild("DartsAction")

local Plots = require(ReplicatedStorage:WaitForChild("Plots"))
local CrateAction = ReplicatedStorage:WaitForChild("CrateAction")

local function money(n)
    n = math.floor(tonumber(n) or 0)
    local neg = n < 0
    if neg then n = -n end
    local s = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    s = s:gsub("^,", "")
    return (neg and "-$" or "$") .. s
end

local Shared = {
    benchBusy = false,
}

function Shared.clickButton(button)
    return pcall(firesignal, button.Activated)
end

function Shared.findButtonByNameAndText(root, name, textContains)
    for _, inst in ipairs(root:GetDescendants()) do
        if inst:IsA("TextButton") and inst.Name == name then
            if not textContains or inst.Text:upper():find(textContains:upper(), 1, true) then
                return inst
            end
        end
    end
    return nil
end

function Shared.findButtonByText(root, textContains)
    for _, inst in ipairs(root:GetDescendants()) do
        if inst:IsA("TextButton") and inst.Text:upper():find(textContains:upper(), 1, true) then
            return inst
        end
    end
    return nil
end

local AutoBuild = {
    enabled = false,
    status = "Stopped",
    setStatus = function() end,
    patchedStages = {},
    skippedGuns = {},
    RECOMMEND_SUFFIX = " (recommend)",
    EXCLUDED_GUN_IDS = { RifleFlame = true },
    selectedGunId = nil,
}

function AutoBuild.updateStatus(text)
    AutoBuild.status = text
    AutoBuild.setStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Build", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoBuild.patchAllStages()
    local bench = LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("AssemblyBenchClient")
    local stagesFolder = bench:WaitForChild("Stages")
    for _, stageModule in ipairs(stagesFolder:GetChildren()) do
        if stageModule:IsA("ModuleScript") and not AutoBuild.patchedStages[stageModule] then
            local okS, stageTable = pcall(require, stageModule)
            if okS and type(stageTable) == "table" and type(stageTable.new) == "function" then
                AutoBuild.patchedStages[stageModule] = true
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

function AutoBuild.getBenchAndPrompt()
    local plotId = LocalPlayer:GetAttribute("PlotId")
    local plot = workspace.Plots:FindFirstChild("Plot" .. tostring(plotId))
    if not plot then return nil, nil end
    local bench = plot:FindFirstChild("AssemblyBench", true)
    if not bench then return nil, nil end
    return bench, bench:FindFirstChildWhichIsA("ProximityPrompt", true)
end

function AutoBuild.clickFinishButton()
    for _ = 1, 10 do
        local assemblyUI = LocalPlayer.PlayerGui:FindFirstChild("AssemblyUI")
        local finishBtn = assemblyUI and Shared.findButtonByText(assemblyUI, "FINISH")
        if finishBtn then
            Shared.clickButton(finishBtn)
            task.wait(0.4)
            return true
        end
        task.wait(0.2)
    end
    return false
end

function AutoBuild.closeStaleSession(assemblyUI)
    local collectBtn = Shared.findButtonByNameAndText(assemblyUI, "TextButton", "COLLECT")
    if collectBtn then
        Shared.clickButton(collectBtn)
        task.wait(0.4)
    end
    local leaveBtn = assemblyUI:FindFirstChild("LEAVE", true)
        or Shared.findButtonByNameAndText(assemblyUI, "TextButton", "LEAVE")
    if leaveBtn then
        Shared.clickButton(leaveBtn)
        task.wait(0.4)
    end
end

function AutoBuild.hasDoneTitle(assemblyUI)
    return assemblyUI:FindFirstChild("DoneTitle", true) ~= nil
end

function AutoBuild.openBench()
    local bench, prompt = AutoBuild.getBenchAndPrompt()
    if not (bench and prompt) then
        AutoBuild.updateStatus("Bench/prompt not found")
        return false
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    local anchorPart = bench:IsA("BasePart") and bench or bench:FindFirstChildWhichIsA("BasePart", true)
    if not (hrp and anchorPart) then
        AutoBuild.updateStatus("HRP/anchor not found")
        return false
    end
    hrp.CFrame = anchorPart.CFrame * CFrame.new(0, 0, 3)
    task.wait(0.3)

    if not pcall(fireproximityprompt, prompt) then
        AutoBuild.updateStatus("fireproximityprompt failed")
        return false
    end
    task.wait(0.6)

    local assemblyUI = LocalPlayer.PlayerGui:FindFirstChild("AssemblyUI")
    if not (assemblyUI and assemblyUI.Enabled) then
        AutoBuild.updateStatus("AssemblyUI didn't open")
        return false
    end

    if AutoBuild.hasDoneTitle(assemblyUI) then
        AutoBuild.closeStaleSession(assemblyUI)
        task.wait(0.4)
        pcall(fireproximityprompt, prompt)
        task.wait(0.6)
    end

    return true
end

function AutoBuild.ownedGunValue(gunId)
    return Prices.Base[gunId] or LocalPlayer:GetAttribute("Book_Best_" .. gunId) or 0
end

function AutoBuild.listOwnedGunIds()
    local ids = {}
    for attrName, owned in pairs(LocalPlayer:GetAttributes()) do
        local gunId = attrName:match("^GunOwned_(.+)$")
        if gunId and owned == true and not AutoBuild.EXCLUDED_GUN_IDS[gunId] then
            table.insert(ids, gunId)
        end
    end
    table.sort(ids)
    return ids
end

function AutoBuild.mostExpensiveOwnedGunId()
    local bestId, bestValue = nil, -1
    for _, gunId in ipairs(AutoBuild.listOwnedGunIds()) do
        local value = AutoBuild.ownedGunValue(gunId)
        if value > bestValue then
            bestValue, bestId = value, gunId
        end
    end
    return bestId
end

AutoBuild.selectedGunId = AutoBuild.mostExpensiveOwnedGunId()

function AutoBuild.getTargetGunId()
    if AutoBuild.selectedGunId
        and LocalPlayer:GetAttribute("GunOwned_" .. AutoBuild.selectedGunId) == true
        and not AutoBuild.skippedGuns[AutoBuild.selectedGunId]
    then
        return AutoBuild.selectedGunId, AutoBuild.ownedGunValue(AutoBuild.selectedGunId)
    end
    return nil
end

function AutoBuild.switchGunTab(tabName)
    local assemblyUI = LocalPlayer.PlayerGui:FindFirstChild("AssemblyUI")
    if not assemblyUI then return false end
    local tabsFrame = assemblyUI:FindFirstChild("Tabs", true)
    if not tabsFrame then return false end
    local tabFrame = tabsFrame:FindFirstChild(tabName)
    if not tabFrame then return false end
    local btn = tabFrame:FindFirstChild("Button")
    if not btn then return false end
    return Shared.clickButton(btn)
end

function AutoBuild.findGunCard(gunId)
    local function search()
        local gunFolder = LocalPlayer.PlayerGui:FindFirstChild(gunId, true)
        if gunFolder then
            return gunFolder:FindFirstChild("Card")
        end
        return nil
    end

    local card = search()
    if card then return card end

    for _, tabName in ipairs({ "events", "guns" }) do
        if AutoBuild.switchGunTab(tabName) then
            task.wait(0.3)
            card = search()
            if card then return card end
        end
    end
    return nil
end

function AutoBuild.findActionButton()
    return Shared.findButtonByNameAndText(LocalPlayer.PlayerGui, "TextButton", "START BUILDING")
        or LocalPlayer.PlayerGui:FindFirstChild("Action", true)
end

function AutoBuild.startBuildForGun(gunId)
    local card = AutoBuild.findGunCard(gunId)
    if not card then
        AutoBuild.updateStatus("Card not found: " .. tostring(gunId))
        return false
    end
    Shared.clickButton(card)
    task.wait(0.4)

    local actionBtn = AutoBuild.findActionButton()
    if not actionBtn then
        AutoBuild.updateStatus("START BUILDING button not found")
        return false
    end
    return Shared.clickButton(actionBtn)
end

function AutoBuild.waitForBuildResult(timeoutSec)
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

function AutoBuild.doOneAttempt()
    local invFullGui = LocalPlayer.PlayerGui:FindFirstChild("InventoryFull")
    if invFullGui and invFullGui.Enabled then
        AutoBuild.updateStatus("Inventory full")
        return
    end

    local gunId, value = AutoBuild.getTargetGunId()
    if not gunId then
        AutoBuild.updateStatus("Selected gun unavailable")
        return
    end

    AutoBuild.patchAllStages()
    AutoBuild.updateStatus("Building: " .. gunId .. " (" .. money(value) .. ")")

    if not AutoBuild.openBench() then return end
    local built = AutoBuild.startBuildForGun(gunId)
    if not built then
        AutoBuild.skippedGuns[gunId] = true
        AutoBuild.updateStatus("Card not found for " .. gunId)
        return
    end

    AutoBuild.waitForBuildResult(8)
    AutoBuild.clickFinishButton()
end

local AutoPaint = {
    PAINT_BOOTH_PATH = { "Shop", "ToyPaintStation_Parts", "ToyPaintStation_Turntable", "PaintPoint", "PaintPrompt" },
    enabled = false,
    status = "Stopped",
    setStatus = function() end,
    selectedSkinId = nil,
    ownedSkinById = {},
    skinByName = {},
}

function AutoPaint.updateStatus(text)
    AutoPaint.status = text
    AutoPaint.setStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Paint", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoPaint.isPaintableTool(tool)
    if not tool:IsA("Tool") then return false end
    local recipeId = tool:GetAttribute("RecipeId")
    if not recipeId then return false end
    if tool:GetAttribute("Skin") ~= nil then return false end
    return Skins.allowed(recipeId)
end

function AutoPaint.collectPaintableTools()
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local character = LocalPlayer.Character

    local tools = {}
    if backpack then
        for _, inst in ipairs(backpack:GetChildren()) do
            if AutoPaint.isPaintableTool(inst) then
                table.insert(tools, inst)
            end
        end
    end
    if character then
        for _, inst in ipairs(character:GetChildren()) do
            if AutoPaint.isPaintableTool(inst) then
                table.insert(tools, inst)
            end
        end
    end
    return tools
end

function AutoPaint.skinOwned(player, skin)
    if skin and (skin.Group or (skin.Premium or skin.Streak)) then
        return player:GetAttribute("SkinOwned_" .. skin.Id) == true
    end
    return skin == nil
        or ((skin.Tier or "Common") == "Common" or not skin.Price)
        or player:GetAttribute("SkinOwned_" .. skin.Id) == true
end

function AutoPaint.collectAllSkins()
    local all = {}
    for _, skin in pairs(Skins.List) do
        if type(skin) == "table" then
            local okO, isOwned = pcall(AutoPaint.skinOwned, LocalPlayer, skin)
            table.insert(all, { skin = skin, owned = okO and isOwned == true })
        end
    end
    table.sort(all, function(x, y)
        if x.owned ~= y.owned then return x.owned end
        return tostring(x.skin.Name or x.skin.Id) < tostring(y.skin.Name or y.skin.Id)
    end)
    return all
end

function AutoPaint.collectOwnedSkins()
    local owned = {}
    for _, e in ipairs(AutoPaint.collectAllSkins()) do
        if e.owned then table.insert(owned, e.skin) end
    end
    return owned
end

function AutoPaint.rebuildOwnedSkinCache()
    AutoPaint.ownedSkinById = {}
    for _, skin in ipairs(AutoPaint.collectOwnedSkins()) do
        AutoPaint.ownedSkinById[skin.Id] = skin
    end
end

function AutoPaint.findOwnedSkinById(id)
    return id and AutoPaint.ownedSkinById[id] or nil
end

function AutoPaint.buildSkinOptions(lockIcon)
    local values, map, used = {}, {}, {}
    local firstOwned
    for _, e in ipairs(AutoPaint.collectAllSkins()) do
        local skin = e.skin
        local name = tostring(skin.Name or skin.Id)
        if used[name] then name = name .. " [" .. tostring(skin.Id) .. "]" end
        used[name] = true
        map[name] = skin
        table.insert(values, e.owned and { Title = name } or { Title = name, Icon = lockIcon })
        if e.owned and not firstOwned then firstOwned = name end
    end
    AutoPaint.skinByName = map
    AutoPaint.rebuildOwnedSkinCache()
    return values, firstOwned
end

function AutoPaint.applySkinLabel(name)
    local skin = name and AutoPaint.skinByName[name]
    AutoPaint.selectedSkinId = skin and skin.Id or nil
end

function AutoPaint.equipPaintTool(tool)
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

function AutoPaint.getOwnPlot()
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

function AutoPaint.getPaintPrompt()
    local plot = AutoPaint.getOwnPlot()
    if not plot then return nil end

    local current = plot
    for _, childName in ipairs(AutoPaint.PAINT_BOOTH_PATH) do
        current = current:WaitForChild(childName, 5)
        if not current then return nil end
    end
    return current
end

function AutoPaint.openPaintBooth()
    local prompt = AutoPaint.getPaintPrompt()
    if not prompt then
        AutoPaint.updateStatus("PaintPrompt not found")
        return false
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    local turntable = prompt.Parent.Parent
    if not (hrp and turntable and turntable:IsA("BasePart")) then
        AutoPaint.updateStatus("HRP/turntable not found")
        return false
    end

    hrp.CFrame = turntable.CFrame * CFrame.new(0, 0, 3)
    task.wait(0.3)

    if not pcall(fireproximityprompt, prompt) then
        AutoPaint.updateStatus("fireproximityprompt failed")
        return false
    end
    task.wait(0.6)

    local boothUI = LocalPlayer.PlayerGui:FindFirstChild("PaintBoothUI")
    if not (boothUI and boothUI.Enabled) then
        AutoPaint.updateStatus("PaintBoothUI didn't open")
        return false
    end
    return true
end

function AutoPaint.leavePaintBooth()
    local boothUI = LocalPlayer.PlayerGui:FindFirstChild("PaintBoothUI")
    if not boothUI then return end
    local leaveBtn = Shared.findButtonByNameAndText(boothUI, "TextButton", "LEAVE")
    if leaveBtn then
        Shared.clickButton(leaveBtn)
        task.wait(0.4)
    end
end

function AutoPaint.paintTool(tool, skin)
    if not AutoPaint.equipPaintTool(tool) then
        AutoPaint.updateStatus("Failed to equip " .. tool.Name)
        return false
    end
    if not AutoPaint.openPaintBooth() then
        return false
    end

    local okI, success = pcall(function()
        return PaintSkin:InvokeServer(skin.Id)
    end)

    task.wait(0.6)
    AutoPaint.leavePaintBooth()
    return okI and success
end

function AutoPaint.doOneAttempt()
    local skin = AutoPaint.findOwnedSkinById(AutoPaint.selectedSkinId)
    if not skin then
        AutoPaint.updateStatus(AutoPaint.selectedSkinId and "Selected skin is locked" or "No skin selected")
        return
    end

    local tools = AutoPaint.collectPaintableTools()
    if #tools == 0 then
        AutoPaint.updateStatus("No paintable gun right now")
        return
    end

    local tool = tools[1]
    AutoPaint.updateStatus("Painting " .. tool.Name .. " with " .. skin.Name .. "...")
    local success = AutoPaint.paintTool(tool, skin)
    AutoPaint.updateStatus((success and "Painted " or "Failed on ") .. tool.Name)
end

local AutoAttach = {
    RARITY_RANK = { Epic = 3, Rare = 2, Common = 1 },
    RARITY_ORDER = { "Common", "Rare", "Epic" },
    enabled = false,
    status = "Stopped",
    setStatus = function() end,
    selectedMinRarity = "Common",
}

function AutoAttach.updateStatus(text)
    AutoAttach.status = text
    AutoAttach.setStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Attachment", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoAttach.bestAttachmentForSlot(recipeId, slotName, stock)
    local minRank = AutoAttach.RARITY_RANK[AutoAttach.selectedMinRarity] or 1
    local bestId, bestRank = nil, -1
    for id, count in pairs(stock) do
        if count > 0 then
            local info = Attachments.List[id]
            if info and info.Slot == slotName and Attachments.fits(recipeId, id) then
                local rank = AutoAttach.RARITY_RANK[info.Rarity] or 0
                if rank >= minRank and rank > bestRank then
                    bestRank, bestId = rank, id
                end
            end
        end
    end
    return bestId
end

function AutoAttach.hasActionableSlot(tool, stock)
    local recipeId = tool:GetAttribute("RecipeId")
    local mounts = recipeId and Attachments.Mounts[recipeId]
    if not mounts then return false end
    for _, slotName in ipairs(Attachments.Slots) do
        if mounts[slotName] ~= nil and tool:GetAttribute(slotName) == nil then
            if AutoAttach.bestAttachmentForSlot(recipeId, slotName, stock) then
                return true
            end
        end
    end
    return false
end

function AutoAttach.isAttachableTool(tool, stock)
    return tool:IsA("Tool")
        and tool:GetAttribute("RecipeId") ~= nil
        and AutoAttach.hasActionableSlot(tool, stock)
end

function AutoAttach.collectAttachableTools(stock)
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local character = LocalPlayer.Character

    local tools = {}
    if backpack then
        for _, inst in ipairs(backpack:GetChildren()) do
            if AutoAttach.isAttachableTool(inst, stock) then
                table.insert(tools, inst)
            end
        end
    end
    if character then
        for _, inst in ipairs(character:GetChildren()) do
            if AutoAttach.isAttachableTool(inst, stock) then
                table.insert(tools, inst)
            end
        end
    end
    return tools
end

function AutoAttach.ownedAttachmentStock()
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

function AutoAttach.attachAllSlots(tool, stock)
    local recipeId = tool:GetAttribute("RecipeId")
    local mounts = Attachments.Mounts[recipeId]
    if not (recipeId and mounts) then return end

    for _, slotName in ipairs(Attachments.Slots) do
        if mounts[slotName] ~= nil and tool:GetAttribute(slotName) == nil then
            local bestId = AutoAttach.bestAttachmentForSlot(recipeId, slotName, stock)
            if bestId then
                local ok, success = pcall(function()
                    return ApplyAttachment:InvokeServer(bestId)
                end)
                if ok and success then
                    stock[bestId] = (stock[bestId] or 1) - 1
                    AutoAttach.updateStatus(("Fitted %s to %s"):format(bestId, slotName))
                else
                    AutoAttach.updateStatus(("Failed to fit %s"):format(bestId))
                end
                task.wait(0.35)
            end
        end
    end
end

function AutoAttach.doOneAttempt()
    local stock = AutoAttach.ownedAttachmentStock()
    local tools = AutoAttach.collectAttachableTools(stock)

    if #tools == 0 then
        AutoAttach.updateStatus("Nothing to attach right now")
        return
    end

    local tool = tools[1]
    if AutoPaint.equipPaintTool(tool) then
        AutoAttach.attachAllSlots(tool, stock)
    else
        AutoAttach.updateStatus("Failed to equip " .. tool.Name)
    end
end

local AutoRoll = {
    enabled = false,
    status = "Stopped",
    setStatus = function() end,
    nextRollAt = 0,
    ROLL_BLOCKED_RETRY = 5,
}

function AutoRoll.updateStatus(text)
    AutoRoll.status = text
    AutoRoll.setStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Roll", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoRoll.currentCooldown()
    local speed = LocalPlayer:GetAttribute("RollSpeed") or 0
    local okT, t = pcall(Attachments.rollTime, speed, 1)
    return (okT and t) or 4.5
end

function AutoRoll.doOneAttempt()
    local okI, r1, r2 = pcall(function() return RollAttachment:InvokeServer() end)
    if not okI then
        AutoRoll.updateStatus("Invoke failed, retrying")
        return false
    end

    if r2 == "cash" then
        AutoRoll.updateStatus("Not enough cash, waiting...")
        AutoRoll.nextRollAt = os.clock() + AutoRoll.ROLL_BLOCKED_RETRY
        return true
    end
    if r2 == "full" then
        AutoRoll.updateStatus("Inventory full, waiting...")
        AutoRoll.nextRollAt = os.clock() + AutoRoll.ROLL_BLOCKED_RETRY
        return true
    end

    local items = type(r1) == "string" and { r1 } or r1
    if type(items) == "table" and #items > 0 then
        AutoRoll.updateStatus("Rolled: " .. table.concat(items, ", "))
        return false
    end

    AutoRoll.updateStatus("Rolled (unrecognized response)")
    warn("[AutoRoll] Unrecognized response r1=" .. tostring(r1) .. " r2=" .. tostring(r2))
    return false
end

local AutoDisplay = {
    enabled = false,
    status = "Stopped",
    setStatus = function() end,
    DISPLAY_RETRY_INTERVAL = 2,
    nextDisplayAt = 0,
    FavoriteGun = GunAssembly:WaitForChild("FavoriteGun"),
}

function AutoDisplay.updateStatus(text)
    AutoDisplay.status = text
    AutoDisplay.setStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Display", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoDisplay.toolNeedsPaintFirst(tool)
    return AutoPaint.enabled and AutoPaint.isPaintableTool(tool)
end

function AutoDisplay.toolReadyToDisplay(tool)
    return not AutoDisplay.toolNeedsPaintFirst(tool)
end

function AutoDisplay.collectDisplayableTools()
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    local tools = {}
    if backpack then
        for _, inst in ipairs(backpack:GetChildren()) do
            if inst:IsA("Tool") and inst:GetAttribute("RecipeId") then
                if not inst:GetAttribute("Favorite") and AutoDisplay.toolReadyToDisplay(inst) then
                    table.insert(tools, inst)
                end
            end
        end
    end
    return tools
end

function AutoDisplay.ownDisplayStands()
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

function AutoDisplay.standAccepts(tool, stand)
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

function AutoDisplay.resolveDisplaySlot(stand)
    local prompt = stand:FindFirstChildWhichIsA("ProximityPrompt", true)
    if not prompt then return nil end
    local slotObj = prompt:FindFirstChild("Slot")
    if not slotObj or not slotObj:IsA("ObjectValue") then return nil end
    return slotObj.Value
end

function AutoDisplay.displayOneTool(tool, stand)
    local slot = AutoDisplay.resolveDisplaySlot(stand)
    if not slot then return false end

    if tool:GetAttribute("Favorite") then
        local okUnfav, unfavOk = pcall(function() return AutoDisplay.FavoriteGun:InvokeServer(tool, false) end)
        if not (okUnfav and unfavOk) then
            return false
        end
    end

    local okD, success = pcall(function() return DisplayGun:InvokeServer(slot, tool) end)
    return okD and success == true
end

function AutoDisplay.doOneAttempt()
    local tools = AutoDisplay.collectDisplayableTools()
    if #tools == 0 then
        AutoDisplay.updateStatus("Nothing to display")
        return
    end

    local stands = AutoDisplay.ownDisplayStands()
    if #stands == 0 then
        AutoDisplay.updateStatus("No display stands found on your plot")
        return
    end

    for _, tool in ipairs(tools) do
        for _, stand in ipairs(stands) do
            if AutoDisplay.displayOneTool(tool, stand) then
                AutoDisplay.updateStatus("Displayed " .. tool.Name)
                return
            end
        end
    end
    AutoDisplay.updateStatus("No open stand fits your guns right now")
end

local AutoOrder = {
    acceptCallEnabled = false,
    acceptCallStatus = "Stopped",
    setAcceptCallStatus = function() end,

    fulfillEnabled = false,
    fulfillStatus = "Stopped",
    setFulfillStatus = function() end,

    -- Digabung jadi 1 toggle: ternyata Seal & Collect itu satu alur
    -- berurutan (seal/ship dulu baru collect), bukan 2 fitur independen.
    -- Nyalain cuma salah satu doang bikin state-nya gak ke-trigger bener.
    sealAndCollectEnabled = false,
    sealStatus = "Stopped",
    setSealStatus = function() end,
    collectPaymentStatus = "Stopped",
    setCollectPaymentStatus = function() end,

    crateNextRetryAt = 0,
    collectNextRetryAt = 0,
    CRATE_ACTION_COOLDOWN = 2,
    CRATE_NEAR_DISTANCE = 10,
    deliverInFlight = false,
    crateFiredFor = nil,

    callConn = nil,
    callBusy = false,
    checkCallStateNow = function() end,
}

function AutoOrder.updateAcceptCallStatus(text)
    AutoOrder.acceptCallStatus = text
    AutoOrder.setAcceptCallStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Accept Call", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoOrder.updateFulfillStatus(text)
    AutoOrder.fulfillStatus = text
    AutoOrder.setFulfillStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Fulfill", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoOrder.updateSealStatus(text)
    AutoOrder.sealStatus = text
    AutoOrder.setSealStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Seal Crate", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoOrder.updateCollectPaymentStatus(text)
    AutoOrder.collectPaymentStatus = text
    AutoOrder.setCollectPaymentStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Collect Payment", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoOrder.getBulkOrder()
    local raw = LocalPlayer:GetAttribute("BulkOrderSave")
    if not raw then return nil end
    local okJ, data = pcall(HttpService.JSONDecode, HttpService, raw)
    return (okJ and type(data) == "table") and data or nil
end

function AutoOrder.isFulfilling()
    if not AutoOrder.fulfillEnabled then return false end
    local order = AutoOrder.getBulkOrder()
    if not order then return false end
    if order.Phase ~= "load" and order.Phase ~= "pickup" then return false end
    return (order.Loaded or 0) < (order.Count or 0)
end

function AutoOrder.countCarriedMatching(gunId, skinId)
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

function AutoOrder.findUnpaintedToolFor(gunId)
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

function AutoOrder.getToyCrate()
    local plot = Plots.mine()
    local root = plot and Plots.root(plot)
    return root and root:FindFirstChild("ToyCrate", true)
end

function AutoOrder.getCrateLoadPrompt()
    local crate = AutoOrder.getToyCrate()
    local frame = crate and crate:FindFirstChild("ToyCrate_Frame")
    return frame and frame:FindFirstChild("LoadPrompt"), crate
end

function AutoOrder.teleportToCrate(toyCrate)
    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    if not hrp then return false end
    local pivot = toyCrate:GetPivot()
    if (hrp.Position - pivot.Position).Magnitude <= AutoOrder.CRATE_NEAR_DISTANCE then
        return true
    end
    hrp.CFrame = pivot * CFrame.new(0, 0, 3)
    task.wait(0.3)
    return true
end

function AutoOrder.getCratePrompt(toyCrate)
    local frame = toyCrate:FindFirstChild("ToyCrate_Frame")
    return frame and frame:FindFirstChild("CratePrompt")
end

-- FIX (terbukti via standalone test): jangan fire prompt begitu nyampe
-- lokasi -- box/animasi crate butuh waktu buat "turun"/siap dulu. Poll
-- CratePrompt.Enabled sampe true (bukan nunggu attribute Phase string
-- yang ternyata gak reliable), baru fire. Pake data yang udah ada,
-- bukan nebak attribute loading baru.
function AutoOrder.waitForCratePromptReady(toyCrate, timeoutSec)
    timeoutSec = timeoutSec or 6
    local elapsed = 0
    while elapsed < timeoutSec do
        local prompt = AutoOrder.getCratePrompt(toyCrate)
        if prompt and prompt.Enabled then
            return prompt
        end
        task.wait(0.2)
        elapsed += 0.2
    end
    return AutoOrder.getCratePrompt(toyCrate)
end

function AutoOrder.leaveCrateUI()
    local crateUI = LocalPlayer.PlayerGui:FindFirstChild("CrateUI")
    if not crateUI then return false end
    local leaveBtn = Shared.findButtonByNameAndText(crateUI, "TextButton", "LEAVE")
    if leaveBtn then
        Shared.clickButton(leaveBtn)
        task.wait(0.4)
        return true
    end
    return false
end

-- FIX: crateFiredFor cuma di-"lock" kalau prompt beneran ketemu & difire
-- di attempt ini. Versi lama nge-assign crateFiredFor = fireKey SEBELUM
-- tau hasil InvokeServer-nya sukses/gagal -- kalau invoke ditolak server
-- (misal server belum nganggep minigame selesai), attempt berikutnya
-- dengan fireKey yang sama persis (BulkOrderSave attribute belum berubah)
-- bakal skip fire prompt lagi selama-lamanya -> macet diem di situ.
function AutoOrder.doOneCrateActionAttempt(actionPhase)
    local action = (actionPhase == "sealing") and "close" or (actionPhase == "delivery") and "open" or nil
    if not action then
        AutoOrder.updateSealStatus("Unknown phase: " .. tostring(actionPhase))
        return false
    end

    local toyCrate = AutoOrder.getToyCrate()
    if not toyCrate then
        AutoOrder.updateSealStatus("ToyCrate not found")
        return false
    end

    if not AutoOrder.teleportToCrate(toyCrate) then
        AutoOrder.updateSealStatus("HRP not found")
        return false
    end

    local fireKey = actionPhase .. ":" .. tostring(LocalPlayer:GetAttribute("BulkOrderSave"))
    local firedThisAttempt = false
    if AutoOrder.crateFiredFor ~= fireKey then
        local prompt = AutoOrder.waitForCratePromptReady(toyCrate, 6)
        if prompt then
            pcall(fireproximityprompt, prompt)
            task.wait(0.5)
            firedThisAttempt = true
        end
    end

    local okI, success = pcall(function()
        return CrateAction:InvokeServer(action)
    end)

    if okI and success then
        AutoOrder.updateSealStatus(("Invoked '%s'"):format(action))
        AutoOrder.crateFiredFor = nil
        task.wait(0.3)
        AutoOrder.leaveCrateUI()
        return true
    end

    -- Invoke gagal: cuma "lock" fireKey ini kalau kita beneran berhasil
    -- fire prompt-nya attempt ini. Kalau prompt gak ketemu sama sekali
    -- (nil), reset ke nil biar attempt berikutnya nyoba fire lagi juga.
    if firedThisAttempt then
        AutoOrder.crateFiredFor = fireKey
    else
        AutoOrder.crateFiredFor = nil
    end
    AutoOrder.updateSealStatus(("Invoke '%s' failed/rejected"):format(action))
    return false
end

function AutoOrder.doOneCrateCollectAttempt()
    local toyCrate = AutoOrder.getToyCrate()
    if not toyCrate then
        AutoOrder.updateCollectPaymentStatus("ToyCrate not found")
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
        AutoOrder.updateCollectPaymentStatus("Waiting for CollectPrompt")
        return false
    end

    if not AutoOrder.teleportToCrate(toyCrate) then
        AutoOrder.updateCollectPaymentStatus("HRP not found")
        return false
    end

    local okP = pcall(fireproximityprompt, prompt)
    if not okP then
        AutoOrder.updateCollectPaymentStatus("fireproximityprompt failed")
        return false
    end
    task.wait(0.4)

    AutoOrder.updateCollectPaymentStatus("Collected payment")
    AutoOrder.leaveCrateUI()
    return true
end

function AutoOrder.deliverOneToCrate()
    if AutoOrder.deliverInFlight then
        return false
    end

    local prompt, crate = AutoOrder.getCrateLoadPrompt()
    if not (prompt and crate) then
        AutoOrder.updateFulfillStatus("LoadPrompt/ToyCrate not found")
        return false
    end
    if not prompt.Enabled then
        AutoOrder.updateFulfillStatus("LoadPrompt not enabled yet (crate mungkin lagi dipake/full)")
        return false
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    if not hrp then
        AutoOrder.updateFulfillStatus("HRP not found")
        return false
    end

    AutoOrder.deliverInFlight = true
    hrp.CFrame = crate:GetPivot() * CFrame.new(0, 0, 3)
    task.wait(0.3)
    local okP = pcall(fireproximityprompt, prompt)
    task.wait(math.max(prompt.HoldDuration or 0, 0) + 0.5)
    AutoOrder.deliverInFlight = false

    return okP
end

function AutoOrder.orderStep(gunId, skinId)
    if AutoOrder.countCarriedMatching(gunId, skinId) > 0 then
        return "deliver"
    end

    local tool = AutoOrder.findUnpaintedToolFor(gunId)
    if tool then
        if skinId and AutoPaint.findOwnedSkinById(skinId) then
            return "paint"
        end
        return "skin_missing"
    end

    return "build"
end

function AutoOrder.handleCratePhaseWithCooldown(actionPhase)
    if os.clock() < AutoOrder.crateNextRetryAt then
        AutoOrder.updateSealStatus(("Crate action cooldown (%.0fs)"):format(AutoOrder.crateNextRetryAt - os.clock()))
        return
    end

    if AutoOrder.doOneCrateActionAttempt(actionPhase) then
        AutoOrder.crateNextRetryAt = os.clock() + AutoOrder.CRATE_ACTION_COOLDOWN
    else
        AutoOrder.crateNextRetryAt = os.clock() + AutoOrder.CRATE_ACTION_COOLDOWN
    end
end

function AutoOrder.doOneFulfillAttempt()
    local order = AutoOrder.getBulkOrder()
    if not order then
        AutoOrder.updateFulfillStatus("No active order")
        return
    end

    local phase = order.Phase
    if phase ~= "load" and phase ~= "pickup" then
        AutoOrder.updateFulfillStatus("Phase: " .. tostring(phase) .. " (not load)")
        return
    end

    if (order.Loaded or 0) >= (order.Count or 0) then
        AutoOrder.updateFulfillStatus(("Order filled (%d/%d), waiting for seal"):format(order.Loaded or 0, order.Count or 0))
        return
    end

    local gunId, skinId = order.Gun, order.Skin
    local step = AutoOrder.orderStep(gunId, skinId)

    if step == "deliver" then
        AutoOrder.updateFulfillStatus(("Delivering %s (%d/%d)"):format(gunId, order.Loaded or 0, order.Count or 0))
        AutoOrder.deliverOneToCrate()
    elseif step == "paint" then
        local tool = AutoOrder.findUnpaintedToolFor(gunId)
        local skin = AutoPaint.findOwnedSkinById(skinId)
        AutoOrder.updateFulfillStatus(("Painting %s -> %s"):format(gunId, skinId))
        AutoPaint.paintTool(tool, skin)
    elseif step == "skin_missing" then
        AutoOrder.updateFulfillStatus(("Skin '%s' not owned"):format(tostring(skinId)))
    else
        AutoOrder.updateFulfillStatus(("Building %s (%s)"):format(gunId, tostring(skinId)))
        AutoBuild.patchAllStages()
        if AutoBuild.openBench() then
            AutoBuild.startBuildForGun(gunId)
            AutoBuild.waitForBuildResult(8)
            AutoBuild.clickFinishButton()
        end
    end
end

-- FIX (terbukti via standalone test): Phase string dari BulkOrderSave
-- TIDAK RELIABLE -- order bisa Loaded==Count tapi Phase masih "load"
-- selamanya (gak auto pindah ke "sealing"). Jangan gantungin logic ke
-- string phase itu lagi. Cukup cek Loaded >= Count buat nganggep order
-- siap diseal; detail "udah siap diinteract apa belum" dihandle di
-- waitForCratePromptReady (poll CratePrompt.Enabled), bukan di sini.
function AutoOrder.doOneSealAttempt()
    local order = AutoOrder.getBulkOrder()
    if not order then
        AutoOrder.crateNextRetryAt = 0
        AutoOrder.updateSealStatus("No active order")
        return
    end

    local loaded, count = order.Loaded or 0, order.Count or 0
    local phase = order.Phase

    if phase == "delivery" or phase == "shipped" then
        AutoOrder.handleCratePhaseWithCooldown("delivery")
    elseif phase == "sealing" or (count > 0 and loaded >= count) then
        AutoOrder.handleCratePhaseWithCooldown("sealing")
    else
        AutoOrder.crateNextRetryAt = 0
        AutoOrder.updateSealStatus(("Loading order (%d/%d)"):format(loaded, count))
    end
end

function AutoOrder.doOneCollectPaymentAttempt()
    if os.clock() < AutoOrder.collectNextRetryAt then
        AutoOrder.updateCollectPaymentStatus(("Cooldown (%.0fs)"):format(AutoOrder.collectNextRetryAt - os.clock()))
        return
    end

    AutoOrder.doOneCrateCollectAttempt()
    AutoOrder.collectNextRetryAt = os.clock() + AutoOrder.CRATE_ACTION_COOLDOWN
end

-- Gabungan seal + collect dalam 1 attempt: seal dulu (kalau order udah
-- penuh), lalu coba collect juga di cycle yang sama. Dua-duanya emang
-- satu alur berurutan, bukan 2 fitur yang bisa jalan sendiri-sendiri.
function AutoOrder.doOneSealAndCollectAttempt()
    AutoOrder.doOneSealAttempt()
    AutoOrder.doOneCollectPaymentAttempt()
end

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
        if AutoOrder.callBusy then return false end
        AutoOrder.callBusy = true
        local ok2, success = pcall(function()
            return BulkOrderAction:InvokeServer(action)
        end)
        AutoOrder.callBusy = false
        return ok2 and success == true
    end

    local function onBulkOrderStateChanged()
        if not AutoOrder.acceptCallEnabled then return end
        local state = BulkOrderCall:GetAttribute("State")

        if state == "ringing" then
            AutoOrder.updateAcceptCallStatus("Incoming call, answering...")
            AutoOrder.updateAcceptCallStatus(invokeCallAction("answer") and "Call answered, waiting for offer..." or "Answer failed")
        elseif state == "talking" and BulkOrderCall:GetAttribute("Talking") == LocalPlayer.UserId then
            AutoOrder.updateAcceptCallStatus("Accepting deal...")
            AutoOrder.updateAcceptCallStatus(invokeCallAction("accept") and "Deal accepted" or "Accept failed")
        end
    end

    AutoOrder.checkCallStateNow = onBulkOrderStateChanged
    AutoOrder.callConn = BulkOrderCall:GetAttributeChangedSignal("State"):Connect(onBulkOrderStateChanged)
end)

local AutoCollectCash = {}

function AutoCollectCash.set(enabled)
    local ok2, result = pcall(function()
        return DartsAction:InvokeServer("setting", "NoAutoCollect", not enabled)
    end)
    return ok2 and result == true
end

local AutoCollectTill = {
    enabled = false,
    status = "Stopped",
    setStatus = function() end,
    COLLECT_CASH_THRESHOLD = 1000,
    COLLECT_RETRY_INTERVAL = 5,
    nextCollectAt = 0,
    cachedTill = nil,
    cachedTillPlotId = nil,
}

function AutoCollectTill.updateStatus(text)
    AutoCollectTill.status = text
    AutoCollectTill.setStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Collect Till", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoCollectTill.currentCash()
    local leaderstats = LocalPlayer:FindFirstChild("leaderstats")
    local cashStat = leaderstats and leaderstats:FindFirstChild("Cash")
    return cashStat and cashStat.Value or 0
end

function AutoCollectTill.getTill(plot, plotId)
    if AutoCollectTill.cachedTill and AutoCollectTill.cachedTillPlotId == plotId and AutoCollectTill.cachedTill.Parent then
        return AutoCollectTill.cachedTill
    end
    AutoCollectTill.cachedTill = plot:FindFirstChild("ToyTill", true)
    AutoCollectTill.cachedTillPlotId = plotId
    return AutoCollectTill.cachedTill
end

function AutoCollectTill.doOneAttempt()
    local cash = AutoCollectTill.currentCash()
    if cash < AutoCollectTill.COLLECT_CASH_THRESHOLD then
        AutoCollectTill.updateStatus("Waiting (" .. money(cash) .. " / " .. money(AutoCollectTill.COLLECT_CASH_THRESHOLD) .. ")")
        return
    end

    local plotId = LocalPlayer:GetAttribute("PlotId")
    local plot = workspace.Plots:FindFirstChild("Plot" .. tostring(plotId))
    if not plot then
        AutoCollectTill.updateStatus("Plot not found")
        return
    end

    local till = AutoCollectTill.getTill(plot, plotId)
    if not till then
        AutoCollectTill.updateStatus("ToyTill not found")
        return
    end

    local prompt = till:FindFirstChildWhichIsA("ProximityPrompt", true)
    if not prompt then
        AutoCollectTill.updateStatus("Prompt not found")
        return
    end

    local character = LocalPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    if not hrp then
        AutoCollectTill.updateStatus("HRP not found")
        return
    end

    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid and humanoid.MoveDirection.Magnitude > 0 then
        AutoCollectTill.updateStatus("Skipped (character moving)")
        return
    end

    hrp.CFrame = till:GetPivot() * CFrame.new(0, 0, 3)
    task.wait(0.3)
    pcall(fireproximityprompt, prompt)
    AutoCollectTill.updateStatus("Collected at " .. money(cash))
end

local AutoUpgrade = {
    toolEnabled = false,
    toolStatus = "Stopped",
    setToolStatus = function() end,
    toolExcluded = {},

    shopEnabled = false,
    shopStatus = "Stopped",
    setShopStatus = function() end,
    shopExcluded = {},

    staffEnabled = false,
    staffStatus = "Stopped",
    setStaffStatus = function() end,
    staffExcluded = {},

    UPGRADE_CALL_COOLDOWN = 0.25,
    toolNextRetryAt = 0,
    shopNextRetryAt = 0,
    staffNextRetryAt = 0,
}

function AutoUpgrade.updateToolStatus(text)
    AutoUpgrade.toolStatus = text
    AutoUpgrade.setToolStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Tool Upgrades", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoUpgrade.updateShopStatus(text)
    AutoUpgrade.shopStatus = text
    AutoUpgrade.setShopStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Store Upgrades", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoUpgrade.updateStaffStatus(text)
    AutoUpgrade.staffStatus = text
    AutoUpgrade.setStaffStatus(text)
    if text:find("stopped", 1, true) then
        pcall(function() WindUI:Notify({ Title = "Auto Staff Training", Content = text, Icon = "info", Duration = 3 }) end)
    end
end

function AutoUpgrade.upgradableToolList()
    local list = {}
    for _, tool in ipairs(AutoUpgrade.ToolUpgradesCfg.List) do
        if not AutoUpgrade.toolExcluded[tool.Id] then
            local maxLv = AutoUpgrade.ToolUpgradesCfg.maxLevel(tool.Id)
            if AutoUpgrade.ToolUpgradesCfg.level(LocalPlayer, tool.Id) < maxLv then
                table.insert(list, tool)
            end
        end
    end
    return list
end

function AutoUpgrade.doOneToolAttempt()
    if os.clock() < AutoUpgrade.toolNextRetryAt then return end

    local candidates = AutoUpgrade.upgradableToolList()
    if #candidates == 0 then
        AutoUpgrade.updateToolStatus("All tools maxed")
        AutoUpgrade.toolEnabled = false
        return
    end

    for _, tool in ipairs(candidates) do
        local okI, success = pcall(function()
            return AutoUpgrade.UpgradeTool:InvokeServer(tool.Id)
        end)
        if okI and success then
            AutoUpgrade.updateToolStatus("Upgraded " .. tool.Id)
            AutoUpgrade.toolNextRetryAt = os.clock() + AutoUpgrade.UPGRADE_CALL_COOLDOWN
            return
        end
    end

    AutoUpgrade.updateToolStatus("Stopped (no affordable tool upgrade left)")
    AutoUpgrade.toolEnabled = false
end

function AutoUpgrade.upgradableShopList()
    local list = {}
    for _, upgrade in ipairs(AutoUpgrade.ShopUpgradesCfg.List) do
        if not AutoUpgrade.shopExcluded[upgrade.Id] then
            local maxLv = AutoUpgrade.ShopUpgradesCfg.maxLevel(upgrade.Id)
            if AutoUpgrade.ShopUpgradesCfg.level(upgrade.Id, LocalPlayer) < maxLv then
                table.insert(list, upgrade)
            end
        end
    end
    return list
end

function AutoUpgrade.doOneShopAttempt()
    if os.clock() < AutoUpgrade.shopNextRetryAt then return end

    local candidates = AutoUpgrade.upgradableShopList()
    if #candidates == 0 then
        AutoUpgrade.updateShopStatus("All store upgrades maxed")
        AutoUpgrade.shopEnabled = false
        return
    end

    local lastReason = "Can't upgrade"
    for _, upgrade in ipairs(candidates) do
        local okI, success, reason = pcall(function()
            return AutoUpgrade.UpgradeShop:InvokeServer(upgrade.Id)
        end)
        if okI and success then
            AutoUpgrade.updateShopStatus("Upgraded " .. upgrade.Id)
            AutoUpgrade.shopNextRetryAt = os.clock() + AutoUpgrade.UPGRADE_CALL_COOLDOWN
            return
        end
        if okI then
            lastReason = reason == "far" and "far"
                or (reason == "darts" and "darts" or "Can't upgrade")
            if reason == "far" then
                break
            end
        end
    end

    local msg = (lastReason == "far" and "Too far from upgrade counter")
        or (lastReason == "darts" and "Not enough darts for any upgrade")
        or "Stopped (not enough cash for any upgrade)"
    AutoUpgrade.updateShopStatus(msg)
    AutoUpgrade.shopEnabled = false
end

function AutoUpgrade.upgradableStaffSkillList()
    local list = {}
    for _, staff in ipairs(AutoUpgrade.StaffTrainingCfg.List) do
        if not AutoUpgrade.staffExcluded[staff.Id]
            and AutoUpgrade.StaffTrainingCfg.hired(staff.Id, LocalPlayer) then
            for _, skill in ipairs(staff.Skills) do
                local maxLv = #skill.Value
                if AutoUpgrade.StaffTrainingCfg.level(staff.Id, skill.Id, LocalPlayer) < maxLv then
                    table.insert(list, { staffId = staff.Id, skillId = skill.Id })
                end
            end
        end
    end
    return list
end

function AutoUpgrade.doOneStaffAttempt()
    if os.clock() < AutoUpgrade.staffNextRetryAt then return end

    local candidates = AutoUpgrade.upgradableStaffSkillList()
    if #candidates == 0 then
        AutoUpgrade.updateStaffStatus("All hired staff fully trained")
        AutoUpgrade.staffEnabled = false
        return
    end

    for _, cand in ipairs(candidates) do
        local okI, success = pcall(function()
            return AutoUpgrade.TrainStaff:InvokeServer(cand.staffId, cand.skillId)
        end)
        if okI and success then
            AutoUpgrade.updateStaffStatus(("Trained %s.%s"):format(cand.staffId, cand.skillId))
            AutoUpgrade.staffNextRetryAt = os.clock() + AutoUpgrade.UPGRADE_CALL_COOLDOWN
            return
        end
    end

    AutoUpgrade.updateStaffStatus("Stopped (no affordable training left)")
    AutoUpgrade.staffEnabled = false
end

local okUpgradeDeps, upgradeDepsErr = pcall(function()
    local StandShop = ReplicatedStorage:WaitForChild("StandShop")
    AutoUpgrade.ToolUpgradesCfg = require(GunAssembly:WaitForChild("ToolUpgrades"))
    AutoUpgrade.ShopUpgradesCfg = require(StandShop:WaitForChild("ShopUpgrades"))
    AutoUpgrade.StaffTrainingCfg = require(StandShop:WaitForChild("StaffTraining"))
    AutoUpgrade.UpgradeTool = GunAssembly:WaitForChild("UpgradeTool")
    AutoUpgrade.UpgradeShop = StandShop:WaitForChild("UpgradeShop")
    AutoUpgrade.TrainStaff = StandShop:WaitForChild("TrainStaff")
end)
if not okUpgradeDeps then
    warn("[AutoUpgrade] Dependencies gagal di-load: " .. tostring(upgradeDepsErr))
end

local function spawnBuildAttempt()
    if Shared.benchBusy then return end
    Shared.benchBusy = true
    task.spawn(function()
        local okB, errB = pcall(AutoBuild.doOneAttempt)
        if not okB then
            warn("[AutoBuild] " .. tostring(errB))
        end
        Shared.benchBusy = false
    end)
end

local function spawnFulfillAttempt()
    if Shared.benchBusy then return end
    Shared.benchBusy = true
    task.spawn(function()
        local okF, errF = pcall(AutoOrder.doOneFulfillAttempt)
        if not okF then
            warn("[AutoFulfill] " .. tostring(errF))
        end
        Shared.benchBusy = false
    end)
end

local function runMasterCycle()
    while alive do
        if AutoBuild.enabled or AutoPaint.enabled or AutoAttach.enabled or AutoRoll.enabled
            or AutoDisplay.enabled or AutoOrder.fulfillEnabled or AutoOrder.sealAndCollectEnabled
            or AutoCollectTill.enabled
            or AutoUpgrade.toolEnabled or AutoUpgrade.shopEnabled or AutoUpgrade.staffEnabled then

            if AutoOrder.fulfillEnabled then spawnFulfillAttempt() end

            local busy = Shared.benchBusy

            if AutoBuild.enabled and not busy then spawnBuildAttempt() end
            if AutoPaint.enabled and not busy then AutoPaint.doOneAttempt() end
            if AutoAttach.enabled and not busy then AutoAttach.doOneAttempt() end
            if AutoOrder.sealAndCollectEnabled and not busy then AutoOrder.doOneSealAndCollectAttempt() end
            if AutoRoll.enabled and not busy and os.clock() >= AutoRoll.nextRollAt then
                local selfManaged = AutoRoll.doOneAttempt()
                if not selfManaged then
                    AutoRoll.nextRollAt = os.clock() + AutoRoll.currentCooldown()
                end
            end
            if AutoDisplay.enabled and not busy and os.clock() >= AutoDisplay.nextDisplayAt then
                AutoDisplay.doOneAttempt()
                AutoDisplay.nextDisplayAt = os.clock() + AutoDisplay.DISPLAY_RETRY_INTERVAL
            end
            if AutoCollectTill.enabled and not busy and os.clock() >= AutoCollectTill.nextCollectAt then
                AutoCollectTill.doOneAttempt()
                AutoCollectTill.nextCollectAt = os.clock() + AutoCollectTill.COLLECT_RETRY_INTERVAL
            end
            if AutoUpgrade.toolEnabled and not busy then AutoUpgrade.doOneToolAttempt() end
            if AutoUpgrade.shopEnabled and not busy then AutoUpgrade.doOneShopAttempt() end
            if AutoUpgrade.staffEnabled and not busy then AutoUpgrade.doOneStaffAttempt() end

            task.wait(0.3)
        else
            task.wait(1)
        end
    end
end
task.spawn(runMasterCycle)

local UI = {}

function UI.icon(...)
    for _, name in ipairs({ ... }) do
        local okI, found = pcall(WindUI.Creator.Icon, name)
        if okI and found then return name end
    end
    return "info"
end

function UI.pickValue(v)
    if type(v) == "table" then v = v.Title or v.Name or v[1] end
    return tostring(v)
end

function UI.section(tab, title, iconName)
    return tab:Section({ Title = title, Icon = UI.icon(iconName), Box = true, BoxBorder = true, Opened = false })
end

function UI.openSection(tab, title, iconName)
    return tab:Section({ Title = title, Icon = UI.icon(iconName), Box = true, BoxBorder = true, Opened = true })
end

function UI.copyLink(name, link)
    pcall(function() setclipboard(link) end)
    WindUI:Notify({ Title = name, Content = "Link copied to clipboard!", Icon = "check", Duration = 2 })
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
    Folder = HUB_NAME,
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
Tabs.Home = Window:Tab({ Title = "Home", Icon = UI.icon("house", "home"),   IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Auto = Window:Tab({ Title = "Main", Icon = UI.icon("wrench", "hammer", "house"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Upgrades = Window:Tab({ Title = "Upgrades", Icon = UI.icon("trending-up", "arrow-up-circle", "wrench"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Misc = Window:Tab({ Title = "Misc", Icon = UI.icon("info"),            IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })

local AboutBox = UI.openSection(Tabs.Home, "Ransblox Scripts", "user")
AboutBox:Paragraph({
    Title = "Welcome!",
    Desc = "I make Roblox script showcases on YouTube and run a free script hub. "
        .. "New scripts drop on the channel and the website, so subscribe to catch them first.",
})

local FreeBox = UI.openSection(Tabs.Home, "100% Free Script", "shield-check")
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

local LinkBox = UI.openSection(Tabs.Home, "Official Links", "link")
local LinkGroup = LinkBox:Group()
LinkGroup:Button({
    Title = "YouTube", Desc = "Ransblox Scripts - subscribe for more scripts", Icon = "youtube",
    Color = "Red",
    Callback = function() UI.copyLink("YouTube", YT_LINK) end,
})
LinkGroup:Button({
    Title = "Website", Desc = "ransblox.net - script hub & request page", Icon = "globe",
    Callback = function() UI.copyLink("Website", WEB_LINK) end,
})

local AutoBuildBox = UI.section(Tabs.Auto, "Auto Build", "wrench")

local recommendedGunId = AutoBuild.selectedGunId

local function gunDropdownValues()
    local values = {}
    for _, gunId in ipairs(AutoBuild.listOwnedGunIds()) do
        table.insert(values, gunId == recommendedGunId and (gunId .. AutoBuild.RECOMMEND_SUFFIX) or gunId)
    end
    return values
end

local function stripRecommendSuffix(s)
    if s:sub(-#AutoBuild.RECOMMEND_SUFFIX) == AutoBuild.RECOMMEND_SUFFIX then
        return s:sub(1, -#AutoBuild.RECOMMEND_SUFFIX - 1)
    end
    return s
end

AutoBuildBox:Dropdown({
    Title = "Target Gun",
    Flag = "AutoBuildTargetGun",
    Desc = "Gun to build.",
    Values = gunDropdownValues(),
    Value = recommendedGunId and (recommendedGunId .. AutoBuild.RECOMMEND_SUFFIX) or nil,
    Callback = function(v)
        AutoBuild.selectedGunId = stripRecommendSuffix(UI.pickValue(v))
        AutoBuild.skippedGuns = {}
    end,
})

AutoBuildBox:Toggle({
    Title = "Auto Build",
    Desc = "Builds the gun selected above.",
    Value = false,
    Callback = function(v)
        AutoBuild.enabled = v
        AutoBuild.updateStatus(v and "Queued" or "Stopped")
    end,
})

local AutoPaintBox = UI.section(Tabs.Auto, "Auto Paint", "palette")

local EMPTY_LABEL = "No skin found"
local LOCK_ICON = UI.icon("lock", "lock-keyhole")
local skinLabels, defaultLabel = {}, nil
local okSkins, skinErr = pcall(function() skinLabels, defaultLabel = AutoPaint.buildSkinOptions(LOCK_ICON) end)
local shownLabels = #skinLabels > 0 and skinLabels or { EMPTY_LABEL }
restoreIdentity()

local okDD, PaintSkinDropdown = pcall(function()
    return AutoPaintBox:Dropdown({
        Title = "Target Skin",
        Flag = "AutoPaintTargetSkin",
        Desc = "Skins with a lock icon are locked.",
        Values = shownLabels,
        Value = defaultLabel or UI.pickValue(shownLabels[1]),
        Callback = function(v)
            AutoPaint.applySkinLabel(UI.pickValue(v))
        end,
    })
end)
local ddErr
if not okDD then
    ddErr = tostring(PaintSkinDropdown) .. " (identity " .. tostring(currentId()) .. ", base " .. tostring(BASE_ID) .. ")"
    warn("[AutoPaint] Target Skin dropdown failed: " .. ddErr)
    PaintSkinDropdown = nil
end
if defaultLabel and not AutoPaint.selectedSkinId then AutoPaint.applySkinLabel(defaultLabel) end

AutoPaintBox:Toggle({
    Title = "Auto Paint",
    Desc = "Paints unpainted guns with the selected skin.",
    Value = false,
    Callback = function(v)
        AutoPaint.enabled = v
        AutoPaint.updateStatus(v and "Queued" or "Stopped")
    end,
})

local paintInitErr = (not okSkins and ("Skin scan: " .. tostring(skinErr)))
    or (ddErr and ("Dropdown: " .. ddErr))
    or nil
if paintInitErr then
    WindUI:Notify({ Title = "Auto Paint", Content = "Skin list failed (error copied to clipboard)", Icon = "x", Duration = 4 })
    pcall(setclipboard, "[AutoPaint] " .. paintInitErr)
end

local AutoAttachBox = UI.section(Tabs.Auto, "Auto Attachment", "wrench")

AutoAttachBox:Dropdown({
    Title = "Minimum Rarity",
    Flag = "AutoAttachMinRarity",
    Desc = "Lowest rarity to use.",
    Values = AutoAttach.RARITY_ORDER,
    Value = AutoAttach.selectedMinRarity,
    Callback = function(v)
        AutoAttach.selectedMinRarity = UI.pickValue(v)
    end,
})

AutoAttachBox:Toggle({
    Title = "Auto Attachment",
    Desc = "Fits attachments onto your guns.",
    Value = false,
    Callback = function(v)
        AutoAttach.enabled = v
        AutoAttach.updateStatus(v and "Queued" or "Stopped")
    end,
})

local AutoRollBox = UI.section(Tabs.Auto, "Auto Roll Attachment", "sparkles")

AutoRollBox:Paragraph({
    Title = "Heads up",
    Desc = "No teleport on purpose, it rolls via direct invoke. For auto-burn by rarity, use the game's own Case Upgrades menu.",
})

AutoRollBox:Toggle({
    Title = "Auto Roll",
    Desc = "Rolls the attachment case repeatedly.",
    Value = false,
    Callback = function(v)
        AutoRoll.enabled = v
        if v then AutoRoll.nextRollAt = 0 end
        AutoRoll.updateStatus(v and "Queued" or "Stopped")
    end,
})

local AutoDisplayBox = UI.section(Tabs.Auto, "Auto Display", "layout-grid")

AutoDisplayBox:Toggle({
    Title = "Auto Display",
    Desc = "Displays owned guns on your empty display stands.",
    Value = false,
    Callback = function(v)
        AutoDisplay.enabled = v
        if v then AutoDisplay.nextDisplayAt = 0 end
        AutoDisplay.updateStatus(v and "Queued" or "Stopped")
    end,
})

local AutoOrderBox = UI.section(Tabs.Auto, "Auto Complete Order", "package")

AutoOrderBox:Toggle({
    Title = "Auto Accept Call",
    Desc = "Answers incoming order calls and accepts the deal.",
    Value = false,
    Callback = function(v)
        AutoOrder.acceptCallEnabled = v
        AutoOrder.updateAcceptCallStatus(v and "Queued" or "Stopped")
        if v then AutoOrder.checkCallStateNow() end
    end,
})

AutoOrderBox:Toggle({
    Title = "Auto Fulfill",
    Desc = "Builds, paints, and delivers the order to the crate.",
    Value = false,
    Callback = function(v)
        AutoOrder.fulfillEnabled = v
        AutoOrder.updateFulfillStatus(v and "Queued" or "Stopped")
    end,
})

AutoOrderBox:Toggle({
    Title = "Auto Seal & Collect",
    Desc = "Seals the crate once the order is full, then collects payment -- one flow, not two.",
    Value = false,
    Callback = function(v)
        AutoOrder.sealAndCollectEnabled = v
        AutoOrder.updateSealStatus(v and "Queued" or "Stopped")
        AutoOrder.updateCollectPaymentStatus(v and "Queued" or "Stopped")
    end,
})

local AutoCollectTillBox = UI.section(Tabs.Auto, "Auto Collect Till", "coins")

AutoCollectTillBox:Paragraph({
    Title = "Heads up",
    Desc = "Collects at " .. money(AutoCollectTill.COLLECT_CASH_THRESHOLD) .. "+, every " .. AutoCollectTill.COLLECT_RETRY_INTERVAL .. "s. Skips while bench is busy (Build/Fulfill).",
})

local AutoCollectTillStatusP = AutoCollectTillBox:Paragraph({
    Title = "Status",
    Desc = AutoCollectTill.status,
})
AutoCollectTill.setStatus = function(text)
    pcall(function() AutoCollectTillStatusP:SetDesc(text) end)
end

AutoCollectTillBox:Toggle({
    Title = "Auto Collect Till",
    Desc = "Collects cash at the till.",
    Value = false,
    Callback = function(v)
        AutoCollectTill.enabled = v
        if v then AutoCollectTill.nextCollectAt = 0 end
        AutoCollectTill.updateStatus(v and "Queued" or "Stopped")
    end,
})

local AutoToolUpgradeBox = UI.section(Tabs.Upgrades, "Auto Tool Upgrades", "wrench")
local AutoToolUpgradeStatusP = AutoToolUpgradeBox:Paragraph({ Title = "Status", Desc = AutoUpgrade.toolStatus })
AutoUpgrade.setToolStatus = function(text)
    pcall(function() AutoToolUpgradeStatusP:SetDesc(text) end)
end

local toolCategoryNames, toolNameToId = {}, {}
if okUpgradeDeps then
    for _, tool in ipairs(AutoUpgrade.ToolUpgradesCfg.List) do
        local label = tool.Name or tool.Id
        table.insert(toolCategoryNames, label)
        toolNameToId[label] = tool.Id
    end
end

AutoToolUpgradeBox:Dropdown({
    Title = "Tools to Upgrade",
    Flag = "AutoToolCategories",
    Desc = "Uncheck a tool to exclude it from Auto Tool Upgrades.",
    Values = toolCategoryNames,
    Value = toolCategoryNames,
    Multi = true,
    Callback = function(selected)
        local selectedSet = {}
        for _, label in ipairs(selected) do
            local id = toolNameToId[UI.pickValue(label)]
            if id then selectedSet[id] = true end
        end
        local newExcluded = {}
        for _, tool in ipairs(AutoUpgrade.ToolUpgradesCfg.List) do
            if not selectedSet[tool.Id] then
                newExcluded[tool.Id] = true
            end
        end
        AutoUpgrade.toolExcluded = newExcluded
    end,
})

AutoToolUpgradeBox:Toggle({
    Title = "Auto Tool Upgrades",
    Desc = "Upgrades selected tools one level at a time, skipping ones you can't afford yet.",
    Value = false,
    Callback = function(v)
        if v and not okUpgradeDeps then
            WindUI:Notify({ Title = "Auto Tool Upgrades", Content = "Not available in this game", Icon = "x", Duration = 3 })
            return
        end
        AutoUpgrade.toolEnabled = v
        if v then AutoUpgrade.toolNextRetryAt = 0 end
        AutoUpgrade.updateToolStatus(v and "Queued" or "Stopped")
    end,
})

local AutoShopUpgradeBox = UI.section(Tabs.Upgrades, "Auto Store Upgrades", "store")
local AutoShopUpgradeStatusP = AutoShopUpgradeBox:Paragraph({ Title = "Status", Desc = AutoUpgrade.shopStatus })
AutoUpgrade.setShopStatus = function(text)
    pcall(function() AutoShopUpgradeStatusP:SetDesc(text) end)
end

local shopCategoryNames, shopNameToId = {}, {}
if okUpgradeDeps then
    for _, upgrade in ipairs(AutoUpgrade.ShopUpgradesCfg.List) do
        local label = upgrade.Name or upgrade.Id
        table.insert(shopCategoryNames, label)
        shopNameToId[label] = upgrade.Id
    end
end

AutoShopUpgradeBox:Dropdown({
    Title = "Categories to Upgrade",
    Flag = "AutoShopCategories",
    Desc = "Uncheck a category to exclude it from Auto Store Upgrades.",
    Values = shopCategoryNames,
    Value = shopCategoryNames,
    Multi = true,
    Callback = function(selected)
        local selectedSet = {}
        for _, label in ipairs(selected) do
            local id = shopNameToId[UI.pickValue(label)]
            if id then selectedSet[id] = true end
        end
        local newExcluded = {}
        for _, upgrade in ipairs(AutoUpgrade.ShopUpgradesCfg.List) do
            if not selectedSet[upgrade.Id] then
                newExcluded[upgrade.Id] = true
            end
        end
        AutoUpgrade.shopExcluded = newExcluded
    end,
})

AutoShopUpgradeBox:Toggle({
    Title = "Auto Store Upgrades",
    Desc = "Upgrades selected store categories one level at a time, skipping ones you can't afford yet.",
    Value = false,
    Callback = function(v)
        if v and not okUpgradeDeps then
            WindUI:Notify({ Title = "Auto Store Upgrades", Content = "Not available in this game", Icon = "x", Duration = 3 })
            return
        end
        AutoUpgrade.shopEnabled = v
        if v then AutoUpgrade.shopNextRetryAt = 0 end
        AutoUpgrade.updateShopStatus(v and "Queued" or "Stopped")
    end,
})

local AutoStaffTrainingBox = UI.section(Tabs.Upgrades, "Auto Staff Training", "users")
local AutoStaffTrainingStatusP = AutoStaffTrainingBox:Paragraph({ Title = "Status", Desc = AutoUpgrade.staffStatus })
AutoUpgrade.setStaffStatus = function(text)
    pcall(function() AutoStaffTrainingStatusP:SetDesc(text) end)
end

local staffCategoryNames, staffNameToId = {}, {}
if okUpgradeDeps then
    for _, staff in ipairs(AutoUpgrade.StaffTrainingCfg.List) do
        local label = staff.Name or staff.Id
        table.insert(staffCategoryNames, label)
        staffNameToId[label] = staff.Id
    end
end

AutoStaffTrainingBox:Dropdown({
    Title = "Staff to Train",
    Flag = "AutoStaffCategories",
    Desc = "Uncheck a staff member to exclude them from Auto Staff Training.",
    Values = staffCategoryNames,
    Value = staffCategoryNames,
    Multi = true,
    Callback = function(selected)
        local selectedSet = {}
        for _, label in ipairs(selected) do
            local id = staffNameToId[UI.pickValue(label)]
            if id then selectedSet[id] = true end
        end
        local newExcluded = {}
        for _, staff in ipairs(AutoUpgrade.StaffTrainingCfg.List) do
            if not selectedSet[staff.Id] then
                newExcluded[staff.Id] = true
            end
        end
        AutoUpgrade.staffExcluded = newExcluded
    end,
})

AutoStaffTrainingBox:Toggle({
    Title = "Auto Staff Training",
    Desc = "Trains selected staff's skills one level at a time, skipping ones you can't afford yet.",
    Value = false,
    Callback = function(v)
        if v and not okUpgradeDeps then
            WindUI:Notify({ Title = "Auto Staff Training", Content = "Not available in this game", Icon = "x", Duration = 3 })
            return
        end
        AutoUpgrade.staffEnabled = v
        if v then AutoUpgrade.staffNextRetryAt = 0 end
        AutoUpgrade.updateStaffStatus(v and "Queued" or "Stopped")
    end,
})

local UIBox = UI.section(Tabs.Misc, "Interface", "palette")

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

local ConfigBox = UI.section(Tabs.Misc, "Config", "save")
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

local function unload()
    if _G.MYGUNSTORE_Unloaded == Window then return end
    _G.MYGUNSTORE_Unloaded = Window
    alive = false
    AutoBuild.enabled = false
    AutoPaint.enabled = false
    AutoAttach.enabled = false
    AutoRoll.enabled = false
    AutoDisplay.enabled = false
    AutoOrder.acceptCallEnabled = false
    AutoOrder.fulfillEnabled = false
    AutoOrder.sealAndCollectEnabled = false
    AutoCollectTill.enabled = false
    AutoUpgrade.toolEnabled = false
    AutoUpgrade.shopEnabled = false
    AutoUpgrade.staffEnabled = false
    pcall(function() if AutoOrder.callConn then AutoOrder.callConn:Disconnect() end end)
    pcall(function() Window:Destroy() end)
    _G.MYGUNSTORE_Unload = nil
end
_G.MYGUNSTORE_Unload = unload

_G.MyGunStore_GetTargetGun = function()
    return AutoBuild.selectedGunId
end

local DangerBox = UI.section(Tabs.Misc, "Script", "power")
DangerBox:Button({
    Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x",
    Callback = unload,
})

Tabs.Misc:Paragraph({ Title = HUB_NAME, Desc = "Made by Ransblox Scripts - " .. VERSION })

if Window.Folder and Window.ConfigManager then
    Window.ConfigManager:CreateConfig("default", true)
end
