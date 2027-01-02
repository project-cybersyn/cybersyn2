local Order = _G.cs2.Order
local Inventory = _G.cs2.Inventory
local OrderStatus = require("__cybersyn2__.lib.types").OrderStatus

local function order(fields)
	local inventory = Inventory:new()
	inventory:set_base(fields.inv)
	local result = Order:new(inventory, 0, "primary", 0, "red")
	result.item_mode = "and"
	result.thresh_min_slots = 0
	result.thresh_min_fluid = 0
	result.thresh_depletion_fraction = 1
	result.max_item_slots = 40
	for key, value in pairs(fields) do
		if key ~= "inv" then result[key] = value end
	end
	return result
end

local function provider(contents)
	return order({ item_mode = "none", inv = contents, provides = contents })
end

local tests = {}

function tests.and_items_below_train_fullness_have_no_needs()
	local req = order({
		requests = { ["iron-plate"] = 1000 },
		thresh_in = { ["iron-plate"] = 1000 },
		thresh_min_slots = 20,
	})
	assert(req:compute_needs() == nil, "Unsatisfiable item needs were generated")
	req.thresh_min_slots = 10
	local needs = assert(req:compute_needs(), "Satisfiable needs were dropped")
	assert(needs.items["iron-plate"] == 1000)
	assert(provider({ ["iron-plate"] = 5000 }):satisfy_needs(nil, needs))
end

function tests.and_items_total_counts_toward_train_fullness()
	local req = order({
		requests = { ["iron-plate"] = 500, ["copper-plate"] = 500 },
		thresh_in = { ["iron-plate"] = 1, ["copper-plate"] = 1 },
		thresh_min_slots = 10,
	})
	local needs = assert(req:compute_needs(), "Combined deficit was ignored")
	assert(
		provider({ ["iron-plate"] = 500, ["copper-plate"] = 500 }):satisfy_needs(
			nil,
			needs
		)
	)
	req.thresh_min_slots = 11
	assert(req:compute_needs() == nil)
end

function tests.fluids_below_train_fullness_have_no_needs()
	local req = order({
		requested_fluids = { water = 10000 },
		thresh_in = { water = 1 },
		thresh_min_fluid = 25000,
	})
	assert(req:compute_needs() == nil, "Unsatisfiable fluid needs were generated")
	req.thresh_min_fluid = 10000
	local needs = assert(req:compute_needs())
	assert(provider({ water = 50000 }):satisfy_needs(nil, needs))
end

function tests.unsatisfiable_fluids_do_not_block_satisfiable_items()
	local req = order({
		requests = { ["iron-plate"] = 2000 },
		requested_fluids = { water = 10000 },
		thresh_in = { ["iron-plate"] = 1, water = 1 },
		thresh_min_slots = 20,
		thresh_min_fluid = 25000,
	})
	local needs = assert(req:compute_needs())
	assert(needs.items["iron-plate"] == 2000)
	assert(needs.fluids == nil, "Unsatisfiable fluid needs were kept")
end

function tests.all_items_below_train_fullness_have_no_needs()
	local req = order({
		item_mode = "all",
		request_stacks = 10,
		thresh_depletion_fraction = 0,
		thresh_min_slots = 20,
	})
	assert(req:compute_needs() == nil, "Unsatisfiable ALL needs were generated")
	req.thresh_min_slots = 10
	assert(req:compute_needs().all_stacks == 10)
end

function tests.or_items_below_train_fullness_have_no_needs()
	local req = order({
		item_mode = "or",
		requests = { ["iron-plate"] = 1 },
		request_stacks = 10,
		thresh_depletion_fraction = 0,
		thresh_min_slots = 20,
	})
	assert(req:compute_needs() == nil, "Unsatisfiable OR needs were generated")
	req.thresh_min_slots = 10
	assert(req:compute_needs().or_stacks == 10)
end

function tests.or_fluids_request_remaining_quantity_from_mask()
	local mask = { water = true, steam = true }
	local req = order({
		requested_fluids = { water = 1, steam = 1 },
		or_fluid_qty = 10000,
		or_fluid_mask = mask,
		inv = { water = 2000, ["iron-plate"] = 5000 },
		thresh_depletion_fraction = 0.5,
		thresh_min_fluid = 1000,
		max_fluid_capacity = 50000,
	})
	local needs = assert(req:compute_needs())
	assert(needs.fluids == nil)
	assert(needs.or_fluid_qty == 8000)
	assert(needs.or_fluid_mask == mask)
	local satisfaction = assert(
		provider({ water = 9000, steam = 10000, ["crude-oil"] = 5000 }):satisfy_needs(
			nil,
			needs
		)
	)
	assert(satisfaction.total_fluid == 8000)
	local first_fluid = next(satisfaction.fluids)
	assert(first_fluid and not next(satisfaction.fluids, first_fluid))
	assert(satisfaction.fluids.water == 8000 or satisfaction.fluids.steam == 8000)
	assert(not satisfaction.fluids["crude-oil"])
end

function tests.or_fluids_do_not_combine_alternatives_to_meet_fullness()
	local req = order({
		requested_fluids = { water = 1, steam = 1 },
		or_fluid_qty = 10000,
		or_fluid_mask = { water = true, steam = true },
		thresh_depletion_fraction = 0,
		thresh_min_fluid = 6000,
		max_fluid_capacity = 50000,
	})
	local needs = assert(req:compute_needs())
	assert(not provider({ water = 5000, steam = 5000 }):satisfy_needs(nil, needs))
end

function tests.read_turns_negative_all_fluids_into_or_mask()
	local surface = game.surfaces[1]
	local stop_entity = assert(surface.create_entity({
		name = "train-stop",
		position = { 0, 0 },
		force = "player",
	}))
	local comb_entity = assert(surface.create_entity({
		name = "cybersyn2-combinator",
		position = { 4, 0 },
		force = "player",
	}))
	local stop = _G.cs2.TrainStop.new(stop_entity)
	stop.allowed_min_fluid_capacity = 50000
	stop.allowed_min_item_slot_capacity = 40
	stop.is_consumer = true
	stop.is_producer = false
	stop.auto_threshold_fraction = 1
	stop.train_fullness_fraction = 0
	local comb = _G.cs2.Combinator:new({
		id = -1,
		status = "real",
		entity = comb_entity,
	})
	comb.mode = "inventory"
	comb.tag_cache = {}
	comb.red_inputs = {
		water = -1,
		steam = -1,
		["cybersyn2-all-fluids"] = -10000,
	}
	local req = Order:new(Inventory:new(), stop.id, "primary", comb.id, "red")
	assert(req:read(nil, true))
	assert(req.or_fluid_qty == 10000)
	assert(req.or_fluid_mask.water and req.or_fluid_mask.steam)
	assert(req.item_mode == "and")
	comb:destroy_state()
	stop_entity.destroy()
	comb_entity.destroy()
end

function tests.or_fluids_respect_depletion_and_fullness_thresholds()
	local req = order({
		requested_fluids = { water = 1, steam = 1 },
		or_fluid_qty = 10000,
		or_fluid_mask = { water = true, steam = true },
		inv = { water = 6000 },
		thresh_depletion_fraction = 0.5,
		thresh_min_fluid = 3000,
		max_fluid_capacity = 50000,
	})
	assert(req:compute_needs() == nil)
	req.thresh_depletion_fraction = 0.3
	req.thresh_min_fluid = 4500
	assert(req:compute_needs() == nil)
	req.thresh_min_fluid = 3000
	local needs = assert(req:compute_needs())
	assert(needs.or_fluid_qty == 4000)
	assert(provider({ steam = 4000 }):satisfy_needs(nil, needs))
end

local function route_with_capacity(settings)
	local requester = order({})
	requester.inventory.last_consumed_tick = {}
	requester.mark_needs_as_stale = function() end
	local node = {
		id = 1,
		reserved_slots = settings.reserved_slots,
		reserved_capacity = settings.reserved_capacity,
		spillover = settings.spillover,
		is_valid = function() return true end,
		is_queue_full = function() return false end,
		has_max_deliveries = function() return false end,
	}
	local train = {
		id = 1,
		item_slot_capacity = 40,
		fluid_capacity = 25000,
		is_valid = function() return true end,
		has_fuel = function() return settings.fuel ~= false end,
		get_wagon_counts = function() return 1, 1 end,
	}
	local thread = {
		best_train = train,
		best_train_index = 1,
		trains = { train },
		avail_trains = { true },
		match = {
			requester = requester,
			provider = { round_to_stacks = settings.round, inventory = {} },
			requester_node = node,
			provider_node = node,
			needs = {},
			satisfaction = { items = settings.items, fluids = settings.fluids },
		},
		set_state = function(self, state) self.state = state end,
	}
	local delivery_class = _G.cs2.TrainDelivery
	local original_new = delivery_class.new
	local delivered_manifest
	delivery_class.new = function(_, _, _, _, _, manifest)
		delivered_manifest = manifest
		return {}
	end
	local ok, err = pcall(_G.cs2.LogisticsThread.route_train, thread)
	delivery_class.new = original_new
	assert(ok, err)
	assert(thread.state == "loop_matches")
	return requester.status, delivered_manifest
end

function tests.routing_reports_empty_manifests()
	local cases = {
		{ reserved_slots = 40, items = { ["iron-plate"] = 100 } },
		{ spillover = 4000, items = { ["iron-plate"] = 100 } },
		{ spillover = 3901, round = true, items = { ["iron-plate"] = 200 } },
		{ reserved_capacity = 25000, fluids = { water = 10000 } },
		{ round = true, items = { ["iron-plate"] = 50 } },
		{ reserved_slots = 39, round = true, items = { ["iron-plate"] = 50 } },
		{},
	}
	for _, case in ipairs(cases) do
		local actual, manifest = route_with_capacity(case)
		assert(actual == OrderStatus.empty_manifest and not manifest)
	end
end

function tests.routing_preserves_other_invalidations_and_mixed_deliveries()
	local actual, manifest = route_with_capacity({
		fuel = false,
		reserved_slots = 40,
		items = { ["iron-plate"] = 100 },
	})
	assert(actual == OrderStatus.invalidation and not manifest)

	actual, manifest = route_with_capacity({
		reserved_slots = 40,
		items = { ["iron-plate"] = 100 },
		fluids = { water = 10000 },
	})
	assert(actual == OrderStatus.delivery and manifest.water == 10000)

	actual, manifest = route_with_capacity({
		reserved_capacity = 25000,
		items = { ["iron-plate"] = 100 },
		fluids = { water = 10000 },
	})
	assert(actual == OrderStatus.delivery and manifest["iron-plate"] == 100)
end

local function deficits(req, providers)
	local stock = {}
	for _, prov in pairs(providers) do
		for key, qty in pairs(prov.provides) do
			stock[key] = stock[key] or { total = 0, offers = {} }
			stock[key].total = stock[key].total + qty
			table.insert(stock[key].offers, { order = prov, qty = qty })
		end
	end
	local vector = {}
	req:add_deficits(vector, stock)
	return vector
end

local function provider_on(node_id, mask, contents)
	local result = provider(contents)
	result.node_id = node_id
	result.networks = { ["signal-A"] = mask }
	return result
end

local function assert_counts(actual, expected)
	local message = "Expected "
		.. serpent.line(expected)
		.. ", got "
		.. serpent.line(actual)
	assert(table_size(actual) == table_size(expected), message)
	for key, count in pairs(expected) do
		assert(actual[key] == count, message)
	end
end

function tests.deficits_covered_by_providers_are_left_out()
	local req = order({
		requests = {
			["iron-plate"] = 100,
			["copper-plate"] = 100,
			stone = 100,
			coal = 100,
		},
		requested_fluids = { water = 1000, steam = 1000 },
		networks = { ["signal-A"] = 1 },
		inv = { ["iron-plate"] = 90, coal = 100 },
	})
	local all = {
		["iron-plate"] = 10,
		["copper-plate"] = 100,
		stone = 100,
		water = 1000,
		steam = 1000,
	}
	local vector = {}
	req:add_deficits(vector)
	assert_counts(vector, all)
	assert_counts(deficits(req, {}), all)
	assert_counts(
		deficits(req, {
			provider_on(1, 1, { ["iron-plate"] = 10, stone = 60, water = 1000 }),
			provider_on(2, 1, { ["copper-plate"] = 99, stone = 40, steam = 999 }),
		}),
		{ ["copper-plate"] = 100, steam = 1000 }
	)
end

function tests.deficits_ignore_stock_that_cannot_be_sent()
	local req = order({
		requests = { ["iron-plate"] = 100 },
		networks = { ["signal-A"] = 1 },
	})
	local missing = { ["iron-plate"] = 100 }
	-- Other network
	local prov = provider_on(1, 2, { ["iron-plate"] = 100 })
	assert_counts(deficits(req, { prov }), missing)
	prov.networks = { ["signal-A"] = 3 }
	assert_counts(deficits(req, { prov }), {})
	-- Same station
	prov.node_id = req.node_id
	assert_counts(deficits(req, { prov }), missing)
end

function tests.deficits_count_shared_provider_stock_once()
	local req = order({
		requests = { ["iron-plate"] = 100 },
		networks = { ["signal-A"] = 1 },
	})
	local primary = provider_on(1, 1, { ["iron-plate"] = 60 })
	local secondary = provider_on(1, 1, { ["iron-plate"] = 60 })
	assert_counts(deficits(req, { primary, secondary }), {})
	secondary.inventory = primary.inventory
	assert_counts(
		deficits(req, { primary, secondary }),
		{ ["iron-plate"] = 100 }
	)
end

function tests.deficits_consider_quality_spread()
	local req = order({
		requests = { ["iron-plate"] = 100 },
		networks = { ["signal-A"] = 1 },
	})
	local prov = provider_on(
		1,
		1,
		{ ["iron-plate"] = 50, ["iron-plate|uncommon"] = 50 }
	)
	assert_counts(deficits(req, { prov }), { ["iron-plate"] = 100 })
	req.quality_spread = { normal = true, uncommon = true }
	assert_counts(deficits(req, { prov }), {})
end

function tests.deficits_count_own_stock_of_accepted_qualities_only()
	local req = order({
		requests = { ["iron-plate"] = 100 },
		networks = { ["signal-A"] = 1 },
		inv = { ["iron-plate"] = 90, ["iron-plate|uncommon"] = 60 },
		quality_spread = { uncommon = true, rare = true },
	})
	assert_counts(deficits(req, {}), { ["iron-plate"] = 40 })
	local prov = provider_on(1, 1, { ["iron-plate|rare"] = 39 })
	assert_counts(deficits(req, { prov }), { ["iron-plate"] = 40 })
	prov = provider_on(1, 1, { ["iron-plate|rare"] = 40 })
	assert_counts(deficits(req, { prov }), {})
	req.inventory:set_base({ ["iron-plate|uncommon"] = 100 })
	assert_counts(deficits(req, {}), {})
end

function tests.deficits_of_or_requests_ignore_providers()
	local req = order({
		item_mode = "or",
		requests = { ["iron-plate"] = 1, ["copper-plate"] = 1 },
		request_stacks = 10,
		requested_fluids = { water = 1 },
		networks = { ["signal-A"] = 1 },
	})
	local prov = provider_on(1, 1, { ["iron-plate"] = 100, water = 100 })
	assert_counts(
		deficits(req, { prov }),
		{ ["iron-plate"] = 1, ["copper-plate"] = 1 }
	)
	req.or_fluid_qty = 1000
	assert_counts(
		deficits(req, { prov }),
		{ ["iron-plate"] = 1, ["copper-plate"] = 1, water = 1 }
	)
end

return tests
