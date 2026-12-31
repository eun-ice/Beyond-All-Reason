local SpecEnv = VFS.Include("spec/support/spec_env.lua")

local function noop() end

local function setupViewer()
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
end)
