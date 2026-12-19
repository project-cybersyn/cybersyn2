local Order = _G.cs2.Order
local Inventory = _G.cs2.Inventory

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

return tests
