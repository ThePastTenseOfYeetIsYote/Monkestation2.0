/datum/config_entry/str_list/lua_path
	protection = CONFIG_ENTRY_LOCKED | CONFIG_ENTRY_HIDDEN

/datum/config_entry/flag/auxtools_enabled
	protection = CONFIG_ENTRY_LOCKED | CONFIG_ENTRY_HIDDEN

// MONKESTATION ADDITION START
/// Seconds a Lua call may run before it fails with "execution limit reached". 0 = no limit.
/datum/config_entry/number/lua_execution_limit
	default = 0
	integer = FALSE
	min_val = 0
	protection = CONFIG_ENTRY_LOCKED
// MONKESTATION ADDITION END
