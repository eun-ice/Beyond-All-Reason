-- SPDX-License-Identifier: GPL-2.0-or-later
local widget = widget

function widget:GetInfo()
	return {
		name = "3D Rewind",
		replaces = "Replay Rewind 3D",
		desc = "Review PIP history in 3D while spectating or watching replays",
		author = "eun-ice",
		version = "0.1.0",
		license = "GNU GPL, v2 or later",
		layer = -99999,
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
local shader ---@type integer?
local colorLocation ---@type integer
local shadowDensity ---@type number?
local width, height, vpx, vpy = Spring.GetViewGeometry()
local left, bottom, scale = 0, 0, 1 ---@type number, number, number
local frame, first, last, rate = 0, 0, 0, 0 ---@type number, number, number, number
local dragging, captured = false, false
local title, exitLabel, sourceLabel
local fps = Game.gameSpeed
local panelWidth, panelHeight = 590, 72
local trackLeft, trackRight = 146, 476
local tabLeft, tabRight = 217, 373

local function releaseTexture()
	captured = false
	if scene then
		gl.DeleteTexture(scene)
		scene = nil
	end
end

local function close()
	-- Leave any lighting changes made by the map or the user intact.
	if shadowDensity and gl.GetSun("shadowDensity", "ground") == 0 then
		Spring.SetSunLighting({ groundShadowDensity = shadowDensity })
	end
	shadowDensity = nil
	view = nil
	dragging = false
	releaseTexture()
end

local function resize()
	width, height, vpx, vpy = Spring.GetViewGeometry()
	scale = math.min(width / (panelWidth + 16), math.max(0.82, height / 900) * Spring.GetConfigFloat("ui_scale", 1))
	left, bottom = (width - panelWidth * scale) / 2, 24 * scale
	releaseTexture()
end

widget.ViewResize = resize

local function fullView()
	local spec, full = Spring.GetSpectatingState()
	return (spec or replay) and full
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
			uniform sampler2D material;
			uniform vec4 team; // w is zero for scenery
			in vec2 uv;
			in vec3 normal;
			out vec4 color;
			void main() {
				vec4 texel = texture(diffuse, uv);
				vec4 extra = texture(material, uv);
				if (extra.a < 0.5) discard;
				float lighting = 0.82 + 0.48 * max(0.0, dot(normalize(normal),normalize(vec3(0.3,0.65,0.8))));
				vec3 albedo = mix(texel.rgb, team.rgb, texel.a * team.a);
				// Keep tiny silhouettes distinguishable at strategic zoom.
				float tint = smoothstep(900.0, 3500.0, 1.0 / gl_FragCoord.w);
				color = vec4(mix(albedo * (lighting + extra.r), team.rgb, tint * team.a * 0.55), 1.0);
			}
		]],
		uniformInt = { diffuse = 0, material = 1 },
	})
	if not shader or shader == 0 then
		Spring.Echo(gl.GetShaderLog())
		shader = nil
		return false
	end
	colorLocation = gl.GetUniformLocation(shader, "team")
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

local function toggle()
	if not eligible() then
		return false
	end
	if view then
		close()
		return true
	end
	if not visible() then
		return false
	end

	local store, reason, startFrame, endFrame = available()
	if not store then
		Spring.Echo(label(reason))
		return true
	end
	if not history then
		local ok, lib = pcall(VFS.Include, "luaui/Include/pip_history.lua", widget, VFS.ZIP)
		if not ok or type(lib) ~= "table" or not lib.newView or not lib.F_RADAR then
			Spring.Echo(label("history"))
			return true
		end
		history = lib
	end
	if not shader and not createShader() then
		Spring.Echo(label("render"))
		return true
	end
	first, last = startFrame, endFrame
	frame = math.max(first, last - 10 * fps)
	rate = 0
	view = history.newView(store)
	-- Terrain already contains shadows from the live frame when DrawPreDecals runs.
	if Spring.SetSunLighting then
		shadowDensity = gl.GetSun("shadowDensity", "ground")
		Spring.SetSunLighting({ groundShadowDensity = 0 })
	end
	return true
end

function widget:Initialize()
	resize()
	widgetHandler:AddAction("rewind3d", toggle, nil, "tp")
end

function widget:LanguageChanged()
	title, exitLabel, sourceLabel = nil, nil, nil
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
	local store, _, startFrame, endFrame = available()
	if not visible() or store ~= view.store then
		close()
		return
	end
	first, last = startFrame, endFrame
	frame = math.max(first, math.min(last, frame + rate * dt * fps))
	if (frame == first and rate < 0) or (frame == last and rate > 0) then
		rate = 0
	end
end

-- Recoil draws features after our capture. Use the same feature ledger as PIP
-- so reclaimed trees and wrecks appear only at the appropriate time.
local function drawFeature(defID, id, entry)
	local def = FeatureDefs[defID]
	if not def or def.drawType ~= 0 then
		return
	end
	local y
	if entry then
		y = getGroundHeight(entry.x, entry.z)
		if not isSphereInView(entry.x, y, entry.z, def.radius) then
			return
		end
	end
	gl.PushMatrix()
	if entry then
		gl.Translate(entry.x, y, entry.z)
		gl.Rotate(entry.heading * 360 / 65536, 0, 1, 0)
	else
		gl.FeatureMultMatrix(id)
	end
	gl.FeatureShapeTextures(defID, true)
	gl.FeatureShape(defID, gaiaTeam, true)
	gl.FeatureShapeTextures(defID, false)
	gl.PopMatrix()
end

local function drawFeatures(state)
	local known = state:CollectFeatures(frame)
	local visibleFeatures = Spring.GetVisibleFeatures(-1, 0, false, false)
	gl.Uniform(colorLocation, 0, 0, 0, 0)
	for i = 1, #visibleFeatures do
		local id = visibleFeatures[i]
		if not known[id] then
			drawFeature(Spring.GetFeatureDefID(id), id)
		end
	end
	for i = 1, state.featureCount do
		local entry = state.features[i]
		drawFeature(entry.defID, nil, entry)
	end
end

---@class (private) RewindUnitDef
---@field canFly boolean
---@field floatOnWater boolean
---@field wantedHeight number
---@field radius number

---@param state PipHistoryView
---@param program integer
local function drawModels(state, program)
	gl.DepthTest(GL.LEQUAL)
	gl.DepthMask(true)
	gl.Blending(false)
	gl.Culling(GL.BACK)
	gl.UseShader(program)
	if state.CollectFeatures then
		drawFeatures(state)
	end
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
				gl.Uniform(colorLocation, r or 1, g or 1, b or 1, 1)
				drawShape(defID, team, true)
				gl.UnitShapeTextures(defID, false)
				gl.PopMatrix()
			end
		end
	end
	gl.UseShader(0)
	gl.Culling(false)
	gl.Blending(true)
	gl.DepthMask(false)
	gl.DepthTest(false)
end

-- Capture before DrawWorldPreUnit adds contact shadows for live buildings and wrecks.
function widget:DrawPreDecals()
	captured = false
	if not view or not shader or not visible() or not fullView() or view.store ~= WG.pipHistoryStore then
		return
	end
	view.store:Want(frame)
	if view.outFrame ~= frame or view.generation ~= view.store.generation then
		if not view:Materialize(frame) then
			close()
			return
		end
	end
	scene = scene or gl.CreateTexture(width, height, { min_filter = GL.NEAREST, mag_filter = GL.NEAREST })
	if not scene then
		Spring.Echo(label("render"))
		close()
		return
	end
	drawModels(view, shader)
	gl.CopyToTexture(scene, 0, 0, vpx, vpy, width, height)
	captured = true
end

function widget:DrawScreenEffects()
	if not captured or not scene or not visible() or not fullView() then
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

local function target(x, y)
	if not visible() then
		return
	end
	x, y = (x - left) / scale, (y - bottom) / scale
	if not view then
		if x >= tabLeft and x <= tabRight and y >= 0 and y <= 36 then
			return "open"
		end
	elseif x >= 0 and x <= panelWidth and y >= 0 and y <= panelHeight then
		if x >= trackLeft - 10 and x <= trackRight + 10 then
			return "controls"
		end
		if y >= 14 and y <= 58 then
			if x >= 494 and x <= 578 then
				return "close"
			end
			if x >= 12 and x < 52 then
				return "back"
			end
			if x >= 52 and x < 92 then
				return "pause"
			end
			if x >= 92 and x < 132 then
				return "play"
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
		local _, reason = available()
		return label(reason or "help")
	end
	if item and item ~= "panel" then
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

local function box(x, y, w, h, active, hovered)
	if active then
		gl.Color(0.08, 0.44, 0.43, 1)
	elseif hovered then
		gl.Color(0.22, 0.33, 0.4, 1)
	else
		gl.Color(0.12, 0.18, 0.23, 1)
	end
	gl.Rect(x, y, x + w, y + h)
	gl.Color(0.94, 0.98, 1, 1)
end

local function drawPanel(hover)
	gl.Color(0.025, 0.045, 0.065, 0.97)
	gl.Rect(0, 0, panelWidth, panelHeight)
	box(12, 16, 38, 40, rate < 0, hover == "back")
	gl.BeginEnd(GL.TRIANGLES, rewindIcon, 31, 36)
	box(53, 16, 38, 40, rate == 0, hover == "pause")
	gl.Rect(66, 29, 70, 43)
	gl.Rect(74, 29, 78, 43)
	box(94, 16, 38, 40, rate > 0, hover == "play")
	gl.BeginEnd(GL.TRIANGLES, triangle, 113, 36, 1)
	box(494, 16, 84, 40, false, hover == "close")
	gl.Text(exitLabel, 536, 31, 15, "co")
	gl.Color(0.35, 0.92, 0.83, 1)
	gl.Text(title, trackLeft, 43, 15, "o")
	gl.Color(0.9, 0.95, 1, 1)
	gl.Text(clockText(frame) .. "   /   " .. clockText(last) .. "   " .. sourceLabel, trackRight, 43, 13, "ro")
	local cursor = trackLeft + (trackRight - trackLeft) * (frame - first) / (last - first)
	gl.Color(0.26, 0.35, 0.42, 1)
	gl.Rect(trackLeft, 21, trackRight, 26)
	gl.Color(0.26, 0.87, 0.76, 1)
	gl.Rect(trackLeft, 21, cursor, 26)
	gl.Color(1, 1, 1, 1)
	local grip = (hover == "controls" or dragging) and 4 or 2
	gl.Rect(cursor - grip, 15, cursor + grip, 32)
end

function widget:DrawScreen()
	if not visible() then
		return
	end
	if not title then
		title, exitLabel, sourceLabel = label("open"), label("exit"), label(replay and "replay" or "live")
	end
	local hover = target(Spring.GetMouseState())
	gl.PushMatrix()
	gl.Translate(left, bottom, 0)
	gl.Scale(scale, scale, 1)
	if view then
		drawPanel(hover)
	else
		box(tabLeft, 0, tabRight - tabLeft, 36, false, hover == "open")
		gl.Color(0.35, 0.92, 0.83, 1)
		gl.BeginEnd(GL.TRIANGLES, rewindIcon, tabLeft + 22, 18)
		gl.Color(1, 1, 1, 1)
		gl.Text(title, tabLeft + 94, 13, 15, "co")
	end
	gl.PopMatrix()
	gl.Color(1, 1, 1, 1)
end

local function seek(x)
	local fraction = ((x - left) / scale - trackLeft) / (trackRight - trackLeft)
	frame = first + math.min(1, math.max(0, fraction)) * (last - first)
end

function widget:MousePress(x, y, button)
	local item = target(x, y)
	if not item then
		return false
	end
	if button ~= 1 then
		return true
	end
	if item == "open" then
		toggle()
	elseif item == "close" then
		close()
	elseif item == "controls" then
		dragging = true
		rate = 0
		seek(x)
	elseif item == "back" then
		rate = -1
	elseif item == "play" then
		rate = 1
	elseif item == "pause" then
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
	if key == 27 and view and eligible() then
		close()
		return true
	end
	return false
end
