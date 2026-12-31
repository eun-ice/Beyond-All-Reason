-- SPDX-License-Identifier: GPL-2.0-or-later
local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "3D Rewind",
		replaces = "Replay Rewind 3D",
		desc = "Review PIP history in 3D while spectating or watching replays",
		author = "eun-ice",
		version = "0.3.0",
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
local shadowMask ---@type string?
local shader ---@type integer?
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
	if shadowMask then
		gl.DeleteTexture(shadowMask)
		shadowMask = nil
	end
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

local uniforms = {}

-- PIP stores only X/Z for weapon effects. Expand their segments towards the camera
-- in view space, using the same game frame for seeks, pauses and reverse playback.
local effectShader ---@type integer?
local function createEffectShader()
	effectShader = gl.CreateShader({
		vertex = [[
			#version 150 compatibility
			out vec2 uv;
			out vec4 tint;
			out float age;
			void main() {
				vec4 point = gl_ModelViewMatrix * gl_Vertex;
				uv = gl_MultiTexCoord0.xy;
				age = gl_MultiTexCoord0.w;
				tint = gl_Color;
				float radius = gl_MultiTexCoord0.z;
				if (age < 0.0) {
					vec2 dir = (gl_ModelViewMatrix * vec4(gl_MultiTexCoord1.xyz, 0.0)).xy;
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
			in float age;
			out vec4 color;
			void main() {
				if (age < 0.0) {
					float core = exp(-85.0 * uv.y * uv.y);
					float halo = exp(-5.0 * uv.y * uv.y);
					float fade = age < -1.0 ? 0.12 + 0.88 * uv.x * uv.x : 1.0;
					color = vec4((vec3(core) + tint.rgb * halo) * tint.a * fade, 0.0);
					return;
				}
				vec2 p = uv * 6.0 + vec2(0.0, age * 4.0);
				float r = length(uv) + 0.06 * sin(p.x + sin(p.y)) * sin(p.y * 1.6);
				float plume = (1.0 - smoothstep(0.18, 0.94, r)) * (1.0 - age);
				float fire = max(0.0, 1.0 - age * 2.4);
				vec3 flame = mix(vec3(1.0, 0.29, 0.035), vec3(1.0, 0.95, 0.67), fire * plume);
				float smoke = plume * (1.0 - fire) * 0.52;
				color = vec4(flame * (2.1 * fire * plume) + vec3(0.16, 0.14, 0.13) * smoke, smoke);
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

---@param state PipHistoryView
local function drawEffects(state)
	-- Bound the immediate-mode work in large battles. Only visible effects count.
	local budget = 384
	for i = state.explosionCount or 0, 1, -1 do
		local hit = state.explosions[i]
		local age = (frame - hit.frame) / 24
		local size = impactSize(hit.weaponDefID)
		local y = getGroundHeight(hit.x, hit.z) + size * (0.25 + 0.8 * age)
		if isSphereInView(hit.x, y, hit.z, size) then
			impact(hit.x, y, hit.z, size * (0.55 + age * 0.75), age)
			budget = budget - 1
			if budget <= 0 then
				return
			end
		end
	end
	for i = state.beamCount or 0, 1, -1 do
		local beam = state.beams[i]
		local w = WeaponDefs[beam.weaponDefID]
		local style = w and w.visuals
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
				local thickness = math.max(2, math.min(8, style and style.thickness or 3))
				streak(beam.ox, y, beam.oz, beam.tx, ty, beam.tz, thickness, -1)
				budget = budget - 1
				if budget <= 0 then
					return
				end
			end
		end
	end
	for i = 1, state.projectileCount or 0 do
		local p = state.projectiles[i]
		local y = getGroundHeight(p.x, p.z) + 16
		if isSphereInView(p.x, y, p.z, 42) then
			local trail = math.min(1.5, 40 / math.max(1, math.sqrt(p.dirX ^ 2 + p.dirZ ^ 2)))
			gl.Color(1, 0.52, 0.16, p.alpha)
			streak(p.x - p.dirX * trail, y, p.z - p.dirZ * trail, p.x, y, p.z, 2.8, -2)
			budget = budget - 1
			if budget <= 0 then
				return
			end
		end
	end
end

local function createShader()
	shader = gl.CreateShader({
		vertex = [[
			#version 150 compatibility
			uniform mat4 viewInv, viewProj;
			uniform vec4 origin; // model base and height
			out vec3 relative;
			out float modelHeight;
			uniform vec3 sun;
			uniform float shadowPass;
			uniform sampler2D terrain;
			out vec2 uv;
			out vec3 normal, tangent, toEye;
			out float occlusion;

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
				if (shadowPass > 0.0) {
					// Project each vertex along the sun ray, correcting for the slope at the landing point.
					vec3 world = (viewInv * eye).xyz;
					vec2 slope = sun.xz / max(sun.y, 0.25);
					vec2 pos = world.xz - slope * max(0.0, world.y - ground(world.xz));
					pos = world.xz - slope * max(0.0, world.y - ground(pos));
					gl_Position = viewProj * vec4(pos.x, ground(pos) + 0.6, pos.y, 1.0);
					return;
				}
				relative = (viewInv * eye).xyz - origin.xyz;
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
			uniform sampler2D diffuse, material, normalMap, mask;
			uniform samplerCube environment;
			uniform vec4 team; // w is zero for scenery
			uniform vec3 sun, ambient, sunlight, specular;
			uniform float shadowPass, hasNormal;
			in vec2 uv;
			in vec3 normal, tangent, toEye;
			in float occlusion;
			out vec4 color;
			uniform vec4 origin;

			// Snowtarn's Ultra material ideas, adapted to BAR's model textures and reflection cube.
			// https://github.com/snowtarn/bar-web/tree/8ceb8ab/renderer/ts/webgl2/src/shaders
			uniform sampler2D mapPicture;
			uniform vec2 mapScale;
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

			vec3 shoulder(vec3 rgb) {
				float peak = max(rgb.r, max(rgb.g, rgb.b));
				float over = max(0.0, peak - 0.72);
				return rgb * min(1.0, (0.72 + 0.28 * over / (over + 0.28)) / max(peak, 0.001));
			}

			// Keep the pattern attached to the paint when the unit moves or the viewer seeks.
			void weather(inout vec3 base, inout vec3 surface, float painted, vec3 soil, float nearby) {
				vec2 p = uv * 145.0 + condition.w * vec2(53.0, 31.0);
				float grain = patches(p * 4.7);
				float dirt = 0.7 * patches(p) + 0.3 * grain;
				float exposed = 1.0 - 0.85 * painted;
				float dust = exp(-max(relative.y, 0.0) / 8.0) * dirt * exposed;
				base *= 1.0 + exposed * ((condition.w - 0.5) * 0.17 + (grain - 0.5) * 0.13) * nearby;
				base = mix(base, soil, dust * nearby * 0.65);
				// A partly built unit normally gains health as it is assembled.
				float damage = max(0.0, condition.x - condition.y);
				float burnt = smoothstep(0.86, 1.18, dirt + damage * 0.78) * min(1.0, damage * 4.0);
				burnt *= nearby * (1.0 - 0.50 * painted);
				base = mix(base, base * vec3(0.43, 0.32, 0.26), burnt);
				surface.rg *= 1.0 - burnt;
				surface.b = mix(surface.b, 0.96, burnt);
			}

			vec3 illuminate(vec3 base, vec3 surface, vec3 n, vec3 eye, vec3 soil, float ao) {
				float metal = surface.g;
				float rough = clamp(surface.b, 0.26, 1.0);
				float nDotL = max(dot(n, sun), 0.0);
				float nDotV = clamp(dot(n, eye), 0.001, 1.0);
				vec3 h = normalize(eye + sun);
				float nDotH = clamp(dot(n, h), 0.0, 1.0);
				vec3 f0 = mix(vec3(0.04), base * base, metal);
				vec3 fresnel = f0 + (1.0 - f0) * pow(1.0 - clamp(dot(eye, h), 0.0, 1.0), 5.0);
				// GGX distribution with Schlick visibility.
				float a2 = rough * rough * rough * rough;
				float d = nDotH * nDotH * (a2 - 1.0) + 1.0;
				float k = (rough + 1.0) * (rough + 1.0) / 8.0;
				float visibility = 0.25 / (mix(nDotV, 1.0, k) * mix(nDotL, 1.0, k));
				vec3 shine = fresnel * min(6.0, a2 * visibility / (d * d));
				float up = n.y * 0.5 + 0.5;
				vec3 bounce = mix(vec3(0.46) + soil * 0.75, vec3(0.93, 0.99, 1.12), up);
				vec3 reflectedDir = reflect(-eye, n);
				vec3 env = textureLod(environment, reflectedDir, rough * 5.0).rgb;
				env = mix(env, soil, 0.55 * (1.0 - smoothstep(-0.45, 0.0, reflectedDir.y)));
				float rim = pow(1.0 - nDotV, 3.0);
				vec3 indirect = env * (f0 + (1.0 - f0) * rim) * (1.0 - rough * 0.72);
				vec3 lit = base * (ambient * bounce * ao + sunlight * nDotL * (1.0 - metal * 0.45));
				lit += shine * specular * nDotL + indirect * ao + base * surface.r;
				return lit + vec3(0.74, 0.88, 1.0) * rim * up * 0.27;
			}

			vec3 nanoframe(vec3 lit) {
				float h = clamp(relative.y / modelHeight, 0.0, 1.0);
				float progress = condition.x;
				float beat = 0.5 + 0.5 * sin(gameFrame * 0.15);
				float scan = 0.5 + 0.5 * cos(relative.y * 1.55 - gameFrame * 0.24);
				vec3 energy = team.rgb * 0.93 + vec3(0.10, 0.20, 0.23);
				vec3 cell = relative / 8.0;
				vec3 pixel = fwidth(cell);
				vec3 toEdge = abs(fract(cell + 0.5) - 0.5) / max(pixel, vec3(0.001));
				vec3 lines = (1.0 - smoothstep(vec3(0.0), vec3(1.0), toEdge)) * step(vec3(0.001), pixel);
				float wire = max(max(lines.x, lines.y), lines.z) * (1.0 - smoothstep(0.4, 1.0, length(pixel)));
				vec3 grid = energy * (0.25 + 0.32 * scan + 0.15 * beat) + wire * (0.33 + energy * 0.55);
				float front = progress + 0.018 * sin(relative.x * 0.3 + gameFrame * 0.11);
				float edge = 1.0 - smoothstep(0.0, 0.055, abs(h - front));
				return mix(lit, grid, smoothstep(front - 0.07, front + 0.04, h)) + edge * (energy + 0.5);
			}

			void main() {
				if (shadowPass < 0.0) {
					vec2 d = 0.45 / vec2(textureSize(mask, 0));
					float coverage = texture(mask, uv + d).r + texture(mask, uv - d).r
						+ texture(mask, uv + vec2(d.x, -d.y)).r + texture(mask, uv + vec2(-d.x, d.y)).r;
					color = vec4(0.02, 0.025, 0.04, -shadowPass * coverage * 0.25);
					return;
				}
				vec4 extra = texture(material, uv);
				if (extra.a < 0.5) discard;
				if (shadowPass > 0.0) {
					color = vec4(1.0);
					return;
				}

				vec3 n = normalize(normal);
				if (hasNormal > 0.0 && dot(tangent, tangent) > 0.01) {
					vec3 t = normalize(tangent);
					vec3 detail = texture(normalMap, uv).rgb * 2.0 - 1.0;
					n = normalize(mat3(t, cross(n, t), n) * detail);
				}

				vec4 texel = texture(diffuse, uv);
				float painted = texel.a * team.a;
				vec3 base = mix(texel.rgb, team.rgb, painted);
				vec3 eye = normalize(toEye);
				float nearby = 1.0 - smoothstep(900.0, 3500.0, length(toEye));
				vec3 soil = vec3(0.33, 0.30, 0.26);
				vec3 surface = extra.rgb;
				if (team.a > 0.0 && nearby > 0.0) {
					if (mapScale.x > 0.0) soil = textureLod(mapPicture, origin.xz * mapScale, 2.0).rgb;
					weather(base, surface, painted, soil, nearby);
				}
				// Scenery has no vertex AO encoded in its UVs.
				float ao = mix(1.0, 0.43 + 0.57 * occlusion, team.a);
				vec3 rgb = illuminate(base, surface, n, eye, soil, ao);
				if (team.a > 0.0) {
					rgb *= 1.0 - 0.29 * exp(-max(relative.y, 0.0) / 4.0);
					rgb += team.rgb * painted * 0.28;
					if (condition.x < 1.0) rgb = nanoframe(rgb);
					rgb += vec3(1.0, 0.49, 0.21) * condition.z * 0.52;
					rgb = mix(rgb, team.rgb, (1.0 - nearby) * 0.55);
				}
				for (int i = 0; i < burstCount; ++i) {
					vec3 ray = bursts[i].xyz - (origin.xyz + relative);
					float dist2 = max(dot(ray, ray), 0.01);
					float falloff = max(0.0, 1.0 - dist2 * bursts[i].w);
					float facing = max(dot(n, ray) * inversesqrt(dist2), 0.0);
					rgb += vec3(1.0, 0.46, 0.13) * (0.3 + base) * facing * falloff * falloff;
				}
				color = vec4(shoulder(rgb), 1.0);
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
		},
	})
	if not shader or shader == 0 then
		Spring.Echo(gl.GetShaderLog())
		shader = nil
		return false
	end
	createEffectShader()
	for i = 1, 4 do
		burstLocations[i] = gl.GetUniformLocation(shader, "bursts[" .. (i - 1) .. "]")
	end
	for _, name in ipairs({
		"origin",
		"condition",
		"mapScale",
		"gameFrame",
		"burstCount",
		"viewInv",
		"viewProj",
		"sun",
		"ambient",
		"sunlight",
		"specular",
		"team",
		"hasNormal",
		"shadowPass",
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
	shadowDensity = gl.GetSun("shadowDensity", "ground")
	if shadowDensity then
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
	if effectShader then
		gl.DeleteShader(effectShader)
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
	if entry then
		local y = getGroundHeight(entry.x, entry.z)
		if not isSphereInView(entry.x, y, entry.z, def.radius) then
			return
		end
		gl.PushMatrix()
		gl.Translate(entry.x, y, entry.z)
		gl.Rotate(entry.heading * 360 / 65536, 0, 1, 0)
	else
		gl.PushMatrix()
		gl.FeatureMultMatrix(id)
	end
	gl.FeatureShapeTextures(defID, true)
	gl.FeatureShape(defID, gaiaTeam, true)
	gl.FeatureShapeTextures(defID, false)
	gl.PopMatrix()
end

---@param state PipHistoryView
local function drawFeatures(state)
	local known = state:CollectFeatures(frame)
	local visibleFeatures = Spring.GetVisibleFeatures(-1, 0, false, false)
	gl.Uniform(uniforms.team, 0, 0, 0, 0)
	gl.Uniform(uniforms.hasNormal, 0)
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
---@field isBuilding boolean
---@field radius number
---@field customParams table<string, string>

-- Reuse the visible list for both passes. PIP has no altitude or piece poses.
---@class (private) RewindModel
---@field x number
---@field y number
---@field z number
---@field defID integer
---@field team integer
---@field angle number
---@field normalMap string|false
---@field height number
---@field seed number
---@field health number
---@field build number
---@field flash number
---@field tilt number?
---@field axisX number
---@field axisZ number
---@field shadow boolean

local visibleUnits = {} ---@type RewindModel[]
local modelHeights = {} ---@type table<integer, number>
local function modelHeight(defID, radius)
	if not modelHeights[defID] then
		local bounds = Spring.GetUnitDefDimensions(defID)
		modelHeights[defID] = math.max(1, bounds and bounds.maxy or radius)
	end
	return modelHeights[defID]
end

---@param state PipHistoryView
local function collectUnits(state)
	local cx, cy, cz = Spring.GetCameraPosition()
	local count, castShadows = 0, false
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
				count = count + 1
				local unit = visibleUnits[count] or {}
				---@cast unit RewindModel
				visibleUnits[count] = unit
				unit.x, unit.y, unit.z = x, y, z
				unit.defID, unit.team = defID, state.outTeam[i]
				unit.angle = math.deg(math.atan2(state.uVX[id], state.uVZ[id]))
				unit.normalMap = def.customParams.normaltex or false
				unit.height = modelHeight(defID, def.radius)
				unit.seed = (id * 0.61803398875) % 1
				unit.health = (state.outHealth and state.outHealth[i] or 100) * 0.01
				unit.build = state.outBuild and state.outBuild[i] or 1
				unit.flash = state.flashes and state.flashes[id] or 0
				unit.tilt = nil
				if not (def.canFly or def.floatOnWater or def.isBuilding) then
					local nx, ny, nz = Spring.GetGroundNormal(x, z)
					if ny < 0.9999 then
						unit.tilt, unit.axisX, unit.axisZ = math.deg(math.acos(ny)), nz, -nx
					end
				end
				local distanceSq = (x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2
				unit.shadow = y >= 0 and distanceSq < (def.radius * 110) ^ 2
				castShadows = castShadows or unit.shadow
			end
		end
	end
	return count, castShadows
end

local function drawModels(count, shadows)
	local currentNormal ---@type string|false|nil
	for i = 1, count do
		local unit = visibleUnits[i]
		---@cast unit -nil
		if not shadows or unit.shadow then
			gl.PushMatrix()
			gl.Translate(unit.x, unit.y, unit.z)
			if unit.tilt then
				gl.Rotate(unit.tilt, unit.axisX, 0, unit.axisZ)
			end
			gl.Rotate(unit.angle, 0, 1, 0)
			if not shadows then
				gl.Uniform(uniforms.origin, unit.x, unit.y, unit.z, unit.height)
				gl.Uniform(uniforms.condition, unit.build, unit.health, unit.flash, unit.seed)
				local r, g, b = Spring.GetTeamColor(unit.team)
				gl.Uniform(uniforms.team, r or 1, g or 1, b or 1, 1)
				if currentNormal ~= unit.normalMap then
					currentNormal = unit.normalMap
					local bound = currentNormal and gl.Texture(2, currentNormal)
					gl.Uniform(uniforms.hasNormal, bound and 1 or 0)
				end
			end
			gl.UnitShapeTextures(unit.defID, true)
			drawShape(unit.defID, unit.team, true)
			gl.UnitShapeTextures(unit.defID, false)
			gl.PopMatrix()
		end
	end
end

local function drawMask(count)
	gl.Clear(GL.COLOR_BUFFER_BIT, 0, 0, 0, 0)
	gl.LoadMatrix("view")
	drawModels(count, true)
end

-- Merge silhouettes before compositing. Overlapping parts must not darken
-- the ground twice, and projected shadows must never erase another model.
local function drawShadows(count, strength)
	shadowMask = shadowMask
		or gl.CreateTexture(math.ceil(width / 2), math.ceil(height / 2), {
			fbo = true,
			min_filter = GL.LINEAR,
			mag_filter = GL.LINEAR,
			wrap_s = GL.CLAMP_TO_EDGE,
			wrap_t = GL.CLAMP_TO_EDGE,
		})
	if not shadowMask or not gl.Texture(4, "$heightmap") then
		return
	end
	gl.DepthTest(false)
	gl.DepthMask(false)
	gl.Uniform(uniforms.shadowPass, 1)
	gl.RenderToTexture(shadowMask, drawMask, count)
	gl.Texture(4, false)
	gl.Uniform(uniforms.shadowPass, -strength)
	gl.Texture(3, shadowMask)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
	gl.Blending(false)
	gl.Texture(3, false)
	gl.Uniform(uniforms.shadowPass, 0)
end

---@param state PipHistoryView
---@param program integer
local function drawScene(state, program)
	local count, castShadows = collectUnits(state)
	gl.Blending(false)
	gl.Culling(false)
	gl.UseShader(program)
	local sx, sy, sz = gl.GetSun()
	gl.UniformMatrix(uniforms.viewInv, "viewinverse")
	gl.Uniform(uniforms.sun, sx, sy, sz)
	local strength = math.min(0.42, gl.GetSun("shadowDensity", "unit") * 0.4)
	if castShadows and sy > 0 and strength > 0 then
		gl.UniformMatrix(uniforms.viewProj, "viewprojection")
		drawShadows(count, strength)
	end
	gl.Uniform(uniforms.ambient, gl.GetSun("ambient", "unit"))
	gl.Uniform(uniforms.sunlight, gl.GetSun("diffuse", "unit"))
	gl.Uniform(uniforms.specular, gl.GetSun("specular", "unit"))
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
	if state.CollectFeatures then
		drawFeatures(state)
	end
	drawModels(count, false)
	if effectShader and ((state.explosionCount or 0) + (state.beamCount or 0) + (state.projectileCount or 0) > 0) then
		gl.DepthMask(false)
		gl.Blending(GL.ONE, GL.ONE_MINUS_SRC_ALPHA)
		gl.UseShader(effectShader)
		gl.BeginEnd(GL.QUADS, drawEffects, state)
		gl.MultiTexCoord(1, 0, 0, 0)
		gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
		gl.Color(1, 1, 1, 1)
	end
	gl.UseShader(0)
	gl.Texture(6, false)
	gl.Texture(5, false)
	gl.Texture(2, false)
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
		if type(view.CollectEvents) == "function" then
			view:CollectEvents(frame, 24, 10, 0)
		end
		if type(view.CollectProjectiles) == "function" then
			view:CollectProjectiles(frame)
		end
	end
	scene = scene or gl.CreateTexture(width, height, { min_filter = GL.NEAREST, mag_filter = GL.NEAREST })
	if not scene then
		Spring.Echo(label("render"))
		close()
		return
	end
	drawScene(view, shader)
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
