// Structured JSON snapshots of game objects for LLM tooling (the lua topic's "snapshot" action and unit tests).
// Pure DM: no dreamluau needed. Every snapshot carries "ref" so a caller can pass it back to other actions.
// Lists are capped and all assoc keys are text, so the result always survives json_encode().

/// One item/datum as a small structured list: ref, type and name when it has one.
/proc/lua_snapshot_ref_name(datum/thing)
	if(isnull(thing))
		return null
	var/list/out = list("ref" = REF(thing), "type" = "[thing.type]")
	var/name = ("name" in thing.vars) ? thing.vars["name"] : null
	if(istext(name) && length(name))
		out["name"] = name
	return out

/// A reagents holder as structured lists: total/max volume, temperature, and "type" -> volume.
/proc/lua_snapshot_reagents(datum/reagents/holder)
	if(isnull(holder))
		return null
	var/list/reagents = list()
	for(var/datum/reagent/reagent as anything in holder.reagent_list)
		reagents["[reagent.type]"] = round(reagent.volume, 0.0001)
	return list(
		"total" = round(holder.total_volume, 0.0001),
		"max" = holder.maximum_volume,
		"temp" = round(holder.chem_temp, 0.1),
		"reagents" = reagents,
	)

/// Up to `cap` contents of `atom` as ref/type/name lists.
/proc/lua_snapshot_contents(atom/atom, cap = 50)
	var/list/out = list()
	for(var/atom/movable/content as anything in atom.contents)
		if(length(out) >= cap)
			out += list(list("..." = "[length(atom.contents) - cap] more"))
			break
		out += list(lua_snapshot_ref_name(content))
	return out

/// Common atom fields: ref, type, name, pos, area.
/proc/lua_snapshot_atom_base(atom/atom)
	var/list/out = lua_snapshot_ref_name(atom)
	out["pos"] = lua_pos(atom)
	var/area/area = get_area(atom)
	if(area)
		out["area"] = lua_snapshot_ref_name(area)
	return out

/// Snapshot of any atom; `vars` (a list of var names) adds a "vars" assoc of those vars, lua_json-encoded.
/proc/_snapshot_atom(atom/atom, list/vars = null)
	if(isnull(atom))
		return null
	var/list/out = lua_snapshot_atom_base(atom)
	out["contents"] = lua_snapshot_contents(atom)
	if(atom.reagents)
		out["reagents"] = lua_snapshot_reagents(atom.reagents)
	if(length(vars))
		var/list/var_values = list()
		for(var/var_name in vars)
			if(!istext(var_name))
				continue
			if(var_name in atom.vars)
				var_values[var_name] = lua_json(atom.vars[var_name])
			else
				var_values[var_name] = "<no such var>"
		out["vars"] = var_values
	return out

/// Snapshot of a mob: identity, position, and for living mobs health, damage, held/worn items, traits, reagents.
/proc/_snapshot_mob(mob/mob)
	if(isnull(mob))
		return null
	var/list/out = lua_snapshot_atom_base(mob)
	if(mob.client)
		out["ckey"] = mob.ckey
		out["client"] = TRUE
	if(isliving(mob))
		var/mob/living/living = mob
		var/list/stat_names = list("[CONSCIOUS]" = "conscious", "[SOFT_CRIT]" = "soft crit", "[UNCONSCIOUS]" = "unconscious", "[HARD_CRIT]" = "hard crit", "[DEAD]" = "dead")
		out["stat"] = living.stat
		out["stat_name"] = stat_names["[living.stat]"] || "stat [living.stat]"
		out["health"] = living.health
		out["max_health"] = living.maxHealth
		out["brute"] = living.getBruteLoss()
		out["burn"] = living.getFireLoss()
		out["tox"] = living.getToxLoss()
		out["oxy"] = living.getOxyLoss()
		var/list/held = list()
		for(var/obj/item/item as anything in living.get_held_items())
			held += list(lua_snapshot_ref_name(item))
		out["held"] = held
		var/list/worn = list()
		for(var/obj/item/item as anything in living.get_equipped_items())
			worn += list(lua_snapshot_ref_name(item))
		out["worn"] = worn
		if(living.reagents)
			out["reagents"] = lua_snapshot_reagents(living.reagents)
		if(living._status_traits)
			var/list/traits = list()
			for(var/trait in living._status_traits)
				traits += "[trait]"
			out["traits"] = traits
	return out

/// Snapshot of a turf: identity, contents, air (pressure, temperature, gases) and reagents.
/proc/_snapshot_turf(turf/turf)
	if(isnull(turf))
		return null
	var/list/out = lua_snapshot_atom_base(turf)
	out["contents"] = lua_snapshot_contents(turf)
	var/datum/gas_mixture/air = turf.return_air()
	if(air)
		var/list/gases = list()
		for(var/gas in air.moles)
			if(air.moles[gas] > 0)
				gases["[gas]"] = round(air.moles[gas], 0.0001)
		out["air"] = list(
			"pressure" = round(air.return_pressure(), 0.01),
			"temperature" = round(air.return_temperature(), 0.01),
			"total_moles" = round(air.total_moles(), 0.0001),
			"gases" = gases,
		)
	if(turf.reagents)
		out["reagents"] = lua_snapshot_reagents(turf.reagents)
	return out

/// Snapshot of an area: identity and a capped sample of its turfs.
/proc/_snapshot_area(area/area)
	if(isnull(area))
		return null
	var/list/out = lua_snapshot_ref_name(area)
	var/list/turfs = list()
	for(var/turf/turf as anything in area.contents)
		if(length(turfs) >= 20)
			turfs += list(list("..." = "[length(area.contents) - 20] more"))
			break
		turfs += list(list("ref" = REF(turf), "pos" = lua_pos(turf)))
	out["turf_count"] = length(area.contents)
	out["turfs"] = turfs
	return out

/// Snapshot of anything: dispatches on the type. `vars` only applies to plain atoms. Null when unsnapshotable.
/proc/lua_snapshot(thing, list/vars = null)
	if(isnull(thing))
		return null
	if(ismob(thing))
		return _snapshot_mob(thing)
	if(isturf(thing))
		return _snapshot_turf(thing)
	if(isarea(thing))
		return _snapshot_area(thing)
	if(isatom(thing))
		return _snapshot_atom(thing, vars)
	if(isdatum(thing))
		var/datum/datum = thing
		var/list/out = lua_snapshot_ref_name(datum)
		if(length(vars))
			var/list/var_values = list()
			for(var/var_name in vars)
				if(!istext(var_name))
					continue
				if(var_name in datum.vars)
					var_values[var_name] = lua_json(datum.vars[var_name])
				else
					var_values[var_name] = "<no such var>"
			out["vars"] = var_values
		return out
	return null
