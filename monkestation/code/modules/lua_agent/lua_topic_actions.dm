#ifndef DISABLE_DREAMLUAU
/// Most lines one logs/sincemark reply returns per file
#define LUA_LOG_LINE_MAX 500
/// Character budget for the lines a logs reply returns
#define LUA_LOG_CHAR_MAX 50000
/// Most feed entries a sincemark reply returns
#define LUA_SINCEMARK_FEED_MAX 200
/// Most mobs the mobs action lists
#define LUA_MOBS_MAX 20

/// A signal watch: forwards one signal of one datum into a Lua state's feed as "event" entries.
/// Created by the topic's "watch" action; qdel'd by "unwatch" or when the state is reset.
/datum/lua_watch
	var/datum/weakref/state_ref
	var/datum/weakref/watched_ref
	var/signal

/datum/lua_watch/New(datum/lua_state/state, datum/watched, signal_name)
	. = ..()
	state_ref = WEAKREF(state)
	watched_ref = WEAKREF(watched)
	signal = signal_name
	RegisterSignal(watched, signal_name, PROC_REF(handle_event))

/datum/lua_watch/Destroy()
	var/datum/watched = watched_ref?.resolve()
	if(watched)
		UnregisterSignal(watched, signal)
	watched_ref = null
	state_ref = null
	return ..()

/// Signal handler: appends a structured event to the state's feed. Must not sleep.
/datum/lua_watch/proc/handle_event(datum/source, ...)
	var/datum/lua_state/state = state_ref?.resolve()
	if(isnull(state))
		QDEL_IN(src, 1) // deferred: deleting inside the signal dispatch is unsafe
		return
	var/list/signal_args = length(args) > 1 ? args.Copy(2) : list()
	state.add_event(list(
		"status" = "event",
		"signal" = signal,
		"source" = lua_describe_ref(source),
		"args" = lua_json(signal_args),
		"time" = world.time,
	))

/// Performs one click through the whole click chain, on its own thread (ClickOn can sleep in do_after).
/proc/lua_do_click(mob/who, atom/target, params)
	if(QDELETED(who) || QDELETED(target))
		return
	who.ClickOn(target, params)

/datum/world_topic/lua
	/// marks: "[state]|[name]" -> list("seq" = feed cursor, "logs" = filename -> line count, "time" = world.time)
	var/static/list/marks = list()

/// Every action's error reply: ok = FALSE plus a machine-readable code.
/datum/world_topic/lua/proc/action_error(message, code)
	return list("ok" = FALSE, "error" = message, "code" = code)

/// The state an action works on (must already exist; unlike run, these never create one). Initializes its feed.
/datum/world_topic/lua/proc/action_state(list/input)
	var/datum/lua_state/state = find_state(input["state"])
	if(state && isnull(state.feed))
		state.feed = list()
	return state

/// Resolves an action's target: the "ref" field, else the "query" field (best mob match), else x/y/z.
/datum/world_topic/lua/proc/action_target(list/input)
	var/ref_text = input["ref"]
	if(istext(ref_text) && length(ref_text))
		return lua_resolve_ref(ref_text)
	var/query = input["query"]
	if(istext(query) && length(query))
		var/list/found = _find_mobs(query, lua_json_bool(input["include_fakes"]))
		if(length(found))
			return found[1]
	var/x = input["x"]
	var/y = input["y"]
	var/z = input["z"]
	if(isnum(x) && isnum(y) && isnum(z))
		return locate(round(x), round(y), round(z))
	return null

/// snapshot {ref | query | x/y/z, vars?}: a structured JSON snapshot of one object.
/datum/world_topic/lua/proc/action_snapshot(list/input)
	var/thing = action_target(input)
	if(isnull(thing))
		return action_error("no target: pass ref, query (a mob name) or x/y/z", "no_such_ref")
	var/list/vars = islist(input["vars"]) ? input["vars"] : null
	var/list/snap = lua_snapshot(thing, vars)
	if(isnull(snap))
		return action_error("cannot snapshot [lua_describe_ref(thing)]", "bad_target")
	return list("ok" = TRUE, "snapshot" = snap, "world_time" = world.time)

/// find {query, base?, max?}: type paths whose path or name contains the query, best matches first.
/datum/world_topic/lua/proc/action_find(list/input)
	var/query = input["query"]
	if(!istext(query) || !length(query))
		return action_error("find needs a query", "bad_arguments")
	var/max_results = 30
	if(isnum(input["max"]))
		max_results = clamp(round(input["max"]), 1, 100)
	var/base = input["base"]
	return list("ok" = TRUE, "results" = _find_types(query, istext(base) && length(base) ? base : /atom, max_results))

/// mobs {query, include_fakes?}: mobs matching a name/ckey, players first, as structured lists.
/datum/world_topic/lua/proc/action_mobs(list/input)
	var/query = istext(input["query"]) ? input["query"] : ""
	var/list/found = _find_mobs(query, lua_json_bool(input["include_fakes"]))
	var/list/out = list()
	for(var/mob/mob as anything in found)
		if(length(out) >= LUA_MOBS_MAX)
			break
		var/list/entry = lua_snapshot_ref_name(mob)
		entry["ckey"] = mob.ckey
		entry["pos"] = lua_pos(mob)
		entry["client"] = mob.client ? TRUE : FALSE
		out += list(entry)
	return list("ok" = TRUE, "mobs" = out, "total" = length(found))

/// describe {ref | query | x/y/z}: the multi-line text description of one object.
/datum/world_topic/lua/proc/action_describe(list/input)
	var/thing = action_target(input)
	if(isnull(thing))
		return action_error("no target: pass ref, query (a mob name) or x/y/z", "no_such_ref")
	return list("ok" = TRUE, "description" = _describe(thing), "world_time" = world.time)

/// chat {ref | query, count?}: the last chat lines a mob got. The first call starts recording and returns no lines.
/datum/world_topic/lua/proc/action_chat(list/input)
	var/thing = action_target(input)
	if(!ismob(thing))
		return action_error("chat needs a mob (pass its ref or a name query)", "bad_target")
	var/mob/mob = thing
	var/count = 20
	if(isnum(input["count"]))
		count = clamp(round(input["count"]), 1, 200)
	return list("ok" = TRUE, "lines" = _recent_chat(mob, count), "note" = "the first call for a mob starts recording and returns no lines; call again", "world_time" = world.time)

/// logs {file, lines?, grep?}: the tail of one of this round's log files, read server-side. file must be in lua_log_files().
/datum/world_topic/lua/proc/action_logs(list/input)
	var/file = input["file"]
	if(!istext(file) || !(file in lua_log_files()))
		return action_error("file must be one of: [jointext(lua_log_files(), ", ")]]", "bad_log_file")
	var/path = "[GLOB.log_directory]/[file]"
	if(!fexists(path))
		return action_error("no [file] in [GLOB.log_directory]", "no_such_log")
	var/list/all_lines = file2list(path)
	var/list/lines = all_lines
	var/grep = input["grep"]
	if(istext(grep) && length(grep))
		grep = lowertext(grep)
		lines = list()
		for(var/line in all_lines)
			if(findtext(lowertext("[line]"), grep))
				lines += line
	var/max_lines = 40
	if(isnum(input["lines"]))
		max_lines = clamp(round(input["lines"]), 1, LUA_LOG_LINE_MAX)
	// walk backwards from the end, respecting both the line cap and a character budget
	var/list/out = list()
	var/chars = 0
	var/i = length(lines)
	while(i >= 1 && length(out) < max_lines)
		var/line = "[lines[i]]"
		if(chars + length(line) > LUA_LOG_CHAR_MAX && length(out))
			break
		out.Insert(1, line)
		chars += length(line)
		i--
	return list("ok" = TRUE, "file" = file, "directory" = GLOB.log_directory, "total_lines" = length(lines), "returned" = length(out), "lines" = out)

/// mark {name?, state?}: remember the state's feed cursor and the current line counts of the watched log files.
/datum/world_topic/lua/proc/action_mark(list/input)
	var/datum/lua_state/state = action_state(input)
	if(!state)
		return action_error("no such Lua state (run something first, or pass an existing state)", "no_such_state")
	var/name = istext(input["name"]) && length(input["name"]) ? input["name"] : "default"
	var/list/log_counts = list()
	for(var/file in lua_log_files())
		var/path = "[GLOB.log_directory]/[file]"
		if(fexists(path))
			log_counts[file] = length(file2list(path))
	marks["[state.display_name]|[name]"] = list("seq" = state.feed_seq, "logs" = log_counts, "time" = world.time)
	return list("ok" = TRUE, "mark" = name, "state" = state.display_name, "seq" = state.feed_seq, "logs" = log_counts, "world_time" = world.time)

/// sincemark {name?, state?}: feed entries and log lines written since the mark. Log files that shrank (new round) return their tail with "truncated".
/datum/world_topic/lua/proc/action_sincemark(list/input)
	var/datum/lua_state/state = action_state(input)
	if(!state)
		return action_error("no such Lua state", "no_such_state")
	var/name = istext(input["name"]) && length(input["name"]) ? input["name"] : "default"
	var/list/mark = marks["[state.display_name]|[name]"]
	if(!mark)
		return action_error("no mark \"[name]\" for state \"[state.display_name]\"", "no_such_mark")
	var/list/output = list()
	for(var/list/entry as anything in state.feed)
		if(entry["seq"] > mark["seq"])
			output += list(entry)
			if(length(output) >= LUA_SINCEMARK_FEED_MAX)
				break
	var/list/logs = list()
	var/list/mark_logs = mark["logs"]
	for(var/file in lua_log_files())
		var/path = "[GLOB.log_directory]/[file]"
		if(!fexists(path))
			continue
		var/list/all_lines = file2list(path)
		var/from = 0
		if(mark_logs && mark_logs[file])
			from = mark_logs[file]
		if(length(all_lines) < from)
			logs[file] = list("truncated" = TRUE, "lines" = all_lines.Copy(max(1, length(all_lines) - LUA_LOG_LINE_MAX + 1)))
			continue
		if(length(all_lines) > from)
			logs[file] = all_lines.Copy(from + 1, min(length(all_lines), from + LUA_LOG_LINE_MAX))
	return list("ok" = TRUE, "mark" = name, "state" = state.display_name, "output" = output, "logs" = logs, "cursor" = state.feed_seq, "world_time" = world.time)

/// watch {ref, signal, state?}: forward a signal of a datum into the state's feed as "event" entries. signal is the define's string value (e.g. "atom_explode").
/datum/world_topic/lua/proc/action_watch(list/input)
	var/datum/lua_state/state = action_state(input)
	if(!state)
		return action_error("no such Lua state (run something first, or pass an existing state)", "no_such_state")
	var/thing = action_target(input)
	if(!isdatum(thing))
		return action_error("watch needs a ref to a datum", "no_such_ref")
	var/signal = input["signal"]
	if(!istext(signal) || !length(signal))
		return action_error("watch needs a signal name (the define's string value, e.g. \"atom_explode\")", "bad_arguments")
	var/key = "[REF(thing)]|[signal]"
	if(isnull(state.watches))
		state.watches = list()
	if(state.watches[key])
		return list("ok" = TRUE, "watch" = key, "already" = TRUE)
	state.watches[key] = new /datum/lua_watch(state, thing, signal)
	return list("ok" = TRUE, "watch" = key, "state" = state.display_name, "note" = "events appear in the state feed; read them with poll or sincemark")

/// unwatch {ref, signal, state?} or unwatch {all, state?}: remove one watch, or every watch of the state.
/datum/world_topic/lua/proc/action_unwatch(list/input)
	var/datum/lua_state/state = action_state(input)
	if(!state)
		return action_error("no such Lua state", "no_such_state")
	if(lua_json_bool(input["all"]))
		var/removed = 0
		for(var/key in state.watches)
			qdel(state.watches[key])
			removed++
		state.watches = null
		return list("ok" = TRUE, "removed" = removed)
	var/thing = action_target(input)
	var/signal = input["signal"]
	if(!isdatum(thing) || !istext(signal) || !length(signal))
		return action_error("unwatch needs ref and signal (or all = true)", "bad_arguments")
	var/key = "[REF(thing)]|[signal]"
	var/datum/lua_watch/watch = state.watches?[key]
	if(!watch)
		return action_error("no watch \"[key]\" on state \"[state.display_name]\"", "no_such_watch")
	qdel(watch)
	state.watches -= key
	return list("ok" = TRUE, "removed" = key)

/// watches {state?}: the watch keys active on a state.
/datum/world_topic/lua/proc/action_watches(list/input)
	var/datum/lua_state/state = action_state(input)
	if(!state)
		return action_error("no such Lua state", "no_such_state")
	var/list/keys = list()
	for(var/key in state.watches)
		keys += key
	return list("ok" = TRUE, "state" = state.display_name, "watches" = keys)

/// click {who, target, params?}: schedule a real ClickOn by one mob on one atom, through the whole click chain. Runs on the next tick; read effects later.
/// who is a mob ref or a name query; target is an atom ref.
/datum/world_topic/lua/proc/action_click(list/input)
	var/who_thing = lua_resolve_ref(input["who"])
	if(isnull(who_thing) && istext(input["who"]) && length(input["who"]))
		var/list/found = _find_mobs(input["who"])
		if(length(found))
			who_thing = found[1]
	if(!ismob(who_thing))
		return action_error("click needs who: a mob ref (or name query)", "bad_arguments")
	var/mob/who = who_thing
	var/target = lua_resolve_ref(input["target"])
	if(!isatom(target))
		return action_error("click needs target: an atom ref", "bad_arguments")
	var/params = istext(input["params"]) && length(input["params"]) ? input["params"] : "left=1;icon-x=16;icon-y=16"
	INVOKE_ASYNC(GLOBAL_PROC, GLOBAL_PROC_REF(lua_do_click), who, target, params)
	return list("ok" = TRUE, "scheduled" = TRUE, "who" = lua_describe_ref(who), "target" = lua_describe_ref(target), "note" = "the click runs on the next tick through the whole click chain; read its effects in a later run or poll")

/// rollback {state?}: restore every var edit recorded while the state's journal was on, newest first. Direct var writes; vv_edit_var side effects are not re-run.
/datum/world_topic/lua/proc/action_rollback(list/input)
	var/datum/lua_state/state = action_state(input)
	if(!state)
		return action_error("no such Lua state", "no_such_state")
	var/restored = 0
	var/list/failed = list()
	var/i = length(state.journal_log)
	while(i >= 1)
		var/list/entry = state.journal_log[i]
		i--
		var/datum/weakref/target_ref = entry["target"]
		var/datum/target = target_ref?.resolve()
		var/var_name = entry["var"]
		if(isnull(target) || QDELETED(target) || !(var_name in target.vars))
			failed += list(list("target" = entry["target_text"], "var" = var_name, "reason" = "target gone or var missing"))
			continue
		var/old = entry["old"]
		if(isweakref(old))
			var/datum/weakref/old_ref = old
			old = old_ref.resolve()
			if(isnull(old))
				failed += list(list("target" = entry["target_text"], "var" = var_name, "reason" = "old value was deleted"))
				continue
		target.vars[var_name] = old
		restored++
	state.journal_log = null
	return list("ok" = TRUE, "restored" = restored, "failed" = failed, "note" = "direct var writes; vv_edit_var side effects are not re-run")

/// Runs code in a throwaway Lua state and kills it, for selftest probes. Restores the execution limit afterwards.
/datum/world_topic/lua/proc/selftest_lua(code)
	var/datum/lua_state/scratch = new("selftest-scratch-[world.time]")
	if(QDELETED(scratch))
		return list("status" = "error", "message" = "could not create a scratch Lua state")
	SSlua.states += scratch
	scratch.feed = list()
	var/list/result = scratch.load_script(code)
	SSlua.states -= scratch
	while(scratch in SSlua.sleeps)
		SSlua.sleeps -= scratch
	for(var/list/resume as anything in SSlua.resumes.Copy())
		if(resume["state"] == scratch)
			SSlua.resumes -= list(resume)
	SSlua.needs_gc_cycle -= scratch // SSlua.fire() would collect_garbage() the killed state otherwise
	DREAMLUAU_KILL_STATE(scratch.internal_id)
	scratch.internal_id = null
	qdel(scratch)
	SSlua.apply_execution_limit()
	return result

/// selftest: probe this build's Lua tooling and report a JSON capability/trap report. Non-destructive, except that
/// out-of-range DM list indexing is deliberately NOT probed (it can kill the server on affected dreamluau builds).
/datum/world_topic/lua/proc/action_selftest(list/input)
	var/list/checks = list()
	// SSlua and the dll
	checks += list(list("name" = "sslua_initialized", "status" = SSlua.initialized == TRUE ? "ok" : "fail", "detail" = "SSlua.initialized = [SSlua.initialized]"))
	checks += list(list("name" = "dreamluau_dll", "status" = DREAMLUAU_EXISTS ? "ok" : "fail", "detail" = DREAMLUAU_EXISTS ? "dreamluau.dll found" : "dreamluau.dll not found"))
	// config
	var/limit = CONFIG_GET(number/lua_execution_limit)
	checks += list(list("name" = "execution_limit", "status" = limit > 0 ? "ok" : "warn", "detail" = limit > 0 ? "[limit] seconds" : "0 = no limit: an endless Lua loop freezes the server"))
	checks += list(list("name" = "as_ckey", "status" = "info", "detail" = CONFIG_GET(flag/lua_topic_as_ckey) ? "enabled (run {as_ckey})" : "disabled (LUA_TOPIC_AS_CKEY in config/lua.txt)"))
	// GLOBAL_PROTECT status (known no-op on some builds; phase 0.3 of the LLM tooling plan fixes it)
	var/list/protected = /datum/controller/global_vars::gvars_datum_protected_varlist
	var/protect_ok = protected?["lua_pending_error"] ? TRUE : FALSE
	checks += list(list("name" = "global_protect", "status" = protect_ok ? "ok" : "warn", "detail" = protect_ok ? "lua_pending_error is protected" : "GLOBAL_PROTECT is a no-op in this build: [length(protected)] entr(ies) in gvars_datum_protected_varlist; harness globals are writable from Lua/VV"))
	// logs
	var/list/present_logs = list()
	for(var/file in lua_log_files())
		if(fexists("[GLOB.log_directory]/[file]"))
			present_logs += file
	checks += list(list("name" = "log_directory", "status" = length(present_logs) ? "ok" : "warn", "detail" = "[GLOB.log_directory]: [length(present_logs) ? jointext(present_logs, ", ") : "no watched log files found"]"))
	// build metadata
	checks += list(list("name" = "build", "status" = "info", "detail" = "[GLOB.game_version] commit [GLOB.revdata?.commit || "unknown"] [GLOB.revdata?.date || ""]"))
	// a scratch Lua state can run code at all
	var/list/sanity = selftest_lua("return 2 + 2")
	var/sanity_ok = sanity["status"] == "finished" && islist(sanity["return_values"]) && length(sanity["return_values"]) >= 1 && sanity["return_values"][1] == 4
	checks += list(list("name" = "lua_sanity", "status" = sanity_ok ? "ok" : "fail", "detail" = sanity_ok ? "a scratch state returned 4 for 2 + 2" : "scratch run gave status [sanity["status"]]: [sanity["message"] || "no message"]"))
	// does pcall catch a strict error (a missing var read)? On dreamluau 0.1.3 it does not: lua_raise stops the whole run.
	var/list/pcall_probe = selftest_lua("local ok = pcall(function() return dm.global_vars.GLOB.definitely_not_a_var_xyz end) return ok")
	var/pcall_caught = pcall_probe["status"] == "finished" && islist(pcall_probe["return_values"]) && length(pcall_probe["return_values"]) >= 1 && !pcall_probe["return_values"][1]
	checks += list(list("name" = "pcall_catches_strict_errors", "status" = pcall_caught ? "ok" : "warn", "detail" = pcall_caught ? "pcall caught a missing-var read" : "no: a strict error stopped the whole run even inside pcall (status [pcall_probe["status"]]); probe with agent.has_var / agent.get first"))
	// list bounds: deliberately not probed
	checks += list(list("name" = "list_bounds", "status" = "warn", "detail" = "not probed: out-of-range DM list indexing from Lua (l[0], l[1] of an empty list) can kill the server on affected dreamluau builds; only a dreamluau upgrade/fork fixes it"))
	return list(
		"ok" = TRUE,
		"checks" = checks,
		"actions" = list("run", "upload", "poll", "info", "states", "reset", "snapshot", "find", "mobs", "describe", "chat", "logs", "mark", "sincemark", "watch", "unwatch", "watches", "click", "rollback", "selftest"),
		"build" = lua_build_info(),
		"world_time" = world.time,
	)

#undef LUA_LOG_LINE_MAX
#undef LUA_LOG_CHAR_MAX
#undef LUA_SINCEMARK_FEED_MAX
#undef LUA_MOBS_MAX
#endif
