-- SPDX-License-Identifier: GPL-2.0-or-later
local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "3D Rewind HUD",
		desc = "Historical player list and end-of-game overlay for 3D Rewind",
		author = "eun-ice",
		license = "GNU GPL, v2 or later",
		-- Draw after AdvPlayersList (-4) and Awards (-3), receive mouse input before them.
		layer = -5,
		enabled = true,
	}
end

local rosterLog, store = {}, nil
local list, awards = {}, {} ---@type table, table
local renderer ---@type table?
local failed ---@type boolean?
local restorePanel, releasePanel ---@type function?,function?
local lastFrame = -1
local api = {}

local function discardRenderer()
	if renderer then
		if renderer.live.GetPosition == renderer.position then
			renderer.live.GetPosition = renderer.livePosition
		end
		pcall(renderer.widget.Shutdown, renderer.widget)
		renderer = nil
	end
end

function api.close()
	api.captureEdge = nil
	discardRenderer()
	if releasePanel then
		releasePanel(list)
		releasePanel(awards)
	end
	restorePanel, releasePanel, failed = nil, nil, nil
	list, awards = {}, {}
end

local function activeStore()
	local spectator, full = Spring.GetSpectatingState()
	if (spectator or Spring.IsReplay()) and full then
		return WG.pipHistoryStore
	end
end

-- Keep only transitions. In particular a resignation changes both the player and the team.
local function record()
	if not store or store ~= activeStore() then
		return
	end
	local f = Spring.GetGameFrame()
	local prev = rosterLog[#rosterLog]
	local row = { frame = f, teams = {}, players = {}, ids = Spring.GetPlayerList() or {} }
	local changed = not prev or #prev.ids ~= #row.ids
	for _, id in ipairs(Spring.GetTeamList() or {}) do
		local prior = prev and prev.teams[id]
		local info = { Spring.GetTeamInfo(id, false) }
		if not prior or info[2] ~= prior[2] or info[3] ~= prior[3] or info[4] ~= prior[4] then
			changed = true
			row.teams[id] = info
		else
			row.teams[id] = prior
		end
	end
	for _, id in ipairs(row.ids) do
		local prior = prev and prev.players[id]
		local name, active, spec, team = Spring.GetPlayerInfo(id, false)
		if not prior or name ~= prior[1] or active ~= prior[2] or spec ~= prior[3] or team ~= prior[4] then
			changed = true
			row.players[id] = { Spring.GetPlayerInfo(id) }
		else
			row.players[id] = prior
		end
	end
	if not changed then
		return
	end
	local index = #rosterLog
	if index == 0 or rosterLog[index].frame ~= f then
		index = index + 1
	end
	rosterLog[index] = row
end

widget.PlayerChanged = record
widget.PlayerAdded = record
widget.PlayerRemoved = record
widget.TeamDied = record

function widget:GameFrame(f)
	-- Replay spectators can become active without a PlayerChanged call.
	if f == 1 or f % Game.gameSpeed == 0 then
		record()
	end
end

function widget:Update()
	local source = activeStore()
	local f = Spring.GetGameFrame()
	if source ~= store or f < lastFrame then
		api.close()
		store, rosterLog = source, {}
		record()
	end
	lastFrame = f
end

local function noop() end

-- GetModuleActive indexes the list after SetModulesPositionX sorts by column.
local columns =
	{ "indent", "allyid", "id", "playerid", "rank", "country", "skill", "name", "cpuping", "resources", "income" }

local function settingsChanged(current, live)
	if
		current.scale ~= live.GetScale()
		or current.absolute ~= live.GetAbsoluteResbars()
		or current.hideSpecs ~= live.GetAlwaysHideSpecs()
	then
		return true
	end
	for i, name in ipairs(columns) do
		if live.GetModuleActive(i) ~= current.columns[name] then
			return true
		end
	end
	return false
end

-- Use the game's own layout, flags, ranks and resource textures. The private instance
-- receives no input or actions and cannot publish over the live list's WG entries.
local function newRenderer(row, state, frame, live)
	local current =
		{ row = row, state = state, frame = frame, resources = {}, team = Spring.GetLocalTeamID(), live = live }
	local spring = {} ---@type table
	spring.SendCommands = noop
	spring.GetMouseState = function()
		return -1, -1, false, false, false
	end
	spring.GetGameFrame = function()
		return math.floor(current.frame)
	end
	spring.GetGameSeconds = function()
		return current.frame / Game.gameSpeed
	end
	spring.GetTeamInfo = function(id)
		local info = row.teams[id]
		if info then
			return unpack(info, 1, 7)
		end
	end
	spring.GetPlayerInfo = function(id)
		local info = row.players[id]
		if info then
			return unpack(info, 1, 12)
		end
	end
	spring.GetPlayerList = function(team, active)
		local ids = {}
		for _, id in ipairs(row.ids) do
			local p = row.players[id]
			if (team == nil or team == -1 or (not p[3] and p[4] == team)) and (not active or p[2]) then
				ids[#ids + 1] = id
			end
		end
		return ids
	end
	local function sample(team)
		if not row.teams[team] or row.teams[team][3] then
			return
		end
		local r = current.resources[team]
		if not r then
			r = {}
			current.resources[team] = r
		end
		if r.frame ~= current.frame then
			r.frame = current.frame
			r.found = current.state:ResourcesAt(team, current.frame, r) ~= nil
		end
		if r.found then
			return r
		end
	end
	spring.GetTeamResources = function(team, resource)
		local r = sample(team)
		if r then
			local i = resource == "energy" and 5 or 0
			return r[i + 1], r[i + 2], r[i + 3], r[i + 4], 0, r[i + 5]
		end
		return 0, 0, 0, 0, 0, 0
	end
	spring.GetTeamRulesParam = function(team, key)
		if key == "mmLevel" then
			local r = sample(team)
			return r and r[11]
		end
		return Spring.GetTeamRulesParam(team, key)
	end
	local utilities = setmetatable({ GetTeamRealResources = spring.GetTeamResources }, { __index = BAR.Utilities })
	---@type table
	local private = {
		widget = {},
		widgetHandler = { AddAction = noop, RemoveAction = noop },
		WG = {
			FlowUI = WG.FlowUI,
			fonts = WG.fonts,
			playernames = WG.playernames,
			ignoredAccounts = WG.ignoredAccounts,
		},
		BAR = setmetatable({ Utilities = utilities }, { __index = BAR }),
		Spring = setmetatable(spring, { __index = Spring }),
	}
	setmetatable(private, { __index = widget })
	VFS.Include("luaui/Widgets/gui_advplayerslist.lua", private, VFS.ZIP)
	local native = private.widget ---@type Widget
	local modules = {}
	for i, name in ipairs(columns) do
		modules[name] = live.GetModuleActive(i)
	end
	current.columns = modules
	current.scale = live.GetScale()
	current.absolute = live.GetAbsoluteResbars()
	current.hideSpecs = live.GetAlwaysHideSpecs()
	local info = native:GetInfo() ---@type table
	native:SetConfigData({
		version = info.version,
		hasresetskill = true,
		customScale = current.scale,
		absoluteResbarValues = current.absolute,
		alwaysHideSpecs = current.hideSpecs,
		specListShow = not current.hideSpecs,
		m_active_Table = modules,
	})
	native:Initialize()
	-- CreateMainList counts enemies before SortList can lay out the second alliance.
	private.CreateMainList(false, false, false)
	private.SortList()
	private.SetModulesPositionX()
	current.widget = native
	current.refresh = private.doCreateLists
	current.livePosition = live.GetPosition
	local historicalPosition = private.WG.advplayerlist_api.GetPosition ---@type fun():table
	current.historicalPosition = historicalPosition
	current.position = function()
		local liveArea, historyArea = current.livePosition(), historicalPosition()
		return liveArea[1] > historyArea[1] and liveArea or historyArea
	end
	return current
end

local function updateList(row, state, frame, live)
	if
		not renderer
		or renderer.row ~= row
		or renderer.team ~= Spring.GetLocalTeamID()
		or renderer.live ~= live
		or settingsChanged(renderer, live)
	then
		discardRenderer()
		renderer = newRenderer(row, state, frame, live)
	end
	---@cast renderer -nil
	renderer.state, renderer.frame = state, frame
	local initial = not renderer.drawn
	if initial or math.floor(frame) ~= math.floor(renderer.drawn) then
		renderer.refresh(initial, initial or renderer.columns.income, true)
		renderer.drawn = frame
	end
end

function api.rosterAt(frame)
	for i = #rosterLog, 1, -1 do
		if rosterLog[i].frame <= frame then
			return rosterLog[i]
		end
	end
end

function api.prepare(state, frame, save, restore, release)
	restorePanel, releasePanel = restore, release
	awards.saved, list.saved = false, false
	awards.block, list.block = false, false
	local results = WG.awards
	if results then
		local w, h = Spring.GetViewGeometry()
		local scale = 0.75 + w * h / 7500000
		local extra = (results.traitor and results.traitor[1].score > 150000 and 100 or 0)
			+ (results.goldenCow and results.goldenCow[1].teamID ~= -1 and 100 or 0)
		local pw, ph = math.min(w, math.floor(880 * scale) + 4), math.min(h, math.floor((520 + extra) * scale) + 4)
		-- Include the lower edge of any live notification crossing the awards window.
		local left, bottom = math.floor((w - pw) / 2), math.floor((h - ph) / 2)
		local y = math.min(bottom, math.floor(h * 0.15))
		awards.bottom, awards.scale = bottom, scale
		save(awards, left, y, pw, ph + bottom - y)
	end
	local live = WG.advplayerlist_api
	if failed or not live or not live.GetPosition or not state.ResourcesAt or store ~= state.store then
		discardRenderer()
		return
	end
	local row = api.rosterAt(frame)
	if not row then
		discardRenderer()
		return
	end
	local ok, err = pcall(updateList, row, state, frame, live)
	if not ok then
		Spring.Echo("3D Rewind HUD", err)
		failed = true
		discardRenderer()
		return
	end
	---@cast renderer -nil
	local pos, shown = renderer.livePosition(), renderer.historicalPosition()
	if pos and pos[4] and shown and shown[4] then
		local x, y = math.max(0, math.min(pos[2], shown[2])), math.max(0, math.min(pos[3], shown[3]))
		list.saved = save(list, x, y, math.max(pos[4], shown[4]) - x, math.max(pos[1], shown[1]) - y)
		-- Music and game info sit directly on top of the player list.
		if list.saved and live.GetPosition == renderer.livePosition then
			live.GetPosition = renderer.position
		end
	end
end

-- Restoring consumes the saved texture. Keep the hit test active until the next draw.
local function cover(panel, restore)
	panel.block = panel.saved == true
	if panel.block then
		restore(panel)
	end
	return panel.block
end

function widget:DrawScreen()
	if not restorePanel then
		return
	end
	cover(awards, restorePanel)
	if renderer and cover(list, restorePanel) then
		renderer.widget:DrawScreen()
	end
end

local function inside(panel, x, y)
	return panel.block and x >= panel.x and x <= panel.x + panel.w and y >= panel.y and y <= panel.y + panel.h
end

function widget:MousePress(x, y, button)
	if button ~= 1 then
		return false
	end
	if inside(list, x, y) then
		return true
	end
	if inside(awards, x, y) then
		-- Only intercept the hidden Leave, Graphs and Close controls. Keep the camera usable.
		local right, top = awards.x + awards.w, awards.y + awards.h
		return (
			x > right - 265 * awards.scale
			and y >= awards.bottom + 40 * awards.scale
			and y <= awards.bottom + 80 * awards.scale
		) or (x > right - 45 * awards.scale and y > top - 40 * awards.scale)
	end
	return false
end

function widget:DrawWorldPreUnit()
	local capture = api.captureEdge ---@type (fun())?
	if capture then
		api.captureEdge = nil
		capture()
	end
end

function widget:Initialize()
	WG.rewind3dOverlay = api
	self:Update(0)
end

widget.ViewResize = discardRenderer
widget.FontsChanged = discardRenderer
widget.LanguageChanged = discardRenderer

function widget:Shutdown()
	api.close()
	WG.rewind3dOverlay = nil
end
