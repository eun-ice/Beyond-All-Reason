local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "Mouse Down Decides",
		desc = "Keeps the target under the mouse when a construction right-click starts.",
		author = "eun-ice",
		license = "GNU GPL, v2 or later",
		layer = -2, -- Before the turret range and area command filters.
		enabled = false,
	control = true,
		handler = true,
	}
end

local RIGHT_MOUSE = 3
local targetCommands = {
	[CMD.REPAIR] = { unit = true },
	[CMD.RECLAIM] = { unit = true, feature = true },
	[CMD.RESURRECT] = { feature = true },
	[CMD.CAPTURE] = { unit = true },
}

local press
local rightPressSinceUpdate = false

local function getActiveCommand()
	local _, cmdID = Spring.GetActiveCommand()
	return cmdID
end

local function aboveInterface(x, y)
	return Spring.IsAboveMiniMap(x, y) or widgetHandler:IsAbove(x, y)
end

local function targetExists(click)
	if click.invalid then
		return false
	end
	if click.isFeature then
		return Spring.ValidFeatureID(click.targetID)
	end
	return Spring.ValidUnitID(click.targetID) and not Spring.GetUnitIsDead(click.targetID)
end

local function issueOrder(click, options)
	local target = click.targetID + (click.isFeature and Game.maxUnits or 0)
	local params = { target }
	if not widgetHandler:CommandNotify(click.cmdID, params, options) then
		Spring.GiveOrder(click.cmdID, params, options.coded)
	end
end

function widget:MousePress(x, y, button)
	local previousPress = press
	press = nil
	if button ~= RIGHT_MOUSE then
		return false
	end
	local multiplePresses = previousPress ~= nil or rightPressSinceUpdate
	rightPressSinceUpdate = true
	-- The engine can batch several releases before delivering their CommandNotify calls.
	if multiplePresses or Spring.GetSpectatingState() or getActiveCommand() then
		return false
	end
	local _, _, left, middle = Spring.GetMouseState()
	if left or middle or aboveInterface(x, y) then
		return false
	end
	local _, cmdID = Spring.GetDefaultCommand()
	local allowedTargets = targetCommands[cmdID]
	if not allowedTargets then
		return false
	end
	local targetType, targetID = Spring.TraceScreenRay(x, y)
	if targetID and allowedTargets[targetType] then
		press = { x = x, y = y, cmdID = cmdID, targetID = targetID, isFeature = targetType == "feature" }
	end
	return false -- Recoil retains the gesture, its cursor, and its area-drag handling.
end

function widget:CommandNotify(cmdID, params, options)
	if not press or not options.right or select(5, Spring.GetMouseState()) then
		return false
	end
	local click = press
	press = nil -- Also clears a native area command and prevents recursive interception.
	if click.cmdID ~= cmdID or #params ~= 1 then
		return false
	end
	if not targetExists(click) then
		return true
	end
	local target = click.targetID + (click.isFeature and Game.maxUnits or 0)
	if params[1] == target then
		return false
	end
	issueOrder(click, options)
	return true
end

function widget:Update()
	rightPressSinceUpdate = false
	if not press then
		return
	end
	local x, y, left, middle, right, offscreen = Spring.GetMouseState()
	if left or middle or offscreen or widgetHandler.mouseOwner then
		press = nil
		return
	end
	if right then
		if getActiveCommand() then
			press = nil
			return
		end
		press.observed = true
		press.moved = press.moved or x ~= press.x or y ~= press.y
		return
	end
	local click = press
	press = nil
	local activeCmdID = getActiveCommand()
	-- No native order arrived. Recover a stationary click when its target moved off the cursor.
	-- Leave other gestures alone here because Lua does not receive their native mouse deltas.
	if not click.observed or click.moved or x ~= click.x or y ~= click.y
		or not targetExists(click) or (activeCmdID and activeCmdID ~= click.cmdID) or aboveInterface(x, y)
		or Spring.TraceScreenRay(x, y) ~= "ground" then
		return
	end
	if activeCmdID then
		-- A native release that found no target can leave the default command active.
		Spring.SetActiveCommand(0)
	end
	local alt, ctrl, meta, shift = Spring.GetModKeyState()
	if Spring.GetInvertQueueKey and Spring.GetInvertQueueKey() then
		shift = not shift
	end
	local coded = CMD.OPT_RIGHT + (alt and CMD.OPT_ALT or 0) + (ctrl and CMD.OPT_CTRL or 0)
		+ (meta and CMD.OPT_META or 0) + (shift and CMD.OPT_SHIFT or 0)
	issueOrder(click, { right = true, alt = alt, ctrl = ctrl, meta = meta, shift = shift, coded = coded })
end

function widget:UnitDestroyed(unitID)
	if press and not press.isFeature and press.targetID == unitID then
		press.invalid = true
	end
end

function widget:FeatureDestroyed(featureID)
	if press and press.isFeature and press.targetID == featureID then
		press.invalid = true
	end
end

function widget:SelectionChanged()
	press = nil
end
