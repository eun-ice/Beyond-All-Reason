local SpecEnv = VFS.Include("spec/support/spec_env.lua")
local function library()
	local env = SpecEnv.new({
		VFS = {
			ZlibCompress = function(s)
				return s
			end,
			ZlibDecompress = function(s)
				return s
			end,
			PackF32 = function(t)
				return table.concat(t, ",")
			end,
			UnpackF32 = function(s)
				local out = {}
				for n in s:gmatch("[^,]+") do
					out[#out + 1] = tonumber(n)
				end
				return out
			end,
		},
	})
	return SpecEnv.include(env, "Widgets/community/gui_rewind_3d/include/replay_cache.lua")
end

describe("3D Rewind replay cache", function()
	it("keeps binary streams and per-frame data separate from the running simulation", function()
		local cache = library()
		local stream = cache.packStreams({ units = "a\0b\n", hp = "12", res = "ab" })
		local tick = cache.unpackStreams(stream)
		assert.same({ units = "a\0b\n", hp = "12", res = "ab" }, tick)
		local sample = {
			frame = 30,
			[64] = "pose",
			vitals = "hp",
			compact = true,
			streams = "nano",
			charge = { [7] = 0.5 },
			generators = { [7] = 3 },
			emp = { [8] = -1 },
		}
		local data = cache.packDetail(28, 30, {
			sample = function(f)
				if f == 30 then
					return sample
				end
			end,
			motion = function()
				return { wind = 20, flights = "fly" }
			end,
			event = function(f)
				if f == 29 then
					return { n = 4, -3, 1, 2, 3 }
				end
			end,
			stats = function() end,
			anchors = { [7] = 8192 },
			roster = function(f)
				assert.equal(30, f)
				return { 1, 6, 1, 0, -7, 1, 3, 65 }
			end,
		})
		local block = cache.unpackDetail(data, 28, 30)
		assert.same(sample, block.samples[30])
		assert.same({ 1, 6, 1, 0, -7, 1, 3, 65 }, block.roster)
		assert.equal("fly", block.motion[30].flights)
		assert.equal(8192, block.anchors[7])
		assert.equal(-3, block.events[29][1])
	end)
	it("requires a roster field even when the HUD is disabled", function()
		local cache = library()
		local function none() end
		local block = cache.packDetail(1, 1, { anchors = {}, event = none })
		assert.is_nil(cache.unpackDetail(block, 1, 1).roster)
		-- The old layout ended after anchors and the frame's events.
		assert.has_error(function()
			cache.unpackDetail(string.rep("\0", 6), 1, 1)
		end)
	end)
	it("rejects incomplete binary records before decoding them", function()
		local cache = library()
		local data = cache.packStreams({ moves = "abcd" })
		assert.has_error(function()
			cache.unpackStreams(data:sub(1, -2))
		end)
	end)
	it("uses a separate read-only view and pages details around the selected frame", function()
		local api = library()
		local disk = setmetatable({ ticks = {}, keys = { 1 }, step = 60, hp = 16, loaded = 600 }, api)
		for i = 1, 10 do
			disk.ticks[i] = { index = i, frame = i * 60, start = (i - 1) * 60 + 1, key = i == 1 }
		end
		local reads = 0
		function disk:readBlock(tick)
			reads = reads + 1
			return { events = { [tick.frame] = tick.index }, anchors = {} }
		end
		local history = {
			newStore = function(opts)
				return { opts = opts }
			end,
			newView = function(store)
				return { store = store, UpdateFeatureLedger = function() end }
			end,
		}
		local v = disk:viewer(history)
		assert.equal(600, select(2, v.store:GetRange()))
		assert.equal(0, reads)
		disk:prepare(540)
		assert.equal(9, disk:get("events", 540))
		assert.is_true(reads <= 5)
		disk:prepare(90)
		assert.is_nil(disk:get("events", 540))
		assert.equal(1, disk:get("events", 60))
	end)
end)

it("indexes newly flushed replay details without reopening and seeks past 16 MiB", function()
	local api = library()
	local pos = 0
	local file = {
		seek = function(_, mode, n)
			pos = mode == "set" and n or pos + n
			return pos
		end,
	}
	local disk = setmetatable({
		file = file,
		writer = {
			write = function()
				return true
			end,
			flush = function()
				return true
			end,
		},
		ticks = {},
		keys = {},
		last = -1,
		signature = "header",
		endBase = 32 * 1024 * 1024,
		endOffset = 7,
	}, api)
	local store = {
		ticks = { { key = true, frame = 59 } },
		opts = { tickFrames = 60, hpStates = 16 },
		Streams = function()
			return { feat = "ab" }
		end,
	}
	local function none() end
	disk:record(store, { anchors = {}, sample = none, motion = none, event = none, stats = none })
	assert.equal(59, disk.ticks[1].frame)
	disk:position(disk.ticks[1])
	assert.equal(32 * 1024 * 1024 + 57, pos)
end)

local function triangleMesh()
	local function u(n)
		return string.char(n, 0, 0, 0)
	end
	local data = "Spring unit\0"
		.. string.rep("\0", 24)
		.. u(40)
		.. u(92)
		.. u(0)
		.. u(0)
		.. u(3)
		.. u(96)
		.. u(0)
		.. u(0)
		.. u(3)
		.. u(192)
		.. string.rep("\0", 16)
		.. "fan\0"
		.. string.rep("\0", 96)
		.. u(0)
		.. u(1)
		.. u(2)
	return data
end

it("reads only bounded triangle meshes from the game archive for missing active models", function()
	local api = library()
	local data = triangleMesh()
	local pieces = api.meshes(data)
	assert.same({ 0, 1, 2 }, pieces.fan.indices)
	assert.has_error(function()
		api.meshes(data:sub(1, -2))
	end)
	assert.has_error(function()
		api.meshes(data:sub(1, -5) .. string.char(3, 0, 0, 0))
	end)
end)

it("handles non-finite S3O normals when drawing models before their first spawn", function()
	local normals = {}
	local function call(fn, ...)
		fn(...)
		return 1
	end
	local env = SpecEnv.new({
		VFS = {
			LoadFile = triangleMesh,
			UnpackF32 = function()
				return { 0, 0, 0, 0 / 0, 0, 1, 0, 0, 1, 0, 0, 0, math.huge, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0 }
			end,
		},
		Spring = {
			GetModelPieceList = function()
				return { "fan" }
			end,
		},
		GL = { TRIANGLES = 4 },
		gl = {
			CreateList = call,
			BeginEnd = function(_, fn, ...)
				fn(...)
			end,
			Normal = function(x, y, z)
				normals[#normals + 1] = { x, y, z }
			end,
			TexCoord = function() end,
			Vertex = function() end,
		},
	})
	local api = SpecEnv.include(env, "Widgets/community/gui_rewind_3d/include/replay_cache.lua")
	assert.is_table(api.model("test.s3o", 1))
	assert.same({ { 0, 0, 0 }, { 0, 0, 0 }, { 0, 1, 0 } }, normals)
end)
