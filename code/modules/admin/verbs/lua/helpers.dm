#ifndef DISABLE_DREAMLUAU
#define PROMISE_PENDING 0
#define PROMISE_RESOLVED 1
#define PROMISE_REJECTED 2

/**
 * Byondapi hooks act as "set waitfor = 0" procs. This means that whenever
 * a proc directly called from an external library sleeps, the hook returns with whatever
 * the called proc had as its return value at the moment it slept. This may not
 * be desired behavior, so this datum exists to wrap these procs.
 *
 * Some procs that don't sleep could take longer than the execution limit would
 * allow for. We can wrap these in a promise as well.
 */
/datum/promise
	var/datum/callback/callback
	var/return_value
	var/runtime_message
	var/status = PROMISE_PENDING

/datum/promise/New(...)
	if(!usr)
		usr = GLOB.lua_usr
	callback = CALLBACK(arglist(args))
	// MONKESTATION EDIT START - perform() goes through the admin proccall wrappers itself, with the try below them.
	// The callback used to carry DF_VAR_EDITED, so it called WrapAdminProcCall from inside perform()'s try: a runtime in the
	// awaited proc unwound WrapAdminProcCall before it released GLOB.AdminProcCaller, and every admin verb of that admin was
	// refused until a server restart.
	INVOKE_ASYNC(src, PROC_REF(perform))

/datum/promise/proc/perform()
	if(usr == GLOB.AdminProcCallHandler || usr?.client?.ckey)
		WrapAdminProcCall(src, PROC_REF(invoke_callback), list())
	else
		HandleUserlessProcCall("lua", src, PROC_REF(invoke_callback), list())
	if(status == PROMISE_PENDING)
		runtime_message = "the call was refused by WrapAdminProcCall"
		status = PROMISE_REJECTED

/// Runs the callback under the admin proccall lock taken by perform(), so a runtime is caught before it can unwind the lock.
/datum/promise/proc/invoke_callback()
	var/datum/target = callback.object
	var/delegate = "[callback.delegate]"
	if(target != GLOBAL_PROC && (target == world || delegate == "Del" || !target.CanProcCall(delegate)))
		runtime_message = "calling [delegate] on [target] is not allowed"
		status = PROMISE_REJECTED
		return
	try
		return_value = callback.Invoke()
		status = PROMISE_RESOLVED
	catch(var/exception/e)
		runtime_message = e?.name || "runtime error"
		status = PROMISE_REJECTED
	// MONKESTATION EDIT END

#undef PROMISE_PENDING
#undef PROMISE_RESOLVED
#undef PROMISE_REJECTED
#endif
