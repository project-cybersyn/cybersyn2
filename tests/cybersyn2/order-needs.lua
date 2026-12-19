local mod_root = assert(arg[1], "Pass the path to the Cybersyn 2 mod directory")

local STACK_SIZES = { iron = 100, copper = 100, water = 1 }

local function load_order()
	local function noop() end
	local function assign(dst, src)
		for k, v in pairs(src) do
			dst[k] = v
		end
		return dst
	end
	local cs2 = { mod_settings = { default_netmask = 1 } }
	local env = setmetatable({
		cs2 = cs2,
		game = { tick = 1000 },
		table_size = function(t)
			local n = 0
			for _ in pairs(t) do
				n = n + 1
			end
			return n
		end,
	}, { __index = _G })
	env._G = env

	local modules = {
		["lib.core.table"] = {
			EMPTY = {},
			EMPTY_STRICT = {},
			assign = assign,
			t_reduce = function(t, acc, fn)
				for k, v in pairs(t) do
					acc = fn(acc, k, v)
				end
				return acc
			end,
		},
		["lib.signal"] = {
			classify_key = function(key)
				if key == "water" or key == "steam" then
					return "cargo", "fluid"
				elseif key == "cybersyn2-all-fluids" then
					return "virtual", nil
				end
				return "virtual", nil
			end,
			key_to_stacksize = function(key) return STACK_SIZES[key] end,
			key_to_signal = function() return nil end,
			exploded_signal_to_key = function() return nil end,
		},
		["lib.core.thread"] = { add_workload = noop },
		["lib.core.strace"] = { trace = noop },
		["lib.types"] = {
			OrderStatus = { no_capacity = "no_capacity", fulfilled = "fulfilled" },
		},
	}
	env.require = function(name)
		if modules[name] ~= nil then return modules[name] end
		local path = mod_root .. "\\" .. name:gsub("%.", "\\") .. ".lua"
		local result = assert(loadfile(path, "t", env))()
		modules[name] = result or true
		return modules[name]
	end
	env.require("scripts.logistics.order")
	return cs2.Order, cs2
end

local Order, cs2 = load_order()

---@param fields table
local function order(fields)
	local inv = fields.inv or {}
	local o = {
		item_mode = "and",
		inventory = {
			inventory = inv,
			inflow = {},
			outflow = {},
			net = function() return inv end,
		},
		requests = {},
		requested_fluids = {},
		provides = {},
		thresh_in = {},
		thresh_min_slots = 0,
		thresh_min_fluid = 0,
		thresh_depletion_fraction = 1,
		max_item_slots = 40,
	}
	for k, v in pairs(fields) do
		o[k] = v
	end
	return setmetatable(o, Order)
end

local function provider(contents)
	return order({ item_mode = "none", inv = contents, provides = contents })
end

local tests = {}

function tests.and_items_below_train_fullness_have_no_needs()
	local req = order({
		requests = { iron = 1000 },
		thresh_in = { iron = 1000 },
		thresh_min_slots = 20,
	})
	assert(req:compute_needs() == nil, "Unsatisfiable item needs were generated")

	req.thresh_min_slots = 10
	local needs = assert(req:compute_needs(), "Satisfiable needs were dropped")
	assert(needs.items.iron == 1000)
	assert(provider({ iron = 5000 }):satisfy_needs(nil, needs))
end

function tests.and_items_total_counts_toward_train_fullness()
	local req = order({
		requests = { iron = 500, copper = 500 },
		thresh_in = { iron = 1, copper = 1 },
		thresh_min_slots = 10,
	})
	local needs = assert(req:compute_needs(), "Combined deficit was ignored")
	assert(provider({ iron = 500, copper = 500 }):satisfy_needs(nil, needs))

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
		requests = { iron = 2000 },
		requested_fluids = { water = 10000 },
		thresh_in = { iron = 1, water = 1 },
		thresh_min_slots = 20,
		thresh_min_fluid = 25000,
	})
	local needs = assert(req:compute_needs())
	assert(needs.items.iron == 2000)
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
		requests = { iron = 1 },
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
		item_mode = "and",
		requested_fluids = { water = 1, steam = 1 },
		or_fluid_qty = 10000,
		or_fluid_mask = mask,
		inv = { water = 2000, iron = 5000 },
		thresh_depletion_fraction = 0.5,
		thresh_min_fluid = 1000,
		max_fluid_capacity = 50000,
	})
	local needs = assert(req:compute_needs(), "Fluid OR needs were dropped")
	assert(needs.fluids == nil, "Fluid OR mask was treated as AND")
	assert(needs.or_fluid_qty == 8000, "Incorrect fluid OR deficit")
	assert(needs.or_fluid_mask == mask, "Fluid OR mask was not preserved")

	local satisfaction = assert(
		provider({ water = 9000, steam = 10000, oil = 5000 }):satisfy_needs(
			nil,
			needs
		),
		"Fluid OR request was not satisfied"
	)
	assert(satisfaction.total_fluid == 8000, "Incorrect fluid OR allocation")
	assert(
		(satisfaction.fluids.water == 8000)
			or (satisfaction.fluids.steam == 8000),
		"Fluid OR should choose one alternative fluid"
	)
	local first_fluid = next(satisfaction.fluids)
	assert(
		first_fluid and not next(satisfaction.fluids, first_fluid),
		"Fluid OR satisfaction must contain exactly one fluid"
	)
	assert(not satisfaction.fluids.oil, "Fluid outside the mask was provided")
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
	assert(
		not provider({ water = 5000, steam = 5000 }):satisfy_needs(nil, needs),
		"Fluid OR must not combine alternatives to reach train fullness"
	)
end

function tests.read_turns_negative_all_fluids_into_or_mask()
	local stop = {
		allowed_min_fluid_capacity = 50000,
		allowed_min_item_slot_capacity = 40,
		is_consumer = true,
		is_producer = false,
		auto_threshold_fraction = 1,
		train_fullness_fraction = 0,
		produce_single_item = false,
		fullness_when_providing = false,
		get_occupancy = function() return 0 end,
		is_dirty = function() return true end,
	}
	local comb = {
		mode = "inventory",
		red_inputs = {
			water = -1,
			steam = -1,
			["cybersyn2-all-fluids"] = -10000,
		},
		get_order_primary_network_matching_mode = function() return "or" end,
		get_order_primary_network = function() return nil end,
		get_order_primary_stacked_requests = function() return false end,
		get_order_primary_round_to_stacks = function() return false end,
		get_order_primary_reservation_type = function() return "all" end,
	}
	cs2.get_stop = function() return stop end
	cs2.get_combinator = function() return comb end

	local req = Order:new(
		{ inventory = {}, inflow = {}, outflow = {} },
		1,
		"primary",
		1,
		"red"
	)
	assert(req:read(nil, true), "Order was not read")
	assert(req.or_fluid_qty == 10000, "All Fluids target was not read")
	assert(req.or_fluid_mask.water and req.or_fluid_mask.steam)
	assert(req.item_mode == "and", "Fluid OR was changed into an item order")
end

function tests.or_fluids_respect_depletion_and_fullness_thresholds()
	local req = order({
		item_mode = "and",
		requested_fluids = { water = 1, steam = 1 },
		or_fluid_qty = 10000,
		or_fluid_mask = { water = true, steam = true },
		inv = { water = 6000 },
		thresh_depletion_fraction = 0.5,
		thresh_min_fluid = 3000,
		max_fluid_capacity = 50000,
	})
	assert(
		req:compute_needs() == nil,
		"Fluid OR needs below the depletion threshold were generated"
	)

	req.thresh_depletion_fraction = 0.3
	req.thresh_min_fluid = 4500
	assert(
		req:compute_needs() == nil,
		"Fluid OR needs below train fullness were generated"
	)

	req.thresh_min_fluid = 3000
	local needs = assert(req:compute_needs(), "Fluid OR needs were dropped")
	assert(needs.or_fluid_qty == 4000)
	assert(
		provider({ steam = 4000 }):satisfy_needs(nil, needs),
		"Fluid OR should accept an alternate masked fluid"
	)
end

local count = 0
for name, test in pairs(tests) do
	test()
	count = count + 1
	print("PASS " .. name)
end
print(count .. " tests passed")
