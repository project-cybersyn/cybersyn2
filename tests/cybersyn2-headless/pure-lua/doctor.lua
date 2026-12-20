local mod_root = assert(arg[1], "Pass the path to the Cybersyn 2 mod directory")

local function fixture(independent)
	local function noop() end
	local function copy(t)
		local result = {}
		for key, count in pairs(t) do
			result[key] = count
		end
		return result
	end
	local state = {
		children = {},
		registered = {},
		red = { copper = 768 },
		green = { iron = -20 },
		arms = 0,
		creates = 0,
		next_unit = 100,
	}
	local function entity(type, name)
		state.next_unit = state.next_unit + 1
		local connectors = {}
		local e = {
			valid = true,
			type = type,
			name = name,
			unit_number = state.next_unit,
			position = { x = 1, y = 2 },
			surface = { name = "nauvis" },
			disabled_by_script = false,
		}
		e.get_wire_connector = function(id, create)
			if not connectors[id] and create then
				local connections = {}
				local connector = {}
				connector.is_connected_to = function(other)
					return connections[other] == true
				end
				connector.connect_to = function(other)
					connections[other] = true
					return true
				end
				connector.disconnect_all = function()
					for other in pairs(connections) do
						connections[other] = nil
					end
				end
				connectors[id] = connector
			end
			return connectors[id]
		end
		return e
	end
	local function connect(a, a_wire, b, b_wire)
		a.get_wire_connector(a_wire, true)
			.connect_to(b.get_wire_connector(b_wire, true), false, 1)
	end
	local parent = entity("decider-combinator", "cybersyn2-combinator")
	parent.get_signals = function(red, green)
		if green then
			local counts = copy(state.red)
			for key, count in pairs(state.green) do
				counts[key] = (counts[key] or 0) + count
			end
			return counts
		end
		return copy(red == 1 and state.red or state.green)
	end
	local triggers = {}
	triggers.arm_trigger = function(id, armed)
		state.arms = state.arms + 1
		local mine = state.registered[id]
		if not mine then return false end
		mine.disabled_by_script = not armed
		return true
	end
	triggers.destroy_circuit_change_detector = function()
		for _, child in pairs(state.children) do
			state.registered[child.entity.unit_number] = nil
		end
		state.children = {}
	end
	triggers.create_custom_circuit_change_detector = function()
		state.creates = state.creates + 1
		if state.fail_create then return nil end
		local mine = entity("land-mine", "cybersyn2-circuit-trigger")
		local red = entity("decider-combinator", "red-latch")
		local green = entity("decider-combinator", "green-latch")
		state.children = {
			_trigger = { entity = mine },
			_red_latch = { entity = red },
			_green_latch = { entity = green },
		}
		state.registered[mine.unit_number] = mine
		connect(parent, 1, red, 1)
		connect(parent, 2, green, 2)
		connect(red, 4, red, 2)
		connect(green, 3, green, 1)
		connect(red, 3, mine, 5)
		connect(green, 4, mine, 6)
		return mine.unit_number, mine
	end
	local node = { id = 1, current_revision = 1, last_polled_revision = 0 }
	function node:is_dirty()
		return self.current_revision ~= self.last_polled_revision
	end
	function node:mark_dirty() self.current_revision = self.current_revision + 1 end
	local cs2 = { lib = {} }
	local env = setmetatable({
		cs2 = cs2,
		storage = {
			combinators = {},
			nodes = { node },
			stop_id_to_node_id = {},
		},
		game = { tick = 100, print = noop },
		defines = {
			wire_connector_id = {
				combinator_input_red = 1,
				combinator_input_green = 2,
				combinator_output_red = 3,
				combinator_output_green = 4,
				circuit_red = 5,
				circuit_green = 6,
			},
			wire_origin = { script = 1 },
			print_skip = { never = 1 },
			print_sound = { never = 1 },
		},
		log = noop,
	}, { __index = _G })
	env._G = env
	local modules = {
		["lib.core.table"] = { EMPTY = {} },
		["lib.core.event"] = { bind = noop },
		["lib.core.thread"] = { add_workload = noop },
		["lib.core.math.pos"] = {},
		["lib.core.strace"] = { debug = noop },
		["lib.signal"] = { signals_to_signal_counts = copy },
		["__0-things__.client.client"] = {
			combinators_v1 = {},
			parent_child_v1 = {
				get_child = function(_, key) return state.children[key] end,
			},
			triggers_v1 = triggers,
		},
	}
	env.require = function(name)
		if modules[name] then return modules[name] end
		local value = assert(
			loadfile(mod_root .. "\\" .. name:gsub("%.", "\\") .. ".lua", "t", env)
		)()
		modules[name] = value or true
		return modules[name]
	end
	env.require("scripts.combinator.base")
	cs2.combinator_modes.input = {
		is_input = true,
		independent_input_wires = independent ~= false,
	}
	local comb = cs2.Combinator:new({
		id = 42,
		status = "real",
		entity = parent,
	})
	comb.mode = "input"
	comb.node_id = node.id
	comb:hotwire()
	comb:wire_circuit_change_detector()
	comb:read_inputs(true)
	node.last_polled_revision = node.current_revision
	state.arms = 0
	state.creates = 0
	state.parent = parent
	state.comb = comb
	state.node = node
	state.env = env
	state.doctor = env.require("scripts.doctor")
	return state
end

local function message(report, key)
	for _, entry in ipairs(report) do
		if entry[1] == key then return entry end
	end
	error("Missing report message: " .. key)
end

local function clean(report)
	assert(message(report, "cybersyn2-doctor.summary")[5] == 0)
end

local tests = {}

function tests.migration_protects_cs2_mines_and_attached_legacy_mines_only()
	local f = fixture()
	local legacy = f.children._trigger.entity
	local red_latch = f.children._red_latch.entity
	local green_latch = f.children._green_latch.entity
	legacy.name = "things-land-mine-invisible"
	legacy.destructible = true
	red_latch.destructible = true
	green_latch.destructible = true
	local orphan = {
		name = "cybersyn2-circuit-trigger",
		type = "land-mine",
		destructible = true,
	}
	local player_mine = {
		name = "land-mine",
		type = "land-mine",
		destructible = true,
	}
	local other_legacy = {
		name = "things-land-mine-invisible",
		type = "land-mine",
		destructible = true,
	}
	local ghost = {
		name = "entity-ghost",
		type = "entity-ghost",
		ghost_name = "cybersyn2-circuit-trigger",
		destructible = true,
	}
	f.env.game.surfaces = {
		{
			find_entities_filtered = function(filter)
				local result = {}
				for _, entity in ipairs({ orphan, player_mine, other_legacy, ghost }) do
					if entity.name == filter.name and entity.type == filter.type then
						result[#result + 1] = entity
					end
				end
				return result
			end,
		},
	}
	local migration = assert(
		loadfile(
			mod_root .. "\\migrations\\0014-beta-indestructible-detector-mines.lua",
			"t",
			f.env
		)
	)
	migration()
	assert(not orphan.destructible and not legacy.destructible)
	assert(not red_latch.destructible and not green_latch.destructible)
	assert(player_mine.destructible and other_legacy.destructible)
	assert(ghost.destructible)
	legacy.destructible = true
	legacy.valid = false
	red_latch.destructible = true
	red_latch.type = "constant-combinator"
	green_latch.destructible = true
	green_latch.valid = false
	migration()
	assert(legacy.destructible)
	assert(red_latch.destructible and green_latch.destructible)
	f.children._trigger = nil
	f.children._red_latch = nil
	f.children._green_latch = nil
	migration()
end

function tests.combinator_diagnostics_collect_issues_and_skips_in_one_report()
	local f = fixture()
	f.red.copper = 13000
	f.env.storage.combinators[43] = { id = 43, mode = "input" }
	f.env.cs2.combinator_modes.output = { is_input = false }
	f.env.storage.combinators[44] = { id = 44, mode = "output" }
	local report = f.doctor.run()
	local summary = message(report, "cybersyn2-doctor.summary")
	assert(summary[2] == 1 and summary[3] == 1)
	assert(summary[4] == 1 and summary[5] == 1)
	assert(message(report, "cybersyn2-doctor.problem")[2] == 42)
	assert(message(report, "cybersyn2-doctor.skipped")[2] == 43)
	assert(f.comb.red_inputs.copper == 768 and f.arms == 0)
end

function tests.diagnosis_is_read_only_and_accepts_pending_changes()
	local f = fixture()
	clean(f.doctor.run())
	assert(f.arms == 0 and f.creates == 0)
	f.red.copper = 13000
	f.comb.inputs_dirty = true
	f.node:mark_dirty()
	clean(f.doctor.run())
	assert(f.comb.red_inputs.copper == 768 and f.arms == 0)
	f.node.last_polled_revision = f.node.current_revision
	assert(message(f.doctor.run(), "cybersyn2-doctor.summary")[4] > 0)
end

function tests.fix_refreshes_both_wires_and_invalidates_an_in_progress_poll()
	local f = fixture()
	f.red = { copper = 13000 }
	f.green = {}
	f.node:mark_dirty()
	local revision = f.node.current_revision
	assert(message(f.doctor.run(), "cybersyn2-doctor.summary")[4] == 2)
	clean(f.doctor.run(true))
	assert(f.comb.red_inputs.copper == 13000)
	assert(next(f.comb.green_inputs) == nil)
	assert(not f.comb.inputs_dirty and f.comb.last_read_tick == 100)
	assert(f.node.current_revision > revision)
	assert(f.creates == 0)
end

function tests.merged_inputs_are_compared_as_a_sum()
	local f = fixture(false)
	f.red.iron = 20
	assert(message(f.doctor.run(), "cybersyn2-doctor.summary")[4] == 1)
	clean(f.doctor.run(true))
	assert(f.comb.inputs.iron == 0 and f.comb.inputs.copper == 768)
end

function tests.missing_entities_and_each_wire_are_rebuilt()
	for _, key in ipairs({ "_trigger", "_red_latch", "_green_latch" }) do
		local f = fixture()
		f.children[key] = nil
		assert(message(f.doctor.run(), "cybersyn2-doctor.summary")[4] > 0)
		clean(f.doctor.run(true))
		assert(f.creates == 1)
		clean(f.doctor.run())
	end
	for _, wire in ipairs({
		{ "parent", 1 },
		{ "parent", 2 },
		{ "_red_latch", 4 },
		{ "_green_latch", 3 },
		{ "_red_latch", 3 },
		{ "_green_latch", 4 },
	}) do
		local f = fixture()
		local entity = wire[1] == "parent" and f.parent
			or f.children[wire[1]].entity
		entity.get_wire_connector(wire[2], false).disconnect_all()
		assert(message(f.doctor.run(), "cybersyn2-doctor.summary")[4] > 0)
		clean(f.doctor.run(true))
		assert(f.creates == 1)
	end
end

function tests.mine_state_and_trigger_id_are_repaired()
	local f = fixture()
	f.children._trigger.entity.disabled_by_script = true
	assert(message(f.doctor.run(), "cybersyn2-doctor.summary")[4] == 1)
	clean(f.doctor.run(true))
	assert(not f.children._trigger.entity.disabled_by_script)
	f.comb.trigger_id = -1
	clean(f.doctor.run(true))
	assert(f.comb.trigger_id == f.children._trigger.entity.unit_number)
	f.registered[f.comb.trigger_id] = nil
	clean(f.doctor.run(true))
	assert(f.creates == 2)
end

function tests.failed_repairs_are_reported_and_ghosts_are_skipped()
	local f = fixture()
	f.children._red_latch = nil
	f.fail_create = true
	local report = f.doctor.run(true)
	assert(message(report, "cybersyn2-doctor.summary")[5] > 0)
	message(report, "cybersyn2-doctor.remaining")
	assert(f.comb.red_inputs.copper == 768)
	f.comb.real_entity = nil
	assert(message(f.doctor.run(), "cybersyn2-doctor.summary")[3] == 1)
end

function tests.train_stop_priority_issues_are_fixed()
	local f = fixture()
	local stop = {
		valid = true,
		type = "train-stop",
		unit_number = 300,
		position = { x = 10, y = 20 },
		surface = { name = "nauvis" },
		train_stop_priority = 25,
	}
	local control = { set_priority = false }
	stop.get_or_create_control_behavior = function() return control end
	f.env.storage.nodes[2] = { id = 2, type = "stop", entity = stop }
	f.env.storage.stop_id_to_node_id[stop.unit_number] = 2
	local report = f.doctor.run()
	assert(message(report, "cybersyn2-doctor.hard-priority")[3] == 25)
	assert(message(report, "cybersyn2-doctor.train-stop-summary")[3] == 1)
	report = f.doctor.run(true)
	clean(report)
	assert(message(report, "cybersyn2-doctor.train-stop-summary")[4] == 0)
	assert(stop.train_stop_priority == 50 and not control.set_priority)

	control.set_priority = true
	stop.train_stop_priority = 80
	report = f.doctor.run()
	assert(message(report, "cybersyn2-doctor.circuit-priority"))
	for _, entry in ipairs(report) do
		assert(entry[1] ~= "cybersyn2-doctor.hard-priority")
	end
	report = f.doctor.run(true)
	clean(report)
	assert(message(report, "cybersyn2-doctor.train-stop-summary")[4] == 0)
	assert(stop.train_stop_priority == 50 and not control.set_priority)
end

function tests.command_rejects_unknown_arguments_without_running_repairs()
	local f = fixture()
	local command
	f.env.commands = {
		add_command = function(name, _, handler)
			if name == "cs2-doctor" then command = handler end
		end,
	}
	f.env.require("scripts.commands")
	command({ parameter = "fix extra" })
	assert(f.arms == 0 and f.creates == 0)
	f.red.copper = 13000
	command({ parameter = " fix " })
	assert(f.comb.red_inputs.copper == 13000)
end

return tests
