-- My Mall Empire | logic.lua (tanpa GUI)
local env = getgenv()
if env.MyMallLogicStop then pcall(env.MyMallLogicStop) end

local Players = game:GetService("Players")
local LP = Players.LocalPlayer
local alive = true

-- stop script standalone lama biar teleport gak rebutan
do
    local env = getgenv()
    for _, name in ipairs({ "AutoCashierStop", "MallHubStop", "BakeryStop", "BurgerStop", "LaundryStop", "PetCareStop" }) do
        if env[name] then pcall(env[name]) end
    end
    if env.MallHubGui then pcall(function() env.MallHubGui:Destroy() end) env.MallHubGui = nil end
end

local Toggle = {
    Cashier = false, Restock = false, Bakery = false,
    Cook = false, Tables = false,
    LaundryWash = false, LaundryFold = false, LaundryServe = false,
    PetStamp = false, PetFeed = false, PetPlay = false, PetBath = false, PetRestock = false,
    Clean = false, Build = false, Hire = false, Upgrade = false,
}

-- minimal % slot kosong di satu rak sebelum mulai restock
local Settings = { RestockAt = 50, PetRestockAt = 50 }

local function emptyEnough(section, percent)
    local fill = section:GetAttribute("Fill") or ""
    local _, empty = fill:gsub("0", "")
    return empty > 0 and empty * 100 >= #fill * percent
end

local stats = { counts = {}, last = "Idle" }
local function report(shop, action)
    stats.counts[action] = (stats.counts[action] or 0) + 1
    stats.last = action .. " @ " .. shop.Name
end

-- =====================================================================
-- MODULES (logic farming per toko)
-- =====================================================================
local modules = {}

modules.Mall = function()
    local Players = game:GetService("Players")
    local ReplicatedStorage = game:GetService("ReplicatedStorage")

    local LP = Players.LocalPlayer
    local Net = require(ReplicatedStorage.Shared.UIKit).Net()
    local Framework = require(ReplicatedStorage.Framework)
    local Upgrades = Framework.Config("Upgrades")
    local DOUGH_NEEDED = Framework.Config("Supermarket").DoughNeeded or 3

    local SCAN_DELAY = 0.15
    local SLOT_DELAY = 0.15
    local TX_TIMEOUT = 30
    local FAIL_COOLDOWN = 5
    local PAD_COOLDOWN = 10
    local UPGRADE_COOLDOWN = 10
    local MAX_CASHIER_STREAK = 3 -- biar restock nggak kelaparan
    local CLEAN_NEEDS_TELEPORT = true
    local SCRUB_STEP = 0.15
    local SCRUB_INTERVAL = 0.12
    local CLEAN_TIMEOUT = 4

    local generation = 0
    local cooldown = setmetatable({}, { __mode = "k" })

    ---------------------------------------------------------------- core
    local function alive(token)
        return token == generation
    end

    local function ready(key)
        return (cooldown[key] or 0) < os.clock()
    end

    local function waitFor(token, timeout, predicate)
        local deadline = os.clock() + timeout
        while alive(token) and os.clock() < deadline do
            if predicate() then return true end
            task.wait(0.05)
        end
        return false
    end

    local function fire(shop, action, ...)
        report(shop, action)
        Net.Mall:Fire(shop.Name, action, ...)
    end

    local function teleport(position)
        local character = LP.Character
        if not (position and character) then return false end
        character:PivotTo(CFrame.new(position))
        task.wait(0.3) -- tunggu posisi ke-replicate
        return true
    end

    local function getMall()
        local plots = workspace:FindFirstChild("Plots")
        local plot = plots and plots:FindFirstChild("Plot" .. tostring(LP:GetAttribute("Plot")))
        return plot and plot:FindFirstChild("Mall")
    end

    local function getShops()
        local mall = getMall()
        local shops = mall and mall:FindFirstChild("Shops")
        return shops and shops:GetChildren() or {}
    end

    local function claim(token, shop, target, enter, exit, id)
        local function claimed()
            return target:GetAttribute("Busy") == LP.UserId
        end

        fire(shop, enter, id)
        if waitFor(token, 0.7, claimed) then return true end
        fire(shop, enter, id)
        if waitFor(token, 1.8, claimed) then return true end
        fire(shop, exit, id)
        return false
    end

    ---------------------------------------------------------------- cashier
    local function needsService(lane)
        local phase = lane:GetAttribute("Phase")
        return lane:GetAttribute("Worker") == false and (phase == "Scan" or phase == "Pay")
    end

    local function findLane()
        if not Toggle.Cashier then return nil end

        for _, shop in ipairs(getShops()) do
            local lanes = shop:FindFirstChild("Lanes")
            for _, lane in ipairs(lanes and lanes:GetChildren() or {}) do
                if needsService(lane) and ready(lane) then
                    return shop, lane
                end
            end
        end
        return nil
    end

    local function scanAll(token, shop, lane, laneId)
        local items = string.split(lane:GetAttribute("Items") or "", ",")

        for index = 1, #items do
            if not alive(token) or lane:GetAttribute("Phase") ~= "Scan" then return end

            local function scanned()
                return (lane:GetAttribute("Mask") or ""):sub(index, index) == "1"
            end

            if items[index] ~= "" and not scanned() then
                fire(shop, "Scan", laneId, index)
                waitFor(token, 1.5, function()
                    return scanned() or lane:GetAttribute("Phase") ~= "Scan"
                end)
                task.wait(SCAN_DELAY)
            end
        end
    end

    local function serve(token, shop, lane)
        local points = lane:FindFirstChild("Points")
        local spot = points and points:FindFirstChild("Cashier")
        if not (spot and teleport(spot.Position + Vector3.new(0, 3, 0))) then return false end

        local laneId = lane:GetAttribute("Lane")
        if not claim(token, shop, lane, "LaneEnter", "LaneExit", laneId) then return false end

        local ok, err = pcall(function()
            local deadline = os.clock() + TX_TIMEOUT
            while alive(token) and needsService(lane) and os.clock() < deadline do
                if lane:GetAttribute("Appearing") then
                    task.wait(0.1)
                elseif lane:GetAttribute("Phase") == "Scan" then
                    scanAll(token, shop, lane, laneId)
                    task.wait(0.1)
                else
                    task.wait(0.3)
                    fire(shop, "Pay", laneId)
                    if waitFor(token, 2, function() return lane:GetAttribute("Phase") ~= "Pay" end) then
                        break
                    end
                end
            end
        end)

        fire(shop, "LaneExit", laneId)
        if not ok then warn("[MallHub] cashier: " .. tostring(err)) end
        return ok
    end

    ---------------------------------------------------------------- restock
    local function carry()
        return LP:GetAttribute("Carry") or ""
    end

    local function carryLeft()
        return LP:GetAttribute("CarryLeft") or 0
    end

    local function hasEmptySlot(section)
        return (section:GetAttribute("Fill") or ""):find("0", 1, true) ~= nil
    end

    local function canStock(section)
        local busy = section:GetAttribute("Busy") or 0
        return hasEmptySlot(section) and (busy == 0 or busy == LP.UserId) and ready(section)
    end

    local function findSection(shop, percent)
        local fixtures = shop:FindFirstChild("Fixtures")
        for _, fixture in ipairs(fixtures and fixtures:GetChildren() or {}) do
            for _, section in ipairs(fixture:GetChildren()) do
                if section:GetAttribute("Restock") == "Box" and canStock(section)
                    and (not percent or emptyEnough(section, percent)) then
                    return section
                end
            end
        end
        return nil
    end

    local function getPallet(shop)
        local fixtures = shop:FindFirstChild("Fixtures")
        return fixtures and fixtures:FindFirstChild("StockPallet")
    end

    local function goToPallet(pallet)
        local stand = pallet:GetAttribute("Stand")
        return stand ~= nil and teleport(stand + Vector3.new(0, 1, 0))
    end

    local function findRestockShop()
        if not Toggle.Restock then return nil end

        local held = carry()
        if (held ~= "" and held ~= "Box") or LP:GetAttribute("InTutorial") then return nil end

        local heldSlot = LP:GetAttribute("CarrySlot") or ""
        for _, shop in ipairs(getShops()) do
            if getPallet(shop) and ready(shop) then
                if held == "Box" then
                    if heldSlot == "" or heldSlot == shop.Name then return shop end
                elseif findSection(shop, Settings.RestockAt) then
                    return shop
                end
            end
        end
        return nil
    end

    local function fillSection(token, shop, section)
        local stand = section:GetAttribute("Stand")
        if not (stand and teleport(stand + Vector3.new(0, 1, 0))) then return false end

        local key = section.Name:gsub("^Section_", "")
        if not claim(token, shop, section, "StockEnter", "StockExit", key) then return false end

        local ok, result = pcall(function()
            for index = 1, #(section:GetAttribute("Fill") or "") do
                if not alive(token) or carryLeft() <= 0 then break end

                local function isEmpty()
                    return (section:GetAttribute("Fill") or ""):sub(index, index) == "0"
                end

                if isEmpty() then
                    fire(shop, "StockSlot", key, index)
                    if not waitFor(token, 1.5, function() return not isEmpty() end) then
                        return false
                    end
                    task.wait(SLOT_DELAY)
                end
            end
            return true
        end)

        fire(shop, "StockExit", key)
        if not ok then warn("[MallHub] restock: " .. tostring(result)) end
        return ok and result
    end

    local function restock(token, shop)
        local pallet = getPallet(shop)
        if not pallet then return false end

        if carry() ~= "Box" then
            if not goToPallet(pallet) then return false end
            fire(shop, "TakeBox")
            if not waitFor(token, 2, function() return carry() == "Box" and carryLeft() > 0 end) then
                return false
            end
        end

        while alive(token) and carry() == "Box" and carryLeft() > 0 do
            local section = findSection(shop)
            if not section then break end
            if not fillSection(token, shop, section) then
                cooldown[section] = os.clock() + FAIL_COOLDOWN
            end
            task.wait(0.2)
        end

        -- balikin sisa dus biar tangan kosong sebelum pindah tugas
        if alive(token) and carry() == "Box" then
            if not goToPallet(pallet) then return false end
            fire(shop, "DropCarry")
            return waitFor(token, 2, function() return carry() ~= "Box" end)
        end
        return true
    end

    ---------------------------------------------------------------- bakery
    local function getBakery(shop)
        local bakery = shop:FindFirstChild("Bakery")
        local oven = bakery and bakery:FindFirstChild("Oven")
        local rack = bakery and bakery:FindFirstChild("BreadRack")
        local section = rack and rack:FindFirstChild("Section_Bread")
        return oven, section
    end

    local function findBakery()
        if not Toggle.Bakery or LP:GetAttribute("InTutorial") then return nil end

        local held = carry()
        if held ~= "" and held ~= "Bread" then return nil end

        local heldSlot = LP:GetAttribute("CarrySlot") or ""
        for _, shop in ipairs(getShops()) do
            local oven, section = getBakery(shop)
            if section then
                if held == "Bread" then
                    if (heldSlot == "" or heldSlot == shop.Name) and ready(section) then
                        return shop, "stock"
                    end
                elseif oven and ready(oven) and canStock(section)
                    and not shop:GetAttribute("Bought_HireBaker") then
                    local state = oven:GetAttribute("State")
                    if state == "Ready" then return shop, "take" end
                    if state == "Empty" then return shop, "bake" end
                end
            end
        end
        return nil
    end

    local function useOven(token, shop, oven, action)
        local stand = oven:GetAttribute("Stand")
        if not (stand and teleport(stand + Vector3.new(0, 1, 0))) then return false end

        fire(shop, "OvenEnter")
        task.wait(0.3)
        local ok, result = pcall(action)
        fire(shop, "OvenExit")

        if not ok then warn("[MallHub] bakery: " .. tostring(result)) end
        return ok and result
    end

    local function bake(token, shop, oven)
        return useOven(token, shop, oven, function()
            for _ = (oven:GetAttribute("Dough") or 0) + 1, DOUGH_NEEDED do
                local before = oven:GetAttribute("Dough") or 0
                fire(shop, "OvenDough")
                if not waitFor(token, 1.5, function() return (oven:GetAttribute("Dough") or 0) > before end) then
                    return false
                end
                task.wait(0.2)
            end

            fire(shop, "OvenClose")
            return waitFor(token, 2, function() return oven:GetAttribute("State") ~= "Empty" end)
        end)
    end

    local function stockBread(token, shop, section)
        if hasEmptySlot(section) and not fillSection(token, shop, section) then
            cooldown[section] = os.clock() + FAIL_COOLDOWN
            return false
        end

        -- rak penuh tapi roti masih sisa: buang biar box restock nggak ke-block
        if alive(token) and carry() == "Bread" and not hasEmptySlot(section) then
            fire(shop, "DropCarry")
            return waitFor(token, 2, function() return carry() ~= "Bread" end)
        end
        return true
    end

    local function runBakery(token, shop, job)
        local oven, section = getBakery(shop)

        if job == "bake" then
            if not bake(token, shop, oven) then
                cooldown[oven] = os.clock() + FAIL_COOLDOWN
            end
            return
        end

        if job == "take" then
            local took = useOven(token, shop, oven, function()
                fire(shop, "OvenTake")
                return waitFor(token, 2, function() return carry() == "Bread" end)
            end)
            if not took then
                cooldown[oven] = os.clock() + FAIL_COOLDOWN
                return
            end
        end

        stockBread(token, shop, section)
    end

    ---------------------------------------------------------------- clean spills
    local function findSpill()
        if not Toggle.Clean then return nil end

        for _, shop in ipairs(getShops()) do
            local spills = shop:FindFirstChild("Spills")
            for _, spill in ipairs(spills and spills:GetChildren() or {}) do
                if spill:GetAttribute("Id") and ready(spill) then
                    return shop, spill
                end
            end
        end
        return nil
    end

    local function cleanSpill(token, shop, spill)
        if CLEAN_NEEDS_TELEPORT then
            local stand = spill:GetAttribute("Stand")
            if not (stand and teleport(stand + Vector3.new(0, 1, 0))) then return false end
        end

        local id = spill:GetAttribute("Id")
        fire(shop, "SpillEnter", id)
        task.wait(0.2)

        local deadline = os.clock() + CLEAN_TIMEOUT
        while alive(token) and spill.Parent and os.clock() < deadline do
            fire(shop, "Scrub", id, SCRUB_STEP)
            task.wait(SCRUB_INTERVAL)
        end

        fire(shop, "SpillExit", id)
        return spill.Parent == nil
    end

    ---------------------------------------------------------------- auto pads (build / hire)
    local function findPad()
        if not (Toggle.Build or Toggle.Hire) then return nil end

        local mall = getMall()
        local buttons = mall and mall:FindFirstChild("Buttons")
        if not buttons then return nil end

        local cash = LP:GetAttribute("Cash") or 0
        local best, bestPad, bestPrice = nil, nil, math.huge

        for _, button in ipairs(buttons:GetChildren()) do
            local id = button:GetAttribute("Id")
            local holder = button:FindFirstChild("Button")
            local pad = holder and holder:FindFirstChild("Pad")

            if id and pad and button:GetAttribute("Kind") == "Pad" then
                local price = button:GetAttribute("Price") or pad:GetAttribute("Cost")
                local wanted
                if id:find("_Hire") then
                    wanted = Toggle.Hire
                else
                    wanted = Toggle.Build
                end

                if wanted and price and price <= cash and price < bestPrice and ready(button) then
                    best, bestPad, bestPrice = button, pad, price
                end
            end
        end
        return best, bestPad
    end

    local function buyPad(token, button, pad)
        local id = button:GetAttribute("Id")
        local function bought()
            return LP:GetAttribute("Bought_" .. id) == true or button.Parent == nil
        end

        local character = LP.Character
        local root = character and character:FindFirstChild("HumanoidRootPart")
        if not root then return false end

        if firetouchinterest then
            firetouchinterest(root, pad, 0)
            task.wait(0.1)
            firetouchinterest(root, pad, 1)
            if waitFor(token, 1, bought) then return true end
        end

        if not (alive(token) and teleport(pad.Position + Vector3.new(0, 3, 0))) then return false end
        return waitFor(token, 2, bought)
    end

    ---------------------------------------------------------------- auto upgrades
    local function findUpgrade()
        if not Toggle.Upgrade then return nil end

        local cash = LP:GetAttribute("Cash") or 0
        local bestId, bestCost = nil, math.huge

        for _, slot in ipairs(string.split(LP:GetAttribute("ShopSlots") or "", ",")) do
            -- format: Type|Variant|Rarity|Multiplier
            local info = string.split(LP:GetAttribute("Shop_" .. slot) or "", "|")
            local multiplier = tonumber(info[4]) or 1

            for _, def in ipairs(Upgrades[info[1]] or {}) do
                local id = slot .. "_" .. def.Id
                local level = LP:GetAttribute("Up_" .. id) or 0

                if not (def.Fixed or def.From)
                    and LP:GetAttribute("Unlocked_" .. id) == true
                    and level < def.Max
                    and ready(id) then
                    local cost = Upgrades.Cost(def, level) * multiplier
                    if cost <= cash and cost < bestCost then
                        bestId, bestCost = id, cost
                    end
                end
            end
        end
        return bestId
    end

    local function buyUpgrade(token, id)
        local before = LP:GetAttribute("Up_" .. id) or 0
        Net.Upgrade:Fire(id)
        return waitFor(token, 2, function()
            return (LP:GetAttribute("Up_" .. id) or 0) > before
        end)
    end

    ---------------------------------------------------------------- scheduler
    -- cuma 1 thread, jadi semua tugas nggak mungkin tabrakan teleport
    local function step(token, state)
        local dirtyShop, spill = findSpill()
        if spill then
            if not cleanSpill(token, dirtyShop, spill) then
                cooldown[spill] = os.clock() + FAIL_COOLDOWN
            end
            return
        end

        local button, pad = findPad()
        if button then
            if not buyPad(token, button, pad) then
                cooldown[button] = os.clock() + PAD_COOLDOWN
            end
            return
        end

        local upgradeId = findUpgrade()
        if upgradeId and not buyUpgrade(token, upgradeId) then
            cooldown[upgradeId] = os.clock() + UPGRADE_COOLDOWN
        end

        local bakeryShop, job = findBakery()
        if bakeryShop then
            runBakery(token, bakeryShop, job)
            return
        end

        local shop, lane = findLane()
        local restockShop = findRestockShop()

        if restockShop and (not lane or state.streak >= MAX_CASHIER_STREAK) then
            state.streak = 0
            if not restock(token, restockShop) then
                cooldown[restockShop] = os.clock() + FAIL_COOLDOWN
            end
        elseif lane then
            state.streak += 1
            if not serve(token, shop, lane) then
                cooldown[lane] = os.clock() + FAIL_COOLDOWN
            end
        end
    end

    local state = { streak = 0 }
    return {
        step = function() step(generation, state) end,
        stop = function() generation += 1 end,
    }
end

modules.Burger = function()
    local Players = game:GetService("Players")
    local ReplicatedStorage = game:GetService("ReplicatedStorage")

    local LP = Players.LocalPlayer
    local Net = require(ReplicatedStorage.Shared.UIKit).Net()
    local FoodModels = require(ReplicatedStorage.Shared.FoodModels)

    local ADD_DELAY = 0.2
    local PATTY_STOCK = 4 -- stok patty pas lagi sepi
    local FAIL_COOLDOWN = 5

    local running = true

    local cooldown = setmetatable({}, { __mode = "k" })

    ---------------------------------------------------------------- core
    local function attr(inst, name, default)
        local value = inst:GetAttribute(name)
        if value == nil then return default end
        return value
    end

    local function waitFor(timeout, predicate)
        local deadline = os.clock() + timeout
        while running and os.clock() < deadline do
            if predicate() then return true end
            task.wait(0.05)
        end
        return false
    end

    local function fire(shop, action, ...)
        report(shop, action)
        Net.Restaurant:Fire(shop.Name, action, ...)
    end

    local function free(station)
        local busy = attr(station, "Busy", 0)
        return not station:GetAttribute("Worker")
            and (busy == 0 or busy == LP.UserId)
            and (cooldown[station] or 0) < os.clock()
    end

    local function useStation(shop, station, prefix, arg, action)
        local stand = station:GetAttribute("Stand")
        local character = LP.Character
        if not (stand and character) then return false end
        character:PivotTo(CFrame.new(stand + Vector3.new(0, 1, 0)))
        task.wait(0.35)

        local function claimed() return station:GetAttribute("Busy") == LP.UserId end
        local ok, result = false, false

        fire(shop, prefix .. "Enter", arg)
        if waitFor(0.7, claimed) then
            ok = true
        else
            fire(shop, prefix .. "Enter", arg)
            ok = waitFor(1.8, claimed)
        end

        if ok then
            ok, result = pcall(action)
            if not ok then warn("[Burger] " .. tostring(result)) end
        end

        fire(shop, prefix .. "Exit", arg)
        return ok and result
    end

    local function findShop()
        local plots = workspace:FindFirstChild("Plots")
        local plot = plots and plots:FindFirstChild("Plot" .. tostring(LP:GetAttribute("Plot")))
        local mall = plot and plot:FindFirstChild("Mall")
        local shops = mall and mall:FindFirstChild("Shops")

        for _, shop in ipairs(shops and shops:GetChildren() or {}) do
            if shop:GetAttribute("Type") == "BurgerJoint" then return shop end
        end
        return nil
    end

    ---------------------------------------------------------------- grill
    local ACTIVE = { Raw = true, Cooking = true, Flip = true, Done = true }

    local function grill(shop, station, target)
        return useStation(shop, station, "Grill", nil, function()
            local deadline = os.clock() + 60

            while running and os.clock() < deadline and not station:GetAttribute("Worker") do
                local patties = attr(shop, "Patties", 0)
                local active, spots = 0, {}

                for index = 1, 6 do
                    local spot = station:FindFirstChild("Spot" .. index)
                    local state = spot and attr(spot, "State", "Empty")
                    if state and state ~= "Locked" then
                        spots[index] = spot
                        if ACTIVE[state] then active += 1 end
                    end
                end

                if patties >= target and active == 0 then return true end

                for index, spot in pairs(spots) do
                    local state = attr(spot, "State", "Empty")
                    local add = state == "Empty" and attr(shop, "Patties", 0) + active < target

                    if add or state == "Flip" or state == "Done" or state == "Burnt" then
                        fire(shop, "GrillTap", index)
                        waitFor(1, function() return attr(spot, "State", "Empty") ~= state end)
                        if add then active += 1 end
                        task.wait(0.1)
                    end
                end
                task.wait(0.15)
            end
            return false
        end)
    end

    ---------------------------------------------------------------- fryer
    local function fry(shop, station)
        return useStation(shop, station, "Fry", nil, function()
            local before = attr(shop, "Fries", 0)
            local deadline = os.clock() + 30

            while running and os.clock() < deadline do
                local state = attr(station, "State", "Empty")

                if attr(shop, "Fries", 0) > before and state == "Empty" then
                    return true
                elseif state == "Empty" then
                    fire(shop, "FryDrop")
                    waitFor(1.5, function() return attr(station, "State", "Empty") ~= "Empty" end)
                elseif state == "Frying" then
                    local doneAt = attr(station, "At", 0)
                    if workspace:GetServerTimeNow() >= doneAt then
                        fire(shop, "FryLift", workspace:GetServerTimeNow() - doneAt)
                        waitFor(1.5, function() return attr(station, "State", "Empty") ~= "Frying" end)
                    end
                elseif state == "Burnt" then
                    fire(shop, "FryToss")
                    task.wait(0.5)
                end
                task.wait(0.05)
            end
            return false
        end)
    end

    ---------------------------------------------------------------- order
    -- topping yang belum ke-unlock dideteksi dari attribute Needs di bin
    local function isUnlocked(shop, register, kind)
        if kind == "Fries" or kind == "Soda" then
            return register:FindFirstChild(kind) ~= nil
        end

        local bins = register:FindFirstChild("Bins")
        for _, bin in ipairs(bins and bins:GetChildren() or {}) do
            if bin:GetAttribute("Kind") == kind then
                local need = bin:GetAttribute("Needs")
                return not need or shop:GetAttribute("Has_" .. need) == true
            end
        end
        return false
    end

    -- return: jumlah patty & fries yang masih dibutuhin, atau nil kalau ada bahan locked
    local function remaining(shop, register)
        local steps = FoodModels.Steps(attr(register, "Order", ""))
        local patty, fries = 0, 0

        for index = attr(register, "Built", 0) + 1, #steps do
            local kind = steps[index]
            if not isUnlocked(shop, register, kind) then
                warn("[Burger] bahan belum ke-unlock: " .. kind)
                return nil
            end
            if kind == "Patty" then patty += 1 end
            if kind == "Fries" then fries += 1 end
        end
        return patty, fries
    end

    local function assemble(shop, register, number)
        return useStation(shop, register, "Reg", number, function()
            waitFor(1.5, function() return not register:GetAttribute("Appearing") end)

            while running and not register:GetAttribute("Worker") do
                local phase = attr(register, "Phase", "Empty")
                local steps = FoodModels.Steps(attr(register, "Order", ""))
                local built = attr(register, "Built", 0)

                if phase == "Ready" then
                    fire(shop, "RegServe", number)
                    return waitFor(2, function() return register:GetAttribute("Phase") ~= "Ready" end)
                elseif phase ~= "Order" then
                    return true
                end

                local kind = steps[built + 1]
                if kind then
                    -- stok habis: keluar dulu, scheduler yang masak
                    if kind == "Patty" and attr(shop, "Patties", 0) <= 0 then return true end
                    if kind == "Fries" and attr(shop, "Fries", 0) <= 0 then return true end

                    fire(shop, "RegAdd", number, kind)
                    if not waitFor(1.5, function() return attr(register, "Built", 0) > built end) then
                        warn("[Burger] server nolak bahan: " .. kind)
                        return false
                    end
                    task.wait(ADD_DELAY)
                elseif not waitFor(2, function() return register:GetAttribute("Phase") ~= "Order" end) then
                    return false
                end
            end
            return false
        end)
    end

    ---------------------------------------------------------------- tables
    local function clearTable(shop, dining)
        local stand = dining:GetAttribute("Stand")
        local character = LP.Character
        if not (stand and character) then return false end
        character:PivotTo(CFrame.new(stand + Vector3.new(0, 1, 0)))
        task.wait(0.35)

        fire(shop, "ClearNow", dining.Name)
        return waitFor(1.5, function() return attr(dining, "Dirty", 0) <= 0 end)
    end

    ---------------------------------------------------------------- scheduler
    local function step()
        local shop = findShop()
        if not shop or not shop:GetAttribute("Open") then return end

        if attr(LP, "Carry", "") ~= "" then
            return
        end

        local fixtures = shop:FindFirstChild("Fixtures")
        local registers = shop:FindFirstChild("Registers")
        if not (fixtures and registers) then return end

        local grillStation = fixtures:FindFirstChild("Grill")
        local fryer = fixtures:FindFirstChild("Fryer")
        local cap = attr(shop, "PattyCap", 8)

        local tables = shop:FindFirstChild("Tables")
        for _, dining in ipairs(tables and tables:GetChildren() or {}) do
            if Toggle.Tables and attr(dining, "Dirty", 0) > 0 and free(dining) then
                if not clearTable(shop, dining) then
                    cooldown[dining] = os.clock() + FAIL_COOLDOWN
                end
                return
            end
        end

        if not Toggle.Cook then return end

        for _, register in ipairs(registers:GetChildren()) do
            local number = register:GetAttribute("Register")
            local phase = attr(register, "Phase", "Empty")

            if number and phase ~= "Empty" and free(register) then
                local patty, fries = remaining(shop, register)

                if not patty then
                    cooldown[register] = os.clock() + FAIL_COOLDOWN
                elseif patty > attr(shop, "Patties", 0) then
                    if grillStation and free(grillStation) then
                        local target = math.min(math.max(patty, PATTY_STOCK), cap)
                        if not grill(shop, grillStation, target) then
                            cooldown[grillStation] = os.clock() + FAIL_COOLDOWN
                        end
                        return
                    end
                elseif fries > attr(shop, "Fries", 0) then
                    if fryer and free(fryer) then
                        if not fry(shop, fryer) then
                            cooldown[fryer] = os.clock() + FAIL_COOLDOWN
                        end
                        return
                    end
                else
                    if not assemble(shop, register, number) then
                        cooldown[register] = os.clock() + FAIL_COOLDOWN
                    end
                    return
                end
            end
        end

        -- lagi sepi: stok patty
        local stock = math.min(PATTY_STOCK, cap)
        if grillStation and free(grillStation) and attr(shop, "Patties", 0) < stock / 2 then
            if not grill(shop, grillStation, stock) then
                cooldown[grillStation] = os.clock() + FAIL_COOLDOWN
            end
        end
    end

    return {
        step = step,
        stop = function() running = false end,
    }
end

modules.Laundry = function()
    local Players = game:GetService("Players")
    local ReplicatedStorage = game:GetService("ReplicatedStorage")

    local LP = Players.LocalPlayer
    local Net = require(ReplicatedStorage.Shared.UIKit).Net()
    local Config = require(ReplicatedStorage.Framework).Config("Laundry")

    local ITEM_DELAY = 0.35 -- jeda antar baju masuk washer
    local FOLD_DELAY = 0.5 -- jeda antar baju dilipat
    local FAIL_COOLDOWN = 5

    local running = true

    local cooldown = setmetatable({}, { __mode = "k" })

    ---------------------------------------------------------------- core
    local function attr(inst, name, default)
        local value = inst:GetAttribute(name)
        if value == nil then return default end
        return value
    end

    local function waitFor(timeout, predicate)
        local deadline = os.clock() + timeout
        while running and os.clock() < deadline do
            if predicate() then return true end
            task.wait(0.05)
        end
        return false
    end

    local function fire(shop, action, ...)
        report(shop, action)
        Net.Laundry:Fire(shop.Name, action, ...)
    end

    local function carry()
        return LP:GetAttribute("Carry") or ""
    end

    local function ready(inst)
        return (cooldown[inst] or 0) < os.clock()
    end

    local function fail(inst)
        cooldown[inst] = os.clock() + FAIL_COOLDOWN
    end

    local function mine(inst)
        return inst:GetAttribute("Busy") == LP.UserId
    end

    local function free(inst)
        local busy = attr(inst, "Busy", 0)
        return not inst:GetAttribute("Worker") and (busy == 0 or busy == LP.UserId) and ready(inst)
    end

    local function teleport(position)
        local character = LP.Character
        if not (position and character) then return false end
        character:PivotTo(CFrame.new(position + Vector3.new(0, 1, 0)))
        task.wait(0.35)
        return true
    end

    -- Enter, tunggu server ngasih Busy ke kita, retry sekali
    local function claim(shop, station, enter, ...)
        fire(shop, enter, ...)
        if waitFor(0.8, function() return mine(station) end) then return true end
        fire(shop, enter, ...)
        return waitFor(1.8, function() return mine(station) end)
    end

    local function findShop()
        local plots = workspace:FindFirstChild("Plots")
        local plot = plots and plots:FindFirstChild("Plot" .. tostring(LP:GetAttribute("Plot")))
        local mall = plot and plot:FindFirstChild("Mall")
        local shops = mall and mall:FindFirstChild("Shops")

        for _, shop in ipairs(shops and shops:GetChildren() or {}) do
            if shop:GetAttribute("LaundryOpen") then return shop end
        end
        return nil
    end

    ---------------------------------------------------------------- washer
    local function findWasher(fixtures)
        local empty = nil
        for _, washer in ipairs(fixtures:GetChildren()) do
            if washer:IsA("Model") and washer:GetAttribute("Machine") and free(washer) then
                local state = attr(washer, "State", "Empty")
                if state == "Reserved" and washer:GetAttribute("ReservedBy") == LP.UserId then
                    return washer
                elseif state == "Empty" and not empty then
                    empty = washer
                end
            end
        end
        return empty
    end

    local function load(shop, washer)
        local kind = Config.ByKind[LP:GetAttribute("CarryKind") or ""]
        local garments = kind and kind.Garments or 3
        if not teleport(washer:GetAttribute("Stand")) then return false end

        local ok = false
        if claim(shop, washer, "LoadEnter", washer.Name) then
            for _ = 1, garments do
                if not running then break end
                fire(shop, "LoadItem", washer.Name)
                task.wait(ITEM_DELAY)
            end
            fire(shop, "LoadStart", washer.Name)
            ok = waitFor(2, function() return carry() ~= "Dirty" end)
        end

        fire(shop, "LoadExit", washer.Name)
        return ok
    end

    ---------------------------------------------------------------- take
    -- basket dengan Ticket paling kecil (antrian paling lama)
    local function nextBasket(counter)
        local bestIndex, bestTicket = nil, math.huge
        local index = 1

        while true do
            local drop = counter:FindFirstChild("Drop" .. index, true)
            if not drop then break end
            local ticket = attr(drop, "Ticket", 0)
            if attr(drop, "Kind", "") ~= "" and ticket < bestTicket then
                bestIndex, bestTicket = index, ticket
            end
            index += 1
        end
        return bestIndex
    end

    local function take(shop, counter, index)
        local drop = counter:FindFirstChild("Drop" .. index, true)
        local stand = counter:GetAttribute("DropStand") or (drop and drop.Position)
        if not teleport(stand) then return false end

        fire(shop, "Take", index)
        return waitFor(2, function() return carry() == "Dirty" end)
    end

    ---------------------------------------------------------------- fold
    local function findTable(fixtures)
        for _, fold in ipairs(fixtures:GetDescendants()) do
            if fold:IsA("Model") and fold.Name:match("^FoldTable")
                and not fold:GetAttribute("Worker")
                and attr(fold, "Busy", 0) == 0 and ready(fold)
                and (attr(fold, "Active", "") ~= "" or attr(fold, "Cart", "") ~= "") then
                return fold
            end
        end
        return nil
    end

    local function foldAll(shop, fold)
        if not teleport(fold:GetAttribute("Stand")) then return false end

        local function loaded()
            return mine(fold) and attr(fold, "Active", "") ~= ""
        end

        local ok = false
        if claim(shop, fold, "FoldEnter", fold.Name) and waitFor(2, loaded) then
            while running and loaded() do
                local ticket = attr(fold, "Ticket", 0)
                local kind = Config.ByKind[fold:GetAttribute("Active")]
                local total = fold:GetAttribute("ActiveN") or (kind and kind.Garments) or 3

                for _ = attr(fold, "Folded", 0) + 1, total do
                    if not (running and mine(fold)) then break end
                    fire(shop, "FoldItem", fold.Name)
                    task.wait(FOLD_DELAY)
                end
                ok = true

                -- tunggu basket berikutnya, kalau gak ada ya keluar
                local nextOne = waitFor(1.5, function()
                    return attr(fold, "Ticket", 0) ~= ticket and attr(fold, "Ticket", 0) ~= 0 and loaded()
                end)
                if not nextOne then break end
            end
        end

        fire(shop, "FoldExit", fold.Name)
        return ok
    end

    ---------------------------------------------------------------- serve
    local function serve(shop, counter)
        if not teleport(counter:GetAttribute("Stand")) then return false end

        local waiting = attr(counter, "Waiting", 0)
        fire(shop, "ServeEnter")
        waitFor(1.5, function() return mine(counter) end)

        local ok = false
        local slot = attr(counter, "WaitSlot", 0)
        if slot ~= 0 then
            fire(shop, "ServePick", slot)
            task.wait(1.2)
            fire(shop, "ServePay")
            ok = waitFor(2, function() return attr(counter, "Waiting", 0) ~= waiting end)
        end

        fire(shop, "ServeExit")
        return ok
    end

    ---------------------------------------------------------------- scheduler
    local function step()
        local shop = findShop()
        local fixtures = shop and shop:FindFirstChild("Fixtures")
        local counter = fixtures and fixtures:FindFirstChild("Counter")
        if not counter then return end

        local held = carry()
        if held == "Dirty" then
            local washer = findWasher(fixtures)
            if washer and not load(shop, washer) then fail(washer) end
            return
        elseif held ~= "" then
            return
        end

        if Toggle.LaundryServe and attr(counter, "Waiting", 0) ~= 0 and free(counter) then
            if not serve(shop, counter) then fail(counter) end
            return
        end

        local fold = Toggle.LaundryFold and findTable(fixtures)
        if fold then
            if not foldAll(shop, fold) then fail(fold) end
            return
        end

        local index = Toggle.LaundryWash and nextBasket(counter)
        if index and ready(shop) and findWasher(fixtures) then
            if not take(shop, counter, index) then fail(shop) end
        end
    end

    return {
        step = step,
        stop = function() running = false end,
    }
end

modules.PetCare = function()
    local Players = game:GetService("Players")
    local ReplicatedStorage = game:GetService("ReplicatedStorage")

    local LP = Players.LocalPlayer
    local Net = require(ReplicatedStorage.Shared.UIKit).Net()
    local Config = require(ReplicatedStorage.Framework).Config("PetCare")

    local SHAKE_DELAY = 0.3
    local SCRUB_DELAY = 0.5
    local THROW_DELAY = 1.6 -- nunggu pet balik bawa mainan
    local SOAP_DELAY = 2.5 -- tahap sabun cuma client-side, tetap dikasih jeda
    local FAIL_COOLDOWN = 5

    local running = true

    local cooldown = setmetatable({}, { __mode = "k" })

    ---------------------------------------------------------------- core
    local function attr(inst, name, default)
        local value = inst:GetAttribute(name)
        if value == nil then return default end
        return value
    end

    local function waitFor(timeout, predicate)
        local deadline = os.clock() + timeout
        while running and os.clock() < deadline do
            if predicate() then return true end
            task.wait(0.05)
        end
        return false
    end

    local function fire(shop, action, ...)
        report(shop, action)
        Net.Shop:Fire(shop.Name, action, ...)
    end

    local function fail(inst)
        cooldown[inst] = os.clock() + FAIL_COOLDOWN
    end

    local function mine(inst)
        return inst:GetAttribute("Busy") == LP.UserId
    end

    local function free(inst)
        local busy = attr(inst, "Busy", 0)
        return not inst:GetAttribute("Worker")
            and (busy == 0 or busy == LP.UserId)
            and (cooldown[inst] or 0) < os.clock()
    end

    local function teleport(position)
        local character = LP.Character
        if not (position and character) then return false end
        character:PivotTo(CFrame.new(position + Vector3.new(0, 1, 0)))
        task.wait(0.35)
        return true
    end

    local function claim(shop, station, enter, id)
        fire(shop, enter, id)
        if waitFor(0.8, function() return mine(station) end) then return true end
        fire(shop, enter, id)
        return waitFor(1.8, function() return mine(station) end)
    end

    -- teleport -> Enter -> action -> Exit
    local function session(shop, station, prefix, id, action)
        if not teleport(station:GetAttribute("Stand")) then return false end

        local ok, result = false, false
        if claim(shop, station, prefix .. "Enter", id) then
            ok, result = pcall(action)
            if not ok then warn("[PetCare] " .. tostring(result)) end
        end

        fire(shop, prefix .. "Exit", id)
        return ok and result
    end

    local function findShop()
        local plots = workspace:FindFirstChild("Plots")
        local plot = plots and plots:FindFirstChild("Plot" .. tostring(LP:GetAttribute("Plot")))
        local mall = plot and plot:FindFirstChild("Mall")
        local shops = mall and mall:FindFirstChild("Shops")

        for _, shop in ipairs(shops and shops:GetChildren() or {}) do
            if shop:FindFirstChild("Pens") and shop:GetAttribute("Open") then return shop end
        end
        return nil
    end

    local function needs(pen, kind)
        if attr(pen, "State", "Empty") ~= "Needs" then return false end
        return table.find(string.split(attr(pen, "Need", ""), ","), kind) ~= nil
    end

    ---------------------------------------------------------------- feed & play
    local function feed(shop, pen)
        local id = pen:GetAttribute("Pen")
        return session(shop, pen, "Feed", id, function()
            for _ = 1, Config.Feed.Shakes do
                if not (running and mine(pen)) then break end
                fire(shop, "FeedShake", id)
                task.wait(SHAKE_DELAY)
            end
            return waitFor(3, function() return not needs(pen, "Food") end)
        end)
    end

    local function play(shop, pen)
        local id = pen:GetAttribute("Pen")
        return session(shop, pen, "Play", id, function()
            for _ = 1, Config.Play.Throws do
                if not (running and mine(pen)) then break end
                fire(shop, "PlayThrow", id)
                task.wait(THROW_DELAY)
            end
            return waitFor(3, function() return not needs(pen, "Play") end)
        end)
    end

    ---------------------------------------------------------------- bath
    local function bath(shop, tub)
        local id = attr(tub, "Tub", 1)
        local function phase() return attr(tub, "Phase", "Empty") end

        return session(shop, tub, "Bath", id, function()
            if not waitFor(6, function() return phase() ~= "Empty" end) then return false end
            task.wait(1.5) -- nunggu pet nyampe di tub

            if phase() == "Scrub" then
                local dirt = attr(tub, "Dirt", "")
                for index = 1, #dirt do
                    if not (running and mine(tub)) then return false end
                    if dirt:sub(index, index) == "1" then
                        fire(shop, "BathScrub", id, index)
                        task.wait(SCRUB_DELAY)
                    end
                end
                if not waitFor(3, function() return phase() == "Rinse" end) then return false end
            end

            task.wait(SOAP_DELAY)
            for _ = 1, 3 do
                if phase() ~= "Rinse" then return true end
                fire(shop, "BathRinse", id)
                waitFor(1.5, function() return phase() ~= "Rinse" end)
            end
            return phase() ~= "Rinse"
        end)
    end

    ---------------------------------------------------------------- stamp (adopsi)
    local function stamp(shop, desk)
        local id = attr(desk, "Desk", 1)
        local function waiting() return attr(desk, "Phase", "Empty") == "Adopt" end

        return session(shop, desk, "Desk", id, function()
            local done = 0
            while running and mine(desk) and waiting() do
                local turn = desk:GetAttribute("Turn")
                task.wait(1.2) -- jeda kayak pemain asli
                if not waiting() then break end

                fire(shop, "DeskStamp", id)
                local accepted = waitFor(3, function()
                    return desk:GetAttribute("Turn") ~= turn or not waiting()
                end)
                if not accepted then break end
                done += 1
            end
            return done > 0
        end)
    end

    ---------------------------------------------------------------- restock rak (pola sama kayak mall_hub)
    local function carry()
        return LP:GetAttribute("Carry") or ""
    end

    local function carryLeft()
        return LP:GetAttribute("CarryLeft") or 0
    end

    local function fireMall(shop, action, ...)
        report(shop, action)
        Net.Mall:Fire(shop.Name, action, ...)
    end

    local function hasEmptySlot(section)
        return attr(section, "Fill", ""):find("0", 1, true) ~= nil
    end

    local function findSection(shop, percent)
        local shelves = shop:FindFirstChild("Shelves")
        for _, shelf in ipairs(shelves and shelves:GetChildren() or {}) do
            for _, section in ipairs(shelf:GetChildren()) do
                if section.Name:match("^Section_") and hasEmptySlot(section) and free(section)
                    and (not percent or emptyEnough(section, percent)) then
                    return section
                end
            end
        end
        return nil
    end

    local function getPallet(shop)
        local fixtures = shop:FindFirstChild("Fixtures")
        return fixtures and fixtures:FindFirstChild("SupplyPallet")
    end

    local function fillSection(shop, section)
        if not teleport(section:GetAttribute("Stand")) then return false end

        local key = section.Name:gsub("^Section_", "")
        fireMall(shop, "StockEnter", key)
        if not waitFor(0.8, function() return mine(section) end) then
            fireMall(shop, "StockEnter", key)
            if not waitFor(1.8, function() return mine(section) end) then
                fireMall(shop, "StockExit", key)
                return false
            end
        end

        local ok = true
        for index = 1, #attr(section, "Fill", "") do
            if not running or carryLeft() <= 0 then break end

            local function isEmpty()
                return attr(section, "Fill", ""):sub(index, index) == "0"
            end

            if isEmpty() then
                fireMall(shop, "StockSlot", key, index)
                if not waitFor(1.5, function() return not isEmpty() end) then
                    ok = false
                    break
                end
                task.wait(0.15)
            end
        end

        fireMall(shop, "StockExit", key)
        return ok
    end

    local function restock(shop)
        local pallet = getPallet(shop)
        if not pallet then return false end

        local function toPallet()
            return teleport(pallet:GetAttribute("Stand"))
        end

        if carry() ~= "Box" then
            if not toPallet() then return false end
            fireMall(shop, "TakeBox")
            if not waitFor(2, function() return carry() == "Box" and carryLeft() > 0 end) then
                return false
            end
        end

        while running and carry() == "Box" and carryLeft() > 0 do
            local section = findSection(shop)
            if not section then break end
            if not fillSection(shop, section) then fail(section) end
            task.wait(0.2)
        end

        -- balikin sisa dus biar tangan kosong
        if running and carry() == "Box" then
            if not toPallet() then return false end
            fireMall(shop, "DropCarry")
            return waitFor(2, function() return carry() ~= "Box" end)
        end
        return true
    end

    ---------------------------------------------------------------- scheduler
    -- daftar desk & tub di-cache 5 detik biar ringan di HP
    local cache = { shop = nil, at = 0, desks = {}, tubs = {} }

    local function stations(shop)
        if cache.shop ~= shop or os.clock() - cache.at > 5 then
            cache.shop, cache.at, cache.desks, cache.tubs = shop, os.clock(), {}, {}
            for _, inst in ipairs(shop:GetDescendants()) do
                if inst:GetAttribute("Stand") then
                    if inst:GetAttribute("Desk") then table.insert(cache.desks, inst) end
                    if inst:GetAttribute("Tub") then table.insert(cache.tubs, inst) end
                end
            end
        end
        return cache
    end

    local function run(job, shop, station)
        if not job(shop, station) then fail(station) end
    end

    local function step()
        local shop = findShop()
        if not shop then return end

        -- lagi bawa dus buat toko ini: beresin dulu
        if carry() ~= "" then
            local slot = LP:GetAttribute("CarrySlot") or ""
            if Toggle.PetRestock and carry() == "Box" and (slot == "" or slot == shop.Name) then
                restock(shop)
            end
            return
        end

        -- desk dikenali dari attribute "Desk"; duit adopsi diprioritasin
        for _, desk in ipairs(stations(shop).desks) do
            if Toggle.PetStamp and free(desk)
                and attr(desk, "Phase", "Empty") == "Adopt" then
                return run(stamp, shop, desk)
            end
        end

        local pens = shop.Pens:GetChildren()
        local dirty = false

        for _, pen in ipairs(pens) do
            if Toggle.PetBath and needs(pen, "Bath") then dirty = true end

            if free(pen) then
                if Toggle.PetFeed and needs(pen, "Food") and not shop:GetAttribute("Has_HireFeeder") then
                    return run(feed, shop, pen)
                elseif Toggle.PetPlay and needs(pen, "Play") and not shop:GetAttribute("Has_HireTrainer") then
                    return run(play, shop, pen)
                end
            end
        end

        -- tub dikenali dari attribute "Tub"
        for _, tub in ipairs(stations(shop).tubs) do
            if Toggle.PetBath and free(tub)
                and (dirty or attr(tub, "Phase", "Empty") ~= "Empty") then
                return run(bath, shop, tub)
            end
        end

        -- prioritas paling bawah: isi rak
        if Toggle.PetRestock and not shop:GetAttribute("Has_HireStocker") and not LP:GetAttribute("InTutorial")
            and (cooldown[shop] or 0) < os.clock() and findSection(shop, Settings.PetRestockAt) then
            if not restock(shop) then fail(shop) end
        end
    end

    return {
        step = step,
        stop = function() running = false end,
    }
end

-- =====================================================================
-- SCHEDULER: cuma 1 thread, jadi teleport gak mungkin tabrakan
-- =====================================================================
local loopDelay = 0.4
local loaded = {}
local order = {
    { name = "Mall",    keys = { "Cashier", "Restock", "Bakery", "Clean", "Build", "Hire", "Upgrade" } },
    { name = "Burger",  keys = { "Cook", "Tables" } },
    { name = "Laundry", keys = { "LaundryWash", "LaundryFold", "LaundryServe" } },
    { name = "PetCare", keys = { "PetStamp", "PetFeed", "PetPlay", "PetBath", "PetRestock" } },
}

local function enabled(keys)
    for _, key in ipairs(keys) do
        if Toggle[key] then return true end
    end
    return false
end

-- module baru di-require pas pertama dipakai
local function getModule(name)
    if loaded[name] == nil then
        local good, result = pcall(modules[name])
        if not good then warn("[Hub] " .. name .. " failed to load: " .. tostring(result)) end
        loaded[name] = good and result or false
    end
    return loaded[name]
end

task.spawn(function()
    while alive do
        for _, entry in ipairs(order) do
            if not alive then break end
            if enabled(entry.keys) then
                local mod = getModule(entry.name)
                if mod then
                    local good, err = pcall(mod.step)
                    if not good then warn("[Hub] " .. entry.name .. ": " .. tostring(err)) end
                end
            end
        end
        task.wait(loopDelay)
    end
end)

local function money(n)
    n = math.floor(tonumber(n) or 0)
    local neg = n < 0
    if neg then n = -n end
    local s = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    s = s:gsub("^,", "")
    return (neg and "-$" or "$") .. s
end

local startCash = tonumber(LP:GetAttribute("Cash")) or 0
local startTime = os.clock()

local function getShops()
    local plots = workspace:FindFirstChild("Plots")
    local plot = plots and plots:FindFirstChild("Plot" .. tostring(LP:GetAttribute("Plot")))
    local mall = plot and plot:FindFirstChild("Mall")
    local shops = mall and mall:FindFirstChild("Shops")
    return shops and shops:GetChildren() or {}
end

local function countChildren(folder, predicate)
    local n = 0
    for _, child in ipairs(folder and folder:GetChildren() or {}) do
        if predicate(child) then n += 1 end
    end
    return n
end

local function emptySlots(shop)
    local n = 0
    for _, name in ipairs({ "Fixtures", "Shelves", "Bakery" }) do
        local folder = shop:FindFirstChild(name)
        for _, inst in ipairs(folder and folder:GetDescendants() or {}) do
            local fill = inst:GetAttribute("Fill")
            if type(fill) == "string" then
                local _, zeros = fill:gsub("0", "")
                n += zeros
            end
        end
    end
    return n
end

local function describeShop(shop)
    local title = shop:GetAttribute("VariantName") or shop:GetAttribute("Config")
        or shop:GetAttribute("Type") or "Shop"
    local open = shop:GetAttribute("Open") or shop:GetAttribute("LaundryOpen")
    local parts = {}

    if shop:FindFirstChild("Registers") then
        table.insert(parts, "Patties " .. (shop:GetAttribute("Patties") or 0))
        table.insert(parts, "Fries " .. (shop:GetAttribute("Fries") or 0))
        table.insert(parts, "Orders " .. countChildren(shop.Registers, function(r)
            return (r:GetAttribute("Phase") or "Empty") ~= "Empty"
        end))
        table.insert(parts, "Dirty tables " .. countChildren(shop:FindFirstChild("Tables"), function(t)
            return (t:GetAttribute("Dirty") or 0) > 0
        end))
    end

    if shop:FindFirstChild("Lanes") then
        table.insert(parts, "Lanes waiting " .. countChildren(shop.Lanes, function(l)
            local phase = l:GetAttribute("Phase")
            return phase == "Scan" or phase == "Pay"
        end))
    end

    if shop:GetAttribute("LaundryOpen") then
        local fixtures = shop:FindFirstChild("Fixtures")
        local counter = fixtures and fixtures:FindFirstChild("Counter")
        table.insert(parts, "Washers running " .. countChildren(fixtures, function(w)
            local state = w:GetAttribute("State")
            return state == "Wash" or state == "Dry"
        end))
        table.insert(parts, "Pick-up " .. ((counter and counter:GetAttribute("Waiting") or 0) ~= 0 and "waiting" or "none"))
    end

    if shop:FindFirstChild("Pens") then
        table.insert(parts, "Pets need care " .. countChildren(shop.Pens, function(p)
            return p:GetAttribute("State") == "Needs"
        end))
    end

    if shop:FindFirstChild("Spills") then
        table.insert(parts, "Spills " .. #shop.Spills:GetChildren())
    end
    table.insert(parts, "Empty slots " .. emptySlots(shop))

    return string.format("[%s] %s (%s)\n%s", shop.Name, title, open and "Open" or "Closed", table.concat(parts, " | "))
end

local ACTION_LABELS = {
    { "Pay", "Checkouts" }, { "RegServe", "Burgers served" }, { "ClearNow", "Tables cleared" },
    { "ServePay", "Laundry pick-ups" }, { "DeskStamp", "Adoptions" }, { "FeedEnter", "Pets fed" },
    { "BathEnter", "Pet baths" }, { "SpillEnter", "Spills mopped" }, { "TakeBox", "Boxes grabbed" },
}

local function getStats()
    local cash = tonumber(LP:GetAttribute("Cash")) or 0
    local elapsed = math.floor(os.clock() - startTime)
    local shops = getShops()
    table.sort(shops, function(x, y) return x.Name < y.Name end)

    local overview = string.format(
        "Cash: %s\nCash change: %s\nRebirths: %s\nShops: %d\nUptime: %02d:%02d:%02d",
        money(cash), money(cash - startCash), tostring(LP:GetAttribute("Rebirths") or 0), #shops,
        elapsed // 3600, elapsed % 3600 // 60, elapsed % 60)

    local lines = {}
    for _, shop in ipairs(shops) do
        table.insert(lines, describeShop(shop))
    end
    local live = #lines > 0 and table.concat(lines, "\n\n") or "No shops found."

    local done = { "Last: " .. stats.last }
    for _, pair in ipairs(ACTION_LABELS) do
        local count = stats.counts[pair[1]]
        if count then table.insert(done, pair[2] .. ": " .. count) end
    end
    return overview, live, table.concat(done, "\n")
end

local function stop()
    alive = false
    for key in pairs(Toggle) do Toggle[key] = false end
    for _, mod in pairs(loaded) do
        if mod then pcall(mod.stop) end
    end
    env.MyMallLogicStop = nil
end
env.MyMallLogicStop = stop

return {
    Toggle = Toggle,
    Settings = Settings,
    getStats = getStats,
    setLoopDelay = function(value) loopDelay = tonumber(value) or 0.4 end,
    stop = stop,
}
