local SpecEnv = VFS.Include("spec/support/spec_env.lua")

local function noop() end

local function setupViewer(recording)
	local state = { density = 0.72, fullView = true, features = {} }
	local store = {
		GetRange = function()
			return 1, 1200
		end,
		Want = noop,
	}
	local history = {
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
			GetViewGeometry = function()
				return 1200, 800, 0, 0
			end,
			GetConfigFloat = function()
				return 1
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
	SpecEnv.include(env, "Widgets/community/gui_rewind_3d/gui_rewind_3d.lua")
	env.widget:Initialize()
	state.toggle()
	return env.widget, state, graphics
end

describe("3D Rewind", function()
	it("draws unchanged and historical features even without units", function()
		local widget, state = setupViewer()
		widget:DrawPreDecals()
		assert.same({ 1, 4 }, state.features)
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
end)
