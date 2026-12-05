local HUB_NAME = "ChessBlox"
local VERSION  = "v1.0"
local YT_LINK  = "https://www.youtube.com/@RansbloxScript"
local WEB_LINK = "https://ransblox.net"

-- Re-execute safety: unload the previous instance first
if _G.CHESSBLOX_Unload then pcall(_G.CHESSBLOX_Unload) end

pcall(function() setclipboard(YT_LINK) end)

local ok, WindUI = pcall(function()
    return loadstring(game:HttpGet("https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"))()
end)
if not ok or not WindUI then return end

-- CONNECTION MANAGER
local Connections = {}
local function bind(signal, fn)
    local c = signal:Connect(fn)
    table.insert(Connections, c)
    return c
end

-- =====================================================================
-- GAME (ChessBlox)
-- =====================================================================
local alive = true

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local ChessEngine = require(ReplicatedStorage.ChessShared.ChessEngine)
local ChessAI = require(ReplicatedStorage.ChessShared.ChessAI)

local ChessRemotes = ReplicatedStorage:WaitForChild("ChessRemotes")
local MoveRemote = ChessRemotes:WaitForChild("Move")
local TableStateRemote = ChessRemotes:WaitForChild("TableState")
local GetAllRemote = ChessRemotes:WaitForChild("GetAll")

local LocalPlayer = Players.LocalPlayer
local httpRequest = request or http_request or (http and http.request)

-- ====== FEN encoder: ChessEngine.state -> FEN string ======
local PIECE_CHAR = { [1] = "p", [2] = "n", [3] = "b", [4] = "r", [5] = "q", [6] = "k" }

local function boardToFen(state)
    local rows = {}
    for rank = 8, 1, -1 do
        local row = {}
        local emptyCount = 0
        for file = 1, 8 do
            local sq = (rank - 1) * 8 + file
            local piece = state.board[sq]
            if piece == 0 then
                emptyCount = emptyCount + 1
            else
                if emptyCount > 0 then
                    row[#row + 1] = tostring(emptyCount)
                    emptyCount = 0
                end
                local char = PIECE_CHAR[math.abs(piece)]
                row[#row + 1] = (piece > 0) and char:upper() or char
            end
        end
        if emptyCount > 0 then
            row[#row + 1] = tostring(emptyCount)
        end
        rows[#rows + 1] = table.concat(row)
    end
    local placement = table.concat(rows, "/")
    local turnChar = (state.turn == 1) and "w" or "b"

    local castle = state.castle or 0
    local castleStr = ""
    if bit32.band(castle, 1) ~= 0 then castleStr = castleStr .. "K" end
    if bit32.band(castle, 2) ~= 0 then castleStr = castleStr .. "Q" end
    if bit32.band(castle, 4) ~= 0 then castleStr = castleStr .. "k" end
    if bit32.band(castle, 8) ~= 0 then castleStr = castleStr .. "q" end
    if castleStr == "" then castleStr = "-" end

    local epStr = "-"
    if state.ep then
        epStr = ChessEngine.squareName(state.ep)
    end

    return string.format("%s %s %s %s %d %d", placement, turnChar, castleStr, epStr, state.halfmove or 0, state.fullmove or 1)
end

-- ====== UCI move parser: "e2e4" / "e7e8q" -> {from, to, promo} ======
local PROMO_CHAR = { q = 5, r = 4, b = 3, n = 2 }

local function squareFromAlgebraic(alg)
    local file = string.byte(alg, 1) - 96
    local rank = tonumber(alg:sub(2, 2))
    return (rank - 1) * 8 + file
end

local function parseUciMove(uci)
    local from = squareFromAlgebraic(uci:sub(1, 2))
    local to = squareFromAlgebraic(uci:sub(3, 4))
    local promo = PROMO_CHAR[uci:sub(5, 5):lower()]
    return from, to, promo
end

-- ====== API callers ======
-- stockfish.online's public API caps out around depth 15 on the free tier;
-- asking for more (e.g. our old "Maximum" = 18) reliably comes back as a bad
-- response unless the account has paid balance. We clamp the request depth
-- and, if it still fails, retry once at a safely low depth before giving up.
local STOCKFISH_ONLINE_MAX_DEPTH = 15
local STOCKFISH_ONLINE_RETRY_DEPTH = 10

-- Dulu bad response cuma di-warn() ke console (ga keliatan sama user).
-- Sekarang tampil sebagai notif WindUI biar user paham kenapa move-nya delay/ganti engine.
local function notifyEngineIssue(content)
    pcall(function()
        WindUI:Notify({ Title = "ChessBlox Engine", Content = content, Icon = "alert-triangle", Duration = 3 })
    end)
end

local function callStockfishOnlineAt(fen, depth)
    local url = string.format("https://stockfish.online/api/s/v2.php?fen=%s&depth=%d", HttpService:UrlEncode(fen), depth)
    local ok1, result = pcall(function() return httpRequest({ Url = url, Method = "GET" }) end)
    if not ok1 or not result or (result.StatusCode and result.StatusCode ~= 200) then
        return nil, "stockfish.online request failed"
    end
    local ok2, body = pcall(function() return HttpService:JSONDecode(result.Body) end)
    if not ok2 or not body or not body.success then
        return nil, "stockfish.online bad response"
    end
    local uci = (body.bestmove or ""):match("bestmove%s+(%S+)")
    if not uci then return nil, "stockfish.online: no bestmove" end
    return uci, nil
end

local function callStockfishOnline(fen, depth)
    local clampedDepth = math.min(depth, STOCKFISH_ONLINE_MAX_DEPTH)
    local uci, err = callStockfishOnlineAt(fen, clampedDepth)
    if uci then return uci, nil end

    -- bad response at the clamped depth too (e.g. no paid balance for higher
    -- depths) -> retry once at a conservatively low depth before giving up.
    if clampedDepth > STOCKFISH_ONLINE_RETRY_DEPTH then
        notifyEngineIssue("Stockfish Online failed at depth " .. clampedDepth .. ", retrying at a lower depth...")
        uci, err = callStockfishOnlineAt(fen, STOCKFISH_ONLINE_RETRY_DEPTH)
        if uci then return uci, nil end
    end

    return nil, err
end

local function callChessApiCom(fen, depth)
    local payload = HttpService:JSONEncode({ fen = fen, depth = depth })
    local ok1, result = pcall(function()
        return httpRequest({
            Url = "https://chess-api.com/v1",
            Method = "POST",
            Headers = { ["Content-Type"] = "application/json" },
            Body = payload,
        })
    end)
    if not ok1 or not result or (result.StatusCode and result.StatusCode ~= 200) then
        return nil, "chess-api.com request failed"
    end
    local ok2, body = pcall(function() return HttpService:JSONDecode(result.Body) end)
    if not ok2 or not body or not body.move then
        return nil, "chess-api.com bad response"
    end
    return body.move, nil
end

-- ====== Engine state ======
local ENGINE_LOCAL = "Local (offline)"
local ENGINE_STOCKFISH_ONLINE = "Stockfish Online"
local ENGINE_CHESS_API = "Chess-API.com"

local currentEngine = ENGINE_STOCKFISH_ONLINE
local apiDepth = 12

local BASE_CONFIG = { depth = 5, noise = 0, blunder = 0, q = true }

local function pickThinkTime(remainingSeconds)
    if remainingSeconds <= 10 then return 0.2 end
    return math.clamp(remainingSeconds / 25, 0.3, 4.5)
end

local function myRemainingSeconds(data, myColor)
    local clock = data.clock
    if not clock then return 60 end
    local mySide = (myColor == 1) and "white" or "black"
    local remaining = clock[mySide] or 60
    if clock.running and data.turn == myColor then
        remaining = remaining - (os.time() - clock.since)
    end
    return math.max(remaining, 0.1)
end

local function stateFromTableData(data)
    local state = ChessEngine.new()
    for i = 1, 64 do
        local piece = data.board[i] or 0
        state.board[i] = piece
        if piece == 6 then
            state.kingSq[1] = i
        elseif piece == -6 then
            state.kingSq[-1] = i
        end
    end
    state.turn = data.turn
    return state
end

-- Return bestMove, sourceLabel
-- fen di-pass dari caller (bukan dihitung ulang di sini) karena autoMoveOnce udah
-- butuh fen-nya duluan buat dedupe check sebelum masuk sini
local function getBestMove(state, fen, thinkTime)
    if currentEngine == ENGINE_STOCKFISH_ONLINE then
        local uci, err = callStockfishOnline(fen, apiDepth)
        if uci then
            local from, to, promo = parseUciMove(uci)
            return { from = from, to = to, promo = promo }, "Stockfish Online"
        end
        notifyEngineIssue("Stockfish Online failed, switching to Chess-API.com...")
        uci, err = callChessApiCom(fen, apiDepth)
        if uci then
            local from, to, promo = parseUciMove(uci)
            return { from = from, to = to, promo = promo }, "Chess-API.com (fallback)"
        end
        notifyEngineIssue("Connection seems unstable, using the Local Engine for now.")

    elseif currentEngine == ENGINE_CHESS_API then
        local uci, err = callChessApiCom(fen, apiDepth)
        if uci then
            local from, to, promo = parseUciMove(uci)
            return { from = from, to = to, promo = promo }, "Chess-API.com"
        end
        notifyEngineIssue("Connection seems unstable, using the Local Engine for now.")
    end

    -- fallback terakhir / mode Local: ChessAI negamax lokal, selalu berhasil (no network)
    local config = {
        depth = BASE_CONFIG.depth,
        noise = BASE_CONFIG.noise,
        blunder = BASE_CONFIG.blunder,
        q = BASE_CONFIG.q,
        time = thinkTime,
    }
    local move = ChessAI.chooseMove(state, config)
    return move, "Local Engine"
end

-- ====== Table state tracking ======
local tableStates = {}

local function refreshAllTables()
    local ok1, data = pcall(function() return GetAllRemote:InvokeServer() end)
    if ok1 and type(data) == "table" then
        for tableId, tdata in pairs(data) do
            tableStates[tonumber(tableId) or tableId] = tdata
        end
    end
end

bind(TableStateRemote.OnClientEvent, function(tableId, data)
    tableStates[tableId] = data
end)

refreshAllTables()

local function findMyTable()
    for tableId, data in pairs(tableStates) do
        local white = data.white
        local black = data.black
        local isMine = (white and white.userId == LocalPlayer.UserId) or (black and black.userId == LocalPlayer.UserId)
        if data.status == "playing" and isMine then
            local myColor = (white and white.userId == LocalPlayer.UserId) and 1 or -1
            return tableId, data, myColor
        end
    end
    return nil
end

-- ====== Autoplay loop ======
local autoRunning = false
local autoBusy = false
local autoStatus = "Idle"
local setAutoStatus = function() end

-- ====== Best-move highlight (reuses game's own overlay pattern) ======
local Workspace = game:GetService("Workspace")
local highlightEnabled = true

local function findTableModel(tableId)
    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst:GetAttribute("TableId") == tableId then
            return inst
        end
    end
    return nil
end

local function findOverlaysFolder(tableId)
    local chessLocal = Workspace:FindFirstChild("ChessLocal")
    local tableFolder = chessLocal and chessLocal:FindFirstChild("Table" .. tostring(tableId))
    return tableFolder and tableFolder:FindFirstChild("Overlays")
end

local function clearBestMoveHighlight(tableId)
    local overlays = findOverlaysFolder(tableId)
    if not overlays then return end
    for _, child in ipairs(overlays:GetChildren()) do
        if child.Name == "BestMoveHL" then
            child:Destroy()
        end
    end
end

-- Bikin highlight SEKALI, nempel sampai clearBestMoveHighlight dipanggil manual
-- (jangan dipanggil berulang di loop/tick -- bakal keliatan kedip)
local function highlightBestMove(tableId, fromSq, toSq)
    if not highlightEnabled then return end

    local tableModel = findTableModel(tableId)
    if not tableModel then return end

    local board = tableModel:FindFirstChild("Board")
    if not board then return end

    local overlays = findOverlaysFolder(tableId)
    if not overlays then return end

    clearBestMoveHighlight(tableId) -- bersihin sisa highlight move sebelumnya (bukan tiap tick)

    local sqSize = tableModel:GetAttribute("SquareSize") or 0.375
    local surfaceY = board.Size.Y / 2 + 0.02

    local function makeTile(sq, color, transparency)
        local file = ChessEngine.fileOf(sq)
        local rank = ChessEngine.rankOf(sq)
        local part = Instance.new("Part")
        part.Name = "BestMoveHL"
        part.Anchored = true
        part.CanCollide = false
        part.CanQuery = false
        part.CanTouch = false
        part.CastShadow = false
        part.Material = Enum.Material.SmoothPlastic
        part.Color = color
        part.Transparency = transparency
        part.Size = Vector3.new(sqSize, 0.006, sqSize)
        part.CFrame = board.CFrame
            * CFrame.new((file - 4.5) * sqSize, surfaceY, -(rank - 4.5) * sqSize)
            * CFrame.new(0, 0.002, 0)
        part.Parent = overlays
        return part
    end

    makeTile(fromSq, Color3.fromRGB(80, 220, 120), 0.3)
    makeTile(toSq, Color3.fromRGB(80, 220, 120), 0.15)
end

-- Throttle buat fallback refresh (lihat autoMoveOnce): server cuma nge-broadcast
-- TableStateRemote pas ADA MOVE, bukan pas status table jadi "playing". Jadi kalau
-- match baru mulai dan gilirannya langsung ke kita, findMyTable() bakal nihil terus
-- sampai ada move manual yang trigger push pertama. Fallback: InvokeServer manual,
-- tapi di-throttle biar ga spam tiap tick.
local lastRefreshAttempt = 0
local REFRESH_COOLDOWN = 2 -- detik

-- FEN terakhir yang udah kita proses & eksekusi per tableId. Dipake buat dedupe:
-- kalau TableStateRemote telat push board baru abis kita FireServer (data.turn
-- di cache lokal masih "giliran kita" padahal move udah dikirim), tanpa ini
-- autoMoveOnce bakal reprocess board YANG SAMA tiap tick -> getBestMove ulang ->
-- highlightBestMove destroy+recreate tile di posisi yang sama -> keliatan ngedip.
local lastHandledFen = {}

local function autoMoveOnce()
    if autoBusy then return end
    autoBusy = true

    local tableId, data, myColor = findMyTable()

    if not tableId then
        -- match baru yang belum pernah ada move sama sekali -> tableStates kita
        -- masih kosong/stale buat table ini. Coba sync manual, throttled.
        local now = os.time()
        if now - lastRefreshAttempt >= REFRESH_COOLDOWN then
            lastRefreshAttempt = now
            refreshAllTables()
            tableId, data, myColor = findMyTable()
        end
    end

    if not tableId then
        setAutoStatus("Not currently in a match.")
        autoBusy = false
        return
    end

    if data.turn ~= myColor then
        setAutoStatus("Waiting for opponent's turn...")
        autoBusy = false
        return
    end

    local state = stateFromTableData(data)
    local fen = boardToFen(state)

    if lastHandledFen[tableId] == fen then
        -- board belum berubah dari move terakhir yang kita kirim -> server
        -- belum sync, skip diem-diem (jangan recompute/re-highlight)
        autoBusy = false
        return
    end

    local remaining = myRemainingSeconds(data, myColor)
    local thinkTime = pickThinkTime(remaining)

    local bestMove, source = getBestMove(state, fen, thinkTime)
    if not bestMove then
        setAutoStatus("No move found from any source (checkmate/stalemate?).")
        autoBusy = false
        return
    end

    lastHandledFen[tableId] = fen

    setAutoStatus(string.format("(%s) %d -> %d | %.0fs left", source, bestMove.from, bestMove.to, remaining))
    highlightBestMove(tableId, bestMove.from, bestMove.to)
    task.wait(0.6) -- jeda biar highlight sempat keliatan sebelum move dieksekusi
    MoveRemote:FireServer(tableId, bestMove.from, bestMove.to, bestMove.promo)

    autoBusy = false
end

task.spawn(function()
    while alive do
        task.wait(1)
        if autoRunning then pcall(autoMoveOnce) end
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
    Icon = "crown",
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
Tabs.Home = Window:Tab({ Title = "Home", Icon = icon("house", "home"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Auto = Window:Tab({ Title = "Main", Icon = icon("crown", "house"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Misc = Window:Tab({ Title = "Misc", Icon = icon("info"), IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })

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

-- ===== MAIN TAB (Chess Autoplay) =====
local AutoBox = section(Tabs.Auto, "Auto Play", "crown")

AutoBox:Paragraph({
    Title = "⚠️ Having connection issues?",
    Desc = "If you keep getting failure notifications from Stockfish Online or Chess-API.com, "
        .. "switch the Chess Engine dropdown above to \"Local (offline)\". "
        .. "It's a bit weaker, but it works completely offline.",
})

AutoBox:Dropdown({
    Title = "Chess Engine",
    Flag = "ChessEngineChoice",
    Desc = "Choose the best-move source. External API falls back to Local automatically if it fails.",
    Values = { ENGINE_STOCKFISH_ONLINE, ENGINE_CHESS_API, ENGINE_LOCAL },
    Value = ENGINE_STOCKFISH_ONLINE,
    Callback = function(v)
        currentEngine = pickValue(v)
        setAutoStatus("Engine switched to: " .. currentEngine)
    end,
})

AutoBox:Dropdown({
    Title = "API Search Depth",
    Desc = "Higher depth = stronger but slower (API mode only).",
    Flag = "ApiSearchDepth",
    Values = { "Fastest", "Balanced", "Strong", "Very Strong", "Maximum" },
    Value = "Balanced",
    Callback = function(v)
        local choice = pickValue(v)
        local depthMap = {
            ["Fastest"] = 4,
            ["Balanced"] = 8,
            ["Strong"] = 12,
            ["Very Strong"] = 15,
            ["Maximum"] = 18,
        }
        apiDepth = depthMap[choice] or 8
    end,
})

AutoBox:Toggle({
    Title = "Auto Play",
    Desc = "Automatically plays the best move on every one of our turns.",
    Value = false,
    Callback = function(v)
        autoRunning = v
        setAutoStatus(v and "Running..." or "Stopped")
    end,
})

AutoBox:Toggle({
    Title = "Highlight Best Move",
    Desc = "Shows a green highlight on the board for the move about to be played.",
    Value = true,
    Callback = function(v)
        highlightEnabled = v
    end,
})

-- Status paragraph removed from GUI; setAutoStatus kept as a no-op so
-- existing calls elsewhere in the script don't error.
setAutoStatus = function() end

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
    Desc = "Dropdowns with a Flag are saved automatically on change and reloaded on your next join.",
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
    if _G.CHESSBLOX_Unloaded == Window then return end
    _G.CHESSBLOX_Unloaded = Window
    alive = false
    autoRunning = false

    -- bersihin overlay BestMoveHL yang mungkin masih nempel di board sebelum mati
    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst.Name == "BestMoveHL" then
            pcall(function() inst:Destroy() end)
        end
    end

    for _, c in ipairs(Connections) do pcall(function() c:Disconnect() end) end
    pcall(function() Window:Destroy() end)
    _G.CHESSBLOX_Unload = nil
end
_G.CHESSBLOX_Unload = unload

local DangerBox = section(Tabs.Misc, "Script", "power")
DangerBox:Button({
    Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x",
    Callback = unload,
})

Tabs.Misc:Paragraph({ Title = HUB_NAME, Desc = "Made by Ransblox Scripts • " .. VERSION })

if Window.Folder and Window.ConfigManager then
    Window.ConfigManager:CreateConfig("default", true)
end
