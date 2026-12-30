// Global procs for Lua scripts (dm.global_procs._name(...)) and the Lua topic. lua/agent.lua wraps most of them.

/// How deep lua_json() converts nested lists
#define LUA_JSON_DEPTH 4
/// How many items of one list lua_json() converts
#define LUA_JSON_ITEMS 200
/// Most chat lines kept per watched mob
#define LUA_CHAT_LINES 200

/// `thing` as one line: "/obj/item/foo "name" [0x2001234]"; clients as "client ckey".
/proc/lua_describe_ref(thing)
	if(isnull(thing))
		return "null"
	if(istype(thing, /client))
		var/client/client = thing
		return "client [client.ckey]"
	if(isdatum(thing))
		var/datum/datum = thing
		var/name = ("name" in datum.vars) ? datum.vars["name"] : null
		return "[datum.type][istext(name) && length(name) ? " \"[format_text(name)]\"" : ""] [REF(datum)]"
	return "[thing]"

/// Coordinates of `thing`'s turf as "x,y,z", or "nullspace".
/proc/lua_pos(atom/thing)
	var/turf/turf = get_turf(thing)
	return turf ? "[turf.x],[turf.y],[turf.z]" : "nullspace"

/// `value` as something json_encode() can take: lists are converted (to a depth and size limit), datums become lua_describe_ref() strings.
/// `max_depth` and `max_items` override the file defaults (LUA_JSON_DEPTH / LUA_JSON_ITEMS) for one call.
/proc/lua_json(value, depth = 0, max_depth = LUA_JSON_DEPTH, max_items = LUA_JSON_ITEMS)
	if(isnull(value) || isnum(value) || istext(value))
		return value
	if(isweakref(value))
		var/datum/weakref/weak = value
		value = weak.resolve()
		if(isnull(value))
			return "<deleted>"
	if(islist(value))
		var/list/the_list = value
		if(depth >= max_depth)
			return "<list of [length(the_list)]>"
		var/is_assoc = FALSE
		for(var/key in the_list)
			if(!isnum(key) && !isnull(the_list[key]))
				is_assoc = TRUE
				break
		var/list/out = list()
		var/count = 0
		for(var/key in the_list)
			if(++count > max_items)
				if(is_assoc)
					out["..."] = "[length(the_list) - max_items] more"
				else
					out += "... [length(the_list) - max_items] more"
				break
			if(is_assoc)
				out[istext(key) ? key : "[lua_json(key, max_depth, max_depth, max_items)]"] = isnum(key) ? null : lua_json(the_list[key], depth + 1, max_depth, max_items)
			else
				out += list(lua_json(key, depth + 1, max_depth, max_items))
		return out
	if(ispath(value))
		return "[value]"
	return lua_describe_ref(value)

/// TRUE if `thing` has a var named `var_name`. Reading a missing var from Lua fails the run; this does not.
/proc/_has_var(datum/thing, var_name)
	if(thing == world)
		return (var_name in world.vars) ? TRUE : FALSE
	if(isnull(thing) || isnum(thing) || istext(thing) || islist(thing))
		return FALSE
	return (var_name in thing.vars) ? TRUE : FALSE

/// TRUE if `thing` has a proc or verb named `proc_name`.
/proc/_has_proc(thing, proc_name)
	if(isnull(thing) || isnum(thing) || istext(thing) || islist(thing))
		return FALSE
	return hascall(thing, proc_name) ? TRUE : FALSE

/// TRUE if a global proc named `proc_name` exists. Calling a missing one from Lua fails the run; this does not.
/proc/_proc_exists(proc_name)
	return text2path("/proc/[proc_name]") ? TRUE : FALSE

/// Area of `thing` (get_area() is a #define, which Lua cannot call).
/proc/_get_area(atom/thing)
	return get_area(thing)

/// "x,y,z" of `thing`'s turf, or "nullspace".
/proc/_pos(atom/thing)
	return lua_pos(thing)

/// Traits of `thing`, as "trait <- source, source" lines.
/proc/_traits(datum/thing)
	. = list()
	if(!isdatum(thing) || !thing._status_traits)
		return
	for(var/trait in thing._status_traits)
		var/list/sources = list()
		for(var/source in thing._status_traits[trait])
			sources += "[source]"
		. += "[trait] <- [jointext(sources, ", ")]"
	sortTim(., GLOBAL_PROC_REF(cmp_text_asc))

/**
 * Type paths whose path or name contains `query` (case-insensitive), as "path = name" lines, best matches first:
 * exact name, then name prefix, then the rest. `base_type` limits the search (default /atom).
 */
/proc/_find_types(query, base_type = /atom, max_results = 30)
	query = lowertext("[query]")
	if(!length(query))
		return list()
	if(isnull(base_type))
		base_type = /atom
	if(istext(base_type))
		base_type = text2path(base_type)
	if(!ispath(base_type))
		return list()
	var/list/exact = list()
	var/list/prefix = list()
	var/list/other = list()
	for(var/path in typesof(base_type))
		var/name = ""
		if(ispath(path, /atom))
			var/atom/atom_path = path
			name = format_text("[initial(atom_path.name)]")
		else if(ispath(path, /datum/reagent))
			var/datum/reagent/reagent_path = path
			name = "[initial(reagent_path.name)]"
		var/lower_name = lowertext(name)
		var/line = length(name) ? "[path] = [name]" : "[path]"
		if(lower_name == query)
			exact += line
		else if(length(lower_name) && findtext(lower_name, query) == 1)
			prefix += line
		else if(findtext(lower_name, query) || findtext("[path]", query))
			other += line
	var/list/results = exact + prefix + other
	if(length(results) > max_results)
		results.Cut(max_results + 1)
		results += "... more: narrow the query or the base type"
	return results

/// TRUE for mobs that look like players but are not: preference preview dummies and the admin proccall handler.
/proc/lua_is_fake_mob(mob/thing)
	return istype(thing, /mob/living/carbon/human/dummy) || istype(thing, /mob/proccall_handler)

/**
 * Mobs whose name, real name or ckey is `query`; if none, mobs whose name contains it (case-insensitive).
 * Mobs with a client come first. Preference preview dummies (which carry the player's character name) and the
 * proccall handler are left out unless `include_fakes` is set.
 */
/proc/_find_mobs(query, include_fakes = FALSE)
	query = "[query]"
	var/lower_query = lowertext(query)
	var/list/exact = list()
	var/list/partial = list()
	for(var/mob/candidate as anything in GLOB.mob_list)
		if(!include_fakes && lua_is_fake_mob(candidate))
			continue
		var/mob/living/living = candidate
		var/real_name = isliving(candidate) ? living.real_name : null
		if(candidate.name == query || real_name == query || candidate.ckey == lower_query)
			exact += candidate
		else if(findtext(lowertext(candidate.name), lower_query))
			partial += candidate
	var/list/found = length(exact) ? exact : partial
	var/list/with_client = list()
	var/list/without_client = list()
	for(var/mob/candidate as anything in found)
		if(candidate.client)
			with_client += candidate
		else
			without_client += candidate
	return with_client + without_client

/// Mobs of connected clients.
/proc/_players()
	. = list()
	for(var/client/client as anything in GLOB.clients)
		if(client.mob)
			. += client.mob

/// Runs `ticks` Life() ticks of `target` now (metabolism, organs, status effects), as SSmobs would. Returns the ticks run.
/proc/_life_ticks(mob/living/target, ticks = 1)
	if(!isliving(target))
		return 0
	ticks = clamp(round(ticks), 0, 100)
	for(var/i in 1 to ticks)
		target.Life(SSMOBS_DT, SSmobs.times_fired)
	return ticks

/// One line per fact about `thing`: what it is, where, its state, contents, reagents, traits. For people and agents reading it.
/proc/_describe(thing)
	if(isnull(thing))
		return "null"
	if(!isdatum(thing))
		return lua_describe_ref(thing)
	var/list/lines = list(lua_describe_ref(thing))
	if(istype(thing, /mob/living/carbon/human/dummy))
		lines += "PREFERENCE PREVIEW DUMMY: not a player (nullspace, godmode, no Life())"
	if(isatom(thing))
		var/atom/atom_thing = thing
		var/area/thing_area = get_area(atom_thing)
		lines += "at [lua_pos(atom_thing)][thing_area ? " in [format_text(thing_area.name)] ([thing_area.type])" : ""]; loc: [lua_describe_ref(atom_thing.loc)]"
		if(ismovable(atom_thing))
			var/atom/movable/movable = atom_thing
			lines += "density [movable.density], anchored [movable.anchored], dir [movable.dir]"
	if(isliving(thing))
		var/mob/living/living = thing
		var/static/list/stat_names = list("[CONSCIOUS]" = "conscious", "[SOFT_CRIT]" = "soft crit", "[UNCONSCIOUS]" = "unconscious", "[HARD_CRIT]" = "hard crit", "[DEAD]" = "dead")
		lines += "ckey [living.ckey || "none"], [living.client ? "client connected" : "no client"]; [stat_names["[living.stat]"] || "stat [living.stat]"]"
		lines += "health [living.health]/[living.maxHealth]: brute [living.getBruteLoss()], burn [living.getFireLoss()], tox [living.getToxLoss()], oxy [living.getOxyLoss()]"
		var/list/held = list()
		var/obj/item/active = living.get_active_held_item()
		for(var/obj/item/item in living.get_held_items())
			held += "[lua_describe_ref(item)][item == active ? " (active)" : ""]"
		lines += "held: [length(held) ? jointext(held, ", ") : "nothing"]"
		var/list/worn = list()
		for(var/obj/item/item as anything in living.get_equipped_items())
			worn += lua_describe_ref(item)
		lines += "worn: [length(worn) ? jointext(worn, ", ") : "nothing"]"
		var/mouth_cover = living.is_mouth_covered()
		if(mouth_cover)
			lines += "mouth covered by [lua_describe_ref(mouth_cover)]: cannot eat or drink"
		var/list/implants = list()
		for(var/obj/item/implant/implant as anything in living.implants)
			implants += lua_describe_ref(implant)
		if(length(implants))
			lines += "implants: [jointext(implants, ", ")]"
	else if(isobj(thing) || isturf(thing))
		var/atom/atom_thing = thing
		var/list/contents = list()
		for(var/atom/movable/content as anything in atom_thing.contents)
			if(length(contents) >= 10)
				contents += "... [length(atom_thing.contents) - 10] more"
				break
			contents += lua_describe_ref(content)
		if(length(contents))
			lines += "contents: [jointext(contents, ", ")]"
	if(isturf(thing))
		var/turf/turf = thing
		var/datum/gas_mixture/air = turf.return_air()
		if(air)
			var/list/gases = list()
			for(var/gas in air.moles)
				if(air.moles[gas] > 0)
					gases += "[gas] [round(air.moles[gas], 0.001)]"
			lines += "air: [round(air.return_pressure(), 0.01)] kPa, [round(air.return_temperature(), 0.01)] K; [length(gases) ? jointext(gases, ", ") : "no gas"]"
	if(isatom(thing))
		var/atom/atom_thing = thing
		var/datum/reagents/holder = atom_thing.reagents
		if(holder)
			var/list/reagents = list()
			for(var/datum/reagent/reagent as anything in holder.reagent_list)
				reagents += "[reagent.type] [round(reagent.volume, 0.001)]"
			lines += "reagents [round(holder.total_volume, 0.001)]/[holder.maximum_volume] at [round(holder.chem_temp, 0.1)] K: [length(reagents) ? jointext(reagents, ", ") : "empty"]"
	var/list/traits = _traits(thing)
	if(length(traits))
		lines += "traits: [jointext(traits, "; ")]"
	return jointext(lines, "\n")

/// Chat lines of watched mobs: REF(mob) -> list of lines. A mob is watched from its first _recent_chat() call.
GLOBAL_LIST_EMPTY(lua_chat_watch)

/// Called by to_chat(): keeps the text of messages to watched mobs, including mobs without a client.
/proc/lua_chat_capture(target, html, text)
	if(islist(target))
		for(var/one_target in target)
			lua_chat_capture(one_target, html, text)
		return
	var/mob/target_mob = target
	if(istype(target, /client))
		var/client/client = target
		target_mob = client.mob
	if(!ismob(target_mob))
		return
	var/list/lines = GLOB.lua_chat_watch[REF(target_mob)]
	if(!lines)
		return
	lines += "[world.time] [html_decode(STRIP_HTML_FULL(length(html) ? html : text, MAX_MESSAGE_LEN))]"
	if(length(lines) > LUA_CHAT_LINES)
		lines.Cut(1, 2)

/// The last `count` chat lines `target` got, as "<world.time> <text>" lines. The first call starts watching `target` and returns nothing.
/proc/_recent_chat(mob/target, count = 20)
	if(!ismob(target))
		return list()
	var/key = REF(target)
	var/list/lines = GLOB.lua_chat_watch[key]
	if(!lines)
		GLOB.lua_chat_watch[key] = list()
		return list()
	count = clamp(round(count), 1, LUA_CHAT_LINES)
	return lines.Copy(max(1, length(lines) - count + 1))

/// Stops keeping chat for `target`.
/proc/_unwatch_chat(mob/target)
	GLOB.lua_chat_watch -= REF(target)

/// Resolves a "[0x...]" ref text to its datum, or null. Read-only; the lua topic only answers localhost.
/proc/lua_resolve_ref(ref_text)
	if(!istext(ref_text) || !length(ref_text))
		return null
	var/datum/thing = locate(ref_text)
	return istype(thing) ? thing : null

/// TRUE for the JSON-ish truthy values the topic actions accept (1, "1", "true", ...); FALSE for everything else.
/proc/lua_json_bool(value)
	if(isnum(value))
		return value != 0
	if(istext(value))
		return lowertext(value) in list("1", "true", "yes", "on")
	return FALSE

/// Log files (relative to GLOB.log_directory) the lua topic's logs/mark/sincemark actions may read.
/proc/lua_log_files()
	return list("runtime.log", "game.log", "attack.log", "admin.log", "debug.log")

/// Build metadata for tooling replies: game name, git commit and date when available.
/proc/lua_build_info()
	return list(
		"game" = GLOB.game_version,
		"commit" = GLOB.revdata?.commit,
		"date" = GLOB.revdata?.date,
	)

#ifndef DISABLE_DREAMLUAU
/// The /datum/lua_state whose Lua is running now (innermost of GLOB.lua_state_stack), or null outside Lua calls.
/proc/lua_current_state()
	var/list/stack = GLOB.lua_state_stack
	if(!length(stack))
		return null
	var/datum/weakref/state_ref = stack[length(stack)]
	return state_ref?.resolve()
#endif

#undef LUA_JSON_DEPTH
#undef LUA_JSON_ITEMS
#undef LUA_CHAT_LINES
