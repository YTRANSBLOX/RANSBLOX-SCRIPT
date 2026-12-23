local HUB_NAME = "My Mall Empire"
local VERSION  = "v1.0"
local LOGIC_URL = "https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/embedhere.lua"
local YT_LINK  = "https://www.youtube.com/@RansbloxScript"
local WEB_LINK = "https://ransblox.net"

-- Re-execute safety: unload the previous instance first
if _G.MYMALLEMPIRE_Unload then pcall(_G.MYMALLEMPIRE_Unload) end

pcall(function() setclipboard(YT_LINK) end)

local ok, WindUI = pcall(function()
    return loadstring(game:HttpGet("https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"))()
end)
if not ok or not WindUI then return end

local loaded, Logic = pcall(function()
    return loadstring(game:HttpGet(LOGIC_URL))()
end)
if not loaded or type(Logic) ~= "table" then
    warn("[Hub] gagal load logic: " .. tostring(Logic))
    return
end

local Toggle, Settings = Logic.Toggle, Logic.Settings
local LP = game:GetService("Players").LocalPlayer
local alive = true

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
    ToggleBar = Color3.fromHex("#FFFFFF"), -- warna bulatan toggle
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

-- version tag + a green "FREE" tag next to it
Window:Tag({ Title = VERSION, Icon = "youtube", Color = Color3.fromHex("#FF8200"), Border = true })
Window:Tag({ Title = "FREE", Icon = "badge-check", Color = Color3.fromHex("#22C55E"), Border = true })

-- header grup di sidebar; fallback ke Window kalau library nggak support
local function group(title)
    local ok, result = pcall(function() return Window:Section({ Title = title, Opened = true }) end)
    return ok and result and result.Tab and result or Window
end

local Tabs = {}
local function addTab(parent, key, title, ...)
    Tabs[key] = parent:Tab({ Title = title, Icon = icon(...), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
end
addTab(Window, "Home", "Home", "house", "home")

local shopTabs = group("Shops")
addTab(shopTabs, "Market", "Supermarket", "shopping-cart", "store")
addTab(shopTabs, "Burger", "Burger Shack", "utensils", "sandwich")
addTab(shopTabs, "Laundry", "Laundry", "shirt", "washing-machine")
addTab(shopTabs, "Pet", "Pet Care", "paw-print")

local otherTabs = group("General")
addTab(otherTabs, "Mall", "All Shops", "building-2", "building")
addTab(otherTabs, "Stats", "Stats", "chart-column", "bar-chart")
addTab(otherTabs, "Misc", "Misc", "info")

pcall(function() Tabs.Home:Select() end)

-- sections start closed (Main / Misc)
local function section(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = false })
end

-- sections start open (Home, info that should be read)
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

-- ===== FEATURE TABS =====
local TOGGLE_ICONS = {
    Cashier = "scan-barcode", Restock = "package", Bakery = "croissant",
    Cook = "chef-hat", Tables = "utensils",
    LaundryWash = "washing-machine", LaundryFold = "shirt", LaundryServe = "hand-coins",
    PetStamp = "stamp", PetFeed = "bone", PetPlay = "volleyball", PetBath = "bath", PetRestock = "package",
    Clean = "sparkles", Build = "hammer", Hire = "user-plus", Upgrade = "circle-arrow-up",
}

local toggles = {}
local function feature(box, key, title, desc)
    toggles[key] = box:Toggle({
        Title = title, Desc = desc, Flag = key, Value = false,
        Icon = icon(TOGGLE_ICONS[key]),
        Callback = function(v) Toggle[key] = v end,
    })
end

local market = openSection(Tabs.Market, "Supermarket", "shopping-cart")
feature(market, "Cashier", "Auto Cashier", "Scans items and takes payment at every lane.")
feature(market, "Restock", "Auto Restock", "Grabs boxes and fills empty shelves.")
market:Slider({
    Title = "Restock At (% Empty)", Desc = "Restock only when a shelf is at least this empty", Step = 5, Flag = "RestockAt",
    Value = { Min = 5, Max = 100, Default = 50 },
    Callback = function(v) Settings.RestockAt = tonumber(v) or 50 end,
})
feature(market, "Bakery", "Auto Bakery", "Bakes bread and stocks the bread rack.")

local diner = openSection(Tabs.Burger, "Burger Shack", "utensils")
feature(diner, "Cook", "Auto Cook & Serve", "Grills, fries and serves every order.")
feature(diner, "Tables", "Auto Clear Tables", "Clears dirty tables right away.")

local wash = openSection(Tabs.Laundry, "Laundry (Beta)", "shirt")
feature(wash, "LaundryWash", "Auto Wash", "Takes dirty laundry and loads the washers.")
feature(wash, "LaundryFold", "Auto Fold", "Folds clean laundry on the folding tables.")
feature(wash, "LaundryServe", "Auto Pick-Up", "Hands orders back to waiting customers.")

local pets = openSection(Tabs.Pet, "Pet Care (Beta)", "paw-print")
feature(pets, "PetStamp", "Auto Adoption", "Stamps adoption papers.")
feature(pets, "PetFeed", "Auto Feed", "Feeds hungry pets.")
feature(pets, "PetPlay", "Auto Play", "Plays fetch with bored pets.")
feature(pets, "PetBath", "Auto Bath", "Scrubs and rinses dirty pets.")
feature(pets, "PetRestock", "Auto Restock Shelves", "Refills the pet shop shelves.")
pets:Slider({
    Title = "Restock At (% Empty)", Desc = "Restock only when a shelf is at least this empty", Step = 5, Flag = "PetRestockAt",
    Value = { Min = 5, Max = 100, Default = 50 },
    Callback = function(v) Settings.PetRestockAt = tonumber(v) or 50 end,
})

local upkeep = openSection(Tabs.Mall, "Upkeep", "sparkles")
feature(upkeep, "Clean", "Auto Clean Spills", "Mops spills in every shop.")

local growth = openSection(Tabs.Mall, "Growth (spends cash)", "trending-up")
feature(growth, "Build", "Auto Build", "Buys shelf, fixture and expansion pads.")
feature(growth, "Hire", "Auto Hire", "Buys employee pads.")
feature(growth, "Upgrade", "Auto Upgrade", "Buys the cheapest unlocked upgrade.")

-- ===== STATS TAB =====
local overviewBox = openSection(Tabs.Stats, "Overview", "wallet")
local overviewP = overviewBox:Paragraph({ Title = "Your Mall", Desc = "Loading..." })
local shopsBox = openSection(Tabs.Stats, "Shops", "store")
local shopsP = shopsBox:Paragraph({ Title = "Live Status", Desc = "Loading..." })
local sessionBox = openSection(Tabs.Stats, "This Session", "activity")
local sessionP = sessionBox:Paragraph({ Title = "Actions Sent", Desc = "Nothing yet." })

task.spawn(function()
    while alive do
        local good, overview, live, session = pcall(Logic.getStats)
        if good then
            overviewP:SetDesc(overview)
            shopsP:SetDesc(live)
            sessionP:SetDesc(session)
        end
        task.wait(2)
    end
end)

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

local FarmBox = section(Tabs.Misc, "Farming", "settings")
FarmBox:Slider({
    Title = "Loop Delay", Desc = "Higher is lighter on your device", Step = 0.1, Flag = "LoopDelay",
    Value = { Min = 0.2, Max = 2, Default = 0.4 },
    Callback = Logic.setLoopDelay,
})
FarmBox:Button({
    Title = "Stop All", Desc = "Turns every auto feature off", Icon = "square",
    Callback = function()
        for key, element in pairs(toggles) do
            Toggle[key] = false
            pcall(function() element:Set(false) end)
        end
    end,
})

-- ===== CONFIG SAVE/LOAD =====
local ConfigBox = section(Tabs.Misc, "Config", "save")
local ConfigStatusP = ConfigBox:Paragraph({
    Title = "Auto-save",
    Desc = "Your toggles and loop delay are saved and loaded back next time you join.",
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
    if not alive then return end
    alive = false
    Logic.stop()
    pcall(function() Window:Destroy() end)
    _G.MYMALLEMPIRE_Unload = nil
end
_G.MYMALLEMPIRE_Unload = unload

local DangerBox = section(Tabs.Misc, "Script", "power")
DangerBox:Button({
    Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x",
    Callback = unload,
})

Tabs.Misc:Paragraph({ Title = HUB_NAME, Desc = "Made by Ransblox Scripts • " .. VERSION })

-- auto-save: register the Flag'd elements + autoload last saved values
if Window.Folder and Window.ConfigManager then
    Window.ConfigManager:CreateConfig("default", true)
end
