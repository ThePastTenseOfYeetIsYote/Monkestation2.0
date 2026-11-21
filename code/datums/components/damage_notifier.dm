/// Max call stack frames walked when looking for what caused a damage change
#define DAMAGE_NOTIFIER_MAX_FRAMES 30
/// Max changes kept per damage overview; the oldest are dropped past this
#define DAMAGE_OVERVIEW_MAX_ENTRIES 500
/// Delay that batches damage changes into one damage overview UI update
#define DAMAGE_OVERVIEW_UPDATE_DELAY (0.5 SECONDS)

/// Damage type -> list(short label, full name, colour) used by damage tracking chat reports and the DamageTracker UI.
/// Inline hex so labels are coloured in both chat themes.
GLOBAL_LIST_INIT(damage_tracker_types, list(
	BRUTE = list("BRU", "Brute", "#ff3333"),
	BURN = list("BUR", "Burn", "#ff9933"),
	TOX = list("TOX", "Toxin", "#00cc66"),
	OXY = list("OXY", "Oxygen", "#00cccc"),
	CLONE = list("CLO", "Clone", "#1c3ac4"),
	STAMINA = list("STA", "Stamina", "#e6c619"),
	BRAIN = list("BRA", "Brain", "#b85cff"),
	ORGAN_DAMAGE = list("ORG", "Organ", "#cc6699"),
))

/**
 * Damage Notifier Component
 *
 * Reports every damage and healing change on a tagged carbon to the admins that tagged it, one compact line per change:
 * direction, victim (follow link), signed amount, damage type, bodypart or organ, resulting health, the proc/object/user
 * that caused it and a LOG link. Full damage type names and the cause's object and type path are shown on hover.
 * Each watcher also gets a [/datum/damage_overview] recording every change, opened through the LOG link.
 *
 * Sources are the [/datum/admins] holders watching the parent. Added by [/datum/admins/proc/add_tagged_datum],
 * removed by [/datum/admins/proc/remove_tagged_datum]; the component deletes itself when the last watcher leaves.
 */
/datum/component/damage_notifier
	dupe_mode = COMPONENT_DUPE_SOURCES

	/// Watching [/datum/admins] -> their [/datum/damage_overview] of the parent
	var/list/overviews

	/// Damage pipeline procs skipped when walking the call stack for the cause of a damage change
	var/static/list/pipeline_procs = list(
		"_SendSignal" = TRUE,
		"on_damage_changed" = TRUE,
		"find_cause" = TRUE,
		"set_current" = TRUE,
		"adjust" = TRUE,
		"adjust_to" = TRUE,
		"revitalize" = TRUE,
		"set_brute_dam" = TRUE,
		"set_burn_dam" = TRUE,
		"set_initial_damage" = TRUE,
		"receive_damage" = TRUE,
		"heal_damage" = TRUE,
		"apply_organ_damage" = TRUE,
		"set_organ_damage" = TRUE,
		"adjustBruteLoss" = TRUE,
		"adjustFireLoss" = TRUE,
		"adjustToxLoss" = TRUE,
		"adjustOxyLoss" = TRUE,
		"adjustCloneLoss" = TRUE,
		"adjustOrganLoss" = TRUE,
		"setBruteLoss" = TRUE,
		"setFireLoss" = TRUE,
		"setToxLoss" = TRUE,
		"setOxyLoss" = TRUE,
		"setCloneLoss" = TRUE,
		"setOrganLoss" = TRUE,
		"apply_damage" = TRUE,
		"apply_damages" = TRUE,
		"take_overall_damage" = TRUE,
		"heal_overall_damage" = TRUE,
		"take_bodypart_damage" = TRUE,
		"heal_bodypart_damage" = TRUE,
		"heal_damage_type" = TRUE,
		"heal_ordered_damage" = TRUE,
	)

/datum/component/damage_notifier/Initialize()
	if(!iscarbon(parent))
		return COMPONENT_INCOMPATIBLE

/datum/component/damage_notifier/Destroy(force)
	QDEL_LIST_ASSOC_VAL(overviews)
	return ..()

/datum/component/damage_notifier/on_source_add(datum/admins/source)
	. = ..()
	LAZYSET(overviews, source, new /datum/damage_overview(parent))

/datum/component/damage_notifier/on_source_remove(datum/admins/source)
	var/datum/damage_overview/overview = LAZYACCESS(overviews, source)
	LAZYREMOVE(overviews, source)
	qdel(overview)
	return ..()

/datum/component/damage_notifier/RegisterWithParent()
	RegisterSignal(parent, COMSIG_LIVING_DAMAGE_CHANGED, PROC_REF(on_damage_changed))

/datum/component/damage_notifier/UnregisterFromParent()
	UnregisterSignal(parent, COMSIG_LIVING_DAMAGE_CHANGED)

/// Reports a damage or healing change on our parent to every watching admin
/datum/component/damage_notifier/proc/on_damage_changed(mob/living/carbon/source, damage_type, delta, atom/damaged_part)
	SIGNAL_HANDLER

	var/amount = round(abs(delta), DAMAGE_PRECISION)
	if(!amount)
		return

	// list(proc name, proc src) of the first proc outside the damage pipeline
	var/list/cause = find_cause()
	var/datum/cause_src = cause?[2]
	// Organs decaying inside a corpse every tick is noise, not damage anyone dealt
	if(cause?[1] == "on_death" && isorgan(cause_src))
		return

	var/health = source.calculate_health()
	var/part_status
	if(damage_type == BRAIN || damage_type == ORGAN_DAMAGE)
		var/obj/item/organ/organ = damaged_part
		part_status = "[round(organ.damage, DAMAGE_PRECISION)]/[organ.maxHealth]"
	else if(damage_type == STAMINA)
		part_status = "[round(source.stamina.current, DAMAGE_PRECISION)]/[source.stamina.maximum]"
	var/proc_label = cause ? "[cause[1]]()" : null
	var/datum/external_cause = cause_src != parent ? cause_src : null
	var/mob/user = (ismob(usr) && usr != parent) ? usr : null

	var/arrow = delta > 0 ? span_red("▼") : span_green("▲")
	var/signed_amount = delta > 0 ? span_red("-[amount]") : span_green("+[amount]")
	var/victim = "<a href='byond://?_src_=holder;[HrefToken(forceGlobal = TRUE)];adminplayerobservefollow=[REF(source)]'>[source]</a>"

	var/list/type_info = GLOB.damage_tracker_types[damage_type]
	var/type_label = type_info ? "<span style='color:[type_info[3]]' title='[type_info[2]]'>[type_info[1]]</span>" : "[damage_type]"

	var/part_label = ""
	if(damaged_part)
		part_label = " [span_grey("[damaged_part.name][part_status && damage_type != STAMINA ? " [part_status]" : ""]")]"

	var/status
	if(damage_type == STAMINA)
		status = "<b>[part_status]</b>"
	else
		status = "<b title='Health [health]/[source.maxHealth]'>[health]</b>"

	var/cause_text = ""
	if(external_cause)
		cause_text = " · <span class='grey tooltip_alt' title='[html_encode("[proc_label] of [external_cause] ([external_cause.type])")]'>[proc_label]</span>"
	else if(proc_label)
		cause_text = " · [span_grey(proc_label)]"
	if(user)
		cause_text += " · [key_name_admin(user)] [ADMIN_FLW(user)]"

	var/message = span_adminnotice("[arrow] [victim] [signed_amount] [type_label][part_label] → [status][cause_text] [ADMIN_DAMAGE_LOG(source)]")
	var/list/entry = list(
		"time" = gameTimestamp(),
		"type" = damage_type,
		"delta" = delta > 0 ? amount : -amount,
		"part" = damaged_part ? "[damaged_part.name]" : null,
		"part_status" = part_status,
		"health" = health,
		"proc" = proc_label,
		"cause" = external_cause ? "[external_cause]" : null,
		"cause_type" = external_cause ? "[external_cause.type]" : null,
		"user" = user ? key_name(user) : null,
	)
	for(var/datum/admins/watcher as anything in sources)
		watcher.receive_damage_report(message)
		var/datum/damage_overview/overview = LAZYACCESS(overviews, watcher)
		overview?.add_entry(entry)

/// Walks the call stack past the damage pipeline. Returns list(proc name, proc src) for the first proc outside it, or null
/datum/component/damage_notifier/proc/find_cause()
	var/frames = 0
	for(var/callee/frame = caller; frame && frames < DAMAGE_NOTIFIER_MAX_FRAMES; frame = frame.caller)
		frames++
		if(!frame.proc)
			continue
		var/proc_path = "[frame.proc.type]"
		var/proc_name = copytext(proc_path, findlasttext(proc_path, "/") + 1)
		if(pipeline_procs[proc_name])
			continue
		return list(proc_name, frame.src)
	return null

/**
 * One admin's record of a tracked carbon's damage changes since they last started a new overview.
 * Owned by the [/datum/component/damage_notifier] on the carbon and shown in the DamageTracker tgui.
 */
/datum/damage_overview
	/// The carbon whose damage is recorded
	var/mob/living/carbon/tracked
	/// world.time the overview started
	var/start_time
	/// Health when the overview started
	var/start_health
	/// Damage type -> amount when the overview started, see [/datum/damage_overview/proc/damage_snapshot]
	var/list/start_damage
	/// Changes since the start, oldest first, each the plain data list built by [/datum/component/damage_notifier/proc/on_damage_changed]
	var/list/entries
	/// Changes recorded since the start, including those dropped past [DAMAGE_OVERVIEW_MAX_ENTRIES]
	var/change_count
	/// Damage type -> list(taken, healed) since the start
	var/list/type_totals
	/// Cause label -> list(changes, taken, healed) since the start
	var/list/cause_totals
	/// Whether a batched UI update is pending
	var/update_queued = FALSE

/datum/damage_overview/New(mob/living/carbon/tracked)
	src.tracked = tracked
	reset()

/datum/damage_overview/Destroy()
	SStgui.close_uis(src)
	tracked = null
	return ..()

/// Starts a new overview from the tracked carbon's current state
/datum/damage_overview/proc/reset()
	start_time = world.time
	start_health = tracked.calculate_health()
	start_damage = damage_snapshot()
	entries = list()
	change_count = 0
	type_totals = list()
	cause_totals = list()

/// Returns damage type -> current amount of the tracked carbon, for the types that have a single total
/datum/damage_overview/proc/damage_snapshot()
	return list(
		BRUTE = round(tracked.getBruteLoss(), DAMAGE_PRECISION),
		BURN = round(tracked.getFireLoss(), DAMAGE_PRECISION),
		TOX = round(tracked.getToxLoss(), DAMAGE_PRECISION),
		OXY = round(tracked.getOxyLoss(), DAMAGE_PRECISION),
		CLONE = round(tracked.getCloneLoss(), DAMAGE_PRECISION),
		STAMINA = round(tracked.stamina.loss, DAMAGE_PRECISION),
		BRAIN = round(tracked.get_organ_loss(ORGAN_SLOT_BRAIN), DAMAGE_PRECISION),
	)

/// Records one damage change. delta > 0 is damage taken, delta < 0 is healing
/datum/damage_overview/proc/add_entry(list/entry)
	entries += list(entry)
	if(length(entries) > DAMAGE_OVERVIEW_MAX_ENTRIES)
		entries.Cut(1, 2)
	change_count++

	var/delta = entry["delta"]
	var/list/type_total = type_totals[entry["type"]]
	if(!type_total)
		type_total = list(0, 0)
		type_totals[entry["type"]] = type_total
	var/cause_label = "[entry["user"] || (entry["cause"] ? "[entry["cause"]] ([entry["cause_type"]])" : "Self")] · [entry["proc"] || "unknown"]"
	var/list/cause_total = cause_totals[cause_label]
	if(!cause_total)
		cause_total = list(0, 0, 0)
		cause_totals[cause_label] = cause_total
	cause_total[1]++
	if(delta > 0)
		type_total[1] += delta
		cause_total[2] += delta
	else
		type_total[2] -= delta
		cause_total[3] -= delta

	if(!update_queued && LAZYLEN(open_uis))
		update_queued = TRUE
		addtimer(CALLBACK(src, PROC_REF(push_update)), DAMAGE_OVERVIEW_UPDATE_DELAY)

/// Sends one batched update to open UIs
/datum/damage_overview/proc/push_update()
	update_queued = FALSE
	SStgui.update_uis(src)

/datum/damage_overview/ui_state(mob/user)
	return ADMIN_STATE(R_ADMIN)

/datum/damage_overview/ui_interact(mob/user, datum/tgui/ui)
	ui = SStgui.try_update_ui(user, src, ui)
	if(!ui)
		ui = new(user, src, "DamageTracker")
		// Pushed by add_entry when something changes instead of resending the whole log every tick
		ui.set_autoupdate(FALSE)
		ui.open()

/datum/damage_overview/ui_data(mob/user)
	var/list/data = list()
	data["name"] = "[tracked]"
	switch(tracked.stat)
		if(CONSCIOUS)
			data["stat"] = "Conscious"
		if(SOFT_CRIT)
			data["stat"] = "Soft crit"
		if(UNCONSCIOUS)
			data["stat"] = "Unconscious"
		if(HARD_CRIT)
			data["stat"] = "Hard crit"
		if(DEAD)
			data["stat"] = "Dead"
	data["health"] = tracked.calculate_health()
	data["max_health"] = tracked.maxHealth
	data["start_health"] = start_health
	data["started"] = gameTimestamp(wtime = start_time)
	data["duration"] = DisplayTimeText(world.time - start_time, 1)
	data["change_count"] = change_count

	var/list/now_damage = damage_snapshot()
	var/list/damage_rows = list()
	for(var/damage_type in GLOB.damage_tracker_types)
		var/list/type_info = GLOB.damage_tracker_types[damage_type]
		var/list/type_total = type_totals[damage_type]
		damage_rows += list(list(
			"type" = damage_type,
			"name" = type_info[2],
			"color" = type_info[3],
			"start" = start_damage[damage_type],
			"now" = now_damage[damage_type],
			"taken" = type_total ? round(type_total[1], DAMAGE_PRECISION) : 0,
			"healed" = type_total ? round(type_total[2], DAMAGE_PRECISION) : 0,
		))
	data["damage"] = damage_rows

	var/list/cause_rows = list()
	for(var/cause_label in cause_totals)
		var/list/cause_total = cause_totals[cause_label]
		cause_rows += list(list(
			"name" = cause_label,
			"changes" = cause_total[1],
			"taken" = round(cause_total[2], DAMAGE_PRECISION),
			"healed" = round(cause_total[3], DAMAGE_PRECISION),
		))
	data["causes"] = cause_rows

	data["entries"] = entries
	return data

/datum/damage_overview/ui_act(action, list/params, datum/tgui/ui, datum/ui_state/state)
	. = ..()
	if(.)
		return
	switch(action)
		if("new_overview")
			reset()
			return TRUE

#undef DAMAGE_NOTIFIER_MAX_FRAMES
#undef DAMAGE_OVERVIEW_MAX_ENTRIES
#undef DAMAGE_OVERVIEW_UPDATE_DELAY
