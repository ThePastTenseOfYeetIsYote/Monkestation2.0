// MONKESTATION ADDITION: the Lua bridge used by tools and agents (monkestation/code/modules/lua_agent, lua/agent.lua)

/datum/unit_test_lua_probe
	var/probe_value = 42

/// Missing vars and global procs fail the Lua run with a message naming them, and the run after it works again.
/datum/unit_test/lua_strict_errors

/datum/unit_test/lua_strict_errors/Run()
#ifndef DISABLE_DREAMLUAU
	if(!DREAMLUAU_EXISTS || SSlua.initialized != TRUE)
		TEST_NOTICE(src, "dreamluau is not loaded, skipping")
		return
	var/datum/lua_state/state = new("unit test strict errors")
	TEST_ASSERT(!QDELETED(state), "could not create a Lua state")

	var/list/result = state.load_script("return dm.global_procs.zz_unit_test_no_such_proc()")
	TEST_ASSERT_EQUAL(result["status"], "error", "calling a missing global proc")
	TEST_ASSERT(findtext(result["message"], "zz_unit_test_no_such_proc"), "the error names the proc: [result["message"]]")

	result = state.load_script("local probe = dm.new(\"/datum/unit_test_lua_probe\")\nlocal value = probe.zz_missing_var\nreturn 5")
	TEST_ASSERT_EQUAL(result["status"], "error", "reading a missing var")
	TEST_ASSERT(findtext(result["message"], "/datum/unit_test_lua_probe has no var \"zz_missing_var\""), "the error names the type and var: [result["message"]]")
	TEST_ASSERT(findtext(result["message"], "\[string \"input\"\]:"), "the error has the Lua line: [result["message"]]")

	result = state.load_script("local ok = pcall(function() return dm.global_procs.zz_unit_test_no_such_proc() end)\nreturn \"still running\"")
	TEST_ASSERT_EQUAL(result["status"], "error", "pcall does not keep the run alive")

	result = state.load_script("local probe = dm.new(\"/datum/unit_test_lua_probe\")\nprobe.probe_value = 7\nreturn probe.probe_value + 1")
	TEST_ASSERT_EQUAL(result["status"], "finished", "a run after a failed one: [result["message"]]")
	var/list/return_values = result["return_values"]
	TEST_ASSERT_EQUAL(return_values[1], 8, "return value")
	TEST_ASSERT_NULL(GLOB.lua_pending_error, "the pending error is cleared")

	DREAMLUAU_KILL_STATE(state.internal_id)
#endif

/// SS13.await returns a global proc's value (it used to call "/proc//proc/name") and reports a runtime as its second value,
/// and the proccall lock is free afterwards.
/datum/unit_test/lua_await

/datum/unit_test/lua_await/Run()
#ifndef DISABLE_DREAMLUAU
	if(!DREAMLUAU_EXISTS || SSlua.initialized != TRUE)
		TEST_NOTICE(src, "dreamluau is not loaded, skipping")
		return
	var/datum/lua_state/state = new("unit test await")
	SSlua.states += state
	var/list/result = state.load_script({"local SS13 = require("SS13")
local value, runtime = SS13.await(SS13.global_proc, "zz_unit_test_no_such_proc")
local abs_value, abs_runtime = SS13.await(SS13.global_proc, "_abs", -3)
return runtime, abs_value, abs_runtime"})
	SSlua.states -= state
	DREAMLUAU_KILL_STATE(state.internal_id)
	TEST_ASSERT_EQUAL(result["status"], "finished", "the run: [result["message"]]")
	var/list/return_values = result["return_values"]
	TEST_ASSERT_NOTNULL(return_values[1], "await of a missing proc returns the runtime message")
	TEST_ASSERT_EQUAL(return_values[2], 3, "await of a global proc returns its value")
	TEST_ASSERT(length(return_values) < 3 || isnull(return_values[3]), "no runtime for _abs")
	TEST_ASSERT_NULL(GLOB.AdminProcCaller, "admin proccall lock")
	TEST_ASSERT_EQUAL(GLOB.AdminProcCallCount, 0, "admin proccall count")
#endif

/// Admin-edited callbacks pass global procs as "/proc/name"; WrapAdminProcCall used to turn that into "/proc//proc/name".
/datum/unit_test/wrap_admin_proc_call_proc_path

/datum/unit_test/wrap_admin_proc_call_proc_path/Run()
	TEST_ASSERT_EQUAL(HandleUserlessProcCall("unit test", GLOBAL_PROC, "/proc/_abs", list(-3)), 3, "proc path")
	TEST_ASSERT_EQUAL(HandleUserlessProcCall("unit test", GLOBAL_PROC, "_abs", list(-4)), 4, "bare proc name")

/// The Lua world topic: runs code, returns prints and values, loads lua/agent.lua, refuses non-local callers.
/datum/unit_test/lua_world_topic

/datum/unit_test/lua_world_topic/Run()
#ifndef DISABLE_DREAMLUAU
	if(!DREAMLUAU_EXISTS || SSlua.initialized != TRUE)
		TEST_NOTICE(src, "dreamluau is not loaded, skipping")
		return
	var/datum/world_topic/lua/topic = new
	topic.addr = "10.1.2.3"
	var/list/reply = topic.Run(list("lua" = "info"))
	TEST_ASSERT(!reply["ok"], "a non-local caller is refused")

	topic.addr = "127.0.0.1"
	reply = topic.Run(list("lua" = "run", "state" = "unit test topic", "code" = {"print("hello", 1)
local probe = agent.new("/datum/unit_test_lua_probe")
local fields = { agent.has_var(probe, "probe_value"), agent.has_var(probe, "nope"), agent.get(probe, "nope", "default") }
agent.cleanup()
return 7, fields"}))
	TEST_ASSERT(reply["ok"], "run: [reply["error"]]")
	TEST_ASSERT_EQUAL(reply["status"], "finished", "run: [reply["message"]]")
	var/list/output = reply["output"]
	var/printed = FALSE
	for(var/list/entry as anything in output)
		TEST_ASSERT(entry["status"] != "error", "the state's prelude (require SS13 and agent) failed: [entry["message"]]")
		if(entry["status"] == "print" && entry["message"] == "hello\t1")
			printed = TRUE
	TEST_ASSERT(printed, "the print is in the output: [json_encode(output)]")
	var/list/return_values = reply["return_values"]
	TEST_ASSERT_EQUAL(return_values[1], 7, "first return value")
	var/list/fields = return_values[2]
	TEST_ASSERT_EQUAL(json_encode(fields), json_encode(list(TRUE, FALSE, "default")), "agent.has_var / agent.get")

	reply = topic.Run(list("lua" = "run", "state" = "unit test topic", "code" = "return dm.global_procs.zz_unit_test_no_such_proc()"))
	TEST_ASSERT_EQUAL(reply["status"], "error", "a missing proc fails the run")

	reply = topic.Run(list("lua" = "reset", "state" = "unit test topic"))
	TEST_ASSERT(reply["reset"], "reset")
#endif

/// Mob search skips preference preview dummies, which carry the player's character name.
/datum/unit_test/lua_find_mobs_skips_dummies

/datum/unit_test/lua_find_mobs_skips_dummies/Run()
	var/mob/living/carbon/human/consistent/person = allocate(__IMPLIED_TYPE__)
	var/mob/living/carbon/human/dummy/dummy = allocate(__IMPLIED_TYPE__)
	person.name = "Lua Probe Person"
	person.real_name = "Lua Probe Person"
	dummy.name = "Lua Probe Person"
	dummy.real_name = "Lua Probe Person"
	var/list/found = _find_mobs("Lua Probe Person")
	TEST_ASSERT_EQUAL(length(found), 1, "one match")
	TEST_ASSERT_EQUAL(found[1], person, "the real mob, not the dummy")
	TEST_ASSERT(findtext(_describe(dummy), "PREFERENCE PREVIEW DUMMY"), "describe flags the dummy")

/// _find_types puts exact name matches first; _recent_chat keeps chat of a mob without a client.
/datum/unit_test/lua_agent_helpers

/datum/unit_test/lua_agent_helpers/Run()
	var/list/types = _find_types("wrench", /obj/item)
	TEST_ASSERT(length(types), "found wrenches")
	TEST_ASSERT(findtext(types[1], " = wrench") == length(types[1]) - length(" = wrench") + 1, "exact name first: [types[1]]")
	TEST_ASSERT("/obj/item/wrench = wrench" in types, "/obj/item/wrench listed")

	var/mob/living/carbon/human/consistent/listener = allocate(__IMPLIED_TYPE__)
	TEST_ASSERT_EQUAL(length(_recent_chat(listener)), 0, "the first call starts recording")
	to_chat(listener, span_warning("You have to remove your headgear first!"))
	var/list/lines = _recent_chat(listener, 5)
	_unwatch_chat(listener)
	TEST_ASSERT_EQUAL(length(lines), 1, "one line recorded")
	TEST_ASSERT(findtext(lines[1], "You have to remove your headgear first!"), "the line without html: [lines[1]]")

/// Error replies carry machine-readable codes, and run replies carry channel/time/build metadata.
/datum/unit_test/lua_error_codes

/datum/unit_test/lua_error_codes/Run()
#ifndef DISABLE_DREAMLUAU
	if(!DREAMLUAU_EXISTS || SSlua.initialized != TRUE)
		TEST_NOTICE(src, "dreamluau is not loaded, skipping")
		return
	var/datum/world_topic/lua/topic = new
	topic.addr = "127.0.0.1"
	var/list/reply = topic.Run(list("lua" = "run", "state" = "unit test codes", "code" = "return dm.global_procs.zz_unit_test_no_such_proc()"))
	TEST_ASSERT_EQUAL(reply["status"], "error", "a missing proc fails the run")
	TEST_ASSERT_EQUAL(reply["code"], "no_such_proc", "the reply carries the error code")
	reply = topic.Run(list("lua" = "run", "state" = "unit test codes", "code" = "local probe = dm.new(\"/datum/unit_test_lua_probe\")\nreturn probe.zz_missing_var"))
	TEST_ASSERT_EQUAL(reply["code"], "no_such_var", "a missing var read carries its code")
	reply = topic.Run(list("lua" = "snapshot", "ref" = "[0x9999999]"))
	TEST_ASSERT(!reply["ok"], "an unknown ref fails")
	TEST_ASSERT_EQUAL(reply["code"], "no_such_ref", "unknown ref code")
	reply = topic.Run(list("lua" = "logs", "file" = "../../secret.txt"))
	TEST_ASSERT_EQUAL(reply["code"], "bad_log_file", "log files are whitelisted")
	reply = topic.Run(list("lua" = "zz_no_such_action"))
	TEST_ASSERT_EQUAL(reply["code"], "unknown_action", "unknown action code")
	reply = topic.Run(list("lua" = "run", "state" = "unit test codes", "as_ckey" = "zz_no_such_ckey", "code" = "return 1"))
	TEST_ASSERT(!reply["ok"], "as_ckey with an unknown ckey fails")
	TEST_ASSERT(reply["code"] in list("no_such_player", "as_ckey_disabled"), "as_ckey refusal code: [reply["code"]]")
	reply = topic.Run(list("lua" = "run", "state" = "unit test codes", "code" = "return 1"))
	TEST_ASSERT_EQUAL(reply["channel"], "topic-userless", "the reply labels its channel")
	TEST_ASSERT_NOTNULL(reply["world_time"], "the reply carries world_time")
	TEST_ASSERT_NOTNULL(reply["build"], "the reply carries build metadata")
	topic.Run(list("lua" = "reset", "state" = "unit test codes"))
#endif

/// The structured read actions: snapshot, find, mobs, and the mark/sincemark roundtrip.
/datum/unit_test/lua_topic_actions

/datum/unit_test/lua_topic_actions/Run()
#ifndef DISABLE_DREAMLUAU
	if(!DREAMLUAU_EXISTS || SSlua.initialized != TRUE)
		TEST_NOTICE(src, "dreamluau is not loaded, skipping")
		return
	var/datum/world_topic/lua/topic = new
	topic.addr = "127.0.0.1"

	var/datum/unit_test_lua_probe/probe = new
	var/list/reply = topic.Run(list("lua" = "snapshot", "ref" = REF(probe)))
	TEST_ASSERT(reply["ok"], "snapshot: [reply["error"]]")
	var/list/snap = reply["snapshot"]
	TEST_ASSERT_EQUAL(snap["ref"], REF(probe), "snapshot ref")
	TEST_ASSERT_EQUAL(snap["type"], "/datum/unit_test_lua_probe", "snapshot type")
	qdel(probe)

	var/obj/item/wrench/wrench = allocate(__IMPLIED_TYPE__)
	reply = topic.Run(list("lua" = "snapshot", "ref" = REF(wrench)))
	snap = reply["snapshot"]
	TEST_ASSERT_EQUAL(snap["ref"], REF(wrench), "atom snapshot ref")
	TEST_ASSERT_NOTNULL(snap["pos"], "atom snapshot pos")

	var/mob/living/carbon/human/consistent/person = allocate(__IMPLIED_TYPE__)
	person.name = "Lua Action Mob"
	reply = topic.Run(list("lua" = "snapshot", "ref" = REF(person)))
	snap = reply["snapshot"]
	TEST_ASSERT_NOTNULL(snap["health"], "mob snapshot health")
	TEST_ASSERT_NOTNULL(snap["stat_name"], "mob snapshot stat name")
	reply = topic.Run(list("lua" = "mobs", "query" = "Lua Action Mob"))
	TEST_ASSERT(reply["ok"], "mobs: [reply["error"]]")
	TEST_ASSERT(reply["total"] >= 1, "mobs finds the allocated mob")

	reply = topic.Run(list("lua" = "snapshot", "ref" = REF(run_loc_floor_bottom_left)))
	snap = reply["snapshot"]
	TEST_ASSERT_NOTNULL(snap["air"], "turf snapshot air")

	reply = topic.Run(list("lua" = "find", "query" = "wrench", "base" = "/obj/item"))
	TEST_ASSERT(reply["ok"], "find: [reply["error"]]")
	TEST_ASSERT(length(reply["results"]), "find returns results")

	// mark / sincemark roundtrip
	reply = topic.Run(list("lua" = "run", "state" = "unit test marks", "code" = "print(\"before\")"))
	TEST_ASSERT(reply["ok"], "run before mark")
	reply = topic.Run(list("lua" = "mark", "state" = "unit test marks", "name" = "t1"))
	TEST_ASSERT(reply["ok"], "mark: [reply["error"]]")
	reply = topic.Run(list("lua" = "run", "state" = "unit test marks", "code" = "print(\"after\")"))
	reply = topic.Run(list("lua" = "sincemark", "state" = "unit test marks", "name" = "t1"))
	TEST_ASSERT(reply["ok"], "sincemark: [reply["error"]]")
	var/found_after = FALSE
	var/found_before = FALSE
	for(var/list/entry as anything in reply["output"])
		if(entry["status"] == "print" && entry["message"] == "after")
			found_after = TRUE
		if(entry["status"] == "print" && entry["message"] == "before")
			found_before = TRUE
	TEST_ASSERT(found_after, "sincemark returns what was printed after the mark")
	TEST_ASSERT(!found_before, "sincemark does not return entries from before the mark")
	TEST_ASSERT_NOTNULL(reply["logs"], "sincemark returns a logs section")
	reply = topic.Run(list("lua" = "sincemark", "state" = "unit test marks", "name" = "zz_no_such_mark"))
	TEST_ASSERT_EQUAL(reply["code"], "no_such_mark", "unknown mark code")
	topic.Run(list("lua" = "reset", "state" = "unit test marks"))
#endif

/// watch forwards a signal into the state feed as an event; unwatch removes it.
/datum/unit_test/lua_watch_events

/datum/unit_test/lua_watch_events/Run()
#ifndef DISABLE_DREAMLUAU
	if(!DREAMLUAU_EXISTS || SSlua.initialized != TRUE)
		TEST_NOTICE(src, "dreamluau is not loaded, skipping")
		return
	var/datum/world_topic/lua/topic = new
	topic.addr = "127.0.0.1"
	var/list/reply = topic.Run(list("lua" = "run", "state" = "unit test watch", "code" = "return 1"))
	TEST_ASSERT(reply["ok"], "run: [reply["error"]]")
	var/datum/unit_test_lua_probe/probe = new
	reply = topic.Run(list("lua" = "watch", "state" = "unit test watch", "ref" = REF(probe), "signal" = "parent_qdeleting"))
	TEST_ASSERT(reply["ok"], "watch: [reply["error"]]")
	qdel(probe)
	reply = topic.Run(list("lua" = "poll", "state" = "unit test watch", "since" = 0))
	var/found_event = FALSE
	for(var/list/entry as anything in reply["output"])
		if(entry["status"] == "event" && entry["signal"] == "parent_qdeleting")
			found_event = TRUE
	TEST_ASSERT(found_event, "the qdel produced an event entry: [json_encode(reply["output"])]")
	reply = topic.Run(list("lua" = "unwatch", "state" = "unit test watch", "all" = TRUE))
	TEST_ASSERT(reply["ok"], "unwatch all: [reply["error"]]")
	topic.Run(list("lua" = "reset", "state" = "unit test watch"))
#endif

/// The var-edit journal records Lua var writes on the feed, and rollback restores the old values.
/datum/unit_test/lua_journal_rollback

/datum/unit_test/lua_journal_rollback/Run()
#ifndef DISABLE_DREAMLUAU
	if(!DREAMLUAU_EXISTS || SSlua.initialized != TRUE)
		TEST_NOTICE(src, "dreamluau is not loaded, skipping")
		return
	var/datum/world_topic/lua/topic = new
	topic.addr = "127.0.0.1"
	var/list/reply = topic.Run(list("lua" = "run", "state" = "unit test journal", "journal" = TRUE, "code" = {"probe = dm.new(\"/datum/unit_test_lua_probe\")
probe.probe_value = 7
return probe.probe_value"}))
	TEST_ASSERT_EQUAL(reply["status"], "finished", "journaled run: [reply["message"]]")
	var/found_journal = FALSE
	for(var/list/entry as anything in reply["output"])
		if(entry["status"] == "journal")
			found_journal = TRUE
	TEST_ASSERT(found_journal, "the var write is journaled: [json_encode(reply["output"])]")
	reply = topic.Run(list("lua" = "rollback", "state" = "unit test journal"))
	TEST_ASSERT(reply["ok"], "rollback: [reply["error"]]")
	TEST_ASSERT_EQUAL(reply["restored"], 1, "one edit restored")
	reply = topic.Run(list("lua" = "run", "state" = "unit test journal", "code" = "return probe.probe_value"))
	TEST_ASSERT_EQUAL(reply["return_values"][1], 42, "rollback restored the old value")
	topic.Run(list("lua" = "reset", "state" = "unit test journal"))
#endif

/// lua_json's depth/item limits are parameterizable; lua_resolve_ref roundtrips; lua_json_bool reads JSON-ish truth.
/datum/unit_test/lua_snapshot_helpers

/datum/unit_test/lua_snapshot_helpers/Run()
	var/list/deep = list("l1" = list("l2" = list("l3" = list("l4" = list("l5" = "bottom")))))
	var/list/json = lua_json(deep)
	TEST_ASSERT_EQUAL(json["l1"]["l2"]["l3"]["l4"], "<list of 1>", "lua_json cuts at the default depth")
	json = lua_json(deep, 0, 6, 200)
	TEST_ASSERT_EQUAL(json["l1"]["l2"]["l3"]["l4"]["l5"], "bottom", "lua_json with a raised depth reaches the bottom")
	var/list/many = list()
	for(var/i in 1 to 300)
		many += i
	json = lua_json(many)
	TEST_ASSERT_EQUAL(length(json), 201, "lua_json caps items at 200 plus the marker")
	json = lua_json(many, 0, 4, 10)
	TEST_ASSERT_EQUAL(length(json), 11, "lua_json with max_items 10 caps at 10 plus the marker")

	var/datum/unit_test_lua_probe/probe = new
	TEST_ASSERT_EQUAL(lua_resolve_ref(REF(probe)), probe, "lua_resolve_ref resolves a ref back to the same datum")
	TEST_ASSERT_NULL(lua_resolve_ref("[0x9999999]"), "lua_resolve_ref returns null for an unknown ref")
	TEST_ASSERT_NULL(lua_resolve_ref(null), "lua_resolve_ref returns null for null")
	qdel(probe)

	TEST_ASSERT_EQUAL(lua_json_bool(1), TRUE, "lua_json_bool(1)")
	TEST_ASSERT_EQUAL(lua_json_bool("true"), TRUE, "lua_json_bool(\"true\")")
	TEST_ASSERT_EQUAL(lua_json_bool(0), FALSE, "lua_json_bool(0)")
	TEST_ASSERT_EQUAL(lua_json_bool("false"), FALSE, "lua_json_bool(\"false\")")
	TEST_ASSERT_EQUAL(lua_json_bool(null), FALSE, "lua_json_bool(null)")
