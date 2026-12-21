-- flip_full_flow.lua (v8 - refactor)
-- Flow per cycle:
--   auto-sell (publish ride nganggur, proses offer)
--   -> auto-buy -> spawn+enter -> follow GPS + exit -> inspect (+ask-for-less) -> confirm buy
-- Aturan sell: offer DELIVERY (apapun jenisnya) selalu di-decline, offer direct di-accept.

------------------------------------------------------------
-- SERVICES, REMOTES, MODULES
------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local Flipbook = ReplicatedStorage:WaitForChild("Flipbook")
local Remotes = Flipbook:WaitForChild("Remotes")
local MarketFetch = Remotes:WaitForChild("MarketFetch")
local MarketAction = Remotes:WaitForChild("MarketAction")
local MarketPush = Remotes:WaitForChild("MarketPush")
local Fees = require(Flipbook:WaitForChild("Fees"))
local RarityModule = require(Flipbook:WaitForChild("Rarity"))
local VehicleKeys = require(Flipbook:WaitForChild("VehicleKeys"))
local NavBus = require(
	LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("Flipbook"):WaitForChild("NavBus")
)

local VehiclesFolder = workspace:WaitForChild("Vehicles")

------------------------------------------------------------
-- CONFIG & UTILS
------------------------------------------------------------
local CONFIG = {
	minMargin = 0.25,
	attemptCooldown = 5,
	spawnWaitTimeout = 15,
	seatWait = 5,
	routeWait = 15,
	maxDriveTime = 600,
	speed = 110,
	minSpeed = 25,
	minSpeedFactor = 0.35,
	turnRate = math.rad(80),
	lookahead = 30,
	arriveDist = 20,
	exitTimeout = 5,
	stallCheckInterval = 1.0,
	stallMinProgress = 4,
	stallTimeout = 5,
	wallStuckCheckInterval = 0.4, -- cek cepat khusus "nempel tembok pas belok" (lebih responsif dari stallTimeout)
	wallStuckMinProgress = 1.5,
	wallStuckThreshold = 3, -- berapa kali check berturut-turut nggak maju baru dianggap nempel tembok
	wallStuckRecoverCooldown = 1.5, -- jeda minimal antar instant-teleport recovery biar nggak nge-spam tiap frame
	maxVerticalSpeed = 40, -- clamp vy biar kesenggol loba/obstacle nggak nge-fling mobil
	enterRideAttempts = 5, -- naik dari 2 -> 5x percobaan, biar nggak gampang nyerah/diem di tengah jalan
	enterRideRetryDelay = 0.5, -- jeda antar percobaan, biar prompt/posisi sempat ke-refresh
	enterRideStandoffMin = 2, -- jarak berdiri minimum dari titik prompt (studs)
	enterRideStandoffMax = 3, -- jarak berdiri maksimum dari titik prompt (studs)
	enterRideAngleStepDeg = 40, -- geser sudut posisi berdiri tiap percobaan, biar gak nongkrong di titik identik 5x berturut-turut
	enterRideReplicationDelay = 0.4, -- jeda tunggu replikasi posisi (0.35-0.5s) abis karakter berhenti, sebelum prompt dipicu
	enterRideSeatConfirmTimeout = 1.1, -- 1.0-1.2s nunggu konfirmasi Humanoid.SeatPart abis prompt dipicu
	inspectPromptMoveAttempts = 6, -- retry final-check ke inspect prompt
	inspectFlyMinDist = 150, -- di bawah ini teleport instan aja (udah work, kayak ban/dot deket mobil) -- di atas ini baru "terbang" (kasus jauh/laut/kapal)
	inspectFlySpeed = 180, -- studs/detik, kecepatan "terbang" CFrame natural ngejar inspect dot
	inspectFlyMaxTime = 8, -- batas waktu max proses terbang (safety, jangan sampe infinite loop)
	knockedOffRouteDist = 60,
	recoverAheadDist = 15,
	recoverYOffset = 3, -- offset Y pas instant teleport balik ke jalur, biar nggak nyangkut di tanah/bangunan
	inspectMinDelay = 1.0,
	inspectMaxDelay = 2.0,
	inspectDismissDelay = 0.3,
	waitForDotsTimeout = 10,
	perCheckTimeout = 10,
	settleDelay = 0.5,
	maxActivationDistance = 10,
	inspectMaxRounds = 20, -- safety cap total check yang ditrigger per deal (bukan lagi "round" statis per dot)
	inspectScanInterval = 0.3, -- jeda antar rescan InspectDots selama BELUM ada prompt Enabled
	inspectNoEnabledTimeout = 6, -- batas waktu nunggu kalau rescan nggak nemu prompt Enabled sama sekali -- lewat ini dianggap semua check kelar
	dealMaxAttempts = 3, -- percobaan inspect+confirm per transaksi sebelum abandon
	hotLiftStep = 6, -- studs naik tiap tick selama ride masih kedetect "hot"
	hotLiftInterval = 0.5, -- jeda antar lift+retry publish (jangan spam InvokeServer tiap frame)
	hotLiftTimeout = 60, -- nyerah kalau abis segini detik masih hot terus diangkat
	meetupResumeExitAttempts = 3, -- jumlah retry exitCar khusus pas nerusin meetup lama yang nyangkut
	exitForceTimeout = 1, -- timeout pendek khusus forceExitVehicle pas BARU SAMPAI tujuan (bukan exitCar biasa)
	vehicleStopVelocityThreshold = 2, -- studs/detik, di bawah ini dianggap "mobil udah diam"
	vehicleStopCheckInterval = 0.15,
	vehicleStopTimeout = 3, -- safety cap nunggu mobil diam total sebelum exit+teleport
	groundGuardWatchTime = 1.0, -- durasi poll singkat abis teleport, buat re-angkat kalau kedetect tembus lantai
	hotHoldHeight = 80, -- studs di atas titik awal buat holdCFrame pas ride "too hot" (naik dari 40 -> 80)
}

local DEBUG = true

local function dprint(...)
	if DEBUG then
		print("[flip_flow]", ...)
	end
end

local function has(text, part)
	return text:find(part, 1, true) ~= nil
end

------------------------------------------------------------
-- NOCLIP (cuma ke karakter player lain, biar mobil gak kesenggol)
------------------------------------------------------------
local playerCharacterConns = {}

local function disableCollisionOnCharacter(character)
	for _, part in ipairs(character:GetDescendants()) do
		if part:IsA("BasePart") then
			part.CanCollide = false
		end
	end
end

local function hookPlayerForNoclip(plr)
	if plr == LocalPlayer then
		return
	end

	-- CharacterAdded nembak sebelum semua part ke-load, tunggu HRP dulu
	local function apply(character)
		if character:WaitForChild("HumanoidRootPart", 5) then
			disableCollisionOnCharacter(character)
		end
	end

	if plr.Character then
		task.spawn(apply, plr.Character)
	end
	playerCharacterConns[plr] = plr.CharacterAdded:Connect(function(character)
		task.spawn(apply, character)
	end)
end

local function setupNoclipAgainstPlayers()
	for _, plr in ipairs(Players:GetPlayers()) do
		hookPlayerForNoclip(plr)
	end

	Players.PlayerAdded:Connect(hookPlayerForNoclip)

	Players.PlayerRemoving:Connect(function(plr)
		local conn = playerCharacterConns[plr]
		if conn then
			conn:Disconnect()
			playerCharacterConns[plr] = nil
		end
	end)
end

-- NOCLIP SEMENTARA ke VEHICLE SENDIRI (beda sama noclip player lain di atas).
-- FIX: inspect dot kayak "Dot_under" posisinya literally di bawah/nembus body
-- mobil (chassis masih CanCollide=true). Begitu karakter di-teleport/fly ke
-- situ, HRP numpuk sama solid part -> Roblox physics nge-resolve overlap itu
-- dengan ngedorong/nge-fling karakter keluar (konsisten ~85-95 studs tiap
-- attempt di log -- bukan anti-cheat, itu collision push-out biasa). Disable
-- collision mobil ini aja (bukan global) selama proses inspect+confirm,
-- savedState dipakai biar restore ke CanCollide ASLI tiap part (ada part
-- dekoratif yang emang udah CanCollide=false dari sananya, jangan ketimpa).
local function setVehicleCollision(model, enabled, savedState)
	if not (model and model.Parent) then
		return
	end
	for _, part in ipairs(model:GetDescendants()) do
		if part:IsA("BasePart") then
			if not enabled then
				savedState[part] = part.CanCollide
				part.CanCollide = false
			elseif savedState[part] ~= nil then
				part.CanCollide = savedState[part]
			end
		end
	end
end

------------------------------------------------------------
-- STATE MACHINE
------------------------------------------------------------
local STATES = {
	IDLE = "IDLE",
	BUYING = "BUYING",
	SPAWNING = "SPAWNING",
	ENTERING = "ENTERING",
	DRIVING = "DRIVING",
	EXITING = "EXITING",
	INSPECTING = "INSPECTING",
	BUYING_CONFIRM = "BUYING_CONFIRM",
	DONE = "DONE",
	FAILED = "FAILED",
}

local VALID_TRANSITIONS = {
	[STATES.IDLE] = { [STATES.BUYING] = true },
	-- BUYING -> DRIVING: dipakai runHotRideCycle (sudah duduk di ride hot, langsung drive)
	[STATES.BUYING] = { [STATES.SPAWNING] = true, [STATES.DRIVING] = true, [STATES.FAILED] = true },
	[STATES.SPAWNING] = { [STATES.ENTERING] = true, [STATES.FAILED] = true },
	[STATES.ENTERING] = { [STATES.DRIVING] = true, [STATES.FAILED] = true },
	[STATES.DRIVING] = { [STATES.EXITING] = true, [STATES.FAILED] = true },
	[STATES.EXITING] = { [STATES.INSPECTING] = true, [STATES.FAILED] = true },
	[STATES.INSPECTING] = { [STATES.BUYING_CONFIRM] = true, [STATES.FAILED] = true },
	[STATES.BUYING_CONFIRM] = { [STATES.DONE] = true, [STATES.FAILED] = true },
	[STATES.DONE] = { [STATES.BUYING] = true },
	-- FAILED -> INSPECTING/BUYING_CONFIRM: dipakai finishDeal buat retry transaksi yang sama
	[STATES.FAILED] = { [STATES.BUYING] = true, [STATES.INSPECTING] = true, [STATES.BUYING_CONFIRM] = true },
}

local flow = {
	state = STATES.IDLE,
	failReason = nil,
	usedFarInspect = false, -- true kalau inspect stage di cycle ini sempat "terbang" jauh (laut/kapal)
	routeRecovering = false, -- true selama drive lagi kepental/stuck & belom stabil balik di jalur -- dipake auto_sell buat skip decline/accept sementara biar nggak spam gagal
}

-- FIX: konteks meetup terakhir yang kendaraannya udah SAMPAI tujuan (destPos
-- valid), disimpen DI LUAR flow/resetFlow biar nggak ikut ke-reset pas cycle
-- baru mulai dari IDLE. Dipakai buat nerusin meetup yang "nyangkut" kalau
-- exitCar sempat gagal/timeout sebelum cycle ini selesai (lihat
-- runDriveAndExitStage & resumeStuckMeetup).
local lastActiveDeal = nil -- { rideId, destPos, vehicleModel }

local function rememberActiveDeal(rideId, destPos, vehicleModel)
	lastActiveDeal = { rideId = rideId, destPos = destPos, vehicleModel = vehicleModel }
end

local function clearActiveDeal()
	lastActiveDeal = nil
end

-- forward decl: body-nya didefinisikan di bawah finishDeal/exitCar (butuh
-- dua-duanya), tapi dipanggil dari runBuyStage yang posisinya jauh lebih atas.
local resumeStuckMeetup

local function setState(newState, reason)
	local allowed = VALID_TRANSITIONS[flow.state]
	if not allowed or not allowed[newState] then
		warn(("[flip_flow] INVALID TRANSITION %s -> %s, diblokir"):format(flow.state, newState))
		return false
	end
	dprint(("state: %s -> %s%s"):format(flow.state, newState, reason and (" (" .. reason .. ")") or ""))
	flow.state = newState
	if newState == STATES.FAILED then
		flow.failReason = reason
	end
	return true
end

-- tiap cycle mulai dari IDLE, biar state nggak "nyangkut" dari cycle sebelumnya
local function resetFlow()
	flow.state = STATES.IDLE
	flow.failReason = nil
	flow.usedFarInspect = false
	flow.routeRecovering = false
end

-- FIX (ctx refactor bertahap): token pembatal buat satu siklus penuh. ctx.runId
-- disalin dari currentRunId pas ctx dibikin di main(); kalau ada kode lama yang
-- masih lanjut jalan padahal main() udah mulai siklus baru (currentRunId
-- berubah), isAlive(ctx) bakal false dan titik panggil berhenti bersih. NOL
-- pengaruh ke behavior sekarang -- currentRunId cuma berubah di satu tempat
-- (main(), sebelum runOneFlipCycle dipanggil), jadi selama satu siklus
-- berjalan isAlive(ctx) selalu true, persis kayak sebelum refactor ini.
local currentRunId = 0

local function isAlive(ctx)
	return ctx.runId == currentRunId
end

------------------------------------------------------------
-- MARKET: OFFER THREADS (dibangun dari MarketPush kind=="deal")
-- CONFIRMED (recon): data offer/deal TIDAK datang dari MarketFetch.
------------------------------------------------------------
local buyState = {
	listings = {},
	cash = 0,
	meetup = nil, -- FIX (recon-confirmed): {listingId, seller, spotName, position(Vector3), price, holdUntil, ...}
	-- dari MarketPush -- INI posisi meetup/seller ASLI (dipake game asli buat
	-- GPS arrow "X away" & tombol "Share meetup GPS"), beda sama ujung rute
	-- NavBus yang cuma visual.
}

local threadsCache = {}
local MAX_MSGS_PER_THREAD = 10 -- cap biar threadsCache nggak numpuk selamanya

local function respondToOffer(listingId, buyerId, action)
	local ok, success, err = pcall(function()
		return MarketAction:InvokeServer("respond", listingId, buyerId, { action = action })
	end)
	if ok and success then
		local label = action == "accept" and "ACCEPTED" or "DECLINED"
		dprint(("[auto_sell] %s offer listing=%s buyer=%s"):format(label, tostring(listingId), tostring(buyerId)))
		return true
	end
	warn(("[auto_sell] FAILED %s listing=%s: %s"):format(action, tostring(listingId), tostring(err or success)))
	return false
end

local function acceptOffer(listingId, buyerId)
	return respondToOffer(listingId, buyerId, "accept")
end

local function declineOffer(listingId, buyerId)
	return respondToOffer(listingId, buyerId, "decline")
end

-- auto-decline offer delivery SEGERA setelah push masuk (retry 3x), nggak
-- nunggu flip cycle selesai. msg.declining = flag biar jalur cycle
-- (processListingOffers) nggak ikut decline msg yang sama; di-reset kalau
-- semua retry gagal supaya jalur cycle tetap jadi safety net.
-- FIX: dedup dulu PER listing+buyer (bukan per-msg) -- kalau server ngirim
-- beberapa push "offer"/"counter" beruntun buat 1 offer yang sama, tiap
-- push spawn msg BARU -> tiap msg baru ini sebelumnya selalu lolos guard
-- (declining-nya sendiri masih nil) dan ikut nyoba decline lagi, padahal
-- offer-nya udah resolve duluan sama coroutine pertama. Hasilnya: spam
-- "FAILED decline ... That buyer has moved on" + InvokeServer sia-sia.
local inFlightDecline = {} -- key: "<listingId>:<buyerId>" -> true selama ada decline berjalan

local function autoDeclineDelivery(listingId, buyerId, msg)
	local key = tostring(listingId) .. ":" .. tostring(buyerId)
	if inFlightDecline[key] then
		-- udah ada coroutine lain yang lagi nge-decline listing+buyer yang
		-- SAMA -- jangan dobelin, msg ini bakal ke-close otomatis pas push
		-- berikutnya datang (lihat onDealPush yang nutup semua oldMsg).
		return
	end
	inFlightDecline[key] = true
	msg.declining = true

	for _ = 1, 3 do
		if not msg.open then
			break
		end
		-- jangan nembak decline selama mobil lagi kepental/stuck direcover di
		-- [drive] -- itu yang bikin spam "FAILED decline ... try again shortly"
		while flow.routeRecovering do
			task.wait(0.3)
		end
		if declineOffer(listingId, buyerId) then
			msg.open = false
			break
		end
		task.wait(1)
	end

	msg.declining = false
	inFlightDecline[key] = nil
end

-- auto-accept offer DIRECT (non-delivery) SEGERA setelah push masuk, simetris
-- sama autoDeclineDelivery -- sebelumnya accept CUMA jalan lewat
-- processListingOffers yang dipanggil 1x per cycle di runOneFlipCycle, dan 1
-- cycle bisa makan ratusan detik (drive doang bisa sampe CONFIG.maxDriveTime
-- = 600s). Jadi offer direct yang udah "oke" dari awal bisa nyangkut lama
-- sebelum sempet ke-accept -- ini yang bikin keliatan "gapernah kejual".
local inFlightAccept = {} -- key: "<listingId>:<buyerId>" -> true selama ada accept berjalan

local function autoAcceptDirect(listingId, buyerId, msg)
	local key = tostring(listingId) .. ":" .. tostring(buyerId)
	if inFlightAccept[key] then
		return
	end
	inFlightAccept[key] = true
	msg.accepting = true

	for _ = 1, 3 do
		if not msg.open then
			break
		end
		-- sama kayak autoDeclineDelivery -- skip sementara selama drive lagi recovery
		while flow.routeRecovering do
			task.wait(0.3)
		end
		if acceptOffer(listingId, buyerId) then
			msg.open = false
			break
		end
		task.wait(1)
	end

	msg.accepting = false
	inFlightAccept[key] = nil
end

local function onDealPush(payload)
	local thread = threadsCache[payload.thread]
	if not thread then
		thread = {
			role = payload.role,
			listingId = payload.listingId,
			buyerId = payload.buyerId,
			messages = {},
		}
		threadsCache[payload.thread] = thread
	end
	thread.buyerId = payload.buyerId or thread.buyerId

	local card = payload.card
	if card then
		-- deal baru nutup semua open message lama di thread ini,
		-- persis sama kayak onDeal() asli di MarketApp.lua
		for _, oldMsg in ipairs(thread.messages) do
			oldMsg.open = false
		end
	end

	local isOpenType = card and (card.type == "offer" or card.type == "counter" or card.type == "deal")
	local msg = { card = card, open = isOpenType, t = os.time() }
	table.insert(thread.messages, msg)
	while #thread.messages > MAX_MSGS_PER_THREAD do
		table.remove(thread.messages, 1)
	end

	if thread.role == "selling" and card and card.type == "offer" then
		if card.delivery then
			-- apapun jenis delivery-nya (termasuk anter sendiri / trailer) -> decline
			task.spawn(autoDeclineDelivery, thread.listingId, thread.buyerId, msg)
		else
			-- direct -> gas langsung, jangan nunggu cycle
			task.spawn(autoAcceptDirect, thread.listingId, thread.buyerId, msg)
		end
	end
end

MarketPush.OnClientEvent:Connect(function(push)
	if push.kind == "state" then
		buyState.listings = push.listings or buyState.listings
		buyState.cash = push.cash or buyState.cash
	elseif push.kind == "listings" then
		buyState.listings = push.listings or buyState.listings
	elseif push.kind == "mine" then
		buyState.cash = push.cash or buyState.cash
	elseif push.kind == "deal" then
		onDealPush(push)
	end

	-- FIX (recon-confirmed via MarketApp.setState di decompile): field
	-- `meetup`/`clearMeetup` bisa nebeng di push KIND APAPUN (state/mine/dll),
	-- persis kayak MarketApp asli yang nge-merge key apapun langsung ke
	-- state-nya -- jadi dicek terpisah dari if/elseif kind di atas.
	if push.clearMeetup then
		buyState.meetup = nil
	elseif push.meetup ~= nil then
		buyState.meetup = push.meetup
	end
end)

-- scan SEMUA thread offer buat listing ini (bukan berhenti di match pertama).
-- return: array of {thread, card, msg}, satu entry per thread yang punya offer open
local function findAllOpenOfferThreads(listingId)
	local found = {}
	for _, thread in pairs(threadsCache) do
		if thread.role == "selling" and thread.listingId == listingId then
			for i = #thread.messages, 1, -1 do
				local msg = thread.messages[i]
				if msg.open and msg.card and msg.card.type == "offer" then
					found[#found + 1] = { thread = thread, card = msg.card, msg = msg }
					break
				end
			end
		end
	end
	return found
end

------------------------------------------------------------
-- STAGE 1: AUTO-BUY
------------------------------------------------------------
local recentAttempts = {}

local function estimateValue(listing)
	if listing.comps and #listing.comps > 0 then
		local sum = 0
		for _, comp in ipairs(listing.comps) do
			sum = sum + (comp.price or 0)
		end
		return sum / #listing.comps
	elseif listing.estLo and listing.estHi then
		return (listing.estLo + listing.estHi) / 2
	end
	return nil
end

local function isGoodDeal(price, estValue, minMargin)
	minMargin = minMargin or CONFIG.minMargin
	if not estValue or not price then
		return false
	end
	local profit = Fees.net(estValue) - price
	return price * minMargin <= profit
end

local function wasRecentlyAttempted(listingId)
	local lastAttempt = recentAttempts[listingId]
	return lastAttempt ~= nil and (os.clock() - lastAttempt) < CONFIG.attemptCooldown
end

local function pruneRecentAttempts()
	local now = os.clock()
	for id, at in pairs(recentAttempts) do
		if now - at >= CONFIG.attemptCooldown then
			recentAttempts[id] = nil
		end
	end
end

local function listingPrice(listing)
	return listing.asking or listing.deal
end

local function isBuyCandidate(listing)
	if listing.isProperty or listing.isBusiness or listing.isPart then
		return false
	end
	if listing.own or listing.pending or listing.hot then
		return false
	end
	return not wasRecentlyAttempted(listing.id)
end

-- pilih listing "good deal" yang paling mahal tapi masih kebeli
local function pickBestListing()
	pruneRecentAttempts()

	local best, bestPrice = nil, nil
	for _, listing in ipairs(buyState.listings) do
		local price = listingPrice(listing)
		if price
			and price <= buyState.cash
			and isBuyCandidate(listing)
			and isGoodDeal(price, estimateValue(listing), CONFIG.minMargin)
		then
			if not best or price > bestPrice then
				best, bestPrice = listing, price
			end
		end
	end
	return best
end

local function tryBuy(listing)
	recentAttempts[listing.id] = os.clock()

	local price = listingPrice(listing)
	local ok, success, err = pcall(function()
		return MarketAction:InvokeServer("meetup", listing.id)
	end)

	if ok and success then
		dprint(("BOUGHT %s (%s) for %s"):format(tostring(listing.title), tostring(listing.id), tostring(price)))
		return true
	end

	local errMsg = tostring(err or success)
	warn(("FAILED buy %s: %s"):format(tostring(listing.id), errMsg))
	return false, errMsg
end

local function isGarageFullError(errMsg)
	if type(errMsg) ~= "string" then
		return false
	end
	local lower = errMsg:lower()
	return (has(lower, "garage") and (has(lower, "full") or has(lower, "room")))
		or has(lower, "no space")
		or has(lower, "out of space")
end

-- FIX: "Finish your other meet-up first" BUKAN listing jelek / cooldown biasa --
-- itu tanda ada meetup lama yang belum ke-close di server (biasanya gara-gara
-- exitCar sempat gagal di cycle sebelumnya). Kalau diperlakukan kayak tryBuy
-- gagal biasa (balik ke IDLE cari listing baru), server bakal nolak SEMUA
-- tryBuy berikutnya selamanya -- harus di-resume, bukan di-retry sebagai beli baru.
local function isMeetupConflictError(errMsg)
	if type(errMsg) ~= "string" then
		return false
	end
	return has(errMsg:lower(), "finish your other meet-up first")
end

local function initialFetch()
	for _ = 1, 10 do
		local ok, data = pcall(function()
			return MarketFetch:InvokeServer()
		end)
		if ok and data then
			buyState.listings = data.listings or buyState.listings
			buyState.cash = data.cash or buyState.cash
			return true
		end
		task.wait(1)
	end
	return false
end

-- return: listing (sukses beli) atau nil, garageFull
local function runBuyStage()
	setState(STATES.BUYING)

	if not initialFetch() then
		setState(STATES.FAILED, "initial fetch gagal")
		return nil, false
	end

	local best = pickBestListing()
	if not best then
		setState(STATES.FAILED, "nggak ada listing yang cocok")
		return nil, false
	end

	local ok, errMsg = tryBuy(best)
	if not ok then
		if isMeetupConflictError(errMsg) then
			-- JANGAN balik ke IDLE cari listing baru -- itu yang bikin loop
			-- selamanya. Ada meetup lama yang belum di-close, selesaikan itu dulu.
			setState(STATES.FAILED, "meetup lama belum beres")
			local resumed = resumeStuckMeetup(errMsg)
			return nil, false, resumed
		end

		local garageFull = isGarageFullError(errMsg)
		setState(STATES.FAILED, garageFull and "garage penuh" or "tryBuy gagal")
		return nil, garageFull
	end

	return best, false
end

------------------------------------------------------------
-- STAGE 2: SPAWN + ENTER
------------------------------------------------------------
local function fetchGarageState()
	local ok, s = pcall(function()
		return MarketFetch:InvokeServer()
	end)
	if not ok or type(s) ~= "table" then
		warn("[spawn] MarketFetch gagal: " .. tostring(s))
		return nil
	end
	return s
end

local function scoreOfListing(ride)
	local rarityAttr = ride.spec or ride.rar or ride.tier
	local modsId = RarityModule.build(ride.resale or 0)
	local bestId = RarityModule.best(rarityAttr, modsId) or rarityAttr or "common"
	return RarityModule.rank(bestId)
end

-- FIX (recon-confirmed via IndexDetails.lua line 283 `p44.kind ~= "Trailer"` &
-- GarageScreen.lua line 2549 `v496.kind == "Boat"/"Trailer"`): ride.kind field
-- ("Car"/"Truck"/"Trailer"/"Boat"/"Bike"/"Scooter" dll) -- trailer/boat nggak
-- bisa jadi daily driver berdiri sendiri (trailer nggak punya mesin/seat,
-- boat butuh air). Filter berdasarkan field ini, BUKAN hardcode nama/id
-- kendaraan tertentu.
local NON_SOLO_DRIVABLE_KINDS = {
	Trailer = true,
	Boat = true,
}

local function isSoloDrivable(ride)
	return not NON_SOLO_DRIVABLE_KINDS[ride.kind]
end

-- JANGAN pernah pilih ride yang lagi di-listing (ride.listingId ke-set),
-- server bakal nge-unseat/reject ride yang lagi berstatus listed.
local function pickBestRide(gState)
	local mine = gState.mine
	if type(mine) ~= "table" or #mine == 0 then
		return nil
	end

	local bestRide, bestScore = nil, -1
	for _, ride in ipairs(mine) do
		if not ride.listingId and isSoloDrivable(ride) then
			local ok, score = pcall(scoreOfListing, ride)
			if ok and score > bestScore then
				bestScore, bestRide = score, ride
			end
		end
	end
	return bestRide
end

-- ride yang CONFIRMED nggak bisa dijual sama sekali (starter ride dkk).
-- Dideklarasikan di sini (dipindah dari STAGE 6) biar pickDailyDriverRide
-- di bawah bisa makainya -- isinya baru keisi SETELAH publishAllUnlistedRides
-- nyoba publish ride itu & ke-reject "unsellable" (lihat classifyPublishError).
local unsellableRideIds = {}

-- FIX (ride ke-skip diam-diam): counter gagal publish BERTURUT-TURUT dengan
-- alasan "unsellable_soft" (generik, bukan sinyal starter-ride yang kuat).
-- Dipakai publishAllUnlistedRides buat mutusin kapan generik ini BENERAN mau
-- dianggap permanen (lihat UNSELLABLE_SOFT_CONFIRM_STREAK) -- bukan setelah
-- 1x gagal doang, karena alasannya bisa aja sementara.
local softUnsellableStreak = {}
local UNSELLABLE_SOFT_CONFIRM_STREAK = 5 -- harus gagal 5x BERTURUT-TURUT (bukan sekali) baru dianggap permanen

-- FIX (memory): dua tabel di atas nge-key pakai rideId (UUID), dan nggak
-- pernah ke-purge walau ride-nya udah lama kejual/ilang dari garage --
-- kalau bot jalan lama (jam/hari), entry basi numpuk terus nggak kebatasi.
-- Panggil ini tiap abis fetchGarageState baru, buang entry yang rideId-nya
-- udah nggak ada lagi di gState.mine SAAT INI.
local function pruneStaleUnsellableTracking(gState)
	local stillMine = {}
	for _, ride in ipairs(gState.mine) do
		stillMine[ride.id] = true
	end
	for id in pairs(unsellableRideIds) do
		if not stillMine[id] then
			unsellableRideIds[id] = nil
		end
	end
	for id in pairs(softUnsellableStreak) do
		if not stillMine[id] then
			softUnsellableStreak[id] = nil
		end
	end
end

-- FIX (vehicle selection): "mobil bawaan/kendaraan harian" -- ride yang
-- CONFIRMED nggak bisa dijual (starter), dipakai SEBAGAI TRANSPORTASI buat
-- drive ke lokasi meetup pas proses BUYING. Sebelumnya runSpawnAndEnterStage
-- pakai pickBestRide (skor rarity tertinggi) buat ini -- salah, karena ride
-- SKOR TERTINGGI justru biasanya ride yang BARU/MAU DIJUAL (target flip),
-- bukan daily driver. Prioritaskan ride yang udah CONFIRMED unsellable;
-- fallback ke ride unlisted berskor PALING RENDAH kalau belum pernah
-- ke-confirm (misal baru cycle pertama, starter ride belum sempat dicoba
-- publish) -- starter/daily driver biasanya paling common/murah, bukan
-- target flip.
local function pickDailyDriverRide(gState)
	local mine = gState.mine
	if type(mine) ~= "table" then
		return nil
	end

	for _, ride in ipairs(mine) do
		if unsellableRideIds[ride.id] and isSoloDrivable(ride) then
			return ride
		end
	end

	local fallback, fallbackScore = nil, math.huge
	for _, ride in ipairs(mine) do
		if not ride.listingId and isSoloDrivable(ride) then
			local ok, score = pcall(scoreOfListing, ride)
			if ok and score < fallbackScore then
				fallbackScore, fallback = score, ride
			end
		end
	end
	return fallback
end

local function spawnRide(rideId)
	local ok, err = pcall(function()
		return MarketAction:InvokeServer("garageSpawn", rideId, nil)
	end)
	if not ok then
		warn("[spawn] spawn gagal: " .. tostring(err))
		return false
	end
	return true
end

-- FIX: kalau rideId dikasih, HARUS match VehicleId persis -- jangan pernah
-- jatuh ke mobil lama kita (matchesOwner doang, VehicleId beda/stale/belum
-- ke-attribute dari server). Sebelumnya kondisinya "matchesId OR (rideId==nil
-- AND matchesOwner)" udah secara logika benar, tapi kalau attribute VehicleId
-- di model BARU belum sempat ke-set pas pertama ke-stream-in, model itu
-- ke-skip total (matchesId=false) dan bisa kepilih balik ke iterasi
-- berikutnya -- rentan ke mobil ori kalau attribute-nya telat sampai duluan.
-- Solusinya: begitu rideId dikasih, model lain (termasuk mobil ori) WAJIB
-- diabaikan sepenuhnya walau canDrive=true, jangan dianggap kandidat valid.
local function waitForMyVehicle(rideId, timeout)
	local startTime = os.clock()

	while os.clock() - startTime < timeout do
		for _, model in ipairs(VehiclesFolder:GetChildren()) do
			if model:IsA("Model") then
				local ok, canDrive = pcall(VehicleKeys.canDrive, LocalPlayer, model)
				if ok and canDrive then
					local vehicleId = model:GetAttribute("VehicleId")
					local matchesOwner = model:GetAttribute("DriverUserId") == LocalPlayer.UserId
					local isTarget = rideId ~= nil and vehicleId == rideId
					local isAnyOwned = rideId == nil and matchesOwner

					if isTarget or isAnyOwned then
						if model:FindFirstChildWhichIsA("BasePart", true) then
							return model
						end
						pcall(function()
							LocalPlayer:RequestStreamAroundAsync(model:GetPivot().Position, 10)
						end)
					end
				end
			end
		end
		task.wait(0.5)
	end

	return nil
end

local function findDrivePrompt(model)
	for _, inst in ipairs(model:GetDescendants()) do
		if inst:IsA("ProximityPrompt") then
			local parent = inst.Parent
			if (parent and parent.Name == "DrivePrompt") or inst:GetAttribute("AnyLevelEntry") then
				return inst
			end
		end
	end
	return nil
end

-- return: HumanoidRootPart, atau nil kalau karakter nggak ada (jangan yield selamanya)
-- reason: dicatat di log biar kelihatan PERSIS apa yang mindahin karakter
local function teleportToWorldPos(targetPos, yOffset, reason)
	dprint(("[teleport] %s -> (%.0f, %.0f, %.0f)"):format(reason or "?", targetPos.X, targetPos.Y, targetPos.Z))
	local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
	local hrp = character:WaitForChild("HumanoidRootPart", 10)
	if not hrp then
		return nil
	end

	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.CFrame = CFrame.new(targetPos + Vector3.new(0, yOffset, 0))
	task.wait(CONFIG.settleDelay)
	return hrp
end

-- FIX (EXITING -> INSPECTING): dulu abis arrived, langsung exit+teleport tanpa
-- mastiin mobil BENER-BENER diam -- sisa momentum pas CFrame karakter
-- dipindah bisa bikin karakter numpuk/ke-fling tembus lantai. Reset
-- velocity mobil ke nol dulu, lalu tunggu santai sampai linear+angular
-- velocity-nya kebukti kecil (bukan cuma di-nolkan sekali doang -- fisika bisa
-- langsung ngasih momentum lagi tiap frame kalau masih ada gaya residual).
local function waitVehicleFullyStopped(root, timeout)
	local t0 = os.clock()
	while os.clock() - t0 < timeout do
		root.AssemblyLinearVelocity = Vector3.zero
		pcall(function() root.AssemblyAngularVelocity = Vector3.zero end)

		local linSpeed = root.AssemblyLinearVelocity.Magnitude
		local angSpeed = 0
		local ok, av = pcall(function() return root.AssemblyAngularVelocity end)
		if ok and av then
			angSpeed = av.Magnitude
		end

		if linSpeed <= CONFIG.vehicleStopVelocityThreshold and angSpeed <= CONFIG.vehicleStopVelocityThreshold then
			return true
		end
		task.wait(CONFIG.vehicleStopCheckInterval)
	end
	return false
end

-- FIX (EXITING -> INSPECTING): ground guard -- titik prompt/meetup kadang
-- nyimpen Y basi yang nggak match lantai REAL di X,Z itu; teleport pake Y
-- mentah bisa numpuk karakter ke bawah lantai. Raycast lurus ke bawah dulu
-- buat nemuin permukaan asli (exclude karakter sendiri + kendaraan biar
-- nggak nyangkut di body/chassis mobil), baru teleport ke Y yang aman
-- standing di atasnya. Kalau raycast meleset (nggak kena apa-apa), fallback
-- ke Y tertinggi antara target & posisi karakter sekarang + 4 studs. Abis
-- settle, poll singkat (groundGuardWatchTime): kalau kedetect jatuh di bawah
-- permukaan tadi, angkat balik ke safeY sekali.
local function teleportToWorldPosGrounded(targetPos, reason, extraExclude)
	local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
	local hrp = character:WaitForChild("HumanoidRootPart", 10)
	if not hrp then
		return nil
	end
	local hum = character:FindFirstChildWhichIsA("Humanoid")

	local excludeList = { character }
	for _, inst in ipairs(extraExclude or {}) do
		if inst then
			excludeList[#excludeList + 1] = inst
		end
	end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = excludeList

	local rayOrigin = Vector3.new(targetPos.X, targetPos.Y + 50, targetPos.Z)
	local ok, rayResult = pcall(function()
		return workspace:Raycast(rayOrigin, Vector3.new(0, -1000, 0), rayParams)
	end)
	if not ok then
		rayResult = nil
	end

	local hipHeight = (hum and hum.HipHeight) or 2
	local hrpHalfHeight = hrp.Size.Y * 0.5
	local groundY = rayResult and rayResult.Position.Y or nil
	local safeY = groundY
		and (groundY + hipHeight + hrpHalfHeight + 1.5)
		or (math.max(targetPos.Y, hrp.Position.Y) + 4)

	dprint(("[tp_ground] %s -> (%.0f, %.0f, %.0f)"):format(reason or "?", targetPos.X, safeY, targetPos.Z))

	hrp.AssemblyLinearVelocity = Vector3.zero
	pcall(function() hrp.AssemblyAngularVelocity = Vector3.zero end)
	hrp.CFrame = CFrame.new(targetPos.X, safeY, targetPos.Z)
	hrp.AssemblyLinearVelocity = Vector3.zero
	pcall(function() hrp.AssemblyAngularVelocity = Vector3.zero end)
	task.wait(CONFIG.settleDelay)

	if groundY then
		local t0 = os.clock()
		while os.clock() - t0 < CONFIG.groundGuardWatchTime do
			if not hrp.Parent then
				break
			end
			if hrp.Position.Y < groundY then
				dprint("[tp_ground] kedetect jatuh di bawah lantai, angkat balik ke safeY")
				hrp.CFrame = CFrame.new(targetPos.X, safeY, targetPos.Z)
				hrp.AssemblyLinearVelocity = Vector3.zero
				pcall(function() hrp.AssemblyAngularVelocity = Vector3.zero end)
			end
			task.wait(0.15)
		end
	end

	return hrp
end

-- Roblox disable ProximityPrompt kalau karakter di luar MaxActivationDistance --
-- InputHoldBegin() di prompt yang disabled silent-fail, jadi tunggu Enabled dulu.
local function waitPromptEnabled(prompt, timeout)
	local t0 = os.clock()
	while os.clock() - t0 < timeout do
		if prompt.Enabled then
			return true
		end
		task.wait(0.1)
	end
	return prompt.Enabled
end

local function triggerPrompt(prompt)
	if not prompt or not prompt.Parent then
		return false
	end
	if not waitPromptEnabled(prompt, 3) then
		return false
	end
	pcall(function() prompt:InputHoldBegin() end)
	task.wait(math.max(prompt.HoldDuration, 0) + 0.1)
	pcall(function() prompt:InputHoldEnd() end)
	return true
end

local function getPromptWorldPosition(prompt)
	local anchor = prompt.Parent
	if not anchor then
		return nil
	end
	if anchor:IsA("Attachment") then
		return anchor.WorldPosition
	elseif anchor:IsA("BasePart") then
		return anchor.Position
	elseif anchor:IsA("Model") then
		return anchor:GetPivot().Position
	end
	return nil
end

local function promptAnchorPos(prompt, fallbackModel)
	return getPromptWorldPosition(prompt) or fallbackModel:GetPivot().Position
end

-- FIX (ENTERING): posisi berdiri 2-3 studs di luar titik prompt, digeser
-- sudutnya tiap percobaan (bukan muter random) biar 5x percobaan nggak
-- numpuk di koordinat identik kalau emang itu akar masalahnya.
local function computeApproachPosition(promptPos, vehicleModel, attempt)
	local center = vehicleModel:GetPivot().Position
	local away = Vector3.new(promptPos.X - center.X, 0, promptPos.Z - center.Z)
	if away.Magnitude < 0.5 then
		away = Vector3.new(1, 0, 0) -- fallback kalau titik prompt & pivot mobil nyaris nempel
	end
	away = away.Unit

	local angle = math.rad(CONFIG.enterRideAngleStepDeg) * (attempt - 1)
	local dir = CFrame.fromAxisAngle(Vector3.yAxis, angle):VectorToWorldSpace(away)

	-- selang-seling standoff deket/jauh biar variasi antar percobaan jelas
	local dist = (attempt % 2 == 1) and CONFIG.enterRideStandoffMin or CONFIG.enterRideStandoffMax

	return promptPos + dir * dist
end

-- FIX (ENTERING): teleport ke standPos, MENGHADAP ke lookAtPos (flat, Y
-- disamain biar gak nunduk/dongak), pakai ground guard yang sama kayak
-- teleportToWorldPosGrounded (raycast ke bawah, re-angkat kalau kedetect
-- tembus lantai), lalu nolkan velocity dan tunggu jeda replikasi sebelum
-- prompt dipicu. Fungsi terpisah dari teleportToWorldPosGrounded (yang
-- dipakai stage lain) karena perlu bawa orientasi, bukan cuma posisi.
local function teleportFacingGrounded(standPos, lookAtPos, reason, extraExclude)
	local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
	local hrp = character:WaitForChild("HumanoidRootPart", 10)
	if not hrp then
		return nil
	end
	local hum = character:FindFirstChildWhichIsA("Humanoid")

	local excludeList = { character }
	for _, inst in ipairs(extraExclude or {}) do
		if inst then
			excludeList[#excludeList + 1] = inst
		end
	end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = excludeList

	local rayOrigin = Vector3.new(standPos.X, standPos.Y + 50, standPos.Z)
	local ok, rayResult = pcall(function()
		return workspace:Raycast(rayOrigin, Vector3.new(0, -1000, 0), rayParams)
	end)
	if not ok then
		rayResult = nil
	end

	local hipHeight = (hum and hum.HipHeight) or 2
	local hrpHalfHeight = hrp.Size.Y * 0.5
	local groundY = rayResult and rayResult.Position.Y or nil
	local safeY = groundY
		and (groundY + hipHeight + hrpHalfHeight + 1.5)
		or (math.max(standPos.Y, hrp.Position.Y) + 4)

	dprint(("[tp_face] %s -> (%.0f, %.0f, %.0f)"):format(reason or "?", standPos.X, safeY, standPos.Z))

	local lookCFrame = CFrame.lookAt(
		Vector3.new(standPos.X, safeY, standPos.Z),
		Vector3.new(lookAtPos.X, safeY, lookAtPos.Z)
	)

	hrp.AssemblyLinearVelocity = Vector3.zero
	pcall(function() hrp.AssemblyAngularVelocity = Vector3.zero end)
	hrp.CFrame = lookCFrame
	hrp.AssemblyLinearVelocity = Vector3.zero
	pcall(function() hrp.AssemblyAngularVelocity = Vector3.zero end)
	task.wait(CONFIG.settleDelay)

	if groundY then
		local t0 = os.clock()
		while os.clock() - t0 < CONFIG.groundGuardWatchTime do
			if not hrp.Parent then
				break
			end
			if hrp.Position.Y < groundY then
				dprint("[tp_face] kedetect jatuh di bawah lantai, angkat balik ke safeY")
				hrp.CFrame = lookCFrame
				hrp.AssemblyLinearVelocity = Vector3.zero
				pcall(function() hrp.AssemblyAngularVelocity = Vector3.zero end)
			end
			task.wait(0.15)
		end
	end

	-- jeda khusus nunggu posisi baru kebaca server SEBELUM prompt dipicu
	-- (karakter udah berhenti bergerak di titik ini, bukan ground-guard poll di atas)
	task.wait(CONFIG.enterRideReplicationDelay)

	return hrp
end

-- return: seated, humanoid, seatPart
local function confirmSeated(expectedSeatParent, timeout)
	local character = LocalPlayer.Character
	local hum = character and character:FindFirstChildWhichIsA("Humanoid")
	if not hum then
		return false
	end

	-- FIX: dulu pakai `while os.clock()-t0 < timeout do`, jadi timeout=0 (buat
	-- cek instan "udah duduk belum SEKARANG, tanpa nunggu") nggak pernah masuk
	-- loop sama sekali -> selalu return false walau sebenernya udah duduk.
	-- Sekarang strukturnya repeat/until, jadi badan loop (cek SeatPart) PASTI
	-- jalan minimal 1x dulu sebelum ngecek timeout.
	local t0 = os.clock()
	repeat
		if hum.SeatPart and hum.SeatPart:IsDescendantOf(expectedSeatParent) then
			return true, hum, hum.SeatPart
		end
		if os.clock() - t0 >= timeout then
			break
		end
		task.wait(0.2)
	until false
	return false
end

-- spawn ride SPESIFIK, tunggu model, naik lewat DrivePrompt.
-- FIX: sebelumnya cuma 2x percobaan lalu nyerah -> karakter diem di tengah
-- jalan kalau prompt/posisi belum sempat sinkron (lazy stream-in, prompt
-- sempat disabled, dll). Sekarang retry sampai CONFIG.enterRideAttempts,
-- dan tiap gagal re-resolve targetPos + re-cek prompt masih valid (biar
-- nggak keukeuh ngarah ke posisi/prompt basi).
-- onEntering (opsional) dipanggil tepat sebelum percobaan pertama.
-- return: ok, humanoid, seat, rootPart, failReason, vehicleModel
-- FIX: vehicleModel SELALU di-return (termasuk pas gagal), biar caller yang
-- manggil ini SETELAH tryBuy sukses tetep punya posisi fallback buat
-- finishDeal -- kalau nggak, meetup yang udah "open" di server bakal
-- nyangkut selamanya pas gagal duduk (lihat runOneFlipCycle).
local function spawnAndEnterRide(rideId, onEntering)
	if not spawnRide(rideId) then
		return false, nil, nil, nil, "spawnRide gagal", nil
	end

	local vehicleModel = waitForMyVehicle(rideId, CONFIG.spawnWaitTimeout)
	if not vehicleModel then
		return false, nil, nil, nil, "timeout nunggu vehicle model", nil
	end

	if onEntering then
		onEntering()
	end

	for attempt = 1, CONFIG.enterRideAttempts do
		if not vehicleModel.Parent then
			return false, nil, nil, nil, "vehicle ilang di tengah retry", vehicleModel
		end

		-- FIX (karakter sebenernya udah duduk tapi kedetect "gagal" terus):
		-- dulu tiap attempt LANGSUNG teleport karakter menjauh + trigger prompt
		-- lagi, tanpa ngecek dulu status duduk SEBELUM ngapa-ngapain. Kalau
		-- attempt sebelumnya SEBENERNYA udah berhasil duduk tapi confirmSeated
		-- sempat miss (misal kena timing/enterRideSeatConfirmTimeout kelewat
		-- sepersekian detik), attempt berikutnya bakal nemuin prompt.Enabled
		-- == false TERUS (wajar, karena seat-nya emang udah keisi karakter
		-- sendiri) -> loop abis 5x percobaan, dianggap "gagal total", padahal
		-- fisiknya karakter udah ada di dalam mobil dari tadi. Cek status
		-- duduk di awal TIAP iterasi dulu sebelum teleport away.
		local alreadySeated, seatedHum, seatedSeat = confirmSeated(vehicleModel, 0)
		if alreadySeated then
			dprint(("[enter] percobaan %d/%d: kedetect UDAH duduk duluan (prompt disabled bukan berarti gagal)"):format(
				attempt, CONFIG.enterRideAttempts))
			return true, seatedHum, seatedSeat, seatedSeat.AssemblyRootPart or seatedSeat, nil, vehicleModel
		end

		-- FIX (ENTERING): rescan prompt TIAP percobaan, jangan pakai referensi
		-- basi dari percobaan sebelumnya (prompt instance bisa di-destroy+
		-- recreate server pas resync).
		local prompt = findDrivePrompt(vehicleModel)
		if not prompt or not prompt.Parent then
			dprint(("[enter] percobaan %d/%d gagal: prompt nil"):format(attempt, CONFIG.enterRideAttempts))
			if attempt < CONFIG.enterRideAttempts then
				task.wait(CONFIG.enterRideRetryDelay)
			end
			continue
		end

		local promptPos = promptAnchorPos(prompt, vehicleModel)
		local standPos = computeApproachPosition(promptPos, vehicleModel, attempt)

		teleportFacingGrounded(
			standPos,
			promptPos,
			("naik mobil %s (percobaan %d/%d)"):format(tostring(rideId), attempt, CONFIG.enterRideAttempts),
			{ vehicleModel }
		)

		if not prompt.Enabled then
			dprint(("[enter] percobaan %d/%d gagal: prompt disabled"):format(attempt, CONFIG.enterRideAttempts))
			if attempt < CONFIG.enterRideAttempts then
				task.wait(CONFIG.enterRideRetryDelay)
			end
			continue
		end

		-- FIX: RequiresLineOfSight bisa bikin Enabled kekunci false gara-gara
		-- chassis sendiri ngalangin garis pandang -- bypass sementara di
		-- client, restore lagi abis trigger (jangan numpuk efek ke attempt lain).
		local savedLOS = prompt.RequiresLineOfSight
		if savedLOS then
			prompt.RequiresLineOfSight = false
		end

		triggerPrompt(prompt)

		if savedLOS then
			prompt.RequiresLineOfSight = true
		end

		local seated, hum, seat = confirmSeated(vehicleModel, CONFIG.enterRideSeatConfirmTimeout)
		if seated then
			return true, hum, seat, seat.AssemblyRootPart or seat, nil, vehicleModel
		end

		local character = LocalPlayer.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		local distToPrompt = root and (root.Position - promptPos).Magnitude

		dprint(("[enter] percobaan %d/%d gagal: SeatPart masih nil (jarak ke prompt %s)"):format(
			attempt, CONFIG.enterRideAttempts,
			distToPrompt and ("%.1f studs"):format(distToPrompt) or "?"
		))

		if attempt < CONFIG.enterRideAttempts then
			task.wait(CONFIG.enterRideRetryDelay)
		end
	end

	return false, nil, nil, nil, "gagal confirm duduk di kendaraan setelah " .. CONFIG.enterRideAttempts .. "x percobaan", vehicleModel
end

-- return: ok, humanoid, seat, rootPart, vehicleModel
-- vehicleModel ikut dibalikin walau ok == false, biar runOneFlipCycle bisa
-- finishDeal pake posisi itu kalau ternyata tryBuy udah kadung sukses.
local function runSpawnAndEnterStage()
	setState(STATES.SPAWNING)

	local gState = fetchGarageState()
	if not gState then
		setState(STATES.FAILED, "fetchGarageState gagal")
		return false
	end

	-- FIX: pakai mobil bawaan/harian buat drive ke meetup, BUKAN pickBestRide
	-- (itu malah milih ride skor tertinggi = biasanya ride yang mau dijual).
	local dailyDriver = pickDailyDriverRide(gState)
	if not dailyDriver then
		setState(STATES.FAILED, "nggak ada mobil bawaan/harian yang valid di garage")
		return false
	end

	local ok, hum, seat, root, failReason, vehicleModel = spawnAndEnterRide(dailyDriver.id, function()
		setState(STATES.ENTERING)
	end)
	if not ok then
		setState(STATES.FAILED, failReason)
		return false, nil, nil, nil, vehicleModel
	end

	return true, hum, seat, root, vehicleModel
end

------------------------------------------------------------
-- STAGE 3: FOLLOW GPS ROUTE + EXIT
------------------------------------------------------------
local function flat(v)
	return Vector3.new(v.X, 0, v.Z)
end

-- closest point projection ke route: jarak, titik, index segmen, t (0..1)
local function closestPointOnRoute(pts, pos)
	local p = flat(pos)
	local bestD, bestI, bestT, bestPt = math.huge, 1, 0, flat(pts[1])

	for i = 1, #pts - 1 do
		local a, b = flat(pts[i]), flat(pts[i + 1])
		local ab = b - a
		local len2 = ab:Dot(ab)
		local t = len2 > 0.01 and math.clamp((p - a):Dot(ab) / len2, 0, 1) or 0
		local pt = a + ab * t
		local d = (p - pt).Magnitude
		if d < bestD then
			bestD, bestI, bestT, bestPt = d, i, t, pt
		end
	end

	return bestD, bestPt, bestI, bestT
end

-- titik di route sejauh `ahead` studs di depan segmen i + t
local function pointAheadOfProgress(pts, i, t, ahead)
	local a, b = flat(pts[i]), flat(pts[i + 1])
	local cur = a + (b - a) * t
	local remain = ahead

	while true do
		local nxt = flat(pts[i + 1])
		local seg = (nxt - cur).Magnitude
		if seg > 0 and remain <= seg then
			return cur + (nxt - cur).Unit * remain
		end
		remain = remain - seg
		cur = nxt
		i = i + 1
		if i >= #pts then
			return cur
		end
	end
end

local function pickTarget(pts, pos)
	local _, _, i, t = closestPointOnRoute(pts, pos)
	return pointAheadOfProgress(pts, i, t, CONFIG.lookahead)
end

local function stopHorizontalVelocity(root)
	pcall(function()
		local v = root.AssemblyLinearVelocity
		root.AssemblyLinearVelocity = Vector3.new(0, v.Y, 0)
	end)
end

local function exitCar(hum, root)
	local t0 = os.clock()
	while hum.SeatPart and os.clock() - t0 < CONFIG.exitTimeout do
		stopHorizontalVelocity(root)
		task.wait(0.15)
		hum.Sit = false
		task.wait(0.15)
	end
	return hum.SeatPart == nil
end

-- FIX: exitCar biasa (atas) kadang nyangkut pas BARU SAMPAI tujuan -- Sit=false
-- doang nggak selalu cukup, karakter diem di mobil selamanya & flow nggak
-- pernah lanjut ke inspect/buy. Khusus titik ini pakai versi lebih maksa +
-- timeout pendek (CONFIG.exitForceTimeout), supaya TIDAK ADA kondisi yang bikin
-- eksekusi nggantung diam di sini:
--   1) stop total (linear + angular velocity, bukan cuma horizontal)
--   2) Sit=false + ChangeState(Jumping) buat maksa humanoid lepas dari seat
--   3) kalau masih ada SeatWeld nempel di VehicleSeat, dihapus langsung
-- return: ok (hum.SeatPart == nil), dicek SEKALI di akhir -- caller TETAP
-- lanjut ke teleport+inspect walau ok==false (lihat runDriveAndExitStage),
-- biar nggak ada jalur yang diem permanen nungguin exit yang nggak akan kejadian.
local function forceExitVehicle(hum, root)
	local seatPart = hum.SeatPart

	root.AssemblyLinearVelocity = Vector3.zero
	pcall(function()
		root.AssemblyAngularVelocity = Vector3.zero
	end)

	hum.Sit = false
	pcall(function()
		hum:ChangeState(Enum.HumanoidStateType.Jumping)
	end)

	if seatPart and seatPart:IsA("VehicleSeat") then
		for _, inst in ipairs(seatPart:GetChildren()) do
			if inst:IsA("Weld") and inst.Name == "SeatWeld" then
				inst:Destroy()
			end
		end
	end

	local t0 = os.clock()
	while hum.SeatPart and os.clock() - t0 < CONFIG.exitForceTimeout do
		task.wait(0.1)
		hum.Sit = false
	end

	return hum.SeatPart == nil
end

local function waitForRoute(timeout)
	local t0 = os.clock()
	local pts = NavBus.routePoints()
	while not (pts and #pts >= 2) and os.clock() - t0 < timeout do
		task.wait(0.5)
		pts = NavBus.routePoints()
	end
	if pts and #pts >= 2 then
		return pts
	end
	return nil
end

-- loop nyetir: steer + set velocity tiap Heartbeat sampai sampai/timeout/macet.
-- return: arrived (bool)
local function driveAlongRoute(hum, seat, root, initialRoute, vehicleModel)
	local lastRoute = initialRoute
	local conn, done, arrived = nil, false, false
	local started = os.clock()
	local errorCount = 0

	local lastStallCheckTime = started
	local lastStallPos = root.Position
	local stallElapsed = 0

	-- FIX: nempel tembok pas belok -- CFrame rotasi maksa tiap frame ketarik-
	-- tarik sama collision solver, mobil kejepit/osilasi di tempat. stallTimeout
	-- (5s) kelamaan buat kasus ini; deteksi lebih cepat + aksinya nudge mundur
	-- dulu (bukan keukeuh belok ke arah sama / langsung teleport ke tujuan)
	local lastWallCheckTime = started
	local lastWallPos = root.Position
	local wallStuckCount = 0
	local lastNudgeTime = -math.huge

	-- NB: closestPointOnRoute return (dist, point, index, t) -- ambil index & t
	local _, _, lastGoodI, lastGoodT = closestPointOnRoute(initialRoute, root.Position)

	local function finish(reason)
		if done then
			return
		end
		done = true
		if conn then
			conn:Disconnect()
		end
		stopHorizontalVelocity(root)
		flow.routeRecovering = false
		dprint("[drive] " .. reason)
	end

	local function teleportToDestination(route)
		root.AssemblyLinearVelocity = Vector3.zero
		root.CFrame = CFrame.new(route[#route] + Vector3.new(0, 3, 0))
		arrived = true
	end

	-- instant teleport balik ke waypoint jalur yang bener, langsung hadap ke
	-- arah jalur berikutnya (CFrame.lookAt, Y diratain) + reset linear & angular
	-- velocity. Dipake buat 2 kasus: kepental jauh dari jalur, dan nempel
	-- tembok/stuck nggak maju -- GANTI pemulihan lama (cframe posisi doang
	-- tanpa reset angular velocity, bikin jarak kepental makin membesar tiap
	-- retry; nudge mundur bertahap buat nempel tembok, bikin diem lama).
	local function teleportToRoute(route, reason)
		local recoverPos = pointAheadOfProgress(route, lastGoodI, lastGoodT, CONFIG.recoverAheadDist)
		local facePos = pointAheadOfProgress(route, lastGoodI, lastGoodT, CONFIG.recoverAheadDist + CONFIG.lookahead)

		local from = Vector3.new(recoverPos.X, root.Position.Y + CONFIG.recoverYOffset, recoverPos.Z)
		local to = Vector3.new(facePos.X, from.Y, facePos.Z)
		if (to - from).Magnitude < 0.1 then
			to = from + flat(seat.CFrame.LookVector)
		end

		flow.routeRecovering = true
		vehicleModel:PivotTo(CFrame.lookAt(from, to))
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero

		lastStallPos = root.Position
		lastStallCheckTime = os.clock()
		lastWallPos = root.Position
		lastWallCheckTime = os.clock()
		stallElapsed = 0
		wallStuckCount = 0

		dprint(("[drive] %s, instant teleport ke jalur"):format(reason))
	end

	local routeLost = false

	local function step(dt)
		local route = NavBus.routePoints()
		if route and #route >= 2 then
			lastRoute = route
		else
			-- REVERT ke pola v8 (udah kebukti kerja -- jangan ditebak-tebak
			-- lagi): arrow ilang BUKAN berarti "diserobot orang lain", itu
			-- juga kejadian normal pas kendaraan udah SAMPAI tujuan. Daripada
			-- nebak arrived/stolen di sini (versi sebelumnya overthink & malah
			-- bikin destPos ke-drop), cukup lanjut pake lastRoute kayak biasa
			-- -- pengecekan "sampai tujuan" di bawah ini TETAP jalan tiap frame
			-- pake route manapun yang valid, jadi arrival tetep kedeteksi wajar.
			route = lastRoute
			if not routeLost then
				routeLost = true
				dprint("[drive] route di-clear game, lanjut pake route terakhir")
			end
		end

		if hum.SeatPart ~= seat or not seat.Parent then
			finish("keluar dari mobil (nggak terduga)")
			return
		end
		if os.clock() - started > CONFIG.maxDriveTime then
			finish("timeout drive")
			return
		end

		local pos = root.Position
		local distEnd = (flat(route[#route]) - flat(pos)).Magnitude
		if distEnd <= CONFIG.arriveDist then
			arrived = true
			finish("sampai tujuan")
			return
		end

		-- kepental: jarak ke route > threshold -> cframe balik ke titik di depan
		-- progress terakhir, langsung, gak nunggu stallTimeout
		local routeDist, _, curI, curT = closestPointOnRoute(route, pos)
		if routeDist <= CONFIG.knockedOffRouteDist then
			lastGoodI, lastGoodT = curI, curT
			flow.routeRecovering = false
		else
			lastGoodI = math.clamp(lastGoodI, 1, #route - 1)
			teleportToRoute(route, ("kepental (%.0f studs dari route)"):format(routeDist))
			return
		end

		local nowClock = os.clock()

		-- cek nempel tembok: lebih cepat & lebih sensitif dari stall biasa,
		-- khusus nangkep "kejepit pas manuver belok"
		if nowClock - lastWallCheckTime >= CONFIG.wallStuckCheckInterval then
			local wallProgressed = (flat(pos) - flat(lastWallPos)).Magnitude
			lastWallPos = pos
			lastWallCheckTime = nowClock

			if wallProgressed < CONFIG.wallStuckMinProgress then
				wallStuckCount = wallStuckCount + 1
			else
				wallStuckCount = 0
			end

			if wallStuckCount >= CONFIG.wallStuckThreshold and nowClock - lastNudgeTime >= CONFIG.wallStuckRecoverCooldown then
				-- dulu nudge mundur (bertahap, bisa diem lama kalau kejepit beneran) --
				-- sekarang langsung instant teleport ke jalur, sama kayak kepental
				lastNudgeTime = nowClock
				teleportToRoute(route, "nempel tembok/stuck, nggak maju")
				return
			end
		end

		if nowClock - lastStallCheckTime >= CONFIG.stallCheckInterval then
			local progressed = (flat(pos) - flat(lastStallPos)).Magnitude
			lastStallPos = pos
			lastStallCheckTime = nowClock

			if progressed < CONFIG.stallMinProgress then
				stallElapsed = stallElapsed + CONFIG.stallCheckInterval
			else
				stallElapsed = 0
			end

			if stallElapsed >= CONFIG.stallTimeout then
				teleportToDestination(route)
				finish("macet (nggak maju " .. CONFIG.stallTimeout .. "s), teleport langsung ke tujuan")
				return
			end
		end

		local dir = flat(pickTarget(route, pos) - pos)
		if dir.Magnitude < 0.1 then
			return
		end
		dir = dir.Unit

		local fwd = flat(seat.CFrame.LookVector)
		if fwd.Magnitude < 0.1 then
			return
		end
		fwd = fwd.Unit

		local ang = math.atan2(fwd:Cross(dir).Y, fwd:Dot(dir))
		local turn = math.clamp(ang, -CONFIG.turnRate * dt, CONFIG.turnRate * dt)
		local cf = root.CFrame
		root.CFrame = CFrame.new(cf.Position) * CFrame.Angles(0, turn, 0) * cf.Rotation

		local speed = CONFIG.speed * math.clamp(1 - math.abs(ang) / math.rad(90), CONFIG.minSpeedFactor, 1)
		speed = math.min(speed, math.max(distEnd * 1.2, CONFIG.minSpeed))

		local look = flat(seat.CFrame.LookVector).Unit
		-- clamp vy: collision/loba bisa nge-spike vertical velocity, kalau nggak
		-- di-redam di sini mobil "ngebanting terbang" tiap frame numpangin
		-- horizontal force di atas vy ekstrem itu
		local vy = math.clamp(root.AssemblyLinearVelocity.Y, -CONFIG.maxVerticalSpeed, CONFIG.maxVerticalSpeed)
		root.AssemblyLinearVelocity = Vector3.new(look.X * speed, vy, look.Z * speed)
	end

	-- step di-pcall: error di Heartbeat callback sebelumnya bikin `done` nggak
	-- pernah true -> loop nunggu di bawah hang selamanya (bot diem).
	conn = RunService.Heartbeat:Connect(function(dt)
		if done then
			return
		end
		local ok, err = pcall(step, dt)
		if not ok then
			errorCount = errorCount + 1
			warn("[drive] error di drive loop: " .. tostring(err))
			if errorCount >= 5 then
				finish("error berulang di drive loop")
			end
		end
	end)

	-- watchdog: nggak pernah nunggu selamanya
	while not done do
		task.wait(0.2)
		if os.clock() - started > CONFIG.maxDriveTime + 10 then
			finish("watchdog: drive loop nggak selesai")
		end
	end

	return arrived, lastRoute[#lastRoute]
end

-- return: true kalau sampai tujuan dan confirmed keluar mobil, destPos (ujung route GPS)
-- rideId: cuma dipakai buat nyimpen lastActiveDeal (lihat rememberActiveDeal),
-- bukan buat logic drive/exit-nya sendiri.
local function runDriveAndExitStage(rideId, hum, seat, root, vehicleModel)
	setState(STATES.DRIVING)

	local t0 = os.clock()
	while not hum.SeatPart and os.clock() - t0 < CONFIG.seatWait do
		task.wait(0.2)
	end
	if not hum.SeatPart then
		setState(STATES.FAILED, "SeatPart kosong sebelum drive mulai")
		return false
	end

	local route = waitForRoute(CONFIG.routeWait)
	if not route then
		setState(STATES.FAILED, "route GPS nggak muncul")
		return false
	end

	local arrived, destPos = driveAlongRoute(hum, seat, root, route, vehicleModel)
	if not arrived then
		setState(STATES.FAILED, "drive berhenti sebelum sampai tujuan")
		return false
	end

	dprint(("[arrived] sampai tujuan di (%.0f, %.0f, %.0f)"):format(destPos.X, destPos.Y, destPos.Z))

	-- FIX (recon-confirmed): destPos di atas itu ujung rute NavBus/GPS arrow
	-- doang (visual) -- BUKAN posisi seller/kendaraan ASLI, bisa beda puluhan
	-- studs (gap ~92 studs ketemu di kasus Tammy P., di atas cutoff 90 studs
	-- yang dipakai TutorialClient asli). Posisi ASLI ada di
	-- buyState.meetup.position: data MURNI dari MarketPush (dipake juga sama
	-- game asli buat GPS arrow "X away" & tombol "Share meetup GPS"),
	-- available INSTAN tanpa nunggu streaming -- beda sama scan instance
	-- BuyPrompt yang baru valid setelah area ke-stream. Fallback ke destPos
	-- GPS kalau entah kenapa push-nya belum sempat nyampe.
	local meetupPos = destPos
	if buyState.meetup and typeof(buyState.meetup.position) == "Vector3" then
		meetupPos = buyState.meetup.position
		local gap = (meetupPos - destPos).Magnitude
		if gap > 1 then
			dprint(("[arrived] destPos GPS vs meetup.position asli beda %.0f studs, pakai meetup.position"):format(gap))
		end
	else
		dprint("[arrived] buyState.meetup.position nggak ada, fallback ke destPos GPS")
	end

	-- FIX: simpen konteks SEGERA begitu kendaraan valid sampai tujuan, SEBELUM
	-- nyoba exit di bawah. Kalau exit gagal/timeout, posisi ini jadi
	-- satu-satunya cara cycle berikutnya bisa nerusin meetup (lihat
	-- isMeetupConflictError & resumeStuckMeetup) alih-alih nyangkut permanen.
	rememberActiveDeal(rideId, meetupPos, vehicleModel)

	-- FIX: tunggu mobil BENER-BENER diam dulu sebelum exit+teleport -- kalau
	-- masih ada sisa momentum pas CFrame karakter dipindah, karakter bisa
	-- numpuk/ke-fling tembus lantai. Timeout singkat (vehicleStopTimeout)
	-- biar tetap ada safety cap, nggak nunggu selamanya kalau mobil nggak
	-- pernah bener2 diam (misal masih kesenggol sesuatu).
	if not waitVehicleFullyStopped(root, CONFIG.vehicleStopTimeout) then
		dprint("[exit] mobil belum sepenuhnya diam setelah timeout, tetap lanjut (safety cap)")
	end

	setState(STATES.EXITING)

	-- FIX: dulu exitCar biasa (timeout 5s) dipakai di sini, dan kalau gagal
	-- langsung `return false` -- cycle bail, karakter diem permanen di mobil,
	-- meetup server nggak pernah ke-close. Sekarang pakai versi lebih maksa +
	-- timeout pendek, dan APAPUN hasilnya TETAP lanjut ke teleport+inspect di
	-- bawah (nggak ada return false di titik ini lagi) -- biar nggak ada
	-- kondisi yang bikin flow nggantung diam di sini.
	if forceExitVehicle(hum, root) then
		dprint("[exit_ok] konfirmasi udah turun dari mobil")
	else
		warn("[flip_flow] [exit_ok] GAGAL konfirmasi turun (SeatPart masih ada), tetap lanjut paksa ke inspect")
	end

	-- pastiin HRP juga diam (bukan cuma mobilnya) + jeda singkat sebelum mulai
	-- teleport ground-guarded ke titik inspect
	do
		local character = LocalPlayer.Character
		local hrp = character and character:FindFirstChild("HumanoidRootPart")
		if hrp then
			hrp.AssemblyLinearVelocity = Vector3.zero
			pcall(function() hrp.AssemblyAngularVelocity = Vector3.zero end)
		end
	end
	task.wait(CONFIG.settleDelay)

	-- paksa stream area meetup ASLI dulu (fire-and-forget, sama kayak pola di
	-- teleportToInspectPrompt/approachPin -- jangan blocking, biar nggak hang
	-- kalau RequestStreamAroundAsync nggak balik)
	task.spawn(function()
		pcall(function()
			LocalPlayer:RequestStreamAroundAsync(meetupPos, 5)
		end)
	end)

	-- selalu teleport ke titik meetup ASLI (meetupPos, bukan ujung GPS lagi),
	-- apapun hasil exit di atas -- ini yang bikin flow nggak pernah "diem"
	-- nungguin kondisi yang nggak bakal kejadian. Ground-guarded (lihat
	-- teleportToWorldPosGrounded) + exclude vehicleModel biar raycast nggak
	-- nyangkut di body mobil sendiri.
	teleportToWorldPosGrounded(meetupPos, "[tp_inspect_ok] ke titik meetup asli (meetup.position)", { vehicleModel })
	dprint("[tp_inspect_ok] udah di titik meetup, lanjut inspect+buy")

	return true, meetupPos
end

------------------------------------------------------------
-- STAGE 4: AUTO-INSPECT
------------------------------------------------------------
-- hook dipasang SEKALI (idempotent). Sebelumnya dipanggil ulang tiap cycle:
-- wrapper Games numpuk (tiap check nembak N kali params.done) dan listener
-- InspectGame/InspectPush numpuk terus.
local inspectHooks = {
	gamesModule = nil,
	gui = nil,
	guiConn = nil,
	push = nil,
	pushConn = nil,
}

local INSPECT_FN_REMOTE_NAME = "InspectFn"
local INSPECT_PUSH_REMOTE_NAME = "InspectPush"
local CHECK_TYPES = { "tire", "engine", "oil", "under", "paint", "interior", "battery", "survey" }

local inspectListingState = nil

local function wrapGamesModule()
	local InspectClient = LocalPlayer.PlayerScripts:WaitForChild("Flipbook"):WaitForChild("InspectClient")
	local GamesModule = require(InspectClient:WaitForChild("Games"))
	if inspectHooks.gamesModule == GamesModule then
		return
	end
	inspectHooks.gamesModule = GamesModule

	for _, checkType in ipairs(CHECK_TYPES) do
		local orig = GamesModule[checkType]
		if type(orig) == "function" then
			GamesModule[checkType] = function(params, ...)
				if params and type(params.done) == "function" then
					task.spawn(function()
						local waitTime = CONFIG.inspectMinDelay
							+ math.random() * (CONFIG.inspectMaxDelay - CONFIG.inspectMinDelay)
						task.wait(waitTime)
						pcall(params.done)
					end)
				end
				return orig(params, ...)
			end
		end
	end
end

local function tryDismiss(screenGui)
	task.delay(CONFIG.inspectDismissDelay, function()
		if not screenGui.Enabled then
			return
		end
		for _, child in ipairs(screenGui:GetDescendants()) do
			if child:IsA("TextButton") and child.Text == "Got it" then
				pcall(function() child:Activate() end)
				return
			end
		end
	end)
end

local function setupAutoDismiss()
	local gui = PlayerGui:WaitForChild("InspectGame", CONFIG.waitForDotsTimeout)
	if not gui or gui == inspectHooks.gui then
		return
	end
	if inspectHooks.guiConn then
		inspectHooks.guiConn:Disconnect()
	end
	inspectHooks.gui = gui
	inspectHooks.guiConn = gui:GetPropertyChangedSignal("Enabled"):Connect(function()
		if gui.Enabled then
			tryDismiss(gui)
		end
	end)
end

local function hookInspectPush()
	local push = Remotes:FindFirstChild(INSPECT_PUSH_REMOTE_NAME)
	if not push or not push:IsA("RemoteEvent") then
		warn("[ask_for_less] FATAL: remote '" .. INSPECT_PUSH_REMOTE_NAME .. "' nggak ketemu/salah tipe, ask-for-less nggak akan pernah jalan")
		return
	end
	if push == inspectHooks.push then
		return
	end
	if inspectHooks.pushConn then
		inspectHooks.pushConn:Disconnect()
	end
	inspectHooks.push = push
	inspectHooks.pushConn = push.OnClientEvent:Connect(function(data)
		if type(data) == "table" and data.checks then
			inspectListingState = data
			dprint("[ask_for_less] InspectPush diterima, checks=" .. #data.checks)
		end
	end)
end

local function collectPrompts()
	local folder = workspace:FindFirstChild("InspectDots")
	if not folder then
		return {}
	end
	local prompts = {}
	for _, inst in ipairs(folder:GetDescendants()) do
		if inst:IsA("ProximityPrompt") and inst.Name == "InspectPrompt" and inst.Parent then
			prompts[#prompts + 1] = inst
		end
	end
	return prompts
end

local function waitForInspectPrompts()
	local t0 = os.clock()
	while os.clock() - t0 < CONFIG.waitForDotsTimeout do
		if #collectPrompts() > 0 then
			return true
		end
		task.wait(0.3)
	end
	return #collectPrompts() > 0
end

-- FIX: abis exitCar, karakter bisa nyangkut di titik drop-off pathfinding yang
-- jauh BANGET dari inspect dot. Sebelumnya CFrame langsung LOMPAT instan ke
-- targetPos (teleport), yang keliatan "ngebug"/nggak natural. Sekarang
-- karakter "terbang" ke arah dot lewat CFrame yang di-lerp tiap Heartbeat
-- (pergerakan mulus & kontinu, bukan loncatan diskrit), force-stream area di
-- sepanjang jalan biar prompt ke-detect valid pas udah deket.
local function flyToWorldPos(targetPos, yOffset, reason)
	local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
	local hrp = character:WaitForChild("HumanoidRootPart", 10)
	if not hrp then
		return nil
	end

	local dest = targetPos + Vector3.new(0, yOffset, 0)
	dprint(("[fly] %s -> (%.0f, %.0f, %.0f)"):format(reason or "?", dest.X, dest.Y, dest.Z))

	hrp.AssemblyLinearVelocity = Vector3.zero
	local started = os.clock()
	local lastStreamPos = hrp.Position

	while os.clock() - started < CONFIG.inspectFlyMaxTime do
		local character2 = LocalPlayer.Character
		if character2 ~= character or not hrp.Parent then
			-- karakter respawn/HRP ilang di tengah jalan -> stop, jangan hang
			break
		end

		local current = hrp.Position
		local toDest = dest - current
		local dist = toDest.Magnitude
		if dist <= 1 then
			break
		end

		local ok, dt = pcall(function()
			return RunService.Heartbeat:Wait()
		end)
		if not ok or not dt or dt <= 0 then
			dt = 1 / 60 -- fallback kalau Wait() gagal/return aneh, jangan sampe step jadi 0 selamanya
		end

		local step = math.min(dist, CONFIG.inspectFlySpeed * dt)
		hrp.CFrame = CFrame.new(current + toDest.Unit * step)

		if (hrp.Position - lastStreamPos).Magnitude > 50 then
			lastStreamPos = hrp.Position
			-- fire-and-forget (lihat alasan di teleportToInspectPrompt) --
			-- di sini risikonya LEBIH gede, karena kepanggil berkali-kali
			-- tiap frame selama proses fly.
			task.spawn(function()
				pcall(function()
					LocalPlayer:RequestStreamAroundAsync(hrp.Position, 5)
				end)
			end)
		end
	end

	hrp.CFrame = CFrame.new(dest)
	task.wait(CONFIG.settleDelay)
	return hrp
end

-- FIX: cuma kasus JAUH (laut/kapal/dll, >= inspectFlyMinDist) yang perlu
-- "terbang" CFrame per-frame. Kasus deket (ban/dot nempel mobil dll) tetep
-- teleport instan kayak versi original -- itu udah kebukti work, nggak
-- perlu/nggak boleh ikut dilewatin fly (cuma nambah delay & resiko nyangkut
-- tanpa guna).
local function teleportToInspectPrompt(prompt, vehicleModel)
	for attempt = 1, CONFIG.inspectPromptMoveAttempts do
		if not prompt.Parent then
			return false
		end

		local targetPos = getPromptWorldPosition(prompt)
		if not targetPos then
			return false
		end

		local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
		local curHrp = character:WaitForChild("HumanoidRootPart", 10)
		local initialDist = curHrp and (targetPos - curHrp.Position).Magnitude or math.huge

		-- FIX: dulu di-pcall INLINE (blocking) -- kalau RequestStreamAroundAsync
		-- nge-hang (timeout param-nya nggak selalu dihormatin sama executor),
		-- seluruh flow ikut macet DI SINI, sebelum sempat teleport/fly sama
		-- sekali. Sekarang fire-and-forget: teleport-nya sendiri udah cukup
		-- buat maksa streaming area itu, nggak perlu nunggu call ini selesai.
		task.spawn(function()
			pcall(function()
				LocalPlayer:RequestStreamAroundAsync(targetPos, 5)
			end)
		end)

		local hrp
		if initialDist >= CONFIG.inspectFlyMinDist then
			flow.usedFarInspect = true -- FIX: tandain biar returnToCar tau harus skip snap-back
			hrp = flyToWorldPos(targetPos, 0.5, ("inspect prompt jauh, terbang (percobaan %d/%d)"):format(attempt, CONFIG.inspectPromptMoveAttempts))
		else
			-- ground-guarded (lihat teleportToWorldPosGrounded) + exclude
			-- vehicleModel biar raycast nggak nyangkut di body/chassis mobil
			hrp = teleportToWorldPosGrounded(targetPos, ("inspect prompt (percobaan %d/%d)"):format(attempt, CONFIG.inspectPromptMoveAttempts), { vehicleModel })
		end
		if not hrp then
			return false
		end

		if prompt.Enabled then
			return true
		end

		local dist = (hrp.Position - targetPos).Magnitude
		local maxDist = prompt.MaxActivationDistance or CONFIG.maxActivationDistance
		if dist <= maxDist then
			return true
		end

		if attempt < CONFIG.inspectPromptMoveAttempts then
			dprint(string.format("masih kejauhan: %.1f studs (max %.1f), retry", dist, maxDist))
		end
	end

	dprint("prompt tetep kejauhan setelah " .. CONFIG.inspectPromptMoveAttempts .. "x percobaan")
	return true
end

-- FIX (INSPECTING rescan): dulu cuma nunggu prompt ke-cleanup (Parent hilang).
-- Sekarang juga berhenti begitu Enabled balik ke false -- itu tandanya check
-- ini SELESAI diproses walau prompt-nya sendiri nggak langsung di-destroy,
-- biar runInspectStage bisa langsung rescan ambil prompt aktif berikutnya.
local function triggerAndWaitUntilDone(prompt)
	if not triggerPrompt(prompt) then
		dprint("prompt nggak pernah Enabled, skip")
		return false
	end

	local tStart = os.clock()
	while os.clock() - tStart < CONFIG.perCheckTimeout do
		task.wait(0.2)
		if not prompt.Parent then
			dprint("prompt udah di-cleanup, anggap selesai")
			return true
		end
		if not prompt.Enabled then
			dprint("prompt udah Enabled=false, anggap selesai")
			return true
		end
	end

	dprint("timeout nunggu check selesai")
	return false
end

-- SATU target per invoke: finding dengan result.value paling negatif yang pointable
local function findBestPointableCheck(listing)
	if not listing or listing.helping then
		return nil
	end
	local lowestValue = 0
	local best = nil
	for _, check in ipairs(listing.checks or {}) do
		local result = check.result
		if result and result.pointable and result.value < lowestValue then
			lowestValue = result.value
			best = check
		end
	end
	return best
end

local function askForLessUntilDone()
	local remote = Remotes:FindFirstChild(INSPECT_FN_REMOTE_NAME)
	if not remote or not remote:IsA("RemoteFunction") then
		warn("[ask_for_less] remote '" .. INSPECT_FN_REMOTE_NAME .. "' nggak ketemu/salah tipe, skip")
		return 0
	end

	local t0 = os.clock()
	while not inspectListingState and os.clock() - t0 < CONFIG.waitForDotsTimeout do
		task.wait(0.2)
	end
	if not inspectListingState then
		warn("[ask_for_less] TIMEOUT nunggu InspectPush, nggak pernah dapet data listing")
		return 0
	end

	local successCount = 0

	while true do
		local listing = inspectListingState
		local check = findBestPointableCheck(listing)
		if not check then
			dprint("[ask_for_less] nggak ada finding pointable lagi, selesai")
			break
		end

		local ok, result = pcall(function()
			return remote:InvokeServer("point", check.id, listing.ticket)
		end)

		if not ok or not result or result.error then
			dprint("[ask_for_less] gagal/ditolak buat check " .. tostring(check.id) .. ": " .. tostring(result))
			break
		end

		check.result.pointable = false
		successCount = successCount + 1
		dprint(("[ask_for_less] check %s -> off %s"):format(tostring(check.id), tostring(result.off)))

		if result.atLimit then
			dprint("[ask_for_less] atLimit tercapai, semua finding non-pointable, stop")
			for _, c in ipairs(listing.checks or {}) do
				if c.result then
					c.result.pointable = false
				end
			end
			break
		end

		task.wait(0.3)
	end

	return successCount
end

-- cari SATU InspectPrompt yang SAAT INI Enabled==true dari rescan langsung ke
-- Workspace.InspectDots (bukan dari snapshot/list lama)
local function findEnabledInspectPrompt()
	for _, prompt in ipairs(collectPrompts()) do
		if prompt.Enabled then
			return prompt
		end
	end
	return nil
end

-- FIX: dulu iterasi statis per "round" lewat snapshot collectPrompts() di awal
-- (round 1..6: Dot_tire_FL/FR/RL/RR, Dot_engine, Dot_oil dst), lalu TETAP
-- teleport ke tiap prompt satu per satu walau belum Enabled -- hasilnya "prompt
-- nggak pernah Enabled, skip" berulang + buang waktu teleport ke titik yang
-- nggak aktif. Sekarang tiap iterasi RESCAN InspectDots cari InspectPrompt yang
-- Enabled==true SAAT ITU JUGA; cuma teleport+trigger ke prompt itu, lalu rescan
-- lagi buat prompt aktif berikutnya. Kalau rescan belum nemu yang Enabled sama
-- sekali, JANGAN teleport kemana pun -- jeda singkat (inspectScanInterval) lalu
-- rescan ulang, dibatasi inspectNoEnabledTimeout biar nggak nunggu selamanya
-- kalau semua check emang udah kelar. inspectMaxRounds tetep jadi safety cap
-- total check yang ditrigger per deal (rescan+exec jalan berurutan, nggak ada
-- loop paralel tambahan).
local function runInspectStage(vehicleModel)
	setState(STATES.INSPECTING)

	wrapGamesModule()
	setupAutoDismiss()
	hookInspectPush()

	if not waitForInspectPrompts() then
		setState(STATES.FAILED, "InspectPrompt nggak pernah muncul (timeout)")
		return false
	end

	local processedCount = 0
	local lastEnabledSeen = os.clock()

	while processedCount < CONFIG.inspectMaxRounds do
		local target = findEnabledInspectPrompt()

		if not target then
			if os.clock() - lastEnabledSeen >= CONFIG.inspectNoEnabledTimeout then
				dprint("nggak ada InspectPrompt Enabled lagi (timeout), anggap semua check selesai")
				break
			end
			task.wait(CONFIG.inspectScanInterval)
		else
			lastEnabledSeen = os.clock()
			processedCount = processedCount + 1
			dprint("check " .. processedCount .. ": " .. target:GetFullName())

			if teleportToInspectPrompt(target, vehicleModel) then
				triggerAndWaitUntilDone(target)
			else
				dprint("gagal teleport, skip prompt ini")
			end

			task.wait(0.1)
		end
	end

	askForLessUntilDone()
	-- buang listing state ride ini, biar cycle berikutnya nunggu push yang FRESH
	-- (bukan pakai ticket/listing basi dari ride sebelumnya)
	inspectListingState = nil

	setState(STATES.BUYING_CONFIRM)
	return true
end

------------------------------------------------------------
-- STAGE 5: CONFIRM BUY (BuyPrompt), filter via BuyerUserId attribute
------------------------------------------------------------
-- return: prompt, sellerHumanoidRootPart
local function findMyBuyPrompt()
	for _, inst in ipairs(workspace:GetDescendants()) do
		if inst.Name == "BuyPrompt" then
			local hrp = inst.Parent
			if hrp and hrp.Name == "HumanoidRootPart"
				and hrp.Parent and hrp.Parent:IsA("Model")
				and inst:GetAttribute("BuyerUserId") == LocalPlayer.UserId
			then
				return inst, hrp
			end
		end
	end
	return nil
end

-- seller NPC biasanya JALAN/WANDER, jadi posisi hrp bisa basi kapan aja. Kalau
-- prompt nggak Enabled (kejauhan), re-fetch posisi FRESH seller, teleport
-- mendekat lagi, trigger ulang -- looping sampai waitForDotsTimeout.
local function runBuyConfirmStage(rideId)
	local t0 = os.clock()

	while os.clock() - t0 < CONFIG.waitForDotsTimeout do
		local prompt, sellerHrp = findMyBuyPrompt()
		if not prompt then
			task.wait(0.3)
		else
			teleportToWorldPos(sellerHrp.Position, 3, "seller (confirm buy)")
			if triggerPrompt(prompt) then
				return true, rideId
			end
			dprint("[buy_confirm] prompt kejauhan/nggak Enabled, teleport ulang ke posisi terbaru seller")
		end
	end

	setState(STATES.FAILED, "BuyPrompt nggak ketemu/gagal trigger (timeout)")
	return false
end

------------------------------------------------------------
-- STAGE 6: AUTO-SELL
------------------------------------------------------------
-- harga "fair price" dibulatin ala GarageScreen
local function roundSellPrice(amount)
	local step = amount < 1000 and 10
		or amount < 10000 and 100
		or amount < 30000 and 250
		or 500
	return math.max(step, math.floor(amount / step + 0.5) * step)
end

-- FIX (ride kelihatan belum kejual tapi "ngilang" dari proses): dulu SEMUA
-- pesan yang ngandung "can't be sold" langsung dianggap "unsellable" PERMANEN
-- (caller nge-blacklist rideId-nya selamanya di unsellableRideIds, nggak
-- pernah dicoba publish lagi). Padahal kita cuma YAKIN itu permanen kalau ada
-- sinyal kuat "starter ride" (starter + stays with you). Frasa "can't be
-- sold" generik tanpa itu bisa aja alasan SEMENTARA (lagi dipake buat
-- transport, lagi ada proses lain nyentuh ride itu, cooldown abis gagal
-- publish, dll -- kita nggak punya daftar pasti semua pesan server tanpa
-- decompile lebih jauh). Makanya sekarang dipisah 2 kind:
--   "unsellable"      -> sinyal KUAT, aman di-blacklist permanen
--   "unsellable_soft" -> generik, caller yang nentuin (lihat
--                        publishAllUnlistedRides: baru di-blacklist permanen
--                        kalau balik lagi beberapa cycle BERTURUT-TURUT)
local function classifyPublishError(errMsg)
	local lower = errMsg:lower()
	if has(lower, "starter") and has(lower, "stays with you") then
		return "unsellable"
	end
	if has(lower, "can't be sold") or has(lower, "cant be sold") then
		return "unsellable_soft"
	end
	if has(lower, "hot") and has(lower, "sheriff") then
		return "hot"
	end
	return nil
end

-- return: ok, priceOrErr, failKind ("unsellable" / "hot" / nil)
local function publishListing(rideId, resaleValue)
	local price = roundSellPrice(resaleValue or 1)
	local ok, success, err = pcall(function()
		return MarketAction:InvokeServer("publish", rideId, price, "")
	end)
	if ok and success then
		dprint(("[auto_sell] PUBLISHED %s seharga %s"):format(tostring(rideId), tostring(price)))
		return true, price
	end

	local errMsg = tostring(err or success)
	local kind = classifyPublishError(errMsg)
	if kind == "unsellable" then
		warn(("[auto_sell] %s nggak bisa dijual (starter ride / locked): %s"):format(tostring(rideId), errMsg))
	elseif kind == "hot" then
		dprint(("[auto_sell] %s lagi hot"):format(tostring(rideId)))
	else
		warn(("[auto_sell] FAILED publish %s: %s"):format(tostring(rideId), errMsg))
	end
	return false, errMsg, kind
end

-- PUBLISH SEMUA ride nganggur yang belum listing. Ride HOT nggak di-publish
-- (server bakal nolak): dilempar ke caller buat di-handle runHotRideCycle.
-- return: publishedCount, hotRideId, hotResale
-- FIX (ride suka "kelewat" belum ke-publish): versi lama early-return begitu
-- nemu ride HOT pertama -- akibatnya semua ride unlisted LAIN yang urutannya
-- di gState.mine ada DI BELAKANG ride hot itu nggak pernah ke-publish cycle
-- ini sama sekali (bukan ketunda doang, tapi beneran di-skip loop-nya).
-- Kalau ride hot itu butuh beberapa cycle buat escaped+terjual (hotLiftTimeout
-- bisa kena berkali-kali), ride lain yang udah "Ready to sell" bisa nyangkut
-- unlisted lama banget padahal gak ada masalah di ride itu sendiri. Sekarang
-- loop TETAP lanjut publish semua ride lain dulu, simpan HOT PERTAMA yang
-- ketemu buat dilempar ke caller (runHotRideCycle) abis loop ini kelar --
-- bukan motong di tengah jalan.
local function publishAllUnlistedRides()
	local gState = fetchGarageState()
	if not gState or type(gState.mine) ~= "table" then
		return 0, nil, nil
	end

	pruneStaleUnsellableTracking(gState)

	local publishedCount = 0
	local hotRideId, hotResale = nil, nil
	local stuckRides = nil -- lazy-init, isi cuma kalau ada yg beneran nyangkut tanpa alasan jelas

	for _, ride in ipairs(gState.mine) do
		if not ride.listingId and not unsellableRideIds[ride.id] then
			local resaleValue = ride.resale or ride.deal or 1
			local ok, _, kind = publishListing(ride.id, resaleValue)

			if ok then
				publishedCount = publishedCount + 1
				softUnsellableStreak[ride.id] = nil -- reset, ride ini sekarang sellable

			elseif kind == "unsellable" then
				-- sinyal KUAT (starter ride dkk) -- aman di-blacklist permanen
				unsellableRideIds[ride.id] = true
				softUnsellableStreak[ride.id] = nil
				dprint(("[auto_sell] %s ditandai permanent-unsellable (starter ride)"):format(tostring(ride.id)))

			elseif kind == "unsellable_soft" then
				-- generik, BISA jadi cuma sementara -- jangan langsung
				-- blacklist, itung streak-nya dulu.
				local streak = (softUnsellableStreak[ride.id] or 0) + 1
				softUnsellableStreak[ride.id] = streak
				if streak >= UNSELLABLE_SOFT_CONFIRM_STREAK then
					unsellableRideIds[ride.id] = true
					softUnsellableStreak[ride.id] = nil
					dprint(("[auto_sell] %s ditandai permanent-unsellable (gagal \"can't be sold\" %dx berturut-turut)"):format(
						tostring(ride.id), streak))
				else
					dprint(("[auto_sell] %s masih \"can't be sold\" (streak %d/%d, dianggap sementara, coba lagi cycle depan)"):format(
						tostring(ride.id), streak, UNSELLABLE_SOFT_CONFIRM_STREAK))
				end

			elseif kind == "hot" and not hotRideId then
				-- simpan yang PERTAMA ketemu aja, biar runHotRideCycle tetap
				-- cuma nanganin 1 ride per cycle kayak sebelumnya -- tapi
				-- loop-nya sendiri TETAP jalan terus ke ride berikutnya.
				hotRideId, hotResale = ride.id, resaleValue

			else
				-- kind nil: error nggak kekenalin classifyPublishError sama
				-- sekali. Nggak di-blacklist (akan dicoba lagi cycle depan),
				-- tapi dicatet di sini biar keliatan jelas di summary di
				-- bawah -- jangan sampai nyangkut diam-diam tanpa ketauan.
				stuckRides = stuckRides or {}
				stuckRides[#stuckRides + 1] = tostring(ride.id)
			end
		end
	end

	if stuckRides then
		warn(("[auto_sell] %d ride GAGAL publish dgn alasan nggak dikenal, akan dicoba lagi cycle depan: %s"):format(
			#stuckRides, table.concat(stuckRides, ", ")))
	end

	return publishedCount, hotRideId, hotResale
end

-- proses semua offer open di 1 listing: decline SEMUA delivery (keputusan
-- sadar, nggak implement flow drive-to-buyer), accept 1 offer direct.
-- return: sold, amount
local function processListingOffers(listingId)
	local directEntry = nil

	for _, entry in ipairs(findAllOpenOfferThreads(listingId)) do
		if entry.card.delivery then
			if not entry.msg.declining then
				dprint(("[auto_sell] SKIP offer delivery listing=%s buyer=%s -- auto-decline"):format(tostring(listingId), tostring(entry.thread.buyerId)))
				if declineOffer(listingId, entry.thread.buyerId) then
					-- update cache lokal LANGSUNG, jangan nunggu MarketPush
					entry.msg.open = false
				end
			end
		elseif not directEntry and not entry.msg.accepting then
			-- kalau lagi di-accept sama autoAcceptDirect (instant, dari push),
			-- biarin itu yang beresin -- safety-net cycle ini nggak perlu ikutan
			directEntry = entry
		end
	end

	if not directEntry then
		return false
	end
	if not acceptOffer(listingId, directEntry.thread.buyerId) then
		return false
	end
	directEntry.msg.open = false
	return true, directEntry.card.amount
end

-- cek offer di SEMUA ride yang udah ke-publish (non-blocking, sekali per cycle).
-- return: sold, soldPrice
local function processListedRideOffers()
	local gState = fetchGarageState()
	if not gState or type(gState.mine) ~= "table" then
		return false
	end

	for _, ride in ipairs(gState.mine) do
		if ride.listingId and not unsellableRideIds[ride.id] then
			local sold, price = processListingOffers(ride.listingId)
			if sold then
				return true, price
			end
		end
	end
	return false
end

local function vehicleModelOfSeat(seat)
	local node = seat
	while node and node.Parent ~= VehiclesFolder do
		node = node.Parent
	end
	return node
end

-- ride HOT: nggak ada field status "hot"/"escaped" terpisah di garage state --
-- satu-satunya cara cek statusnya ya retry publishListing() (kind=="hot" berarti
-- masih hot, publish SUKSES berarti udah "escaped" SEKALIAN langsung kejual).
-- FIX bug lama: dulu nunggu runBuyStage() beli dulu baru gerak -- kalau buy
-- gagal, karakter cuma diem di ride hot dan ujung2nya wasted (ketangkep).
-- Sekarang begitu masuk ride hot langsung angkat CFrame ke atas tiap tick
-- SAMBIL terus-terusan nyoba publish, sampe lolos (escaped+terjual), baru
-- turunin lagi ke titik spawn asli ride ini (CFrame hasil garageSpawn).
-- FIX (ride "too hot"): dulu angkat per-tick cuma naik hotLiftStep (6 studs)
-- lalu jeda hotLiftInterval (0.5s) -- selama jeda itu mobil nggak di-pin,
-- gravitasi narik balik ke bawah, jadi ketinggian net nggak nambah (naik-turun
-- pendek, bukan diam tinggi di udara). Sekarang hitung SATU titik diam
-- (holdCFrame) sekali di awal, X/Z sama kayak posisi masuk, Y = startY + 40,
-- rotasi rata horizontal. Tiap tick selama status masih "too hot", kunci
-- ulang vehicle:PivotTo(holdCFrame) + nolkan velocity linear & angular, biar
-- bener2 diam di ketinggian itu (bukan dilepas jatuh tiap jeda).
local function runHotRideCycle(hotRideId, hotResale)
	dprint("[auto_sell] ride hot -- angkat ke atas sampe escaped: " .. tostring(hotRideId))

	local entered, _, _, root, _, vehicleModel = spawnAndEnterRide(hotRideId)
	if not entered then
		warn("[auto_sell] gagal naik ride hot, skip cycle ini")
		return
	end

	local spawnCFrame = root.CFrame -- titik spawn asli ride ini, buat diturunin lagi abis kejual

	local startPos = (vehicleModel and vehicleModel.Parent) and vehicleModel:GetPivot().Position or root.Position
	local holdCFrame = CFrame.new(startPos.X, startPos.Y + CONFIG.hotHoldHeight, startPos.Z)

	local published, priceOrErr, kind
	local liftedTime = 0
	repeat
		published, priceOrErr, kind = publishListing(hotRideId, hotResale)

		if not published then
			if kind ~= "hot" then
				warn("[auto_sell] ride hot gagal publish (bukan status hot): " .. tostring(priceOrErr))
				return
			end

			if liftedTime >= CONFIG.hotLiftTimeout then
				warn(("[auto_sell] %s masih hot setelah diangkat %ds, nyerah cycle ini"):format(
					tostring(hotRideId), CONFIG.hotLiftTimeout))
				return
			end

			if vehicleModel and vehicleModel.Parent then
				vehicleModel:PivotTo(holdCFrame)
			else
				root.CFrame = holdCFrame
			end
			root.AssemblyLinearVelocity = Vector3.zero
			pcall(function() root.AssemblyAngularVelocity = Vector3.zero end)

			task.wait(CONFIG.hotLiftInterval)
			liftedTime = liftedTime + CONFIG.hotLiftInterval
		end
	until published

	dprint(("[auto_sell] ride hot ESCAPED & TERJUAL lewat listing seharga %s"):format(tostring(priceOrErr)))

	root.AssemblyLinearVelocity = Vector3.zero
	pcall(function() root.AssemblyAngularVelocity = Vector3.zero end)

	-- FIX: abis kejual, ride hot ini ilang dari workspace -- jangan turun ke
	-- spawnCFrame ride itu sendiri (basi/nggak relevan lagi). Turun ke posisi
	-- mobil bawaan/harian, biar cycle berikutnya mulai dari situ.
	local gStateAfter = fetchGarageState()
	local dailyDriver = gStateAfter and pickDailyDriverRide(gStateAfter)
	if dailyDriver then
		spawnRide(dailyDriver.id)
		local dailyModel = waitForMyVehicle(dailyDriver.id, CONFIG.spawnWaitTimeout)
		if dailyModel then
			teleportToWorldPosGrounded(dailyModel:GetPivot().Position, "turun ke mobil bawaan (hot ride kejual)", { dailyModel })
			return
		end
	end

	-- fallback: mobil bawaan belum ketemu/belum spawn -- turun ke titik spawn
	-- ride hot tadi aja daripada nyangkut di udara.
	root.CFrame = spawnCFrame
	task.wait(CONFIG.settleDelay)
end

------------------------------------------------------------
-- DEAL: beresin transaksi (inspect + confirm) sebelum ninggalin lokasi seller
------------------------------------------------------------
-- Satu-satunya kode yang narik karakter ke mobil adalah spawnAndEnterRide, dan
-- itu cuma kejalan di awal cycle. Jadi kalau inspect/confirm gagal & cycle
-- selesai, karakter langsung "balik ke mobil" dan transaksi ditinggal. Makanya
-- gagal di sini = retry di lokasi yang sama, bukan keluar dari cycle.
local function approachPin(destPos, reason)
	-- fire-and-forget (lihat alasan di teleportToInspectPrompt)
	task.spawn(function()
		pcall(function()
			LocalPlayer:RequestStreamAroundAsync(destPos, 5) -- paksa streaming area seller/inspect dots
		end)
	end)
	teleportToWorldPos(destPos, 3, reason)
end

-- return: ok
-- carModel (opsional): mobil yang abis dipakai buat nyampe sini. Collision-nya
-- di-disable sementara biar teleport/fly ke inspect dot (apalagi yang nempel
-- body/bawah mobil) gak ke-fling physics engine -- lihat setVehicleCollision.
local function finishDeal(rideId, destPos, carModel)
	local inspectDone = false
	local collisionSaved = {}

	setVehicleCollision(carModel, false, collisionSaved)

	local function runAttempts()
		for attempt = 1, CONFIG.dealMaxAttempts do
			if attempt > 1 then
				dprint(("[deal] retry %d/%d, sebab: %s"):format(attempt, CONFIG.dealMaxAttempts, tostring(flow.failReason)))
				approachPin(destPos, "retry deal " .. attempt)
			end

			if not inspectDone then
				inspectDone = runInspectStage(carModel)
			elseif flow.state == STATES.FAILED then
				setState(STATES.BUYING_CONFIRM, "retry confirm")
			end

			if inspectDone and runBuyConfirmStage(rideId) then
				return true
			end
		end
		return false
	end

	-- pcall biar collision mobil PASTI ke-restore walau runAttempts error di tengah
	local ok, result = pcall(runAttempts)
	setVehicleCollision(carModel, true, collisionSaved)

	if not ok then
		error(result, 0) -- lempar lagi, biar ketangkep pcall di main() kayak biasa
	end

	if result then
		return true
	end

	warn(("[deal] ABANDON %s setelah %d percobaan: %s"):format(tostring(rideId), CONFIG.dealMaxAttempts, tostring(flow.failReason)))
	return false
end

-- FIX: dipanggil dari runBuyStage pas tryBuy ketolak "Finish your other
-- meet-up first" (lihat isMeetupConflictError). Urutannya SELALU: pastiin
-- keluar dari mobil dulu, baru teleport ke titik inspect target meetup lama
-- -- jangan balik nyari listing baru, jangan jalanin loop paralel lain.
function resumeStuckMeetup(errMsg)
	warn("[flip_flow] meetup lama kedetect nyangkut: " .. tostring(errMsg))

	local deal = lastActiveDeal
	if not deal then
		warn("[flip_flow] nggak ada konteks meetup tersimpan (destPos/vehicleModel) -- nggak bisa auto-resume")
		return false
	end

	local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
	local hum = character:FindFirstChildWhichIsA("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")

	-- 1) pastiin karakter BENER-BENER udah nggak duduk di kursi kendaraan
	-- (bisa jadi masih duduk kalau exitCar di cycle sebelumnya sempat gagal/timeout)
	if hum and hum.SeatPart then
		dprint("[resume] masih duduk di mobil, paksa keluar dulu sebelum lanjut ke inspect")
		local exited = false
		for attempt = 1, CONFIG.meetupResumeExitAttempts do
			if root then
				exited = exitCar(hum, root)
			end
			if exited then
				break
			end
			dprint(("[resume] exit attempt %d/%d masih gagal, coba lagi"):format(
				attempt, CONFIG.meetupResumeExitAttempts))
		end
		if not exited then
			warn("[flip_flow] GAGAL keluar dari mobil, meetup masih nyangkut, coba lagi cycle berikutnya")
			return false
		end
	end

	-- 2) lanjut teleport ke inspect + selesaikan meetup yang sama (finishDeal
	-- sendiri yang nge-handle transisi state INSPECTING -> BUYING_CONFIRM,
	-- sama persis kayak jalur retry normal)
	dprint("[resume] lanjut ke inspect target meetup lama: " .. tostring(deal.rideId))
	dprint("[buy_start] lanjut inspect+confirm buy (resume meetup lama) rideId=" .. tostring(deal.rideId))

	if finishDeal(deal.rideId, deal.destPos, deal.vehicleModel) then
		setState(STATES.DONE)
		dprint("[resume] meetup lama BERES, ride masuk garage")
		clearActiveDeal()
		return true
	end

	warn("[flip_flow] meetup lama MASIH gagal diselesaikan: " .. tostring(flow.failReason))
	return false
end

-- transaksi beres: balik ke mobil yang dipakai tadi (jalan kaki/teleport karakter)
-- FIX: kalau inspect tadi sempat "terbang" jauh (laut/kapal), skip snap-back ini.
-- Soalnya cycle berikutnya (spawnAndEnterRide) bakal teleport karakter lagi ke
-- ride baru, jadi narik balik ke mobil lama di sini cuma bikin keliatan "ketarik
-- paksa" tanpa guna -- padahal karakter udah bener-bener nyampe di lokasi inspect.
local function returnToCar(model)
	if flow.usedFarInspect then
		dprint("[return] skip returnToCar -- inspect tadi jauh (laut/kapal), snap-back cuma bikin aneh")
		return
	end
	if not (model and model.Parent) then
		return
	end
	local prompt = findDrivePrompt(model)
	local pos = prompt and promptAnchorPos(prompt, model) or model:GetPivot().Position
	teleportToWorldPos(pos, 3, "balik ke mobil (deal selesai)")
end

------------------------------------------------------------
-- FIX: ride yang BARU DIBELI kadang status "too hot" duluan (beda kasus
-- sama runHotRideCycle yang nanganin ride LAMA pas mau dijual). Sebelumnya
-- nggak ada pengecekan ini sama sekali -> bot lanjut ke runSpawnAndEnterStage
-- yang SELALU naik ke mobil utama (dailyDriver), padahal harusnya naik dulu
-- ke boughtRideId buat escape. boughtRideId disimpan LOKAL di sini, jadi
-- nggak mungkin ketimpa id mobil utama yang baru dipilih setelahnya.
-- Pola holdCFrame + PivotTo PERSIS sama kayak runHotRideCycle (reuse,
-- bukan duplikat) -- bedanya cek status hot di sini lewat initialFetch()
-- + buyState.listings (listing.hot), karena ride ini belum masuk garage
-- (finishDeal belum jalan), jadi publishListing() belum bisa dipake.
local function runBoughtHotEscape(boughtRideId)
	dprint("[buy_hot] ride baru dibeli lagi too hot -- naik & angkat dulu sampe escape: " .. tostring(boughtRideId))

	local entered, hum, _, root, failReason, vehicleModel = spawnAndEnterRide(boughtRideId)
	if not entered then
		warn("[buy_hot] gagal naik ride too hot yang baru dibeli: " .. tostring(failReason))
		return false
	end

	local startPos = (vehicleModel and vehicleModel.Parent) and vehicleModel:GetPivot().Position or root.Position
	local holdCFrame = CFrame.new(startPos.X, startPos.Y + CONFIG.hotHoldHeight, startPos.Z)

	local stillHot, liftedTime = true, 0
	repeat
		if vehicleModel and vehicleModel.Parent then
			vehicleModel:PivotTo(holdCFrame)
		else
			root.CFrame = holdCFrame
		end
		root.AssemblyLinearVelocity = Vector3.zero
		pcall(function() root.AssemblyAngularVelocity = Vector3.zero end)

		task.wait(CONFIG.hotLiftInterval)
		liftedTime = liftedTime + CONFIG.hotLiftInterval

		stillHot = false
		if initialFetch() then
			for _, listing in ipairs(buyState.listings) do
				if listing.id == boughtRideId then
					stillHot = listing.hot == true
					break
				end
			end
		end

		if stillHot and liftedTime >= CONFIG.hotLiftTimeout then
			warn(("[buy_hot] %s masih hot setelah diangkat %ds, lanjut paksa turun"):format(
				tostring(boughtRideId), CONFIG.hotLiftTimeout))
			break
		end
	until not stillHot

	dprint("[buy_hot] ride baru dibeli udah ESCAPED, turun dari ride ini & balik ke mobil utama")
	exitCar(hum, root)
	return true
end

------------------------------------------------------------
-- MAIN
------------------------------------------------------------
local function runOneFlipCycle(ctx)
	resetFlow()
	-- FIX: buang meetup.position dari cycle sebelumnya biar nggak kebawa
	-- salah ke cycle baru kalau server telat ngirim clearMeetup -- cycle baru
	-- bakal dapet meetup.position fresh lagi lewat MarketPush begitu tryBuy
	-- sukses. (Ditaruh di sini, bukan di dalam resetFlow, karena resetFlow
	-- posisinya di atas deklarasi `buyState` -- ngerefer buyState di situ
	-- bakal kena global nil.)
	buyState.meetup = nil

	local publishedCount, hotRideId, hotResale = publishAllUnlistedRides()
	if not isAlive(ctx) then return end
	if publishedCount > 0 then
		dprint(("[auto_sell] publish %d ride nganggur"):format(publishedCount))
	end

	-- FIX: alur sell (proses offer ride yang UDAH di-listing) HARUS selalu
	-- jalan tiap cycle, apapun status hotRideId -- sebelumnya baris ini ada
	-- SETELAH early-return hotRideId, jadi tiap kali ada ride hot, offer ride
	-- LAIN yang udah ke-listing nggak pernah diproses sampai ride hot itu beres.
	local sold, soldPrice = processListedRideOffers()
	if not isAlive(ctx) then return end
	if sold then
		dprint(("[auto_sell] TERJUAL seharga %s"):format(tostring(soldPrice)))
	end

	ctx.isTooHot = hotRideId ~= nil
	if hotRideId then
		ctx.rideId = hotRideId
		runHotRideCycle(hotRideId, hotResale)
		if not isAlive(ctx) then return end
		return
	end

	local bought, garageFull, resumedMeetup = runBuyStage()
	if not isAlive(ctx) then return end
	if not bought then
		if resumedMeetup then
			dprint("[flip_flow] meetup lama berhasil di-resume & diselesaikan di cycle ini")
		elseif garageFull then
			dprint("garage penuh (confirmed dari server) -- nunggu auto-sell jual ride di cycle berikutnya")
		else
			dprint("[flip_flow] GAGAL di BUYING: " .. tostring(flow.failReason))
		end
		return
	end
	ctx.rideId = bought.id
	local boughtRideId = bought.id

	-- FIX bug: jangan biarin spawnAndEnterRide di bawah ini nyeret naik ke
	-- mobil utama duluan kalau ride yang baru dibeli statusnya too hot.
	if bought.hot then
		if not runBoughtHotEscape(boughtRideId) then
			warn("[flip_flow] GAGAL escape ride too hot abis dibeli: " .. tostring(boughtRideId))
			return
		end
		if not isAlive(ctx) then return end
	end

	local ok, hum, seat, root, vehicleModel = runSpawnAndEnterStage()
	if not isAlive(ctx) then return end
	ctx.vehicleModel = vehicleModel
	if not ok then
		warn("[flip_flow] GAGAL: " .. tostring(flow.failReason))
		-- FIX: tryBuy() di runBuyStage udah sukses duluan (meetup "open" di
		-- server) SEBELUM spawn/enter ini jalan. Kalau cuma di-return gini,
		-- meetup itu nggak pernah ke-close -> SEMUA tryBuy cycle berikutnya
		-- ketolak "Finish your other meet-up first" selamanya (deadlock
		-- permanen, persis kasus yang sebelumnya cuma ke-patch di
		-- runHotRideCycle, bukan di jalur normal ini).
		if vehicleModel then
			-- masih ada posisi buat didatengin (ride sempat spawn, cuma
			-- gagal duduk) -- paksa finishDeal dari sini juga.
			local pos = vehicleModel:GetPivot().Position
			dprint("[buy_start] lanjut inspect+confirm buy (gagal naik, langsung dari posisi ride) rideId=" .. tostring(bought.id))
			local recovered = finishDeal(bought.id, pos, vehicleModel)
			if not isAlive(ctx) then return end
			if recovered then
				dprint("[flip_flow] meetup keselamatin walau gagal naik (langsung inspect+confirm)")
				setState(STATES.DONE)
				clearActiveDeal()
			else
				warn("[flip_flow] meetup MASIH nyangkut setelah gagal naik: " .. tostring(flow.failReason))
			end
		else
			-- ride belum sempat spawn sama sekali (spawnRide/timeout gagal) ->
			-- nggak ada posisi valid buat inspect, meetup kemungkinan nyangkut
			-- sampai ada cara cancel langsung dari server (belum ada di script ini).
			warn("[flip_flow] meetup kemungkinan nyangkut (nggak ada vehicleModel buat didatengin)")
		end
		return
	end

	local arrived, destPos = runDriveAndExitStage(bought.id, hum, seat, root, vehicleModel)
	if not isAlive(ctx) then return end
	ctx.destPos = destPos
	if not arrived then
		warn("[flip_flow] GAGAL: " .. tostring(flow.failReason))
		return
	end
	local carModel = vehicleModelOfSeat(seat)

	dprint("[buy_start] lanjut inspect+confirm buy rideId=" .. tostring(bought.id))
	local dealOk = finishDeal(bought.id, destPos, carModel)
	if not isAlive(ctx) then return end
	if not dealOk then
		warn("[flip_flow] GAGAL di inspect/confirm: " .. tostring(flow.failReason))
		return
	end

	setState(STATES.DONE)
	clearActiveDeal() -- meetup beres normal, konteks lama nggak relevan lagi
	dprint("siklus flip selesai (ride masuk garage)")
	returnToCar(carModel)
	if not isAlive(ctx) then return end
end

local function main()
	while true do
		-- pcall: error di mana pun di dalam cycle sebelumnya bikin loop ini mati
		-- permanen (bot diem tanpa kabar). Sekarang di-log lalu lanjut cycle baru.
		dprint("=== cycle start ===")
		currentRunId = currentRunId + 1
		local ctx = {
			runId = currentRunId,
			state = STATES.IDLE,
			dailyVehicleId = nil,
			flipVehicleId = nil,
			rideId = nil,
			destPos = nil,
			vehicleModel = nil,
			isTooHot = false,
		}
		local ok, err = pcall(runOneFlipCycle, ctx)
		dprint(("=== cycle end: state=%s reason=%s ==="):format(flow.state, tostring(flow.failReason)))
		if not ok then
			warn("[flip_flow] ERROR di cycle: " .. tostring(
