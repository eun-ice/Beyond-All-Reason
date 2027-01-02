-- SPDX-License-Identifier: GPL-2.0-or-later
-- One append-only file per replay. A committed record contains the PIP
-- snapshot/delta, its feature changes and a separate 3D detail block.
---@class (private) RewindCache
---@field path string
---@field signature string
---@field endBase number?
---@field endOffset number?
---@field ticks table[]
---@field keys integer[]
---@field last number
---@field loaded number
---@field file file
---@field writer file?
---@field disabled boolean?
---@field maxBytes number?
---@field selected integer?
---@field blocks table
---@field core table
---@field anchors table
---@field hp number?
---@field step number
local Cache = {}
Cache.__index = Cache
local streams = { "units", "moves", "expl", "events", "proj", "pend", "hp", "bld", "dmg", "cam", "sel", "cur", "res" }
local stats = { "metalProduced", "energyProduced", "metalExcess", "energyExcess", "damageDealt" }
local limit = 8 * 1024 * 1024
local function number(n)
	assert(n >= 0 and n <= limit)
	return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536))
end
local function put(buf, s)
	buf[#buf + 1] = number(s and #s or 0)
	if s then
		buf[#buf + 1] = s
	end
end
local function reader(data)
	assert(#data <= limit)
	local pos = 1
	local function integer()
		local a, b, c = data:byte(pos, pos + 2)
		assert(c, "short integer")
		pos = pos + 3
		return a + b * 256 + c * 65536
	end
	local function get()
		local n = integer()
		if n == 0 then
			return nil
		end
		local start = pos
		pos = pos + n
		assert(pos <= #data + 1, "short field")
		return data:sub(start, pos - 1)
	end
	return get,
		integer,
		function()
			assert(pos == #data + 1, "trailing bytes")
		end,
		function()
			return pos <= #data
		end
end

function Cache.packStreams(t)
	local buf = {}
	for _, k in ipairs(streams) do
		put(buf, t[k])
	end
	return assert(VFS.ZlibCompress(table.concat(buf)))
end

function Cache.unpackStreams(data)
	local get, _, finish = reader(VFS.ZlibDecompress(data))
	local out = {}
	for _, k in ipairs(streams) do
		out[k] = get()
	end
	finish()
	return out
end

local function floats(buf, t)
	put(buf, #t > 0 and VFS.PackF32(t))
end
local function values(get, stride)
	local raw = get()
	if not raw then
		return {}
	end
	local unpackFloats = VFS.UnpackF32 ---@type fun(data:string, start:integer, count:integer):number[]
	local v = unpackFloats(raw, 1, -1)
	assert(#v % stride == 0)
	return v
end

-- Never serialize references to live units, display lists or executable Lua.
function Cache.packDetail(first, last, source)
	local buf, anchors = {}, {}
	for id, h in pairs(source.anchors) do
		if h then
			anchors[#anchors + 1], anchors[#anchors + 2] = id, h
		end
	end
	floats(buf, anchors)
	for f = first, last do
		local row = source.event(f)
		put(buf, row and row.n > 0 and VFS.PackF32(row))
		if f % 3 == 0 then
			local t = source.sample(f)
			local list = {}
			if t then
				for id, value in pairs(t.charge) do
					list[#list + 1], list[#list + 2], list[#list + 3] = id, t.generators[id], value
				end
				for id, value in pairs(t.emp or {}) do
					list[#list + 1], list[#list + 2], list[#list + 3] = id, -1, value
				end
			end
			floats(buf, list)
			put(buf, t and t.vitals)
			put(buf, t and t.shots)
			put(buf, t and t.streams)
			buf[#buf + 1] = number(t and t.compact and 1 or 0)
			-- Poses are the largest stream. Keep two per second on disk.
			if f % 15 == 0 then
				if t then
					for id, pose in pairs(t) do
						if type(id) == "number" then
							buf[#buf + 1] = number(id + 1)
							put(buf, pose)
						end
					end
				end
				buf[#buf + 1] = number(0)
				local m = source.motion(f) or {}
				put(buf, m.headings)
				put(buf, m.aims)
				put(buf, m.flights)
				put(buf, m.plans)
				local a = { m.wind or 0 }
				local hud = source.stats(f)
				if hud then
					for i = 1, 2 do
						for _, k in ipairs(stats) do
							a[#a + 1] = hud[i][k] or 0
						end
					end
				end
				floats(buf, a)
			end
		end
	end
	-- Optional numeric snapshot at the tick boundary. Older blocks end
	-- after the samples, so an existing cache can still be extended.
	local roster = source.roster and source.roster(last)
	if roster then
		floats(buf, roster)
	end
	local data = table.concat(buf)
	assert(#data <= limit)
	return assert(VFS.ZlibCompress(data))
end

function Cache.unpackDetail(data, first, last)
	local get, integer, finish, more = reader(VFS.ZlibDecompress(data))
	local out = { samples = {}, motion = {}, events = {}, stats = {}, anchors = {} }
	local anchors = values(get, 2)
	for i = 1, #anchors, 2 do
		out.anchors[anchors[i]] = anchors[i + 1]
	end
	for f = first, last do
		local row = values(get, 4)
		if #row > 0 then
			assert(#row <= 128)
			row.n, row.frame = #row, f
			out.events[f] = row
		end
		if f % 3 == 0 then
			local t = { frame = f, generators = {}, charge = {} }
			local list = values(get, 3)
			for i = 1, #list, 3 do
				local id, def, v = list[i], list[i + 1], list[i + 2]
				if def < 0 then
					t.emp = t.emp or {}
					t.emp[id] = v
				else
					t.generators[id], t.charge[id] = def, v
				end
			end
			t.vitals, t.shots, t.streams = get(), get(), get()
			if integer() == 1 then
				t.compact = true
			end
			out.samples[f] = t
			if f % 15 == 0 then
				local id = integer()
				while id > 0 do
					t[id - 1] = get()
					id = integer()
				end
				local m = { frame = f, headings = get(), aims = get(), flights = get(), plans = get() }
				out.motion[f] = m
				local a = values(get, 1)
				m.wind = a[1]
				if #a == 11 then
					local hud = { {}, {} } ---@type [table,table]
					for i = 1, 2 do
						for j, k in ipairs(stats) do
							hud[i][k] = a[1 + (i - 1) * 5 + j]
						end
					end
					out.stats[f] = hud
				end
			end
		end
	end
	if more() then
		out.roster = values(get, 4)
		assert(#out.roster <= 4096)
	end
	finish()
	return out
end

function Cache:roster()
	local block = self.blocks[self.selected]
	return block and block.roster
end

-- The launcher provides a private working copy. A footer makes an
-- interrupted append distinguishable from the last complete record.
local function signature(key)
	return "R3D1 " .. key .. "\n"
end

function Cache.open()
	local keyFile = io.open("rewind3d.key", "rb")
	if not keyFile then
		return
	end
	local key = keyFile:read("*l")
	local maxBytes = tonumber(keyFile:read("*l") or "")
	keyFile:close()
	if not key or #key ~= 64 or not key:match("^%x+$") then
		return
	end
	local self =
		setmetatable({ path = "rewind3d.bin", signature = signature(key), ticks = {}, keys = {}, last = -1 }, Cache)
	self.maxBytes = maxBytes
	self:scan()
	self.loaded = self.last
	return self
end

-- Recoil uses single-precision Lua numbers. Absolute byte offsets above
-- 16 MiB lose low bits. Seek to an aligned page, then move within it.
local page = 1024 * 1024
local function advance(base, offset, bytes)
	local n = offset + bytes
	return base + (n - n % page), n % page
end

function Cache:position(tick)
	assert(self.file:seek("set", tick.baseOffset))
	assert(self.file:seek("cur", tick.offset))
end

function Cache:index(f, key, age, spread, ally, hp, step, features, core, detail, base, offset)
	local n = #self.ticks + 1
	local tick = {
		frame = f,
		key = key == 1,
		maxAge = age,
		spread = spread,
		ally = ally - 1,
		feat = features,
		start = self.last + 1,
		offset = offset,
		baseOffset = base,
		core = core,
		detail = detail,
		index = n,
	}
	self.ticks[n] = tick
	if tick.key then
		self.keys[#self.keys + 1] = n
	end
	self.last, self.hp, self.step = f, hp, step
	base, offset = advance(base, offset, core)
	base, offset = advance(base, offset, detail + 4)
	self.endBase, self.endOffset = base, offset
	return base, offset
end

function Cache:scan()
	local file = io.open(self.path, "rb")
	if not file then
		return
	end
	if file:read(#self.signature) ~= self.signature then
		file:close()
		self.disabled = true
		return
	end
	local base, offset = 0, #self.signature
	self.disabled = true
	while true do
		local header = file:read(48)
		if not header then
			self.disabled = false
			break
		end
		if #header ~= 48 then
			break
		end
		local _, int = reader(header)
		local f, key, age, spread, ally, hp, step, feat, core, detail =
			int(), int(), int(), int(), int(), int(), int(), int(), int(), int()
		if
			f <= self.last
			or f - self.last > 600
			or key > 1
			or core == 0
			or detail == 0
			or hp < 2
			or step == 0
			or step > 600
			or feat > limit
			or core > limit
			or detail > limit
			or (self.last < 0 and key ~= 1)
		then
			break
		end
		base, offset = advance(base, offset, 48 + feat)
		local features = feat > 0 and file:read(feat) or nil
		assert(file:seek("cur", math.floor(core + detail)))
		if file:read(4) ~= "DONE" then
			break
		end
		base, offset = self:index(f, key, age, spread, ally, hp, step, features, core, detail, base, offset)
	end
	self.file = file
end

function Cache:record(store, source)
	if self.disabled or not store.ticks or not store.Streams then
		return
	end
	local tick = store.ticks[#store.ticks]
	if not tick or tick.frame <= self.last then
		return
	end
	if self.last < 0 and not tick.key or tick.frame - self.last > 600 then
		return
	end
	local opts = store.opts
	if self.hp and (self.hp ~= opts.hpStates or self.step ~= opts.tickFrames) then
		return
	end
	local data = store:Streams(tick)
	local core = Cache.packStreams(data)
	local detail = Cache.packDetail(self.last + 1, tick.frame, source)
	local feat = data.feat or ""
	local header = number(tick.frame)
		.. number(tick.key and 1 or 0)
		.. number(tick.maxAge or 0)
		.. number(tick.spread or 1)
		.. number((tick.ally or -1) + 1)
		.. number(opts.hpStates)
		.. number(opts.tickFrames)
		.. number(#feat)
		.. number(#core)
		.. number(#detail)
		.. string.rep("\0", 18)
	if not self.writer then
		local file = assert(io.open(self.path, "ab"))
		self.writer = file
		if file:seek("end", 0) == 0 then
			assert(file:write(self.signature))
		end
	end
	if self.maxBytes and assert(self.writer:seek("end", 0)) + #header + #feat + #core + #detail + 4 > self.maxBytes then
		self.disabled = true
		return
	end
	assert(self.writer:write(header, feat, core, detail, "DONE"))
	assert(self.writer:flush())
	-- Reopen only the first time. Subsequent seeks see flushed appends.
	if not self.file then
		self.file = assert(io.open(self.path, "rb"))
	end
	local base, offset = advance(self.endBase or 0, self.endOffset or #self.signature, 48 + #feat)
	self:index(
		tick.frame,
		tick.key and 1 or 0,
		tick.maxAge or 0,
		tick.spread or 1,
		(tick.ally or -1) + 1,
		opts.hpStates,
		opts.tickFrames,
		data.feat,
		#core,
		#detail,
		base,
		offset
	)
end

function Cache:close()
	if self.writer then
		self.writer:close()
	end
	local input = self.file ---@type file?
	if input then
		input:close()
	end
end

function Cache:readBlock(tick)
	self:position(tick)
	assert(self.file:seek("cur", tick.core))
	return Cache.unpackDetail(self.file:read(tick.detail), tick.start, tick.frame)
end

local function preceding(ticks, frame)
	local lo, hi = 1, #ticks
	while lo < hi do
		local mid = math.floor((lo + hi + 1) / 2)
		if ticks[mid].frame <= frame then
			lo = mid
		else
			hi = mid - 1
		end
	end
	return lo
end

-- Only the preceding keyframe through the predictor's lookahead are
-- needed. Effects reach back 110 frames, flight interpolation looks ahead 15.
function Cache:prepare(frame)
	local i = preceding(self.ticks, frame)
	if self.selected == i then
		return
	end
	local tick = assert(self.ticks[i])
	local first = tick.base or 1
	local last = i + 8
	for k in pairs(self.core) do
		if k < first - 8 or k > last then
			self.core[k] = nil
		end
	end
	local low = preceding(self.ticks, frame - 110)
	local high = math.min(#self.ticks, i + 2)
	for k in pairs(self.blocks) do
		if k < low or k > high then
			self.blocks[k] = nil
		end
	end
	for k = low, high do
		self.blocks[k] = self.blocks[k] or self:readBlock(self.ticks[k])
	end
	self.anchors = self.blocks[i].anchors
	self.selected = i
	self.selectedFrame = tick.frame
	self.debt = 2
end

function Cache:get(kind, f)
	local i = self.selected
	if not i then
		return
	end
	local k = i + math.ceil((f - self.selectedFrame) / self.step)
	local b = self.blocks[k]
	if b then
		return b[kind][f]
	end
end

-- Recoil normally collects on simulation frames. While paused, repeated
-- seeks can discard many decoded unit arrays without a single sim tick.
-- Pay down that temporary allocation incrementally, only above the margin.
function Cache:collect()
	if not self.debt or self.debt <= 0 then
		return
	end
	self.debt = self.debt - 1
	if collectgarbage and self.baseline and collectgarbage("count") > self.baseline + 32768 then
		collectgarbage("step", 4096)
	end
end

function Cache:release()
	self.blocks, self.core, self.anchors, self.selected = {}, {}, {}, nil
end

function Cache:viewer(history)
	self:release()
	self.baseline = collectgarbage and collectgarbage("count")
	local store = history.newStore({ hpStates = self.hp, tickFrames = self.step, lookaheadTicks = 8 })
	store.ticks, store.keyTicks = self.ticks, self.keys
	store.rewindCache = self
	function store:GetRange()
		return self.ticks[1].frame, self.ticks[#self.ticks].frame
	end
	local v = history.newView(store)
	local base = 1
	for i, t in ipairs(self.ticks) do
		if t.key then
			base = i
		end
		t.base = base
	end
	-- The feature ledger needs the full creation/removal log, but no unit data.
	if v.UpdateFeatureLedger then
		v:UpdateFeatureLedger()
	end
	local cache = self
	function store:Streams(tick)
		local data = cache.core[tick.index]
		if not data then
			cache:position(tick)
			data = Cache.unpackStreams(cache.file:read(tick.core))
			data.feat = tick.feat
			cache.core[tick.index] = data
		end
		return data
	end
	return v
end

-- gl.UnitPiece needs an existing unit. Before the first instance spawns,
-- use triangle pieces from the installed S3O, never geometry from the cache.
function Cache.meshes(data)
	assert(#data <= 512 * 1024 and data:sub(1, 12) == "Spring unit\0")
	local function u32(offset)
		local a, b, c, d = data:byte(offset + 1, offset + 4)
		assert(d == 0)
		return a + 256 * b + 65536 * c
	end
	local pieces, count, total = {}, 0, 0
	local function read(at)
		count = count + 1
		assert(count <= 128)
		local name = data:match("^([^%z]+)%z", u32(at) + 1)
		assert(name and #name <= 128)
		name = name:lower()
		assert(not pieces[name])
		local n, vertices = u32(at + 12), u32(at + 16)
		local length, offset = u32(at + 28), u32(at + 32)
		total = total + length + n
		assert(total <= 48000 and length % 3 == 0 and vertices + 32 * n <= #data)
		assert(length == 0 or (u32(at + 20) == 0 and u32(at + 24) == 0))
		local indices = {}
		for i = 1, length do
			local idx = u32(offset + (i - 1) * 4)
			assert(idx < n)
			indices[i] = idx
		end
		pieces[name] = { indices = indices, vertices = data:sub(vertices + 1, vertices + 32 * n) }
		local children = u32(at + 8)
		for i = 1, u32(at + 4) do
			read(u32(children + 4 * (i - 1)))
		end
	end
	read(u32(36))
	return pieces
end

local function triangles(v, indices)
	for i = 1, #indices do
		local j = indices[i] * 8
		local x, y, z = v[j + 4], v[j + 5], v[j + 6]
		-- Match Recoil's S3O loader. A NaN or infinite normal would abort
		-- the display list for the entire piece in gl.Normal.
		if x * x + y * y + z * z < math.huge then
			gl.Normal(x, y, z)
		else
			gl.Normal(0, 0, 0)
		end
		gl.TexCoord(v[j + 7], v[j + 8])
		gl.Vertex(v[j + 1], v[j + 2], v[j + 3])
	end
end

function Cache.model(path, slots)
	if not path or not path:lower():match("%.s3o$") then
		return
	end
	local parts = Cache.meshes(VFS.LoadFile(path, VFS.ZIP))
	local names = assert(Spring.GetModelPieceList(path))
	local order, model = {}, { lists = {} }
	for _, name in ipairs(names) do
		name = name:lower()
		local part = assert(parts[name])
		if #part.indices > 0 then
			order[#order + 1] = part
			if name == "d1" then
				model.door = #order
			end
			if name == "fan" then
				model.fan = #order
			end
		end
	end
	if #order ~= slots then
		return
	end
	local floats = VFS.UnpackF32 ---@type fun(data:string,start:integer,count:integer):number[]
	for i, part in ipairs(order) do
		local v = floats(part.vertices, 1, -1)
		local list = gl.CreateList(gl.BeginEnd, GL.TRIANGLES, triangles, v, part.indices)
		if not list or list == 0 then
			for _, id in ipairs(model.lists) do
				gl.DeleteList(id)
			end
			return
		end
		model.lists[i] = list
	end
	return model
end

return Cache
