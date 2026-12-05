-- ============================================================
-- BuildAnOffice.lua (loader, INI yang di-paste user ke executor)
-- Cuma ngurusin GUI + load Core dari CDN. Logic berat ada di
-- LogicBAO.lua, jadi file ini tetap pendek walau fiturnya banyak.
-- ============================================================
local HUB_NAME = "Build An Office"
local VERSION  = "v1.1 Rebirth"

if _G.BUILDANOFFICE_Unload then pcall(_G.BUILDANOFFICE_Unload) end

local ok, WindUI = pcall(function()
    return loadstring(game:HttpGet("https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"))()
end)
if not ok or not WindUI then return end

local CORE_URL = "https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/LogicBAO.lua"

local okCore, CoreFactory = pcall(function()
    return loadstring(game:HttpGet(CORE_URL))()
end)
if not okCore or type(CoreFactory) ~= "function" then
    WindUI:Notify({ Title = HUB_NAME, Content = "Failed to load core module, try again.", Icon = "alert-triangle", Duration = 4 })
    return
end

local Core = CoreFactory(WindUI)
local CONFIG        = Core.CONFIG
local RARITY_NAMES  = Core.RARITY_NAMES
local UPGRADE_NAMES = Core.UPGRADE_NAMES
local UPGRADE_KINDS = Core.UPGRADE_KINDS

local function icon(...)
    for _, name in ipairs({ ... }) do
        local okI, found = pcall(WindUI.Creator.Icon, name)
        if okI and found then return name end
    end
    return "info"
end

WindUI:AddTheme({
    Name = "BuildAnOffice",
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
    Author = "RANSBLOX Scripts",
    Icon = "building-2",
    Theme = "BuildAnOffice",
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

Window:Tag({ Title = VERSION, Icon = "building-2", Color = Color3.fromHex("#FF8200"), Border = true })

local Tabs = {}
Tabs.Main     = Window:Tab({ Title = "Main",     Icon = icon("layout-dashboard", "home"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Worker   = Window:Tab({ Title = "Worker",   Icon = icon("user-round", "users"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Upgrades = Window:Tab({ Title = "Upgrades", Icon = icon("trending-up", "arrow-up-circle"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Store    = Window:Tab({ Title = "Store",    Icon = icon("shopping-cart", "store"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Event    = Window:Tab({ Title = "Event",    Icon = icon("gift", "sparkles"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Rebirth  = Window:Tab({ Title = "Rebirth",  Icon = icon("rotate-cw", "refresh-cw"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Misc     = Window:Tab({ Title = "Misc",     Icon = icon("info"),               IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })

local function section(tab, title, iconName)
    return tab:Section({ Title = title, Icon = icon(iconName), Box = true, BoxBorder = true, Opened = true })
end

local function pickValue(v)
    if type(v) == "table" then v = v.Title or v.Name or v[1] end
    return tostring(v)
end

local OfficeFlowBox = section(Tabs.Main, "Office Flow", "layout-dashboard")
OfficeFlowBox:Paragraph({
    Title = "What this does",
    Desc = "One sequential flow: collect paper from desks, then feed the printer, then collect cash from the CashPad - with a natural pause after each step before moving on.",
})

OfficeFlowBox:Toggle({
    Title = "Auto Office Flow",
    Desc = "Runs collect paper -> feed printer -> collect cash on repeat, in order.",
    Value = false,
    Callback = function(v)
        CONFIG.officeFlowEnabled = v
        if v then task.spawn(Core.autoOfficeFlowLoop) end
    end,
})

local PresentBox = section(Tabs.Event, "Auto Collect Present", "gift")
PresentBox:Paragraph({
    Title = "What this does",
    Desc = "Teleports to any present event drop on the map and triggers it once. Simple one-shot collect.",
})

PresentBox:Toggle({
    Title = "Auto Collect Present",
    Desc = "Keeps collecting present drops as they appear.",
    Value = false,
    Callback = function(v)
        CONFIG.presentEnabled = v
        if v then task.spawn(Core.autoCollectPresentLoop) end
    end,
})

local UpgradesBox = section(Tabs.Upgrades, "Auto Upgrade", "trending-up")
UpgradesBox:Paragraph({
    Title = "What this does",
    Desc = "Pick any combination of upgrades below. Keeps buying each selected upgrade (teleports to its panel/pad and invokes the buy) as long as you can afford it.",
})

UpgradesBox:Dropdown({
    Title = "Upgrades to Auto-Buy",
    Flag = "UpgradeKinds",
    Desc = "Roll Luck, Worker Rolls, Expand Office, Upgrade Office, Printer Speed.",
    Values = UPGRADE_NAMES,
    Value = {},
    Multi = true,
    Callback = function(v)
        local selected = {}
        if type(v) == "table" and v[1] ~= nil then
            for _, entry in ipairs(v) do
                local name = pickValue(entry)
                selected[name] = true
            end
        else
            selected[pickValue(v)] = true
        end
        CONFIG.allowedUpgrades = selected
    end,
})

UpgradesBox:Toggle({
    Title = "Auto Upgrade",
    Desc = "Keeps buying the selected upgrades on repeat.",
    Value = false,
    Callback = function(v)
        CONFIG.upgradeEnabled = v
        if v then task.spawn(Core.autoUpgradeLoop) end
    end,
})

local RebirthBox = section(Tabs.Rebirth, "Auto Rebirth", "rotate-cw")
RebirthBox:Paragraph({
    Title = "What this does",
    Desc = "Watches your cash and triggers Rebirth automatically once you can afford the next level. Stops itself when max rebirth is reached.",
})

RebirthBox:Toggle({
    Title = "Auto Rebirth",
    Desc = "Keeps rebirthing automatically when affordable.",
    Value = false,
    Callback = function(v)
        CONFIG.rebirthEnabled = v
        if v then task.spawn(Core.autoRebirthLoop) end
    end,
})

local WorkerBox = section(Tabs.Worker, "Auto Roll Worker", "dice-5")
WorkerBox:Paragraph({
    Title = "What this does",
    Desc = "Pulls the worker roll lever on repeat and auto-hires any result at or above the rarity you pick.",
})

WorkerBox:Dropdown({
    Title = "Rarities to Hire",
    Flag = "WorkerRarities",
    Desc = "Pick any combination of rarities to auto-hire. Robux-only workers are always skipped.",
    Values = RARITY_NAMES,
    Value = RARITY_NAMES,
    Multi = true,
    Callback = function(v)
        local selected = {}
        if type(v) == "table" and v[1] ~= nil then
            for _, entry in ipairs(v) do
                local name = pickValue(entry)
                selected[name] = true
            end
        else
            selected[pickValue(v)] = true
        end
        CONFIG.allowedRarities = selected
    end,
})

WorkerBox:Toggle({
    Title = "Auto Roll + Hire",
    Desc = "Keeps pulling the lever and hiring matching workers.",
    Value = false,
    Callback = function(v)
        CONFIG.enabled = v
        if v then
            task.spawn(Core.autoRollLoop)
        end
    end,
})

local PlaceBox = section(Tabs.Worker, "Auto Place Best Worker", "layout-grid")
PlaceBox:Paragraph({
    Title = "What this does",
    Desc = "Fills empty desks with your best available worker (by price), then upgrades desks by swapping out the cheapest placed worker whenever a better one shows up. Workers that lose the comparison stay idle in your backpack.",
})

PlaceBox:Toggle({
    Title = "Auto Place Best Worker",
    Desc = "Fills empty desks and upgrades weak desks automatically.",
    Value = false,
    Callback = function(v)
        CONFIG.placeEnabled = v
        if v then
            task.spawn(Core.autoPlaceBestLoop)
        end
    end,
})

local DeskBox = section(Tabs.Store, "Auto Buy Desk", "layout-grid")
DeskBox:Paragraph({
    Title = "What this does",
    Desc = "Buys matching desks nonstop. Pick a rare rarity (Legendary/Mythic) or your inventory will pile up with Common duplicates.",
})

DeskBox:Dropdown({
    Title = "Desk Rarities to Buy",
    Flag = "DeskRarities",
    Desc = "Common, Rare, Epic, Legendary, Mythic.",
    Values = RARITY_NAMES,
    Value = {},
    Multi = true,
    Callback = function(v)
        local selected = {}
        if type(v) == "table" and v[1] ~= nil then
            for _, entry in ipairs(v) do
                selected[pickValue(entry)] = true
            end
        else
            selected[pickValue(v)] = true
        end
        CONFIG.allowedDeskRarities = selected
    end,
})

DeskBox:Toggle({
    Title = "Auto Buy Desk",
    Desc = "Keeps buying matching desks from the store.",
    Value = false,
    Callback = function(v)
        CONFIG.buyDeskEnabled = v
        if v then task.spawn(Core.autoBuyDeskLoop) end
    end,
})

local PlaceDeskBox = section(Tabs.Store, "Auto Place Desk", "layout-grid")
PlaceDeskBox:Paragraph({
    Title = "What this does",
    Desc = "Places desk tools from your inventory onto empty grid slots, filling each row neatly before starting a new one. Pick which rarities to auto-place.",
})

PlaceDeskBox:Dropdown({
    Title = "Desk Rarities to Place",
    Flag = "PlaceDeskRarities",
    Desc = "Common, Rare, Epic, Legendary, Mythic.",
    Values = RARITY_NAMES,
    Value = {},
    Multi = true,
    Callback = function(v)
        local selected = {}
        if type(v) == "table" and v[1] ~= nil then
            for _, entry in ipairs(v) do
                selected[pickValue(entry)] = true
            end
        else
            selected[pickValue(v)] = true
        end
        CONFIG.allowedPlaceDeskRarities = selected
    end,
})

PlaceDeskBox:Toggle({
    Title = "Auto Place Desk",
    Desc = "Keeps placing matching desk tools from your inventory.",
    Value = false,
    Callback = function(v)
        CONFIG.placeDeskEnabled = v
        if v then task.spawn(Core.autoPlaceDeskLoop) end
    end,
})

local DecorBox = section(Tabs.Store, "Auto Buy Decor", "sofa")
DecorBox:Paragraph({
    Title = "What this does",
    Desc = "Buys matching decor nonstop. Pick a rare rarity (Legendary/Mythic) or your inventory will pile up with Common duplicates.",
})

DecorBox:Dropdown({
    Title = "Decor Rarities to Buy",
    Flag = "DecorRarities",
    Desc = "Common, Rare, Epic, Legendary, Mythic.",
    Values = RARITY_NAMES,
    Value = {},
    Multi = true,
    Callback = function(v)
        local selected = {}
        if type(v) == "table" and v[1] ~= nil then
            for _, entry in ipairs(v) do
                selected[pickValue(entry)] = true
            end
        else
            selected[pickValue(v)] = true
        end
        CONFIG.allowedDecorRarities = selected
    end,
})

DecorBox:Toggle({
    Title = "Auto Buy Decor",
    Desc = "Keeps buying matching decor from the store.",
    Value = false,
    Callback = function(v)
        CONFIG.buyDecorEnabled = v
        if v then task.spawn(Core.autoBuyDecorLoop) end
    end,
})

local PlaceDecorBox = section(Tabs.Store, "Auto Place Decor", "layout-grid")
PlaceDecorBox:Paragraph({
    Title = "What this does",
    Desc = "Reads where your decor is already placed, then puts new decor on the closest empty slot next to it, using the same rotation. If you have no decor yet, it starts from the far corner. Pick which rarities to auto-place.",
})

PlaceDecorBox:Dropdown({
    Title = "Decor Rarities to Place",
    Flag = "PlaceDecorRarities",
    Desc = "Common, Rare, Epic, Legendary, Mythic.",
    Values = RARITY_NAMES,
    Value = {},
    Multi = true,
    Callback = function(v)
        local selected = {}
        if type(v) == "table" and v[1] ~= nil then
            for _, entry in ipairs(v) do
                selected[pickValue(entry)] = true
            end
        else
            selected[pickValue(v)] = true
        end
        CONFIG.allowedPlaceDecorRarities = selected
    end,
})

PlaceDecorBox:Toggle({
    Title = "Auto Place Decor",
    Desc = "Keeps placing matching decor tools from your inventory.",
    Value = false,
    Callback = function(v)
        CONFIG.placeDecorEnabled = v
        if v then task.spawn(Core.autoPlaceDecorLoop) end
    end,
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

local ConfigBox = section(Tabs.Misc, "Config", "save")
local ConfigGroup = ConfigBox:Group()
ConfigGroup:Button({
    Title = "Save Now", Desc = "Save your current settings", Icon = "save",
    Callback = function()
        if Window.CurrentConfig then
            pcall(function() Window.CurrentConfig:Save() end)
            WindUI:Notify({ Title = "Config", Content = "Settings saved!", Icon = "check", Duration = 2 })
        end
    end,
})
ConfigGroup:Button({
    Title = "Load Saved", Desc = "Load your last saved settings", Icon = "upload",
    Callback = function()
        if Window.CurrentConfig then
            pcall(function() Window.CurrentConfig:Load() end)
            WindUI:Notify({ Title = "Config", Content = "Settings loaded!", Icon = "check", Duration = 2 })
        end
    end,
})

local function unload()
    if _G.BUILDANOFFICE_Unloaded == Window then return end
    _G.BUILDANOFFICE_Unloaded = Window
    Core.shutdown()
    pcall(function() Window:Destroy() end)
    _G.BUILDANOFFICE_Unload = nil
end
_G.BUILDANOFFICE_Unload = unload

section(Tabs.Misc, "Script", "power"):Button({
    Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x",
    Callback = unload,
})

if Window.Folder and Window.ConfigManager then
    Window.ConfigManager:CreateConfig("default", true)
end
