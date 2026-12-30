-- agent.lua: helpers for scripts written by tools and LLM agents. `local agent = require("agent")`;
-- states made by the Lua world topic (tools/lua_agent) already have it as the global `agent`, and SS13 as `SS13`.
--
-- Strict reads: reading a var that does not exist, calling a global proc that does not exist, or a DM runtime in a
-- proc called from Lua stops the whole run with an error naming it (pcall cannot keep the run alive). Probe with
-- agent.has_var / agent.has_proc / agent.get first when a name may be missing.
local SS13 = require("SS13")
local G = dm.global_procs

local agent = {}

-- DM #defines do not exist in Lua (an undefined name is nil, which silently passes as false)
agent.TRUE, agent.FALSE = 1, 0
agent.NORTH, agent.SOUTH, agent.EAST, agent.WEST = 1, 2, 4, 8
agent.NORTHEAST, agent.NORTHWEST, agent.SOUTHEAST, agent.SOUTHWEST = 5, 9, 6, 10
agent.UP, agent.DOWN = 16, 32

local function to_table(dm_list)
	if dm_list == nil then
		return {}
	end
	return list.to_table(dm_list)
end

-- ---- types

-- typepath from text ("/obj/item/wrench"); errors if there is no such type. Typepaths pass through.
function agent.path(text)
	if type(text) ~= "string" then
		if SS13.ispath(text) then
			return text
		end
		error("agent.path: expected a type path string, got " .. tostring(text), 2)
	end
	local path = G._text2path(text)
	if path == nil then
		error("no type " .. text .. " (agent.find_types searches types by name)", 2)
	end
	return path
end

-- types whose path or name contains `query`, as "path = name" strings, exact name matches first.
-- `base` limits the search: agent.find_types("wrench", "/obj/item")
function agent.find_types(query, base)
	return to_table(G._find_types(query, if base then agent.path(base) else nil))
end

function agent.istype(thing, path)
	return thing ~= nil and SS13.istype(thing, path)
end

-- exists and is not being deleted
function agent.valid(thing)
	return thing ~= nil and SS13.is_valid(thing)
end

-- ---- vars and procs

function agent.has_var(thing, name)
	return G._has_var(thing, name) == 1
end

-- agent.has_proc(thing, "name") for a datum's proc, agent.has_proc("name") for a global proc
function agent.has_proc(thing, name)
	if name == nil then
		return G._proc_exists(thing) == 1
	end
	return G._has_proc(thing, name) == 1
end

-- thing[name] if that var exists, else `default`
function agent.get(thing, name, default)
	if thing ~= nil and agent.has_var(thing, name) then
		return thing[name]
	end
	return default
end

-- ---- mobs

-- mobs by exact name, real name or ckey; if none, by part of the name. Players (mobs with a client) first.
-- Preference preview dummies, which carry the player's character name, are left out.
function agent.mobs(query)
	return to_table(G._find_mobs(query))
end

-- the best match of agent.mobs(query); errors if there is none
function agent.mob(query)
	local found = agent.mobs(query)
	if found[1] == nil then
		error("no mob matches " .. tostring(query) .. " (agent.players() lists the players)", 2)
	end
	return found[1]
end

-- mobs of connected clients
function agent.players()
	return to_table(G._players())
end

-- a connected player's mob: the one with this ckey, or the only player when ckey is nil
function agent.player(ckey)
	local players = agent.players()
	if ckey == nil then
		if #players == 1 then
			return players[1]
		end
		local ckeys = {}
		for _, m in players do
			table.insert(ckeys, tostring(m.ckey))
		end
		error(#players .. " players are connected (" .. table.concat(ckeys, ", ") .. "): pass a ckey", 2)
	end
	for _, m in players do
		if m.ckey == ckey then
			return m
		end
	end
	error("no connected player with ckey " .. tostring(ckey), 2)
end

-- ---- places

function agent.pos(thing)
	return G._pos(thing)
end

function agent.turf(thing)
	return SS13.get_turf(thing)
end

function agent.at(x, y, z)
	return G._locate(x, y, z)
end

-- area of a thing (get_area is a DM #define)
function agent.area(thing)
	return G._get_area(thing)
end

-- turfs of the map's instance of an area type; nil when this map has no such area
function agent.area_turfs(path)
	local area = dm.global_vars.GLOB.areas_by_type[agent.path(path)]
	if area == nil then
		return nil
	end
	return to_table(area:get_turfs_from_all_zlevels())
end

-- ---- inspection

-- multi-line text: what it is, where, health, held and worn items, reagents, traits, air
function agent.describe(thing)
	return G._describe(thing)
end

function agent.show(thing)
	print(agent.describe(thing))
end

function agent.has_trait(thing, trait)
	return G._has_trait(thing, trait) == 1
end

-- "trait <- sources" strings
function agent.traits(thing)
	return to_table(G._traits(thing))
end

-- reagents of an atom or a reagents holder, as { ["/datum/reagent/x"] = volume }
function agent.reagents(thing)
	local holder = thing
	if thing ~= nil and agent.has_var(thing, "reagents") then
		holder = thing.reagents
	end
	local out = {}
	if holder == nil then
		return out
	end
	for _, reagent in holder.reagent_list do
		out[tostring(reagent.type)] = reagent.volume
	end
	return out
end

-- the last `count` chat lines a mob got (also mobs without a client). The first call starts recording and returns {}.
function agent.chat(mob, count)
	return to_table(G._recent_chat(mob, count or 20))
end

-- runs `ticks` Life() ticks of a living mob now (metabolism, organs, status effects)
function agent.life(mob, ticks)
	return G._life_ticks(mob, ticks or 1)
end

-- Lua tables, DM lists and DM objects as readable text
function agent.dump(value, depth)
	depth = depth or 3
	local kind = type(value)
	if kind == "userdata" then
		local ok, as_list = pcall(list.to_table, value)
		if ok and depth > 0 then
			return agent.dump(as_list, depth)
		end
		return G.lua_describe_ref(value)
	elseif kind == "table" then
		if depth <= 0 then
			return "{...}"
		end
		local parts = {}
		for k, v in value do
			table.insert(parts, agent.dump(k, 0) .. " = " .. agent.dump(v, depth - 1))
		end
		return "{" .. table.concat(parts, ", ") .. "}"
	elseif kind == "string" then
		return string.format("%q", value)
	end
	return tostring(value)
end

-- ---- making things

__agent_spawned = __agent_spawned or {}

-- new atom or datum; `path` is text or a typepath. Tracked for agent.cleanup().
-- loc nil leaves it in nullspace, away from map hazards and invisible to players.
function agent.new(path, loc, ...)
	local thing = dm.new(tostring(agent.path(path)), loc, ...)
	table.insert(__agent_spawned, thing)
	return thing
end

-- deletes everything agent.new made; returns how many
function agent.cleanup()
	local count = 0
	for _, thing in __agent_spawned do
		if agent.valid(thing) then
			G.qdel(thing)
			count += 1
		end
	end
	__agent_spawned = {}
	return count
end

-- ---- acting

-- a real click by `who` on `target` through the whole click chain. Runs on a timer: clicks that start a do_after
-- sleep, and would keep the run from finishing. Read the effect in a later run.
function agent.click(who, target, params)
	params = params or "left=1;icon-x=16;icon-y=16"
	SS13.set_timeout(0, function()
		who:ClickOn(target, params)
	end)
end

-- ---- structured snapshots and diffs (LLM tooling)

-- agent.snapshot builds a plain Lua table by reading vars and calling procs directly. It deliberately does NOT
-- convert DM lists with list.to_table: on older dreamluau, converting lists that hold numbers or built-in lists
-- can crash the server. For a full picture (air gases, contents, arbitrary vars) use the topic's "snapshot"
-- action, which builds the JSON server-side.
local function snapshot_ref_name(thing)
	if thing == nil then
		return nil
	end
	local out = { ref = G.REF(thing), type = tostring(thing.type) }
	local name = agent.get(thing, "name", nil)
	if name ~= nil then
		out.name = tostring(name)
	end
	return out
end

-- snapshot(thing, vars?): structured table of one object; vars is an optional array of extra var names to read.
function agent.snapshot(thing, vars)
	if thing == nil then
		return nil
	end
	local out = snapshot_ref_name(thing)
	out.pos = agent.pos(thing)
	local area = agent.area(thing)
	if area ~= nil then
		out.area = tostring(agent.get(area, "name", nil) or area.type)
	end
	if agent.istype(thing, "/mob/living") then
		out.ckey = agent.get(thing, "ckey", nil)
		out.stat = agent.get(thing, "stat", nil)
		out.health = agent.get(thing, "health", nil)
		out.max_health = agent.get(thing, "maxHealth", nil)
		if agent.has_proc(thing, "getBruteLoss") then
			out.brute = thing:getBruteLoss()
			out.burn = thing:getFireLoss()
			out.tox = thing:getToxLoss()
			out.oxy = thing:getOxyLoss()
		end
		if agent.has_proc(thing, "get_held_items") then
			local held = {}
			for _, item in thing:get_held_items() do
				table.insert(held, snapshot_ref_name(item))
			end
			out.held = held
		end
		if agent.has_proc(thing, "get_equipped_items") then
			local worn = {}
			for _, item in thing:get_equipped_items() do
				table.insert(worn, snapshot_ref_name(item))
			end
			out.worn = worn
		end
		local holder = agent.get(thing, "reagents", nil)
		if holder ~= nil and agent.get(holder, "reagent_list", nil) ~= nil then
			out.reagents = agent.reagents(thing)
		end
		out.traits = agent.traits(thing)
	elseif agent.istype(thing, "/turf") then
		local air = thing:return_air()
		if air ~= nil then
			out.air = {
				pressure = air:return_pressure(),
				temperature = air:return_temperature(),
				total_moles = air:total_moles(),
			}
		end
	end
	if vars ~= nil then
		local extra = {}
		for _, name in vars do
			extra[tostring(name)] = agent.get(thing, tostring(name), "<no such var>")
		end
		out.vars = extra
	end
	return out
end

-- diff(before, after): recursive comparison of two plain tables (e.g. two agent.snapshot results).
-- Returns { ["path.to.key"] = { before = ..., after = ... } } for every difference.
function agent.diff(before, after, path)
	path = path or ""
	local changes = {}
	if type(before) ~= "table" or type(after) ~= "table" then
		if before ~= after then
			changes[path] = { before = before, after = after }
		end
		return changes
	end
	for key, value in before do
		local sub_path = path == "" and tostring(key) or (path .. "." .. tostring(key))
		if after[key] == nil then
			changes[sub_path] = { before = value, after = nil }
		else
			for sub_key, sub_change in agent.diff(value, after[key], sub_path) do
				changes[sub_key] = sub_change
			end
		end
	end
	for key, value in after do
		if before[key] == nil then
			local sub_path = path == "" and tostring(key) or (path .. "." .. tostring(key))
			changes[sub_path] = { before = nil, after = value }
		end
	end
	return changes
end

-- push_uis(thing): push fresh tgui data to every open UI of thing. Lua var writes don't refresh open windows
-- on their own; call this before reading a window's state after changing vars from Lua.
function agent.push_uis(thing)
	if thing == nil then
		return false
	end
	dm.global_vars.SStgui:update_uis(thing)
	return true
end

return agent
