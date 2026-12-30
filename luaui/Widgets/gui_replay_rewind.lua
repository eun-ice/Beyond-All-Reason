local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "Replay Rewind 3D",
		desc = "Inspect recorded PIP positions in the world with /rewind3d",
		author = "BAR contributors",
		license = "GNU GPL, v2 or later",
		layer = -99999,
		enabled = false,
	}
end

local history = require("luaui/Include/pip_history")
local getGroundHeight = Spring.GetGroundHeight
local isSphereInView = Spring.IsSphereInView
local drawShape = gl.UnitShape
local view ---@type PipHistoryView?
local scene ---@type string?
local shader ---@type integer?
local colorLocation ---@type integer
local width, height, vpx, vpy = Spring.GetViewGeometry()
local left, bottom, scale = 0, 0, 1 ---@type number, number, number
local frame, first, last, rate = 0, 0, 0, 0 ---@type number, number, number, number
local dragging, captured = false, false
local title, live = "", ""
local fps = Game.gameSpeed
local trackLeft, trackRight = 165, 503

local function releaseTexture()
	captured = false
	if scene then
		gl.DeleteTexture(scene)
		scene = nil
	end
end

local function close()
	view = nil
	dragging = false
	releaseTexture()
end

local function resize()
	width, height, vpx, vpy = Spring.GetViewGeometry()
	scale = math.min(width / 660, math.max(1, height / 900))
	left, bottom = (width - 660 * scale) / 2, 28 * scale
	releaseTexture()
end

widget.ViewResize = resize

local function fullView()
	local spec, full = Spring.GetSpectatingState()
	return spec and full
end

local function createShader()
	shader = gl.CreateShader({
		vertex = [[
			#version 420 compatibility
			out vec2 uv;
			out vec3 normal;
			void main() {
				uv = gl_MultiTexCoord0.xy;
				normal = gl_NormalMatrix * gl_Normal;
				gl_Position = gl_ModelViewProjectionMatrix * gl_Vertex;
			}
		]],
		fragment = [[
			#version 420 compatibility
			uniform sampler2D diffuse;
			uniform vec3 team;
			in vec2 uv;
			in vec3 normal;
			out vec4 color;
			void main() {
				vec4 texel = texture(diffuse, uv);
				float lighting = 0.62 + 0.48 * max(0.0, dot(normalize(normal),normalize(vec3(0.3,0.65,0.8))));
				color = vec4(mix(texel.rgb, team, texel.a) * lighting, 1.0);
			}
		]],
		uniformInt = { diffuse = 0 },
	})
	if not shader or shader == 0 then
		Spring.Echo(gl.GetShaderLog())
		shader = nil
		return false
	end
	colorLocation = gl.GetUniformLocation(shader, "team")
	return true
end

local function toggle()
	if view then
		close()
		return true
	end
	local store = WG.pipHistoryStore
	if not fullView() or not store then
		Spring.Echo(BAR.I18N("ui.rewind3d.unavailable"))
		return true
	end
	local startFrame, endFrame = store:GetRange()
	if not startFrame or not endFrame or endFrame <= startFrame then
		Spring.Echo(BAR.I18N("ui.rewind3d.wait"))
		return true
	end
	if not shader and not createShader() then
		return true
	end
	first, last = startFrame, endFrame
	frame = math.max(first, last - 10 * fps)
	rate = 0
	view = history.newView(store)
	return true
end

function widget:Initialize()
	if not Spring.IsReplay() then
		widgetHandler:RemoveWidget()
		return
	end
	resize()
	title = BAR.I18N("ui.rewind3d.title")
	live = BAR.I18N("ui.rewind3d.live")
	widgetHandler:AddAction("rewind3d", toggle, nil, "tp")
end

function widget:Shutdown()
	widgetHandler:RemoveAction("rewind3d")
	if shader then
		gl.DeleteShader(shader)
	end
	close()
end

function widget:Update(dt)
	if not view then
		return
	end
	if WG.pipHistoryStore ~= view.store or not fullView() then
		close()
		return
	end
	local startFrame, endFrame = view.store:GetRange()
	if not startFrame or not endFrame or endFrame <= startFrame then
		close()
		return
	end
	first, last = startFrame, endFrame
	frame = math.max(first, math.min(last, frame + rate * dt * fps))
	if (frame == first and rate < 0) or (frame == last and rate > 0) then
		rate = 0
	end
end

---@class (private) RewindUnitDef
---@field canFly boolean
---@field floatOnWater boolean
---@field wantedHeight number
---@field radius number

---@param state PipHistoryView
---@param program integer
local function drawUnits(state, program)
	gl.DepthTest(true)
	gl.DepthMask(true)
	gl.Blending(false)
	gl.Culling(GL.BACK)
	for i = 1, state.outCount do
		local id, defID = state.outId[i], state.outDef[i]
		local def = UnitDefs[defID] ---@type RewindUnitDef?
		if def and state.outFlags[i] % (2 * history.F_RADAR) < history.F_RADAR then
			local x, z = state.outX[i], state.outZ[i]
			local y = getGroundHeight(x, z) ---@type number
			if def.canFly then
				y = math.max(0, y) + def.wantedHeight
			elseif def.floatOnWater then
				y = math.max(0, y)
			end
			if isSphereInView(x, y, z, def.radius) then
				gl.PushMatrix()
				gl.Translate(x, y, z)
				gl.Rotate(math.deg(math.atan2(state.uVX[id], state.uVZ[id])), 0, 1, 0)
				local team = state.outTeam[i]
				local r, g, b = Spring.GetTeamColor(team)
				gl.UnitShapeTextures(defID, true)
				gl.UseShader(program)
				gl.Uniform(colorLocation, r or 1, g or 1, b or 1)
				drawShape(defID, team, true)
				gl.UseShader(0)
				gl.UnitShapeTextures(defID, false)
				gl.PopMatrix()
			end
		end
	end
	gl.Culling(false)
	gl.Blending(true)
	gl.DepthMask(false)
	gl.DepthTest(false)
end

-- Capture the terrain and historical models before Recoil draws the live units.
function widget:DrawWorldPreUnit()
	captured = false
	if not view or not shader or not fullView() then
		return
	end
	view.store:Want(frame)
	if view.outFrame ~= frame or view.generation ~= view.store.generation then
		if not view:Materialize(frame) then
			return
		end
	end
	scene = scene or gl.CreateTexture(width, height, { min_filter = GL.NEAREST, mag_filter = GL.NEAREST })
	if not scene then
		close()
		return
	end
	drawUnits(view, shader)
	gl.CopyToTexture(scene, 0, 0, vpx, vpy, width, height)
	captured = true
end

function widget:DrawScreenEffects()
	if not captured or not scene then
		return
	end
	gl.Color(1, 1, 1, 1)
	gl.Blending(false)
	gl.Texture(scene)
	gl.TexRect(0, 0, width, height, false, true)
	gl.Texture(false)
	gl.Blending(true)
end

local function clockText(f)
	local seconds = math.floor(f / fps)
	return string.format("%02d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function button(x, label, active)
	if active then
		gl.Color(0.13, 0.52, 0.55, 1)
	else
		gl.Color(0.16, 0.22, 0.28, 1)
	end
	gl.Rect(x, 10, x + 38, 44)
	gl.Color(1, 1, 1, 1)
	gl.Text(label, x + 19, 21, 15, "co")
end

function widget:DrawScreen()
	if not captured or not scene then
		return
	end
	gl.PushMatrix()
	gl.Translate(left, bottom, 0)
	gl.Scale(scale, scale, 1)
	gl.Color(0.035, 0.054, 0.076, 0.96)
	gl.Rect(0, 0, 660, 54)
	button(10, "<<", rate < 0)
	button(54, "||", rate == 0)
	button(98, ">", rate > 0)
	gl.Color(0.8, 0.9, 1, 1)
	gl.Text(title, trackLeft, 31, 13, "o")
	gl.Text(clockText(frame) .. " / " .. clockText(last), trackRight, 31, 13, "ro")
	local cursor = trackLeft + (trackRight - trackLeft) * (frame - first) / (last - first)
	gl.Color(0.27, 0.34, 0.4, 1)
	gl.Rect(trackLeft, 15, trackRight, 19)
	gl.Color(0.29, 0.88, 0.81, 1)
	gl.Rect(trackLeft, 15, cursor, 19)
	gl.Rect(cursor - 2, 10, cursor + 2, 24)
	gl.Color(0.16, 0.22, 0.28, 1)
	gl.Rect(530, 10, 650, 44)
	gl.Color(1, 1, 1, 1)
	gl.Text(live, 590, 21, 14, "co")
	gl.PopMatrix()
end

local function inside(x, y)
	return captured and x >= left and x <= left + 660 * scale and y >= bottom and y <= bottom + 54 * scale
end

function widget:IsAbove(x, y)
	return inside(x, y)
end

local function seek(x)
	local fraction = ((x - left) / scale - trackLeft) / (trackRight - trackLeft)
	frame = first + math.min(1, math.max(0, fraction)) * (last - first)
end

function widget:MousePress(x, y, buttonID)
	if buttonID ~= 1 or not inside(x, y) then
		return false
	end
	local pos = (x - left) / scale
	if pos >= 530 then
		close()
	elseif pos >= trackLeft - 10 and pos <= trackRight + 10 then
		dragging = true
		rate = 0
		seek(x)
	elseif pos < 142 then
		rate = pos < 51 and -1 or (pos < 95 and 0 or 1)
	end
	return true
end

function widget:MouseMove(x)
	if dragging then
		seek(x)
	end
end

function widget:MouseRelease()
	dragging = false
	return true
end
