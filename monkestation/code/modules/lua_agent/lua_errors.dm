/// Message of the error that lua_raise() raised for the Lua call running now, until the outermost Lua call returns to DM.
GLOBAL_VAR(lua_pending_error)
GLOBAL_PROTECT(lua_pending_error)
/// Machine-readable code of the pending error (see lua_raise()); "lua_error" when unset.
GLOBAL_VAR(lua_pending_error_code)

/**
 * Makes the Lua code that is running now fail with `message`.
 *
 * dreamluau 0.1.3 gives a DM wrapper no way to raise a Lua error: a runtime or a throw in it only reaches
 * world/Error, and Lua carries on with nil. So this sets the execution limit to 0 ms, and Lua stops with
 * "execution limit reached" at its next instruction check (a call, a loop iteration or a return). pcall
 * catches that error, but the next check raises it again, so the whole run stops.
 * When the outermost Lua call returns to DM, /datum/lua_state/proc/finish_call() restores the limit and
 * replaces the message with this one, keeping the traceback of where Lua stopped. Only the first error is kept.
 *
 * `code` is a machine-readable error code ("no_such_var", "refused_write", ...) carried into the result and
 * the state feed so callers can branch on it instead of parsing the message.
 *
 * Returns TRUE if Lua code was running, FALSE (and does nothing) otherwise.
 */
/proc/lua_raise(message, code = "lua_error")
#ifndef DISABLE_DREAMLUAU
	if(!length(GLOB.lua_state_stack))
		return FALSE
	if(isnull(GLOB.lua_pending_error))
		GLOB.lua_pending_error = "[message]"
		GLOB.lua_pending_error_code = code
		DREAMLUAU_SET_EXECUTION_LIMIT_MILLIS(0)
	return TRUE
#else
	return FALSE
#endif

/**
 * Fails the running Lua call because of a DM runtime, unless the innermost Lua state suppresses runtimes.
 * Called by world/Error.
 */
/proc/lua_raise_runtime(description)
#ifndef DISABLE_DREAMLUAU
	var/list/state_stack = GLOB.lua_state_stack
	if(!length(state_stack))
		return
	var/datum/weakref/state_ref = state_stack[length(state_stack)]
	var/datum/lua_state/state = state_ref.resolve()
	if(state?.supress_runtimes)
		return
	lua_raise("DM runtime: [description]", "dm_runtime")
#endif

/// The procs on the call stack from `frame` up, as "/proc/a (file.dm:12) <- /datum/b/proc/c (file.dm:40)", up to the Lua wrapper that called them.
/proc/lua_describe_frames(callee/frame, max_frames = 4)
	var/list/frames = list()
	for(var/frame_count in 1 to max_frames)
		if(!frame)
			break
		var/proc_path = "[frame.proc]"
		frames += "[proc_path] ([frame.file]:[frame.line])"
		if(findtext(proc_path, "/proc/wrap_lua_") == 1)
			break
		frame = frame.caller
	return jointext(frames, " <- ")

#ifndef DISABLE_DREAMLUAU
/**
 * Applies an error raised by lua_raise() to `result`, the result list of a call into Lua.
 * The message becomes the raised one, followed by the traceback Lua gave for where it stopped (the failing line or the
 * one after it: DREAMLUAU_GET_TRACEBACK has no line numbers). Every Lua call nested in the failed one fails with the
 * same message; the outermost one also restores the execution limit.
 */
/datum/lua_state/proc/finish_call(list/result)
	if(isnull(GLOB.lua_pending_error))
		return result
	var/message = GLOB.lua_pending_error
	var/code = GLOB.lua_pending_error_code || "lua_error"
	var/lua_message = result["message"]
	if(result["status"] == "error" && istext(lua_message))
		var/traceback_start = findtext(lua_message, "\nstack traceback:")
		if(traceback_start)
			message += copytext(lua_message, traceback_start)
	. = list("status" = "error", "message" = message, "name" = result["name"], "code" = code)
	if(!length(GLOB.lua_state_stack))
		GLOB.lua_pending_error = null
		GLOB.lua_pending_error_code = null
		SSlua.apply_execution_limit()

/// Sets dreamluau's execution limit from the LUA_EXECUTION_LIMIT config entry (seconds, 0 = no limit).
/datum/controller/subsystem/lua/proc/apply_execution_limit()
	if(!config?.loaded)
		return
	var/limit = CONFIG_GET(number/lua_execution_limit)
	if(limit > 0)
		DREAMLUAU_SET_EXECUTION_LIMIT_SECS(limit)
	else
		DREAMLUAU_CLEAR_EXECUTION_LIMIT()
#endif
