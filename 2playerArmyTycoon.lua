local HUB_NAME = "2 Player Army Tycoon"
local VERSION  = "v1.0"
local YT_LINK  = "https://www.youtube.com/@RansbloxScript"
local WEB_LINK = "https://ransblox.net"

if _G.ARMYTYCOON_Unload then pcall(_G.ARMYTYCOON_Unload) end

pcall(function() setclipboard(YT_LINK) end)

local ok, WindUI = pcall(function()
    return loadstring(game:HttpGet("https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"))()
end)
if not ok or not WindUI then return end

local Connections = {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end

-- =====================================================================
-- SERVICES
-- =====================================================================
local Players    = game:GetService("Players")
local CS         = game:GetService("CollectionService")
local RS         = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local lp         = Players.LocalPlayer

local alive = true

-- =====================================================================
-- HELPERS
-- =====================================================================
local function money(n)
    n = math.floor(tonumber(n) or 0)
    local neg = n < 0
    if neg then n = -n end
    local s = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    s = s:gsub("^,", "")
    return (neg and "-$" or "$") .. s
end

local hillOwnedByUs = false

local function getMyPlot()
    local plots = workspace:FindFirstChild("Plots")
    if not plots then return nil end
    for _, plot in ipairs(plots:GetChildren()) do
        if plot:GetAttribute("OwnerUserId") == lp.UserId then return plot end
        for _, side in ipairs(plot:GetChildren()) do
            if side:GetAttribute("OwnerUserId") == lp.UserId then return side end
        end
    end
    return nil
end

local function getCash()
    local ls = lp:FindFirstChild("leaderstats")
    return ls and ls:FindFirstChild("Cash") and ls.Cash.Value or 0
end

local function getPadPrice(part)
    local gui = part:FindFirstChild("ButtonGui")
    local priceLabel = gui and gui:FindFirstChild("PriceRow") and gui.PriceRow:FindFirstChild("Price")
    if not priceLabel then return nil end
    local clean = priceLabel.Text:gsub("[$,]", "")
    return tonumber(clean)
end

-- =====================================================================
-- CAPTURE
-- =====================================================================
local CAPTURE_BURY_DEPTH   = -0.3
local CAPTURE_CHECK_INTERVAL = 1
local captureRunning = true
local captureStatus  = "Stopped"
local setCaptureStatus = function() end

task.spawn(function()
    local okZone, hillZone = pcall(function()
        return workspace:WaitForChild("World", 10):WaitForChild("Hill", 10):WaitForChild("CaptureZone", 10)
    end)
    if not okZone or not hillZone then warn("⚠️ Auto Capture: CaptureZone not found") return end

    local okTeamUtil, TeamUtil = pcall(function() return require(RS:WaitForChild("TeamUtil")) end)

    local function resolveGroundRefPart()
        local okTiers, tier2 = pcall(function()
            return workspace:WaitForChild("World", 10):WaitForChild("Hill", 10)
                :WaitForChild("Tiers", 10):WaitForChild("Tier2", 10)
        end)
        if not okTiers or not tier2 then return nil end
        local children = tier2:GetChildren()
        local refPart = children[17]
        if refPart and refPart:IsA("BasePart") then return refPart end
        return nil
    end

    local groundRefPart = resolveGroundRefPart()

    local function computeCaptureCFrame()
        local horizontal = hillZone.Position
        local groundY = groundRefPart and groundRefPart.Position.Y or horizontal.Y
        return CFrame.new(horizontal.X, groundY - CAPTURE_BURY_DEPTH, horizontal.Z)
    end

    local heartbeatConn = nil
    local function startPinning()
        if heartbeatConn then return end
        heartbeatConn = RunService.Heartbeat:Connect(function()
            local char = lp.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            if hrp then hrp.CFrame = computeCaptureCFrame() end
        end)
    end
    local function stopPinning()
        if heartbeatConn then heartbeatConn:Disconnect() heartbeatConn = nil end
    end

    local lastCharacter = nil
    while alive do
        task.wait(CAPTURE_CHECK_INTERVAL)
        if not captureRunning then
            stopPinning()
            hillOwnedByUs = false
            setCaptureStatus("Stopped")
            continue
        end
        local char = lp.Character
        if not char then continue end
        if char ~= lastCharacter then lastCharacter = char stopPinning() end

        local myTeam = nil
        if okTeamUtil and TeamUtil then
            local okPlot, myPlot = pcall(function() return TeamUtil.plotOfUserId(lp.UserId) end)
            if okPlot and myPlot then
                local okName, name = pcall(function() return TeamUtil.teamName(myPlot) end)
                if okName then myTeam = name end
            end
        end

        local hillState = workspace:GetAttribute("HillState")
        local hillTeam  = workspace:GetAttribute("HillTeam")
        local nowOwned  = hillState == "held" and myTeam ~= nil and hillTeam == myTeam

        if nowOwned then
            hillOwnedByUs = true
            stopPinning()
            setCaptureStatus("Owned")
        else
            hillOwnedByUs = false
            startPinning()
            setCaptureStatus("Not Owned (holding position)")
        end
    end
end)

-- =====================================================================
-- ECONOMY
-- =====================================================================
local buyRunning, collectRunning, airdropRunning, rebirthRunning = true, true, true, true

task.spawn(function()
    while alive do
        if buyRunning then
            local char = lp.Character
            local hrp  = char and char:FindFirstChild("HumanoidRootPart")
            local plot  = getMyPlot()
            if hrp and plot then
                local btns = plot:FindFirstChild("Buttons")
                if btns then
                    for _, part in ipairs(btns:GetChildren()) do
                        if part:IsA("BasePart") then
                            local hasTouch = part:FindFirstChild("TouchInterest")
                                or part:FindFirstChildWhichIsA("TouchTransmitter")
                            if hasTouch then
                                local price = getPadPrice(part)
                                local cash  = getCash()
                                if not price or price <= cash then
                                    hrp.CFrame = part.CFrame + Vector3.new(0, 3, 0)
                                    task.wait(0.5)
                                    task.wait(0.3)
                                end
                            end
                        end
                    end
                end
            end
        end
        task.wait(2)
    end
end)

task.spawn(function()
    while alive do
        if collectRunning then
            local char = lp.Character
            local hrp  = char and char:FindFirstChild("HumanoidRootPart")
            local plot  = getMyPlot()
            if hrp and plot then
                local items = plot:FindFirstChild("Items")
                local cashMachine = items and items:FindFirstChild("CashMachine")
                local pad = cashMachine and cashMachine:FindFirstChild("CollectPad", true)
                if pad and pad:IsA("BasePart") then
                    hrp.CFrame = pad.CFrame + Vector3.new(0, 3, 0)
                    task.wait(0.4)
                end
            end
        end
        task.wait(1.5)
    end
end)

task.spawn(function()
    while alive do
        if airdropRunning then
            local char = lp.Character
            local hrp  = char and char:FindFirstChild("HumanoidRootPart")
            if hrp then
                for _, crate in ipairs(CS:GetTagged("AirdropCrate")) do
                    if crate:IsDescendantOf(workspace) then
                        local prompt = crate:FindFirstChildWhichIsA("ProximityPrompt", true)
                        if prompt then
                            local targetCF = crate:IsA("BasePart") and (crate.CFrame + Vector3.new(0,3,0)) or (crate:GetPivot() + Vector3.new(0,3,0))
                            hrp.CFrame = targetCF
                            task.wait(0.3)
                            fireproximityprompt(prompt)
                            task.wait(0.3)
                        end
                    end
                end
            end
        end
        task.wait(2)
    end
end)

task.spawn(function()
    local uiRemotes       = RS:WaitForChild("UIRemotes")
    local rebirthInfoRemote = uiRemotes:WaitForChild("RebirthInfo")
    local rebirthRemote     = uiRemotes:WaitForChild("Rebirth")
    while alive do
        task.wait(3)
        if rebirthRunning then
            local okInfo, info = pcall(function() return rebirthInfoRemote:InvokeServer() end)
            if okInfo and type(info) == "table" then
                local canRebirth = (not info.Maxed)
                    and info.AllBought
                    and (info.Cash or 0) >= (info.Price or math.huge)
                if canRebirth then pcall(function() return rebirthRemote:InvokeServer() end) end
            end
        end
    end
end)

-- =====================================================================
-- REWARDS
-- =====================================================================
local spinRunning, rewardRunning = true, true
local rewardsStatus    = "Idle"
local setRewardsStatus = function() end

task.spawn(function()
    local uiRemotes  = RS:WaitForChild("UIRemotes")
    local spinRemote = uiRemotes:WaitForChild("SpinWheel")
    while alive do
        task.wait(5)
        if spinRunning then
            local freeSpinAt = lp:GetAttribute("FreeSpinAt") or 0
            local spinsLeft  = lp:GetAttribute("Spins") or 0
            local canSpin    = (freeSpinAt - workspace:GetServerTimeNow() <= 0) or (spinsLeft > 0)
            if canSpin then
                local ok2 = pcall(function() return spinRemote:InvokeServer() end)
                if ok2 then setRewardsStatus("Spun the wheel") end
            end
        end
    end
end)

task.spawn(function()
    local uiRemotes         = RS:WaitForChild("UIRemotes")
    local rewardsInfoRemote = uiRemotes:WaitForChild("RewardsInfo")
    local dailyClaimRemote  = uiRemotes:WaitForChild("DailyClaim")
    local playClaimRemote   = uiRemotes:WaitForChild("PlayClaim")
    local questClaimRemote  = uiRemotes:WaitForChild("QuestClaim")
    while alive do
        task.wait(10)
        if not rewardRunning then continue end
        local okInfo, info = pcall(function() return rewardsInfoRemote:InvokeServer() end)
        if okInfo and type(info) == "table" then
            if info.Daily and info.Daily.Claimable then
                local ok2 = pcall(function() return dailyClaimRemote:InvokeServer() end)
                if ok2 then setRewardsStatus("Claimed Daily reward") end
            end
            if info.Play and info.Play.Tiers then
                for i, tier in ipairs(info.Play.Tiers) do
                    if not tier.Claimed then
                        local ok2 = pcall(function() return playClaimRemote:InvokeServer(i) end)
                        if ok2 then setRewardsStatus("Claimed Play tier " .. i) end
                    end
                end
            end
            if info.Quests and info.Quests.Quests then
                for i, quest in ipairs(info.Quests.Quests) do
                    if quest and not quest.Claimed and quest.Progress >= quest.Goal and quest.Id then
                        local ok2 = pcall(function() return questClaimRemote:InvokeServer(quest.Id) end)
                        if ok2 then setRewardsStatus("Claimed Quest " .. tostring(quest.Id)) end
                    end
                end
            end
        end
    end
end)

-- =====================================================================
-- SILENT AIM
-- =====================================================================
local SA_ENABLED  = true
local SA_PART     = "Head"
local SA_LEAD     = 0.12
local SA_MAX_RANGE = math.huge

local hookedTools = {}
local velHistory  = {}

local function saGetVelocity(hrp)
    local now = os.clock()
    local h   = velHistory[hrp]
    local vel = hrp.AssemblyLinearVelocity
    if not h then
        velHistory[hrp] = { vel = vel, t = now }
        return vel
    end
    local dt      = math.min(now - h.t, 0.1)
    local alpha   = math.clamp(dt / 0.08, 0, 1)
    local smoothed = h.vel:Lerp(vel, alpha)
    velHistory[hrp] = { vel = smoothed, t = now }
    return smoothed
end

local function saGetClosestTarget()
    local char = lp.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not root then return nil, nil end

    local closest, closestDist = nil, SA_MAX_RANGE
    local closestHRP = nil

    local function tryAdd(c, hrp)
        local hum = c:FindFirstChildOfClass("Humanoid")
        if not (hum and hrp and hum.Health > 0) then return end
        local dist = (hrp.Position - root.Position).Magnitude
        if dist >= closestDist then return end
        closestDist = dist
        closest     = c
        closestHRP  = hrp
    end

    for _, player in ipairs(Players:GetPlayers()) do
        if player == lp then continue end
        local c = player.Character
        if c then tryAdd(c, c:FindFirstChild("HumanoidRootPart")) end
    end

    local bots = workspace:FindFirstChild("Bots")
    if bots then
        for _, bot in ipairs(bots:GetChildren()) do
            tryAdd(bot, bot:FindFirstChild("HumanoidRootPart"))
        end
    end

    return closest, closestHRP
end

local function saGetPredictedPos(target, hrp)
    local part = target:FindFirstChild(SA_PART) or hrp
    if not part then return hrp.Position end
    local vel = saGetVelocity(hrp)
    return part.Position + vel * SA_LEAD
end

local function saFindUpvalueFunc(fn, startIdx, maxSearch)
    maxSearch = maxSearch or 20
    for i = startIdx, maxSearch do
        local ok2, v = pcall(getupvalue, fn, i)
        if not ok2 then break end
        if type(v) == "function" then return i, v end
    end
    return nil, nil
end

local function hookTool(tool)
    if hookedTools[tool] then return end
    local conns = getconnections(tool.Activated)
    local conn  = conns and conns[1]
    if not conn then warn("[SA] no conn: " .. tool.Name) return end
    local fn = conn.Function
    if not fn then warn("[SA] no fn: " .. tool.Name) return end
    local shootIdx, shootFn = saFindUpvalueFunc(fn, 1, 20)
    if not shootFn then warn("[SA] no shootFn: " .. tool.Name) return end
    local aimIdx, oldAimPos = saFindUpvalueFunc(shootFn, 1, 20)
    if not oldAimPos then warn("[SA] no aimPos: " .. tool.Name) return end

    setupvalue(shootFn, aimIdx, newcclosure(function()
        if not SA_ENABLED then return oldAimPos() end
        local target, hrp = saGetClosestTarget()
        if not target or not hrp then return oldAimPos() end
        local pos = saGetPredictedPos(target, hrp)
        return pos, target, pos
    end))

    hookedTools[tool] = true
    warn("[SA] hooked: " .. tool.Name)
end

local function scanAndHook(container)
    if not container then return end
    for _, child in ipairs(container:GetChildren()) do
        if child:IsA("Tool") then task.defer(hookTool, child) end
    end
end

RunService.Heartbeat:Connect(function()
    for hrp in pairs(velHistory) do
        if not hrp.Parent then velHistory[hrp] = nil end
    end
end)

scanAndHook(lp.Backpack)
if lp.Character then scanAndHook(lp.Character) end

bind(lp.Backpack.ChildAdded, function(tool)
    if not tool:IsA("Tool") then return end
    task.wait(0.1)
    hookTool(tool)
end)

bind(lp.CharacterAdded, function(char)
    scanAndHook(char)
    char.ChildAdded:Connect(function(child)
        if child:IsA("Tool") then task.wait(0.1) hookTool(child) end
    end)
end)

if lp.Character then
    lp.Character.ChildAdded:Connect(function(child)
        if child:IsA("Tool") then task.wait(0.1) hookTool(child) end
    end)
end

-- =====================================================================
-- ESP
-- =====================================================================
local ESP_ENABLED_FLAG = true
local ESP_COLOR        = Color3.fromRGB(255, 140, 0)
local ESP_FILL_TRANS   = 0.5
local ESP_OUT_TRANS    = 0

local espObjects = {}

local function espGetHRP(player)
    local c = player.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

local function espGetHead(player)
    local c = player.Character
    return c and c:FindFirstChild("Head")
end

local function espIsAlive(player)
    local c = player.Character
    if not c then return false end
    local hum = c:FindFirstChildOfClass("Humanoid")
    return hum and hum.Health > 0
end

local function createESP(player)
    if espObjects[player] then return end
    local char = player.Character
    if not char then return end

    local hl = Instance.new("Highlight")
    hl.FillColor           = ESP_COLOR
    hl.OutlineColor        = Color3.fromRGB(255, 200, 80)
    hl.FillTransparency    = ESP_FILL_TRANS
    hl.OutlineTransparency = ESP_OUT_TRANS
    hl.DepthMode           = Enum.HighlightDepthMode.AlwaysOnTop
    hl.Adornee             = char
    hl.Parent              = char

    local bb = Instance.new("BillboardGui")
    bb.Name        = "ESP_Billboard"
    bb.AlwaysOnTop = true
    bb.Size        = UDim2.fromOffset(130, 44)
    bb.StudsOffset = Vector3.new(0, 3, 0)
    bb.Adornee     = espGetHead(player) or char:FindFirstChild("UpperTorso") or char.PrimaryPart
    bb.Parent      = char

    local nameLabel = Instance.new("TextLabel")
    nameLabel.Size                   = UDim2.fromScale(1, 1)
    nameLabel.Position               = UDim2.fromScale(0, 0)
    nameLabel.BackgroundTransparency = 1
    nameLabel.Text                   = player.Name
    nameLabel.TextColor3             = Color3.fromRGB(255, 180, 0)
    nameLabel.TextStrokeTransparency = 0
    nameLabel.TextStrokeColor3       = Color3.new(0, 0, 0)
    nameLabel.TextScaled             = true
    nameLabel.Font                   = Enum.Font.GothamBold
    nameLabel.Parent                 = bb

    espObjects[player] = { highlight = hl, billboard = bb }
end

local function removeESP(player)
    local obj = espObjects[player]
    if not obj then return end
    pcall(function() obj.highlight:Destroy() end)
    pcall(function() obj.billboard:Destroy() end)
    espObjects[player] = nil
end

local function hookESPPlayer(player)
    if player == lp then return end
    if player.Character then createESP(player) end
    bind(player.CharacterAdded, function()
        task.wait(0.1)
        removeESP(player)
        createESP(player)
    end)
    bind(player.CharacterRemoving, function()
        removeESP(player)
    end)
end

for _, p in ipairs(Players:GetPlayers()) do hookESPPlayer(p) end
bind(Players.PlayerAdded, hookESPPlayer)
bind(Players.PlayerRemoving, function(p) removeESP(p) end)

bind(RunService.Heartbeat, function()
    for player, obj in pairs(espObjects) do
        if not player or not player.Parent then removeESP(player) continue end
        local char = player.Character
        if not char or not char.Parent then removeESP(player) continue end

        local show = ESP_ENABLED_FLAG and espIsAlive(player)
        obj.highlight.Enabled = show
        obj.billboard.Enabled = show
    end
end)

-- =====================================================================
-- GUI
-- =====================================================================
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
Tabs.Home    = Window:Tab({ Title = "Home",    Icon = icon("house", "home"),        IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Economy = Window:Tab({ Title = "Economy", Icon = icon("coins", "dollar-sign"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Combat  = Window:Tab({ Title = "Combat",  Icon = icon("crosshair", "aim"),     IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.ESP     = Window:Tab({ Title = "ESP",     Icon = icon("eye"),                  IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Capture = Window:Tab({ Title = "Capture", Icon = icon("flag", "trophy"),       IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Rewards = Window:Tab({ Title = "Rewards", Icon = icon("gift"),                 IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Misc    = Window:Tab({ Title = "Misc",    Icon = icon("info"),                 IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })

local function section(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = false })
end
local function openSection(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = true })
end
local function copyLink(name, link)
    pcall(function() setclipboard(link) end)
    WindUI:Notify({ Title = name, Content = "Link copied to clipboard!", Icon = "check", Duration = 2 })
end

-- ===== HOME =====
local AboutBox = openSection(Tabs.Home, "Ransblox Scripts", "user")
AboutBox:Paragraph({ Title = "Welcome!", Desc = "I make Roblox script showcases on YouTube and run a free script hub. New scripts drop on the channel and the website, so subscribe to catch them first." })

local FreeBox = openSection(Tabs.Home, "100% Free Script", "shield-check")
FreeBox:Paragraph({ Title = "This script is free", Desc = "No key system, no payments, no subscription. It was never sold and it never will be." })
FreeBox:Paragraph({ Title = "Found a version with a key? It's a scam", Desc = "If someone is asking you for a key, money, or to complete tasks to use this script, you're looking at a fake copy. Don't pay, don't enter your info. Only trust the official links below." })

local LinkBox = openSection(Tabs.Home, "Official Links", "link")
local LinkGroup = LinkBox:Group()
LinkGroup:Button({ Title = "YouTube", Desc = "Ransblox Scripts - subscribe for more scripts", Icon = "youtube", Color = "Red", Callback = function() copyLink("YouTube", YT_LINK) end })
LinkGroup:Button({ Title = "Website", Desc = "ransblox.net - script hub & request page", Icon = "globe", Callback = function() copyLink("Website", WEB_LINK) end })

-- ===== ECONOMY =====
local EconomyBox = openSection(Tabs.Economy, "Auto Farming", "coins")
EconomyBox:Toggle({ Title = "Auto Buy",     Desc = "Auto buys affordable pads",     Value = true, Callback = function(v) buyRunning     = v end })
EconomyBox:Toggle({ Title = "Auto Collect", Desc = "Auto collects cash",             Value = true, Callback = function(v) collectRunning = v end })
EconomyBox:Toggle({ Title = "Auto Airdrop", Desc = "Auto grabs airdrop crates",      Value = true, Callback = function(v) airdropRunning = v end })
EconomyBox:Toggle({ Title = "Auto Rebirth", Desc = "Auto rebirths when available",   Value = true, Callback = function(v) rebirthRunning = v end })

-- ===== ESP =====
local ESPBox = openSection(Tabs.ESP, "ESP", "eye")
ESPBox:Toggle({
    Title = "Player ESP",
    Desc  = "Shows players through walls with name",
    Value = true,
    Callback = function(v) ESP_ENABLED_FLAG = v end,
})

-- ===== COMBAT =====
local SABox = section(Tabs.Combat, "Silent Aim", "crosshair")
SABox:Dropdown({
    Title = "Target Part",
    Desc = "Which part of the enemy to aim at.",
    Flag = "SA_HitPart",
    Values = { "Head", "UpperTorso", "HumanoidRootPart" },
    Value = "Head",
    Callback = function(v)
        SA_PART = type(v) == "table" and (v.Title or v.Name or v[1]) or tostring(v)
    end,
})
SABox:Toggle({
    Title = "Silent Aim",
    Desc = "Automatically redirects shots toward the nearest enemy.",
    Value = true,
    Callback = function(v) SA_ENABLED = v end,
})

-- ===== CAPTURE =====
local CaptureBox = openSection(Tabs.Capture, "Hill Capture", "flag")
CaptureBox:Toggle({ Title = "Auto Capture Hill", Desc = "Auto captures and holds the hill", Value = true, Callback = function(v) captureRunning = v end })
local CaptureStatusP = CaptureBox:Paragraph({ Title = "Status", Desc = captureStatus })
setCaptureStatus = function(text)
    captureStatus = text
    pcall(function() CaptureStatusP:SetDesc(text) end)
end

-- ===== REWARDS =====
local RewardsBox = openSection(Tabs.Rewards, "Spin & Claim", "gift")
RewardsBox:Toggle({ Title = "Auto Spin",           Desc = "Auto spins when a spin is available",          Value = true, Callback = function(v) spinRunning   = v end })
RewardsBox:Toggle({ Title = "Auto Reward Collect", Desc = "Auto claims daily, play, and quest rewards",   Value = true, Callback = function(v) rewardRunning = v end })
local RewardsStatusP = RewardsBox:Paragraph({ Title = "Status", Desc = rewardsStatus })
setRewardsStatus = function(text)
    rewardsStatus = text
    pcall(function() RewardsStatusP:SetDesc(text) end)
end

-- ===== MISC =====
local UIBox = section(Tabs.Misc, "Interface", "palette")
UIBox:Toggle({ Title = "Glass Mode", Desc = "Makes the window slightly transparent", Value = false, Callback = function(v) Window:ToggleTransparency(v) end })
UIBox:Slider({ Title = "UI Scale", Desc = "Lower it if the GUI is too big on mobile", Step = 0.05, Value = { Min = 0.7, Max = 1.2, Default = 1 }, Callback = function(v) Window:SetUIScale(v) end })
UIBox:Keybind({ Title = "Toggle GUI", Desc = "Key to show/hide the window", Value = "RightControl", Callback = function(key)
    local ok2, kc = pcall(function() return Enum.KeyCode[key] end)
    if ok2 and kc then Window:Toggle() end
end })

local ConfigBox = section(Tabs.Misc, "Config", "save")
ConfigBox:Paragraph({ Title = "Auto-save", Desc = "Dropdowns with a Flag are saved automatically whenever you change them, and loaded back next time you join." })
local CfgGroup = ConfigBox:Group()
CfgGroup:Button({ Title = "Save Now", Icon = "save", Callback = function()
    if Window.CurrentConfig then
        local ok2 = pcall(function() Window.CurrentConfig:Save() end)
        WindUI:Notify({ Title = "Config", Content = ok2 and "Settings saved!" or "Couldn't save settings.", Icon = ok2 and "check" or "x", Duration = 2 })
    end
end })
CfgGroup:Button({ Title = "Load Saved", Icon = "upload", Callback = function()
    if Window.CurrentConfig then
        local ok2 = pcall(function() Window.CurrentConfig:Load() end)
        WindUI:Notify({ Title = "Config", Content = ok2 and "Settings loaded!" or "No saved settings found.", Icon = ok2 and "check" or "x", Duration = 2 })
    end
end })

-- ===== UNLOAD =====
local function unload()
    if _G.ARMYTYCOON_Unloaded == Window then return end
    _G.ARMYTYCOON_Unloaded = Window
    alive = false
    SA_ENABLED = false
    ESP_ENABLED_FLAG = false
    captureRunning, buyRunning, collectRunning, airdropRunning, rebirthRunning = false, false, false, false, false
    spinRunning, rewardRunning = false, false
    for player in pairs(espObjects) do removeESP(player) end
    for _, c in ipairs(Connections) do pcall(function() c:Disconnect() end) end
    pcall(function() Window:Destroy() end)
    _G.ARMYTYCOON_Unload = nil
end
_G.ARMYTYCOON_Unload = unload

local DangerBox = section(Tabs.Misc, "Script", "power")
DangerBox:Button({ Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x", Callback = unload })

Tabs.Misc:Paragraph({ Title = HUB_NAME, Desc = "Made by Ransblox Scripts • " .. VERSION })

if Window.Folder and Window.ConfigManager then
    Window.ConfigManager:CreateConfig("default", true)
end
