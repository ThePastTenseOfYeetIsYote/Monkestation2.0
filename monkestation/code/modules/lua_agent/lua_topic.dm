#ifndef DISABLE_DREAMLUAU
/// Most entries a state keeps in its feed
#define LUA_FEED_MAX 500
/// Longest message kept in a feed entry
#define LUA_FEED_MESSAGE_MAX 16000
/// A topic reply carries its length in 16 bits; the reply JSON stays under this many bytes
#define LUA_TOPIC_REPLY_MAX 60000
/// Most characters one upload may collect
#define LUA_UPLOAD_MAX 4000000
/// State the topic runs code in when the request names none
#define LUA_TOPIC_DEFAULT_STATE "agent"
/// Most var edits one state's journal keeps
#define LUA_JOURNAL_MAX 200

/datum/lua_state
	/// Output for /datum/world_topic/lua: every entry log_result() keeps, in order, as JSON-safe lists with a "seq" number.
	/// Null until the topic first uses the state.
	var/list/feed
	/// seq of the newest feed entry
	var/feed_seq = 0
	/// How the last run into this state was invoked: "topic-userless", "topic-as" or "editor-admin". Stamped onto feed entries.
	var/current_channel
	/// When TRUE, every Lua var write is recorded on the feed and in journal_log (see record_journal()).
	var/journal = FALSE
	/// Var edits recorded while journal is on: lists with "target" (weakref), "var", "old", "new". Capped at LUA_JOURNAL_MAX.
	var/list/journal_log
	/// Active signal watches: "[ref]|[signal]" -> /datum/lua_watch. Qdel'd when the state is reset.
	var/list/watches

/datum/lua_state/proc/add_to_feed(list/result)
	var/list/entry = list("status" = result["status"])
	if(!isnull(result["name"]))
		entry["name"] = result["name"]
	var/message = result["message"]
	if(!isnull(message))
		message = "[message]"
		if(length(message) > LUA_FEED_MESSAGE_MAX)
			message = copytext(message, 1, LUA_FEED_MESSAGE_MAX) + "... (cut)"
		entry["message"] = message
	if(islist(result["return_values"]))
		entry["return_values"] = lua_json(result["return_values"])
	if(!isnull(result["code"]))
		entry["code"] = result["code"]
	if(entry["status"] == "runtime")
		entry["file"] = result["file"]
		entry["line"] = result["line"]
		entry["stack"] = lua_json(result["stack"])
	if(!isnull(result["repeats"]))
		entry["repeats"] = result["repeats"]
	add_event(entry)

/// Appends an entry to the state's feed with the next seq number, stamps the current channel, and trims the feed. Returns the entry.
/datum/lua_state/proc/add_event(list/entry)
	if(isnull(feed))
		feed = list()
	entry["seq"] = ++feed_seq
	if(current_channel && isnull(entry["channel"]))
		entry["channel"] = current_channel
	feed += list(entry)
	if(length(feed) > LUA_FEED_MAX)
		feed.Cut(1, 2)
	return entry

/// Records one Lua var write (old -> new) on the feed and in journal_log. Called by wrap_lua_set_var() while journal is on.
/datum/lua_state/proc/record_journal(datum/target, var_name, old_value, new_value)
	add_event(list(
		"status" = "journal",
		"target" = lua_describe_ref(target),
		"var" = var_name,
		"old" = lua_json(old_value),
		"new" = lua_json(new_value),
		"time" = world.time,
	))
	if(isnull(journal_log))
		journal_log = list()
	journal_log += list(list(
		"target" = WEAKREF(target),
		"target_text" = lua_describe_ref(target),
		"var" = var_name,
		"old" = isdatum(old_value) ? WEAKREF(old_value) : old_value,
		"new" = isdatum(new_value) ? WEAKREF(new_value) : new_value,
		"time" = world.time,
	))
	if(length(journal_log) > LUA_JOURNAL_MAX)
		journal_log.Cut(1, 2)

/**
 * Runs Lua for local tools without the Lua editor, CDP or a client.
 *
 * Query: `?lua=<action>&format=json&json=<url-encoded JSON object with the action's fields>`
 * - run {code | upload, state}: runs code in the state (made on first use; it requires SS13 and agent as globals).
 *   Reply: status, message, return_values, output (prints, runtimes and other log entries of the run), cursor.
 * - upload {id, data}: appends data to upload id; run {upload: id} runs and drops it. For code too long for one topic packet.
 * - poll {state, since}: feed entries after cursor `since` (output of sleeping tasks, timers, signal handlers).
 * - info: map, round, players and Lua states.
 * - states: Lua state names.
 * - reset {state}: drops the state; the next run makes a fresh one.
 * - snapshot/find/mobs/describe/chat/logs/mark/sincemark/watch/unwatch/watches/click/rollback/selftest:
 *   structured read and action endpoints for LLM tooling, implemented in lua_topic_actions.dm.
 * Every reply has "ok"; failed requests have "error" and a machine-readable "code". Replies carry "channel"
 * ("topic-userless", "topic-as" or "editor-admin"), "world_time" and "build" metadata.
 * Code runs without usr, like any userless proccall, unless run passes "as_ckey" (config-gated, logged).
 * Only answers 127.0.0.1 / ::1. tools/lua_agent/lua.mjs is the client.
 */
/datum/world_topic/lua
	keyword = "lua"
	log = FALSE
	require_comms_key = FALSE
	/// Uploads in progress: id -> code so far
	var/static/list/uploads = list()

/datum/world_topic/lua/Run(list/input)
	if(!(addr in list("127.0.0.1", "::1")))
		return list("ok" = FALSE, "error" = "the lua topic only answers 127.0.0.1", "code" = "bad_addr")
	if(SSlua.initialized != TRUE)
		return list("ok" = FALSE, "error" = "SSlua is not initialized (the server is still starting, or dreamluau failed to load)", "code" = "sslua_not_initialized")
	var/action = input["lua"]
	switch(action)
		if("run")
			return run_code(input)
		if("upload")
			return upload(input)
		if("poll")
			var/datum/lua_state/state = find_state(input["state"])
			if(!state)
				return list("ok" = FALSE, "error" = "no Lua state named \"[input["state"] || LUA_TOPIC_DEFAULT_STATE]\"", "code" = "no_such_state")
			if(isnull(state.feed))
				state.feed = list()
			var/since = input["since"]
			return reply(state, null, isnum(since) ? since : text2num("[since]") || 0, state.feed_seq)
		if("info")
			return info()
		if("states")
			var/list/names = list()
			for(var/datum/lua_state/state as anything in SSlua.states)
				names += state.display_name
			return list("ok" = TRUE, "states" = names)
		if("reset")
			return reset(input)
		// structured read/actions added for LLM tooling (see lua_topic_actions.dm)
		if("snapshot")
			return action_snapshot(input)
		if("find")
			return action_find(input)
		if("mobs")
			return action_mobs(input)
		if("describe")
			return action_describe(input)
		if("chat")
			return action_chat(input)
		if("logs")
			return action_logs(input)
		if("mark")
			return action_mark(input)
		if("sincemark")
			return action_sincemark(input)
		if("watch")
			return action_watch(input)
		if("unwatch")
			return action_unwatch(input)
		if("watches")
			return action_watches(input)
		if("click")
			return action_click(input)
		if("rollback")
			return action_rollback(input)
		if("selftest")
			return action_selftest(input)
	return list("ok" = FALSE, "error" = "unknown action \"[action]\"; actions: run, upload, poll, info, states, reset, snapshot, find, mobs, describe, chat, logs, mark, sincemark, watch, unwatch, watches, click, rollback, selftest", "code" = "unknown_action")

/datum/world_topic/lua/proc/find_state(state_name)
	state_name = state_name || LUA_TOPIC_DEFAULT_STATE
	for(var/datum/lua_state/state as anything in SSlua.states)
		if(state.display_name == state_name)
			return state

/datum/world_topic/lua/proc/run_code(list/input)
	var/code = input["code"]
	var/upload_id = input["upload"]
	if(!isnull(upload_id))
		upload_id = "[upload_id]"
		code = uploads[upload_id]
		uploads -= upload_id
		if(isnull(code))
			return list("ok" = FALSE, "error" = "no upload with id \"[upload_id]\"", "code" = "no_such_upload")
	if(!istext(code) || !length(code))
		return list("ok" = FALSE, "error" = "no code", "code" = "no_code")
	var/datum/lua_state/state = find_state(input["state"])
	var/since
	if(state)
		if(isnull(state.feed))
			state.feed = list()
		since = state.feed_seq
	else
		// a new state: its output starts with the prelude's, so a broken lua/agent.lua shows up
		state = new(input["state"] || LUA_TOPIC_DEFAULT_STATE)
		if(QDELETED(state))
			return list("ok" = FALSE, "error" = "could not create a Lua state", "code" = "state_create_failed")
		SSlua.states += state
		state.feed = list()
		since = 0
		var/list/prelude_result = state.load_script("SS13 = require(\"SS13\")\nagent = require(\"agent\")")
		if(prelude_result["status"] != "finished")
			state.log_result(prelude_result)
	// as_ckey: run as a connected player's mob, so checks that look at usr.client pass. Localhost only, config-gated, logged.
	var/as_ckey = input["as_ckey"]
	var/mob/as_mob
	if(!isnull(as_ckey) && as_ckey != "")
		if(!CONFIG_GET(flag/lua_topic_as_ckey))
			return list("ok" = FALSE, "error" = "as_ckey is disabled (set LUA_TOPIC_AS_CKEY 1 in config/lua.txt)", "code" = "as_ckey_disabled")
		as_ckey = ckey("[as_ckey]")
		var/client/player_client = GLOB.directory[as_ckey]
		if(!player_client?.mob)
			return list("ok" = FALSE, "error" = "no connected player with ckey \"[as_ckey]\"", "code" = "no_such_player")
		as_mob = player_client.mob
	state.current_channel = as_mob ? "topic-as" : "topic-userless"
	if(!isnull(input["journal"]))
		state.journal = lua_json_bool(input["journal"])
	// logged before the run as well: if the code takes the server down, this is the last thing in debug.log
	log_lua("lua topic from [addr] runs [length(code)] bytes in state [state.display_name][as_mob ? " as [as_ckey] ([REF(as_mob)])" : ""]:\n<code>[code]</code>")
	var/old_usr = usr
	if(as_mob)
		// usr propagates down the call chain: load_script() picks it up for GLOB.lua_usr and DREAMLUAU_SET_USR
		usr = as_mob
		state.ckey_last_runner = as_ckey
	var/list/result = state.load_script(code)
	usr = old_usr
	var/output_end = state.feed_seq
	state.log_result(result)
	var/list/data = reply(state, result, since, output_end)
	data["usr"] = as_mob ? as_ckey : null
	return data

/datum/world_topic/lua/proc/upload(list/input)
	var/upload_id = "[input["id"]]"
	var/data = input["data"]
	if(!length(upload_id) || !istext(data))
		return list("ok" = FALSE, "error" = "upload needs id and data", "code" = "bad_arguments")
	var/so_far = uploads[upload_id] || ""
	if(length(so_far) + length(data) > LUA_UPLOAD_MAX)
		uploads -= upload_id
		return list("ok" = FALSE, "error" = "upload \"[upload_id]\" is over [LUA_UPLOAD_MAX] characters", "code" = "upload_too_large")
	uploads[upload_id] = so_far + data
	return list("ok" = TRUE, "id" = upload_id, "length" = length(uploads[upload_id]))

/// Builds a reply with `result` (if any) and the state's feed entries after `since`, up to `output_end`.
/datum/world_topic/lua/proc/reply(datum/lua_state/state, list/result, since, output_end)
	var/list/data = list("ok" = TRUE, "state" = state.display_name)
	if(result)
		data["status"] = result["status"]
		if(!isnull(result["message"]))
			data["message"] = copytext("[result["message"]]", 1, LUA_FEED_MESSAGE_MAX)
		if(!isnull(result["code"]))
			data["code"] = result["code"]
		if(islist(result["return_values"]))
			data["return_values"] = lua_json(result["return_values"])
	var/list/output = list()
	for(var/list/entry as anything in state.feed)
		var/seq = entry["seq"]
		if(seq > since && seq <= output_end)
			output += list(entry)
	data["output"] = output
	data["cursor"] = state.feed_seq
	var/list/threads = state.get_tasks()
	data["sleeping"] = length(threads?["sleeps"])
	data["yielded"] = length(threads?["yields"])
	// tooling metadata: which channel ran this, when, and on what build
	data["channel"] = state.current_channel
	data["world_time"] = world.time
	data["round_time"] = ROUND_TIME()
	data["build"] = lua_build_info()
	// one topic reply holds under 64 KB: send the first entries, the client polls for the rest from "cursor"
	while(length(json_encode(data)) > LUA_TOPIC_REPLY_MAX && length(output))
		output.Cut(length(output))
		var/list/last_sent = length(output) ? output[length(output)] : null
		data["cursor"] = last_sent ? last_sent["seq"] : since
		data["more"] = TRUE
	if(length(json_encode(data)) > LUA_TOPIC_REPLY_MAX)
		data["return_values"] = "<too large for one topic reply: return less, or print it in parts>"
	return data

/datum/world_topic/lua/proc/info()
	var/list/players = list()
	for(var/client/client as anything in GLOB.clients)
		var/mob/client_mob = client.mob
		players += list(list(
			"ckey" = client.ckey,
			"mob" = lua_describe_ref(client_mob),
			"pos" = lua_pos(client_mob),
			"area" = lua_describe_ref(get_area(client_mob)),
		))
	var/list/states = list()
	for(var/datum/lua_state/state as anything in SSlua.states)
		states += state.display_name
	return list(
		"ok" = TRUE,
		"map" = SSmapping.current_map?.map_name,
		"round_id" = GLOB.round_id,
		"round_time" = ROUND_TIME(),
		"world_time" = world.time,
		"time_dilation" = SStime_track.time_dilation_current,
		"players" = players,
		"states" = states,
		"execution_limit" = CONFIG_GET(number/lua_execution_limit),
		"as_ckey_allowed" = CONFIG_GET(flag/lua_topic_as_ckey),
		"dreamluau" = DREAMLUAU_EXISTS ? "loaded" : "missing",
		"log_directory" = GLOB.log_directory,
		"build" = lua_build_info(),
		"actions" = list("run", "upload", "poll", "info", "states", "reset", "snapshot", "find", "mobs", "describe", "chat", "logs", "mark", "sincemark", "watch", "unwatch", "watches", "click", "rollback", "selftest"),
	)

/datum/world_topic/lua/proc/reset(list/input)
	var/datum/lua_state/state = find_state(input["state"])
	if(!state)
		return list("ok" = TRUE, "reset" = FALSE)
	SSlua.states -= state
	while(state in SSlua.sleeps)
		SSlua.sleeps -= state
	for(var/list/resume as anything in SSlua.resumes.Copy())
		if(resume["state"] == state)
			SSlua.resumes -= list(resume)
	// drop the state's signal watches so they don't outlive the state
	for(var/key in state.watches)
		var/datum/lua_watch/watch = state.watches[key]
		qdel(watch)
	state.watches = null
	state.journal_log = null
	SSlua.needs_gc_cycle -= state // SSlua.fire() would collect_garbage() the killed state otherwise
	var/kill_error = DREAMLUAU_KILL_STATE(state.internal_id)
	// dreamluau reuses the id for the next state; the old datum (still referenced by its signal handlers and timers) must not reach it
	state.internal_id = null
	return list("ok" = TRUE, "reset" = TRUE, "kill_error" = kill_error)

#undef LUA_FEED_MAX
#undef LUA_FEED_MESSAGE_MAX
#undef LUA_TOPIC_REPLY_MAX
#undef LUA_UPLOAD_MAX
#undef LUA_TOPIC_DEFAULT_STATE
#undef LUA_JOURNAL_MAX
#endif
