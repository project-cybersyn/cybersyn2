local signal_lib = require("lib.signal")
local tlib = require("lib.core.table")
---@diagnostic disable-next-line: unresolved-require
local things = require("__0-things__.client.client") --[[@as things.client]]
local cs2 = _G.cs2

---@type Cybersyn.Storage
storage = storage --[[@as Cybersyn.Storage]]

local lib = {}
local children = things.parent_child_v1
local triggers = things.triggers_v1
local wires = defines.wire_connector_id
local SCRIPT = defines.wire_origin.script
local EMPTY = tlib.EMPTY

---@param id Id
---@param key string
---@param type string
---@return LuaEntity?
local function get_detector_entity(id, key, type)
	local child = children.get_child(id, key)
	local entity = child and child.entity
	if entity and entity.valid and entity.type == type then return entity end
end

---@param a LuaEntity
---@param a_wire defines.wire_connector_id
---@param b LuaEntity
---@param b_wire defines.wire_connector_id
---@return boolean
local function connected(a, a_wire, b, b_wire)
	local a_connector = a.get_wire_connector(a_wire, false)
	local b_connector = b.get_wire_connector(b_wire, false)
	return a_connector ~= nil
		and b_connector ~= nil
		and a_connector.is_connected_to(b_connector, SCRIPT)
end

---@param combinator Cybersyn.Combinator
---@param mode Cybersyn.Combinator.ModeDefinition
---@return LocalisedString[] issues
---@return boolean rebuild
local function inspect_detector(combinator, mode)
	local issues = {}
	local rebuild = false
	local entity = combinator.real_entity --[[@as LuaEntity]]
	local mine = get_detector_entity(combinator.id, "_trigger", "land-mine")
	local red =
		get_detector_entity(combinator.id, "_red_latch", "decider-combinator")
	local green =
		get_detector_entity(combinator.id, "_green_latch", "decider-combinator")
	local function missing(key)
		issues[#issues + 1] = { "cybersyn2-doctor.missing-entity", key }
		rebuild = true
	end
	if not mine then missing("_trigger") end
	if not red then missing("_red_latch") end
	if not green then missing("_green_latch") end
	if mine then
		if
			mine.name ~= "cybersyn2-circuit-trigger"
			and mine.name ~= "things-land-mine-invisible"
		then
			issues[#issues + 1] = { "cybersyn2-doctor.wrong-mine", mine.name }
			rebuild = true
		end
		if combinator.trigger_id ~= mine.unit_number then
			issues[#issues + 1] = { "cybersyn2-doctor.wrong-trigger-id" }
			rebuild = true
		end
		-- Dirty inputs may legitimately be armed after a deferred read.
		if not combinator.inputs_dirty and mine.disabled_by_script then
			issues[#issues + 1] = { "cybersyn2-doctor.disarmed-clean" }
		end
	end
	local function check_wire(a, a_wire, b, b_wire, name)
		if a and b and not connected(a, a_wire, b, b_wire) then
			issues[#issues + 1] = { "cybersyn2-doctor.missing-wire", name }
			rebuild = true
		end
	end
	check_wire(
		entity,
		wires.combinator_input_red,
		entity,
		wires.combinator_output_red,
		"red input/output"
	)
	check_wire(
		entity,
		wires.combinator_input_green,
		entity,
		wires.combinator_output_green,
		"green input/output"
	)
	check_wire(
		entity,
		wires.combinator_input_red,
		red,
		wires.combinator_input_red,
		"red input/latch"
	)
	check_wire(
		entity,
		wires.combinator_input_green,
		green,
		wires.combinator_input_green,
		"green input/latch"
	)
	check_wire(
		red,
		wires.combinator_output_green,
		red,
		wires.combinator_input_green,
		"red latch feedback"
	)
	check_wire(
		green,
		wires.combinator_output_red,
		green,
		wires.combinator_input_red,
		"green latch feedback"
	)
	check_wire(
		red,
		wires.combinator_output_red,
		mine,
		wires.circuit_red,
		"red latch/mine"
	)
	check_wire(
		green,
		wires.combinator_output_green,
		mine,
		wires.circuit_green,
		"green latch/mine"
	)

	local node = combinator:get_node()
	local pending = combinator.inputs_dirty and (not node or node:is_dirty())
	local function check_inputs(cached, current, wire)
		cached = cached or EMPTY
		current = current or EMPTY
		local function mismatch(key)
			issues[#issues + 1] = {
				"cybersyn2-doctor.stale-input",
				wire,
				key,
				cached[key] or 0,
				current[key] or 0,
			}
		end
		if pending then return end
		for key, count in pairs(current) do
			if count ~= (cached[key] or 0) then mismatch(key) end
		end
		for key, count in pairs(cached) do
			if current[key] == nil and count ~= 0 then mismatch(key) end
		end
	end
	if mode.independent_input_wires then
		check_inputs(
			combinator.red_inputs,
			signal_lib.signals_to_signal_counts(
				entity.get_signals(wires.combinator_input_red) or EMPTY
			),
			"red"
		)
		check_inputs(
			combinator.green_inputs,
			signal_lib.signals_to_signal_counts(
				entity.get_signals(wires.combinator_input_green) or EMPTY
			),
			"green"
		)
	else
		check_inputs(
			combinator.inputs,
			signal_lib.signals_to_signal_counts(
				entity.get_signals(
					wires.combinator_input_red,
					wires.combinator_input_green
				) or EMPTY
			),
			"red + green"
		)
	end
	if combinator.inputs_dirty and node and not node:is_dirty() then
		issues[#issues + 1] = { "cybersyn2-doctor.clean-node" }
	end
	return issues, rebuild
end

---@param combinator Cybersyn.Combinator
local function rebuild_detector(combinator)
	triggers.destroy_circuit_change_detector(combinator.id, "")
	combinator.trigger_id = nil
	combinator:hotwire()
	combinator:wire_circuit_change_detector()
end

---@param combinator Cybersyn.Combinator
---@param mode Cybersyn.Combinator.ModeDefinition
---@param report LocalisedString[]
---@param fix boolean?
---@return integer found
---@return integer remaining
local function diagnose_circuit_detector(combinator, mode, report, fix)
	local entity = combinator.real_entity --[[@as LuaEntity]]
	local issues, rebuild = inspect_detector(combinator, mode)
	local found = #issues
	local location = string.format(
		"[gps=%g,%g,%s]",
		entity.position.x,
		entity.position.y,
		entity.surface.name
	)
	local function append_issues(messages, key)
		for _, message in ipairs(messages) do
			report[#report + 1] = {
				key,
				combinator.id,
				location,
				message,
			}
		end
	end
	append_issues(issues, "cybersyn2-doctor.problem")
	if fix then
		if rebuild then rebuild_detector(combinator) end
		if not triggers.arm_trigger(combinator.trigger_id, true) then
			-- A mine can exist without its Things trigger registration.
			if not rebuild then rebuild_detector(combinator) end
		end
		combinator:read_inputs(true)
		local node = combinator:get_node()
		if node then node:mark_dirty() end
		issues = inspect_detector(combinator, mode)
		if not triggers.arm_trigger(combinator.trigger_id, true) then
			issues[#issues + 1] = { "cybersyn2-doctor.arm-failed" }
		end
		append_issues(issues, "cybersyn2-doctor.remaining")
		if #issues == 0 and found > 0 then
			report[#report + 1] = {
				"cybersyn2-doctor.refreshed",
				combinator.id,
				location,
			}
		end
	end
	return found, #issues
end

---@param report LocalisedString[]
---@param fix boolean?
local function diagnose_combinators(report, fix)
	local checked, skipped, found, remaining = 0, 0, 0, 0
	for _, combinator in pairs(storage.combinators) do
		local mode = cs2.combinator_modes[combinator.mode or ""]
		if mode and mode.is_input then
			local entity = combinator.real_entity
			if not entity or not entity.valid then
				skipped = skipped + 1
				report[#report + 1] = {
					"cybersyn2-doctor.skipped",
					combinator.id,
				}
			else
				checked = checked + 1
				local combinator_found, combinator_remaining =
					diagnose_circuit_detector(combinator, mode, report, fix)
				found = found + combinator_found
				remaining = remaining + combinator_remaining
			end
		end
	end
	report[#report + 1] = {
		"cybersyn2-doctor.summary",
		checked,
		skipped,
		found,
		remaining,
	}
	if fix then
		report[#report + 1] = { "cybersyn2-doctor.combinator-fix-complete" }
	end
end

---@param report LocalisedString[]
---@param fix boolean?
local function diagnose_train_stop_priorities(report, fix)
	local checked, found, remaining = 0, 0, 0
	for _, node_id in pairs(storage.stop_id_to_node_id) do
		local node = storage.nodes[node_id]
		local entity = node and node.entity
		if entity and entity.valid and entity.type == "train-stop" then
			checked = checked + 1
			local control =
				entity.get_or_create_control_behavior() --[[@as LuaTrainStopControlBehavior]]
			local circuit_priority = control.set_priority
			local priority = entity.train_stop_priority
			local location = string.format(
				"[gps=%g,%g,%s]",
				entity.position.x,
				entity.position.y,
				entity.surface.name
			)
			local issue
			if circuit_priority then
				issue = { "cybersyn2-doctor.circuit-priority", location }
			elseif priority ~= 50 then
				issue = {
					"cybersyn2-doctor.hard-priority",
					location,
					priority,
				}
			end
			if issue then
				found = found + 1
				report[#report + 1] = issue
				if fix then
					if circuit_priority then control.set_priority = false end
					entity.train_stop_priority = 50
					if circuit_priority then
						report[#report + 1] = {
							"cybersyn2-doctor.priority-repaired",
							location,
						}
					end
				end
			end
			if control.set_priority or entity.train_stop_priority ~= 50 then
				remaining = remaining + 1
				if fix then
					report[#report + 1] = {
						"cybersyn2-doctor.priority-remaining",
						location,
					}
				end
			end
		end
	end
	report[#report + 1] = {
		"cybersyn2-doctor.train-stop-summary",
		checked,
		found,
		remaining,
	}
end

---@param fix boolean?
---@return LocalisedString[] report
function lib.run(fix)
	---@type LocalisedString[]
	local report = { { "cybersyn2-doctor.header" } }
	diagnose_combinators(report, fix)
	diagnose_train_stop_priorities(report, fix)
	if fix then report[#report + 1] = { "cybersyn2-doctor.fix-complete" } end
	report[#report + 1] = { "cybersyn2-doctor.footer" }
	return report
end

return lib
