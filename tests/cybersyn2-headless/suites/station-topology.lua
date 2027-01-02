local cs2 = _G.cs2
local things = require("__0-things__.client.client")
local signal_lib = require("__cybersyn2__.lib.core.signal")
local cmt = require("__cybersyn2__.lib.core.cmt")

return function(events)
	local offset = 0
	local rebuilds = {}
	events.bind(
		"cs2.node_inventory_rebuilt",
		function(node) rebuilds[node.id] = (rebuilds[node.id] or 0) + 1 end
	)

	local function fixture(definitions, verify)
		local nodes = {}
		for _, definitions_for_node in ipairs(definitions) do
			offset = offset + 40
			local stop = assert(game.surfaces[1].create_entity({
				name = "train-stop",
				position = { offset, 0 },
				force = "player",
			}))
			local node = cs2.TrainStop.new(stop)
			local entities = {}
			for i in ipairs(definitions_for_node) do
				entities[i] = assert(game.surfaces[1].create_entity({
					name = "cybersyn2-combinator",
					position = { offset + 8 + i * 3, 0 },
					force = "player",
					raise_built = true,
				}))
			end
			nodes[#nodes + 1] = { node = node, entities = entities }
		end
		local attempts = 0
		local function ready()
			attempts = attempts + 1
			assert(attempts <= 30, "Combinators were not initialized")
			for _, entry in ipairs(nodes) do
				for _, entity in ipairs(entry.entities) do
					if not things.get_thing_id(entity) then return ready end
				end
			end
			for i, entry in ipairs(nodes) do
				entry.combinators = {}
				for j, entity in ipairs(entry.entities) do
					local comb = assert(cs2.get_combinator(things.get_thing_id(entity)))
					local config = definitions[i][j]
					if config.mode ~= comb.mode then comb:set_mode(config.mode) end
					if config.signal then
						comb:set_topology_signal({
							name = config.signal,
							type = "virtual",
						})
					end
					assert(entry.node:associate_combinator(comb))
					entry.combinators[j] = comb
				end
			end
			return verify(nodes)
		end
		return ready
	end

	local function topology(name)
		return cs2.get_or_create_topology_by_name(name).id
	end
	local function count(node) return rebuilds[node.id] or 0 end
	local tests = {}

	function tests.primary_wire_mod_setting_reloads_when_changed()
		local name = "cybersyn2-setting-default-primary-wire"
		local definition = prototypes.mod_setting[name]
		assert(definition.setting_type == "runtime-global")
		assert(definition.default_value == "red")
		assert(#definition.allowed_values == 2)
		assert(definition.allowed_values[1] == "red")
		assert(definition.allowed_values[2] == "green")
		assert(settings.global[name].value == "red")
		settings.global[name] = { value = "green" }
		return function()
			assert(cs2.mod_settings.default_primary_wire == "green")
			settings.global[name] = { value = "red" }
		end
	end

	function tests.new_combinators_snapshot_the_primary_wire_default()
		local name = "cybersyn2-setting-default-primary-wire"
		settings.global[name] = { value = "red" }
		return function()
			local red_tags = cs2.remote_api.initial_tags_callback()
			settings.global[name] = { value = "green" }
			return function()
				local green_tags = cs2.remote_api.initial_tags_callback()
				settings.global[name] = { value = "red" }
				assert((red_tags.primary_wire or "red") == "red")
				assert(green_tags.primary_wire == "green")
				assert(red_tags.mode == "station" and green_tags.order_flags == 3)
				assert(cs2.DEFAULT_COMBINATOR_SETTINGS.primary_wire == nil)
				assert(green_tags.primary_wire == "green")
				return fixture(
					{ { { mode = "station" }, { mode = "station" } } },
					function(f)
						local existing, copied = f[1].combinators[1], f[1].combinators[2]
						existing.tag_cache = {}
						assert(existing:get_primary_wire() == "red")
						copied.tag_cache =
							cs2.remote_api.migrate_tags_callback({ primary_wire = "red" })
						assert(copied:get_primary_wire() == "red")
					end
				)
			end
		end
	end

	function tests.leaving_station_mode_restores_default_topology()
		return fixture({
			{ { mode = "station", signal = "signal-A" } },
			{ { mode = "station", signal = "signal-A" } },
			{ { mode = "inventory", signal = "signal-B" } },
		}, function(f)
			local node, comb = f[1].node, f[1].combinators[1]
			assert(node.topology_id == topology("signal-A"))
			comb:set_mode("inventory")
			assert(node.topology_id == nil)
			assert(node:get_topology_id() == node.default_topology_id)
			local pasted, target = f[2].node, f[2].combinators[1]
			target.real_entity.copy_settings(f[3].combinators[1].real_entity, 1)
			local attempts = 0
			local function wait_for_paste()
				attempts = attempts + 1
				assert(attempts <= 30, "Inventory mode was not pasted")
				if target.mode ~= "inventory" then return wait_for_paste end
				assert(pasted.topology_id == nil)
			end
			return wait_for_paste
		end)
	end

	function tests.entering_station_mode_applies_its_topology()
		return fixture({
			{ { mode = "inventory", signal = "signal-A" } },
			{ { mode = "inventory", signal = "signal-A" } },
			{ { mode = "station", signal = "signal-B" } },
		}, function(f)
			local node, comb = f[1].node, f[1].combinators[1]
			comb:set_mode("station")
			assert(node.topology_id == topology("signal-A"))
			local pasted, target = f[2].node, f[2].combinators[1]
			target.real_entity.copy_settings(f[3].combinators[1].real_entity, 1)
			local attempts = 0
			local function wait_for_paste()
				attempts = attempts + 1
				assert(attempts <= 30, "Station mode was not pasted")
				if target.mode ~= "station" then return wait_for_paste end
				assert(pasted.topology_id == topology("signal-B"))
			end
			return wait_for_paste
		end)
	end

	function tests.remaining_station_topology_is_applied()
		return fixture({
			{
				{ mode = "station", signal = "signal-A" },
				{ mode = "station", signal = "signal-B" },
			},
		}, function(f)
			f[1].combinators[1]:set_mode("inventory")
			assert(f[1].node.topology_id == topology("signal-B"))
		end)
	end

	function tests.station_paste_applies_or_clears_topology()
		return fixture({
			{ { mode = "station", signal = "signal-A" } },
			{ { mode = "station", signal = "signal-B" } },
			{ { mode = "station" } },
		}, function(f)
			local node = f[1].node
			local target = f[1].combinators[1].real_entity
			target.copy_settings(f[2].combinators[1].real_entity, 1)
			local attempts = 0
			local function wait_for_copy()
				attempts = attempts + 1
				assert(attempts <= 30, "Pasted topology was not applied")
				if node.topology_id ~= topology("signal-B") then
					return wait_for_copy
				end
				target.copy_settings(f[3].combinators[1].real_entity, 1)
				attempts = 0
				local function wait_for_clear()
					attempts = attempts + 1
					assert(attempts <= 30, "Pasted topology was not cleared")
					if node.topology_id ~= nil then return wait_for_clear end
				end
				return wait_for_clear
			end
			return wait_for_copy
		end)
	end

	function tests.reassociation_recomputes_both_stops()
		return fixture({
			{
				{ mode = "station", signal = "signal-A" },
				{ mode = "station", signal = "signal-B" },
			},
			{},
		}, function(f)
			local from, to = f[1].node, f[2].node
			local before_from, before_to = count(from), count(to)
			assert(to:associate_combinator(f[1].combinators[1]))
			assert(from.topology_id == topology("signal-B"))
			assert(to.topology_id == topology("signal-A"))
			assert(count(from) == before_from + 1 and count(to) == before_to + 1)
		end)
	end

	function tests.only_structural_changes_rebuild_orders()
		return fixture({
			{ { mode = "station" } },
			{ { mode = "inventory" } },
		}, function(f)
			local node, comb = f[1].node, f[1].combinators[1]
			local before = count(node)
			comb:set_topology_signal({ name = "signal-A", type = "virtual" })
			assert(node.topology_id == topology("signal-A"))
			assert(count(node) == before)
			comb:set_primary_wire("green")
			comb:set_shared_inventory_independent_orders(true)
			assert(count(node) == before + 2)
			local other, other_comb = f[2].node, f[2].combinators[1]
			before = count(other)
			other_comb:set_primary_wire("green")
			assert(count(other) == before)
		end)
	end

	function tests.station_updates_are_synchronous()
		return fixture(
			{ { { mode = "station", signal = "signal-A" } } },
			function(f)
				local node, comb = f[1].node, f[1].combinators[1]
				local before = count(node)
				comb:set_mode("inventory")
				assert(count(node) > before and node.topology_id == nil)
			end
		)
	end

	function tests.reserved_slot_signal_changes_reach_station_polling()
		return fixture({ { { mode = "station" } } }, function(f)
			local node, comb = f[1].node, f[1].combinators[1]
			local source = assert(game.surfaces[1].create_entity({
				name = "constant-combinator",
				position = { offset + 15, 0 },
				force = "player",
			}))
			local wire = defines.wire_connector_id.circuit_red
			assert(
				source.get_wire_connector(wire, true).connect_to(
					comb.real_entity.get_wire_connector(
						defines.wire_connector_id.combinator_input_red,
						true
					),
					false
				)
			)
			comb:set_primary_wire("red")
			comb:set_signal_reserved_slots({ type = "virtual", name = "signal-A" })
			local behavior = source.get_or_create_control_behavior()
			local values = { 1, 40, 3, 0 }
			local index = 0
			local attempts = 0
			local function set_next()
				index = index + 1
				if not values[index] then return end
				local value = values[index]
				assert(
					signal_lib.apply_simple_cccb(
						behavior,
						{ { type = "virtual", name = "signal-A" } },
						{ value }
					)
				)
				attempts = 0
				local function wait_for_change()
					attempts = attempts + 1
					assert(attempts <= 30, "Circuit change detector did not fire")
					if not comb.inputs_dirty or not node:is_dirty() then
						return wait_for_change
					end
					if
						not cs2.LogisticsThread.poll_train_stop_station_comb(
							{ node_is_dirty = 1 },
							nil,
							node
						)
					then
						return wait_for_change
					end
					assert(node.reserved_slots == value, "Incorrect reserved slot value")
					node:mark_clean()
					return set_next()
				end
				return wait_for_change
			end
			comb:read_inputs(true)
			node:mark_clean()
			return set_next()
		end)
	end

	function tests.provider_stock_ignores_loop_reservations_but_not_deliveries()
		return fixture({ { { mode = "station" } } }, function(nodes)
			local node = nodes[1].node
			local top = cs2.get_or_create_topology_by_name("provider-stock")
			node.topology_id = top.id
			node.is_producer = true
			local inventory = node:get_inventory()
			inventory.inventory = { ["iron-plate"] = 1000 }
			local order = cs2.Order:new(inventory, node.id, "primary", 0, "red")
			order.provides = { ["iron-plate"] = 400 }
			inventory.orders = { order }
			local function get_qty()
				local cargo = cs2.get_provider_stock(top.id)["iron-plate"]
				return cargo and cargo.total or 0
			end

			assert(get_qty() == 400)
			inventory:add_single_item_outflow("iron-plate", 150)
			assert(get_qty() == 250)

			local thread = assert(cmt.get(top.thread_id))
			thread.requester = { reservation_type = "all" }
			thread:reserve_provider_needs(order, { items = { ["iron-plate"] = 900 } })
			assert(inventory.outflow["iron-plate"] == 400)
			assert(get_qty() == 250)
			thread:release_reservations(1)
			assert(inventory.outflow["iron-plate"] == 150)
			assert(get_qty() == 250)

			node.is_producer = false
			assert(get_qty() == 0)
		end)
	end

	return tests
end
