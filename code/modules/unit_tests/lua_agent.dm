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
