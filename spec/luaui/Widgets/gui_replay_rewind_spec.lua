local SpecEnv = VFS.Include("spec/support/spec_env.lua")

describe("Replay Rewind 3D", function()
	local function playback(units)
		local state = { first = 60, last = 600, full = true, models = {} }
		local function noop() end
		local store = {
			GetRange = function()
				return state.first, state.last
			end,
			Want = noop,
		}
		local env = SpecEnv.new({
			widget = {},
			UnitDefs = { [8] = { radius = 20 }, [9] = { radius = 24, canFly = true, wantedHeight = 110 } },
			BAR = {
				I18N = function(key)
					return key
				end,
			},
			WG = { pipHistoryStore = store },
			Game = { gameSpeed = 30 },
			widgetHandler = {
				AddAction = function(_, _, action)
					state.toggle = action
				end,
			},
			Spring = {
				GetGroundHeight = function()
					return 30
				end,
				IsSphereInView = function()
					return true
				end,
				GetTeamColor = function()
					return 0, 1, 0
				end,
				IsReplay = function()
					return true
				end,
				GetSpectatingState = function()
					return true, state.full
				end,
				GetViewGeometry = function()
					return 1280, 720, 0, 0
				end,
				Echo = function(message)
					state.message = message
				end,
			},
			gl = {
				Translate = function(x, y, z)
					state.position = { x, y, z }
				end,
				UnitShape = function(def, team)
					table.insert(state.models, { def, team, state.position })
				end,
				PushMatrix = noop,
				PopMatrix = noop,
				Rotate = noop,
				UnitShapeTextures = noop,
				UseShader = noop,
				Uniform = noop,
				CreateShader = function()
					return 1
				end,
				GetUniformLocation = function()
					return 1
				end,
				Blending = noop,
				Culling = noop,
				CreateTexture = function()
					return "scene"
				end,
				DeleteTexture = function()
					state.deleted = true
				end,
				DepthTest = noop,
				DepthMask = noop,
				CopyToTexture = noop,
			},
			GL = {},
			require = function()
				return {
					F_RADAR = 1,
					newView = function(source)
						return {
							store = source,
							Materialize = function(_, f)
								state.frame = f
								return true
							end,
							outCount = units and 3 or 0,
							outId = { 1, 2, 3 },
							outDef = { 8, 9, 8 },
							outTeam = { 4, 5, 6 },
							outFlags = { 0, 0, 1 },
							outX = { 30, 60, 90 },
							outZ = { 10, 20, 30 },
							uVX = { 0, 0, 0 },
							uVZ = { 1, 1, 1 },
						}
					end,
				}
			end,
		})
		SpecEnv.include(env, "luaui/Widgets/gui_replay_rewind.lua")
		env.widget:Initialize()
		return env.widget, state
	end

	it("places recorded models on terrain or at flight altitude and omits radar contacts", function()
		local viewer, state = playback(true)
		state.toggle()
		viewer:DrawWorldPreUnit()
		assert.same({ { 8, 4, { 30, 30, 10 } }, { 9, 5, { 60, 140, 20 } } }, state.models)
	end)

	it("opens paused ten seconds back and clamps reverse and forward to recorded frames", function()
		local viewer, state = playback()
		state.toggle()
		viewer:Update(1)
		viewer:DrawWorldPreUnit()
		assert.equal(300, state.frame)
		viewer:MousePress(340, 55, 1)
		viewer:Update(1)
		viewer:DrawWorldPreUnit()
		assert.equal(270, state.frame)
		viewer:Update(20)
		viewer:DrawWorldPreUnit()
		assert.equal(60, state.frame)
		viewer:MousePress(425, 55, 1)
		viewer:Update(30)
		viewer:DrawWorldPreUnit()
		assert.equal(600, state.frame)
	end)

	it("scrubs the recorded range and stops dragging on release", function()
		local viewer, state = playback()
		state.toggle()
		viewer:DrawWorldPreUnit()
		assert.is_true(viewer:MousePress(644, 45, 1))
		viewer:DrawWorldPreUnit()
		assert.equal(330, state.frame)
		viewer:MouseMove(-10)
		viewer:MouseRelease()
		viewer:MouseMove(999)
		viewer:DrawWorldPreUnit()
		assert.equal(60, state.frame)
	end)

	it("waits for a range and closes when full vision is lost", function()
		local viewer, state = playback()
		state.last = 60
		state.toggle()
		assert.equal("ui.rewind3d.wait", state.message)
		state.last = 120
		state.toggle()
		viewer:DrawWorldPreUnit()
		assert.equal(60, state.frame)
		state.full = false
		viewer:Update(0)
		assert.is_true(state.deleted)
		assert.is_false(viewer:IsAbove(644, 45))
	end)
end)
