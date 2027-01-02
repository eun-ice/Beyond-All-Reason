-- SPDX-License-Identifier: GPL-2.0-or-later
local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "3D Rewind",
		replaces = "Replay Rewind 3D",
		desc = "Review PIP history in 3D while spectating or watching replays",
		author = "eun-ice",
		version = "0.23.1",
		license = "GNU GPL, v2 or later",
		-- Draw calls run back to front. Capture before Decals GL4 (999) and present before the HUD.
		layer = 1000002,
		enabled = true,
	}
end

local history
local replay = Spring.IsReplay()
local function eligible()
	return replay or Spring.GetSpectatingState()
end

local function visible()
	return eligible() and not Spring.IsGUIHidden()
end

local function label(key)
	return BAR.I18N("widgets.gui_rewind_3d." .. key)
end

local getGroundHeight = Spring.GetGroundHeight
local isSphereInView = Spring.IsSphereInView
local drawShape = gl.UnitShape
local gaiaTeam = Spring.GetGaiaTeamID()
local view ---@type PipHistoryView?
local scene ---@type string?
local groundImage ---@type string?
local groundDepth ---@type string?
local groundShader ---@type integer?
---@class (private) RewindCamera
---@field view Matrix4x4
---@field inverse number[]
---@field vp number[]
---@field focal number
---@field zoom number
---@field name string?
---@field height number?
---@field x number
---@field z number

local groundCamera = {}
---@cast groundCamera RewindCamera
local groundHeights ---@type string?
local heightsDirty = true
local setMatrix = gl.UniformMatrix
---@cast setMatrix +fun(location: integer, ...: number?)
local sceneFrame ---@type number?
local shadowMap ---@type string?
local shader ---@type integer?
local shadowDensity ---@type number?
local width, height, vpx, vpy = Spring.GetViewGeometry()
local left, bottom, scale = 0, 0, 1 ---@type number, number, number
local frame, first, last, rate = 0, 0, 0, 0 ---@type number, number, number, number
local dragging, captured = false, false
local liveLabel
local fps = Game.gameSpeed
local panelWidth, panelHeight = replay and 652 or 510, 72
local trackLeft, trackRight = replay and 130 or 72, replay and 480 or 398
local tab = { left = 0, right = 0, bottom = 0, top = 0 }
tab.speeds = { 0.25, 0.5, 1, 2, 4 }
tab.speedMenu = false ---@type boolean
tab.previewSpeed = 1 ---@type number
tab.waiting = false ---@type boolean

function tab.visible()
	-- Only the replay tab shares its slot with the order menu.
	return not replay or Spring.GetSelectedUnitsCount() == 0
end

-- Save the historical scene under live overlays before their DrawScreen calls.
local panels = { vote = {}, stats = {} }

local function releasePanel(panel)
	panel.saved = false
	if panel.texture then
		gl.DeleteTexture(panel.texture)
		panel.texture = nil
	end
end

local function savePanel(panel, x, y, w, h)
	panel.saved = false
	w, h = math.floor(math.min(w, width - x)), math.floor(math.min(h, height - y))
	if w <= 0 or h <= 0 or x < 0 or y < 0 then
		return
	end
	if panel.w ~= w or panel.h ~= h then
		releasePanel(panel)
	end
	panel.texture = panel.texture or gl.CreateTexture(w, h, { min_filter = GL.NEAREST, mag_filter = GL.NEAREST })
	if panel.texture then
		panel.x, panel.y, panel.w, panel.h = x, y, w, h
		gl.CopyToTexture(panel.texture, 0, 0, vpx + x, vpy + y, w, h)
		panel.saved = true
	end
	return panel.saved
end

local function restorePanel(panel)
	if panel.saved and panel.texture then
		gl.Color(1, 1, 1, 1)
		gl.Blending(false)
		gl.Texture(panel.texture)
		gl.TexRect(panel.x, panel.y, panel.x + panel.w, panel.y + panel.h, false, true)
		gl.Texture(false)
		gl.Blending(true)
	end
	panel.saved = false
end

local function releaseTexture()
	releasePanel(panels.vote)
	releasePanel(panels.stats)
	captured = false
	sceneFrame = nil
	if groundHeights then
		gl.DeleteTexture(groundHeights)
		groundHeights = nil
	end
	heightsDirty = true
	if groundDepth then
		gl.DeleteTexture(groundDepth)
		groundDepth = nil
	end
	if groundImage then
		gl.DeleteTexture(groundImage)
		groundImage = nil
	end
	if shadowMap then
		gl.DeleteTexture(shadowMap)
		shadowMap = nil
	end
	if scene then
		gl.DeleteTexture(scene)
		scene = nil
	end
end

---@class (private) RewindMessage
---@field frame number
---@field name string
---@field text string
---@field spec boolean

---@class (private) RewindChat
---@field owner table?
---@field hidden table?
---@field store PipHistoryStore?
---@field latest number?
---@field lastLine integer?
---@field lastFrame number?
---@field messages RewindMessage[]
---@field pending RewindMessage[]
---@field index integer
---@field capacity integer

---@type RewindChat
local chat = { messages = {}, pending = {}, index = 0, capacity = 512 }
local processorID = "gui_rewind_3d"

local function restoreChat()
	local owner = chat.hidden
	chat.hidden = nil
	if owner and owner == WG.chat and owner.getHide() then
		owner.setHide(false)
	end
end

---@class (private) RewindHud
---@field bar table?
---@field presented boolean?
---@field bars boolean?
---@field indicators boolean?
---@field store PipHistoryStore?
---@field source PipHistoryView?
---@field frame number?
---@field generation number?
---@field last number?
---@field sides table?
---@field byTeam table?
---@field samples table
---@field totals table?
---@field definitions table

---@type RewindHud
local hud = { samples = {}, definitions = {} }

local function restoreTopbar()
	local bar = hud.bar
	if bar and bar == WG.topbar then
		if hud.bars and bar.setResourceBarsVisible and not bar.getResourceBarsVisible() then
			bar.setResourceBarsVisible(true)
		end
		if hud.indicators and bar.setIndicatorsVisible and not bar.getIndicatorsVisible() then
			bar.setIndicatorsVisible(true)
		end
	end
	hud.bar, hud.bars, hud.indicators = nil, nil, nil
end

local function useTopbar()
	if not view or type(view.ResourcesAt) ~= "function" then
		return
	end
	local bar = WG.topbar ---@type table?
	if bar == hud.bar then
		return
	end
	restoreTopbar()
	if bar and bar.GetPosition then
		hud.bar = bar
		if bar.getResourceBarsVisible and bar.setResourceBarsVisible and bar.getResourceBarsVisible() then
			hud.bars = true
			bar.setResourceBarsVisible(false)
		end
		if bar.getIndicatorsVisible and bar.setIndicatorsVisible and bar.getIndicatorsVisible() then
			hud.indicators = true
			bar.setIndicatorsVisible(false)
		end
	end
end

local function fullView()
	local spec, full = Spring.GetSpectatingState()
	return (spec or replay) and full
end

function tab.cached()
	local store = view and view.store ---@type table?
	return store and store.rewindCache
end

-- GetGameSpeed reports synced pause. Local demo pause is in GetGameState.
function tab.stopFastForward()
	local saved = tab.fast
	if not saved then
		return
	end
	tab.fast = nil
	local speed = Spring.GetGameSpeed()
	if speed == saved.target or (not saved.started and speed == saved.speed) then
		Spring.SendCommands("setspeed " .. saved.speed)
		if saved.paused then
			Spring.SendCommands("pause 1")
		end
	end
end

function tab.fastForward()
	if tab.fast then
		tab.stopFastForward()
		return
	end
	local speed = Spring.GetGameSpeed()
	local _, _, paused = Spring.GetGameState()
	tab.fast = { speed = speed, paused = paused, target = 10, elapsed = 0, frames = 0 }
	Spring.SendCommands("setspeed 10")
	if paused then
		Spring.SendCommands("pause 0")
	end
end

function tab.checkSpeed(dt)
	local fast = tab.fast
	if not fast then
		return
	end
	local speed = Spring.GetGameSpeed()
	local _, _, paused = Spring.GetGameState()
	if speed ~= fast.target then
		-- Respect a manual override from BAR's speed buttons.
		if fast.started or speed ~= fast.speed then
			tab.fast = nil
		end
		return
	elseif paused then
		if fast.started then
			tab.stopFastForward()
		end
		return
	end
	fast.started = true

	-- Simulation competes with drawing on the main thread. Average several
	-- frames so one seek cannot slow prebuffer. Leave headroom before ramping
	-- back up, and always build history faster than the preview consumes it.
	local target = fast.target
	if tab.waiting or rate == 0 then
		target = 10
		fast.frames, fast.elapsed = 0, 0
	elseif dt > 0 then
		fast.elapsed = fast.elapsed + dt
		fast.frames = fast.frames + 1
		local minimum = math.max(2, math.ceil(rate + 1))
		if fast.frames >= 6 and fast.elapsed >= 0.75 then
			local hz = fast.frames / fast.elapsed
			if hz < 24 then
				target = math.floor(target * hz / 28)
			elseif hz > 36 then
				target = math.min(10, target + 1)
			end
			fast.frames, fast.elapsed = 0, 0
		end
		target = math.max(minimum, target)
	end
	if target ~= fast.target then
		fast.target = target
		Spring.SendCommands("setspeed " .. target)
	end
end

-- Only PIP 0 is the minimap. A different PIP may be feeding the shared log.
local minimap ---@type table?

local function syncMinimap()
	local pip = WG.pip0
	if
		not (
			pip
			and pip.historyGetState
			and pip.historyGetView
			and pip.historyGetLayout
			and pip.historySeek
			and pip.historyPlay
			and pip.historyExit
			and pip.historyShowStrip
			and pip.getHistoryEnabled
			and pip.getHistoryEnabled()
		) or (pip.IsMinimized and pip.IsMinimized())
	then
		return
	end
	local mapView = pip.historyGetView()
	if
		not mapView
		or not view
		or mapView.store ~= WG.pipHistoryStore
		or (not tab.cached() and mapView.store ~= view.store)
		or not fullView()
	then
		return
	end
	local active, position, playing = pip.historyGetState()
	if not minimap or minimap.owner ~= pip then
		local layout = pip.historyGetLayout()
		minimap = {
			owner = pip,
			previous = active and position,
			playing = playing,
			shown = active or (layout and layout.visible),
		}
	end
	-- PIP treats the last frame as live. Seeking there repeatedly clears its trails.
	if frame >= Spring.GetGameFrame() - 1 then
		if active then
			pip.historyExit()
		end
		return
	end
	if not active or position ~= frame then
		pip.historySeek(frame, false)
	end
	-- Entering PIP history starts its own clock. Only the 3D timeline should advance.
	if not active or playing then
		pip.historyPlay(false)
	end
end

local function restoreMinimap()
	local saved = minimap
	minimap = nil
	if not saved or saved.owner ~= WG.pip0 then
		return
	end
	local pip = saved.owner
	local mapView = pip.historyGetView()
	if
		not mapView
		or not view
		or mapView.store ~= WG.pipHistoryStore
		or (not tab.cached() and mapView.store ~= view.store)
	then
		return
	end
	if
		saved.previous
		and fullView()
		and pip.getHistoryEnabled()
		and mapView.store == WG.pipHistoryStore
		and not (pip.IsMinimized and pip.IsMinimized())
	then
		pip.historySeek(saved.previous)
		pip.historyPlay(saved.playing)
	elseif pip.historyGetState() then
		pip.historyExit()
	end
	pip.historyShowStrip(saved.shown == true)
end

---@class (private) RewindSpot
---@field x number
---@field z number
---@field geo boolean
---@field size number
---@field value number
---@field radiusSq number
---@field occupied boolean?

local spots = {
	list = {}, ---@type RewindSpot[]
	cells = {}, ---@type table<integer, RewindSpot[]>
	rings = {}, ---@type table<boolean, integer>
}

local muted = {} ---@type table<string, integer>

local function muteChannel(key)
	local volume = Spring.GetConfigInt(key, 100)
	if volume and volume > 0 then
		muted[key] = volume
		Spring.SetConfigInt(key, 0, true)
	end
end

local function muteLiveSounds()
	muteChannel("snd_volgeneral")
	muteChannel("snd_volunitreply")
	muteChannel("snd_volui")
	muteChannel("snd_volbattle")
end

local function restoreSounds()
	for key, volume in pairs(muted) do
		if Spring.GetConfigInt(key, 100) == 0 then
			Spring.SetConfigInt(key, volume, true)
		end
		muted[key] = nil
	end
end

-- BAR forwards muzzle flashes and impacts at simulation time, even while the viewer is closed.
local audio = {}
do
	local slots = 300 * fps
	---@class (private) RewindSoundFrame
	---@field frame integer
	---@field n integer
	---@field voice string?
	---@field [integer] number

	local log = {} ---@type table<number, RewindSoundFrame>
	local lastShot = {} ---@type table<number, number>
	local pruneAt = 0
	local source ---@type PipHistoryStore?
	local latest, start = -1, math.huge ---@type integer, number
	local previous, current = {}, {}
	local cursor ---@type number?
	local playing = {} ---@type table<string, boolean>
	local sounds = {}
	local stop = Spring.StopSoundByFilename --[[@as (fun(name: string, channel: string): boolean)?]]

	local function clear()
		log, lastShot = {}, {}
		source, latest, start, pruneAt = nil, -1, math.huge, 0
	end

	local function recordFrame()
		local store = WG.pipHistoryStore
		if not store or not fullView() then
			return
		end
		local f = Spring.GetGameFrame()
		if store ~= source or f < latest then
			clear()
			source, start = store, f
		end
		latest = f
		if f >= pruneAt then
			for key, expires in pairs(lastShot) do
				if expires < f then
					lastShot[key] = nil
				end
			end
			pruneAt = f + 5 * fps
		end
		local slot = f % slots
		local row = log[slot] ---@type RewindSoundFrame?
		if not row or row.frame ~= f then
			row = { frame = f, n = 0 }
			log[slot] = row
		end
		return row
	end

	-- Share the exact 3D positions with the renderer, even when playback is muted.
	function audio.events(store, f)
		if store and store.rewindCache then
			return store.rewindCache:get("events", f)
		end
		if source == store and f >= start and f > latest - slots then
			local row = log[f % slots]
			if row and row.frame == f then
				return row
			end
		end
	end

	-- Positive IDs play shots, negative IDs play hits. Zero marks a silent beam origin.
	local function append(row, id, x, y, z)
		local n = row.n
		if n >= 128 then
			return
		end
		row[n + 1], row[n + 2], row[n + 3], row[n + 4] = id, x, y, z
		row.n = n + 4
	end

	local function shot(row, id, owner, x, y, z)
		local w = WeaponDefs[id]
		if not w then
			return
		end
		if owner then
			local key = id * (Game.maxUnits or 65536) + owner
			local untilFrame = lastShot[key] ---@type number?
			if untilFrame and untilFrame >= row.frame then
				-- soundTrigger groups an entire salvo, including separately aimed beams.
				if w.type == "BeamLaser" and w.beamburst then
					append(row, 0, x, y, z)
				end
				return
			end
			local span = w.type == "BeamLaser" and (w.beamtime or 0) or 0
			if w.soundTrigger then
				span = math.max(span, (w.salvoDelay or 0) * ((w.salvoSize or 1) - 1))
			end
			lastShot[key] = row.frame + math.floor(span * fps)
		end
		append(row, id, x, y, z)
	end

	function widget:BarrelfireBatch(events, count)
		local row = recordFrame()
		if not row then
			return
		end
		for i = 1, count, 5 do
			shot(row, events[i + 3], events[i + 4], events[i], events[i + 1], events[i + 2])
		end
	end

	-- Cache weapon slots by definition. Muzzle positions are read only at fire time.
	local mounts = {}
	local function muzzle(owner, id)
		if Spring.GetUnitWeaponVectors then
			local defID = Spring.GetUnitDefID(owner)
			local def = defID and UnitDefs[defID]
			if def then
				local indices = mounts[defID]
				if not indices then
					indices = {}
					for i, weapon in ipairs(def.weapons or {}) do
						if weapon.weaponDef then
							indices[weapon.weaponDef] = i
						end
					end
					mounts[defID] = indices
				end
				if indices[id] then
					local x, y, z = Spring.GetUnitWeaponVectors(owner, indices[id])
					if x then
						return x, y, z
					end
				end
			end
		end
		local x, y, z = Spring.GetUnitPosition(owner)
		if x then
			return x, y + 16, z
		end
	end

	function widget:VisibleExplosionBatch(events, count)
		local row = recordFrame()
		if not row then
			return
		end
		for i = 1, count, 5 do
			local x, y, z, id, owner = events[i], events[i + 1], events[i + 2], events[i + 3], events[i + 4]
			local w = WeaponDefs[id] ---@type { type: string }?
			if w then
				-- Instant beams don't have a separate barrel-fire callback.
				if owner and owner >= 0 and w.type == "BeamLaser" and row.n <= 120 then
					local ox, oy, oz = muzzle(owner, id)
					if ox then
						shot(row, id, owner, ox, oy, oz)
					end
				end
				append(row, -id, x, y, z)
			end
		end
	end

	-- Notifications publishes its caption when the voice actually starts, after queue delays.
	local messages, original, observer, notifications ---@type table?, function?, function?, table?
	local captions, voices = {}, {}

	function audio.detach()
		if messages and messages.addMessage == observer then
			messages.addMessage = original
		end
		messages, original, observer, notifications = nil, nil, nil, nil
		captions, voices = {}, {}
	end

	local function announce(event)
		local api = notifications
		if not api or not api.getSpoken() or api.getVolume() <= 0 then
			return
		end
		local row = recordFrame()
		if row then
			row.voice = event
		end
	end

	function audio.update()
		local api = WG.notifications
		if source then
			local f = Spring.GetGameFrame()
			if source ~= WG.pipHistoryStore or not fullView() or f < latest then
				clear()
			else
				latest = f
			end
		end
		if
			not (
				fullView()
				and WG.pipHistoryStore
				and api
				and api.getNotificationList
				and api.getSpoken
				and api.getVolume
			)
		then
			if notifications then
				audio.detach()
			end
			return
		end
		if api == notifications and messages == WG.messages then
			return
		end
		audio.detach()
		notifications = api
		messages = WG.messages
		if not messages or not messages.addMessage then
			return
		end
		for _, info in ipairs(api.getNotificationList()) do
			local text = info[3] and BAR.I18N(info[3])
			if text and (info[4] or 0) > 0 then
				captions[text] = info[1]
			end
		end
		local forward = messages.addMessage
		original = forward
		local function observe(text)
			if observer == observe and api == WG.notifications and captions[text] then
				announce(captions[text])
			end
			return forward(text)
		end
		observer = observe
		messages.addMessage = observe
	end

	-- With captions off only the notification request (not its queue time) is available.
	function widget:NotificationEvent(msg)
		local api = notifications
		if not api or (observer and api.getMessages and api.getMessages()) then
			return
		end
		local event, player, force = msg:match("^(%S+) (%-?%d+)(.*)$")
		local locked = WG.lockcamera and WG.lockcamera.GetPlayerID and WG.lockcamera.GetPlayerID()
		if not event or (force ~= " y" and (not locked or locked ~= tonumber(player))) then
			return
		end
		local enabled = api["getNotification" .. event]
		if enabled and enabled() then
			announce(event)
		end
	end

	local function voiceFile(event)
		if voices[event] == nil then
			local folder = "sounds/voice/" .. Spring.GetConfigString("voiceset", "en/cephis") .. "/"
			if #VFS.DirList(folder, "*.wav") == 0 then
				folder = "sounds/voice/en/cephis/"
			end
			local function find(root)
				for i = 0, 20 do
					local path = root .. event .. (i > 0 and tostring(i) or "") .. ".wav"
					if VFS.FileExists(path) then
						return path
					end
				end
			end
			local path = find(folder)
			if not path and Spring.GetConfigInt("NotificationsSubstitute", 0) == 1 then
				path = find("sounds/voice/en/cephis/")
			end
			voices[event] = path or false
		end
		return voices[event]
	end

	local function playVoice(event)
		local api = WG.notifications
		if api and api.getSpoken and api.getSpoken() and api.getVolume and muted.snd_volui then
			local path = voiceFile(event)
			if path then
				Spring.PlaySoundFile(path, api.getVolume() * muted.snd_volui * 0.01)
				if stop then
					playing[path] = true
				end
			end
		end
	end

	local function weaponSample(id, wet)
		local key = wet and id - 65536 or id
		if sounds[key] == nil then
			local def = WeaponDefs[math.abs(id)]
			local list = def and (id > 0 and def.fireSound or (id < 0 and def.hitSound))
			local sample = list and list[wet and 2 or 1]
			sounds[key] = sample and sample.name and sample.name ~= "" and sample.id ~= 0 and sample or false
		end
		return sounds[key]
	end

	local budget = 0
	local function weapon(id, x, y, z)
		if id == 0 or budget == 0 or not muted.snd_volbattle or not isSphereInView(x, y, z, 240) then
			return
		end
		local sample = weaponSample(id, id < 0 and y <= 0 and getGroundHeight(x, z) < 0)
		if sample then
			budget = budget - 1
			Spring.PlaySoundFile(sample.name, sample.volume * muted.snd_volbattle * 0.01, x, y, z)
			if stop then
				playing[sample.name] = true
			end
		end
	end

	-- The battle and UI channels stay muted. Use general only during forward playback.
	function audio.pause()
		if cursor then
			if stop then
				for path in pairs(playing) do
					stop(path, "general")
				end
				playing = {}
			end
			muteChannel("snd_volgeneral")
			cursor = nil
		end
	end

	function audio.resume()
		if not cursor and muted.snd_volgeneral then
			Spring.SetConfigInt("snd_volgeneral", muted.snd_volgeneral, true)
			cursor = frame
		end
	end

	---@param state PipHistoryView
	function audio.draw(state)
		local from = cursor or frame
		if cursor then
			cursor = frame
		end
		local forward = frame > from and frame - from <= fps * 0.5
		local oldest = tab.cached() and 0 or math.max(start, latest - slots + 1)
		budget = 16
		if forward then
			for f = math.floor(from) + 1, math.floor(frame) do
				local row = audio.events(state.store, f) ---@type RewindSoundFrame?
				if row and row.frame == f and f >= oldest then
					if row.voice then
						playVoice(row.voice)
					end
					for i = 1, row.n, 4 do
						weapon(row[i], row[i + 1], row[i + 2], row[i + 3])
					end
				end
			end
			-- PIP retains a smaller set of impacts and heavy beams beyond the audio log.
			if from < oldest then
				for i = 1, state.explosionCount or 0 do
					local e = state.explosions[i]
					if e.frame > from and e.frame <= frame and e.frame < oldest then
						weapon(-e.weaponDefID, e.x, getGroundHeight(e.x, e.z), e.z)
					end
				end
				for i = 1, state.beamCount or 0 do
					local b = state.beams[i]
					if b.frame > from and b.frame <= frame and b.frame < oldest then
						weapon(b.weaponDefID, b.ox, getGroundHeight(b.ox, b.oz) + 32, b.oz)
					end
				end
			end
		end
		-- PIP samples long flights. A correction to an existing track isn't a launch.
		for id in pairs(current) do
			current[id] = nil
		end
		for i = 1, state.projectileCount or 0 do
			local p = state.projectiles[i]
			if p.id and p.weaponDefID and WeaponDefs[p.weaponDefID] then
				current[p.id] = p.weaponDefID
				if
					forward
					and previous[p.id] ~= p.weaponDefID
					and (frame < oldest or WeaponDefs[p.weaponDefID].type ~= "Cannon")
				then
					weapon(p.weaponDefID, p.x, getGroundHeight(p.x, p.z) + 16, p.z)
				end
			end
		end
		previous, current = current, previous
	end
end

-- PIP stores no facing. Sample every tracked unit's heading and weapon target at a
-- coarser step than the nearby poses. Immobile units keep the heading they were built with.
local motion = {
	step = 15,
	slots = math.ceil(300 * fps / 15),
	ticks = {},
	anchors = {}, ---@type table<integer, number|false>
	weapons = {}, ---@type table<integer, integer>
	tracks = {},
	flights = {},
	headings = {},
	aims = {},
	from = { heading = {}, aim = {}, plane = {} },
	to = { heading = {}, aim = {}, plane = {} },
	scratch = {},
	pieceNames = { "turret", "aimy1", "torso", "aimy", "head" },
}

-- Recoil materializes a new table for each customParams read. Share one
-- immutable snapshot per definition across recording and rendering.
do
	local params = {}
	function motion.params(def)
		local cached = params[def]
		if not cached then
			cached = def.customParams
			params[def] = cached
		end
		return cached
	end
end

local function close()
	tab.waiting = false
	tab.speedMenu = false
	tab.stopFastForward()
	if tab.cached() then
		tab.cached():release()
	end
	local overlay = WG.rewind3dOverlay ---@type table?
	if overlay and overlay.close then
		overlay.close()
	end
	audio.pause()
	restoreSounds()
	restoreMinimap()
	restoreTopbar()
	restoreChat()
	-- Leave any lighting changes made by the map or the user intact.
	if shadowDensity and gl.GetSun("shadowDensity", "ground") == 0 then
		Spring.SetSunLighting({ groundShadowDensity = shadowDensity })
	end
	shadowDensity = nil
	view = nil
	motion.tracks = {}
	hud.source, hud.totals, hud.frame, hud.presented = nil, nil, nil, false
	dragging = false
	releaseTexture()
end

local function resize()
	width, height, vpx, vpy = Spring.GetViewGeometry()
	local uiScale = Spring.GetConfigFloat("ui_scale", 1)
	scale = math.min(width / (panelWidth + 16), math.max(0.82, height / 900) * uiScale)
	left, bottom = (width - panelWidth * scale) / 2, 24 * scale
	if replay then
		-- Replay buttons anchors pause at 14.5% of the screen height, in rows of 3.3%.
		tab.right = math.floor(width * 0.037 * uiScale + 0.5)
		tab.top = math.floor(height * 0.145 + 0.5)
		tab.bottom = math.floor(height * (0.145 - 0.033 * uiScale) + 0.5)
	else
		tab.left = math.floor(width / 2 - 19 * scale)
		tab.right = width - tab.left
		tab.bottom = math.floor(bottom)
		tab.top = math.floor(bottom + 30 * scale)
	end
	tab.font = nil
	releaseTexture()
end

widget.ViewResize = resize

-- Resource shares reach processors before Chat translates them.
local function formatTransfer(text)
	local key, amount, recipient, received =
		text:match("^ui%.playersList%.chat%.(give%a+_taxed):amount=(%d+):name=([^:]+):amount2=(%d+)$")
	if not key then
		key, amount, recipient = text:match("^ui%.playersList%.chat%.(give%a+):amount=(%d+):name=([^:]+)$")
	end
	if key ~= "giveMetal" and key ~= "giveEnergy" and key ~= "giveMetal_taxed" and key ~= "giveEnergy_taxed" then
		return
	end
	for _, id in ipairs(Spring.GetPlayerList() or {}) do
		if Spring.GetPlayerInfo(id, false) == recipient then
			local names = WG.playernames
			local display = names and names.getPlayername and names.getPlayername(id) or recipient
			return BAR.I18N("ui.playersList.chat." .. key, { amount = amount, name = display, amount2 = received })
		end
	end
end

-- Chat has filtered and colored the message but has yet to tag its channel.
local function observeChat(f, kind, name, display, text, original, ignored)
	if f == chat.lastFrame and original and chat.lastLine and original <= chat.lastLine then
		return text
	end
	if original and f == Spring.GetGameFrame() then
		chat.lastFrame, chat.lastLine = f, original
		if ignored or not name or not text or not display or not fullView() then
			return text
		end
		-- Chat's line kinds are player, spectator, map point and unit share.
		local body = text
		if kind == 1 and text:sub(5, 6) == "> " then
			local transfer = formatTransfer(text:sub(7))
			body = transfer and ("\255\228\235\241" .. transfer)
		end
		if body and (kind == 1 or kind == 2 or kind == 3 or kind == 5) then
			chat.pending[#chat.pending + 1] = {
				frame = f,
				name = name,
				spec = kind == 2,
				text = display .. (kind == 3 and "  *  " or "  ") .. body,
			}
		end
	end
	return text
end

-- Vote interface has no visibility API. Follow its host messages and real-time timeout.
local function trackVote(lines)
	local vote = panels.vote
	for line in lines:gmatch("[^\n]+") do
		line = line:match("^%[f=%d+%] (.*)$") or line
		if line:sub(1, 1) == ">" and line:sub(3, 3) ~= "<" then
			local command = line:match(' called a vote .- "([^"]+)')
			if command then
				vote.title = "  " .. command:sub(1, 1):upper() .. command:sub(2) .. "?  "
				vote.untilTime = os.clock() + 77
			elseif vote.title and line:find("* Vote in progress:", 1, true) then
				vote.untilTime = os.clock() + 77
			elseif
				vote.title
				and (
					line:find("* Vote for command", 1, true)
					or line:find("* Vote cancelled", 1, true)
					or line:find("* Game starting, cancelling ", 1, true)
					or line:find(" vote (command executed directly by ", 1, true)
				)
			then
				vote.untilTime = os.clock() + 4
			elseif vote.title and line:find(", you cannot vote currently, there is no vote in progress.", 1, true) then
				vote.untilTime = os.clock() + 2
			end
		end
	end
end

-- Chat runs first (lower layer). Only keep its formatted output from this
-- delivery. A chat redraw can also run processors on old lines.
function widget:AddConsoleLine(lines)
	if eligible() and lines:find(">", 1, true) then
		trackVote(lines)
	end
	if #chat.pending == 0 then
		return
	end
	if not lines:find("Private: ", 1, true) then
		for i = 1, #chat.pending do
			local entry = chat.pending[i]
			---@cast entry -nil
			if lines:find(entry.name, 1, true) then
				chat.index = chat.index % chat.capacity + 1
				chat.messages[chat.index] = entry
			end
		end
	end
	chat.pending = {}
end

local function disconnectChat()
	restoreChat()
	if chat.owner then
		chat.owner.removeChatProcessor(processorID)
	end
	chat.owner, chat.store, chat.latest = nil, nil, nil
	chat.pending, chat.messages, chat.index = {}, {}, 0
	chat.lastFrame, chat.lastLine = nil, nil
end

local function updateChat()
	if #chat.pending > 0 then
		chat.pending = {}
	end
	local owner = WG.chat
	local store = WG.pipHistoryStore
	if not (owner and owner.addChatProcessor and owner.removeChatProcessor and store and fullView()) then
		if chat.owner then
			disconnectChat()
		end
		return
	end
	local f = Spring.GetGameFrame()
	if owner ~= chat.owner or store ~= chat.store or not chat.latest or f < chat.latest then
		disconnectChat()
		owner.addChatProcessor(processorID, observeChat)
		chat.owner, chat.store = owner, store
	end
	chat.latest = f
end

-- The Spectator HUD compares exactly two alliances, ordered by their spawn positions.
local function alliances()
	if hud.sides then
		return hud.sides
	end
	local sides, byTeam = {}, {}
	local _, yaw = Spring.GetCameraRotation()
	for _, ally in ipairs(Spring.GetAllyTeamList()) do
		local teams = Spring.GetTeamList(ally)
		if teams and teams[1] and teams[1] ~= gaiaTeam then
			local position = 0 ---@type number
			for _, team in ipairs(teams) do
				local x, _, z = Spring.GetTeamStartPosition(team)
				position = position + (x or 0) * math.cos(yaw) + (z or 0) * math.sin(yaw)
			end
			sides[#sides + 1] = { teams = teams, position = position / #teams }
		end
	end
	if #sides ~= 2 then
		return
	end
	if sides[1].position > sides[2].position then
		sides[1], sides[2] = sides[2], sides[1]
	end
	for i, side in ipairs(sides) do
		for _, team in ipairs(side.teams) do
			byTeam[team] = i
		end
	end
	hud.sides, hud.byTeam = sides, byTeam
	return sides
end

local function clearStats()
	hud.source = nil
	hud.samples, hud.sides, hud.byTeam = {}, nil, nil
	hud.store, hud.last, hud.frame, hud.totals = nil, nil, nil, nil
end

-- Keep only alliance sums. PIP records rates and storage but no cumulative totals.
local function sampleStats(f)
	if
		not WG.spectator_hud
		or not WG.spectator_hud.getConfig
		or not fullView()
		or not WG.pipHistoryStore
		or not Spring.GetTeamDamageStats
	then
		return
	end
	if hud.store ~= WG.pipHistoryStore or (hud.last and f <= hud.last) then
		clearStats()
	end
	local sides = alliances()
	if not sides then
		return
	end
	local sample = {}
	for i, side in ipairs(sides) do
		local mp, ep, me, ee, damage = 0, 0, 0, 0, 0 ---@type number,number,number,number,number
		for _, team in ipairs(side.teams) do
			local _, metal, excessMetal = Spring.GetTeamResourceStats(team, "metal")
			local _, energy, excessEnergy = Spring.GetTeamResourceStats(team, "energy")
			local dealt = Spring.GetTeamDamageStats(team)
			if not metal or not energy or not dealt then
				return
			end
			mp, ep, me, ee, damage = mp + metal, ep + energy, me + excessMetal, ee + excessEnergy, damage + dealt
		end
		sample[i] =
			{ metalProduced = mp, energyProduced = ep, metalExcess = me, energyExcess = ee, damageDealt = damage }
	end
	hud.store, hud.last = WG.pipHistoryStore, f
	hud.samples[f] = sample
end

local uniforms = {}

local poseStep = 3

-- PIP stores only X/Z for weapon effects. Expand their segments towards the camera
-- in view space, using the same game frame for seeks, pauses and reverse playback.
local effectShader ---@type integer?
local sharpenShader ---@type integer?
local function createEffectShader()
	sharpenShader = gl.CreateShader({
		fragment = [[
			#version 150 compatibility
			uniform sampler2D image;
			uniform int paused;
			uniform float strength; // -1 / (8 - 3 * sharpness), as in BAR's Contrast Adaptive Sharpen
			uniform ivec2 offset; // viewport origin in window pixels
			out vec4 color;
			vec3 pixel(ivec2 p) {
				return texelFetch(image, clamp(p, ivec2(0), textureSize(image, 0) - 1), 0).rgb;
			}
			void main() {
				ivec2 p = ivec2(gl_FragCoord.xy) - offset;
				vec3 c = pixel(p);
				vec3 n = pixel(p + ivec2(0, 1));
				vec3 s = pixel(p + ivec2(0, -1));
				vec3 e = pixel(p + ivec2(1, 0));
				vec3 w = pixel(p + ivec2(-1, 0));
				vec3 low = min(c, min(min(n, s), min(e, w)));
				vec3 high = max(c, max(max(n, s), max(e, w)));
				vec3 weight = sqrt(clamp(min(low, 1.0 - high) / max(high, vec3(0.001)), 0.0, 1.0)) * strength;
				vec3 rgb = clamp((c + (n + s + e + w) * weight) / (1.0 + 4.0 * weight), 0.0, 1.0);
				// gui_pausescreen normally grades the world before the HUD is drawn.
				if (paused == 1) {
					float light = sqrt(dot(rgb * rgb, vec3(0.299, 0.587, 0.114))) * 1.315;
					float level = light < 0.5 ? (light < 0.2 ? 0.22 : (light < 0.35 ? 0.32 : 0.55)) : (light < 0.75 ? 0.7 : 0.82);
					vec2 size = vec2(textureSize(image, 0));
					float v = smoothstep(0.3, 1.0, length(vec2(p) * 2.0 - size) / length(size));
					rgb = mix(rgb, vec3(light * 0.9 * level * (1.0 - 0.35 * v)), 0.25 + 0.2 * v);
				}
				color = vec4(rgb, 1.0);
			}
		]],
		uniformInt = { image = 0 },
	})
	if not sharpenShader or sharpenShader == 0 then
		Spring.Echo(gl.GetShaderLog())
		sharpenShader = nil
	else
		uniforms.paused = gl.GetUniformLocation(sharpenShader, "paused")
		uniforms.strength = gl.GetUniformLocation(sharpenShader, "strength")
		uniforms.offset = gl.GetUniformLocation(sharpenShader, "offset")
	end
	effectShader = gl.CreateShader({
		vertex = [[
			#version 150 compatibility
			out vec2 uv;
			out vec4 tint;
			flat out float age;
			void main() {
				vec4 point = gl_ModelViewMatrix * gl_Vertex;
				uv = gl_MultiTexCoord0.xy;
				age = gl_MultiTexCoord0.w;
				tint = gl_Color;
				float radius = gl_MultiTexCoord0.z;
				if (age < 0.0) {
					vec2 dir = (gl_ModelViewMatrix * vec4(gl_MultiTexCoord1.xyz, 0.0)).xy;
					if (age == -4.0) radius *= 1.0 - 0.72 * uv.x;
					if (age == -3.0) radius *= 0.15 + 0.85 * uv.x;
					point.xy += vec2(-dir.y, dir.x) * (radius * uv.y / max(0.01, length(dir)));
				} else {
					point.xy += uv * radius;
				}
				gl_Position = gl_ProjectionMatrix * point;
			}
		]],
		fragment = [[
			#version 150 compatibility
			in vec2 uv;
			in vec4 tint;
			flat in float age;
			out vec4 color;
			float hashCloud(vec2 p) {
				vec3 q = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
				q += dot(q, q.yzx + 33.33);
				return fract((q.x + q.y) * q.z);
			}
			float cloud(vec2 p) {
				vec2 i = floor(p), f = fract(p);
				f = f*f*(3.0-2.0*f);
				return mix(mix(hashCloud(i), hashCloud(i+vec2(1,0)), f.x),
				           mix(hashCloud(i+vec2(0,1)), hashCloud(i+vec2(1)), f.x), f.y);
			}
			void main() {
				if (age < 0.0) {
					if (age == -4.0) {
						float opacity = tint.a * uv.x * exp(-3.0 * uv.y * uv.y);
						color = vec4(tint.rgb * opacity, opacity);
						return;
					}
					if (age == -3.0) {
						float glow = 0.42 * exp(-3.0 * uv.y * uv.y) * (1.0 - uv.x);
						color = vec4(tint.rgb * glow, 0.0);
						return;
					}
					float core = exp(-85.0 * uv.y * uv.y);
					float halo = exp(-5.0 * uv.y * uv.y);
					if (age == -1.0) {
						vec3 hot = min(vec3(1.0),tint.rgb + 0.4);
						color = vec4((hot*core + tint.rgb*halo) * tint.a, 0.0);
						return;
					}
					float fade = 0.12 + 0.88 * uv.x * uv.x;
					color = vec4((vec3(core) + tint.rgb * halo) * tint.a * fade, 0.0);
					return;
				}
				if (age > 24.0) {
					// Fusion plasma. The outer halo is additive, the luminous core occludes the bowl.
					vec2 p=uv*1.6;
					float r=length(p);
					float a=atan(p.y,p.x);
					float t=age-25.0;
					float waves=sin(a*6.0+t*1.7+4.0*sin(p.y*7.0+t)) * sin(r*18.0-t*2.4);
					float core=1.0-smoothstep(0.89,1.02,r+0.035*waves);
					vec3 light=mix(tint.rgb,vec3(1.0),0.42+0.32*waves);
					color=vec4(core*light*(1.05+0.7*pow(min(r,1.0),4.0))+tint.rgb*0.29*exp(-r*r),core);
					return;
				}
				if (age > 16.0) {
					float r = dot(uv, uv);
					color = vec4(tint.rgb * (0.32 * exp(-5.0 * r) + 0.94 * exp(-68.0 * r)) * tint.a, 0.0);
					return;
				}
				if (age > 11.5) {
					float t = age - 12.0;
					vec2 p = uv*3.8 + vec2(tint.r*79.0, t*-1.8);
					float billow = 0.55*cloud(p) + 0.3*cloud(p*2.3+t) + 0.15*cloud(6.2*p);
					vec2 drift = vec2(tint.r-0.5, 0.38);
					float r = min(length(uv),length(uv-drift)+0.18) + (0.5-billow)*0.56;
					float mask = 1.0-smoothstep(0.38,0.76,r);
					float alpha = mask*(0.61+0.37*billow)*(1.0-smoothstep(0.57,1.0,t));
					vec3 ash = vec3(0.19,0.18,0.175) + 0.24*billow + 0.045*uv.y;
					vec3 flame = vec3(1.1,0.5,0.16)*max(0.0,1.0-6.2*t)*mask*mask;
					color = vec4((ash+flame)*alpha,alpha);
					return;
				}
				if (age > 1.0) {
					// Intersect a rotating nano cube in view space, without a geometry shader.
					float c = cos(age), s = sin(age);
					vec3 axis = vec3(c, s, 0.0);
					vec3 ray = vec3(-0.6 * s, 0.6 * c, 0.8);
					vec3 p = mat3(axis, cross(ray, axis), ray) * vec3(uv * 3.0, 0.0);
					vec3 inv = 1.0 / max(abs(ray), vec3(0.001));
					vec3 center = -p * sign(ray) * inv;
					vec3 near = center - inv, far = center + inv;
					float entry = max(max(near.x, near.y), near.z);
					float glow = 0.18 * exp(-4.0 * dot(uv, uv));
					vec3 light = tint.rgb * glow;
					if (entry < min(min(far.x, far.y), far.z)) {
						vec3 face = abs(p + ray * entry);
						float edge = max(max(min(face.x, face.y), min(face.y, face.z)), min(face.z, face.x));
						light += tint.rgb * (0.12 + 0.25 * face.z) + 0.7 * smoothstep(0.78, 0.97, edge);
						glow += 0.38;
					}
					color = vec4(light * tint.a, glow * tint.a);
					return;
				}
				vec2 p = uv * 6.0 + vec2(0.0, age * 4.0);
				float r = length(uv) + 0.06 * sin(p.x + sin(p.y)) * sin(p.y * 1.6);
				float plume = (1.0 - smoothstep(0.18, 0.94, r)) * (1.0 - age);
				float fire = max(0.0, 1.0 - age * 2.4);
				vec3 flame = mix(vec3(1.0, 0.29, 0.035), vec3(1.0, 0.95, 0.67), fire * plume);
				float billow = 0.8 + 0.2 * sin(10.0*p.x + cos(6.0*p.y)) * sin(4.0*p.y);
				float smoke = plume * (1.0 - fire) * 0.78 * billow;
				color = vec4(flame * (2.1 * fire * plume) + vec3(0.36, 0.34, 0.32) * smoke, smoke);
			}
		]],
	})
	if not effectShader or effectShader == 0 then
		Spring.Echo(gl.GetShaderLog())
		effectShader = nil
	end
end

local function streak(x, y, z, tx, ty, tz, radius, kind)
	gl.MultiTexCoord(1, tx - x, ty - y, tz - z)
	gl.TexCoord(0, -1, radius, kind)
	gl.Vertex(x, y, z)
	gl.TexCoord(1, -1, radius, kind)
	gl.Vertex(tx, ty, tz)
	gl.TexCoord(1, 1, radius, kind)
	gl.Vertex(tx, ty, tz)
	gl.TexCoord(0, 1, radius, kind)
	gl.Vertex(x, y, z)
end

local function impact(x, y, z, radius, age)
	gl.TexCoord(-1, -1, radius, age)
	gl.Vertex(x, y, z)
	gl.TexCoord(1, -1, radius, age)
	gl.Vertex(x, y, z)
	gl.TexCoord(1, 1, radius, age)
	gl.Vertex(x, y, z)
	gl.TexCoord(-1, 1, radius, age)
	gl.Vertex(x, y, z)
end

local function impactSize(weaponDefID)
	local weapon = WeaponDefs[weaponDefID]
	local radius = (weapon and weapon.damageAreaOfEffect or 32) * 0.55
	return math.max(12.0, math.min(145.0, radius))
end

local burstLocations = {}
---@param state PipHistoryView
local function lightImpacts(state)
	local count = 0
	for i = state.explosionCount or 0, 1, -1 do
		local hit = state.explosions[i]
		local age = frame - hit.frame
		if age < 9 then
			local size = impactSize(hit.weaponDefID)
			local y = getGroundHeight(hit.x, hit.z) + size * 0.6
			local range = size * 4 * (1 - age / 9)
			if range > 1 and isSphereInView(hit.x, y, hit.z, range) then
				count = count + 1
				gl.Uniform(burstLocations[count], hit.x, y, hit.z, 1 / (range * range))
				if count == 4 then
					break
				end
			end
		end
	end
	gl.UniformInt(uniforms.burstCount, count)
end

-- Accessing WeaponDef.visuals builds a Lua table in Recoil. Read it once
-- per weapon instead of allocating one per projectile on every draw.
motion.visuals, motion.widths = {}, {}
function motion.style(id)
	if not id then
		return
	end
	local style = motion.visuals[id]
	if style == nil then
		local weapon = WeaponDefs[id]
		style = weapon and weapon.visuals or false
		motion.visuals[id] = style
		if weapon and weapon.type == "BeamLaser" then
			-- BAR hides the engine beam and passes its original width to the GL4 gadget.
			local params = weapon.customParams
			local width = tonumber(params and params.beam_thickness_orig) or (style and style.thickness) or 3
			motion.widths[id] = math.max(2.0, math.min(10.0, width * 1.05))
		end
	end
	return style
end

-- Supplement PIP's filtered, planar events with the existing sound ring.
-- The row cap and the separate draw budget keep barrages bounded.
function motion.drawFire(store)
	local budget = 160 ---@type number
	local now = math.floor(frame)
	for f = now, now - 44, -1 do
		local row = audio.events(store, f)
		if row then
			local age = frame - f
			for i = 1, row.n, 4 do
				local id, x, y, z = row[i], row[i + 1], row[i + 2], row[i + 3]
				if id < 0 then
					local size = impactSize(-id)
					-- Instant beams record their origin immediately before the hit.
					local span = 0 ---@type number
					local weapon = WeaponDefs[-id]
					local laser = weapon and weapon.type == "BeamLaser" and weapon
					if laser and i > 4 and (row[i - 4] == -id or row[i - 4] == 0) then
						span = math.max(5, (laser.beamTTL or 0) + 2)
						if not laser.beamburst then
							span = math.max(span, (laser.beamtime or 0) * fps)
						end
					end
					if age < span then
						local ox, oy, oz = row[i - 3], row[i - 2], row[i - 1]
						local reach = math.sqrt((x - ox) ^ 2 + (y - oy) ^ 2 + (z - oz) ^ 2) * 0.5
						if isSphereInView((x + ox) * 0.5, (y + oy) * 0.5, (z + oz) * 0.5, reach) then
							local style = motion.style(-id)
							gl.Color(
								style and style.colorR or 1,
								style and style.colorG or 0.15,
								style and style.colorB or 0.05,
								math.min(1, (span - age) / 3)
							)
							streak(ox, oy, oz, x, y, z, motion.widths[-id] or 5, -1)
							budget = budget - 1
						end
					end
					-- Rapid low-calibre hits fade before the next burst.
					local small = weapon and (weapon.damageAreaOfEffect or 32) < 8
					local life = laser and 7 or small and 12 or math.min(45, 26 + size * 0.65)
					if age < life and isSphereInView(x, y, z, size * 2) then
						local t = age / life
						impact(
							x,
							y + size * (0.18 + 0.85 * t),
							z,
							size * (laser and 0.4 or small and 0.55 or 0.94 + 1.3 * t),
							t
						)
						budget = budget - 1
						if not laser and not small and age < 9 then
							gl.Color(1, 0.62, 0.28, 1 - age / 9)
							impact(x, y + size * 0.32, z, size * 3, 20)
							budget = budget - 1
						end
					end
				elseif id > 0 and age < 4 and isSphereInView(x, y, z, 36) then
					gl.Color(1, 0.75, 0.4, 0.65 * (1 - age / 4))
					impact(x, y, z, math.min(42, impactSize(id) * 1.5), 20)
					budget = budget - 1
				end
				if budget < 3 then
					return 160 - budget
				end
			end
		end
	end
	return 160 - budget
end

-- BAR reports standard unit explosions in the sound ring with exact altitude.
-- Use PIP's shorter, planar death record only when that event is missing.
motion.plumes = {} ---@type table<integer,number|false>
---@param id integer Negative weapon ID from an impact in the audio log
---@return number|false
function motion.plumeSize(id)
	local size = motion.plumes[id] ---@type number|false|nil
	if size == nil then
		local w = WeaponDefs[-id]
		if w and w.name and w.name:find("explosiongeneric", 1, true) then
			size = math.min(96.0, 14 + (w.damageAreaOfEffect or 12) * 0.65)
		else
			size = false
		end
		motion.plumes[id] = size
	end
	return size
end

-- PIP and the audio ring can describe the same impact. Death records
-- lack a weapon ID, so match a unit explosion at the recorded position.
function motion.hasHit(store, hit)
	local row = audio.events(store, hit.frame)
	if row then
		for i = 1, row.n, 4 do
			local id = row[i]
			if id < 0 and math.abs(row[i + 1] - hit.x) < 2 and math.abs(row[i + 3] - hit.z) < 2 then
				if hit.weaponDefID == -id or (not hit.weaponDefID and motion.plumeSize(id)) then
					return true
				end
			end
		end
	end
	return false
end

function motion.smoke(x, y, z, size, t)
	y = y + size * (0.3 + 1.8 * t)
	local radius = size * (0.72 + math.sqrt(t) * 1.25)
	if isSphereInView(x, y, z, radius) then
		-- Derive the seed from the recorded position for stable backwards playback.
		gl.Color((x * 0.618034 + z * 0.317) % 1, 0, 0, 1)
		impact(x, y, z, radius, 12 + t)
		return 1
	end
	return 0
end

---@param state PipHistoryView
function motion.drawSmoke(state)
	local count = 0
	local now = math.floor(frame)
	for f = now, now - 109, -1 do
		local row = audio.events(state.store, f)
		if row then
			for i = 1, row.n, 4 do
				local size = row[i] < 0 and motion.plumeSize(row[i])
				if size then
					count = count + motion.smoke(row[i + 1], row[i + 2], row[i + 3], size, (frame - f) / 110)
					if count >= 64 then
						return count
					end
				end
			end
		end
	end
	for i = state.deathCount or 0, 1, -1 do
		local d = state.deaths[i]
		local t = (frame - d.frame) / 75
		local def = UnitDefs[d.defID] ---@type {radius:number, isFeature:boolean?}?
		if t >= 0 and t < 1 and def and not def.isFeature and not motion.hasHit(state.store, d) then
			local size = math.min(96.0, 14 + def.radius * 0.92)
			count = count + motion.smoke(d.x, getGroundHeight(d.x, d.z), d.z, size, t)
			if count >= 64 then
				break
			end
		end
	end
	return count
end

---@param state PipHistoryView
local function drawEffects(state)
	-- Bound the immediate-mode work in large battles. Only visible effects count.
	local budget = 384 - motion.drawSmoke(state) - motion.drawFire(state.store) ---@type number
	for i = state.explosionCount or 0, 1, -1 do
		local hit = state.explosions[i]
		local age = (frame - hit.frame) / 24
		local size = impactSize(hit.weaponDefID)
		local y = getGroundHeight(hit.x, hit.z) + size * (0.25 + 0.8 * age)
		if age >= 0 and age < 1 and isSphereInView(hit.x, y, hit.z, size) and not motion.hasHit(state.store, hit) then
			impact(hit.x, y, hit.z, size * (0.55 + age * 0.75), age)
			budget = budget - 1
			if budget <= 0 then
				return
			end
		end
	end
	for i = state.beamCount or 0, 1, -1 do
		local beam = state.beams[i]
		local style = motion.style(beam.weaponDefID)
		local fade = 1 - (frame - beam.frame) / 8
		if fade > 0 then
			local y = getGroundHeight(beam.ox, beam.oz) + 32
			local ty = getGroundHeight(beam.tx, beam.tz) + 10
			local dx, dz = beam.tx - beam.ox, beam.tz - beam.oz
			local radius = math.sqrt(dx * dx + dz * dz + (ty - y) ^ 2) * 0.5
			if isSphereInView((beam.tx + beam.ox) * 0.5, (ty + y) * 0.5, (beam.tz + beam.oz) * 0.5, radius) then
				gl.Color(
					style and style.colorR or 1,
					style and style.colorG or 0.2,
					style and style.colorB or 0.05,
					fade
				)
				local thickness = motion.widths[beam.weaponDefID] or 5
				streak(beam.ox, y, beam.oz, beam.tx, ty, beam.tz, thickness, -1)
				budget = budget - 1
				if budget <= 0 then
					return
				end
			end
		end
	end
	local heights, indices = motion.shotHeights(state)
	for i = 1, state.projectileCount or 0 do
		local p = state.projectiles[i]
		local n = indices and p.id and indices[p.id - 32768]
		local y, vy
		if heights and n and heights[n + 1] == p.weaponDefID then
			vy = heights[n + 3] / 64
			y = heights[n + 2] * 0.5 + vy * (frame % poseStep)
		else
			y, vy = getGroundHeight(p.x, p.z) + 16, 0
		end
		if isSphereInView(p.x, y, p.z, 42) then
			local trail = math.min(1.5, 40 / math.max(1, math.sqrt(p.dirX ^ 2 + p.dirZ ^ 2 + vy ^ 2)))
			local style = motion.style(p.weaponDefID)
			if style and style.colorR and style.colorR + style.colorG + style.colorB > 0.05 then
				gl.Color(style.colorR, style.colorG, style.colorB, p.alpha)
			else
				gl.Color(1, 0.52, 0.16, p.alpha)
			end
			streak(p.x - p.dirX * trail, y - vy * trail, p.z - p.dirZ * trail, p.x, y, p.z, 4, -2)
			if style and style.smokeTrail and budget > 1 then
				-- A short fading exhaust, reconstructed from the recorded velocity.
				gl.Color(0.62, 0.59, 0.56, p.alpha * 0.38)
				local length = trail * 3
				streak(p.x - p.dirX * length, y - vy * length, p.z - p.dirZ * length, p.x, y, p.z, 9, -4)
				budget = budget - 1
			end
			budget = budget - 1
			if budget <= 0 then
				return
			end
		end
	end
end

-- Both overlays share the recorded origin and the frozen terrain height.
-- TexCoord0 holds dimensions and offsets, TexCoord1 the unit's world position.
local statusShader ---@type integer?
local sphereList ---@type integer?
local function latitude(a, b)
	for i = 0, 64 do
		local lon = math.pi * i / 32
		local x, z = math.cos(lon), math.sin(lon)
		gl.Vertex(x * math.cos(a), math.sin(a), z * math.cos(a))
		gl.Vertex(x * math.cos(b), math.sin(b), z * math.cos(b))
	end
end

local function sphere()
	for i = -16, 15 do
		gl.BeginEnd(GL.QUAD_STRIP, latitude, math.pi * i / 32, math.pi * (i + 1) / 32)
	end
end

local function createStatusShader()
	statusShader = gl.CreateShader({
		vertex = [[
			#version 150 compatibility
			uniform sampler2D terrain;
			out vec3 normal, toEye;
			out vec2 uv;
			out vec4 data, glyph;
			void main() {
				vec4 origin = gl_MultiTexCoord1;
				if (origin.w > 0.0) {
					vec2 texel = (origin.xz / 8.0 + 0.5) / vec2(textureSize(terrain, 0));
					origin.y = textureLod(terrain, texel, 0.0).r;
				}
				vec4 size = gl_MultiTexCoord0;
				origin.y += size.z;
				vec4 eye = gl_ModelViewMatrix * vec4(origin.xyz, 1.0);
				data = gl_Color;
				glyph = gl_MultiTexCoord2;
				uv = gl_Vertex.xy;
				normal = mat3(gl_ModelViewMatrix) * gl_Vertex.xyz;
				if (size.y == 0.0) {
					eye.xyz += normal * size.x;
				} else {
					// Leave room to the left for two digits, the suffix and the type icon.
					float pad = glyph.x > 0.0 ? 3.6 * size.y : 0.0;
					uv.x = mix(-2.0 * size.x - pad, 0.0, 0.5 + 0.5 * uv.x);
					eye.xy += vec2(size.x + uv.x, uv.y * size.y + size.w);
					uv.x = (uv.x + 2.0 * size.x) / size.y;
					glyph.w = 2.0 * size.x / size.y;
				}
				toEye = -eye.xyz;
				gl_Position = gl_ProjectionMatrix * eye;
			}
		]],
		fragment = [[
			#version 150 compatibility
			in vec3 normal, toEye;
			in vec2 uv;
			in vec4 data, glyph;
			uniform sampler2D healthbartexture;
			uniform int hasAtlas;
			out vec4 color;

			// Same 16x16 atlas and glyph spacing as HealthbarsGL4.geom, with historical inputs.
			vec4 tile(vec2 cell, vec2 coord) {
				vec2 p = (cell + clamp(coord, 0.01, 0.99)) / 16.0;
				return texture(healthbartexture, vec2(p.x, 1.0 - p.y));
			}
			void main() {
				float level = data.r;
				if (data.b > 0.5) {
					// Translucent shell. Leave the centre clear when shields overlap.
					float edge = 1.0 - clamp(abs(dot(normalize(normal), normalize(toEye))), 0.0, 1.0);
					float grain = fract(52.982 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
					float alpha = 0.016 + 0.12 * edge * edge + 0.22 * pow(edge, 12.0);
					vec3 tint = mix(vec3(1.0, 0.53, 0.26), vec3(0.80, 0.94, 1.0), smoothstep(0.0, 0.38, level));
					color = vec4(tint, alpha * (0.74 + 0.52 * grain) * data.a);
					return;
				}
				bool hp = data.g < 0.125;
				bool emp = !hp && data.g < 0.375;
				bool build = !hp && !emp && data.g < 0.625;
				bool stun = data.g > 0.625 && data.g < 0.875;
				float row = hp ? 1.0 : (emp ? 9.0 : (build ? 15.0 : (stun ? 13.0 : 5.0)));
				if (uv.x < 0.0) {
					float x = -uv.x;
					if (!hp && x < 1.0) {
						color = tile(vec2(1.0, row), vec2(1.0 - x, uv.y));
					} else {
						x -= hp ? 0.0 : 1.0;
						float value = stun ? glyph.y : min(99.0, floor(level * 100.0 + 0.5));
						float digit = stun ? 14.0 : 11.0;
						if (x > 1.55) {
							if (value < 10.0 || x > 2.5) discard;
							digit = floor(value / 10.0);
							x -= 1.5;
						} else if (x > 0.85) {
							digit = mod(value, 10.0);
							x -= 0.8;
						}
						color = tile(vec2(0.0, digit), vec2(1.0 - x, uv.y));
					}
					color.a *= glyph.x;
					return;
				}
				vec2 edge = min(uv, vec2(glyph.w, 1.0) - uv);
				float corner = 0.18;
				if (edge.x + edge.y < corner) discard;
				float shade = mix(0.25, 0.1, uv.y) + (stun ? glyph.z : 0.0);
				color = vec4(vec3(shade), 0.8 * data.a);
				if (min(edge.x, edge.y) < corner || edge.x + edge.y < 2.6 * corner) return;
				vec2 p = (uv - corner) / (vec2(glyph.w, 1.0) - 2.0 * corner);
				if (p.x > level) return;
				if (!hp && hasAtlas == 1) {
					color = tile(vec2(3.0 + 9.0 * p.x, row), vec2(0.0, p.y));
					color.a *= data.a;
				} else {
					vec3 rgb = vec3(1.0 - level, level, 0.0) / max(level, 1.0 - level);
					if (build) rgb = vec3(1.0, 0.86, 0.05);
					else if (stun || emp) rgb = vec3(0.55, 0.6, 1.0);
					else if (!hp) rgb = vec3(0.13, 0.99, 0.84);
					color = vec4(rgb * (0.5 + 0.5 * p.y), data.a);
				}
			}
		]],
		uniformInt = { terrain = 4, healthbartexture = 0 },
	})
	if not statusShader or statusShader == 0 then
		Spring.Echo(gl.GetShaderLog())
		statusShader = nil
	else
		uniforms.hasAtlas = gl.GetUniformLocation(statusShader, "hasAtlas")
	end
end

local function createShader()
	shader = gl.CreateShader({
		vertex = [[
			#version 150 compatibility
			uniform mat4 viewInv;
			uniform vec4 lightGrid; // center on y=0, inverse span, world units per texel
			out vec3 world;
			uniform vec4 origin; // model base and height
			out vec3 relative;
			out float modelHeight;
			uniform vec3 sun;
			uniform float shadowPass;
			uniform sampler2D terrain;
			uniform float anchor;
			out vec2 uv;
			out vec3 normal, tangent, toEye;
			out float occlusion, terrainShade;
			uniform float hasTerrain;

			float ground(vec2 pos) {
				vec2 size = vec2(textureSize(terrain, 0));
				return textureLod(terrain, (pos / 8.0 + 0.5) / size, 0.0).r;
			}

			void main() {
				uv = gl_MultiTexCoord0.xy;
				if (shadowPass < 0.0) {
					gl_Position = gl_Vertex;
					return;
				}
				vec4 eye = gl_ModelViewMatrix * gl_Vertex;
				// Pin ground units to the same surface used for the cached depth.
				float offset = 0.0;
				if (anchor > 0.0) {
					offset = ground(origin.xz) - origin.y;
					eye.xyz += transpose(mat3(viewInv)) * vec3(0.0, offset, 0.0);
				}
				world = (viewInv * eye).xyz;
				if (shadowPass > 0.0) {
					vec2 projected = world.xz - world.y * sun.xz / max(sun.y, 0.1);
					gl_Position = vec4((projected - lightGrid.xy) * (2.0 * lightGrid.z), 0.5, 1.0);
					return;
				}
				relative = world - origin.xyz;
				relative.y -= offset;
				terrainShade = 0.0;
				if (hasTerrain > 0.0) {
					vec2 texel = (world.xz / 8.0 + 0.5) / vec2(textureSize(terrain, 0));
					vec2 field = textureLod(terrain, texel, 0.0).rg;
					terrainShade = field.g * (1.0 - smoothstep(40.0, 180.0, world.y - field.r));
				}
				modelHeight = max(origin.w, 1.0);
				mat3 toWorld = mat3(viewInv) * gl_NormalMatrix;
				normal = toWorld * gl_Normal;
				tangent = toWorld * gl_MultiTexCoord5.xyz;
				toEye = mat3(viewInv) * -eye.xyz;
				// BAR stores vertex ambient occlusion in the low bits of the U coordinate.
				occlusion = clamp(fract(uv.x * 16384.0), 0.1, 1.0);
				gl_Position = gl_ProjectionMatrix * eye;
			}
		]],
		fragment = [[
			#version 150 compatibility
			uniform sampler2D diffuse, material, normalMap, mask, terrain, sceneDepth;
			uniform mat4 shadowInverseVP;
			uniform int clip01;
			uniform vec4 lightGrid;
			in vec3 world;
			uniform float hasTerrain;
			uniform samplerCube environment;
			uniform vec4 team; // w is 1 for units, 0 for scenery and -1 for rocks
			uniform vec3 sun, ambient, sunlight, specular;
			uniform vec4 tonemap; // BAR's curve coefficients A to D
			uniform vec4 grade; // curve coefficient E, environment ambient, sun and exposure multipliers
			uniform float shadowPass, hasNormal, selfShadow, modelGamma;
			in vec2 uv;
			in vec3 normal, tangent, toEye;
			in float occlusion, terrainShade;
			out vec4 color;
			uniform vec4 origin;

			// Snowtarn's Ultra material ideas, adapted to BAR's model textures and reflection cube.
			// https://github.com/snowtarn/bar-web/tree/8ceb8ab/renderer/ts/webgl2/src/shaders
			uniform sampler2D mapPicture;
			uniform vec2 mapScale;
			uniform float paralysis;
			uniform vec4 condition; // construction, health, recent hit, stable paint seed
			uniform float gameFrame;
			uniform vec4 bursts[4]; // world position and inverse squared range
			uniform int burstCount;
			in vec3 relative;
			in float modelHeight;

			float hash(vec2 p) {
				vec3 q = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
				q += dot(q, q.yzx + 33.33);
				return fract((q.x + q.y) * q.z);
			}

			float patches(vec2 p) {
				vec2 cell = floor(p);
				vec2 f = smoothstep(vec2(0.0), vec2(1.0), fract(p));
				return mix(mix(hash(cell), hash(cell + vec2(1, 0)), f.x),
					mix(hash(cell + vec2(0, 1)), hash(cell + vec2(1, 1)), f.x), f.y);
			}

			// Keep the pattern attached to the paint when the unit moves or the viewer seeks.
			void weather(inout vec3 base, inout vec3 surface, float painted, vec3 soil, float nearby) {
				vec2 p = uv * 145.0 + condition.w * vec2(53.0, 31.0);
				float grain = patches(p * 4.7);
				float dirt = 0.7 * patches(p) + 0.3 * grain;
				float exposed = 1.0 - 0.85 * painted;
				float dust = exp(-max(relative.y, 0.0) / 8.0) * dirt * exposed;
				base *= 1.0 + exposed * ((condition.w - 0.5) * 0.17 + (grain - 0.5) * 0.13) * nearby;
				base = mix(base, soil, dust * nearby * 0.3);
				// A partly built unit normally gains health as it is assembled.
				float damage = max(0.0, condition.x - condition.y);
				float burnt = smoothstep(0.86, 1.18, dirt + damage * 0.78) * min(1.0, damage * 4.0);
				burnt *= nearby * (1.0 - 0.50 * painted);
				base = mix(base, base * vec3(0.43, 0.32, 0.26), burnt);
				surface.rg *= 1.0 - burnt;
				surface.b = mix(surface.b, 0.96, burnt);
			}

			vec3 reflection(vec3 dir, float lod) {
				vec3 rgb = texture(environment, dir, lod).rgb;
				if (modelGamma != 1.0) rgb = pow(rgb, vec3(modelGamma));
				return rgb * (1.0 + 0.4 * smoothstep(0.55, 1.0, dot(rgb, vec3(0.2126, 0.7152, 0.0722))));
			}

			// Compare each sample before filtering so high casters cannot bleed into gaps.
			float blocked(vec3 pos, float bias) {
				if (lightGrid.z == 0.0) return 0.0;
				vec2 projected = pos.xz - pos.y * sun.xz / max(sun.y, 0.1);
				vec2 st = (projected - lightGrid.xy) * lightGrid.z + 0.5;
				vec2 size = vec2(textureSize(mask, 0));
				vec2 p = st * size - 0.5;
				ivec2 base = ivec2(floor(p));
				if (any(lessThan(base, ivec2(0))) || any(greaterThanEqual(base + 1, ivec2(size)))) return 0.0;
				vec4 heights = vec4(texelFetch(mask, base, 0).r,
					texelFetch(mask, base + ivec2(1, 0), 0).r,
					texelFetch(mask, base + ivec2(0, 1), 0).r,
					texelFetch(mask, base + ivec2(1, 1), 0).r);
				vec4 shade = step(vec4(max(0.0, pos.y) + bias), heights);
				vec2 f = fract(p);
				float coverage = mix(mix(shade.x, shade.y, f.x), mix(shade.z, shade.w, f.x), f.y);
				// Shallow camera angles can see beyond the fitted light volume.
				vec2 edge = abs(st - 0.5);
				return coverage * (1.0 - smoothstep(0.46, 0.5, max(edge.x, edge.y)));
			}

			// The lighting model, filmic curve and final gain of BAR's own unit material (cus_gl4).
			vec3 illuminate(vec3 base, vec3 surface, vec3 n, vec3 eye, float ao) {
				float metal = clamp(surface.g, 0.0, 1.0);
				float rough = clamp(surface.b, 0.04, 1.0);
				float rough2 = rough * rough;
				float rough4 = rough2 * rough2;
				vec3 h = normalize(eye + sun);
				float facing = dot(n, sun);
				float nDotL = clamp(facing, 0.0, 1.0);
				float nDotV = clamp(dot(n, eye), 0.001, 1.0);
				float nDotH = clamp(dot(n, h), 0.0, 1.0);
				float fresnel = pow(1.0 - clamp(dot(eye, h), 0.0, 1.0), 5.0);
				vec3 f0 = mix(vec3(0.04), base, metal);
				vec3 f90 = vec3(clamp(max(f0.r, max(f0.g, f0.b)) * 50.0, 0.0, 1.0));
				// Karis' analytic fit stands in for the BRDF lookup texture.
				vec4 fit = rough * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
				vec2 brdf = vec2(-1.04, 1.04) * (min(fit.x * fit.x, exp2(-9.28 * nDotV)) * fit.x + fit.y) + fit.zw;
				vec3 compensation = clamp(1.0 + f0 * (1.0 / max(brdf.x, 0.001) - 1.0), vec3(1.0), vec3(2.0));

				vec3 f = f0 + (f90 - f0) * fresnel;
				float ggx = nDotL * (nDotV * (1.0 - rough2) + rough2) + nDotV * (nDotL * (1.0 - rough2) + rough2);
				float d = (nDotH * rough4 - nDotH) * nDotH + 1.0;
				vec3 shine = f * (ggx > 0.0 ? 0.5 / ggx : 0.0) * (rough4 / (d * d)) * compensation;
				const vec3 luma = vec3(0.2126, 0.7152, 0.0722);
				vec3 lamp = dot(specular, luma) > dot(sunlight, luma) ? specular : sunlight;
				// Allow for half-float rounding at high elevations and for sloped faces.
				float bias = max(0.35, world.y * 0.0005) + lightGrid.w * (1.0 - nDotL);
				// Direct light is blocked once, even under both a ridge and a building.
				// Ambient reflections and emissive panels remain visible in the shade.
				float visible = min(1.0 - blocked(world, bias), smoothstep(0.0, 0.35, facing));
				float lightSide = min(1.0 - terrainShade, mix(1.0, visible, selfShadow));
				vec3 lit = lamp * grade.z * ((1.0 - f) * (1.0 - metal) * base + shine) * nDotL * lightSide;

				f = f0 + (max(f90 - vec3(rough), f0) - f0) * fresnel;
				float blurred = log2(float(textureSize(environment, 0).x));
				vec3 dir = mix(reflect(-eye, n), n, rough4);
				// Use BAR's screen-relative mip bias. Retain a little indirect light
				// on rough surfaces to approximate the missing post-processing pass.
				vec3 mirror = reflection(dir, max(blurred - 4.0, 0.0) * rough) * (1.0 - rough * 0.88);
				lit += (1.0 - f) * (1.0 - metal) * ambient * (1.0 - grade.y * 0.25) * base * ao;
				lit += mirror * (f0 * brdf.x + f90 * brdf.y) * ao * compensation;
				lit = (lit + surface.r * base) * grade.w;
				vec3 mapped = lit * (tonemap.x * lit + tonemap.y) / (lit * (tonemap.z * lit + tonemap.w) + grade.x);
				return 1.5 * (modelGamma == 1.0 ? mapped : pow(mapped, vec3(1.0 / modelGamma)));
			}

			// BAR cus_gl4 construction bands. Use the viewed frame for both the grid and pulse.
			vec3 nanoframe(vec3 lit, vec3 n) {
				float h = clamp(relative.y / modelHeight, 0.0, 1.0);
				float progress = clamp(condition.x, 0.0, 1.0);
				float fade = smoothstep(0.0, 0.05, 1.0 - progress);
				float pulse = 0.5 + 0.5 * sin(gameFrame * 0.15);
				vec3 energy = team.rgb * (1.0 + 0.78 * pulse);
				vec4 levels = pow(vec4(progress), vec4(3.0, 1.5, 0.7, 0.35));
				float noise = patches(relative.xz * 0.08 + gameFrame * 0.005);
				levels = mix(levels, vec4(noise), 0.05 * fade);
				float bands = dot(max(vec4(0.0), 1.0 - 100.0 * abs(levels - h)), vec4(1.0));
				vec3 world = origin.xyz + relative;
				vec3 pixel = max(fwidth(world), vec3(0.001));
				vec3 cell = abs(fract(world / 8.0 + 0.5) - 0.5) * 8.0 / pixel;
				float wire = max(0.0, 1.0 - min(cell.x, min(cell.y, cell.z)));
				wire *= smoothstep(-0.5, 1.0, 1.0 / dot(pixel, vec3(1.0))) * fade;
				if (h > levels.w) {
					lit = energy * (0.5 + 0.7 * smoothstep(-1.0, 1.0, dot(normalize(normal), sun)));
				} else if (h > levels.z) {
					lit = energy * max(0.3, dot(n, sun));
				} else if (h > levels.y) {
					lit = mix(lit, energy, smoothstep(levels.y, levels.z, h));
				}
				return mix(lit, energy, wire) + bands * fade + energy * wire * pulse + 0.08 * energy * fade;
			}

			void main() {
				if (shadowPass < 0.0) {
					float depth = texture(sceneDepth, uv).r;
					if (depth >= 1.0) discard;
					float z = clip01 == 1 ? depth : depth * 2.0 - 1.0;
					vec4 projected = shadowInverseVP * vec4(uv * 2.0 - 1.0, z, 1.0);
					vec3 pos = projected.xyz / projected.w;
					float coverage = blocked(pos, max(0.5, pos.y * 0.0005));
					if (hasTerrain > 0.0 && coverage > 0.0) {
						vec2 st = (pos.xz / 8.0 + 0.5) / vec2(textureSize(terrain, 0));
						coverage *= 1.0 - smoothstep(0.0, 0.45, textureLod(terrain, st, 0.0).g);
					}
					color = vec4(0.02, 0.025, 0.04, -shadowPass * coverage);
					return;
				}
				vec4 extra = texture(material, uv, -0.5);
				if (extra.a < 0.5) discard;
				if (shadowPass > 0.0) {
					color = vec4(world.y);
					return;
				}

				vec3 n = normalize(normal);
				if (hasNormal > 0.0 && dot(tangent, tangent) > 0.01) {
					vec3 t = normalize(tangent);
					vec3 detail = texture(normalMap, uv).rgb * 2.0 - 1.0;
					n = normalize(mat3(t, cross(n, t), n) * detail);
				}

				vec4 texel = texture(diffuse, uv, -0.5);
				float painted = texel.a * max(team.a, 0.0);
				if (team.a > 1.5) {
					vec3 preview = mix(texel.rgb, team.rgb, texel.a);
					float rim = pow(1.0 - abs(dot(n,normalize(toEye))),2.0);
					color = vec4(mix(preview, team.rgb, 0.42) + rim*0.42,0.08 + rim*0.08);
					return;
				}
				vec3 base = mix(texel.rgb, team.rgb, painted);
				if (modelGamma != 1.0) base = pow(base, vec3(modelGamma));
				vec3 eye = normalize(toEye);
				float nearby = 1.0 - smoothstep(900.0, 3500.0, length(toEye));
				vec3 soil = vec3(0.33, 0.30, 0.26);
				// Rock textures use legacy material channels, not unit emission and metalness.
				vec3 surface = team.w < 0.0 ? vec3(0.0, 0.2, 0.6) : extra.rgb;
				if (team.a > 0.0 && nearby > 0.0) {
					if (mapScale.x > 0.0) soil = textureLod(mapPicture, origin.xz * mapScale, 2.0).rgb;
					weather(base, surface, painted, soil, nearby);
				}
				// Scenery has no vertex AO encoded in its UVs.
				float ao = mix(1.0, occlusion, max(team.a, 0.0));
				vec3 rgb = illuminate(base, surface, n, eye, ao);
				if (team.w < 0.0) {
					// Preserve the map's ore colour while keeping the shaded facets dark.
					float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
					rgb = mix(rgb, vec3(luma), 0.15) * (0.24 + 0.67 * max(0.0, dot(n, sun)));
				}
				if (team.a > 0.0) {
					if (condition.x < 1.0) rgb = nanoframe(rgb, n);
					// Approximate BAR's EMP overlay from the recorded charge and stun flag.
					if (paralysis != 0.0) {
						bool stunned = paralysis < 0.0;
						float power = stunned ? 1.0 : min(1.0, paralysis * paralysis);
						vec2 p = (relative.xz + relative.y * vec2(0.45, 0.82)) * 0.074;
						float time = gameFrame * (stunned ? 0.052 : 0.012);
						float noise = 0.72 * patches(p + time) + 0.28 * patches(p * 2.5 - time);
						float arc = pow(max(0.0, 1.0 - abs(noise - 0.5) * 4.0), stunned ? 4.8 : 12.8);
						if (stunned) rgb = mix(rgb, vec3(0.49, 0.43, 0.94), 0.35);
						rgb += power * arc * vec3(0.68, 0.75, 1.0);
					}
					rgb += vec3(1.0, 0.49, 0.21) * condition.z * 0.52;
				}
				for (int i = 0; i < burstCount; ++i) {
					vec3 ray = bursts[i].xyz - (origin.xyz + relative);
					float dist2 = max(dot(ray, ray), 0.01);
					float falloff = max(0.0, 1.0 - dist2 * bursts[i].w);
					float facing = max(dot(n, ray) * inversesqrt(dist2), 0.0);
					rgb += vec3(1.0, 0.46, 0.13) * (0.3 + base) * facing * falloff * falloff;
				}
				color = vec4(min(rgb, vec3(1.0)), 1.0);
			}
		]],
		uniformInt = {
			diffuse = 0,
			material = 1,
			normalMap = 2,
			mask = 3,
			terrain = 4,
			environment = 5,
			mapPicture = 6,
			sceneDepth = 7,
			clip01 = Platform and Platform.glSupportClipSpaceControl and 1 or 0,
		},
	})
	if not shader or shader == 0 then
		Spring.Echo(gl.GetShaderLog())
		shader = nil
		return false
	end
	createEffectShader()
	createStatusShader()
	for i = 1, 4 do
		burstLocations[i] = gl.GetUniformLocation(shader, "bursts[" .. (i - 1) .. "]")
	end
	for _, name in ipairs({
		"origin",
		"paralysis",
		"condition",
		"mapScale",
		"gameFrame",
		"burstCount",
		"viewInv",
		"shadowInverseVP",
		"lightGrid",
		"sun",
		"ambient",
		"sunlight",
		"specular",
		"team",
		"tonemap",
		"grade",
		"modelGamma",
		"selfShadow",
		"hasNormal",
		"hasTerrain",
		"shadowPass",
		"anchor",
	}) do
		uniforms[name] = gl.GetUniformLocation(shader, name)
	end
	return true
end

local function available()
	if not fullView() then
		return nil, "vision"
	end
	local store = WG.pipHistoryStore
	if not store or not store.GetRange or not store.Want then
		return nil, "history"
	end
	local owner = store.feeder and WG["pip" .. store.feeder]
	if owner and owner.getHistoryEnabled and not owner.getHistoryEnabled() then
		return nil, "history"
	end
	local startFrame, endFrame = store:GetRange()
	if not startFrame or not endFrame or endFrame <= startFrame then
		return nil, "wait"
	end
	return store, nil, startFrame, endFrame
end

-- PIP supplies the timeline and positions. Keep a separate, bounded ring of
-- model-space poses, independent of whether the rewind panel is open.
local poseSlots = math.ceil(300 * fps / poseStep)
local maxUnits, maxPieces, maxLists = 112, 1152, 6144
local poseStore ---@type PipHistoryStore?
local lastSample = -1
---@class (private) RewindCandidate
---@field id UnitID
---@field defID integer
---@field distance number

local builders, switchable, empWatch = {}, {}, {}
local generators = {} ---@type table<integer, integer>
local candidates = {} ---@type RewindCandidate[]
local samples, births = {}, {}
local models, listCount = {}, 0
local getPieceMatrix = Spring.GetUnitPieceMatrix
local packPose = VFS.PackS16
local unpackPose = VFS.UnpackS16 ---@type fun(data: string, start: integer, count: integer): number[]

-- Track the expensive part of the history without walking the ring or forcing a GC.
-- Charge for hash entries and string headers even when Lua interns repeated poses.
local detail =
	{ earlier = {}, values = {}, bytes = 0.0, coarse = 0.0, sparse = 0.0, level = 0, decoded = {}, streams = {} }

function detail.remove(slot)
	local old = samples[slot]
	if old then
		detail.bytes = detail.bytes - old.cost
		samples[slot] = nil
	end
end

function detail.step(f)
	if tab.cached() then
		return poseStep
	end
	if f < detail.sparse then
		return fps
	elseif f < detail.coarse then
		return motion.step
	end
	return poseStep
end

-- Bound catch-up work when another widget suddenly needs memory. Both edges
-- advance on whole seconds, so interpolation always has a shared endpoint.
function detail.thin(edge, limit, step)
	local stop = math.min(edge + 3 * fps, limit - limit % fps)
	for f = edge, stop - poseStep, poseStep do
		local slot = (f / poseStep) % poseSlots
		local tick = samples[slot]
		if tick and tick.frame == f then
			if f % step ~= 0 then
				detail.remove(slot)
			elseif tick.vitals or tick.shots then
				-- PIP takes over health and projectile paths in coarse playback.
				local size = (tick.vitals and 32 + #tick.vitals or 0) + (tick.shots and 32 + #tick.shots or 0)
				tick.vitals, tick.shots = nil, nil
				tick.cost, detail.bytes = tick.cost - size, detail.bytes - size
			end
		end
	end
	return math.max(edge, stop)
end

function detail.manage(f)
	-- Once a tick is durable its 2 Hz poses can replace older full-rate
	-- poses. Keep a ten-second margin for effects and interpolation.
	local disk = detail.disk
	if disk and not disk.broken and disk.file and f >= 60 * fps and disk.last >= f - 60 * fps then
		local expired = f - 60 * fps
		local slot = (expired / poseStep) % poseSlots
		if samples[slot] and samples[slot].frame == expired then
			detail.remove(slot)
		end
	end
	local oldest = f - poseStep * poseSlots
	oldest = oldest - oldest % fps
	detail.coarse = math.max(detail.coarse, oldest)
	detail.sparse = math.max(detail.sparse, oldest)
	if f % fps == 0 then
		-- Recoil reports KiB across all Lua states in the third return value.
		local shared = 0 ---@type number
		if Spring.GetLuaMemUsage then
			local _, _, allocated = Spring.GetLuaMemUsage()
			shared = (allocated or 0) / 1024
		end
		local mib = detail.bytes / 1048576
		if shared >= 1280 or mib >= 144 then
			detail.level = 2
		elseif shared >= 1080 or mib >= 96 then
			detail.level = 1
		elseif shared < 1000 and mib < 80 then
			detail.level = 0
		end
	end
	if detail.level > 0 then
		local critical = detail.level == 2
		detail.coarse = detail.thin(detail.coarse, f - (critical and 20 or 90) * fps, motion.step)
		detail.sparse = detail.thin(detail.sparse, math.min(detail.coarse, f - (critical and 60 or 210) * fps), fps)
	end
end

local function clearPoses()
	samples, candidates, births, generators = {}, {}, {}, {}
	builders, switchable, empWatch = {}, {}, {}
	poseStore, lastSample = nil, -1
	detail.lastPacked, detail.data, detail.indices, detail.earlier = nil, nil, nil, {}
	detail.shotCache = {}
	detail.bytes, detail.coarse, detail.sparse, detail.level, detail.decoded = 0, 0, 0, 0, {}
	motion.from, motion.to = { heading = {}, aim = {}, plane = {} }, { heading = {}, aim = {}, plane = {} }
	motion.ticks, motion.anchors = {}, {}
	motion.pending, motion.occupied = nil, nil
end

local function deletePieces(lists)
	for i = 1, #lists do
		if lists[i] then
			gl.DeleteList(lists[i])
		end
	end
end

-- The piece a unit script turns towards its target. Compiled scripts ship with their source.
local function aimPieceName(defID, names)
	local known = {}
	for i = 1, #names do
		known[names[i]:lower()] = true
	end
	local script = UnitDefs[defID].scriptName
	local source = script and VFS.LoadFile and VFS.LoadFile("scripts/" .. script:gsub("%.%w+$", "") .. ".bos")
	if type(source) == "string" then
		for name in source:lower():gmatch("turn%s+([%w_]+)%s+to%s+y%-axis%s+heading") do
			if known[name] then
				return name
			end
		end
	end
	for _, name in ipairs(motion.pieceNames) do
		if known[name] then
			return name
		end
	end
end

-- gl.UnitPiece requires a live unit. Compile the untransformed mesh once per
-- unit definition so even the last destroyed instance can still be replayed.
local function cacheModel(id, defID)
	local names = Spring.GetUnitPieceList(id)
	if not names then
		return
	end
	local aimName = aimPieceName(defID, names)
	local def = UnitDefs[defID] ---@type RewindUnitDef
	local pieces, lists, parents, slots = {}, {}, {}, {}
	local drawn = 0
	for i = 1, #names do
		local info = Spring.GetUnitPieceInfo(id, i) ---@type {isEmpty: boolean?, empty: boolean?, parent: string?}?
		if not info then
			return
		end
		local name = names[i]:lower()
		parents[name] = info.parent and info.parent:lower()
		-- COB hides the baked awards by default. Piece matrices have no visibility bit.
		local award = motion.params(def).iscommander
			and (name == "crown" or name == "medalgold" or name == "medalsilver" or name == "medalbronze")
		local empty = info.isEmpty or info.empty or award
		-- An empty aiming pivot is still recorded: the pieces it carries turn around it.
		if not empty or name == aimName then
			pieces[#pieces + 1] = i
			slots[name] = #pieces
			lists[#pieces] = false
			if not empty then
				lists[#pieces] = 0
				drawn = drawn + 1
			end
		end
	end
	if drawn == 0 or drawn + listCount > maxLists then
		models[defID] = false
		return
	end
	for i = 1, #pieces do
		if lists[i] then
			local list = gl.CreateList(gl.UnitPiece, id, pieces[i])
			if not list or list == 0 then
				lists[i] = false
				deletePieces(lists)
				models[defID] = false
				return
			end
			lists[i] = list
		end
	end
	listCount = listCount + drawn
	local model = { pieces = pieces, lists = lists, buffer = {}, mobile = def.speed > 0 and not def.isBuilding }
	if (def.windGenerator or 0) > 0 then
		model.rotor = slots.blades or slots.fan
		model.vertical = def.name == "legwin"
		model.cradle = slots.cradle or slots.turbine
		model.reverse = slots.blades ~= nil
		if model.rotor and model.cradle and not model.vertical then
			model.aim = { root = model.cradle, members = { model.cradle, model.rotor } }
		end
	elseif motion.params(def).solar and slots.fan and slots.d1 then
		model.fan, model.door = slots.fan, slots.d1
	end
	local root = aimName and slots[aimName]
	if root then
		model.aim = { root = root, members = {} }
		for name, slot in pairs(slots) do
			local ancestor = name
			while ancestor and ancestor ~= aimName do
				ancestor = parents[ancestor]
			end
			if ancestor then
				table.insert(model.aim.members, slot)
			end
		end
	end
	models[defID] = model
	return model
end

function motion.quaternion(a, d, g, b, e, h, c, f, j, s)
	local x, y, z, w
	if a + e + j > 0 then
		x, y, z, w = h - f, c - g, d - b, s + a + e + j
	elseif a > e and a > j then
		x, y, z, w = s + a - e - j, b + d, c + g, h - f
	elseif e > j then
		x, y, z, w = b + d, s - a + e - j, f + h, c - g
	else
		x, y, z, w = c + g, f + h, s - a - e + j, d - b
	end
	if s == 0 then
		x, y, z, w = 0, 0, 0, 1
	end
	local inv = 32767 / math.sqrt(x * x + y * y + z * z + w * w)
	return x * inv, y * inv, z * inv, w * inv
end

-- Recoil returns column-major matrices with the parent transform applied.
-- Pack each piece in 16 bytes: translation in 1/64 elmo, uniform scale
-- in 1/4096 and a normalized quaternion. Skip outliers instead of wrapping.
local function recordPose(id, defID, model)
	local heading = Spring.GetUnitHeading(id)
	if not heading then
		return
	end
	local buf = model.buffer
	buf[1], buf[2], buf[3] = defID, births[id] or 0, heading
	local ux, _, uz = Spring.GetUnitPosition(id)
	if not ux then
		return
	end
	local nx, _, nz = Spring.GetGroundNormal(ux, uz)
	buf[4], buf[5] = nx * 32767, nz * 32767
	local n = 5
	for i = 1, #model.pieces do
		local a, d, g, _, b, e, h, _, c, f, j, _, tx, ty, tz = getPieceMatrix(id, model.pieces[i])
		if not a then
			return
		end
		local s = math.sqrt(a * a + d * d + g * g)
		if math.max(math.abs(tx), math.abs(ty), math.abs(tz)) >= 512 or s >= 8 then
			return
		end
		buf[n + 1], buf[n + 2], buf[n + 3], buf[n + 4] = tx * 64, ty * 64, tz * 64, s * 4096
		buf[n + 5], buf[n + 6], buf[n + 7], buf[n + 8] = motion.quaternion(a, d, g, b, e, h, c, f, j, s)
		n = n + 8
	end
	-- The PIP predictor can miss a sudden turn by several elmos. Piggyback
	-- two half-elmo coordinates on mobile poses using the position already read.
	if model.mobile then
		if ux >= 0 and uz >= 0 and ux < 32767.75 and uz < 32767.75 then
			buf[n + 1], buf[n + 2] = math.floor(ux * 2 + 0.5) - 32768, math.floor(uz * 2 + 0.5) - 32768
		else
			buf[n + 1], buf[n + 2] = nil, nil
		end
	end
	return packPose(buf)
end

local function closer(a, b)
	return a.distance < b.distance or (a.distance == b.distance and a.id < b.id)
end

function motion.hasDoors(def)
	return motion.params(def).solar
		or def.isFactory
		or def.onOffable
		or (def.isBuilding and (def.armoredMultiple or 1) < 1)
end

-- PIP normally rounds health and build progress to 16 levels. Refine a
-- bounded subset, prioritizing construction. At most 1 KiB per pose tick.
function detail.recordVitals(tick, store)
	if not (packPose and unpackPose and store.tBld and store.tHp and store.opts and store.opts.hpStates) then
		return
	end
	local top = store.opts.hpStates - 1
	local values, n = detail.values, 0
	for pass = 1, 2 do
		local levels = pass == 1 and store.tBld or store.tHp
		for id, level in pairs(levels) do
			if level < top and id < 32768 and (pass == 1 or (store.tBld[id] or top) == top) then
				local defID = store.tDef[id]
				if defID and Spring.GetUnitDefID(id) == defID then
					local hp, maximum, _, _, progress = Spring.GetUnitHealth(id)
					if hp and maximum and maximum > 0 and progress then
						values[n + 1], values[n + 2] = id, defID
						values[n + 3] = math.floor(math.max(0, math.min(1, hp / maximum)) * 32767 + 0.5)
						values[n + 4] = math.floor(math.max(0, math.min(1, progress)) * 32767 + 0.5)
						n = n + 4
						if n >= 512 then
							break
						end
					end
				end
			end
		end
		if n >= 512 then
			break
		end
	end
	if n > 0 then
		tick.vitals = motion.pack(values, n)
		tick.cost = tick.cost + 32 + #tick.vitals
	end
end

---@return table?, table?
function detail.readGroups(packed, cache)
	if packed then
		if packed ~= cache.lastPacked then
			local data = unpackPose(packed, 1, -1)
			local indices = {}
			for i = 1, #data, 4 do
				indices[data[i]] = i
			end
			cache.lastPacked, cache.data, cache.indices = packed, data, indices
		end
		return cache.data, cache.indices
	end
end

-- Reuse the feeder's list instead of scanning the whole game every sample.
-- In big battles prefer ground units and emplacements near the camera.
local function selectUnits(store)
	local _, focus = Spring.TraceScreenRay(math.floor(width / 2), math.floor(height / 2), true)
	local cx, _, cz = Spring.GetCameraPosition()
	if type(focus) == "table" then
		cx, cz = focus[1], focus[3]
	end
	local count = 0
	-- Each tick retains this ID-to-definition mapping until the next scan.
	generators, builders, switchable = {}, {}, {}
	motion.turbines = {}
	local xs, zs = store.tPrevX or store.tX, store.tPrevZ or store.tZ
	for i = 1, store.liveCount do
		local id = store.liveList[i]
		local defID = store.tDef[id]
		local def = UnitDefs[defID] ---@type RewindUnitDef?
		local x, z = xs[id], zs[id]
		if def and motion.params(def).shield_radius then
			generators[id] = defID
		end
		if def and (def.buildSpeed or 0) > 0 then
			builders[id] = defID
		end
		if not poseStore and Spring.GetUnitHealth then
			local _, _, damage = Spring.GetUnitHealth(id)
			if damage and damage > 0 then
				empWatch[id] = defID
			end
		end
		if def and (def.windGenerator or 0) <= 0 and motion.hasDoors(def) then
			switchable[id] = defID
		end
		if def and (def.windGenerator or 0) > 0 then
			local model = models[defID] ---@type {rest:string?}|false|nil
			if model == nil or (model and not model.rest) then
				motion.turbines[defID] = id
			end
		elseif x and z and def and not def.canFly and (def.speed > 0 or def.canAttack) and models[defID] ~= false then
			count = count + 1
			local entry = candidates[count] or {}
			---@cast entry RewindCandidate
			candidates[count] = entry
			entry.id, entry.defID = id, defID
			entry.distance = (x - cx) ^ 2 + (z - cz) ^ 2
		end
	end
	for i = #candidates, count + 1, -1 do
		candidates[i] = nil
	end
	table.sort(candidates, closer)
end

function widget:UnitCreated(id)
	if poseStore and fullView() then
		births[id] = (births[id] or 0) % 32767 + 1
		motion.anchors[id], empWatch[id] = nil, nil
	end
end

function widget:UnitStunned(id, defID, _, stunned)
	if stunned and poseStore and fullView() then
		empWatch[id] = defID
	end
end

function widget:UnitParalyzeDamageHealthbars(id, defID)
	if poseStore and fullView() then
		empWatch[id] = defID
	end
end

local function recordEMP(tick)
	for id, defID in pairs(empWatch) do
		local _, maximum, damage = Spring.GetUnitHealth(id)
		if damage and damage > 0 and maximum > 0 and Spring.GetUnitDefID(id) == defID then
			-- The first result also includes unfinished units. Only the second means stunned.
			local _, stunned = Spring.GetUnitIsStunned(id)
			tick.emp = tick.emp or {}
			tick.cost = tick.cost + 80
			tick.emp[id] = (stunned and -damage or damage) / maximum
		else
			empWatch[id] = nil
		end
	end
end

-- Store one emission per working builder. The particles in flight are reconstructed from their launch frame.
local nanoStride, maxStreams, maxFlight = 9, 128, 60
local function recordNano(tick)
	local n = 0
	local streams = detail.streams
	local compact = packPose ~= nil and unpackPose ~= nil
	for id, defID in pairs(builders) do
		local target = Spring.GetUnitIsBuilding(id)
		if target and Spring.GetUnitDefID(id) == defID and (Spring.GetUnitCurrentBuildPower(id) or 0) > 0 then
			local _, _, _, tx, ty, tz = Spring.GetUnitPosition(target, true)
			local pieces = Spring.GetUnitNanoPieces(id)
			local x, y, z
			if pieces and #pieces > 0 then
				local piece = pieces[1 + (tick.frame / poseStep) % #pieces]
				if piece then
					x, y, z = Spring.GetUnitPiecePosDir(id, piece)
				end
			end
			if not x then
				_, _, _, x, y, z = Spring.GetUnitPosition(id, true)
			end
			if x and y and z and tx and ty and tz then
				if compact then
					local far =
						math.max(math.abs(x - 8192), math.abs(z - 8192), math.abs(tx - 8192), math.abs(tz - 8192))
					compact = far < 8191.75 and math.abs(y) < 8191.75 and math.abs(ty) < 8191.75 and id < 65536
				end
				streams[n + 1], streams[n + 2], streams[n + 3] = x, y, z
				streams[n + 4], streams[n + 5], streams[n + 6] = tx, ty, tz
				streams[n + 7], streams[n + 8] = Spring.GetUnitTeam(id), id
				streams[n + 9] = math.min(45, math.max(6, (Spring.GetUnitRadius(target) or 15) * 0.55))
				n = n + nanoStride
				if n >= maxStreams * nanoStride then
					break
				end
			end
		end
	end
	if n > 0 then
		for i = #streams, n + 1, -1 do
			streams[i] = nil
		end
		-- Quarter-elmo endpoints cover a 16k map. Keep the float path for
		-- larger maps, out-of-bounds effects and unusual terrain heights.
		if compact then
			for i = 1, n, nanoStride do
				for k = i, i + 5 do
					streams[k] = math.floor(4 * streams[k] + 0.5) - ((k - i) % 3 == 1 and 0 or 32768)
				end
				streams[i + 7] = streams[i + 7] - 32768
				streams[i + 8] = math.floor(256 * streams[i + 8] + 0.5)
			end
			tick.compact = true
			tick.streams = packPose(streams)
		else
			tick.streams = VFS.PackF32(streams)
		end
		tick.cost = tick.cost + 32 + #tick.streams
	end
end

function motion.pack(list, count)
	for i = #list, count + 1, -1 do
		list[i] = nil
	end
	return count > 0 and packPose(list) or nil
end

-- PIP already tracks shell IDs and horizontal velocities. Add only the
-- missing vertical component, without scanning the map for projectiles again.
detail.shotCache, detail.shots = {}, {}
function detail.recordShots(tick, store)
	if not (store.pF and store.pW and packPose and unpackPose) then
		return
	end
	local buf, n = detail.shots, 0
	for id in pairs(store.pF) do
		local weapon = store.pW[id]
		if id >= 0 and id < 65536 and weapon and weapon < 32768 and Spring.GetProjectileDefID(id) == weapon then
			local _, y = Spring.GetProjectilePosition(id)
			local _, vy = Spring.GetProjectileVelocity(id)
			if y and vy and math.abs(y) < 16383 and math.abs(vy) < 511 then
				buf[n + 1], buf[n + 2], buf[n + 3], buf[n + 4] =
					id - 32768, weapon, math.floor(y * 2 + 0.5), math.floor(vy * 64 + 0.5)
				n = n + 4
				if n >= 128 * 4 then
					break
				end
			end
		end
	end
	if n > 0 then
		tick.shots = motion.pack(buf, n)
		tick.cost = tick.cost + 32 + #tick.shots
	end
end

-- Up to 512 aircraft at 2 Hz, 20 bytes per sample including identity.
-- Recoil's model axes are -right, up and front, in that order.
function motion.recordFlight(n, id, defID)
	local x, y, z = Spring.GetUnitPosition(id)
	if not x or not y or not z or math.abs(y) >= 8192 then
		return n
	end
	local fx, fy, fz, rx, ry, rz, ux, uy, uz = Spring.GetUnitDirection(id)
	if not uz then
		return n
	end
	local buf = motion.flights
	buf[n + 1], buf[n + 2], buf[n + 3], buf[n + 4] = id, defID, births[id] or 0, y * 4
	buf[n + 5], buf[n + 6], buf[n + 7], buf[n + 8] = motion.quaternion(-rx, -ry, -rz, ux, uy, uz, fx, fy, fz, 1)
	-- Leave some room for aircraft turning outside the map. Reserve -32768 for fallback.
	if math.max(math.abs(x - 8192), math.abs(z - 8192)) < 16383.5 then
		buf[n + 9], buf[n + 10] = math.floor(x * 2 + 0.5) - 16384, math.floor(z * 2 + 0.5) - 16384
	else
		buf[n + 9], buf[n + 10] = -32768, -32768
	end
	return n + 10
end

-- Retain a small queue snapshot with the half-second motion samples.
-- Coordinates are on the build grid. No reference to the live builder is needed on playback.
function motion.plans()
	local read = Spring.GetUnitCurrentCommand
	if not read then
		return
	end
	local plans, n = {}, 0
	for id, defID in pairs(builders) do
		local def = UnitDefs[defID] ---@type RewindUnitDef?
		if def and not def.isFactory then
			for i = 1, 6 do
				local cmd, _, _, x, _, z, facing = read(id, i)
				if not cmd then
					break
				end
				if cmd < 0 and x and z and x >= 0 and z >= 0 and x < 32768 and z < 32768 then
					local target = UnitDefs[-cmd] ---@type RewindUnitDef?
					local team = Spring.GetUnitTeam(id)
					if target and target.isBuilding and team then
						plans[n + 1], plans[n + 2], plans[n + 3], plans[n + 4], plans[n + 5] =
							-cmd, team, x, z, facing or 0
						n = n + 5
						if n >= 64 * 5 then
							return packPose(plans)
						end
					end
				end
			end
		end
	end
	return n > 0 and packPose(plans) or nil
end

function motion.record(store, f)
	local getHeading, getTarget, getPosition = Spring.GetUnitHeading, Spring.GetUnitWeaponTarget, Spring.GetUnitPosition
	local headings, aims, anchors, weapons = motion.headings, motion.aims, motion.anchors, motion.weapons
	local xs, zs = store.tPrevX or store.tX, store.tPrevZ or store.tZ
	local headingCount, aimCount, flightCount = 0, 0, 0
	for i = 1, store.liveCount do
		local id = store.liveList[i]
		local defID = store.tDef[id]
		local def = UnitDefs[defID] ---@type RewindUnitDef?
		-- IDs and headings share one signed 16-bit stream.
		if def and id < 32768 then
			if def.canFly and flightCount < 512 * 10 then
				flightCount = motion.recordFlight(flightCount, id, defID)
			end
			if (def.speed or 0) > 0 or def.canFly then
				local heading = headingCount < 8192 and getHeading(id)
				if heading then
					headings[headingCount + 1], headings[headingCount + 2] = id, heading
					headingCount = headingCount + 2
				end
			elseif anchors[id] == nil then
				anchors[id] = getHeading(id) or false
			end
			local weaponCount = weapons[defID]
			if not weaponCount then
				local list = def.canAttack and def.weapons
				weaponCount = list and math.min(#list, 3) or 0
				weapons[defID] = weaponCount
			end
			local x, z = xs[id], zs[id]
			if getTarget and x and z and aimCount < 4096 then
				for weapon = 1, weaponCount do
					local kind, _, target = getTarget(id, weapon)
					local tx, tz
					if kind == 1 then
						tx, _, tz = getPosition(target)
					elseif kind == 2 and type(target) == "table" then
						tx, tz = target[1], target[3]
					end
					local reach = (def.maxWeaponRange or 0) * 1.1
					if tx and tz and (tx ~= x or tz ~= z) and (tx - x) ^ 2 + (tz - z) ^ 2 <= reach * reach then
						local yaw = math.floor(math.atan2(tx - x, tz - z) * 32768 / math.pi + 0.5)
						aims[aimCount + 1], aims[aimCount + 2] = id, math.max(-32768, math.min(32767, yaw))
						aimCount = aimCount + 2
						break
					end
				end
			end
		end
	end
	-- One wind bearing for the whole map, independent of the number of turbines.
	local windX, _, windZ = Spring.GetWind()
	local wind = math.deg(math.atan2(windX, windZ))
	motion.ticks[(f / motion.step) % motion.slots] = {
		wind = wind,
		frame = f,
		headings = motion.pack(headings, headingCount),
		aims = motion.pack(aims, aimCount),
		flights = motion.pack(motion.flights, flightCount),
		plans = motion.plans(),
	}
end

-- Find where a steady walk first returns to its opening pose and keep one cycle of it.
function motion.loop(model)
	local takes = model.clip
	model.owner, model.clip = nil, nil
	local poses, turning = {}, {}
	for i = 1, #takes do
		poses[i] = unpackPose(takes[i], 1, -1)
	end
	for _, slot in ipairs(model.aim and model.aim.members or turning) do
		turning[slot] = true
	end
	local first, costs = poses[1], {}
	local best, worst = math.huge, 0 ---@type number, number
	for j = 5, #poses do
		local pose, cost = poses[j], 0.0
		for i = 1, #model.lists do
			if not turning[i] then
				local n = 5 + (i - 1) * 8
				local dx, dy, dz = pose[n + 1] - first[n + 1], pose[n + 2] - first[n + 2], pose[n + 3] - first[n + 3]
				local dot = pose[n + 5] * first[n + 5]
					+ pose[n + 6] * first[n + 6]
					+ pose[n + 7] * first[n + 7]
					+ pose[n + 8] * first[n + 8]
				-- Four elmos of travel weigh as much as a half turn.
				cost = cost + (dx * dx + dy * dy + dz * dz) / 65536 + 1 - (dot / 1073676289) ^ 2
			end
		end
		costs[j] = cost
		best, worst = math.min(best, cost), math.max(worst, cost)
	end
	if worst < 0.002 then
		model.walk = false
		return
	end
	model.takes = (model.takes or 0) + 1
	if best > 0.35 * worst and model.takes < 3 then
		return
	end
	for j = 5, #poses do
		if costs[j] <= best * 1.5 + 0.0005 then
			for i = #poses, j, -1 do
				poses[i] = nil
			end
			break
		end
	end
	model.walk = poses
end

-- Learn a standing pose and a walk cycle per unit type from the units recorded nearby,
-- for playing back on units of that type that were out of the pose budget.
function motion.learn(model, id, defID, packed, f)
	local _, _, _, speed = Spring.GetUnitVelocity(id)
	if not speed then
		return
	end
	if not model.rest or (model.provisional and speed < 0.02) then
		model.rest, model.restPose = packed, nil
		model.provisional = speed >= 0.02
	end
	if model.walk ~= nil then
		return
	end
	local cruise = (UnitDefs[defID].speed or 0) / fps * 0.6
	if cruise <= 0 then
		model.walk = false
	elseif speed < cruise then
		if model.owner == id then
			model.owner = nil
		end
	else
		local running = model.owner and f <= model.clipFrame + poseStep
		if model.owner ~= id or not running then
			if running then
				return
			end
			model.owner, model.clip = id, {}
		end
		model.clipFrame = f
		table.insert(model.clip, packed)
		if #model.clip >= 45 then
			motion.loop(model)
		end
	end
end

function detail.save(tick, id, packed)
	if packed then
		tick[id] = packed
		local size = #packed + 112
		tick.cost = tick.cost + size
		detail.bytes = detail.bytes + size
	end
end

-- Disk history is separate from the running PIP feeder.
function detail.openCache()
	if not replay or not io or not io.open or not VFS.ZlibCompress then
		return
	end
	local library = VFS.Include("luaui/Widgets/gui_rewind_3d/include/replay_cache.lua", nil, VFS.ZIP)
	detail.disk = library.open()
end

detail.source = {
	roster = function(f)
		local overlay = WG.rewind3dOverlay ---@type table?
		return overlay and overlay.snapshot and overlay.snapshot(f)
	end,
	sample = function(f)
		local t = samples[(f / poseStep) % poseSlots] ---@type table?
		if t and t.frame == f then
			return t
		end
	end,
	motion = function(f)
		local m = motion.ticks[(f / motion.step) % motion.slots] ---@type table?
		if m and m.frame == f then
			return m
		end
	end,
	event = function(f)
		return audio.events(WG.pipHistoryStore, f)
	end,
	stats = function(f)
		return hud.samples[f]
	end,
}

function detail.capture()
	local cache = detail.disk
	if not cache or cache.disabled or not fullView() or not WG.pipHistoryStore then
		return
	end
	detail.source.anchors = motion.anchors
	local ok, err = pcall(cache.record, cache, WG.pipHistoryStore, detail.source)
	if not ok then
		cache.disabled = true
		Spring.Echo("3D Rewind cache write failed", tostring(err))
	end
end

function widget:GameFrame(f)
	if f % fps == 0 then
		sampleStats(f)
	end
	if f % poseStep ~= 0 then
		return
	end
	detail.capture()
	local store = available()
	if poseStore and (poseStore ~= store or f <= lastSample) then
		clearPoses()
	end
	if not store or not store.liveList or not store.liveCount or not store.tDef or not store.tX or not store.tZ then
		return
	end
	if not poseStore then
		detail.coarse, detail.sparse = f - f % fps, f - f % fps
	end
	if not poseStore or f % motion.step == 0 then
		selectUnits(store)
	end
	poseStore, lastSample = store, f
	if f % motion.step == 0 and packPose and unpackPose then
		motion.record(store, f)
	end
	local tick = { frame = f, generators = generators, charge = {}, cost = 448 }
	local slot = (f / poseStep) % poseSlots
	detail.remove(slot)
	recordEMP(tick)
	recordNano(tick)
	detail.recordShots(tick, store)
	detail.recordVitals(tick, store)
	samples[slot] = tick
	-- PIP has no shield history. Sample stationary generators too, independent
	-- of the pose budget, and never query the live unit during playback.
	for id, defID in pairs(generators) do
		if Spring.GetUnitDefID(id) == defID then
			local enabled, power = Spring.GetUnitShieldState(id)
			local capacity = tonumber(motion.params(UnitDefs[defID]).shield_power)
			if enabled and enabled ~= 0 and power and capacity and capacity > 0 then
				tick.cost = tick.cost + 80
				tick.charge[id] = math.max(0, math.min(1, power / capacity))
			end
		end
	end
	detail.bytes = detail.bytes + tick.cost
	detail.manage(f)
	if not getPieceMatrix or not gl.UnitPiece or not packPose or not unpackPose then
		return
	end
	local remaining = maxPieces
	local compiled = 0
	for i = 1, math.min(maxUnits, #candidates) do
		local entry = candidates[i]
		---@cast entry -nil
		local id, defID = entry.id, entry.defID
		if Spring.GetUnitDefID(id) == defID then
			local model = models[defID]
			-- Spread first-use display-list compilation over several ticks.
			if model == nil and compiled < 2 then
				model = cacheModel(id, defID)
				compiled = compiled + 1
			end
			if model and #model.pieces <= remaining then
				local packed = recordPose(id, defID, model)
				detail.save(tick, id, packed)
				remaining = remaining - #model.pieces
				if packed and (model.walk == nil or model.provisional or not model.rest) then
					motion.learn(model, id, defID, packed, f)
				end
			end
		end
	end
	-- Wind farms share one reference pose per model. No turbine samples in the ring.
	for defID, id in pairs(motion.turbines) do
		if compiled >= 2 then
			break
		end
		if Spring.GetUnitDefID(id) == defID then
			local model = models[defID]
			if model == nil then
				model = cacheModel(id, defID)
				compiled = compiled + 1
			end
			if model then
				model.rest = recordPose(id, defID, model)
			end
			if not model or model.rest then
				motion.turbines[defID] = nil
			end
		end
	end
	-- Keep doors and pop-up weapons beyond the nearby pose budget, at the heading cadence.
	if f % motion.step == 0 then
		for id, defID in pairs(switchable) do
			if not tick[id] and models[defID] ~= false and Spring.GetUnitDefID(id) == defID then
				local model = models[defID]
				if not model and compiled < 2 then
					model = cacheModel(id, defID)
					compiled = compiled + 1
				end
				if model then
					detail.save(tick, id, recordPose(id, defID, model))
				end
			end
		end
	end
	-- Types beyond the budget still get a model and a pose to stand in.
	for i = maxUnits + 1, #candidates do
		if compiled >= 2 then
			break
		end
		local entry = candidates[i]
		---@cast entry -nil
		if models[entry.defID] == nil and Spring.GetUnitDefID(entry.id) == entry.defID then
			compiled = compiled + 1
			local model = cacheModel(entry.id, entry.defID)
			if model then
				model.rest, model.provisional = recordPose(entry.id, entry.defID, model), true
			end
		end
	end
end

local function sampleAt(f)
	if tab.cached() then
		return tab.cached():get("samples", f)
	end
	if f <= lastSample - poseSlots * poseStep then
		return
	end
	local tick = samples[(f / poseStep) % poseSlots]
	return tick and tick.frame == f and tick or nil
end

function motion.shotHeights(state)
	if (tab.cached() or poseStore and poseStore == state.store) and detail.step(frame) == poseStep then
		local tick = sampleAt(frame - frame % poseStep)
		return detail.readGroups(tick and tick.shots, detail.shotCache)
	end
end

-- Only keep decoded float arrays for one flight window. Reuse the last
-- recorded emitter in sparse history to avoid flashing streams on and off.
function detail.emissions(f)
	local base = f - f % detail.step(f)
	local tick = sampleAt(base)
	if tick and tick.streams then
		local slot = (base / poseStep) % (maxFlight / poseStep + 1)
		local cached = detail.decoded[slot]
		if not cached or cached.tick ~= tick then
			local decode = VFS.UnpackF32 ---@type fun(data:string, start:integer, count:integer):number[]
			local values = (tick.compact and unpackPose or decode)(tick.streams, 1, -1)
			if tick.compact then
				for i = 1, #values, nanoStride do
					for k = i, i + 5 do
						values[k] = (values[k] + ((k - i) % 3 == 1 and 0 or 32768)) * 0.25
					end
					values[i + 7] = values[i + 7] + 32768
					values[i + 8] = values[i + 8] / 256
				end
			end
			cached = { tick = tick, values = values }
			detail.decoded[slot] = cached
		end
		return cached.values
	end
end

-- Match BAR's four elmos per frame. Seeds stay fixed while scrubbing or playing backwards.
local function drawNano(base)
	local budget = 1600
	for f = base, base - maxFlight, -poseStep do
		local streams = detail.emissions(f)
		if streams then
			for i = 1, #streams, nanoStride do
				local x, y, z = streams[i], streams[i + 1], streams[i + 2]
				local dx, dy, dz = streams[i + 3] - x, streams[i + 4] - y, streams[i + 5] - z
				local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
				local duration = math.max(6, math.min(maxFlight, distance / 4))
				local age = frame - f
				local spread = streams[i + 8]
				if
					age < duration + poseStep
					and isSphereInView(x + dx / 2, y + dy / 2, z + dz / 2, distance / 2 + spread)
				then
					local r, g, b = Spring.GetTeamColor(streams[i + 6])
					if f == base then
						gl.Color(r, g, b, 1)
						streak(x, y, z, x + dx, y + dy, z + dz, spread * 2.4, -3)
						impact(x, y, z, 35, 20)
						gl.Color(r, g, b, 0.65)
						impact(x + dx, y + dy, z + dz, spread * 1.65, 20)
					end
					local seed = streams[i + 7] * 0.618034 + f * 0.754878
					for j = 0, 3 do
						local t = (age - j * poseStep / 4) / duration
						if t >= 0 and t < 1 then
							local a = seed + j * 0.56984
							local radius = spread * t
							local px = x + dx * t + ((a * 13.31) % 1 - 0.5) * radius * 2
							local py = y + dy * t + ((a * 5.73) % 1 - 0.5) * radius
							local pz = z + dz * t + ((a * 7.17) % 1 - 0.5) * radius * 2
							gl.Color(r, g, b, math.min(1, 10 * (1 - t)))
							impact(px, py, pz, 2.45 + 2.05 * (a % 1), 2 + 6.28 * (a % 1) + age * 0.09)
							budget = budget - 1
							if budget <= 0 then
								return
							end
						end
					end
				end
			end
		end
	end
end

-- Resolve the two interpolation intervals once per scene. Disk history and
-- sparse door animations use the coarser pair even on a fine PIP tick.
local function poseWindow(step)
	local f = math.floor(frame / step) * step
	return { step = step, frame = f, first = sampleAt(f), last = sampleAt(f + step) }
end

---@class (private) RewindPose
---@field [1] number Unit definition
---@field [2] number Lifetime of this unit ID
---@field [3] number Heading
---@field [4] number Surface normal X
---@field [5] number Surface normal Z

-- Interpolate the shortest arc, including through the +/-180 degree seam.
-- A normalized quaternion keeps a rotating part rigid between samples.
function motion.rotation(m, a, b, n, other, t, s)
	local u = 1 - t
	local x, y, z, w = a[n + 5], a[n + 6], a[n + 7], a[n + 8]
	local bx, by, bz, bw = b[other + 5], b[other + 6], b[other + 7], b[other + 8]
	local v = x * bx + y * by + z * bz + w * bw < 0 and -t or t
	x, y, z, w = u * x + v * bx, u * y + v * by, u * z + v * bz, u * w + v * bw
	local k = 2 * s / (x * x + y * y + z * z + w * w)
	m[1], m[2], m[3], m[4] = s - k * (y * y + z * z), k * (x * y + z * w), k * (x * z - y * w), 0
	m[5], m[6], m[7], m[8] = k * (x * y - z * w), s - k * (x * x + z * z), k * (y * z + x * w), 0
	m[9], m[10], m[11], m[12] = k * (x * z + y * w), k * (y * z - x * w), s - k * (x * x + y * y), 0
end

local function pieceMatrix(m, a, b, n, t)
	local u = 1 - t
	local s = (u * a[n + 4] + t * b[n + 4]) / 4096
	motion.rotation(m, a, b, n, n, t, s)
	u, t = u / 64, t / 64
	m[13], m[14], m[15], m[16] =
		u * a[n + 1] + t * b[n + 1], u * a[n + 2] + t * b[n + 2], u * a[n + 3] + t * b[n + 3], 1
end

detail.fallback = {}
function detail.cachedModel(defID, pose)
	local def = UnitDefs[defID]
	if not def or not motion.hasDoors(def) or not def.isBuilding then
		return
	end
	local found = detail.fallback[defID]
	if found == nil and (detail.modelCount or 0) < 24 then
		local ok, result = pcall(tab.cached().model, def.modelpath, (#pose - 10) / 16)
		found = ok and result or false
		detail.fallback[defID] = found
		if found then
			detail.modelCount = (detail.modelCount or 0) + 1
		end
	end
	return found
end

---@param unit RewindModel
local function applyPose(unit, id, poses, doors, disk)
	unit.lists = nil
	local model = models[unit.defID]
	if not poses or (not disk and not model) then
		return
	end
	local step, f = poses.step, poses.frame
	local from, to = poses.first and poses.first[id], poses.last and poses.last[id]
	if doors and (not from or (not to and f % motion.step == 0)) and motion.hasDoors(UnitDefs[unit.defID]) then
		step, f = doors.step, doors.frame
		from, to = doors.first and doors.first[id], doors.last and doors.last[id]
	end
	if not from then
		return
	end
	if not model and disk then
		model = detail.cachedModel(unit.defID, from)
	end
	if not model or disk and #from < 10 + #model.lists * 16 then
		return
	end
	if disk and to and #to < #model.lists * 16 + 10 then
		to = nil
	end
	if unit.from ~= from or unit.to ~= to then
		unit.from, unit.to = from, to
		unit.a = unpackPose(from, 1, -1)
		unit.b = to and to ~= from and unpackPose(to, 1, -1) or unit.a
	end
	local a, b = unit.a, unit.b
	---@cast a RewindPose
	---@cast b RewindPose
	if a[1] ~= unit.defID then
		return
	end
	if b[1] ~= a[1] or b[2] ~= a[2] then
		b = a
	end
	local t = (frame - f) / step
	local tail = 5 + #model.lists * 8
	if step == poseStep and a[tail + 2] and b[tail + 2] and (to or t == 0) then
		unit.x = ((1 - t) * a[tail + 1] + t * b[tail + 1] + 32768) * 0.5
		unit.z = ((1 - t) * a[tail + 2] + t * b[tail + 2] + 32768) * 0.5
		unit.y = getGroundHeight(unit.x, unit.z)
		if not unit.anchor then
			unit.y = math.max(0, unit.y)
		end
	end
	unit.angle = (a[3] + t * ((b[3] - a[3] + 32768) % 65536 - 32768)) * 360 / 65536
	unit.nx = ((1 - t) * a[4] + t * b[4]) / 32767
	unit.nz = ((1 - t) * a[5] + t * b[5]) / 32767
	unit.lists = model.lists
	unit.matrices = unit.matrices or {}
	for i = 1, #model.lists do
		local m = unit.matrices[i] or {}
		---@cast m Matrix4x4
		unit.matrices[i] = m
		pieceMatrix(m, a, b, 5 + (i - 1) * 8, t)
	end
end

function motion.mix(out, a, b, n, t)
	local u = 1 - t
	local v = a[n + 5] * b[n + 5] + a[n + 6] * b[n + 6] + a[n + 7] * b[n + 7] + a[n + 8] * b[n + 8] < 0 and -t or t
	for k = 1, 4 do
		out[n + k] = u * a[n + k] + t * b[n + k]
	end
	for k = 5, 8 do
		out[n + k] = u * a[n + k] + v * b[n + k]
	end
end

-- Unpack the samples of one tick into ID lookups, reusing the two tables while playback advances.
function motion.at(slot, f)
	local tick = motion.ticks[(f / motion.step) % motion.slots] ---@type table?
	if tab.cached() then
		tick = tab.cached():get("motion", f)
	end
	if tick and tick.frame ~= f then
		tick = nil
	end
	if slot.tick ~= tick then
		slot.tick = tick
		slot.plans = tick and tick.plans and unpackPose(tick.plans, 1, -1)
		for id in pairs(slot.plane) do
			slot.plane[id] = nil
		end
		local flights = tick and tick.flights and unpackPose(tick.flights, 1, -1) ---@type number[]?
		slot.flights = flights
		if flights then
			for i = 1, #flights, 10 do
				slot.plane[flights[i]] = i - 1
			end
		end
		for _, kind in ipairs({ "heading", "aim" }) do
			local lookup = slot[kind]
			for id in pairs(lookup) do
				lookup[id] = nil
			end
			local packed = tick and tick[kind .. "s"]
			local list = packed and unpackPose(packed, 1, -1)
			for i = 1, list and #list or 0, 2 do
				lookup[list[i]] = list[i + 1]
			end
		end
	end
	return tick and slot
end

---@return number?, number[]?, number[]?, integer?, integer?
function motion.flight(id, defID, from, to, t)
	local n = from and from.plane[id]
	if not n or from.flights[n + 2] ~= defID then
		return
	end
	local a = from.flights
	local other = to and to.plane[id]
	local b = to and to.flights
	if not other or b[other + 2] ~= defID or b[other + 3] ~= a[n + 3] then
		b, other = a, n
	end
	return ((1 - t) * a[n + 4] + t * b[other + 4]) * 0.25, a, b, n, other
end

-- Facing and weapon aim in degrees at the viewed frame. Nil where nothing was sampled.
function motion.facing(id, from, to, t)
	local a = from and from.heading[id]
	local b = to and to.heading[id] or a
	local heading = a and a + t * ((b - a + 32768) % 65536 - 32768)
		or (tab.cached() and tab.cached().anchors or motion.anchors)[id]
		or nil
	local aimA, aimB = from and from.aim[id], to and to.aim[id]
	if not heading or not (aimA or aimB) then
		return heading and heading * 360 / 65536
	end
	-- A weapon without a target at one end turns to or from straight ahead.
	aimA, aimB = aimA or a or heading, aimB or b or heading
	return heading * 360 / 65536, (aimA + t * ((aimB - aimA + 32768) % 65536 - 32768)) * 360 / 65536
end

-- Older history has positions only. Derive speed and facing from how the unit is drawn to move,
-- which stays correct when playing backwards, and keep the last facing while it stands.
function motion.follow(state, id, x, z)
	local track = motion.tracks[id]
	if not track then
		track = { speed = 0 }
		motion.tracks[id] = track
	end
	local span = track.frame and frame - track.frame
	if span ~= 0 then
		local vx, vz = state.uVX[id] or 0, state.uVZ[id] or 0
		local near = span and math.abs(span) <= 8
		if near then
			vx, vz = (x - track.x) / span, (z - track.z) / span
		end
		track.speed = math.sqrt(vx * vx + vz * vz)
		if track.speed > 0.05 then
			local heading = math.deg(math.atan2(vx, vz))
			if near and track.heading then
				local limit = 9 * math.abs(span)
				local turn = (heading - track.heading + 180) % 360 - 180
				heading = track.heading + math.max(-limit, math.min(limit, turn))
			end
			track.heading = heading
		end
		track.x, track.z, track.frame = x, z, frame
	end
	return track
end

-- Rotate around the local spindle without moving its pivot. Evaluate from
-- the playhead so pausing, seeking and reverse playback need no mutable phase.
function motion.spin(matrix, axis, angle)
	local c, s = math.cos(angle), math.sin(angle)
	for k = 1, 3 do
		local x, y = matrix[k], matrix[k + axis]
		matrix[k], matrix[k + axis] = c * x + s * y, c * y - s * x
	end
end

-- Stand in for a missing pose: the learned stance, blended into the walk cycle by speed,
-- with the aiming pieces turned to the sampled target or back to straight ahead.
---@param unit RewindModel
---@param wind number?
local function applyClip(unit, id, wind)
	local model = models[unit.defID]
	local walk = model and model.walk or nil
	if not model or not (model.rest or walk) then
		return
	end
	local rest = model.restPose
	if not rest then
		rest = model.rest and unpackPose(model.rest, 1, -1) or walk[1]
		model.restPose = rest
	end
	local gait = walk and unit.gait or 0
	local a, b, t
	if gait > 0 then
		local phase = (frame / poseStep + id * 7) % #walk
		local index = math.floor(phase)
		a, b, t = walk[index + 1], walk[(index + 1) % #walk + 1], phase - index
	end
	unit.lists = model.lists
	unit.matrices = unit.matrices or {}
	local matrices = unit.matrices
	for i = 1, #model.lists do
		local m = matrices[i] or {}
		---@cast m Matrix4x4
		matrices[i] = m
		local n = 5 + (i - 1) * 8
		if not a then
			pieceMatrix(m, rest, rest, n, 0)
		elseif gait >= 1 then
			pieceMatrix(m, a, b, n, t)
		else
			motion.mix(motion.scratch, a, b, n, t)
			pieceMatrix(m, rest, motion.scratch, n, gait)
		end
	end
	if model.rotor and unit.build >= 1 and (unit.emp or 0) >= 0 then
		local phase = frame * (2 * math.pi / (fps * 4)) + unit.seed * 2 * math.pi
		if model.vertical then
			motion.spin(matrices[model.rotor], 8, -phase)
			if model.cradle then
				motion.spin(matrices[model.cradle], 8, phase * 0.2)
			end
		else
			motion.spin(matrices[model.rotor], 4, model.reverse and -phase or phase)
			if wind then
				unit.aim = wind - unit.angle + (model.reverse and 0 or 180)
			end
		end
	end
	local aim = model.aim
	if aim and (not model.rotor or (wind and unit.build >= 1)) then
		local root = matrices[aim.root]
		local turn = math.rad((unit.aim - math.deg(math.atan2(root[9], root[11])) + 180) % 360 - 180)
		if math.abs(turn) > 0.01 then
			local c, s, px, pz = math.cos(turn), math.sin(turn), root[13], root[15]
			for _, slot in ipairs(aim.members) do
				local m = matrices[slot]
				for k = 1, 9, 4 do
					m[k], m[k + 2] = m[k] * c + m[k + 2] * s, m[k + 2] * c - m[k] * s
				end
				local dx, dz = m[13] - px, m[15] - pz
				m[13], m[15] = px + dx * c + dz * s, pz + dz * c - dx * s
			end
		end
	end
end

-- Restore depth as well as color when scrubbing. A crater or a new mound
-- in the running simulation must not cut through historical units.
local function createGroundShader()
	groundShader = gl.CreateShader({
		vertex = [[
			#version 150 compatibility
			out vec2 uv;
			void main() {
				gl_Position = gl_Vertex;
				uv = gl_MultiTexCoord0.xy;
			}
		]],
		fragment = [[
			#version 150 compatibility
			in vec2 uv;
			uniform sampler2D imageTex, depthTex, heights;
			uniform mat4 inverseVP;
			uniform vec4 sunlight; // xyz sun direction, w ground shadow strength
			uniform int heightPass, clip01;
			out vec4 color;

			// The engine's shadow map also contains live units. Trace only the frozen terrain.
			float terrainShade(float height) {
				if (sunlight.w <= 0.0 || sunlight.y <= 0.0) return 0.0;
				vec3 ray = sunlight.xyz / max(length(sunlight.xz), 0.05);
				vec2 stepUV = ray.xz / (8.0 * vec2(textureSize(imageTex, 0)));
				float shade = 0.0;
				float distance = 8.0;
				for (int i = 0; i < 48; ++i) {
					vec2 pos = uv + stepUV * distance;
					if (any(lessThan(pos, vec2(0.0))) || any(greaterThan(pos, vec2(1.0)))) break;
					float occluder = textureLod(imageTex, pos, 0.0).r;
					float excess = occluder - (height + ray.y * distance);
					shade = max(shade, smoothstep(0.3, 1.6 + distance * 0.004, excess));
					if (shade >= 1.0) break;
					distance = distance * 1.045 + 8.0;
				}
				return shade * sunlight.w;
			}

			void main() {
				color = texture(imageTex, uv);
				if (heightPass == 1) {
					color.g = terrainShade(color.r);
					gl_FragDepth = 0.0;
					return;
				}
				float depth = texture(depthTex, uv).r;
				gl_FragDepth = depth;
				if (heightPass == 2) {
					// Keep the sky and map extension behind the playable terrain.
					if (depth >= 1.0) discard;
					return;
				}
				if (sunlight.w > 0.0 && depth < 1.0) {
					float z = clip01 == 1 ? depth : depth * 2.0 - 1.0;
					vec4 world = inverseVP * vec4(uv * 2.0 - 1.0, z, 1.0);
					vec2 pos = (world.xz / world.w / 8.0 + 0.5) / vec2(textureSize(heights, 0));
					// Preserve indirect light in steep valleys already darkened by the map.
					float luma=dot(color.rgb,vec3(0.2126,0.7152,0.0722));
					color.rgb *= 1.0 - texture(heights, pos).g * mix(0.06,1.0,smoothstep(0.17,0.34,luma));
				}
			}
		]],
		uniformInt = {
			imageTex = 0,
			depthTex = 1,
			heights = 4,
			clip01 = Platform and Platform.glSupportClipSpaceControl and 1 or 0,
		},
	})
	if groundShader and groundShader ~= 0 then
		uniforms.inverseVP = gl.GetUniformLocation(groundShader, "inverseVP")
		uniforms.heightPass = gl.GetUniformLocation(groundShader, "heightPass")
		uniforms.groundLight = gl.GetUniformLocation(groundShader, "sunlight")
	else
		Spring.Echo(gl.GetShaderLog())
		groundShader = nil
	end
end

function widget:SettingChanged(key)
	if key == "Shadows" then
		heightsDirty, sceneFrame = true, nil
		groundCamera.vp = nil
	elseif key:sub(1, 8) == "UnitIcon" then
		sceneFrame = nil
	end
end

---@return table? store, string? reason, number first, number last, table? disk
function detail.timeline()
	local store, reason, startFrame, endFrame = available()
	local disk = detail.disk
	tab.recorded, tab.earliest = endFrame, startFrame
	if disk and not disk.broken and #disk.ticks >= 2 and (store or reason == "wait") then
		return WG.pipHistoryStore, nil, disk.ticks[1].frame, math.max(endFrame or 0, disk.last or disk.loaded), disk
	end
	return store, reason, startFrame or 0, endFrame or 0, nil
end

function detail.selectView(store, disk)
	if
		disk
		and frame <= (disk.last or disk.loaded)
		and (frame > (tab.recorded or 0) or frame < (tab.earliest or 0) or frame <= lastSample - 50 * fps)
	then
		if not tab.cached() then
			restoreMinimap()
			local ok, cached = pcall(disk.viewer, disk, history)
			if not ok then
				disk.broken = true
				Spring.Echo("3D Rewind cache unavailable", tostring(cached))
				return false
			end
			view = cached
			sceneFrame = nil
		end
	elseif not view or tab.cached() then
		if tab.cached() then
			tab.cached():release()
		end
		view = history.newView(store)
		sceneFrame = nil
	end
	return true
end

function tab.startView(store, startFrame, endFrame, disk)
	if not history then
		local ok, lib = pcall(VFS.Include, "luaui/Include/pip_history.lua", widget, VFS.ZIP)
		if not ok or type(lib) ~= "table" or not lib.newView or not lib.F_RADAR then
			Spring.Echo(label("history"))
			return false
		end
		history = lib
	end
	if not shader and not createShader() then
		Spring.Echo(label("render"))
		return false
	end
	if not groundShader then
		createGroundShader()
	end
	first, last = startFrame, endFrame
	frame = math.max(first, math.min(last, disk and Spring.GetGameFrame() or last) - 10 * fps)
	if not detail.selectView(store, disk) then
		return false
	end
	muteLiveSounds()
	syncMinimap()
	useTopbar()
	-- Terrain already contains shadows from the live frame when DrawPreDecals runs.
	shadowDensity = gl.GetSun("shadowDensity", "ground")
	if shadowDensity then
		Spring.SetSunLighting({ groundShadowDensity = 0 })
	end
	return true
end

local function toggle()
	if not eligible() then
		return false
	end
	if view or tab.waiting then
		close()
		return true
	end
	if not visible() then
		return false
	end

	local store, reason, startFrame, endFrame, disk = detail.timeline()
	if not store and reason ~= "wait" then
		Spring.Echo(label(reason))
		return true
	end
	rate = 0
	tab.previewSpeed = 1
	if store then
		tab.startView(store, startFrame, endFrame, disk)
	elseif replay then
		-- Prebuffer can run before PIP has recorded a seekable range.
		tab.waiting = true
		frame, first, last = 0, 0, 0
	end
	return true
end

function widget:Initialize()
	local ok, err = pcall(detail.openCache)
	if not ok then
		Spring.Echo("3D Rewind cache unavailable", tostring(err))
	end
	audio.update()
	resize()
	updateChat()
	widgetHandler:AddAction("rewind3d", toggle, nil, "tp")
end

function widget:LanguageChanged()
	audio.detach()
	liveLabel = nil
end

function widget:Shutdown()
	if detail.disk then
		detail.capture()
		detail.disk:close()
	end
	audio.detach()
	for _, model in pairs(detail.fallback) do
		if model then
			deletePieces(model.lists)
		end
	end
	disconnectChat()
	for _, model in pairs(models) do
		if model then
			deletePieces(model.lists)
		end
	end
	clearPoses()
	widgetHandler:RemoveAction("rewind3d")
	if groundShader then
		gl.DeleteShader(groundShader)
	end
	if shader then
		gl.DeleteShader(shader)
	end
	for _, ring in pairs(spots.rings) do
		if ring > 0 then
			gl.DeleteList(ring)
		end
	end
	if sphereList then
		gl.DeleteList(sphereList)
	end
	if statusShader then
		gl.DeleteShader(statusShader)
	end
	if effectShader then
		gl.DeleteShader(effectShader)
	end
	if sharpenShader then
		gl.DeleteShader(sharpenShader)
	end
	close()
end

function widget:Update(dt)
	audio.update()
	updateChat()
	if
		hud.store
		and (hud.store ~= WG.pipHistoryStore or not fullView() or (hud.last and Spring.GetGameFrame() < hud.last))
	then
		clearStats()
	end
	if poseStore and not fullView() then
		clearPoses()
	end
	if not view and not tab.waiting then
		return
	end
	local store, reason, startFrame, endFrame, disk = detail.timeline()
	if tab.waiting then
		tab.checkSpeed(dt)
		if not visible() or (not store and reason ~= "wait") then
			close()
		elseif store then
			tab.waiting = false
			if not tab.startView(store, startFrame, endFrame, disk) then
				close()
			end
		end
		return
	end
	if not view or not visible() or not store or (not tab.cached() and store ~= view.store) then
		close()
		return
	end
	-- BAR's Battle Volume Controller recalculates the channel on zoom and damage.
	muteChannel("snd_volbattle")
	if rate <= 0 then
		audio.pause()
	end
	useTopbar()
	first, last = startFrame, endFrame
	frame = math.max(first, math.min(last, frame + rate * dt * fps))
	if not detail.selectView(store, disk) then
		close()
		return
	end
	tab.checkSpeed(dt)
	if tab.cached() then
		tab.cached():collect()
	end
	syncMinimap()
	if (frame == first and rate < 0) or (frame == last and rate > 0) then
		rate = 0
	end
end

-- Recoil draws features after our capture. Use the same feature ledger as PIP
-- so reclaimed trees and wrecks appear only at the appropriate time.
local rocks, scenery = { count = 0 }, { count = 0 }
local featureGroups = {}
for defID, def in pairs(FeatureDefs) do
	if def.drawType == 0 then
		local name = (def.name or ""):lower()
		local stone = name:find("rock", 1, true) or name:find("boulder", 1, true) or name:find("stone", 1, true)
		featureGroups[defID] = stone and not name:find("rocket", 1, true) and rocks or scenery
	end
end

local function collectFeature(defID, id, entry)
	local group = featureGroups[defID]
	if not group then
		return
	end
	local y
	if entry then
		y = getGroundHeight(entry.x, entry.z)
		if not isSphereInView(entry.x, y, entry.z, FeatureDefs[defID].radius) then
			return
		end
	end
	group.count = group.count + 1
	local item = group[group.count] or {}
	group[group.count] = item
	item.defID, item.id = defID, id
	if entry then
		item.x, item.y, item.z, item.angle = entry.x, y, entry.z, entry.heading * 360 / 65536
		item.tilt = nil
		if group == rocks then
			-- Match Recoil's heading lookup and slope alignment when the live
			-- feature matrix is no longer available.
			local dx, dz = Spring.GetVectorFromHeading(entry.heading)
			item.angle = math.deg(math.atan2(dx, dz))
			if not FeatureDefs[defID].upright then
				local nx, ny, nz = Spring.GetGroundNormal(entry.x, entry.z)
				if ny < 1 then
					item.tilt, item.axisX, item.axisZ = math.deg(math.acos(ny)), nz, -nx
				end
			end
		end
	end
end

-- A live feature disappears immediately, but PIP only extends its ledger at
-- the next tick. Undo pending events back to the preview frame. The first
-- change after that frame determines whether the feature existed then.
do
	local pending, entry = {}, {}
	---@param state PipHistoryView
	function detail.collectFeatures(state)
		rocks.count, scenery.count = 0, 0
		if type(state.CollectFeatures) ~= "function" or not history then
			return
		end
		local known = state:CollectFeatures(frame)
		local store = WG.pipHistoryStore ---@type PipHistoryStore?
		if store then
			local events = store.pendingEv
			for i = store.pendingEvN or 0, 1, -1 do
				local ev = events[i]
				---@cast ev -nil
				if
					(ev[1] == history.FEAT_CREATED or ev[1] == history.FEAT_GONE)
					and ev[7] > frame
					and not known[ev[2]]
				then
					pending[ev[2]] = ev
				end
			end
		end
		local visibleFeatures = Spring.GetVisibleFeatures(-1, 0, false, false)
		for i = 1, #visibleFeatures do
			local id = visibleFeatures[i]
			if not known[id] and not pending[id] then
				collectFeature(Spring.GetFeatureDefID(id), id)
			end
		end
		for id, ev in pairs(pending) do
			if ev[1] == history.FEAT_GONE then
				-- Match the position and heading packed by pip_history.lua.
				entry.x, entry.z = math.floor(ev[4] + 0.5), math.floor(ev[5] + 0.5)
				entry.heading = ev[6] - 32768
				collectFeature(ev[3], nil, entry)
			end
			pending[id] = nil
		end
		for i = 1, state.featureCount do
			local feature = state.features[i]
			collectFeature(feature.defID, nil, feature)
		end
	end
end

local function drawFeatures(group)
	gl.Uniform(uniforms.team, 0, 0, 0, group == rocks and -1 or 0)
	for i = 1, group.count do
		local item = group[i]
		gl.PushMatrix()
		if item.id then
			gl.FeatureMultMatrix(item.id)
		else
			gl.Translate(item.x, item.y, item.z)
			if item.tilt then
				gl.Rotate(item.tilt, item.axisX, 0, item.axisZ)
			end
			gl.Rotate(item.angle, 0, 1, 0)
		end
		gl.FeatureShapeTextures(item.defID, true)
		gl.FeatureShape(item.defID, gaiaTeam, true)
		gl.FeatureShapeTextures(item.defID, false)
		gl.PopMatrix()
	end
end

---@class (private) RewindUnitDef
---@field name string?
---@field windGenerator number?
---@field extractsMetal number?
---@field needGeo boolean?
---@field speed number
---@field canAttack boolean
---@field canFly boolean
---@field floatOnWater boolean
---@field wantedHeight number
---@field height number?
---@field isBuilding boolean
---@field isFactory boolean?
---@field onOffable boolean?
---@field armoredMultiple number?
---@field buildSpeed number?
---@field radius number
---@field customParams table<string, string>
---@field iconType string?
---@field power number?
---@field health number?

-- Reuse the visible list for both passes. PIP has no altitude or piece poses.
---@class (private) RewindModel
---@field x number
---@field y number
---@field z number
---@field defID integer
---@field team integer
---@field lists (integer|false)[]?
---@field matrices Matrix4x4[]
---@field aim number Weapon yaw relative to the hull, in degrees
---@field gait number Share of the walk cycle over the standing pose
---@field from string?
---@field to string?
---@field a number[]
---@field b number[]
---@field anchor boolean
---@field nx number
---@field nz number
---@field angle number
---@field normalMap string|false
---@field height number
---@field seed number
---@field charge number?
---@field emp number?
---@field distanceSq number
---@field health number
---@field build number
---@field eta number?
---@field barOffset number?
---@field barDrop number
---@field barStep number
---@field flash number
---@field flying boolean
---@field rotation Matrix4x4?
---@field tilt number?
---@field axisX number
---@field axisZ number
---@field shadow boolean
---@field nextModel RewindModel? Next visible unit with the same textures

local visibleUnits = {} ---@type RewindModel[]
local barScales = {} ---@type table<integer, number>
local modelHeights = {} ---@type table<integer, number>
local function modelHeight(defID, radius)
	if not modelHeights[defID] then
		local bounds = Spring.GetUnitDefDimensions(defID)
		modelHeights[defID] = math.max(1, bounds and bounds.maxy or radius)
		local def = UnitDefs[defID] ---@type RewindUnitDef
		local body = (bounds and bounds.radius or radius) / 150 + math.min(0.6, (def.power or 0) / 4000)
		barScales[defID] = math.min(1.45, math.max(0.85, body)) + math.min(0.6, (def.health or 0) / 22000)
	end
	return modelHeights[defID]
end

-- Use the engine atlas by definition. Looking up the live unit would lose
-- destroyed units and could give us an unrelated icon after ID reuse.
local iconDefs = {}
---@class (private) RewindIcon
---@field x number
---@field y number
---@field half number
---@field alpha number
---@field team integer
---@field id integer
---@field order number
---@field distance number
---@field atlas string
---@field uv TexCoords

local icons = {} ---@type RewindIcon[]
local iconCount = 0
local iconBase, iconStart, iconVanish, iconDistance = 0, 0, 0, 0 ---@type number,number,number,number
local iconZoom ---@type number?
local screenIcons, sortDepth = true, true ---@type boolean,boolean

local function prepareIcons(unitCount)
	-- For large armies, stop drawing models and shadows a little earlier
	-- behind fully faded-in icons. Use the recorded population, not frame
	-- time, so repeated seeks and momentary stalls cannot toggle detail.
	detail.iconCover = 0.9 + 0.35 * math.min(1, math.max(0, (unitCount - 1000) / 1000))
	iconCount = 0
	iconZoom = nil
	if not Spring.GetIconData or #groundCamera.vp ~= 16 then
		return
	end
	screenIcons = Spring.GetConfigInt("UnitIconsAsUI", 1) == 1
	sortDepth = Spring.GetConfigInt("UnitIconsSortedByDepth", 1) == 1
	iconStart = Spring.GetConfigFloat("UnitIconFadeStart", 3300)
	iconVanish = Spring.GetConfigFloat("UnitIconFadeVanish", 3300)
	iconDistance = Spring.GetConfigInt("UnitIconDist", 200) * math.sqrt(750)
	iconZoom = groundCamera.zoom
	-- Same resolution and aspect scaling as luaui/Include/options/upkeep.lua.
	local scaleUI = Spring.GetConfigFloat("UnitIconScaleUI", 1)
	local resolution = 1.5 - 0.5 * (math.max(720, math.min(height, 2160)) - 1080) / 1080
	iconBase = math.max(0.5, (width + height) * 0.0016 * resolution * scaleUI)
end

local function iconBefore(a, b)
	if a.order ~= b.order then
		return a.order < b.order
	end
	if sortDepth and a.distance ~= b.distance then
		return a.distance > b.distance
	end
	return a.id < b.id
end

-- Recoil fades UI icons by zoom and hides the model only when its
-- projected radius fits inside the icon. PIP has no animated midpoint.
---@param unit RewindModel
---@param def RewindUnitDef
local function addIcon(unit, id, def, distanceSq)
	if not iconZoom or unit.build < 1 or unit.health <= 0 then
		return false
	end
	local data = iconDefs[unit.defID]
	if data == nil then
		local info = Spring.GetIconData(def.iconType or "default", true)
		if info and info.atlasTexCoords then
			local uv = info.atlasTexCoords
			local atlas = uv.atlasIndex == 1 and "$icons1" or "$icons"
			local texture = gl.TextureInfo(atlas) ---@type table?
			if texture then
				data = {
					atlas = atlas,
					atlasTexCoords = uv,
					size = info.size,
					distance = info.distance,
					drawOrder = info.drawOrder,
				}
				iconDefs[unit.defID] = data
			end
		end
	end
	if not data then
		return false
	end
	local scaleIcon = (data.size or 1) * 0.75 + 0.25
	local zoom = iconZoom / scaleIcon
	if screenIcons then
		if zoom < iconVanish then
			return false
		end
	elseif distanceSq <= (iconDistance * (data.distance or 1)) ^ 2 then
		return false
	end
	local vp = groundCamera.vp
	---@cast vp Matrix4x4
	local x, y, z = unit.x, unit.y + unit.height * 0.5, unit.z
	local w = vp[4] * x + vp[8] * y + vp[12] * z + vp[16]
	if w <= 0 then
		return false
	end
	local half = iconBase * scaleIcon
	local alpha = 1 ---@type number
	if not screenIcons then
		half = 0.4 * math.sqrt(math.min(8000, math.sqrt(distanceSq))) * (data.size or 1) * groundCamera.focal / w
	elseif zoom < iconStart and iconStart > iconVanish then
		alpha = (64 + 191 * (zoom - iconVanish) / (iconStart - iconVanish)) / 255
	end
	iconCount = iconCount + 1
	local icon = icons[iconCount] or {}
	---@cast icon RewindIcon
	icons[iconCount] = icon
	icon.x = (1 + (vp[1] * x + vp[5] * y + vp[9] * z + vp[13]) / w) * width * 0.5
	icon.y = (1 + (vp[2] * x + vp[6] * y + vp[10] * z + vp[14]) / w) * height * 0.5
	icon.half, icon.alpha, icon.team = half, alpha, unit.team
	icon.id, icon.order, icon.distance = id, data.drawOrder or 0, distanceSq
	icon.atlas, icon.uv = data.atlas, data.atlasTexCoords
	return not screenIcons or (zoom > iconStart and def.radius * groundCamera.focal / w < half * detail.iconCover)
end

local function drawIcons()
	if iconCount == 0 then
		return
	end
	local atlas
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	for i = 1, iconCount do
		local icon = icons[i]
		---@cast icon -nil
		if atlas ~= icon.atlas then
			atlas = icon.atlas
			gl.Texture(atlas)
		end
		local r, g, b = Spring.GetTeamColor(icon.team)
		gl.Color(r or 1, g or 1, b or 1, icon.alpha)
		local x, y, h, uv = icon.x, icon.y, icon.half, icon.uv
		gl.TexRect(x - h, y - h, x + h, y + h, uv.x0, uv.y1, uv.x1, uv.y0)
	end
	gl.Texture(false)
	gl.Color(1, 1, 1, 1)
end

---@class (private) RewindShield
---@field x number
---@field y number
---@field z number
---@field radius number
---@field offset number
---@field charge number
---@field opacity number
---@field anchor boolean

local shields = {} ---@type RewindShield[]
local shieldCount = 0

---@param def RewindUnitDef
local function addShield(x, y, z, def, charge)
	local params = motion.params(def)
	local radius = tonumber(params.shield_radius)
	local offset = tonumber(params.shield_emit_height) or 0
	if not radius or not isSphereInView(x, y + offset, z, radius) then
		return
	end
	shieldCount = shieldCount + 1
	local shield = shields[shieldCount] or {}
	---@cast shield RewindShield
	shields[shieldCount] = shield
	shield.x, shield.y, shield.z = x, y, z
	shield.radius, shield.offset, shield.charge = radius, offset, charge
	shield.opacity = tonumber(params.shield_color_mult) or 1
	shield.anchor = not (def.canFly or def.floatOnWater)
end

-- Index each spot by the cells that can contain its extractor. The live
-- occupancy queries in Metalspots and Geothermalspots would reveal later builds.
local function indexSpots(source, geo)
	for _, raw in ipairs(source or {}) do
		local x, z = raw.ventX or raw.x, raw.ventZ or raw.z
		local size = geo and 1 or 0.77 + math.abs((raw.maxX - raw.minX) * (raw.maxZ - raw.minZ)) / 10000
		local value = geo and 0 or raw.worth / 1000
		if geo or (size < 4 and value > 0.001 and value < 15) then
			local radius = geo and 110 or Game.extractorRadius * 1.2 * size
			local spot = { x = x, z = z, geo = geo, size = size, value = value, radiusSq = radius * radius }
			spots.list[#spots.list + 1] = spot
			for i = math.floor((x - radius) / 256), math.floor((x + radius) / 256) do
				for j = math.floor((z - radius) / 256), math.floor((z + radius) / 256) do
					local key = i * 65536 + j
					local cell = spots.cells[key] or {}
					spots.cells[key] = cell
					cell[#cell + 1] = spot
				end
			end
		end
	end
end

local function spotOpacity(api)
	if not api or (api.getMetalViewOnly and api.getMetalViewOnly() and Spring.GetMapDrawMode() ~= "metal") then
		return 0
	end
	return api.getOpacity and api.getOpacity() or 0.5
end

local function prepareSpots()
	local finder = WG.resource_spot_finder
	local metal = finder and not finder.isMetalMap and (finder.allMetalSpots or finder.metalSpotsList)
	local geo = finder and (finder.allGeoSpots or finder.geoSpotsList)
	if spots.metal ~= metal or spots.geo ~= geo then
		spots.metal, spots.geo = metal, geo
		spots.list, spots.cells = {}, {}
		indexSpots(metal, false)
		indexSpots(geo, true)
		sceneFrame = nil
	end
	if #spots.list == 0 then
		return
	end
	local mexAlpha = spotOpacity(WG.metalspots)
	local geoAlpha = spotOpacity(WG.geothermalspots)
	local values = mexAlpha > 0 and WG.metalspots.getShowValue and WG.metalspots.getShowValue()
	local multiplier = values and select(7, Spring.GetTeamInfo(Spring.GetLocalTeamID(), false))
	if spots.mexAlpha ~= mexAlpha or spots.geoAlpha ~= geoAlpha or spots.multiplier ~= multiplier then
		spots.mexAlpha, spots.geoAlpha, spots.multiplier = mexAlpha, geoAlpha, multiplier
		sceneFrame = nil
	end
end

local function occupySpot(x, z, geo)
	local cell = spots.cells[math.floor(x / 256) * 65536 + math.floor(z / 256)] ---@type RewindSpot[]?
	if cell then
		for _, spot in ipairs(cell) do
			if spot.geo == geo and (spot.x - x) ^ 2 + (spot.z - z) ^ 2 <= spot.radiusSq then
				spot.occupied = true
			end
		end
	end
end

local function ringArc(start, step, geo)
	local detail = geo and 13 or 6
	local inner, outer = geo and 3 or 1.8, geo and 3.32 or 1.98
	for i = 0, detail do
		local a = start + step * (geo and 0.82 or 0.62) * i / detail
		local b = a + (geo and 0 or step * 0.28)
		gl.Vertex(math.sin(b) * inner, 0, math.cos(b) * inner)
		gl.Vertex(math.sin(a) * outer, 0, math.cos(a) * outer)
	end
end

local function makeRing(geo)
	local pieces = geo and 3 or 8
	local step = 2 * math.pi / pieces
	for i = 1, pieces do
		gl.BeginEnd(GL.TRIANGLE_STRIP, ringArc, i * step, step, geo)
	end
end

-- Reuse the static atlas already loaded by Ground AO Plates GL4. Only the
-- recorded footprint and heading change, so plates need no history storage.
function spots.plate(defID)
	spots.plates = spots.plates or {}
	local cached = spots.plates[defID]
	if cached ~= nil then
		return cached
	end
	spots.plates[defID] = false
	local def = UnitDefs[defID] ---@type RewindUnitDef
	local cp = motion.params(def)
	local path = cp.buildinggrounddecaltype
	local x, z = tonumber(cp.buildinggrounddecalsizex), tonumber(cp.buildinggrounddecalsizey)
	if not path or not x or not z or cp.usebuildinggrounddecal == "0" then
		return
	end
	if spots.atlas == nil then
		local ok, atlas = pcall(VFS.Include, "unittextures/decals/unitaoplates_atlas.lua", widget, VFS.ZIP)
		spots.atlas = ok and atlas or false
	end
	local uv = spots.atlas and spots.atlas["unittextures/" .. path:lower()]
	if uv then
		local plate = { x = x * 8, z = z * 8, alpha = tonumber(cp.buildinggrounddecalalpha) or 1, uv = uv }
		spots.plates[defID] = plate
		return plate
	end
end

function spots.plateQuad(plate)
	local x, z, uv = plate.x, plate.z, plate.uv
	gl.TexCoord(uv[1], 1 - uv[3])
	gl.Vertex(-x, 0, -z)
	gl.TexCoord(uv[2], 1 - uv[3])
	gl.Vertex(x, 0, -z)
	gl.TexCoord(uv[2], 1 - uv[4])
	gl.Vertex(x, 0, z)
	gl.TexCoord(uv[1], 1 - uv[4])
	gl.Vertex(-x, 0, z)
end

function spots.drawPlates(count)
	local bound = false
	for i = 1, count do
		local unit = visibleUnits[i]
		---@cast unit -nil
		local plate = unit.anchor and unit.distanceSq < 3800 ^ 2 and spots.plate(unit.defID)
		if plate then
			if not bound then
				if not gl.Texture(0, spots.atlas.atlasimage) then
					return
				end
				bound = true
				gl.DepthTest(GL.LEQUAL)
				gl.DepthMask(false)
				gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
				gl.Culling(false)
			end
			gl.PushMatrix()
			gl.Translate(unit.x, unit.y + 1, unit.z)
			gl.Rotate(unit.angle, 0, 1, 0)
			gl.Color(1, 1, 1, plate.alpha * unit.build)
			gl.BeginEnd(GL.QUADS, spots.plateQuad, plate)
			gl.PopMatrix()
		end
	end
	if bound then
		gl.Color(1, 1, 1, 1)
		gl.Texture(0, false)
	end
end

local function drawSpots()
	if #spots.list == 0 then
		return
	end
	gl.DepthTest(GL.LEQUAL)
	gl.DepthMask(false)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	gl.Culling(false)
	gl.Texture(false)
	for _, spot in ipairs(spots.list) do
		local geo = spot.geo
		local alpha = geo and spots.geoAlpha or spots.mexAlpha
		if not spot.occupied and alpha > 0 then
			local x, z = spot.x, spot.z
			local y = getGroundHeight(x, z) + (geo and 2 or 5)
			if isSphereInView(x, y, z, 90 * spot.size) then
				local ring = spots.rings[geo] or gl.CreateList(makeRing, geo)
				spots.rings[geo] = ring
				gl.PushMatrix()
				gl.Translate(x, y, z)
				gl.Color(geo and 0.7 or 1, 1, geo and 0.7 or 1, alpha)
				for dir = -1, 1, 2 do
					local radius = (24 + dir * 2) * spot.size
					gl.PushMatrix()
					gl.Rotate(math.deg(frame * 0.005 * dir), 0, 1, 0)
					gl.Scale(radius * dir, 1, radius)
					if ring > 0 then
						gl.CallList(ring)
					else
						makeRing(geo)
					end
					gl.PopMatrix()
				end
				if not geo and spots.multiplier then
					gl.Color(1, 1, 1, 1)
					gl.Billboard()
					gl.Text(string.format("%.1f", spot.value * spots.multiplier), 0, 0, 16, "co")
				end
				gl.PopMatrix()
			end
		end
		spot.occupied = false
	end
	gl.Color(1, 1, 1, 1)
end

-- The scene covers BAR's live commander tags. Keep the recorded anchors
-- separately because icon-only units reuse the same model slot.
do
	local tags = {} ---@type table[]
	function detail.addCommander(unit, def, params, icon)
		local n = detail.commanderCount + 1
		detail.commanderCount = n
		local tag = tags[n] or {}
		tags[n] = tag
		tag.x, tag.y, tag.z = unit.x, unit.y + (icon and 100 or (def.height or unit.height) + 50), unit.z
		tag.team, tag.params, tag.icon = unit.team, params, icon
		tag.distance = math.max(150, math.sqrt(unit.distanceSq))
	end

	local function commanderName(team, params, row)
		local decoy = params.decoyfor or params.isdecoycommander or params.isscavdecoycommander
		if params.isscavcommander or params.isscavdecoycommander then
			return BAR.I18N(decoy and "units.scavDecoyCommanderNameTag" or "units.scavCommanderNameTag")
		elseif decoy then
			return BAR.I18N("units.decoyCommanderNameTag")
		end
		local ai = Spring.GetGameRulesParam("ainame_" .. team)
		if ai then
			return BAR.I18N("ui.playersList.aiName", { name = ai })
		end
		local player, name
		local ids = row and row.ids or Spring.GetPlayerList(team)
		for _, id in ipairs(ids or {}) do
			local candidate, active, spec, owner
			if row then
				local info = row.players[id]
				candidate, active, spec, owner = info[1], info[2], info[3], info[4]
			else
				candidate, active, spec, owner = Spring.GetPlayerInfo(id, false)
			end
			if owner == team then
				if active and not spec then
					player, name = id, candidate
					break
				elseif not player then
					player, name = id, candidate
				end
			end
		end
		return (player and WG.playernames and WG.playernames.getPlayername and WG.playernames.getPlayername(player))
			or name
	end

	local function behindTerrain(tag, cx, cy, cz)
		for i = 1, 4 do
			local t = i * 0.2
			if getGroundHeight(cx + (tag.x - cx) * t, cz + (tag.z - cz) * t) > cy + (tag.y - cy) * t + 4 then
				return true
			end
		end
		return false
	end

	function detail.drawCommanderNames()
		if not WG.nametags or frame < 130 or (detail.commanderCount or 0) == 0 or not WG.fonts then
			return
		end
		local font = WG.fonts.getFont(2, 1.2, 0.17, 10)
		if not font then
			return
		end
		local overlay = WG.rewind3dOverlay ---@type table?
		local row = overlay and overlay.rosterAt and overlay.rosterAt(frame, view)
		local cx, cy, cz = Spring.GetCameraPosition()
		font:Begin()
		for i = 1, detail.commanderCount do
			local tag = tags[i]
			---@cast tag -nil
			local x, y, depth = Spring.WorldToScreenCoords(tag.x, tag.y, tag.z)
			if depth and depth >= 0 and depth < 1 and (tag.icon or not behindTerrain(tag, cx, cy, cz)) then
				local name = commanderName(tag.team, tag.params, row)
				if name then
					-- Match gui_com_nametags.lua's model and strategic-icon scales.
					local d = tag.distance
					local size = tag.icon and 15 * 1.9 * math.sqrt(height / 1080) * math.max(0.5, 1 - d / 25000)
						or 15 * math.max(0.9, math.min(5, (0.5 + d / 1800) * height * 1.22 / d))
					local r, g, b = Spring.GetTeamColor(tag.team)
					local o = BAR.Utilities.Color.ColorIsDark(r, g, b) and 1 or 0
					font:SetTextColor(r, g, b, 1)
					font:SetOutlineColor(o, o, o, 1)
					font:Print(name, x, y, size, "co")
				end
			end
		end
		font:End()
		gl.Color(1, 1, 1, 1)
	end
end

-- Read the engine's definition proxies once, including for off-screen
-- units that still occupy resources or contribute a shield.
do
	local defs = {}
	function detail.renderDef(id)
		local info = defs[id]
		if not info then
			local def = UnitDefs[id] ---@type RewindUnitDef?
			if not def then
				return
			end
			local params = motion.params(def)
			info = {
				source = def,
				params = params,
				commander = params.iscommander
					or params.isdecoycommander
					or params.isscavcommander
					or params.isscavdecoycommander,
				radius = def.radius,
				isBuilding = def.isBuilding,
				needGeo = def.needGeo,
				resource = def.needGeo or (def.extractsMetal or 0) > 0,
				canFly = def.canFly,
				floatOnWater = def.floatOnWater,
				wantedHeight = def.wantedHeight,
			}
			defs[id] = info
		end
		return info
	end
end

-- Keep the visible array in PIP order for poses and labels. Both opaque
-- passes can walk the same per-definition chains without sorting or copying it.
detail.batches = {}
detail.batchCount = 0
function detail.batch(batch, unit)
	unit.nextModel = nil
	if batch.last then
		batch.last.nextModel = unit
	else
		batch.first = unit
		detail.batchCount = detail.batchCount + 1
		detail.batches[detail.batchCount] = batch
	end
	batch.last = unit
end

---@param state PipHistoryView
local function collectUnits(state)
	for i = 1, detail.batchCount do
		detail.batches[i].last = nil
	end
	detail.batchCount = 0
	detail.commanderCount = 0
	local cx, cy, cz = Spring.GetCameraPosition()
	prepareIcons(state.outCount)
	local disk = tab.cached()
	local step = detail.step(frame)
	local poses, doors, tick
	if disk then
		poses = poseWindow(motion.step)
		tick = sampleAt(frame - frame % step)
	elseif poseStore and poseStore == state.store then
		poses = poseWindow(step)
		doors = step < motion.step and poseWindow(motion.step)
		tick = poses.first
	end
	-- A sparse sample can predate a hit or completion that PIP already knows about.
	local vitals, indices = detail.readGroups(step == poseStep and tick and tick.vitals, detail)
	-- Match BuildETA using the preceding second, never progress from after the viewed frame.
	local past = vitals and sampleAt(tick.frame - fps)
	local previous, prior = detail.readGroups(past and past.vitals, detail.earlier)
	local base = math.floor(frame / motion.step) * motion.step
	local from, to
	if disk or poseStore == state.store then
		if motion.to.tick and motion.to.tick.frame == base then
			motion.from, motion.to = motion.to, motion.from
		end
		from, to = motion.at(motion.from, base), motion.at(motion.to, base + motion.step)
	end
	local wind = from and from.tick.wind ---@type number?
	if wind and to and to.tick.wind then
		wind = wind + ((to.tick.wind - wind + 180) % 360 - 180) * ((frame - base) / motion.step)
	end
	motion.pending = from and from.plans
	motion.occupied = motion.pending and {} or nil
	shieldCount = 0
	local count, castShadows = 0, false ---@type integer, boolean
	for i = 1, state.outCount do
		local id, defID = state.outId[i], state.outDef[i]
		local def = detail.renderDef(defID)
		if def and state.outFlags[i] % (2 * history.F_RADAR) < history.F_RADAR then
			local x, z = state.outX[i], state.outZ[i]
			if motion.occupied and def.isBuilding then
				motion.occupied[math.floor(x + 0.5) * 65536 + math.floor(z + 0.5)] = true
			end
			if def.resource then
				occupySpot(x, z, def.needGeo == true)
			end
			local y = getGroundHeight(x, z) ---@type number
			local a, b, n, other ---@type number[]?, number[]?, integer?, integer?
			local t = (frame - base) / motion.step
			if def.canFly then
				local altitude
				altitude, a, b, n, other = motion.flight(id, defID, from, to, t)
				if a and b and n and other then
					local x0, z0, x1, z1 = a[n + 9], a[n + 10], b[other + 9], b[other + 10]
					if x0 and z0 and x1 and z1 and x0 ~= -32768 and x1 ~= -32768 then
						x = ((1 - t) * x0 + t * x1 + 16384) * 0.5
						z = ((1 - t) * z0 + t * z1 + 16384) * 0.5
					end
				end
				y = altitude or (math.max(0, y) + def.wantedHeight)
			elseif def.floatOnWater then
				y = math.max(0, y)
			end
			local build = state.outBuild and state.outBuild[i] or 1
			local health = (state.outHealth and state.outHealth[i] or 100) * 0.01
			local index = indices and indices[id]
			if vitals and index and vitals[index + 1] == defID then
				health, build = vitals[index + 2] / 32767, vitals[index + 3] / 32767
			end
			local charge = nil
			if tick and tick.generators[id] == defID and build >= 1 then
				charge = tick.charge[id]
				if charge and charge > 0 then
					addShield(x, y, z, def.source, charge)
				end
			end
			if isSphereInView(x, y, z, def.radius) then
				count = count + 1
				local unit = visibleUnits[count] or {}
				---@cast unit RewindModel
				visibleUnits[count] = unit
				unit.x, unit.y, unit.z = x, y, z
				unit.defID, unit.team = defID, state.outTeam[i]
				unit.anchor = not (def.canFly or def.floatOnWater)
				local params = def.params
				unit.normalMap = params.normaltex or false
				unit.height = modelHeight(defID, def.radius)
				unit.seed = (id * 0.61803398875) % 1
				unit.health = health
				unit.build, unit.charge = build, charge
				unit.eta, unit.barOffset = nil, nil
				local before = prior and prior[id]
				if build < 1 and index and previous and before and previous[before + 1] == defID then
					local rate = build - previous[before + 3] / 32767
					if rate > 0 and rate <= 0.2 then
						unit.eta = math.floor((1 - build) / rate + 0.001)
					end
				end
				unit.emp = tick and tick.emp and tick.emp[id] or nil
				unit.flash = state.flashes and state.flashes[id] or 0
				local distanceSq = (x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2
				unit.distanceSq = distanceSq
				local icon = addIcon(unit, id, def.source, distanceSq)
				if def.commander then
					detail.addCommander(unit, def.source, params, icon)
				end
				if icon then
					count = count - 1
				else
					detail.batch(def, unit)
					applyPose(unit, id, poses, doors, disk)
					local posed = unit.lists ~= nil
					if not posed then
						local track = motion.follow(state, id, x, z)
						local heading, aim = motion.facing(id, from, to, t)
						unit.angle = heading or track.heading or 0
						unit.aim = aim and aim - unit.angle or 0
						unit.gait = math.min(1, math.max(0, (track.speed - 0.05) * 4))
						applyClip(unit, id, wind)
					end
					unit.tilt = nil
					unit.flying = a ~= nil
					if a then
						local rotation = unit.rotation or {}
						---@cast rotation Matrix4x4
						unit.rotation = rotation
						motion.rotation(rotation, a, b, n, other, t, 1)
						rotation[13], rotation[14], rotation[15], rotation[16] = 0, 0, 0, 1
					elseif not (def.canFly or def.floatOnWater or def.isBuilding) then
						local nx, ny, nz
						if posed then
							nx, nz = unit.nx, unit.nz
							ny = math.sqrt(math.max(0, 1 - nx * nx - nz * nz))
						else
							nx, ny, nz = Spring.GetGroundNormal(x, z)
						end
						if ny < 0.9999 then
							unit.tilt, unit.axisX, unit.axisZ = math.deg(math.acos(ny)), nz, -nx
						end
					end
					-- Let the model-to-icon transition decide when the shadow disappears.
					unit.shadow = y >= 0
					castShadows = castShadows or unit.shadow
				end
			end
		end
	end
	for i = #icons, iconCount + 1, -1 do
		icons[i] = nil
	end
	if iconCount > 1 then
		table.sort(icons, iconBefore)
	end
	return count, castShadows
end

local function drawModels(shadows)
	local lastParalysis, lastAnchor, lastTeam
	local currentNormal ---@type string|false|nil
	for i = 1, detail.batchCount do
		local unit = detail.batches[i].first ---@type RewindModel?
		local bound ---@type integer?
		while unit do
			if not shadows or unit.shadow then
				if not bound then
					bound = unit.defID
					gl.UnitShapeTextures(bound, true)
				end
				gl.PushMatrix()
				gl.Translate(unit.x, unit.y, unit.z)
				if unit.tilt then
					gl.Rotate(unit.tilt, unit.axisX, 0, unit.axisZ)
				end
				if unit.flying and unit.rotation then
					gl.MultMatrix(unit.rotation)
				else
					gl.Rotate(unit.angle, 0, 1, 0)
				end
				gl.Uniform(uniforms.origin, unit.x, unit.y, unit.z, unit.height)
				local anchor = groundHeights and unit.anchor and 1 or 0
				if lastAnchor ~= anchor then
					gl.Uniform(uniforms.anchor, anchor)
					lastAnchor = anchor
				end
				if not shadows then
					local paralysis = unit.emp or 0
					if lastParalysis ~= paralysis then
						gl.Uniform(uniforms.paralysis, paralysis)
						lastParalysis = paralysis
					end
					gl.Uniform(uniforms.condition, unit.build, unit.health, unit.flash, unit.seed)
					if lastTeam ~= unit.team then
						local r, g, b = Spring.GetTeamColor(unit.team)
						gl.Uniform(uniforms.team, r or 1, g or 1, b or 1, 1)
						lastTeam = unit.team
					end
					if currentNormal ~= unit.normalMap then
						currentNormal = unit.normalMap
						local normal = currentNormal and gl.Texture(2, currentNormal)
						gl.Uniform(uniforms.hasNormal, normal and 1 or 0)
					end
				end
				if unit.lists then
					for p = 1, #unit.lists do
						if unit.lists[p] then
							gl.PushMatrix()
							local matrix = unit.matrices[p]
							---@cast matrix -nil
							gl.MultMatrix(matrix)
							gl.CallList(unit.lists[p])
							gl.PopMatrix()
						end
					end
				else
					drawShape(unit.defID, unit.team, true)
				end
				gl.PopMatrix()
			end
			unit = unit.nextModel
		end
		if bound then
			gl.UnitShapeTextures(bound, false)
		end
	end
end

-- Height and radius from BAR's Orb Effects GL4. Phase follows rewind time.
---@type table<string, [number, number]>
motion.cores = {
	corfus = { 51, 23 },
	corhltfus = { 51, 23 },
	legfus = { 10, 23 },
	corafus = { 60, 32 },
	armafus = { 60, 28 },
	legafus = { 60, 36 },
	corafust3 = { 120, 64 },
	armafust3 = { 120, 56 },
	legafust3 = { 120, 72 },
}

-- The open collector exposes its luminous hub. Read the recorded door
-- rotation so a closed, damaged or unfinished collector does not glow.
function motion.drawHubs(count)
	for i = 1, count do
		local unit = visibleUnits[i]
		---@cast unit -nil
		if unit.build >= 1 and unit.distanceSq < 3500 ^ 2 and (unit.emp or 0) >= 0 then
			local name = UnitDefs[unit.defID].name ---@type string
			local core = motion.cores[name] ---@type [number, number]?
			if core then
				local r, g, b = Spring.GetTeamColor(unit.team)
				gl.Color(r, g, b, 1)
				impact(unit.x, unit.y + core[1], unit.z, core[2] * 1.6, 25 + frame / fps + unit.seed * 6.28)
			end
		end
		local model = unit.lists and (models[unit.defID] or detail.fallback[unit.defID]) or nil ---@type {fan: integer?, door: integer}?
		if model and model.fan and model.door and unit.build >= 1 and unit.distanceSq < 2400 ^ 2 then
			local door = unit.matrices[model.door]
			local fan = unit.matrices[model.fan]
			if door and fan then
				local open = math.max(0, 1 - math.abs(door[6]))
				if open > 0.05 then
					local r, g, b = Spring.GetTeamColor(unit.team)
					gl.Color(r, g, b, open)
					impact(unit.x, unit.y + fan[14] + 5, unit.z, 24, 20)
				end
			end
		end
	end
end

function motion.drawPlans()
	local plans, taken = motion.pending, motion.occupied
	if not plans or not taken then
		return
	end
	local cx, cy, cz = Spring.GetCameraPosition()
	gl.Uniform(uniforms.anchor, 0)
	gl.Uniform(uniforms.hasNormal, 0)
	gl.DepthMask(false)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	gl.Culling(GL.BACK)
	for i = 1, #plans, 5 do
		local defID, team, x, z = plans[i], plans[i + 1], plans[i + 2], plans[i + 3]
		local key = x * 65536 + z
		local def = UnitDefs[defID] ---@type RewindUnitDef?
		if def and not taken[key] then
			taken[key] = true
			local y = getGroundHeight(x, z)
			if def.floatOnWater then
				y = math.max(y, 0)
			end
			if (x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2 < 3000 ^ 2 and isSphereInView(x, y, z, def.radius) then
				local r, g, b = Spring.GetTeamColor(team)
				gl.Uniform(uniforms.team, r, g, b, 2)
				gl.Uniform(uniforms.origin, x, y, z, def.radius)
				gl.PushMatrix()
				gl.Translate(x, y, z)
				gl.Rotate(plans[i + 4] * 90, 0, 1, 0)
				gl.UnitShapeTextures(defID, true)
				gl.UnitShape(defID, team, true)
				gl.UnitShapeTextures(defID, false)
				gl.PopMatrix()
			end
		end
	end
	gl.Culling(false)
end

local function drawShadowMap()
	gl.Clear(GL.COLOR_BUFFER_BIT, 0, 0, 0, 0)
	gl.LoadMatrix(groundCamera.view)
	gl.Uniform(uniforms.anchor, 0)
	drawFeatures(rocks)
	drawFeatures(scenery)
	drawModels(true)
end

-- A single-channel height map along the sun rays. MAX keeps the nearest
-- caster without a separate depth attachment or another model draw.
local function drawShadows(strength, sx, sy, sz)
	local camera = groundCamera
	if not groundDepth or camera.focal <= 0 then
		return
	end
	local resolution = math.min(2048, math.max(1024, width))
	shadowMap = shadowMap
		or gl.CreateTexture(resolution, resolution, {
			fbo = true,
			format = 0x822D, -- GL_R16F
			min_filter = GL.NEAREST,
			mag_filter = GL.NEAREST,
		})
	if not shadowMap or not gl.Texture(4, groundHeights or "$heightmap") then
		return
	end
	-- Snap the center to whole texels so camera translation doesn't move
	-- the sample grid across stationary geometry.
	local inv = camera.inverse
	---@cast inv Matrix4x4
	local distance = camera.zoom
	local span = math.max(512, distance * math.max(width, height) / camera.focal * 1.45)
	local step = span / resolution
	local y = (inv[14] - inv[10] * distance) / math.max(sy, 0.1)
	local x = inv[13] - inv[9] * distance - sx * y
	local z = inv[15] - inv[11] * distance - sz * y
	gl.Uniform(uniforms.lightGrid, math.floor(x / step) * step, math.floor(z / step) * step, 1 / span, step)
	gl.DepthTest(false)
	gl.DepthMask(false)
	gl.Uniform(uniforms.shadowPass, 1)
	gl.Blending(GL.ONE, GL.ONE)
	gl.BlendEquation(GL.MAX)
	gl.RenderToTexture(shadowMap, drawShadowMap)
	gl.BlendEquation(GL.FUNC_ADD)
	gl.Texture(3, shadowMap)
	if strength > 0 then
		gl.Uniform(uniforms.shadowPass, -strength)
		setMatrix(uniforms.shadowInverseVP, "viewprojectioninverse")
		gl.Texture(7, groundDepth)
		gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
		gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
		gl.Texture(7, false)
	end
	gl.Blending(false)
	gl.Texture(4, false)
	gl.Uniform(uniforms.shadowPass, 0)
end

local function bar(level, kind, fade, size, h, offset, row)
	gl.Color(level, kind, 0, fade)
	gl.MultiTexCoord(0, 10.24 * size, h, offset, -row * h * 1.15)
	gl.Vertex(-1, 0, 0)
	gl.Vertex(1, 0, 0)
	gl.Vertex(1, 1, 0)
	gl.Vertex(-1, 1, 0)
end

-- Match the dimensions and visibility distances from BAR's Healthbars GL4.
local function drawBars(count, baseSize, baseHeight, variable, atlas)
	for i = 1, count do
		local unit = visibleUnits[i]
		---@cast unit -nil
		local def = UnitDefs[unit.defID] ---@type RewindUnitDef
		if
			unit.distanceSq < 3800 ^ 2
			and not motion.params(def).nohealthbars
			and (unit.health > 0 or unit.build < 1)
		then
			local building = unit.build > 0 and unit.build < 1
			local hurt = unit.health > 0 and unit.health < 0.99 and (not building or unit.health < unit.build - 0.03)
			local shield = unit.charge and unit.charge < 0.99
			local emp = unit.emp
			if building or hurt or shield or emp then
				local distance = math.sqrt(unit.distanceSq)
				local fade = math.min(1, (3800 - distance) / 600)
				local glyph = atlas and math.max(0, math.min(1, (3800 - distance * 3.5) / 600)) or 0
				gl.MultiTexCoord(1, unit.x, unit.y, unit.z, groundHeights and unit.anchor and 1 or 0)
				gl.MultiTexCoord(2, glyph, 0, 0, 0)
				local size = baseSize * (variable and barScales[unit.defID] or 1)
				local h = baseHeight * size
				local offset = (def.height or unit.height) + 3 + 24 * size
				-- Healthbars GL4 always allocates a health slot, even when it is invisible.
				local row = 1
				if hurt then
					bar(unit.health, 0, fade, size, h, offset, 0)
				end
				if building then
					bar(unit.build, 0.5, fade, size, h, offset, row)
					row = row + 1
				end
				if shield then
					bar(unit.charge, 1, fade, size, h, offset, row)
					row = row + 1
				end
				if building and unit.eta then
					unit.barOffset, unit.barStep = offset, h * 1.15
					unit.barDrop = (row - (emp and 0 or 1)) * unit.barStep
				end
				if emp then
					if emp < 0 then
						local remaining = (-emp - 1) * (Game.paralyzeDeclineRate or 40)
						local seconds = math.max(0, math.min(99, math.floor(remaining)))
						gl.MultiTexCoord(2, glyph, seconds, frame % 10 > 4 and 0.5 or 0, 0)
						bar(1, 0.75, fade, size, h, offset, row)
					else
						bar(math.min(0.999, emp), 0.25, fade, size, h, offset, row)
					end
				end
			end
		end
	end
end

local function drawStatus(count)
	if not statusShader then
		return
	end
	gl.UseShader(statusShader)
	gl.DepthMask(false)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	if shieldCount > 0 then
		sphereList = sphereList or (
				gl.CreateList(sphere) --[[@as integer?]]
			)
		if sphereList and sphereList ~= 0 then
			for i = 1, shieldCount do
				local s = shields[i]
				---@cast s -nil
				gl.Color(s.charge, 0, 1, s.opacity)
				gl.MultiTexCoord(0, s.radius, 0, s.offset, 0)
				gl.MultiTexCoord(1, s.x, s.y, s.z, groundHeights and s.anchor and 1 or 0)
				gl.CallList(sphereList)
			end
		end
	end
	gl.DepthTest(false)
	local bars = WG.healthbars
	local size = bars and bars.getScale and bars.getScale() or 1
	local h = bars and bars.getHeight and bars.getHeight() or 0.9
	local variable = not bars or not bars.getVariableSizes or bars.getVariableSizes()
	local atlas = gl.Texture(0, "LuaUI/Images/healtbars_exo4.tga")
	gl.UniformInt(uniforms.hasAtlas, atlas and 1 or 0)
	gl.BeginEnd(GL.QUADS, drawBars, count, size, 4 * h, variable, atlas)
	gl.Texture(0, false)
	gl.MultiTexCoord(2, 0, 0, 0, 1)
	gl.MultiTexCoord(0, 0, 0, 0, 1)
	gl.MultiTexCoord(1, 0, 0, 0, 1)
	gl.Color(1, 1, 1, 1)
end

---@param state PipHistoryView
---@param program integer
local function drawScene(state, program)
	local count, castShadows = collectUnits(state)
	detail.visibleCount = count
	detail.collectFeatures(state)
	spots.drawPlates(count)
	drawSpots()
	gl.Blending(false)
	gl.Culling(false)
	gl.UseShader(program)
	local sx, sy, sz = gl.GetSun()
	setMatrix(uniforms.viewInv, unpack(groundCamera.inverse))
	gl.Uniform(uniforms.sun, sx, sy, sz)
	gl.Uniform(uniforms.hasTerrain, groundHeights and 1 or 0)
	local unitDensity = gl.GetSun("shadowDensity", "unit") or 0
	local strength = math.min(0.55, (shadowDensity or unitDensity) * 0.68)
	local shadows = Spring.GetConfigInt("Shadows", 1)
	gl.Uniform(uniforms.lightGrid, 0, 0, 0, 0)
	if
		(castShadows or rocks.count + scenery.count > 0)
		and sy > 0
		and (strength > 0 or unitDensity > 0)
		and shadows > 0
	then
		drawShadows(strength, sx, sy, sz)
	end
	gl.Uniform(uniforms.ambient, gl.GetSun("ambient", "unit"))
	gl.Uniform(uniforms.sunlight, gl.GetSun("diffuse", "unit"))
	gl.Uniform(uniforms.specular, gl.GetSun("specular", "unit"))
	-- The same settings BAR hands to its unit shader.
	local setting = Spring.GetConfigFloat
	gl.Uniform(
		uniforms.tonemap,
		setting("tonemapA", 4.75),
		setting("tonemapB", 0.75),
		setting("tonemapC", 3.5),
		setting("tonemapD", 0.85)
	)
	gl.Uniform(
		uniforms.grade,
		setting("tonemapE", 1.0),
		setting("envAmbient", 0.125),
		setting("unitSunMult", 1.0),
		setting("unitExposureMult", 1.0)
	)
	gl.Uniform(uniforms.selfShadow, unitDensity)
	gl.Uniform(uniforms.modelGamma, math.max(0.1, setting("modelGamma", 1.0)))
	gl.Texture(5, "$reflection")
	gl.Uniform(uniforms.gameFrame, frame)
	lightImpacts(state)
	if gl.Texture(6, "$minimap") then
		gl.Uniform(uniforms.mapScale, 1 / Game.mapSizeX, 1 / Game.mapSizeZ)
	else
		gl.Uniform(uniforms.mapScale, 0, 0)
	end
	gl.DepthTest(GL.LEQUAL)
	gl.DepthMask(true)
	gl.Uniform(uniforms.anchor, 0)
	gl.Uniform(uniforms.hasNormal, 0)
	if groundHeights then
		gl.Texture(4, groundHeights)
	end
	drawFeatures(scenery)
	drawFeatures(rocks)
	gl.Culling(GL.BACK)
	drawModels(false)
	gl.Culling(false)
	gl.Texture(3, false)
	motion.drawPlans()
	if effectShader then
		gl.DepthMask(false)
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
		gl.UseShader(effectShader)
		gl.BeginEnd(GL.QUADS, drawEffects, state)
		if tab.cached() or poseStore == state.store then
			gl.BeginEnd(GL.QUADS, drawNano, math.floor(frame / poseStep) * poseStep)
		end
		gl.BeginEnd(GL.QUADS, motion.drawHubs, count)
		gl.MultiTexCoord(1, 0, 0, 0)
		gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
		gl.Color(1, 1, 1, 1)
	end
	drawStatus(count)
	gl.Texture(4, false)
	gl.UseShader(0)
	gl.Texture(6, false)
	gl.Texture(5, false)
	gl.Texture(2, false)
	gl.Culling(false)
	gl.Blending(true)
	gl.DepthMask(false)
	gl.DepthTest(false)
end

-- Recoil has already drawn the live terrain. Reuse its clean color until
-- the camera moves. A paused frame can reuse the complete scene.
local function sameCamera()
	local readMatrix = gl.GetMatrixData
	---@cast readMatrix fun(name: string): ...number
	local current = { readMatrix("viewprojection") }
	local previous = groundCamera
	local state = Spring.GetCameraState()
	local cx, cy, cz = Spring.GetCameraPosition()
	if scene and previous.vp and #current == 16 then
		-- The overhead camera follows changes to the ground directly under
		-- its target. Ignore vertical drift alone, but keep pan, zoom and FOV.
		local overhead = state.name == "ta"
			and previous.name == "ta"
			and previous.height == state.height
			and previous.x == cx
			and previous.z == cz
		local same = true
		for i = 1, overhead and 12 or 16 do
			if current[i] ~= previous.vp[i] then
				same = false
				break
			end
		end
		if same then
			return true
		end
	end
	local cameraView = { readMatrix("view") }
	---@cast cameraView Matrix4x4
	local zoom = state.height or cy ---@type number
	local focal = 0 ---@type number
	if #current == 16 then
		local _, focus = Spring.TraceScreenRay(math.floor(width / 2), math.floor(height / 2), true)
		if type(focus) == "table" then
			zoom = math.sqrt((cx - focus[1]) ^ 2 + (cy - focus[2]) ^ 2 + (cz - focus[3]) ^ 2)
		end
		local projection = current
		---@cast projection Matrix4x4
		focal = width * 0.5 * math.sqrt(projection[1] ^ 2 + projection[5] ^ 2 + projection[9] ^ 2)
	end
	groundCamera = {
		vp = current,
		zoom = zoom,
		focal = focal,
		view = cameraView,
		inverse = { readMatrix("viewinverse") },
		name = state.name,
		height = state.height,
		x = cx,
		z = cz,
	}
	return false
end

local function markTerrainDirty()
	heightsDirty = true
end
widget.UnsyncedHeightMapUpdate = markTerrainDirty

-- Keep the same height field for projected shadows and model placement.
-- Only refresh after a camera move when there actually was a terrain edit.
local function captureHeights(program)
	if not heightsDirty then
		return
	end
	local GL_RG32F = 0x8230
	local target = groundHeights
		or gl.CreateTexture(math.floor(Game.mapSizeX / 8) + 1, math.floor(Game.mapSizeZ / 8) + 1, {
			fbo = true,
			format = GL_RG32F,
			min_filter = GL.LINEAR,
			mag_filter = GL.LINEAR,
			wrap_s = GL.CLAMP_TO_EDGE,
			wrap_t = GL.CLAMP_TO_EDGE,
		})
	if not target then
		return
	end
	if gl.Texture(0, "$heightmap") then
		groundHeights = target
		gl.Blending(false)
		gl.DepthTest(false)
		gl.DepthMask(false)
		gl.UseShader(program)
		local sx, sy, sz = gl.GetSun()
		local shadows = Spring.GetConfigInt("Shadows", 1)
		-- Recoil bit 2 disables terrain shadows in fast mode.
		local density = shadows > 0 and shadows % 4 < 2 and (shadowDensity or 0) or 0
		gl.Uniform(uniforms.groundLight, sx or 0, sy or 0, sz or 0, math.min(0.65, density * 0.73))
		gl.UniformInt(uniforms.heightPass, 1)
		gl.RenderToTexture(target, gl.TexRect, -1, -1, 1, 1, 0, 0, 1, 1)
		gl.UseShader(0)
		heightsDirty = false
		gl.Texture(0, false)
	else
		gl.DeleteTexture(target)
		groundHeights = nil
	end
end

local function prepareGround(stationary)
	if not groundShader then
		return
	end
	if not stationary or not groundImage or not groundDepth then
		local GL_DEPTH_COMPONENT24 = 0x81A6
		groundDepth = groundDepth
			or gl.CreateTexture(
				width,
				height,
				{ format = GL_DEPTH_COMPONENT24, min_filter = GL.NEAREST, mag_filter = GL.NEAREST }
			)
		groundImage = groundImage
			or gl.CreateTexture(width, height, { min_filter = GL.NEAREST, mag_filter = GL.NEAREST })
		if not groundImage or not groundDepth then
			return
		end
		gl.CopyToTexture(groundImage, 0, 0, vpx, vpy, width, height)
		gl.CopyToTexture(groundDepth, 0, 0, vpx, vpy, width, height)
		captureHeights(groundShader)
		gl.UseShader(groundShader)
		gl.UniformInt(uniforms.heightPass, 0)
		gl.UniformMatrix(uniforms.inverseVP, "viewprojectioninverse")
		if not groundHeights then
			gl.Uniform(uniforms.groundLight, 0, 0, 0, 0)
		end
	else
		gl.UseShader(groundShader)
	end
	gl.DepthTest(GL.ALWAYS)
	gl.DepthMask(true)
	gl.Blending(false)
	gl.Texture(0, groundImage)
	gl.Texture(1, groundDepth)
	if groundHeights then
		gl.Texture(4, groundHeights)
	else
		gl.Texture(4, false)
	end
	gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
	gl.Texture(4, false)
	gl.Texture(1, false)
	gl.Texture(0, false)
	gl.UseShader(0)
	gl.DepthTest(GL.LEQUAL)
end

-- Map Edge Extension draws at layer 0, after DrawPreDecals. The HUD can
-- composite at layer -5 while live units and features are still absent.
function tab.edgeVisible()
	local x, z = Game.mapSizeX, Game.mapSizeZ ---@type number, number
	local visibleBox = Spring.IsAABBInView
	local low, high = Spring.GetGroundExtremes()
	return visibleBox(-x, low, -z, 0, high, 2 * z)
		or visibleBox(x, low, -z, 2 * x, high, 2 * z)
		or visibleBox(0, low, -z, x, high, 0)
		or visibleBox(0, low, z, x, high, 2 * z)
end

function tab.captureEdge()
	if not captured or not scene or not groundDepth or not groundShader or not fullView() then
		return
	end
	-- The engine's vertical map skirt already wrote depth before DrawPreDecals.
	-- Keep the closer mirrored terrain where it now covers that skirt.
	gl.DepthTest(GL.LEQUAL)
	gl.DepthMask(false)
	gl.Blending(false)
	gl.UseShader(groundShader)
	gl.UniformInt(uniforms.heightPass, 2)
	gl.Texture(0, scene)
	gl.Texture(1, groundDepth)
	gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
	gl.Texture(1, false)
	gl.Texture(0, false)
	gl.UniformInt(uniforms.heightPass, 0)
	gl.UseShader(0)
	gl.DepthTest(false)
	gl.Blending(true)
	gl.CopyToTexture(scene, 0, 0, vpx, vpy, width, height)
end

-- Capture before live scars, ground flashes and contact shadows.
function detail.materialize()
	if not view then
		return false
	end
	if tab.cached() then
		tab.cached():prepare(frame)
	end
	if view.outFrame ~= frame or view.generation ~= view.store.generation then
		if not view:Materialize(frame) then
			return false
		end
		if type(view.CollectEvents) == "function" then
			view:CollectEvents(frame, 75, 10, 0)
		end
		if type(view.CollectProjectiles) == "function" then
			view:CollectProjectiles(frame)
		end
	end
	return true
end

function widget:DrawPreDecals()
	captured = false
	if
		not view
		or not shader
		or not visible()
		or not fullView()
		or (not tab.cached() and view.store ~= WG.pipHistoryStore)
	then
		return
	end
	view.store:Want(frame)
	prepareSpots()
	local stationary = sameCamera()
	if stationary and scene and sceneFrame == frame then
		captured = true
		return
	end
	local ok, ready = pcall(detail.materialize)
	if not ok or not ready then
		if tab.cached() then
			tab.cached().broken = true
		end
		if not ok then
			Spring.Echo("3D Rewind read failed", tostring(ready))
		end
		close()
		return
	end
	scene = scene or gl.CreateTexture(width, height, { min_filter = GL.NEAREST, mag_filter = GL.NEAREST })
	if not scene then
		Spring.Echo(label("render"))
		close()
		return
	end
	prepareGround(stationary)
	gl.PushMatrix()
	gl.LoadMatrix(groundCamera.view)
	drawScene(view, shader)
	gl.PopMatrix()
	audio.draw(view)
	sceneFrame = frame
	gl.CopyToTexture(scene, 0, 0, vpx, vpy, width, height)
	captured = true
	local overlay = WG.rewind3dOverlay ---@type table?
	if overlay and WG.mapedgeextension and groundDepth and tab.edgeVisible() then
		overlay.captureEdge = tab.captureEdge
	end
end

-- Use the same font, distance limits and screen offset as BAR’s BuildETA.
function detail.drawEstimates()
	if not (WG.fonts and WG.fonts.getFont and Spring.WorldToScreenCoords) then
		return
	end
	local font ---@type LuaFont?
	local bars = WG.healthbars
	local limit = math.max(1000, bars and bars.getLabelDistance and bars.getLabelDistance() or 0)
	local up
	for i = 1, detail.visibleCount or 0 do
		local unit = visibleUnits[i]
		---@cast unit -nil
		if unit.eta and unit.distanceSq < limit * limit then
			local def = UnitDefs[unit.defID] ---@type RewindUnitDef
			local fade = math.min(1, (limit - math.sqrt(unit.distanceSq)) / (limit - 500))
			local size = 11 + 33 * fade
			local x, y, z = Spring.WorldToScreenCoords(unit.x, unit.y + (def.height or unit.height) + 14, unit.z)
			if y then
				y = y - 35
			end
			-- Newer BuildETA versions follow the bottom of the bar stack. Use the
			-- actual historical rows and never query the live unit's bar layout.
			if unit.barOffset and bars and bars.getBuildBarLayout then
				up = up or Spring.GetCameraVectors().up
				local drop = unit.barDrop
				local base = unit.y + unit.barOffset
				local bx, by, bz =
					Spring.WorldToScreenCoords(unit.x - up[1] * drop, base - up[2] * drop, unit.z - up[3] * drop)
				if bx and by and bx > 0 and bx < width and by < height + size then
					if by >= size + 12 then
						x, y, z = bx, by - size - 6, bz
					else
						local step = unit.barStep
						local _, top = Spring.WorldToScreenCoords(
							unit.x + up[1] * step,
							base + up[2] * step,
							unit.z + up[3] * step
						)
						if top and top >= 0 and top + size + 6 <= height then
							x, y, z = bx, top + 6, bz
						end
					end
				end
			end
			if x and y and z and z < 1 and z >= 0 then
				if not font then
					font = WG.fonts.getFont(nil, 1.2, 0.2, 20)
					if not font then
						return
					end
					font:Begin()
				end
				local text = "\255\255\255\1"
					.. BAR.I18N("ui.buildEstimate.time")
					.. string.format(" \255\1\255\1%02d:%02d", math.floor(unit.eta / 60), unit.eta % 60)
				gl.Color(1, 1, 1, fade)
				font:Print(text, x, y, size, "co")
			end
		end
	end
	if font then
		font:End()
		gl.Color(1, 1, 1, 1)
	end
end

local function presentScene()
	if not captured or not scene or not visible() or not fullView() then
		return
	end
	gl.Color(1, 1, 1, 1)
	gl.Blending(false)
	gl.Texture(scene)
	-- The live frame was sharpened before this callin. Treat the recorded one alike.
	local sharpness = sharpenShader and WG.cas and WG.cas.getSharpness and WG.cas.getSharpness()
	local _, _, paused = Spring.GetGameState()
	local sharpen = (sharpness or 0) > 0
	if sharpenShader and (sharpen or paused) then
		gl.UseShader(sharpenShader)
		gl.UniformInt(uniforms.paused, paused and 1 or 0)
		gl.Uniform(uniforms.strength, sharpen and -1 / (8 - 3 * math.min(sharpness or 0, 2)) or 0)
		gl.UniformInt(uniforms.offset, vpx, vpy)
	end
	gl.TexRect(0, 0, width, height, false, true)
	if sharpenShader and (sharpen or paused) then
		gl.UseShader(0)
	end
	gl.Texture(false)
	gl.Blending(true)
	detail.drawEstimates()
	drawIcons()
	detail.drawCommanderNames()
end

local function clockText(f)
	local seconds = math.floor(f / fps)
	return string.format("%02d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function drawChat()
	local owner = chat.owner
	if not (owner and owner == WG.chat and owner.getHide and owner.setHide and WG.fonts and WG.fonts.getFont) then
		return
	end
	if owner.getHide() or (owner.isInputActive and owner.isInputActive()) then
		return
	end
	local font = WG.fonts.getFont()
	if not font then
		return
	end
	local limit = math.min(6, owner.getMaxLines and owner.getMaxLines() or 5)
	local hideSpec = Spring.GetConfigInt("HideSpecChat", 0) == 1 and Spring.GetConfigInt("HideSpecChatPlayer", 1) == 0
	local size = 15 * scale * (owner.getFontsize and owner.getFontsize() or 1)
	local row = size * 1.36
	local x, y = width * 0.29, height - 66 * scale
	local maxWidth = width * 0.46
	local shown = {} ---@type {stamp: string, text: string, rows: integer}[]
	for i = 0, #chat.messages - 1 do
		local item = chat.messages[(chat.index - i - 1) % chat.capacity + 1]
		---@cast item RewindMessage
		if limit <= 0 or item.frame < frame - 40 * fps then
			break
		end
		if
			item.frame <= frame
			and not (hideSpec and item.spec)
			and not (WG.ignoredAccounts and WG.ignoredAccounts[item.name])
		then
			local text, rows = font:WrapText(item.text, maxWidth, limit * row, size)
			rows = math.min(limit, math.max(1, rows))
			shown[#shown + 1] = { stamp = clockText(item.frame), text = text, rows = rows }
			limit = limit - rows
		end
	end
	if #shown > 0 then
		font:Begin()
		for i = #shown, 1, -1 do
			local line = shown[i]
			---@cast line -nil
			font:SetTextColor(0.55, 0.90, 0.85, 1)
			font:Print(line.stamp, x, y, size * 0.84, "o")
			font:SetTextColor(1, 1, 1, 1)
			font:Print(line.text, x + size * 3.2, y, size, "o")
			y = y - line.rows * row
		end
		font:End()
	end
	-- Hide only during the native chat draw. Its setting is saved on LuaUI reload.
	chat.hidden = owner
	owner.setHide(true)
end

-- Names and presets from gui_spectator_hud.lua. The HUD has no historical data input.
local metrics = {
	{ "metalIncome", "M/s", 1 },
	{ "energyIncome", "E/s", 1 },
	{ "buildPower", "BP", 3 },
	{ "metalProduced", "MP", 1 },
	{ "energyProduced", "EP", 1 },
	{ "metalExcess", "ME", 3 },
	{ "energyExcess", "EE", 3 },
	{ "armyValue", "AV", 1 },
	{ "defenseValue", "DV", 2 },
	{ "economyValue", "EV", 3 },
	{ "damageDealt", "Dmg", 2 },
}

local function unitValues(id)
	local values = hud.definitions[id]
	if not values then
		local def = UnitDefs[id]
		if not def then
			return
		end
		local group = motion.params(def).unitgroup
		local weapons = def.weapons
		local armed = weapons and #weapons > 0
		local mobile = (def.speed or 0) > 0
		values = {
			build = def.canAssist and def.buildSpeed or 0,
			army = armed and mobile and not motion.params(def).iscommander and def.metalCost or 0,
			defense = armed and not mobile and def.metalCost or 0,
			economy = (group == "metal" or group == "energy") and def.metalCost or 0,
		}
		hud.definitions[id] = values
	end
	return values
end

---@param state PipHistoryView
local function totalsAt(state, sides)
	if hud.totals and hud.frame == frame and hud.generation == state.generation and hud.source == state then
		return hud.totals
	end
	local f = math.floor(frame / fps) * fps
	local sample = hud.store == state.store and hud.samples[f]
	if tab.cached() then
		sample = tab.cached():get("stats", f)
	end
	local totals = {}
	local resources = {}
	for i, side in ipairs(sides) do
		local sum = { buildPower = 0, armyValue = 0, defenseValue = 0, economyValue = 0 }
		for key, value in pairs(sample and sample[i] or {}) do
			sum[key] = value
		end
		local metal, energy = 0, 0 ---@type number,number
		local recorded = false
		for _, team in ipairs(side.teams) do
			local r = state:ResourcesAt(team, frame, resources)
			if r then
				recorded = true
				metal, energy = metal + r[4], energy + r[9]
			end
		end
		if recorded then
			sum.metalIncome, sum.energyIncome = metal, energy
		end
		totals[i] = sum
	end
	-- Count finished units across the whole map, including units represented by icons.
	local byTeam = hud.byTeam
	---@cast byTeam -nil
	for i = 1, state.outCount do
		local sum = totals[byTeam[state.outTeam[i]]]
		if sum and (state.outBuild[i] or 1) >= 1 then
			local values = unitValues(state.outDef[i])
			if values then
				sum.buildPower = sum.buildPower + values.build
				sum.armyValue = sum.armyValue + values.army
				sum.defenseValue = sum.defenseValue + values.defense
				sum.economyValue = sum.economyValue + values.economy
			end
		end
	end
	hud.frame, hud.generation, hud.source, hud.totals = frame, state.generation, state, totals
	return totals
end

local function numberText(value, metric)
	if not value then
		return "–"
	end
	if metric then
		if value >= 1000000 then
			return string.format(value >= 10000000 and "%dM" or "%.1fM", value / 1000000)
		elseif value >= 1000 then
			return string.format(value >= 10000 and "%dk" or "%.1fk", value / 1000)
		end
		return string.format("%d", value)
	end
	if value > 9999999 then
		return string.format("%.0fm", value / 1000000)
	elseif value > 9999 then
		return string.format("%.0fk", value / 1000)
	end
	return string.format("%.0f", value)
end

local function hudText(font, text, x, y, size, align, r, g, b, maxWidth)
	if font then
		if maxWidth then
			size = math.min(size, math.floor(maxWidth / math.max(0.01, font:GetTextWidth(text))))
		end
		font:SetTextColor(r, g, b, 1)
		font:Print(text, x, y, size, align)
	else
		gl.Color(r, g, b, 1)
		gl.Text(text, x, y, size, align)
	end
end

local function rounded(x, y, right, top, radius, color, gradient)
	local draw = WG.FlowUI and WG.FlowUI.Draw ---@type table?
	if draw and draw.RectRound then
		draw.RectRound(x, y, right, top, radius, 1, 1, 1, 1, color, gradient)
	else
		gl.Color(color[1], color[2], color[3], color[4])
		gl.Rect(x, y, right, top)
	end
end

local function drawResource(x, y, w, h, resource, r, offset, unit, skew)
	local energy = offset > 0
	local draw = WG.FlowUI and WG.FlowUI.Draw ---@type table?
	local inset = math.floor(skew / 2)
	if draw and draw.Element then
		local edge = skew > 0 and (energy and { brx = -skew } or { blx = skew }) or nil
		draw.Element(x, y, x + w, y + h, 0, 0, 1, 1, nil, nil, nil, nil, nil, nil, nil, nil, nil, edge)
	else
		gl.Color(0.04, 0.04, 0.04, 0.85)
		gl.Rect(x, y, x + w, y + h)
	end
	local pad = math.floor(h / 7)
	local half = math.floor((WG.FlowUI and WG.FlowUI.elementPadding or 0) * 0.5 + 0.5)
	local icon = x + pad + half + (energy and 0 or inset)
	gl.Color(1, 1, 1, 1)
	gl.Texture("LuaUI/Images/" .. resource .. ".png")
	gl.TexRect(icon, y + pad + half, icon + h - 2 * pad, y + h - pad + half)
	gl.Texture(false)
	if not r then
		gl.Text("–", x + w * 0.55, y + h * 0.36, h * 0.4, "co")
		return
	end
	local amount, capacity, pull, income = r[offset + 1], r[offset + 2], r[offset + 3], r[offset + 4]
	local start = x + h + math.floor(53 * unit) + (energy and 0 or inset)
	local finish = x + w - math.floor(14.5 * unit) - (energy and inset or 0)
	local bar = math.max(1, math.floor(h / 7 + 0.5))
	local base = y + math.floor(h / 4.4 + 0.5)
	local fill = math.max(0.0, math.min(1.0, amount / math.max(1.0, capacity)))
	rounded(start - 2, base - 2, finish + 2, base + bar + 2, bar * 0.4, { 0, 0, 0, 0.65 })
	rounded(start - 1, base - 1, finish + 1, base + bar + 1, bar * 0.3, { 0.32, 0.32, 0.32, 0.85 })
	rounded(start, base, finish, base + bar, bar * 0.2, { 0.07, 0.07, 0.07, 1 }, { 0.18, 0.18, 0.18, 1 })
	if fill > 0 then
		rounded(
			start,
			base,
			start + math.max(bar * 0.5, (finish - start) * fill),
			base + bar,
			bar * 0.2,
			energy and { 0.64, 0.58, 0, 1 } or { 0.51, 0.51, 0.5, 1 },
			energy and { 1, 0.96, 0.25, 1 } or { 0.95, 0.95, 0.95, 1 }
		)
	end
	local radius = math.floor(bar / 2) + math.floor(bar / 1.55)
	local function slider(value, color)
		local sx = math.floor(start + (finish - start) * value)
		if draw and draw.SliderKnob then
			draw.SliderKnob(sx, base + math.floor(bar / 2), radius, color)
		else
			rounded(sx - radius, base + bar / 2 - radius, sx + radius, base + bar / 2 + radius, 1, color)
		end
	end
	if energy and r[11] then
		slider(r[11], { 0.95, 0.95, 0.7, 1 })
	end
	slider(r[offset + 5], { 0.85, 0, 0, 1 })
	gl.Color(1, 1, 1, 1)
	local font = WG.fonts and WG.fonts.getFont(2)
	if font then
		font:Begin(true)
		font:SetOutlineColor(0, 0, 0, 1)
	end
	hudText(
		font,
		numberText(amount),
		(start + finish) / 2,
		base + bar * 1.8,
		h / 2.5,
		"ocd",
		1,
		1,
		energy and 0.74 or 1
	)
	hudText(font, numberText(capacity), finish, base + bar * 2.1, h / 3.2, "ord", 0.57, 0.57, energy and 0.45 or 0.57)
	hudText(font, "-" .. numberText(pull), start - 10 * unit, base + bar * 2.15, h / 3, "ord", 0.94, 0.49, 0.49)
	hudText(font, "+" .. numberText(income), start - 10 * unit, base - bar * 0.55, h / 3, "ord", 0.47, 0.92, 0.47)
	if font then
		font:End()
	end
end

-- Geometry and shading follow gui_spectator_hud, including the moving lead indicator.
local function drawRow(x, y, w, h, titleText, a, b, leftColor, rightColor, firstRow, font)
	local lead, fraction = "–", 0.5
	local winner = { 0.5, 0.5, 0.5 }
	if a and b then
		local low, high = math.min(a, b), math.max(a, b)
		local delta = low > 0 and math.floor(100 * (high - low) / low) or 0
		lead = high > 0 and low == 0 and "∞" or (delta > 999 and "999+%" or delta .. "%")
		fraction = high > 0 and a / (a + b) or 0.5
		if a ~= b then
			winner = a > b and leftColor or rightColor
		end
	end
	local u = h / 80
	local border, pad = math.floor(5 * u), math.floor(8 * u)
	local title = x + border + math.floor(6 * u)
	local side = (h - 2 * pad) * 2
	local l, r = title + math.floor(h * 1.5) + pad, x + w - border - pad - side
	local mid = l + side + 1 + math.floor((r - l - 2 * side - 2) * fraction)
	local draw = WG.FlowUI and WG.FlowUI.Draw ---@type table?
	if draw and draw.Element then
		draw.Element(x, y, x + w, y + h, firstRow and 0 or 1, 0, 0, 1, 0, 1, 1, 1)
	else
		gl.Color(0.04, 0.04, 0.04, 0.9)
		gl.Rect(x, y, x + w, y + h)
	end
	local function segment(from, to, color)
		local inset = pad + math.floor(12 * u)
		gl.Color(color[1] * 0.4, color[2] * 0.4, color[3] * 0.4, 1)
		gl.Rect(from, y + inset, to, y + h - inset)
		gl.Color(color[1] * 0.7, color[2] * 0.7, color[3] * 0.7, 1)
		gl.Rect(from, y + h / 2 - 4 * u, to, y + h / 2 + 4 * u)
	end
	segment(l + side, mid, leftColor)
	segment(mid + side, r, rightColor)
	local function knob(pos, color, factor)
		local red, green, blue = color[1] * factor, color[2] * factor, color[3] * factor
		local edge = math.max(1, math.floor(4 * u))
		rounded(pos, y + pad, pos + side, y + h - pad, pad, { red * 0.8, green * 0.8, blue * 0.8, 1 })
		rounded(pos + edge, y + pad + edge, pos + side - edge, y + h - pad - edge, pad - edge, { red, green, blue, 1 })
	end
	knob(l, leftColor, 0.6)
	knob(r, rightColor, 0.6)
	knob(mid, winner, a and b and a ~= b and 0.75 or 1)
	gl.Color(1, 1, 1, 1)
	local center = y + math.floor(h / 2)
	local function value(text, pos)
		hudText(font, text, pos + side / 2, center, math.floor(44 * u), "cvo", 1, 1, 1, side - 2 * math.floor(4 * u))
	end
	hudText(font, titleText, title + math.floor(h * 0.75), center, math.floor(40 * u), "cvo", 1, 1, 1)
	value(numberText(a, true), l)
	value(lead, mid)
	value(numberText(b, true), r)
end

local function prepareHud(state)
	local area = WG.topbar and WG.topbar.GetPosition and WG.topbar.GetPosition()
	local margin = WG.FlowUI and WG.FlowUI.elementMargin or 0
	local vote = panels.vote
	vote.saved = false
	if vote.title and os.clock() <= vote.untilTime then
		local ui = Spring.GetConfigFloat("ui_scale", 1)
		local h = math.floor(height / 23 * ui) * 2
		local font = WG.fonts and WG.fonts.getFont()
		local titleWidth = font and font:GetTextWidth(vote.title) * h / 5 or 0
		local w = math.max(math.floor(height / 6 * ui) * 2, math.min(math.ceil(titleWidth), math.floor(width / 2)))
		local x = area and math.floor((area[1] + area[3]) / 2 + margin) or 0
		local top = area and area[2] - margin or height
		h = math.ceil((h - math.floor(h * 0.55)) / 2) * 2
		savePanel(vote, x, top - h, w, h)
	else
		vote.title = nil
	end
	local overlay = WG.rewind3dOverlay ---@type table?
	if overlay and overlay.prepare then
		overlay.prepare(state, frame, savePanel, restorePanel, releasePanel, rate)
	end
	local panel = panels.stats
	panel.saved = false
	panel.rows = nil
	if type(state.ResourcesAt) ~= "function" then
		return
	end
	local spec = WG.spectator_hud
	if not (spec and spec.getConfig and spec.getWidgetSize) then
		return
	end
	local sides = alliances()
	if not sides then
		return
	end
	local preset = spec.getConfig()
	local rows = {}
	for _, metric in ipairs(metrics) do
		if
			(preset == 4 and spec.getMetricEnabled and spec.getMetricEnabled(metric[1]))
			or (preset < 4 and preset >= metric[3])
		then
			rows[#rows + 1] = metric
		end
	end
	if #rows == 0 then
		return
	end
	-- Match the native panel's footprint beneath the menu, including its half-screen cap.
	local buttons = WG.topbar and WG.topbar.GetButtonsPosition and WG.topbar.GetButtonsPosition()
	local top = buttons and buttons[2] or area and area[2] or height
	local uiScale = Spring.GetConfigFloat("ui_scale", 1) * spec.getWidgetSize() * width / 3840
	local h = math.floor(math.min(math.floor(80 * #rows * uiScale), height / 2) / #rows)
	local w = math.floor(768 * (h / 80))
	if h > 0 then
		panel.rows, panel.top, panel.rowHeight = rows, top, h
		savePanel(panel, width - w, top - h * #rows, w, h * #rows)
	end
end

---@param state PipHistoryView
local function drawHud(state)
	local topbar = hud.bar
	local area = topbar and topbar.GetPosition and topbar.GetPosition()
	if topbar and hud.bars and area then
		local margin = WG.FlowUI and WG.FlowUI.elementMargin or 0
		local skew = topbar.GetSkewConfig and topbar.GetSkewConfig()
		local h = area[4] - area[2]
		local shift = skew and skew.useSkew and skew.skewTan * h or 0
		local x = area[1] - margin - math.floor(shift)
		local unit = area[5] or h / 46
		local w = math.floor((area[3] - x) / 4.4)
		local r = state:ResourcesAt(Spring.GetLocalTeamID(), frame, {})
		drawResource(x, area[2], w, h, "metal", r, 0, unit, shift)
		drawResource(x + w + margin, area[2], w, h, "energy", r, 5, unit, shift)
		gl.Color(1, 1, 1, 1)
	end

	local panel = panels.stats
	local rows, sides = panel.rows, hud.sides
	if not (rows and sides and panel.saved) then
		return
	end
	restorePanel(panel)
	local w, h, top = panel.w, panel.rowHeight, panel.top
	---@cast w -nil
	local font = WG.fonts and WG.fonts.getFont()
	if font then
		font:Begin(true)
		font:SetOutlineColor(0.05, 0.05, 0.05, 0.95)
	end
	local totals = totalsAt(state, sides)
	local a, b = totals[1], totals[2]
	---@cast a -nil
	---@cast b -nil
	local leftColor = { Spring.GetTeamColor(sides[1].teams[1]) }
	local rightColor = { Spring.GetTeamColor(sides[2].teams[1]) }
	for i, metric in ipairs(rows) do
		drawRow(
			width - w,
			top - h * i,
			w,
			h,
			metric[2],
			a[metric[1]],
			b[metric[1]],
			leftColor,
			rightColor,
			i == 1,
			font
		)
	end
	if font then
		font:End()
	end
end

function widget:DrawScreenPost()
	restoreChat()
	if not hud.presented then
		return
	end
	hud.presented = false
	if view and captured and visible() and fullView() and (tab.cached() or view.store == WG.pipHistoryStore) then
		restorePanel(panels.vote)
		if type(view.ResourcesAt) == "function" then
			drawHud(view)
		end
	end
end

function tab.speedRow(index)
	return 85 + (#tab.speeds - index) * 30
end

tab.reverseRow = tab.speedRow(1) + 34
tab.menuTop = tab.reverseRow + 38
tab.menuLeft, tab.menuRight = 33, 143

local function target(x, y)
	if not visible() then
		return
	end
	if not view and not tab.waiting then
		if x >= tab.left and x < tab.right and y >= tab.bottom and y < tab.top and tab.visible() then
			return "open"
		end
		return
	end
	x, y = (x - left) / scale, (y - bottom) / scale
	if tab.speedMenu and x >= tab.menuLeft and x <= tab.menuRight and y >= 78 and y <= tab.menuTop then
		if y >= tab.reverseRow and y < tab.reverseRow + 30 then
			return tab.previewSpeed < 0 and "reverseOff" or "reverseOn"
		end
		for i, speed in ipairs(tab.speeds) do
			local row = tab.speedRow(i)
			if y >= row and y < row + 30 then
				return speed
			end
		end
		return "panel"
	end
	if x >= 0 and x <= panelWidth and y >= 0 and y <= panelHeight then
		if x >= trackLeft - 10 and x <= trackRight + 10 then
			return tab.waiting and "wait" or "controls"
		end
		if y >= 14 and y <= 58 then
			if x >= 12 and x <= 56 then
				return tab.waiting and "wait" or (rate == 0 and "play" or "pause")
			end
			if replay and x >= 60 and x <= 116 then
				return "speed"
			end
			if replay and x >= 496 and x <= 552 then
				return tab.fast and "stopFast" or "fast"
			end
			if x >= panelWidth - 96 and x <= panelWidth - 12 then
				return "close"
			end
		end
		return "panel"
	end
end

function widget:IsAbove(x, y)
	return target(x, y) ~= nil
end

function widget:GetTooltip(x, y)
	local item = target(x, y)
	if item == "open" then
		local _, reason = detail.timeline()
		return label("open") .. "\n" .. label((replay and reason == "wait") and "fast" or reason or "help")
	end
	if item == "controls" and detail.disk and detail.disk.loaded > 0 then
		local length = Spring.GetReplayLength and Spring.GetReplayLength()
		return label("controls")
			.. "\n"
			.. label("cached")
			.. " "
			.. clockText(last)
			.. (length and length > 0 and (" / " .. clockText(length * fps)) or "")
	end
	if type(item) == "string" and item ~= "panel" then
		return label(item)
	end
	return ""
end

local function triangle(x, y, dir)
	gl.Vertex(x - 5 * dir, y - 7)
	gl.Vertex(x + 6 * dir, y)
	gl.Vertex(x - 5 * dir, y + 7)
end

local function rewindIcon(x, y)
	triangle(x - 5, y, -1)
	triangle(x + 5, y, -1)
end

local function forwardIcon(x, y)
	triangle(x - 5, y, 1)
	triangle(x + 5, y, 1)
end

-- The moving segment marks background activity. Only the timeline measures progress.
function tab.bufferIcon(x, y, liveFrame, active)
	gl.Color(1, 1, 1, 1)
	gl.BeginEnd(GL.TRIANGLES, forwardIcon, x, y + 4)
	local pulse = math.floor(liveFrame / 50) % 5
	for i = 0, 4 do
		local edge = x - 18 + i * 7.5
		if active then
			local a = 1 - 0.17 * ((pulse - i) % 5)
			gl.Color(1, 0.78, 0.38, a)
		else
			gl.Color(1, 1, 1, i < 2 and 0.94 or 0.32)
		end
		gl.Rect(edge, y - 11, edge + 6, y - 7)
	end
	gl.Color(1, 1, 1, 1)
end

local function box(x, w, active, hovered)
	local low, high
	if active then
		low, high = { 0.22, 0.22, 0.22, 1 }, { 0.52, 0.52, 0.52, 1 }
	elseif hovered then
		low, high = { 0.14, 0.14, 0.14, 1 }, { 0.38, 0.38, 0.38, 1 }
	else
		low, high = { 0, 0, 0, 1 }, { 0.2, 0.2, 0.2, 1 }
	end
	local draw = WG.FlowUI and WG.FlowUI.Draw ---@type table?
	if draw and draw.Button then
		draw.Button(x, 16, x + w, 56, 1, 1, 1, 1, 1, 1, 1, 1, 1, low, high, 3)
	else
		rounded(x, 16, x + w, 56, 4, low, high)
	end
	gl.Color(1, 1, 1, 1)
end

function tab.speedCaret(x, y)
	local dir = tab.speedMenu and -1 or 1
	gl.Vertex(x - 4, y - 2 * dir)
	gl.Vertex(x + 4, y - 2 * dir)
	gl.Vertex(x, y + 2.5 * dir)
end

function tab.drawSpeedMenu(hover)
	local x1, x2, top = tab.menuLeft, tab.menuRight, tab.menuTop
	local reverse = tab.previewSpeed < 0
	local draw = WG.FlowUI and WG.FlowUI.Draw ---@type table?
	if draw and draw.Element then
		draw.Element(left + x1 * scale, bottom + 78 * scale, left + x2 * scale, bottom + top * scale, 1, 1, 1, 1)
	else
		rounded(
			left + x1 * scale,
			bottom + 78 * scale,
			left + x2 * scale,
			bottom + top * scale,
			6,
			{ 0.06, 0.06, 0.06, 0.93 }
		)
	end
	gl.PushMatrix()
	gl.Translate(left, bottom, 0)
	gl.Scale(scale, scale, 1)
	rounded(x1 + 4, 82, x2 - 4, top - 4, 4, { 0.055, 0.055, 0.055, 0.78 })
	local row = tab.reverseRow
	if hover == "reverseOn" or hover == "reverseOff" then
		rounded(x1 + 6, row, x2 - 6, row + 30, 3, { 0.28, 0.28, 0.28, 1 })
	end
	rounded(x1 + 9, row - 3, x2 - 9, row - 2, 0, { 1, 1, 1, 0.23 })
	rounded(104, row + 8, 130, row + 22, 6, reverse and { 0.58, 0.39, 0.14, 1 } or { 0.28, 0.28, 0.28, 1 })
	local knob = reverse and 118 or 106
	rounded(knob, row + 10, knob + 10, row + 20, 5, reverse and { 1, 0.78, 0.38, 1 } or { 0.88, 0.88, 0.88, 1 })
	for i, speed in ipairs(tab.speeds) do
		local y = tab.speedRow(i)
		if speed == math.abs(tab.previewSpeed) or speed == hover then
			local shade = speed == hover and 0.28 or 0.17
			rounded(
				x1 + 6,
				y + 1,
				x2 - 6,
				y + 29,
				3,
				{ shade, shade, shade, 1 },
				{ shade + 0.14, shade + 0.14, shade + 0.14, 1 }
			)
		end
		if speed == math.abs(tab.previewSpeed) then
			rounded(x1 + 14, y + 12, x1 + 20, y + 18, 3, { 1, 0.78, 0.38, 1 })
		end
	end
	gl.Color(1, 1, 1, 1)
	gl.PopMatrix()
end

local function drawPanel(hover)
	if tab.speedMenu then
		tab.drawSpeedMenu(hover)
	end
	local draw = WG.FlowUI and WG.FlowUI.Draw ---@type table?
	if draw and draw.Element then
		draw.Element(left, bottom, left + scale * panelWidth, bottom + scale * panelHeight, 1, 1, 1, 1)
	else
		rounded(left, bottom, left + scale * panelWidth, bottom + scale * panelHeight, 6, { 0.07, 0.07, 0.07, 0.9 })
	end
	gl.PushMatrix()
	gl.Translate(left, bottom, 0)
	gl.Scale(scale, scale, 1)
	box(12, 44, false, hover == "play" or hover == "pause")
	if tab.waiting then
		gl.Color(1, 1, 1, 0.35)
	end
	if rate == 0 then
		gl.BeginEnd(GL.TRIANGLES, triangle, 34, 36, tab.previewSpeed < 0 and -1 or 1)
	else
		gl.Rect(28, 29, 32, 43)
		gl.Rect(36, 29, 40, 43)
	end
	gl.Color(1, 1, 1, 1)
	local liveFrame = Spring.GetGameFrame()
	if replay then
		box(60, 56, tab.speedMenu, hover == "speed")
		gl.BeginEnd(GL.TRIANGLES, tab.speedCaret, 106, 36)
		box(496, 56, tab.fast ~= nil, hover == "fast" or hover == "stopFast")
		tab.bufferIcon(524, 36, liveFrame, tab.fast ~= nil)
	end
	local liveX = panelWidth - 96
	box(liveX, 84, false, hover == "close")
	rounded(liveX + 13, 40, liveX + 20, 47, 3, { 1, 0.78, 0.38, 1 })

	if draw and draw.Slider then
		draw.Slider(trackLeft, 20, trackRight, 28)
	else
		rounded(trackLeft, 20, trackRight, 28, 2, { 0.25, 0.25, 0.25, 1 })
	end
	if not tab.waiting then
		local cursor = trackLeft + (trackRight - trackLeft) * (frame - first) / (last - first)
		if cursor > trackLeft + 1 then
			rounded(trackLeft, 21, cursor, 27, 1, { 0.42, 0.42, 0.42, 1 }, { 0.83, 0.83, 0.83, 1 })
		end
		if detail.disk and detail.disk.loaded > 0 then
			local live = trackLeft
				+ (trackRight - trackLeft) * math.max(0, math.min(1, (liveFrame - first) / (last - first)))
			rounded(live - 2, 15, live + 2, 33, 1, { 1, 0.78, 0.38, 1 })
		end
		local grip = (hover == "controls" or dragging) and 8 or 6
		if draw and draw.Slider and draw.SliderKnob then
			draw.SliderKnob(cursor, 24, grip)
		else
			rounded(cursor - grip, 24 - grip, cursor + grip, 24 + grip, 2, { 1, 1, 1, 1 })
		end
	end
	local font = tab.font or (WG.fonts and WG.fonts.getFont and WG.fonts.getFont(2, 1.6))
	tab.font = font
	if not (font and font.GetTextWidth and font.SetOutlineColor) then
		font = nil
	end
	if font then
		font:Begin()
		font:SetOutlineColor(0, 0, 0, 0.7)
	end
	if replay then
		local reverse = tab.previewSpeed < 0
		hudText(font, tab.previewSpeed .. "x", 82, 30, 16, "co", 1, reverse and 0.78 or 1, reverse and 0.38 or 1, 37)
		if tab.speedMenu then
			hudText(font, label("reverse"), 72, tab.reverseRow + 10, 13, "co", 1, 1, 1, 54)
			for i, speed in ipairs(tab.speeds) do
				hudText(font, (reverse and -speed or speed) .. "x", 90, tab.speedRow(i) + 9, 15, "co", 1, 1, 1, 59)
			end
		end
	end
	hudText(font, liveLabel, liveX + 49, 38, 14, "co", 1, 1, 1, 48)
	hudText(font, clockText(liveFrame), liveX + 42, 21, 13, "co", 1, 0.82, 0.5, 68)
	hudText(font, clockText(frame), trackLeft, 42, 16, "o", 1, 1, 1, 155)
	hudText(font, clockText(last), trackRight, 42, 15, "ro", 0.85, 0.85, 0.85, 155)
	if font then
		font:End()
	end
	gl.PopMatrix()
end

local function drawTab(hovered, pressed)
	local shade = hovered and (pressed and 0.22 or 0.13) or 0
	local opacity = Spring.GetConfigFloat("ui_opacity", 0.7)
	local flow = WG.FlowUI ---@type table?
	if flow and flow.Draw and flow.Draw.Button then
		local low, high = { shade, shade, shade, opacity }, { shade + 0.2, shade + 0.2, shade + 0.2, opacity }
		local corner = replay and 0 or 1
		local pad = flow.elementPadding * 0.5
		flow.Draw.Button(
			tab.left,
			tab.bottom,
			tab.right,
			tab.top,
			corner,
			1,
			1,
			corner,
			1,
			1,
			1,
			1,
			nil,
			low,
			high,
			pad
		)
	else
		gl.Color(shade + 0.1, shade + 0.1, shade + 0.1, opacity)
		gl.Rect(tab.left, tab.bottom, tab.right, tab.top)
	end
	local x, y = (tab.left + tab.right) / 2, (tab.bottom + tab.top) / 2
	local iconScale = replay and math.min((tab.right - tab.left) / 36, (tab.top - tab.bottom) / 28) or scale * 0.8
	gl.Color(1, 1, 1, 1)
	gl.PushMatrix()
	gl.Translate(x, y, 0)
	gl.Scale(iconScale, iconScale, 1)
	gl.BeginEnd(GL.TRIANGLES, rewindIcon, 0, 0)
	gl.PopMatrix()
end

function widget:DrawScreen()
	presentScene()
	if view and captured and visible() and fullView() and (tab.cached() or view.store == WG.pipHistoryStore) then
		hud.presented = true
		drawChat()
		prepareHud(view)
		-- Recoil can leave the last HUD capture bound to the playback controls.
		gl.Texture(false)
	end
	if not visible() then
		return
	end
	if not liveLabel then
		liveLabel = label("live")
	end
	local mx, my, pressed = Spring.GetMouseState()
	local hover = target(mx, my)
	if view or tab.waiting then
		drawPanel(hover)
	elseif tab.visible() then
		drawTab(hover == "open", pressed)
	end
	gl.Color(1, 1, 1, 1)
end

local function seek(x)
	audio.pause()
	local fraction = ((x - left) / scale - trackLeft) / (trackRight - trackLeft)
	frame = first + math.min(1, math.max(0, fraction)) * (last - first)
	syncMinimap()
end

function tab.playPreview()
	rate = tab.previewSpeed
	if rate > 0 then
		audio.resume()
	else
		audio.pause()
	end
end

function widget:MousePress(x, y, button)
	local item = target(x, y)
	local reverse = item == "reverseOn" or item == "reverseOff"
	if item ~= "speed" and not reverse then
		tab.speedMenu = false
	end
	if not item then
		return false
	end
	local shortcut = button == 3 and (item == "play" or item == "pause")
	if shortcut or (button == 1 and reverse) then
		tab.previewSpeed = -tab.previewSpeed
		if shortcut or rate ~= 0 then
			tab.playPreview()
		end
		return true
	end
	if button ~= 1 then
		return true
	end
	if item == "open" then
		toggle()
	elseif item == "close" then
		-- LIVE also leaves a pre-existing PIP rewind. Esc still restores it.
		if minimap then
			minimap.previous = nil
		end
		close()
	elseif item == "controls" then
		dragging = true
		rate = 0
		seek(x)
	elseif item == "fast" or item == "stopFast" then
		tab.fastForward()
	elseif item == "speed" then
		tab.speedMenu = not tab.speedMenu
	elseif type(item) == "number" then
		tab.previewSpeed = tab.previewSpeed < 0 and -item or item
		if rate ~= 0 then
			rate = tab.previewSpeed
		end
	elseif item == "play" then
		tab.playPreview()
	elseif item == "pause" then
		audio.pause()
		rate = 0
	end
	return true
end

function widget:MouseMove(x)
	if dragging and visible() then
		seek(x)
	end
end

function widget:MouseRelease()
	dragging = false
	return true
end

function widget:KeyPress(key)
	if key == 27 and (view or tab.waiting) and eligible() then
		if tab.speedMenu then
			tab.speedMenu = false
			return true
		end
		close()
		return true
	end
	return false
end
