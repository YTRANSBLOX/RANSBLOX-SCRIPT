local HUB_NAME = "Play Chess!"
local VERSION  = "v1.0"
local YT_LINK  = "https://www.youtube.com/@RansbloxScript"
local WEB_LINK = "https://ransblox.net"
local SCRIPT_URL = "https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/PlayChess.lua"

-- Re-execute safety: unload the previous instance first, then immediately
-- claim the unload slot so a second/third fast re-run can't slip in before
-- this instance finishes building and registers its own real unload below.
if _G.PLAYCHESS_Unload then pcall(_G.PLAYCHESS_Unload) end
_G.PLAYCHESS_Unload = function() end

local ok, WindUI = pcall(function()
	return loadstring(game:HttpGet("https://raw.githubusercontent.com/YTRANSBLOX/RANSBLOX-SCRIPT/refs/heads/main/maingui.lua"))()
end)
if not ok or type(WindUI) ~= "table" or type(WindUI.CreateWindow) ~= "function" then
	_G.PLAYCHESS_Unload = nil
	return
end

-- CONNECTION MANAGER
local Connections = {}
local function bind(signal, fn)
	local c = signal:Connect(fn)
	table.insert(Connections, c)
	return c
end

-- =====================================================================
-- AUTO EXECUTE (built in: relaunches the script after every teleport)
-- =====================================================================
local Players = game:GetService("Players")
local queueFn = queue_on_teleport or (syn and syn.queue_on_teleport) or (fluxus and fluxus.queue_on_teleport)

local queuedOnce = false
local function queueSelf()
	if queuedOnce then return false, "Already queued for this teleport" end
	if not queueFn then return false, "Executor has no queue_on_teleport" end
	if SCRIPT_URL == "" then return false, "SCRIPT_URL is empty" end
	queuedOnce = true
	queueFn(('loadstring(game:HttpGet("%s"))()'):format(SCRIPT_URL))
	return true
end

bind(Players.LocalPlayer.OnTeleport, function()
	pcall(queueSelf)
end)

-- =====================================================================
-- GAME (PLAY CHESS!)
-- =====================================================================
local alive = true

local RS = game:GetService("ReplicatedStorage")
local LocalPlayer = Players.LocalPlayer
local PlayerScripts = LocalPlayer:WaitForChild("PlayerScripts")

local HttpService = game:GetService("HttpService")

local Analysis = require(PlayerScripts.Modules.Analysis)
local BoardController = require(PlayerScripts.Controllers.BoardController)
local GameController = require(PlayerScripts.Controllers.GameController)
local PlayController = require(PlayerScripts.Controllers.PlayController)
local Net = require(PlayerScripts.Modules.Net)
local ChessEngine = require(RS.Shared.Modules.Chess.Engine) -- buat convert posisi internal -> FEN (confirmed: Engine.toFen ada & match)

-- =====================================================================
-- MY COLOR TRACKER
-- FIX v1.1: GameController.current() balikin match object aktif langsung
-- dari replica state (field .you = warna asli kita), BUKAN tebakan dari
-- board position kayak versi lama (pos.side itu "side to move", bukan
-- "warna gw" — makanya kadang ketuker pas race condition kejadian).
-- Data ini udah tersedia begitu match sync masuk, independen dari kapan
-- setInput() dipanggil, jadi nggak ada race condition lagi walaupun
-- server udah auto-start match sebelum script ini sempat execute.
-- =====================================================================
local myColor = nil
local onMoveCallback = nil -- ini v_u_32: callback yang harusnya ditrigger abis play(), biar network/sync layer tau

-- botStatus/setBotStatus didefinisiin di sini (bukan di bawah deket GUI)
-- karena tryAutoPlayAgain() di bawah butuh manggil setBotStatus sebagai
-- upvalue. Placeholder ini direassign ke implementasi asli pas StatusP
-- udah dibikin di section GUI nanti — placeholder no-op aman dipanggil
-- kapan aja sebelum itu.
local botStatus = "Idle"
local setBotStatus = function() end

-- =====================================================================
-- AUTO PLAY AGAIN
-- Didefinisiin di sini (sebelum hook setInput di bawah) karena hook itu
-- butuh manggil tryAutoPlayAgain() sebagai upvalue — kalau didefinisiin
-- belakangan, closure-nya nggak bisa nangkep local ini dan bakal coba
-- manggil global kosong (error "attempt to call a nil value").
--
-- Match-end signal YANG BENER: bukan BoardController.position() == nil,
-- soalnya board tetep nampilin posisi akhir (checkmate dll) pas popup
-- "You won!" muncul, jadi pos tetep truthy. Signal asli: dikonfirmasi
-- dari decompile GameController, match-end cleanup manggil
-- BoardController.setInput(nil, ...) -- itu kita tangkep di hook bawah
-- sebagai transisi myColor non-nil -> nil.
--
-- Payload PlayController.search(p272) dikonfirmasi dari decompile
-- PlayController: p272 divalidasi via table.find(v_u_34.Order, p272),
-- fallback ke default time control kalau invalid/nil. Function ini juga
-- udah handle guard isLive() & aborted-game cooldown sendiri.
-- =====================================================================
-- (2026-12-12) default ON per request — langsung aktif tanpa perlu toggle manual
local AutoPlayAgainEnabled = true
local AutoQueueLobbyEnabled = true
local rematchFiredForThisMatch = false

local function tryAutoPlayAgain()
	if not AutoPlayAgainEnabled or rematchFiredForThisMatch then
		return
	end
	rematchFiredForThisMatch = true
	local ok, err = pcall(PlayController.search, nil)
	if ok then
		setBotStatus("Auto Play Again: searching for new match")
	else
		setBotStatus("Auto Play Again: search failed")
		rematchFiredForThisMatch = false -- gagal manggil, biar bisa dicoba lagi next poll
	end
end

-- Auto Queue (Lobby): beda sama Auto Play Again di atas — ini bukan
-- event-triggered (nggak ada signal "baru masuk lobby" yang jelas dari
-- hook), jadi dicek periodik dari poll loop utama. Dikasih cooldown
-- sendiri (LOBBY_QUEUE_COOLDOWN) biar nggak manggil PlayController.search()
-- tiap 0.3 detik pas lagi idle di lobby -- toh search() sendiri juga
-- guard isLive()/udah-searching, tapi tetep sayang kalau dipanggil
-- seheboh itu buat hal yang nggak berubah tiap tick.
local LOBBY_QUEUE_COOLDOWN = 3
local lastLobbyQueueCheck = 0

local function tryAutoQueueLobby()
	if not AutoQueueLobbyEnabled or myColor then
		return -- fitur off, atau lagi dalam match (bukan lobby)
	end
	local now = os.clock()
	if now - lastLobbyQueueCheck < LOBBY_QUEUE_COOLDOWN then
		return
	end
	lastLobbyQueueCheck = now

	local okSearching, searching = pcall(PlayController.isSearching)
	if okSearching and searching then
		return -- udah lagi nyari match, nggak perlu panggil lagi
	end

	local ok, err = pcall(PlayController.search, nil)
	if ok then
		setBotStatus("Auto Queue: searching from lobby")
	end
end

local originalSetInput = BoardController.setInput
BoardController.setInput = function(color, callback, ...)
	local wasInMatch = myColor ~= nil
	myColor = color
	onMoveCallback = callback

	if color == nil and wasInMatch then
		-- transisi non-nil -> nil = match baru aja selesai/teardown
		tryAutoPlayAgain()
	elseif color ~= nil then
		rematchFiredForThisMatch = false -- match baru mulai, boleh trigger lagi abis ini selesai
	end

	return originalSetInput(color, callback, ...)
end

local function syncMyColor()
	if myColor then
		return -- hook normal udah kena, prioritasin itu
	end
	local ok, match = pcall(GameController.current)
	if ok and match and match.you ~= nil then
		myColor = match.you
	end
end

-- cek langsung sekali begitu script di-execute, nggak perlu loop/polling
syncMyColor()

-- fallback: kalau GameController.current() masih kosong pas baris di atas
-- jalan (misal kepanggil sebelum replica match sync masuk), listen event
-- SEKALI dan auto-disconnect begitu dapet nilainya
if not myColor then
	local matchEvent = RS.Shared.Remotes.Match.MatchEvent
	local syncConn
	syncConn = bind(matchEvent.OnClientEvent, function()
		syncMyColor()
		if myColor and syncConn then
			syncConn:Disconnect()
		end
	end)
end

-- =====================================================================
-- ENGINE ABSTRACTION
-- Every engine plugs in here and must return a UCI move string (e.g. "e2e4").
-- The auto-play/highlight loop doesn't need to know engine internals.
--
-- Lc0 (Leela) & Maia dihapus total. Udah dicek — nggak ada public API
-- gratis buat keduanya (Lc0 cuma distro binary, Maia cuma distro model
-- weights lewat ONNX/PyTorch).
-- =====================================================================
local SelectedEngine = "Local Engine"
local AnalysisTime = 0.6
local AnalysisDepth = 12

-- Built-in engine shipped with the game itself (fast, runs on client, no network)
local function getBestMoveLocal(pos)
	local result = Analysis.run(pos, AnalysisTime, AnalysisDepth)
	if result and result.uci then
		return result.uci
	end
	return nil
end

-- Stockfish, via stockfish.online public API (gratis, no key, works untuk
-- SEMUA posisi — beda sama Lichess cloud-eval yang cuma nyimpen posisi
-- yang udah pernah dianalisis banyak game lain, jadi sering return
-- "Position not found" di posisi middlegame/endgame yang jarang terjadi).
local function getBestMoveStockfishOnline(pos)
	local okFen, fen = pcall(ChessEngine.toFen, pos)
	if not okFen or type(fen) ~= "string" then
		return nil
	end

	-- stockfish.online nolak depth > 15, clamp biar nggak spam request gagal
	local depth = math.clamp(math.floor(AnalysisDepth), 1, 15)
	local url = "https://stockfish.online/api/s/v2.php?fen="
		.. HttpService:UrlEncode(fen) .. "&depth=" .. tostring(depth)

	local okHttp, body = pcall(function()
		return game:HttpGet(url)
	end)
	if not okHttp or type(body) ~= "string" or body == "" then
		return nil
	end

	local okDecode, data = pcall(function()
		return HttpService:JSONDecode(body)
	end)
	if not okDecode or type(data) ~= "table" then
		return nil
	end

	if data.success == false then
		return nil
	end

	-- API ini balikin field "bestmove" berupa string kayak "bestmove e2e4 ponder e7e5"
	local bestmoveStr = data.bestmove
	if type(bestmoveStr) ~= "string" then
		return nil
	end

	return bestmoveStr:match("bestmove%s+(%S+)")
end

local ENGINES = {
	["Local Engine"] = getBestMoveLocal,
	["Stockfish Online"] = getBestMoveStockfishOnline,
}

local function getBestMove(pos)
	local fn = ENGINES[SelectedEngine] or getBestMoveLocal
	local ok2, uci = pcall(fn, pos)
	if ok2 then
		return uci
	end
	return nil
end

-- =====================================================================
-- AUTO-PLAY + HIGHLIGHT LOOP
-- =====================================================================
local HighlightEnabled = false
local AutoPlayEnabled = false
local ArrowColor = Color3.fromRGB(255, 140, 0) -- orange

local MOVE_DELAY_MIN = 0.3
local MOVE_DELAY_MAX = 0.9
local POLL_INTERVAL = 0.3

local lastAnalyzedPly = -1
local pendingPlyLock = nil

-- defaultnya langsung aktif, nggak perlu toggle manual tiap masuk match
HighlightEnabled = true
AutoPlayEnabled = true


local function chessStep()
	if not (HighlightEnabled or AutoPlayEnabled) then
		return
	end

	local pos = BoardController.position()
	if not pos then
		tryAutoPlayAgain()
		return
	end

	if not myColor then
		setBotStatus("Waiting for match to assign color...")
		return
	end

	local livePly = BoardController.livePly()
	local isMyTurn = (pos.side == myColor)

	if isMyTurn and livePly ~= lastAnalyzedPly then
		lastAnalyzedPly = livePly
		setBotStatus("Thinking (" .. SelectedEngine .. ")...")

		local uci = getBestMove(pos)

		if uci and BoardController.livePly() == livePly then
			if HighlightEnabled then
				local from = string.sub(uci, 1, 2)
				local to = string.sub(uci, 3, 4)
				BoardController.clearArrows()
				BoardController.arrow(from, to, ArrowColor, 0.9)
			end

			if AutoPlayEnabled then
				-- guard: cuma izinin satu pending move per ply, biar kalau ada dua
				-- chessStep() ke-trigger beruntun (poll lebih cepat dari delay
				-- random), nggak ada play() dobel/stale.
				pendingPlyLock = livePly
				task.spawn(function()
					local myLock = livePly
					task.wait(math.random() * (MOVE_DELAY_MAX - MOVE_DELAY_MIN) + MOVE_DELAY_MIN)

					if BoardController.livePly() == myLock and pendingPlyLock == myLock then
						-- niru persis caller asli (attempt(), line 2553 hasil decompile):
						-- play() dipanggil dengan opsi {animate=true}, lalu hasilnya
						-- dipassing ke onMoveCallback (v_u_32) biar network/sync layer
						-- game tau move ini sah.
						local playOk, moveInfo, san = pcall(BoardController.play, uci, { animate = true })
						if playOk and moveInfo then
							if onMoveCallback then
								-- jalur normal: ini juga update move list UI, clock, dll
								-- di dalam game, bukan cuma ngirim ke server
								pcall(onMoveCallback, uci, san)
							else
								-- FIX v1.2: onMoveCallback nggak ketangkep (race condition pas
								-- pindah server, setInput() udah kepanggil sebelum hook kepasang).
								-- Tanpa ini, move cuma jalan visual doang dan server nggak pernah
								-- tau kita gerak -> timeout -> dianggep kalah walau kita udah main.
								-- Net.fire("Move", uci) ngirim langsung ke remote yang sama persis
								-- dipake game aslinya, jadi server tetep ke-notify.
								local netOk, netErr = pcall(Net.fire, "Move", uci)
								if not netOk then
								end
							end
						elseif not playOk then
						end
						pendingPlyLock = nil
					end
				end)
			end

			setBotStatus("Best move: " .. uci)
		elseif not uci then
			setBotStatus("No move returned by " .. SelectedEngine)
		end
	elseif not isMyTurn then
		lastAnalyzedPly = -1
		if HighlightEnabled or AutoPlayEnabled then
			setBotStatus("Waiting for your turn...")
		end
	end
end

task.spawn(function()
	while alive do
		task.wait(POLL_INTERVAL)
		if HighlightEnabled or AutoPlayEnabled then
			pcall(chessStep)
		end
		pcall(tryAutoQueueLobby)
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
Tabs.Home  = Window:Tab({ Title = "Home",  Icon = icon("house", "home"),       IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Auto  = Window:Tab({ Title = "Main",  Icon = icon("paw-print", "house"),  IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Queue = Window:Tab({ Title = "Queue", Icon = icon("search", "play"),      IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })
Tabs.Misc  = Window:Tab({ Title = "Misc",  Icon = icon("info"),                IconColor = Color3.fromHex("#FF8200"), IconShape = "Circle" })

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

-- ===== MAIN TAB (chess features) =====
local EngineBox = section(Tabs.Auto, "Engine", "cpu")

EngineBox:Dropdown({
	Title = "Engine",
	Flag = "ChessEngine",
	Desc = "Pick the engine.",
	Values = { "Local Engine", "Stockfish Online" },
	Value = "Local Engine",
	Callback = function(v)
		v = pickValue(v)
		SelectedEngine = v
		setBotStatus("Engine switched to " .. v)
	end,
})

EngineBox:Slider({
	Title = "Analysis Time / Depth",
	Desc = "Higher = stronger moves, slower.",
	Step = 0.1,
	Value = { Min = 0.2, Max = 2.0, Default = 0.6 },
	Callback = function(v)
		AnalysisTime = v
		AnalysisDepth = math.clamp(math.floor(v * 15), 1, 15)
	end,
})

local FeatureBox = section(Tabs.Auto, "Auto Play", "paw-print")

FeatureBox:Toggle({
	Title = "Highlight Best Move",
	Desc = "Shows the best move as an arrow.",
	Value = true,
	Callback = function(v)
		HighlightEnabled = v
		if not v then
			pcall(function() BoardController.clearArrows() end)
		end
		setBotStatus(v and "Highlight active" or "Idle")
	end,
})

FeatureBox:Toggle({
	Title = "Auto Play",
	Desc = "Plays moves for you.",
	Value = true,
	Callback = function(v)
		AutoPlayEnabled = v
		setBotStatus(v and "Auto-play active" or "Idle")
	end,
})

local StatusP = FeatureBox:Paragraph({ Title = "Status", Desc = botStatus })
setBotStatus = function(text)
	botStatus = text
	pcall(function() StatusP:SetDesc(text) end)
end

-- ===== QUEUE TAB =====
local QueueBox = section(Tabs.Queue, "Matchmaking", "search")

QueueBox:Toggle({
	Title = "Auto Play Again",
	Desc = "Queues a new match after each game.",
	Value = true,
	Callback = function(v)
		AutoPlayAgainEnabled = v
	end,
})

QueueBox:Toggle({
	Title = "Auto Queue (Lobby)",
	Desc = "Auto-queues while idle in the lobby.",
	Value = true,
	Callback = function(v)
		AutoQueueLobbyEnabled = v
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
	if _G.PLAYCHESS_Unloaded == Window then return end
	_G.PLAYCHESS_Unloaded = Window
	alive = false
	HighlightEnabled = false
	AutoPlayEnabled = false
	pcall(function() BoardController.clearArrows() end)
	pcall(function() BoardController.setInput = originalSetInput end)
	for _, c in ipairs(Connections) do pcall(function() c:Disconnect() end) end
	pcall(function() Window:Destroy() end)
	_G.PLAYCHESS_Unload = nil
end
_G.PLAYCHESS_Unload = unload

local DangerBox = section(Tabs.Misc, "Script", "power")
DangerBox:Button({
	Title = "Unload Script", Desc = "Removes the GUI and stops everything", Icon = "x",
	Callback = unload,
})

Tabs.Misc:Paragraph({ Title = HUB_NAME, Desc = "Made by Ransblox Scripts • " .. VERSION })

if Window.Folder and Window.ConfigManager then
	Window.ConfigManager:CreateConfig("default", true)
end
