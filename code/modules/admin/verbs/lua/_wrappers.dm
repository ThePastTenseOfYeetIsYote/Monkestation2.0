#ifndef DISABLE_DREAMLUAU
// MONKESTATION EDIT START - every refusal or missing name fails the Lua run through lua_raise() instead of returning a silent nil
/proc/wrap_lua_get_var(datum/thing, var_name)
	SHOULD_NOT_SLEEP(TRUE)
	if(thing == world)
		if(!(var_name in world.vars))
			lua_raise("world has no var \"[var_name]\"")
			return
		return world.vars[var_name]
	if(ref(thing) == "\[0xe000001\]") //This weird fucking thing is like global.vars, but it's not a list and vars is not a valid index for it and I really don't fucking know.
		if(!(var_name in global.vars))
			lua_raise("there is no global var \"[var_name]\" (GLOB vars are read through dm.global_vars.GLOB)")
			return
		return global.vars[var_name]
	if(!(var_name in thing.vars))
		lua_raise("[thing.type] has no var \"[var_name]\"")
		return
	// clients are not datums and have no can_vv_get()
	if(isdatum(thing) && !thing.can_vv_get(var_name))
		lua_raise("reading [thing.type].[var_name] is not allowed (can_vv_get)")
		return
	return thing.vars[var_name]

/proc/wrap_lua_new(type, arguments)
	SHOULD_NOT_SLEEP(TRUE)
	var/path = ispath(type) ? type : text2path("[type]")
	if(!path)
		lua_raise("dm.new: \"[type]\" is not a type path")
		return
	if(!usr)
		usr = GLOB.lua_usr
	var/ret
	if(usr)
		ret = WrapAdminProcCall(GLOBAL_PROC, "_new", list(path, arguments))
	else
		ret = HandleUserlessProcCall("lua", GLOBAL_PROC, "_new", list(path, arguments))
	return ret

/proc/wrap_lua_set_var(datum/thing_to_set, var_name, value)
	SHOULD_NOT_SLEEP(TRUE)
	if(thing_to_set == world || ref(thing_to_set) == "\[0xe000001\]")
		lua_raise("vars of world and global cannot be set from Lua")
		return
	if(!(var_name in thing_to_set.vars))
		lua_raise("[thing_to_set.type] has no var \"[var_name]\"")
		return
	if(!thing_to_set.vv_edit_var(var_name, value))
		lua_raise("[thing_to_set.type] refused the edit of [var_name] (vv_edit_var)")

/proc/wrap_lua_datum_proc_call(datum/thing_to_call, proc_name, list/arguments)
	SHOULD_NOT_SLEEP(TRUE)
	if(!usr)
		usr = GLOB.lua_usr
	var/ret
	if(usr)
		ret = WrapAdminProcCall(thing_to_call, proc_name, arguments)
	else
		ret = HandleUserlessProcCall("lua", thing_to_call, proc_name, arguments)
	return ret

/proc/wrap_lua_global_proc_call(proc_name, list/arguments)
	SHOULD_NOT_SLEEP(TRUE)
	if(!text2path("/proc/[proc_name]"))
		lua_raise("there is no global proc \"[proc_name]\" (DM #define macros such as get_area or HAS_TRAIT are not procs)")
		return
	if(!usr)
		usr = GLOB.lua_usr
	var/ret
	if(usr)
		ret = WrapAdminProcCall(GLOBAL_PROC, proc_name, arguments)
	else
		ret = HandleUserlessProcCall("lua", GLOBAL_PROC, proc_name, arguments)
	return ret
// MONKESTATION EDIT END

/proc/wrap_lua_print(state_id, list/arguments)
	SHOULD_NOT_SLEEP(TRUE)
	var/datum/lua_state/target_state
	for(var/datum/lua_state/state as anything in SSlua.states)
		if(state.internal_id == state_id)
			target_state = state
			break
	if(!target_state)
		return
	var/print_message = jointext(arguments, "\t")
	var/result = list("status" = "print", "message" = print_message)
	INVOKE_ASYNC(target_state, TYPE_PROC_REF(/datum/lua_state, log_result), result, TRUE)
	log_lua("[target_state]: [print_message]")
#endif
