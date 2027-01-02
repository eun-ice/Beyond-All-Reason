local SpecEnv = VFS.Include("spec/support/spec_env.lua")

local function noop(...) end

-- Centres on the 1200 x 800 replay panel.
local playX, speedX, fastX, liveX = 340, 388, 776, 842

local function setupViewer(recording, prepare)
	local state = { density = 0.72, fullView = true, features = {} }
	local store = {
		GetRange = function()
			return 1, 1200
		end,
		Want = noop,
	}
	local history = {
		FEAT_CREATED = 1,
		FEAT_GONE = 2,
		F_RADAR = 1,
		newView = function()
			if recording then
				recording.store = store
				return recording
			end
			return {
				store = store,
				Materialize = function()
					return true
				end,
				outCount = 0,
				CollectFeatures = function()
					return { [2] = true }
				end,
				features = { { defID = 4, x = 10, z = 20, heading = 0 } },
				featureCount = 1,
			}
		end,
	}
	local graphics = setmetatable({
		GetSun = function(_, kind)
			if kind == "ground" then
				return state.density
			end
			return 1, 1, 1
		end,
		CreateTexture = function()
			return "scene"
		end,
		CreateShader = function()
			return 1
		end,
		GetUniformLocation = function(_, name)
			return name
		end,
		Uniform = function(name, ...)
			if name == "condition" then
				state.condition = { ... }
			elseif name == "gameFrame" then
				state.gameFrame = ...
			end
		end,
		BeginEnd = function(_, draw, ...)
			draw(...)
		end,
		FeatureShape = function(id)
			table.insert(state.features, id)
		end,
	}, {
		__index = function()
			return noop
		end,
	})
	local env = SpecEnv.new({
		widget = {},
		widgetHandler = {
			AddAction = function(_, name, action)
				assert.equal("rewind3d", name)
				state.toggle = action
			end,
			RemoveAction = noop,
		},
		gl = graphics,
		GL = {},
		UnitDefs = { { radius = 30, isBuilding = true, customParams = {} } },
		WeaponDefs = {},
		FeatureDefs = { { drawType = 0 }, { drawType = 0 }, { drawType = -1 }, { drawType = 0, radius = 3 } },
		Game = { gameSpeed = 30 },
		BAR = {
			I18N = function(key)
				return key
			end,
		},
		WG = { pipHistoryStore = store },
		includes = { ["luaui/Include/pip_history.lua"] = history },
		Spring = {
			GetGameFrame = function()
				return 1200
			end,
			GetIconData = noop,
			GetMouseState = function()
				return 0, 0
			end,
			TraceScreenRay = noop,
			SetConfigInt = noop,
			GetConfigInt = function(_, default)
				return default
			end,
			IsReplay = function()
				return true
			end,
			GetSpectatingState = function()
				return true, state.fullView
			end,
			IsGUIHidden = function()
				return false
			end,
			GetGaiaTeamID = function()
				return 99
			end,
			GetSelectedUnitsCount = function()
				return state.selected or 0
			end,
			GetUnitVelocity = function()
				return 0, 0, 0, state.speed or 0
			end,
			GetViewGeometry = function()
				return 1200, 800, 0, 0
			end,
			GetConfigFloat = function(_, default)
				return default
			end,
			GetGameState = noop,
			GetWind = function()
				return 1, 0, 0
			end,
			GetCameraState = function()
				return { name = "free" }
			end,
			GetCameraPosition = function()
				return 0, 500, 0
			end,
			GetUnitDefDimensions = function()
				return { maxy = 24 }
			end,
			GetTeamColor = function()
				return 0, 0, 1
			end,
			GetGroundHeight = function()
				return 0
			end,
			IsSphereInView = function()
				return true
			end,
			GetVisibleFeatures = function()
				return { 1, 2, 3 }
			end,
			GetFeatureDefID = function(id)
				return id
			end,
			SetSunLighting = function(settings)
				state.density = settings.groundShadowDensity
			end,
			Echo = noop,
		},
	})
	if prepare then
		prepare(env, store, state)
	end
	SpecEnv.include(env, "Widgets/community/gui_rewind_3d/gui_rewind_3d.lua")
	env.widget:Initialize()
	state.toggle()
	return env.widget, state, graphics, env
end

local function setupAnimation()
	local recording = {
		outCount = 1,
		outId = { 12 },
		outDef = { 1 },
		outTeam = { 3 },
		outFlags = { 0 },
		outX = { 50 },
		outZ = { 80 },
		uVX = { [12] = 0 },
		uVZ = { [12] = 0 },
		Materialize = function()
			return true
		end,
	}
	return setupViewer(recording, function(env, store, state)
		store.liveCount, store.liveList = 1, { 12 }
		store.tDef, store.tX, store.tZ = { [12] = 1 }, { [12] = 50 }, { [12] = 80 }
		env.UnitDefs[1] = { radius = 30, isBuilding = true, canAttack = true, speed = 0, customParams = {} }
		state.time, state.deleted, state.lists, state.static, state.reads = 900, {}, {}, 0, 0
		env.Spring.TraceScreenRay = noop
		env.Spring.GetGameFrame = function()
			return state.time
		end
		env.Spring.GetUnitDefID = function()
			if not state.dead then
				return 1
			end
		end
		env.Spring.GetUnitPieceList = function()
			return { "foot", "aim", "turret" }
		end
		env.Spring.GetUnitPieceInfo = function(_, p)
			return { isEmpty = p == 2 }
		end
		env.Spring.GetUnitPosition = function()
			return 50, 23, 80
		end
		env.Spring.GetGroundNormal = function()
			return 0, 1, 0
		end
		env.Spring.GetUnitHeading = function()
			return state.heading or (state.time == 900 and 32000 or -32000)
		end
		store.GetRange = function()
			return 1, state.last or 1200
		end
		state.view = recording
		env.Spring.GetUnitPieceMatrix = function(_, p)
			if state.blind then
				return
			end
			state.reads = state.reads + 1
			assert.is_false(state.dead == true)
			if p == 1 then
				local x = state.stride and state.stride[(state.time / 3) % 6 + 1] or state.time - 900
				return 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, 2, 3, 1
			end
			local angle = math.rad(state.time == 900 and 170 or -170)
			local c, s = math.cos(angle), math.sin(angle)
			return c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, 0, 10, 0, 1
		end
		local data = {}
		env.VFS.PackS16 = function(values)
			data[#data + 1] = { unpack(values) }
			return tostring(#data)
		end
		env.VFS.PackF32 = env.VFS.PackS16
		env.VFS.UnpackS16 = function(key)
			return data[tonumber(key)]
		end
		env.VFS.UnpackF32 = env.VFS.UnpackS16
		env.gl.CreateList = function(_, _, p)
			return state.fail == p and 0 or p
		end
		env.gl.DeleteList = function(id)
			state.deleted[#state.deleted + 1] = id
		end
		env.gl.Rotate = function(angle)
			state.angle = angle
		end
		env.gl.MultMatrix = function(matrix)
			state.matrix = matrix
		end
		env.gl.CallList = function(p)
			state.lists[p] = state.matrix
		end
		env.gl.UnitShape = function()
			state.static = state.static + 1
		end
	end)
end

local function setupMinimap(map)
	map.live, map.seeks = 1200, 0
	return setupViewer(nil, function(env, store)
		env.Spring.GetGameFrame = function()
			return map.live
		end
		store.feeder = 1
		env.WG.pip1 = {
			historySeek = function()
				error("unexpected seek on regular PIP")
			end,
		}
		env.WG.pip0 = {
			getHistoryEnabled = function()
				return true
			end,
			IsMinimized = function()
				return map.minimized
			end,
			historyGetView = function()
				return { store = store }
			end,
			historyGetLayout = function()
				return { visible = map.shown }
			end,
			historyGetState = function()
				return map.active, map.frame, map.playing
			end,
			historySeek = function(f, showStrip)
				assert.is_true(f < map.live - 1)
				if not map.active then
					map.playing = true
				end
				map.seeks = map.seeks + 1
				map.active, map.shown, map.frame = true, showStrip ~= false, f
			end,
			historyPlay = function(play)
				map.playing = play
			end,
			historyExit = function()
				map.active, map.playing = false, false
			end,
			historyShowStrip = function(show)
				map.shown = show
			end,
		}
	end)
end

describe("3D Rewind", function()
	it("uses the double rewind icon on the replay button", function()
		local w, state, graphics = setupViewer()
		state.toggle()
		local vertices = 0
		graphics.Vertex = function()
			vertices = vertices + 1
		end
		w:DrawScreen()
		assert.equal(6, vertices)
	end)

	it("drives the minimap from the 3D clock during playback and scrubbing, then restores live mode", function()
		local map = {}
		local widget = setupMinimap(map)
		assert.equal(900, map.frame)
		assert.is_false(map.shown)
		assert.is_false(map.playing)
		widget:Update(1)
		assert.equal(1, map.seeks)
		widget:MousePress(playX, 48, 1)
		widget:Update(1.05)
		assert.equal(931.5, map.frame)
		widget:MousePress(playX, 48, 3)
		widget:Update(2)
		assert.equal(871.5, map.frame)
		widget:MousePress(600, 42, 1)
		assert.is_true(map.frame < 871.5)
		widget:MouseMove(800)
		widget:MouseRelease()
		assert.is_false(map.active)
		map.live = 1210
		widget:Update(1)
		assert.equal(1200, map.frame)
		assert.is_false(map.playing)
		widget:KeyPress(27)
		assert.is_false(map.active)
		assert.is_false(map.shown)
	end)

	it("resumes a pre-existing minimap replay only with full vision", function()
		local map = { active = true, shown = true, frame = 123, playing = true }
		local widget, state = setupMinimap(map)
		assert.equal(900, map.frame)
		assert.is_false(map.shown)
		assert.is_false(map.playing)
		state.toggle()
		assert.equal(123, map.frame)
		assert.is_true(map.playing)
		assert.is_true(map.shown)
		state.toggle()
		state.fullView = false
		widget:Update(0)
		assert.is_false(map.active)
		assert.is_true(map.shown)
	end)

	it("leaves a minimized map alone and preserves an already visible live timeline", function()
		local map = { minimized = true, shown = true }
		local widget = setupMinimap(map)
		assert.equal(0, map.seeks)
		map.minimized = false
		widget:Update(0)
		assert.equal(900, map.frame)
		widget:Shutdown()
		assert.is_false(map.active)
		assert.is_true(map.shown)
	end)

	it("replays the recorded stride and turret turn after death in either direction", function()
		local widget, state = setupAnimation()
		state.toggle()
		widget:GameFrame(900)
		state.time = 903
		widget:GameFrame(903)
		state.dead = true
		state.toggle()
		widget:DrawPreDecals()
		assert.equal(0, state.lists[1][13])
		assert.is_nil(state.lists[2])
		assert.near(math.sin(math.rad(170)), state.lists[3][9], 1e-6)
		widget:MousePress(playX, 48, 1)
		widget:Update(0.05)
		widget:DrawPreDecals()
		assert.equal(1.5, state.lists[1][13])
		assert.equal(180, state.angle)
		assert.near(-1, state.lists[3][1], 1e-6)
		assert.near(0, state.lists[3][9], 1e-6)
		widget:Update(0.05)
		widget:DrawPreDecals()
		assert.equal(3, state.lists[1][13])
		assert.near(math.sin(math.rad(-170)), state.lists[3][9], 1e-6)
		widget:MousePress(playX, 48, 3)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.equal(0, state.lists[1][13])
		assert.equal(0, state.static)
		widget:Shutdown()
		assert.same({ 1, 3 }, state.deleted)
	end)

	it("refines nearby movement between PIP ticks and never interpolates into a reused ID", function()
		for _, replaced in ipairs({ false, true }) do
			local widget, state, graphics, env = setupAnimation()
			env.UnitDefs[1].speed, env.UnitDefs[1].isBuilding = 60, false
			env.Spring.GetUnitPosition = function()
				assert.is_false(state.dead == true)
				return state.time == 900 and 54.5 or 60.5, 0, 80
			end
			local pos = 0
			graphics.Translate = function(x, _, z)
				if z == 80 then
					pos = x
				end
			end
			widget:GameFrame(900)
			state.time = 903
			if replaced then
				widget:UnitCreated(12)
			end
			widget:GameFrame(903)
			state.dead = true
			widget:MousePress(playX, 48, 1)
			widget:Update(0.05)
			widget:DrawPreDecals()
			assert.near(replaced and 54.5 or 57.5, pos, 0.01)
			widget:MousePress(playX, 48, 3)
			widget:Update(0.05)
			widget:DrawPreDecals()
			assert.near(54.5, pos, 0.01)
		end
	end)

	it("replays elevated projectiles with a sloping trail and rejects a recycled weapon ID", function()
		local widget, state, graphics, env = setupAnimation()
		local store = state.view.store
		store.pF, store.pW = { [42000] = 899 }, { [42000] = 18 }
		env.Spring.GetProjectileDefID = function(id)
			assert.equal(42000, id)
			return 18
		end
		env.Spring.GetProjectilePosition = function()
			assert.is_false(state.dead == true)
			return 100, state.time == 900 and 250 or 220, 100
		end
		env.Spring.GetProjectileVelocity = function()
			return 5, -10, 0
		end
		local p = { id = 42000, weaponDefID = 18, x = 100, z = 100, dirX = 5, dirZ = 0, alpha = 1 }
		state.view.projectiles, state.view.projectileCount = { p }, 1
		local ys = {}
		local color = {}
		local reads = 0
		env.WeaponDefs[18] = setmetatable({}, {
			__index = function(_, key)
				if key == "visuals" then
					reads = reads + 1
					return { colorR = 0.2, colorG = 0.6, colorB = 1, smokeTrail = true }
				end
			end,
		})
		graphics.Color = function(r, g, b)
			if b == 1 and g == 0.6 then
				color = { r, g, b }
			end
		end
		graphics.Vertex = function(_, y, z)
			if z == 100 then
				ys[#ys + 1] = y
			end
		end
		widget:GameFrame(900)
		state.time = 903
		widget:GameFrame(903)
		state.dead = true
		widget:MousePress(playX, 48, 1)
		widget:Update(0.05)
		widget:DrawPreDecals()
		assert.equal(235, ys[2])
		assert.same({ 0.2, 0.6, 1 }, color)
		assert.is_true(ys[1] > ys[2])
		widget:Update(0.01)
		widget:DrawPreDecals()
		assert.equal(1, reads)
		ys = {}
		p.weaponDefID = 19
		widget:Update(0.05)
		widget:DrawPreDecals()
		assert.equal(16, ys[2])
	end)

	it("caps projectile sampling and discards fine paths when the viewed second is thinned", function()
		local widget, state, graphics, env = setupAnimation()
		local store = state.view.store
		store.pF, store.pW = {}, {}
		for id = 1, 180 do
			store.pF[id], store.pW[id] = 900, 3
		end
		local first, reads, y = nil, 0, 0
		env.Spring.GetProjectileDefID = function()
			return 3
		end
		env.Spring.GetProjectilePosition = function(id)
			first = first or id
			reads = reads + 1
			return 60, 230, 100
		end
		env.Spring.GetProjectileVelocity = function()
			return 5, 0, 0
		end
		env.Spring.GetLuaMemUsage = function()
			return 0, 0, 1320 * 1024
		end
		graphics.Vertex = function(_, height, z)
			if z == 100 then
				y = height
			end
		end
		widget:GameFrame(900)
		assert.equal(128, reads)
		state.view.projectiles = { { id = first, weaponDefID = 3, x = 60, z = 100, dirX = 5, dirZ = 0, alpha = 1 } }
		state.view.projectileCount = 1
		widget:DrawPreDecals()
		assert.equal(230, y)
		store.pF = {}
		widget:GameFrame(4500)
		widget:DrawPreDecals()
		assert.equal(16, y)
	end)

	it("replays aircraft height and bank without blending across a new lifetime", function()
		for _, replaced in ipairs({ false, true }) do
			local widget, state, graphics, env = setupAnimation()
			local def = env.UnitDefs[1]
			def.canFly, def.isBuilding, def.wantedHeight = true, false, 200
			local height, horizontal
			graphics.Translate = function(x, y, z)
				if z == 80 then
					height, horizontal = y, x
				end
			end
			env.Spring.GetUnitPosition = function()
				assert.is_false(state.dead == true)
				return state.time == 900 and 40 or 100, state.time == 900 and 12 or 112, 80
			end
			env.Spring.GetUnitDirection = function()
				assert.is_false(state.dead == true)
				if env.Spring.GetGameFrame() == 900 then
					return 0, 0, 1, -1, 0, 0, 0, 1, 0
				end
				return 0, 0, 1, 0, -1, 0, -1, 0, 0
			end
			widget:GameFrame(900)
			state.time = 915
			if replaced then
				widget:UnitCreated(12)
			end
			widget:GameFrame(915)
			state.dead = true
			widget:MousePress(playX, 48, 1)
			widget:Update(0.25)
			widget:DrawPreDecals()
			assert.equal(replaced and 12 or 62, height)
			assert.equal(replaced and 40 or 70, horizontal)
			assert.near(replaced and 1 or math.sqrt(0.5), state.matrix[1], 0.0001)
			assert.near(replaced and 0 or math.sqrt(0.5), state.matrix[2], 0.0001)
		end
	end)

	it("keeps a reused unit ID from blending with the previous pose", function()
		local widget, state = setupAnimation()
		widget:GameFrame(900)
		state.time = 903
		widget:UnitCreated(12)
		widget:GameFrame(903)
		widget:MousePress(playX, 48, 1)
		widget:Update(0.05)
		widget:DrawPreDecals()
		assert.equal(0, state.lists[1][13])
	end)

	it(
		"stands in the learned stance when the pose ring wraps, or the static model when a piece cannot be cached",
		function()
			local widget, state = setupAnimation()
			widget:GameFrame(900)
			state.time = 9900
			widget:GameFrame(9900)
			widget:DrawPreDecals()
			assert.equal(0, state.static)
			assert.equal(0, state.lists[1][13])
			assert.near(32000 * 360 / 65536, state.angle, 1e-6)
			widget, state = setupAnimation()
			state.fail = 3
			widget:GameFrame(900)
			widget:DrawPreDecals()
			assert.same({ 1 }, state.deleted)
			assert.is_true(state.static > 0)
			assert.same({}, state.lists)
		end
	)

	it("discards pose history on loss of full vision and stops sampling", function()
		local widget, state = setupAnimation()
		widget:GameFrame(900)
		assert.equal(2, state.reads)
		state.fullView = false
		widget:Update(0)
		widget:GameFrame(903)
		assert.equal(2, state.reads)
		state.fullView = true
		state.toggle()
		widget:DrawPreDecals()
		assert.equal(0, state.static)
		assert.equal(0, state.angle)
	end)

	it("walks a unit without a recorded pose through the cycle learned from its type", function()
		local widget, state, _, env = setupAnimation()
		env.UnitDefs[1].speed, env.UnitDefs[1].isBuilding = 60, false
		state.speed, state.stride = 2, { 0, 1, 2, 3, 2, 1 }
		for f = 930, 1062, 3 do
			state.time = f
			widget:GameFrame(f)
		end
		state.toggle()
		state.toggle()
		state.view.uVX[12] = 2
		state.view.Materialize = function(self, f)
			self.outX[1] = 50 + state.view.uVX[12] * (f - 900)
			return true
		end
		widget:DrawPreDecals()
		assert.equal(0, state.static)
		assert.equal(90, state.angle)
		assert.equal(2, state.lists[1][13])
		widget:MousePress(playX, 48, 1)
		widget:Update(0.05)
		widget:DrawPreDecals()
		assert.near(1.5, state.lists[1][13], 1e-6)
		state.toggle()
		state.toggle()
		state.view.uVX[12] = 0
		widget:DrawPreDecals()
		assert.equal(2, state.lists[1][13])
		assert.equal(0, state.angle)
	end)

	it("turns the weapon of an unposed unit to its recorded target and back to straight ahead", function()
		local widget, state, _, env = setupAnimation()
		env.UnitDefs[1].speed, env.UnitDefs[1].isBuilding, env.UnitDefs[1].weapons = 60, false, { {} }
		env.UnitDefs[1].maxWeaponRange = 200
		state.heading = 0
		widget:GameFrame(900)
		state.blind = true
		env.Spring.GetUnitWeaponTarget = function()
			if state.time < 1095 then
				return 2, false, { 150, 0, 80 }
			end
			return 0
		end
		for f = 1065, 1110, 15 do
			state.time = f
			widget:GameFrame(f)
		end
		state.last = 1380
		state.toggle()
		state.toggle()
		widget:DrawPreDecals()
		assert.equal(0, state.angle)
		assert.near(1, state.lists[3][9], 1e-6)
		assert.near(0, state.lists[3][11], 1e-6)
		assert.equal(1, state.lists[1][1])
		state.last = 1395
		state.toggle()
		state.toggle()
		widget:DrawPreDecals()
		assert.near(0, state.lists[3][9], 1e-6)
		assert.near(1, state.lists[3][11], 1e-6)
	end)

	it("opens via a small spectator icon while selected, hides for players and returns on Esc", function()
		local w, state, graphics, env = setupViewer(nil, function(e)
			e.Spring.IsReplay = function()
				return false
			end
		end)
		state.toggle()
		state.selected = 1
		assert.is_false(w:IsAbove(20, 100))
		assert.is_false(w:IsAbove(625, 35))
		assert.is_true(w:IsAbove(600, 35))
		assert.is_truthy(w:GetTooltip(600, 35):find("gui_rewind_3d.open"))
		local vertices = 0
		graphics.Vertex = function(_, _, _)
			vertices = vertices + 1
		end
		graphics.Text = function()
			error("no text on spectator button")
		end
		w:DrawScreen()
		assert.equal(6, vertices)
		assert.is_true(w:MousePress(600, 35, 1))
		assert.is_true(w:IsAbove(550, 35))
		assert.is_true(w:KeyPress(27))
		assert.is_false(w:IsAbove(550, 35))
		env.Spring.GetSpectatingState = function()
			return false, false
		end
		assert.is_false(w:IsAbove(600, 35))
		assert.is_false(w:MousePress(600, 35, 1))
	end)

	it("opens from the slot under the replay speed column unless units are selected", function()
		local widget, state = setupAnimation()
		state.toggle()
		assert.is_false(widget:IsAbove(600, 40))
		assert.is_true(widget:IsAbove(20, 100))
		state.selected = 1
		assert.is_false(widget:IsAbove(20, 100))
		state.selected = 0
		assert.is_true(widget:MousePress(20, 100, 1))
		assert.is_true(widget:IsAbove(600, 40))
	end)

	it("binds each model once per pass while keeping individual transforms and team colors", function()
		local recording = {
			outCount = 3,
			outId = { 12, 14, 15 },
			outDef = { 1, 2, 1 },
			outTeam = { 3, 4, 5 },
			outFlags = { 0, 0, 0 },
			outX = { 50, 80, 100 },
			outZ = { 80, 100, 110 },
			uVX = {},
			uVZ = {},
			Materialize = function()
				return true
			end,
		}
		local binds, drawn, current, x, color = {}, {}, nil, nil, nil
		local widget = setupViewer(recording, function(env)
			env.UnitDefs[2] = { radius = 30, isBuilding = true, customParams = {} }
			env.Spring.GetTeamColor = function(team)
				return team / 10, 0, 0
			end
			env.gl.Uniform = function(name, r)
				if name == "team" then
					color = r
				end
			end
			env.gl.Translate = function(px)
				x = px
			end
			env.gl.UnitShapeTextures = function(id, enable)
				if enable then
					assert.is_nil(current)
					current = id
					binds[id] = (binds[id] or 0) + 1
				else
					assert.equal(current, id)
					current = nil
				end
			end
			env.gl.UnitShape = function(id, team)
				assert.equal(id, current)
				drawn[team] = { id, x, color }
			end
		end)
		widget:DrawPreDecals()
		assert.same({ 1, 1 }, binds)
		assert.is_nil(current)
		assert.same({ [3] = { 1, 50, 0.3 }, [4] = { 2, 80, 0.4 }, [5] = { 1, 100, 0.5 } }, drawn)
		recording.outCount = 1
		binds, drawn = {}, {}
		widget:DrawPreDecals()
		assert.same({ 1 }, binds)
		assert.same({ [3] = { 1, 50, 0.3 } }, drawn)
	end)

	it("uses historical teams and definition icons at strategic zoom, falling back when zoomed in", function()
		local zoom = 6000
		local recording = {
			outCount = 2,
			outId = { 12, 14 },
			outDef = { 1, 2 },
			outTeam = { 3, 4 },
			outFlags = { 0, 0 },
			outX = { 50, 80 },
			outZ = { 80, 100 },
			uVX = { [12] = 0, [14] = 0 },
			uVZ = { [12] = 0, [14] = 0 },
			Materialize = function()
				return true
			end,
		}
		local widget, state = setupViewer(recording, function(env, _, ui)
			ui.drawn, ui.shapes = {}, {}
			env.UnitDefs[1].iconType = "bot"
			env.UnitDefs[2] = { radius = 30, isBuilding = true, customParams = {}, iconType = "tower" }
			env.Spring.GetCameraPosition = function()
				return 0, zoom, 0
			end
			env.Spring.GetIconData = function(name)
				return {
					size = 1,
					drawOrder = name == "bot" and 10 or 1,
					atlasTexCoords = { atlasIndex = name == "bot" and 1 or 0, x0 = 0.1, x1 = 0.2, y0 = 0.3, y1 = 0.4 },
				}
			end
			env.Spring.GetTeamColor = function(team)
				return team / 10, 0, 1
			end
			env.gl.GetMatrixData = function()
				return 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, zoom
			end
			env.gl.TextureInfo = function()
				return { xsize = 512 }
			end
			env.gl.Texture = function(tex)
				ui.bound = tex
			end
			env.gl.Color = function(r)
				ui.red = r
			end
			env.gl.TexRect = function(_, _, _, _, x, y)
				if ui.bound == "$icons" or ui.bound == "$icons1" then
					ui.drawn[#ui.drawn + 1] = { ui.bound, ui.red, x, y }
				end
			end
			env.gl.UnitShape = function(id)
				ui.shapes[#ui.shapes + 1] = id
			end
		end)
		widget:DrawPreDecals()
		widget:DrawScreen()
		assert.same({ { "$icons", 0.4, 0.1, 0.4 }, { "$icons1", 0.3, 0.1, 0.4 } }, state.drawn)
		assert.same({}, state.shapes)
		state.drawn = {}
		zoom = 500
		widget:DrawPreDecals()
		widget:DrawScreen()
		assert.same({}, state.drawn)
		assert.same({ 1, 2 }, state.shapes)
	end)

	it("only drops icon-covered models in a large army at strategic zoom", function()
		local zoom = 4000
		local recording = {
			outCount = 2,
			outId = { 1, 2 },
			outDef = { 1, 2 },
			outTeam = { 3, 4 },
			outFlags = { 0, 0 },
			outX = { 50, 80 },
			outZ = { 80, 100 },
			uVX = {},
			uVZ = {},
			Materialize = function()
				return true
			end,
		}
		local drawn = {}
		local widget = setupViewer(recording, function(env)
			env.UnitDefs[1].radius = 34
			env.UnitDefs[2] = { radius = 70, isBuilding = true, customParams = {} }
			env.Spring.GetCameraPosition = function()
				return 0, zoom, 0
			end
			env.Spring.GetIconData = function()
				return { size = 1, atlasTexCoords = { atlasIndex = 0 } }
			end
			env.gl.GetMatrixData = function()
				return 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, zoom
			end
			env.gl.TextureInfo = function()
				return { xsize = 512 }
			end
			env.gl.UnitShape = function(id)
				drawn[#drawn + 1] = id
			end
		end)
		widget:DrawPreDecals()
		assert.same({ 1, 2 }, drawn)
		drawn = {}
		for i = 3, 2000 do
			recording.outId[i], recording.outDef[i], recording.outFlags[i] = i, 1, 1
		end
		recording.outCount = 2000
		zoom = 4001
		widget:DrawPreDecals()
		assert.same({ 2 }, drawn)
		drawn, zoom = {}, 500
		widget:DrawPreDecals()
		assert.same({ 1, 2 }, drawn)
	end)

	it("replays filtered chat at its game time without forwarding or saving private lines", function()
		local now, hidden, typing, printed, processor = 800, false, false, {}, nil
		local widget, state = setupViewer(nil, function(env)
			env.Spring.GetGameFrame = function()
				return now
			end
			env.WG.chat = {
				addChatProcessor = function(_, callback)
					processor = callback
				end,
				removeChatProcessor = function()
					processor = nil
				end,
				getHide = function()
					return hidden
				end,
				setHide = function(value)
					hidden = value
				end,
				isInputActive = function()
					return typing
				end,
			}
			env.WG.fonts = {
				getFont = function()
					return {
						Begin = noop,
						End = noop,
						SetTextColor = noop,
						WrapText = function(_, text)
							return text, 1
						end,
						Print = function(_, text)
							printed[#printed + 1] = text
						end,
					}
				end,
			}
		end)
		assert.is_function(processor)
		---@cast processor function
		assert.equal("hold", processor(now, 1, "Alice", "A", "hold", 1, false))
		widget:AddConsoleLine("<Alice> hold")
		processor(now, 1, "Alice", "A", "secret", 2, false)
		widget:AddConsoleLine("<Alice> Private: secret")
		processor(now, 1, "Alice", "A", "secret", 2, false)
		processor(now, 2, "Alice", "A", "muted", 3, true)
		widget:AddConsoleLine("[Alice] muted")
		now = 930
		processor(now, 3, "Alice", "A", "bridge", 4, false)
		widget:AddConsoleLine("Alice added point: bridge")
		widget:DrawPreDecals()
		widget:DrawScreen()
		assert.is_true(hidden)
		widget:DrawScreenPost()
		assert.is_false(hidden)
		assert.same({ "00:26", "A  hold" }, printed)
		printed = {}
		widget:MousePress(playX, 48, 1)
		widget:Update(1.05)
		widget:DrawPreDecals()
		widget:DrawScreen()
		widget:DrawScreenPost()
		assert.same({ "00:26", "A  hold", "00:31", "A  *  bridge" }, printed)
		typing, printed = true, {}
		widget:DrawScreen()
		assert.is_false(hidden)
		assert.same({}, printed)
		typing, hidden = false, true
		widget:DrawScreen()
		widget:DrawScreenPost()
		assert.is_true(hidden)
		state.fullView = false
		widget:Update(0)
		assert.is_nil(processor)
	end)

	it("replays the roster before resignation with the user's columns and protects hidden award buttons", function()
		local f, resigned, full, showIncome = 10, false, true, true
		local fps, clock, refreshes = {}, "", 0
		local settings = { m_active_Table = {}, customScale = 1, absoluteResbarValues = false, alwaysHideSpecs = false }
		local snapshot = {} ---@type table
		local function livePosition()
			return { 90, 1000, 0, 1200 }
		end
		local live = {
			GetPosition = livePosition,
			GetModuleActive = function(i)
				return i == 9 or i == 10 or i == 11 and showIncome
			end,
			GetScale = function()
				return 1.2
			end,
			GetAlwaysHideSpecs = function()
				return true
			end,
			GetAbsoluteResbars = function()
				return true
			end,
		}
		local store = {}
		local env = SpecEnv.new({
			widget = {},
			BAR = { Utilities = {} },
			Game = { gameSpeed = 30 },
			WG = { advplayerlist_api = live, pipHistoryStore = store, awards = {} },
			Spring = {
				GetSpectatingState = function()
					return true, full
				end,
				GetGameFrame = function()
					return f
				end,
				GetViewGeometry = function()
					return 1200, 800
				end,
				GetLocalTeamID = function()
					return 1
				end,
				GetPlayerList = function()
					return { 5, 6 }
				end,
				GetTeamList = function()
					return { 1, 2 }
				end,
				GetPlayerInfo = function(id)
					return "Player", true, id == 6 and resigned, id - 4
				end,
				GetTeamInfo = function(id)
					return id, id + 4, id == 2 and resigned
				end,
			},
			includes = {
				["luaui/Widgets/gui_advplayerslist.lua"] = function(_, private)
					private.widget.GetInfo = function()
						return { version = 46 }
					end
					private.widget.SetConfigData = function(_, data)
						settings = data
					end
					private.widget.Initialize = function()
						private.WG.advplayerlist_api = {
							GetPosition = function()
								return { 150, 1000, 0, 1200 }
							end,
						}
					end
					private.widget.Shutdown = noop
					private.widget.FpsEvent = function(_, id, value)
						fps[id] = value
					end
					private.CreateMainList, private.SortList, private.SetModulesPositionX = noop, noop, noop
					private.doCreateLists = function()
						refreshes = refreshes + 1
					end
					private.widget.DrawScreen = function()
						local sp = private.Spring
						snapshot = {
							players = sp.GetPlayerList(2, true),
							dead = select(3, sp.GetTeamInfo(2)),
							metal = sp.GetTeamResources(2, "metal"),
							energy = sp.GetTeamResources(2, "energy"),
							conversion = sp.GetTeamRulesParam(2, "mmLevel"),
						}
					end
				end,
			},
		})
		SpecEnv.include(env, "Widgets/community/gui_rewind_3d/gui_rewind_3d_hud.lua")
		local overlay = env.widget
		overlay:Initialize()
		local captures = 0
		env.WG.rewind3dOverlay.captureEdge = function()
			captures = captures + 1
		end
		overlay:DrawWorldPreUnit()
		overlay:DrawWorldPreUnit()
		assert.equal(1, captures)
		local state = {
			store = store,
			ResourcesAt = function(_, team, at, r)
				r[1], r[6], r[11] = at + team, at * team, 0.65
				return r
			end,
		}
		local function render(at, rate)
			snapshot = {}
			env.WG.rewind3dOverlay.prepare(state, at, function(panel, x, y, w, h)
				panel.x, panel.y, panel.w, panel.h, panel.saved = x, y, w, h, true
				return true
			end, noop, noop, rate)
			overlay:DrawScreen()
		end
		local hud = env.WG.rewind3dOverlay
		overlay:FpsEvent(6, 68)
		f = 25
		overlay:FpsEvent(6, 43)
		f, resigned = 40, true
		overlay:TeamDied(2)
		local ahead = hud.snapshot(40)
		assert.is_false(env.WG.rewind3dOverlay.rosterAt(39).players[6][3])
		assert.is_true(env.WG.rewind3dOverlay.rosterAt(40).players[6][3])
		render(39)
		assert.same({ players = { 6 }, dead = false, metal = 41, energy = 78, conversion = 0.65 }, snapshot)
		assert.equal(43, fps[6])
		render(16)
		assert.equal(68, fps[6])
		local count = refreshes
		render(17, 1)
		assert.equal(count, refreshes)
		render(17, 0)
		assert.equal(count + 1, refreshes)
		assert.is_true(settings.m_active_Table.resources and settings.m_active_Table.income)
		assert.is_true(settings.absoluteResbarValues and settings.alwaysHideSpecs)
		assert.equal(1.2, settings.customScale)
		assert.equal(150, live.GetPosition()[1])
		assert.is_true(overlay:MousePress(890, 225, 1))
		assert.is_false(overlay:MousePress(100, 50, 1))
		showIncome = false
		render(40)
		assert.is_false(settings.m_active_Table.income)
		assert.same({}, snapshot.players)
		assert.is_true(snapshot.dead)
		assert.equal(0, snapshot.metal)
		render(15)
		assert.equal(17, snapshot.metal)
		-- Long seeks use a separate, read-only PIP store for the same replay.
		local disk = {
			store = { rewindCache = {} },
			ResourcesAt = function(_, team, at, r)
				r[1], r[6], r[11] = at + team + 100, at * team, 0.3
				return r
			end,
		}
		local memory = state
		state = disk
		render(15)
		assert.same({ players = { 6 }, dead = false, metal = 117, energy = 30, conversion = 0.3 }, snapshot)
		render(40)
		assert.is_true(snapshot.dead)
		assert.same({}, snapshot.players)
		state = { store = {}, ResourcesAt = disk.ResourcesAt }
		render(15)
		assert.same({}, snapshot)
		state = memory
		render(15)
		assert.equal(17, snapshot.metal)
		full = false
		overlay:Update(0)
		assert.equal(livePosition, live.GetPosition)
		assert.is_false(overlay:MousePress(890, 225, 1))
		full = true
		overlay:Update(0)
		render(15)
		assert.same({}, snapshot)
		-- A reopened replay can show a cached resignation before the
		-- background simulation has observed it.
		f, resigned = 10, false
		overlay:Update(0)
		state = disk
		disk.store.rewindCache.roster = function()
			return ahead
		end
		env.WG.displayinfo = {
			GetPosition = function()
				return { 192, 1000, 170, 1200, 1 }
			end,
		}
		env.WG.FlowUI = { Draw = { Element = noop } }
		env.WG.fonts = {
			getFont = function()
				return {
					Begin = noop,
					End = noop,
					SetOutlineColor = noop,
					Print = function(_, value)
						clock = value
					end,
				}
			end,
		}
		env.Spring.GetFPS = function()
			return 60
		end
		env.gl = { Color = noop }
		render(6000)
		assert.matches("3:20    x0.00", clock, 1, true)
		assert.is_true(snapshot.dead)
		assert.equal(43, fps[6])
		assert.same({}, snapshot.players)
		assert.is_false(hud.rosterAt(10).players[6][3])
		overlay:Shutdown()
		assert.is_nil(env.WG.rewind3dOverlay)
	end)

	it("covers only active spectator vote banners, including results, until expiry or exit", function()
		local now, patches = 1, {}
		local widget, state, graphics = setupViewer(nil, function(env)
			env.os = {
				clock = function()
					return now
				end,
			}
			env.WG.topbar = {
				GetPosition = function()
					return { 100, 750, 1100, 800 }
				end,
			}
		end)
		widget:DrawPreDecals()
		graphics.TexRect = function(x, y, right, top)
			if top == 750 then
				patches[#patches + 1] = { x, y, right, top }
			end
		end
		local function render()
			patches = {}
			widget:DrawScreen()
			widget:DrawScreenPost()
			return patches
		end
		widget:AddConsoleLine('<Player> called a vote for command "stop"')
		assert.same({}, render())
		widget:AddConsoleLine('[f=900] > host * Player called a vote for command "stop" [!vote y, !vote n]')
		local banner = render()
		assert.equal(1, #banner)
		assert.equal(600, banner[1][1])
		assert.is_true(banner[1][2] > 700 and banner[1][3] < 900)
		now = 60
		widget:AddConsoleLine('> host * Vote in progress: "stop" [y:1/4, n:1/3] (43s remaining)')
		now = 80
		assert.same(banner, render())
		widget:AddConsoleLine('> host * Vote for command "stop" passed.')
		assert.same(banner, render())
		now = 85
		assert.same({}, render())
		widget:AddConsoleLine('> host * Player called a vote for command "stop"')
		state.toggle()
		assert.same({}, render())
	end)

	it("uses the watched team's PIP resources and historical alliance totals and restores the top bar", function()
		local bars, indicators, sampled, displayed = true, false, 12, {}
		local sliders, positions = {}, {}
		local recording = {
			outCount = 3,
			outId = { 12, 14, 16 },
			outDef = { 1, 1, 1 },
			outFlags = { 0, 0, 0 },
			outTeam = { 3, 4, 3 },
			outBuild = { 1, 1, 0.6 },
			outX = { 50, 80, 90 },
			outZ = { 80, 100, 160 },
			Materialize = function()
				return true
			end,
			ResourcesAt = function(_, team, f)
				assert.equal(900, f)
				return { team * 10, 300, 11, team, 0.95, 750, 900, 45, 99, 0.8, 0.4 }
			end,
		}
		local widget, state = setupViewer(recording, function(env)
			env.Spring.GetLocalTeamID = function()
				return 4
			end
			env.Spring.GetCameraRotation = function()
				return 0, 0, 0
			end
			env.Spring.GetAllyTeamList = function()
				return { 4, 3, 99 }
			end
			env.Spring.GetTeamList = function(id)
				return { id }
			end
			env.Spring.GetTeamStartPosition = function(id)
				return id, 0, 0
			end
			env.Spring.GetTeamResourceStats = function(id)
				return 0, sampled + id, 7
			end
			env.Spring.GetTeamDamageStats = function(id)
				return sampled * id
			end
			env.Spring.IsSphereInView = function()
				return false
			end
			env.UnitDefs[1].metalCost, env.UnitDefs[1].speed, env.UnitDefs[1].weapons = 85, 10, { {} }
			env.WG.topbar = {
				GetPosition = function()
					return { 0, 750, 1200, 800 }
				end,
				getResourceBarsVisible = function()
					return bars
				end,
				setResourceBarsVisible = function(value)
					bars = value
				end,
				getIndicatorsVisible = function()
					return indicators
				end,
				setIndicatorsVisible = function(value)
					indicators = value
				end,
			}
			env.WG.spectator_hud = {
				getWidgetSize = function()
					return 1
				end,
				getConfig = function()
					return 4
				end,
				getMetricEnabled = function(key)
					return key == "armyValue" or key == "metalProduced" or key == "damageDealt"
				end,
			}
			env.WG.FlowUI = {
				Draw = {
					Element = noop,
					RectRound = noop,
					SliderKnob = function(x)
						sliders[#sliders + 1] = x
					end,
				},
			}
			env.gl.Text = function(text, x)
				positions[text] = x
				displayed[#displayed + 1] = text
			end
		end)
		assert.is_false(bars)
		widget:GameFrame(900)
		sampled = 66
		widget:GameFrame(930)
		widget:DrawPreDecals()
		widget:DrawScreen()
		displayed = {}
		widget:DrawScreenPost()
		assert.same({
			"40",
			"300",
			"-11",
			"+4",
			"750",
			"900",
			"-45",
			"+99",
			"MP",
			"15",
			"6%",
			"16",
			"AV",
			"85",
			"0%",
			"85",
			"Dmg",
			"36",
			"33%",
			"48",
		}, displayed)
		assert.equal(3, #sliders)
		assert.is_true(sliders[1] < sliders[2] and sliders[2] < sliders[3])
		assert.is_true(positions["33%"] < positions["6%"] and positions["6%"] < positions["0%"])
		state.fullView = false
		widget:Update(0)
		assert.is_true(bars)
		assert.is_false(indicators)
	end)

	it("freezes clean terrain and depth while the replay advances, refreshing both after a camera move", function()
		local cameraX, cameraY = 0, 0
		local widget, state, graphics = setupViewer(nil, function(env)
			env.Game.mapSizeX, env.Game.mapSizeZ = 4096, 4096
			env.Spring.GetCameraState = function()
				return { name = "ta", height = 500 }
			end
			env.Spring.GetCameraPosition = function()
				return cameraX, cameraY, 0
			end
		end)
		local images, copies, deleted = 0, {}, {}
		local capturedHeights = 0
		graphics.Texture = function(_, tex)
			return tex == "$heightmap"
		end
		graphics.RenderToTexture = function()
			capturedHeights = capturedHeights + 1
		end
		graphics.GetMatrixData = function()
			return 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, cameraX, cameraY, 0, 1
		end
		graphics.CreateTexture = function()
			images = images + 1
			return "image" .. images
		end
		graphics.CopyToTexture = function(texture)
			copies[texture] = (copies[texture] or 0) + 1
		end
		graphics.DeleteTexture = function(texture)
			deleted[texture] = true
		end
		assert.is_true(widget:GetInfo().layer > 999)
		widget:DrawPreDecals()
		cameraY = 40
		widget:UnsyncedHeightMapUpdate()
		widget:Update(1)
		widget:DrawPreDecals()
		assert.same({ image1 = 1, image2 = 1, image3 = 1 }, copies)
		widget:MousePress(playX, 48, 1)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.equal(903, state.gameFrame)
		assert.same({ image1 = 2, image2 = 1, image3 = 1 }, copies)
		assert.equal(1, capturedHeights)
		cameraX = 5
		widget:DrawPreDecals()
		assert.equal(2, capturedHeights)
		assert.same({ image1 = 3, image2 = 2, image3 = 2 }, copies)
		widget:KeyPress(27)
		assert.same({ image1 = true, image2 = true, image3 = true, image4 = true, image5 = true }, deleted)
	end)

	it("plays recorded shots, wet impacts and the announcer once when crossing their frame forwards", function()
		local now, calls, stopped, captions = 902, {}, {}, {}
		local function forward(text)
			captions[#captions + 1] = text
		end
		local messages = { addMessage = forward }
		local volume = { snd_volgeneral = 60, snd_volbattle = 50, snd_volui = 80 }
		local widget, state = setupViewer(nil, function(env)
			env.Spring.GetGameFrame = function()
				return now
			end
			env.Spring.GetConfigInt = function(k, default)
				return volume[k] or default
			end
			env.Spring.SetConfigInt = function(k, v)
				volume[k] = v
			end
			env.Spring.GetConfigString = function()
				return "en/test"
			end
			env.Spring.GetGroundHeight = function()
				return -30
			end
			env.Spring.PlaySoundFile = function(...)
				calls[#calls + 1] = { ... }
			end
			env.Spring.StopSoundByFilename = function(name, channel)
				stopped[name] = channel
			end
			env.WeaponDefs[3] = {
				type = "Cannon",
				fireSound = { { name = "shot", volume = 2 } },
				hitSound = { { name = "hit", volume = 1 }, { name = "splash", volume = 4 } },
			}
			env.WG.messages = messages
			env.WG.notifications = {
				getSpoken = function()
					return true
				end,
				getVolume = function()
					return 0.5
				end,
				getNotificationList = function()
					return { { "NukeLaunched", true, "nuke", 1 } }
				end,
			}
			env.VFS.DirList = function()
				return { "file" }
			end
			env.VFS.FileExists = function(path)
				return path == "sounds/voice/en/test/NukeLaunched1.wav"
			end
		end)
		state.toggle()
		widget:BarrelfireBatch({ 10, 12, 20, 3, 111, 10, 12, 20, 3, 111 }, 10)
		now = 904
		messages.addMessage("nuke")
		now = 905
		widget:VisibleExplosionBatch({ 90, -1, 50, 3, 111 }, 5)
		now = 1200
		state.toggle()
		widget:DrawPreDecals()
		assert.same({}, calls)
		widget:MousePress(playX, 48, 1)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.same({ { "shot", 1, 10, 12, 20 } }, calls)
		widget:Update(0.1)
		widget:DrawPreDecals()
		widget:DrawPreDecals()
		assert.same({ "sounds/voice/en/test/NukeLaunched1.wav", 0.4 }, calls[2])
		assert.same({ "splash", 2, 90, -1, 50 }, calls[3])
		assert.equal(3, #calls)
		widget:MousePress(playX, 48, 3)
		widget:Update(0.2)
		widget:DrawPreDecals()
		assert.equal(0, volume.snd_volgeneral)
		assert.equal("general", stopped.shot)
		assert.equal(3, #calls)
		widget:MousePress(playX, 48, 3)
		widget:Update(0.2)
		widget:DrawPreDecals()
		assert.equal(6, #calls)
		widget:MousePress(600, 42, 1)
		widget:MouseMove(800)
		widget:MouseRelease()
		widget:DrawPreDecals()
		assert.equal(6, #calls)
		assert.same({ "nuke" }, captions)
		widget:Shutdown()
		assert.equal(forward, messages.addMessage)
		assert.equal(60, volume.snd_volgeneral)
	end)

	it("filters uncaptioned announcements and forgets them on vision loss", function()
		local now, spoken, count = 901, false, 0
		local widget, state = setupViewer(nil, function(env)
			env.Spring.GetGameFrame = function()
				return now
			end
			env.Spring.GetConfigString = function()
				return "en/test"
			end
			env.Spring.PlaySoundFile = function()
				count = count + 1
			end
			env.WG.notifications = {
				getNotificationList = function()
					return {}
				end,
				getMessages = function()
					return false
				end,
				getSpoken = function()
					return spoken
				end,
				getVolume = function()
					return 1
				end,
				getNotificationNeutralCommanderDied = function()
					return true
				end,
			}
			env.VFS.DirList = function()
				return { "file" }
			end
			env.VFS.FileExists = function()
				return true
			end
		end)
		widget:NotificationEvent("NeutralCommanderDied 2 y")
		spoken, now = true, 902
		widget:NotificationEvent("NeutralCommanderDied 2")
		now = 904
		widget:NotificationEvent("NeutralCommanderDied 2 y")
		now = 1200
		widget:MousePress(playX, 48, 1)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.equal(0, count)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.equal(1, count)
		state.fullView = false
		widget:Update(0)
		state.fullView = true
		state.toggle()
		widget:MousePress(playX, 48, 1)
		widget:Update(0.2)
		widget:DrawPreDecals()
		assert.equal(1, count)
	end)

	it("tracks projectile launches, ignores course changes and skips stale audio after a long render gap", function()
		local calls = {}
		local recording = {
			outCount = 0,
			Materialize = function()
				return true
			end,
			projectileCount = 1,
			projectiles = { { id = 10, weaponDefID = 2, x = 3, z = 6, dirX = 1, dirZ = 1, alpha = 1 } },
			explosionCount = 1,
			explosions = { { frame = 902, x = 10, z = 20, weaponDefID = 2 } },
		}
		local widget = setupViewer(recording, function(env)
			env.WeaponDefs[2] = {
				type = "MissileLauncher",
				fireSound = { { name = "launch", volume = 1 } },
				hitSound = {
					{ name = "hit", volume = 1 },
				},
			}
			env.Spring.PlaySoundFile = function(name)
				calls[#calls + 1] = name
			end
		end)
		widget:DrawPreDecals()
		widget:MousePress(playX, 48, 1)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.same({ "hit" }, calls)
		recording.projectiles[1].id = 20
		widget:Update(0.1)
		widget:DrawPreDecals()
		recording.projectiles[1].x = 16
		widget:Update(0.1)
		widget:DrawPreDecals()
		recording.explosions[1].frame = 930
		widget:Update(1)
		widget:DrawPreDecals()
		assert.same({ "hit", "launch" }, calls)
	end)

	it("mutes live channels in memory through zoom changes and restores them on exit", function()
		local volume = { snd_volgeneral = 64, snd_volunitreply = 32, snd_volui = 43, snd_volbattle = 71 }
		local widget, state, graphics = setupViewer(nil, function(env)
			env.Spring.GetConfigInt = function(key, default)
				return volume[key] or default
			end
			env.Spring.SetConfigInt = function(key, value, overlay)
				assert.is_true(overlay)
				assert.is_not_nil(volume[key])
				volume[key] = value
			end
		end)
		assert.same({ snd_volgeneral = 0, snd_volunitreply = 0, snd_volui = 0, snd_volbattle = 0 }, volume)
		volume.snd_volbattle = 42
		widget:Update(0.2)
		assert.equal(0, volume.snd_volbattle)
		volume.snd_volui = 30
		widget:KeyPress(27)
		assert.same({ snd_volgeneral = 64, snd_volunitreply = 32, snd_volui = 30, snd_volbattle = 42 }, volume)
		state.toggle()
		graphics.CreateTexture = noop
		widget:DrawPreDecals()
		assert.equal(64, volume.snd_volgeneral)
		state.toggle()
		widget:Shutdown()
		assert.equal(30, volume.snd_volui)
	end)

	it("uses recorded extractors for spot occupancy in both directions and respects map settings", function()
		local recording = {
			outId = { 12, 14 },
			outDef = { 1, 2 },
			outFlags = { 0, 0 },
			outTeam = { 1, 1 },
			outX = { 265, 1010 },
			uVX = { [12] = 0, [14] = 0 },
			uVZ = { [12] = 0, [14] = 0 },
			outZ = { 300, 500 },
			Materialize = function(self, f)
				self.outCount = f > 910 and 2 or 0
				return true
			end,
		}
		local drawn, metalOnly = {}, false
		local widget = setupViewer(recording, function(env)
			env.Game.extractorRadius = 64
			env.UnitDefs[1].extractsMetal = 0.001
			env.UnitDefs[2] = { needGeo = true, radius = 30, isBuilding = true, customParams = {} }
			env.WG.resource_spot_finder = {
				allMetalSpots = { { x = 250, z = 300, minX = 230, maxX = 270, minZ = 280, maxZ = 320, worth = 2000 } },
				allGeoSpots = { { x = 1000, z = 500 } },
			}
			env.WG.metalspots = {
				getShowValue = function()
					return true
				end,
				getMetalViewOnly = function()
					return metalOnly
				end,
			}
			env.WG.geothermalspots = {}
			env.Spring.GetMapDrawMode = function()
				return "normal"
			end
			env.Spring.GetLocalTeamID = function()
				return 1
			end
			env.Spring.GetTeamInfo = function()
				return 1, 0, false, false, "", 1, 1.5
			end
			env.gl.CreateList = function(_, geo)
				return geo and 2 or 1
			end
			env.gl.CallList = function(id)
				drawn[#drawn + 1] = id
			end
			env.gl.Text = function(value)
				drawn[#drawn + 1] = value
			end
		end)
		widget:DrawPreDecals()
		assert.same({ 1, 1, "3.0", 2, 2 }, drawn)
		drawn = {}
		widget:MousePress(playX, 48, 1)
		widget:Update(1)
		widget:DrawPreDecals()
		assert.same({}, drawn)
		widget:MousePress(playX, 48, 3)
		widget:Update(1)
		widget:DrawPreDecals()
		assert.same({ 1, 1, "3.0", 2, 2 }, drawn)
		drawn, metalOnly = {}, true
		widget:DrawPreDecals()
		assert.same({ 2, 2 }, drawn)
	end)

	it("bridges the interval between live reclaim and the next PIP tick", function()
		local widget, state, graphics, env = setupViewer(nil, function(e)
			e.FeatureDefs[4].name = "rock"
			e.Spring.GetGroundNormal = function()
				return 0, 0.8, 0.6
			end
			e.Spring.GetVectorFromHeading = function()
				return 1, 0
			end
		end)
		local store = env.WG.pipHistoryStore
		local placement, slope, heading = nil, 0, 0
		graphics.Rotate = function(angle, x, y)
			if x == 0.6 then
				slope = angle
			end
			if y == 1 then
				heading = angle
			end
		end
		graphics.Translate = function(x, y, z)
			if x == 35 then
				placement = { x, y, z }
			end
		end
		-- A new wreck has replaced the missing rock in the live view. An already
		-- recorded feature and a short-lived wreck must not be restored twice.
		store.pendingEv = {
			{ 2, 5, 4, 35.2, 64.8, 32768, 1190 },
			{ 1, 1, 1, 10, 20, 32768, 1191 },
			{ 2, 2, 2, 10, 20, 32768, 1192 },
			{ 1, 8, 1, 10, 20, 32768, 1193 },
			{ 2, 8, 1, 10, 20, 32768, 1194 },
			{ 2, 9, 1, 10, 20, 32768, 1195 },
		}
		store.pendingEvN = 5
		widget:DrawPreDecals()
		assert.same({ 4, 4 }, state.features)
		assert.same({ 35, 0, 65 }, placement)
		assert.near(36.87, slope, 0.01)
		assert.near(90, heading, 0.01)
		-- PIP keeps the old event tables around for reuse after a tick.
		store.pendingEvN, state.features = 0, {}
		widget:DrawPreDecals()
		assert.same({ 1, 4 }, state.features)
	end)

	it("labels a historical commander after its live unit is gone and respects the name tag setting", function()
		local widget, state, _, env = setupAnimation()
		state.dead = true
		env.UnitDefs[1].customParams.iscommander = "1"
		local printed = {}
		env.WG.nametags = {}
		env.WG.rewind3dOverlay = {
			rosterAt = function(f)
				assert.is_true(f < 1200)
				return {
					ids = { 4, 5 },
					players = { [4] = { "Spec", true, true, 3 }, [5] = { "Commander", true, false, 3 } },
				}
			end,
		}
		env.BAR.Utilities = { Color = {
			ColorIsDark = function()
				return true
			end,
		} }
		env.Spring.GetGameRulesParam = noop
		env.Spring.WorldToScreenCoords = function(x, _y, z)
			assert.same({ 50, 80 }, { x, z })
			return 450, 370, 0.5
		end
		local font = {
			Begin = noop,
			End = noop,
			SetTextColor = noop,
			SetOutlineColor = noop,
			Print = function(_, name, x, y)
				printed[#printed + 1] = { name, x, y }
			end,
		}
		env.WG.fonts = {
			getFont = function(_, _, outline)
				if outline then
					return font
				end
			end,
		}
		widget:DrawPreDecals()
		widget:DrawScreen()
		env.WG.nametags = nil
		widget:DrawScreen()
		assert.same({ { "Commander", 450, 370 } }, printed)
		-- An early cached view can precede the first roster snapshot.
		env.WG.nametags, env.WG.rewind3dOverlay = {}, nil
		env.Spring.GetPlayerList = function(team)
			assert.equal(3, team)
			return { 5 }
		end
		env.Spring.GetPlayerInfo = function()
			return "Player", true, false, 3
		end
		env.WG.playernames = {
			getPlayername = function(id)
				return "Alias" .. id
			end,
		}
		widget:DrawScreen()
		assert.same({ "Alias5", 450, 370 }, printed[2])
	end)

	it("draws unchanged and historical features even without units", function()
		local widget, state = setupViewer()
		widget:DrawPreDecals()
		assert.same({ 1, 4 }, state.features)
	end)

	it("only captures the map extension at a visible map edge, before live units", function()
		local widget, _, graphics, env = setupViewer()
		local overlay, edge, copies = {}, false, 0
		env.WG.rewind3dOverlay, env.WG.mapedgeextension = overlay, {}
		env.Spring.GetGroundExtremes = function()
			return 0, 500
		end
		env.Spring.IsAABBInView = function()
			return edge
		end
		env.Game.mapSizeX, env.Game.mapSizeZ = 8192, 8192
		graphics.CopyToTexture = function()
			copies = copies + 1
		end
		widget:DrawPreDecals()
		assert.is_nil(overlay.captureEdge)
		edge = true
		widget:DrawPreDecals()
		assert.is_function(overlay.captureEdge)
		local before = copies
		local depth, drawn
		env.GL.LEQUAL = 0x0203
		graphics.DepthTest = function(value)
			depth = value
		end
		graphics.TexRect = function()
			drawn = depth
		end
		overlay.captureEdge()
		assert.equal(env.GL.LEQUAL, drawn)
		assert.is_false(depth)
		assert.equal(before + 1, copies)
	end)

	it("reuses one light-space map for historical terrain and models and drops stale shadows when disabled", function()
		local widget, _, graphics, env = setupViewer()
		env.Game.mapSizeX, env.Game.mapSizeZ = 4096, 4096
		local shadows = 1
		env.Spring.GetConfigInt = function(key, default)
			if key == "Shadows" then
				return shadows
			end
			return default
		end
		graphics.GetMatrixData = function()
			return 1, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 0, 500, 0, 1
		end
		local maps, draws, enabled, used = 0, 0, false, false
		---@cast graphics table
		graphics.CreateTexture = function(w, h, opts)
			if opts.format == 0x822D then
				assert.is_true(w <= 2048 and h == w)
				maps = maps + 1
				return "light"
			end
			return "image"
		end
		graphics.RenderToTexture = function(target)
			if target == "light" then
				draws = draws + 1
			end
		end
		graphics.Texture = function(slot, tex)
			if slot == 3 then
				enabled = tex == "light"
			end
			return true
		end
		graphics.FeatureShape = function()
			used = enabled
		end
		widget:DrawPreDecals()
		assert.is_true(used)
		assert.is_false(enabled)
		widget:SettingChanged("Shadows")
		widget:DrawPreDecals()
		assert.same({ 1, 2 }, { maps, draws })
		shadows = 0
		widget:SettingChanged("Shadows")
		widget:DrawPreDecals()
		assert.is_false(used)
		assert.equal(2, draws)
	end)

	it("keeps small models casting shadows until they turn into icons and honors the model gamma", function()
		local widget, _, graphics, env = setupAnimation()
		env.Game.mapSizeX, env.Game.mapSizeZ = 4096, 4096
		env.Spring.GetCameraPosition = function()
			return 0, 4000, 0
		end
		env.Spring.GetConfigFloat = function(key, default)
			if key == "modelGamma" then
				return 1.3
			end
			return default
		end
		graphics.GetMatrixData = function()
			return 1, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 0, 4000, 0, 1
		end
		local gamma, passes = 0, 0
		graphics.Uniform = function(name, value)
			if name == "modelGamma" then
				gamma = value
			end
			if name == "shadowPass" and value > 0 then
				passes = passes + 1
			end
		end
		graphics.Texture = function()
			return true
		end
		widget:DrawPreDecals()
		assert.equal(1, passes)
		assert.equal(1.3, gamma)
	end)

	it("hides current ground shadows until Escape or loss of full vision", function()
		local widget, state = setupViewer()
		assert.equal(0, state.density)
		widget:KeyPress(27)
		assert.equal(0.72, state.density)
		state.toggle()
		state.fullView = false
		widget:Update(0.1)
		assert.equal(0.72, state.density)
	end)

	it("restores ground shadows on capture failure and shutdown", function()
		local widget, state, graphics = setupViewer()
		graphics.CreateTexture = noop
		widget:DrawPreDecals()
		assert.equal(0.72, state.density)
		state.toggle()
		assert.equal(0, state.density)
		widget:Shutdown()
		assert.equal(0.72, state.density)
	end)

	it("preserves external lighting changes", function()
		local _, state = setupViewer()
		assert.equal(0, state.density)
		state.density = 0.33
		state.toggle()
		assert.equal(0.33, state.density)
	end)

	it("shades recorded construction, damage and hits at the selected frame", function()
		local recording = {
			outCount = 1,
			outId = { 12 },
			outDef = { 1 },
			outTeam = { 3 },
			outFlags = { 0 },
			outX = { 50 },
			outZ = { 80 },
			uVX = { [12] = 0 },
			uVZ = { [12] = 0 },
			outHealth = { 25 },
			outBuild = { 0.6 },
			flashes = {},
			Materialize = function(self, frame)
				self.outFrame = frame
				return true
			end,
			CollectEvents = function(self, frame)
				self.flashes[12] = frame == 900 and 0.7 or nil
			end,
		}
		local widget, state = setupViewer(recording)
		widget:DrawPreDecals()
		assert.equal(900, state.gameFrame)
		assert.equal(0.6, state.condition[1])
		assert.equal(0.25, state.condition[2])
		assert.equal(0.7, state.condition[3])
		local paint = state.condition[4]
		widget:MousePress(600, 42, 1)
		widget:MouseRelease()
		widget:DrawPreDecals()
		assert.is_true(state.gameFrame < 900)
		assert.same({ 0.6, 0.25, 0, paint }, state.condition)
	end)

	it("replays charge and bars after a shield generator dies, including outside the model frustum", function()
		local recording = {
			outCount = 1,
			outId = { 12 },
			outDef = { 1 },
			outTeam = { 3 },
			outFlags = { 0 },
			outX = { 50 },
			outZ = { 80 },
			uVX = { [12] = 0 },
			uVZ = { [12] = 0 },
			outHealth = { 25 },
			outBuild = { 1 }, ---@type number[]
			Materialize = function()
				return true
			end,
		}
		local drawn, enabled, dead, offscreen = {}, 1, false, false
		local widget = setupViewer(recording, function(env, store)
			store.liveCount, store.liveList = 1, { 12 }
			store.tDef, store.tX, store.tZ = { [12] = 1 }, { [12] = 50 }, { [12] = 80 }
			env.UnitDefs[1].speed = 0
			env.UnitDefs[1].customParams = { shield_radius = "550", shield_power = "5000" }
			env.Spring.GetUnitDefID = function()
				return not dead and 1 or nil
			end
			env.Spring.GetUnitShieldState = function(id)
				assert.is_false(dead)
				assert.equal(12, id)
				return enabled, 3000
			end
			env.Spring.IsSphereInView = function(_, _, _, radius)
				return not offscreen or radius == 550
			end
			env.gl.CreateList = function()
				return 99
			end
			env.gl.Color = function(level, kind, blue)
				if blue == 0 then
					drawn[#drawn + 1] = { kind, level }
				end
			end
			env.gl.CallList = function(list)
				drawn[#drawn + 1] = list
			end
		end)
		widget:GameFrame(900)
		enabled = 0
		widget:GameFrame(903)
		dead = true
		widget:DrawPreDecals()
		assert.same({ 99, { 0, 0.25 }, { 1, 0.6 } }, drawn)
		offscreen, drawn = true, {}
		widget:DrawPreDecals()
		assert.same({ 99 }, drawn)
		offscreen, drawn = false, {}
		widget:MousePress(playX, 48, 1)
		widget:Update(0.11)
		widget:DrawPreDecals()
		assert.same({ { 0, 0.25 } }, drawn)
		recording.outBuild[1], drawn = 0.45, {}
		widget:DrawPreDecals()
		assert.same({ { 0, 0.25 }, { 0.5, 0.45 } }, drawn)
		recording.outBuild[1], recording.outHealth[1], drawn = 1, 100, {}
		widget:DrawPreDecals()
		assert.same({}, drawn)
	end)

	it("reads Recoil's generated custom params only once per definition across scans and draws", function()
		local widget, state, _, env = setupAnimation()
		local def, reads = env.UnitDefs[1], 0
		def.customParams = nil
		setmetatable(def, {
			__index = function(_, key)
				if key == "customParams" then
					reads = reads + 1
					return { normaltex = "test.dds" }
				end
			end,
		})
		widget:GameFrame(900)
		state.time = 915
		widget:GameFrame(915)
		widget:DrawPreDecals()
		assert.equal(1, reads)
	end)

	it("draws lingering death smoke from PIP without reviving expired hits or leaving smoke after a seek", function()
		local widget, state, graphics = setupAnimation()
		local smoke, stale = 0, 0
		state.view.CollectEvents = function(self, f, window)
			self.deathCount = f >= 852 and f - 852 < window and 1 or 0
			self.deaths = { { unitID = 77, defID = 1, x = 245, z = 130, frame = 852 } }
			self.explosionCount = self.deathCount
			self.explosions = { { x = 12, z = 55, frame = 852, weaponDefID = 3 } }
		end
		graphics.Vertex = function(x, y, z)
			if x == 245 and z == 130 and y > 0 then
				smoke = smoke + 1
			elseif x == 12 and z == 55 then
				stale = stale + 1
			end
		end
		widget:DrawPreDecals()
		assert.is_true(smoke > 0)
		assert.equal(0, stale)
		smoke = 0
		widget:MousePress(600, 42, 1)
		widget:MouseRelease()
		widget:DrawPreDecals()
		assert.equal(0, smoke)
	end)

	it("keeps smoke past the PIP death window and does not double it when both sources exist", function()
		local widget, state, graphics, env = setupAnimation()
		env.WeaponDefs[4] = { name = "tinyexplosiongeneric", type = "Cannon", damageAreaOfEffect = 12 }
		state.time = 822
		widget:VisibleExplosionBatch({ 100, 225, 80, 4, 12 }, 5)
		state.time = 880
		widget:VisibleExplosionBatch({ 200, 225, 80, 4, 13 }, 5)
		state.view.deaths = { { unitID = 13, defID = 1, x = 200, z = 80, frame = 880 } }
		state.view.deathCount = 1
		local smoke, age = {}, 0
		graphics.TexCoord = function(_, _, _, value)
			age = value or 0
		end
		graphics.Vertex = function(x, y)
			if age >= 12 and age < 13 then
				assert.is_true(y > 225)
				smoke[x] = (smoke[x] or 0) + 1
			end
		end
		widget:DrawPreDecals()
		assert.same({ [100] = 4, [200] = 4 }, smoke)
	end)

	it("retains a later laser in a sound-triggered salvo with its own muzzle and only one launch sound", function()
		local widget, state, graphics, env = setupAnimation()
		local calls, beams = 0, 0
		env.UnitDefs[1].weapons = { { weaponDef = 6 }, { weaponDef = 3 } }
		env.WeaponDefs[3] = {
			type = "BeamLaser",
			beamburst = true,
			beamtime = 0.07,
			beamTTL = 3,
			soundTrigger = true,
			salvoSize = 6,
			salvoDelay = 0.067,
			fireSound = { { name = "rapid", volume = 1 } },
		}
		env.Spring.PlaySoundFile = function(name)
			if name == "rapid" then
				calls = calls + 1
			end
		end
		env.Spring.GetUnitWeaponVectors = function(id, slot)
			assert.equal(12, id)
			assert.equal(2, slot)
			assert.is_false(state.dead == true)
			return state.time == 901 and 40 or 55, 70, 86
		end
		state.time = 901
		widget:VisibleExplosionBatch({ 106, 68, 104, 3, 12 }, 5)
		state.time = 909
		widget:VisibleExplosionBatch({ 163, 44, 128, 3, 12 }, 5)
		state.dead = true
		graphics.MultiTexCoord = function(idx, dx, dy, dz, _)
			if idx == 1 and dx == 108 and dy == -26 and dz == 42 then
				beams = beams + 1
			end
		end
		widget:DrawPreDecals()
		widget:MousePress(playX, 48, 1)
		widget:Update(0.3)
		widget:DrawPreDecals()
		assert.equal(1, calls)
		assert.equal(1, beams)
		widget:Update(0.4)
		widget:DrawPreDecals()
		assert.equal(1, beams)
	end)

	it("draws recorded beam hits above ground and discards their glow on seek", function()
		local widget, state, graphics, env = setupAnimation()
		env.WeaponDefs[3] = { type = "BeamLaser", beamtime = 0.6, damageAreaOfEffect = 28 }
		widget:VisibleExplosionBatch({ 140, 118, 120, 3, 12 }, 5)
		state.dead = true
		local endY = 0
		graphics.Vertex = function(x, y, z)
			if x == 140 and z == 120 then
				endY = math.max(y, endY)
			end
		end
		widget:DrawPreDecals()
		assert.is_true(endY >= 118)
		local beams = 0
		graphics.MultiTexCoord = function(idx, dx, dy, dz, _)
			if idx == 1 and dx == 90 and dz == 40 then
				beams = beams + 1
			end
		end
		widget:MousePress(playX, 48, 1)
		widget:Update(0.3)
		widget:DrawPreDecals()
		assert.is_true(beams > 0)
		endY = 0
		widget:MousePress(playX, 48, 3)
		widget:Update(1)
		widget:DrawPreDecals()
		assert.equal(0, endY)
	end)

	it("lights the fusion core only after construction", function()
		local widget, state, graphics, env = setupAnimation()
		env.UnitDefs[1].name = "corafus"
		local lit = 0
		graphics.Vertex = function(x, y, z)
			if x == 50 and y == 60 and z == 80 then
				lit = lit + 1
			end
		end
		state.view.outBuild = { 0.8 }
		widget:DrawPreDecals()
		assert.equal(0, lit)
		state.view.outBuild = { 1 }
		widget:DrawPreDecals()
		assert.equal(4, lit)
	end)

	it("uses recorded projectile positions even when no models are in view", function()
		local recording = {
			outCount = 0,
			Materialize = function()
				return true
			end,
			CollectProjectiles = function(self, frame)
				self.projectiles = { { x = frame, z = 50, dirX = 12, dirZ = 0, alpha = 1 } }
				self.projectileCount = 1
			end,
		}
		local widget, _, graphics = setupViewer(recording)
		local path = {}
		graphics.Vertex = function(x, _, z)
			path[#path + 1] = { x, z }
		end
		widget:DrawPreDecals()
		assert.same({ 900, 50 }, path[2])
		assert.is_true(path[1][1] < path[2][1])
	end)
	it("limits nearby impact lights and clears them after a seek", function()
		local recording = {
			outCount = 0,
			Materialize = function()
				return true
			end,
			explosions = {},
			CollectEvents = function(self, frame)
				self.explosionCount = frame == 900 and 6 or 0
				for i = 1, self.explosionCount do
					self.explosions[i] = { x = 25 * i, z = 10, frame = 898, weaponDefID = 0 }
				end
			end,
		}
		local widget, _, graphics = setupViewer(recording)
		local active
		graphics.UniformInt = function(name, value)
			if name == "burstCount" then
				active = value
			end
		end
		widget:DrawPreDecals()
		assert.equal(4, active)
		widget:MousePress(600, 42, 1)
		widget:MouseRelease()
		widget:DrawPreDecals()
		assert.equal(0, active)
	end)
	it("LIVE leaves both timelines, even from a prior PIP rewind", function()
		local map = { active = true, shown = true, frame = 123, playing = true }
		local widget = setupMinimap(map)
		assert.is_true(widget:MousePress(liveX, 54, 1))
		assert.is_false(map.active)
		assert.is_false(widget:IsAbove(liveX, 54))
	end)

	it("animates distant wind rotors from one shared pose and the viewed frame", function()
		local widget, state, _, env = setupAnimation()
		local def = env.UnitDefs[1]
		def.canAttack, def.windGenerator = false, 20
		state.heading = 0
		env.Spring.GetWind = function()
			assert.is_false(state.dead == true)
			return 1, 0, 0, 1
		end
		env.Spring.GetUnitPieceList = function()
			return { "base", "pivot", "fan", "cradle" }
		end
		env.Spring.GetCameraPosition = function()
			return 3000, 500, 3000
		end
		widget:GameFrame(900)
		state.time = 915
		widget:GameFrame(915)
		assert.equal(3, state.reads)
		state.dead = true
		widget:DrawPreDecals()
		local start = state.lists[3][2] ---@type number
		assert.near(0, state.lists[3][11] or 1, 0.001)
		widget:MousePress(playX, 48, 1)
		widget:Update(0.25)
		widget:DrawPreDecals()
		assert.is_true(math.abs(state.lists[3][2] - start) > 0.01)
		widget:MousePress(playX, 48, 3)
		widget:Update(0.25)
		widget:DrawPreDecals()
		assert.near(start, state.lists[3][2] or 0, 0.0001)
		assert.equal(3, state.reads)
	end)

	it("samples solar and switchable doors off camera and interpolates after the unit disappears", function()
		for _, flag in ipairs({ "solar", "onOffable", "isFactory", "armoredMultiple" }) do
			local widget, state, _, env = setupAnimation()
			local def = env.UnitDefs[1]
			def.canAttack = false
			if flag == "solar" then
				def.customParams.solar = true
			else
				def[flag] = flag == "armoredMultiple" and 0.25 or true
			end
			widget:GameFrame(900)
			state.time = 915
			widget:GameFrame(915)
			state.dead = true
			widget:MousePress(playX, 48, 1)
			widget:Update(0.25)
			widget:DrawPreDecals()
			assert.near(7.5, state.lists[1][13], 1e-6)
		end
	end)

	it("draws the ground contact plate under a historical building from the shared BAR atlas", function()
		local widget, state, graphics, env = setupAnimation()
		local bound, corners = false, {}
		env.UnitDefs[1].customParams = {
			buildinggrounddecaltype = "decals/test.dds",
			buildinggrounddecalsizex = "8",
			buildinggrounddecalsizey = "6",
		}
		env.VFS.Include = function(path)
			assert.equal("unittextures/decals/unitaoplates_atlas.lua", path)
			return { atlasimage = "plates", ["unittextures/decals/test.dds"] = { 0, 1, 0, 1 } }
		end
		graphics.Texture = function(_, tex)
			bound = tex == "plates"
			return bound
		end
		graphics.Vertex = function(x, y, z)
			if bound then
				corners[#corners + 1] = { x, z }
			end
		end
		widget:GameFrame(900)
		state.dead = true
		widget:DrawPreDecals()
		assert.same({ { -64, -48 }, { 64, -48 }, { 64, 48 }, { -64, 48 } }, corners)
	end)

	it("does not equip every commander with the optional crown and medal meshes", function()
		local widget, state, _, env = setupAnimation()
		env.UnitDefs[1].customParams.iscommander = "1"
		env.Spring.GetUnitPieceList = function()
			return { "torso", "aim", "crown", "medalgold", "medalsilver", "medalbronze" }
		end
		widget:GameFrame(900)
		widget:DrawPreDecals()
		assert.is_table(state.lists[1])
		assert.is_nil(state.lists[3])
		assert.is_nil(state.lists[4])
	end)

	it("shows a queued building once and omits the occupied site, even after its builder dies", function()
		local widget, state, graphics, env = setupAnimation()
		env.UnitDefs[1].buildSpeed = 100
		env.Spring.GetUnitIsBuilding = noop
		env.Spring.GetUnitTeam = function()
			return 3
		end
		env.Spring.GetUnitCurrentCommand = function(_, i)
			assert.is_false(state.dead == true)
			if i <= 3 then
				return -1, 0, i, i == 1 and 50 or 120, 0, 80, 2
			end
		end
		local drawn = {}
		graphics.UnitShape = function(id, team)
			drawn[#drawn + 1] = { id, team }
		end
		widget:GameFrame(900)
		state.dead = true
		widget:DrawPreDecals()
		assert.same({ { 1, 3 } }, drawn)
	end)

	it("reserves the health row and derives the ETA from past progress when rewinding", function()
		local widget, state, graphics, env = setupAnimation()
		local store = state.view.store
		store.opts, store.tBld, store.tHp = { hpStates = 16 }, { [12] = 7 }, {}
		local progress, row, text = 0.4, 0, ""
		env.Spring.GetUnitHealth = function()
			assert.is_false(state.dead == true)
			return progress * 100, 100, 0, 0, progress
		end
		graphics.MultiTexCoord = function(idx, _, h, _, y)
			if idx == 0 and h > 0 then
				row = y / h
			end
		end
		env.Spring.WorldToScreenCoords = function()
			return 500, 400, 0.5
		end
		env.WG.healthbars = {
			getBuildBarLayout = function()
				error("must not read live bar positions")
			end,
		}
		env.Spring.GetCameraVectors = function()
			return { up = { 0, 1, 0 } }
		end
		local font = {
			Begin = noop,
			End = noop,
			Print = function(_, value, _, y, size)
				if value:find("ui.buildEstimate.time", 1, true) then
					text = value
					assert.near(400 - size - 6, y, 0.01)
				end
			end,
		}
		env.WG.fonts = {
			getFont = function()
				return font
			end,
		}
		widget:GameFrame(870)
		progress = 0.49
		widget:GameFrame(900)
		state.dead = true
		widget:DrawPreDecals()
		assert.near(-1.15, row, 0.001)
		widget:DrawScreen()
		assert.matches("00:05", text)
		text = ""
		widget:MousePress(playX, 48, 3)
		widget:Update(1)
		widget:DrawPreDecals()
		widget:DrawScreen()
		assert.equal("", text)
	end)

	it("refines PIP health and construction levels without querying a live unit when seeking", function()
		local widget, state, _, env = setupAnimation()
		local store = state.view.store
		store.opts, store.tBld, store.tHp = { hpStates = 16 }, { [12] = 7 }, { [12] = 5 }
		state.view.outBuild, state.view.outHealth = { 7 / 15 }, { 100 / 3 }
		env.Spring.GetUnitHealth = function()
			assert.is_false(state.dead == true)
			return 321, 1000, 0, 0, 0.486
		end
		widget:GameFrame(900)
		state.dead = true
		widget:DrawPreDecals()
		assert.near(0.486, state.condition[1], 0.00004)
		assert.near(0.321, state.condition[2], 0.00004)
		widget:MousePress(playX, 48, 1)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.near(7 / 15, state.condition[1], 1e-6)
		assert.near(1 / 3, state.condition[2], 1e-6)
	end)

	it("replays EMP, stun and recovery at the recorded tick, without live health queries", function()
		local widget, state, gl, env = setupAnimation()
		local damage, bars, seconds = 0, {}, nil
		env.Spring.GetUnitHealth = function()
			assert.is_false(state.dead == true)
			return 75, 100, damage
		end
		env.Spring.GetUnitIsStunned = function()
			return true, damage >= 100
		end
		gl.MultiTexCoord = function(idx, _, time, _, _)
			if idx == 2 and time > 0 then
				seconds = time
			end
		end
		gl.Color = function(level, kind, blue)
			if blue == 0 then
				bars[#bars + 1] = { kind, level }
			end
		end
		widget:GameFrame(897)
		damage = 25
		widget:UnitParalyzeDamageHealthbars(12, 1)
		widget:GameFrame(900)
		damage = 150
		widget:GameFrame(903)
		damage = 0
		widget:GameFrame(906)
		state.dead = true
		widget:DrawPreDecals()
		assert.same({ { 0.25, 0.25 } }, bars)
		bars = {}
		widget:MousePress(playX, 48, 1)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.same({ { 0.75, 1 } }, bars)
		assert.equal(20, seconds)
		bars = {}
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.same({}, bars)
	end)

	it("thins older samples first while preserving recent poses and interpolating sparse poses", function()
		-- The foot is at 0, 30, 15 and 60 at frames 900, 903, 915 and 930 respectively.
		---@return number
		local function at903(sharedMiB, now)
			local widget, state, _, env = setupAnimation()
			env.Spring.GetLuaMemUsage = function()
				return 200 * 1024, 0, sharedMiB * 1024
			end
			for _, pair in ipairs({ { 900, 900 }, { 903, 930 }, { 915, 915 }, { 930, 960 } }) do
				state.time = pair[2]
				widget:GameFrame(pair[1])
			end
			widget:GameFrame(now)
			state.dead = true
			widget:MousePress(playX, 48, 1)
			widget:Update(0.1)
			widget:DrawPreDecals()
			return state.lists[1][13]
		end
		assert.near(30, at903(600, 8400), 1e-6)
		assert.near(30, at903(1320, 1200), 1e-6)
		assert.near(3, at903(1150, 4500), 1e-6)
		assert.near(6, at903(1320, 4500), 1e-6)
	end)

	it("restores the fine interval when recording starts again after a seek", function()
		local widget, state, _, env = setupAnimation()
		env.Spring.GetLuaMemUsage = function()
			return 0, 0, 1350 * 1024
		end
		widget:GameFrame(900)
		widget:GameFrame(4500)
		widget:GameFrame(900)
		state.time = 930
		widget:GameFrame(903)
		widget:MousePress(playX, 48, 1)
		widget:Update(0.1)
		widget:DrawPreDecals()
		assert.equal(30, state.lists[1][13])
	end)

	it("reconstructs nano flight from the recorded emitter after seeking backwards", function()
		local widget, state, gl, env = setupAnimation()
		local emitted = {}
		local large = false
		local floatPacks = 0
		local pack = env.VFS.PackF32
		env.VFS.PackF32 = function(values)
			floatPacks = floatPacks + 1
			return pack(values)
		end
		env.UnitDefs[1].buildSpeed = 50
		env.Spring.GetUnitIsBuilding = function()
			assert.is_false(state.dead == true)
			return 3
		end
		env.Spring.GetUnitCurrentBuildPower = function()
			return 1
		end
		env.Spring.GetUnitNanoPieces = function()
			return { 1 }
		end
		env.Spring.GetUnitPiecePosDir = function()
			return large and 17600 or 10, 20, 30
		end
		env.Spring.GetUnitPosition = function()
			return 50, 23, 80, large and 17690 or 100, 20, 30
		end
		env.Spring.GetUnitTeam = function()
			return 1
		end
		env.Spring.GetUnitRadius = function()
			return 10
		end
		gl.Vertex = function(x, y, z)
			if z and z > 15 then
				emitted[#emitted + 1] = { x, y, z }
			end
		end
		widget:GameFrame(897)
		assert.equal(0, floatPacks)
		state.dead = true
		widget:DrawPreDecals()
		assert.equal(16, #emitted)
		local old = emitted
		emitted = {}
		widget:MousePress(playX, 48, 1)
		widget:Update(1)
		widget:DrawPreDecals()
		assert.same({}, emitted)
		widget:MousePress(playX, 48, 3)
		widget:Update(1)
		widget:DrawPreDecals()
		assert.same(old, emitted)
		-- An out-of-range endpoint must not wrap to the other side of the map.
		state.dead, large, emitted = false, true, {}
		widget:GameFrame(957)
		assert.equal(1, floatPacks)
		state.dead = true
		widget:MousePress(playX, 48, 3)
		widget:Update(2)
		widget:DrawPreDecals()
		assert.equal(16, #emitted)
		assert.is_true(emitted[1][1] > 17500)
	end)
end)

describe("replay cache", function()
	it("seeks ahead separately and restores playback speed on LIVE", function()
		local live = 150
		local speed, released = 1, false ---@type number, boolean
		local w, s, _, env = setupViewer(nil, function(e, store)
			e.io = { open = noop }
			e.VFS.ZlibCompress = noop
			local include = e.VFS.Include
			e.VFS.Include = function(path, ...)
				if path:find("replay_cache") then
					return {
						open = function()
							return {
								loaded = 55800,
								collect = noop,
								ticks = { { frame = 59 }, { frame = 55800 } },
								viewer = function(cache, h)
									local v = h.newView()
									v.store = { rewindCache = cache, Want = noop }
									return v
								end,
								release = function()
									released = true
								end,
							}
						end,
					}
				end
				return include(path, ...)
			end
			e.Spring.GetGameFrame = function()
				return live
			end
			e.Spring.GetGameSpeed = function()
				return speed, speed, false
			end
			e.Spring.SendCommands = function(c)
				speed = tonumber(c:match("setspeed (.*)")) or speed
			end
		end)
		local store = env.WG.pipHistoryStore
		w:MousePress(720, 43, 1)
		w:MouseRelease()
		w:Update(0)
		assert.equal(1, speed)
		live = 151
		w:Update(0)
		assert.equal(1, speed)
		w:MousePress(fastX, 48, 1)
		assert.equal(10, speed)
		s.toggle()
		assert.equal(1, speed)
		assert.is_true(released)
		assert.equal(store, env.WG.pipHistoryStore)
	end)
end)

describe("independent replay and preview speeds", function()
	local function viewer(paused, empty)
		local map = { speed = 2, paused = paused }
		local w, state, _, env = setupMinimap(map)
		env.Spring.GetGameState = function()
			return true, false, map.paused
		end
		env.Spring.GetGameSpeed = function()
			return map.speed, map.speed, false
		end
		env.Spring.SendCommands = function(c)
			if c == "pause 0" or c == "pause 1" then
				map.paused = c == "pause 1"
			else
				map.speed = assert(tonumber(c:match("^setspeed (.*)")))
			end
		end
		if empty then
			state.toggle()
			env.WG.pipHistoryStore.GetRange = function()
				return map.startFrame, map.endFrame
			end
			env.Spring.Echo = function(message)
				error(message)
			end
			map.live, map.seeks = 0, 0
			w:MousePress(20, 100, 1)
		end
		return w, map
	end

	it("starts prebuffer without a cache and enables seeking once the first range arrives", function()
		local w, map = viewer(true, true)
		assert.matches("gui_rewind_3d.fast$", w:GetTooltip(fastX, 48))
		assert.matches("gui_rewind_3d.wait$", w:GetTooltip(600, 42))
		w:MousePress(fastX, 48, 1)
		assert.equal(10, map.speed)
		assert.is_false(map.paused)
		map.live, map.startFrame, map.endFrame = 60, 59, 59
		w:MousePress(600, 42, 1)
		w:MouseRelease()
		w:Update(1)
		w:DrawScreen()
		assert.equal(0, map.seeks)
		map.live, map.endFrame = 120, 119
		w:Update(1)
		assert.equal(59, map.frame)
		assert.is_false(map.shown)
		assert.matches("gui_rewind_3d.controls$", w:GetTooltip(600, 42))
		assert.equal(10, map.speed)
		w:MousePress(liveX, 48, 1)
		assert.is_true(map.paused)
		assert.equal(2, map.speed)
	end)

	it("can cancel prebuffer before the first tick and restore the paused replay", function()
		local w, map = viewer(true, true)
		w:MousePress(fastX, 48, 1)
		assert.is_true(w:KeyPress(27))
		assert.is_true(map.paused)
		assert.equal(2, map.speed)
		assert.is_false(w:IsAbove(fastX, 48))
	end)

	local function chooseSpeed(w, y)
		w:MousePress(speedX, 48, 1)
		assert.is_true(w:IsAbove(speedX, y))
		w:MousePress(speedX, y, 1)
		assert.is_false(w:IsAbove(speedX, y))
	end

	it("changes preview speed without leaving pause and remembers it across pauses", function()
		local w, map = viewer(false)
		assert.matches("gui_rewind_3d.speed$", w:GetTooltip(speedX, 48))
		chooseSpeed(w, 190)
		assert.matches("gui_rewind_3d.play$", w:GetTooltip(playX, 48))
		w:Update(1)
		assert.equal(900, map.frame)
		w:MousePress(playX, 48, 1)
		assert.matches("gui_rewind_3d.pause$", w:GetTooltip(playX, 48))
		w:Update(1)
		assert.equal(915, map.frame)
		w:MousePress(playX, 48, 1)
		w:MousePress(playX, 48, 1)
		w:Update(1)
		assert.equal(930, map.frame)
		chooseSpeed(w, 164)
		w:Update(1)
		assert.equal(960, map.frame)
	end)

	it("plays at the selected speed in either direction", function()
		local w, map = viewer(false)
		w:MousePress(playX, 48, 1)
		chooseSpeed(w, 137)
		w:Update(1)
		assert.equal(960, map.frame)
		w:MousePress(playX, 48, 3)
		chooseSpeed(w, 217)
		w:Update(2)
		assert.equal(945, map.frame)
		chooseSpeed(w, 110)
		w:Update(1)
		assert.equal(825, map.frame)
	end)

	it("toggles reverse in the speed menu without starting playback or changing prebuffer", function()
		local w, map = viewer(true)
		w:MousePress(fastX, 48, 1)
		w:MousePress(speedX, 48, 1)
		assert.matches("gui_rewind_3d.reverseOn$", w:GetTooltip(speedX, 247))
		assert.is_true(w:MousePress(speedX, 247, 1))
		assert.matches("gui_rewind_3d.reverseOff$", w:GetTooltip(speedX, 247))
		w:MousePress(speedX, 190, 1)
		w:Update(1)
		assert.equal(900, map.frame)
		w:MousePress(playX, 48, 1)
		w:Update(1)
		assert.equal(885, map.frame)
		w:MousePress(playX, 48, 1)
		w:MousePress(playX, 48, 1)
		w:Update(1)
		assert.equal(870, map.frame)
		w:MousePress(speedX, 48, 1)
		w:MousePress(speedX, 247, 1)
		w:Update(1)
		assert.equal(885, map.frame)
		assert.equal(10, map.speed)
	end)

	it("shows the same signed speed for the reverse switch and right-click shortcut", function()
		local w, _, gl = setupViewer()
		local labels = {}
		gl.Text = function(text)
			labels[text] = true
		end
		w:MousePress(playX, 48, 3)
		w:MousePress(speedX, 48, 1)
		w:DrawScreen()
		assert.is_true(labels["-1x"])
		assert.is_true(labels["-0.25x"])
		assert.is_true(labels["widgets.gui_rewind_3d.reverse"])
		w:MousePress(speedX, 247, 1)
		labels = {}
		w:DrawScreen()
		assert.is_nil(labels["-1x"])
		assert.is_true(labels["1x"])
	end)

	it("dismisses the speed menu on Escape or outside clicks without changing playback", function()
		local w, map = viewer(false)
		w:MousePress(playX, 48, 1)
		w:MousePress(speedX, 48, 1)
		assert.is_true(w:IsAbove(speedX, 190))
		assert.is_true(w:KeyPress(27))
		assert.is_false(w:IsAbove(speedX, 190))
		w:MousePress(speedX, 48, 1)
		assert.is_false(w:MousePress(600, 400, 1))
		assert.is_false(w:IsAbove(speedX, 190))
		w:Update(1)
		assert.equal(930, map.frame)
	end)

	it("puts the engine clock on LIVE and uses an icon for prebuffering", function()
		local w, _, gl = setupViewer(nil, function(env)
			env.Spring.GetGameFrame = function()
				return 150
			end
		end)
		local labels = {}
		gl.Text = function(value, x, y)
			labels[value] = { x = x, y = y }
		end
		w:DrawScreen()
		assert.is_nil(labels["10x"])
		assert.same({ x = 605, y = 38 }, labels["widgets.gui_rewind_3d.live"])
		assert.same({ x = 598, y = 21 }, labels["00:05"])
		assert.is_truthy(labels["00:30"] and labels["00:40"])
	end)

	it("runs a paused engine at 10x while the preview advances at half speed or holds still", function()
		local w, map = viewer(true)
		w:MousePress(playX, 48, 1)
		w:MousePress(fastX, 48, 1)
		chooseSpeed(w, 190)
		assert.equal(10, map.speed)
		assert.is_false(map.paused)
		map.live = 1500
		w:Update(1)
		assert.equal(915, map.frame)
		w:MousePress(playX, 48, 1)
		w:Update(1)
		assert.equal(915, map.frame)
		assert.equal(10, map.speed)
		w:MousePress(fastX, 48, 1)
		assert.equal(2, map.speed)
		assert.is_true(map.paused)
	end)
	it("lets the replay keep advancing while scrubbing or reversing the preview", function()
		local w, map = viewer(false)
		w:MousePress(fastX, 48, 1)
		w:MousePress(600, 42, 1)
		w:Update(0.1)
		w:MouseRelease()
		local start = map.frame
		w:MousePress(playX, 48, 3)
		w:Update(1)
		assert.near(start - 30, map.frame, 0.001)
		assert.equal(10, map.speed)
		w:MousePress(liveX, 48, 1)
		assert.equal(2, map.speed)
		assert.is_false(map.paused)
	end)

	it("backs off prebuffer during sustained slow playback and recovers without changing the preview", function()
		local w, map = viewer(true)
		w:MousePress(playX, 48, 1)
		w:MousePress(fastX, 48, 1)
		w:Update(0.2)
		assert.equal(10, map.speed)
		for _ = 1, 9 do
			w:Update(0.1)
		end
		assert.is_true(map.speed < 10 and map.speed > 1)
		assert.near(933, map.frame, 0.001)
		local reduced = assert(tonumber(map.speed))
		for _ = 1, 100 do
			w:Update(1 / 60)
		end
		assert.is_true(map.speed > reduced)
		w:MousePress(playX, 48, 1)
		w:Update(0.1)
		assert.equal(10, map.speed)
		w:MousePress(fastX, 48, 1)
		assert.equal(2, map.speed)
		assert.is_true(map.paused)
	end)

	it("restores the original speed after throttling but respects a manual override", function()
		for _, manual in ipairs({ false, true }) do
			local w, map = viewer(true)
			w:MousePress(playX, 48, 1)
			w:MousePress(fastX, 48, 1)
			for _ = 1, 10 do
				w:Update(0.1)
			end
			assert.is_true(map.speed < 10)
			if manual then
				map.speed = 7
				w:Update(0.1)
			end
			w:KeyPress(27)
			assert.equal(manual and 7 or 2, map.speed)
			assert.equal(not manual, map.paused)
		end
	end)

	it("keeps a manual speed change and restores paused playback on Esc", function()
		local w, map = viewer(false)
		w:MousePress(fastX, 48, 1)
		map.speed = 4
		w:Update(0.1)
		w:KeyPress(27)
		assert.equal(4, map.speed)
		assert.is_false(map.paused)
		w, map = viewer(true)
		w:MousePress(fastX, 48, 1)
		w:KeyPress(27)
		assert.is_true(map.paused)
		assert.equal(2, map.speed)
	end)
end)
