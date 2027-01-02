---@diagnostic disable: different-requires

local class = require("lib.core.class").class
local tlib = require("lib.core.table")
local siglib = require("lib.signal")
local thread_lib = require("lib.core.thread")
local strace = require("lib.core.strace")
local OrderStatus = require("lib.types").OrderStatus
local cs2 = _G.cs2

local assign = tlib.assign
local EMPTY = tlib.EMPTY_STRICT
local mod_settings = _G.cs2.mod_settings
local pairs = _G.pairs
local next = _G.next
local classify_key = siglib.classify_key
local key_is_fluid = siglib.key_is_fluid
local key_to_signal = siglib.key_to_signal
local exploded_signal_to_key = siglib.exploded_signal_to_key
local abs = math.abs
local add_workload = thread_lib.add_workload
local table_size = _G.table_size
local key_to_stacksize = siglib.key_to_stacksize
local INF = math.huge
local min = math.min
local max = math.max
local ceil = math.ceil
local floor = math.floor
local network_match_and = cs2.network_match_and
local network_match_or = cs2.network_match_or
local trace = strace.trace

---@param item SignalKey
---@param qty uint
---@return uint
local function round_item_to_stack(item, qty)
	local stack_size = key_to_stacksize(item) or 1
	return floor(qty / stack_size) * stack_size
end

---@param item SignalKey
---@param species "fluid"|"item"|nil
---@param stack_size uint?
---@param request_qty uint
---@param frac number
---@param amfc uint?
---@param amisc uint?
---@return uint?
local function compute_depletion_threshold(
	request_qty,
	frac,
	item,
	species,
	stack_size,
	amfc,
	amisc
)
	local thresh = request_qty * frac
	if species == "fluid" then
		if not amfc then return nil end
		return min(ceil(thresh), amfc)
	elseif species == "item" then
		if not amisc then return nil end
		local max_thresh = amisc * (stack_size or 1)
		return min(ceil(thresh), max_thresh)
	else
		-- TODO: error log here
		return nil
	end
end

---@class (partial) Cybersyn.Order
local Order = class("Order")
cs2.Order = Order

---@param inventory Cybersyn.Inventory
---@param node_id Id
---@param arity "primary" | "secondary"
---@param combinator_id Id
---@param combinator_input "red" | "green"
---@return Cybersyn.Order
function Order:new(inventory, node_id, arity, combinator_id, combinator_input)
	local obj = {
		inventory = inventory,
		node_id = node_id,
		combinator_id = combinator_id,
		combinator_input = combinator_input,
		arity = arity, -- "primary" | "secondary"
		item_mode = "none",
		requests = {},
		requested_fluids = {},
		provides = {},
		thresh_explicit = {},
		thresh_depletion = {},
		thresh_in = {},
		networks = {},
		last_fulfilled_tick = game.tick,
		priority = 0,
		busy_value = 0,
		network_matching_mode = "or",
		stacked_requests = false,
		unread = true,
	}
	setmetatable(obj, self)
	return obj --[[@as Cybersyn.Order]]
end

---@param status Cybersyn.OrderStatus
---@param info? table?
function Order:set_status(status, info)
	self.status = status
	self.status_info = info
	self.status_tick = game.tick
end

function Order:clear_prov_req()
	if next(self.provides) then self.provides = {} end
	if next(self.requests) then self.requests = {} end
	if next(self.requested_fluids) then self.requested_fluids = {} end
end

---Read the value of this order from its known combinator
---@param workload Core.Thread.Workload|nil If given, the workload of this operation will be added to the counter.
---@param force boolean? If true, the order will be read even if the stop is not dirty. If false or nil, the order will only be read if the stop is dirty or the order is unread.
---@return boolean updated `true` if the order was updated
function Order:read(workload, force)
	add_workload(workload, 1)

	-- Early order read: done even if stop is not dirty
	local stop = cs2.get_stop(self.node_id, true)
	if not stop then
		self:clear_prov_req()
		return false
	end
	local comb = cs2.get_combinator(self.combinator_id, true)
	if not comb then
		self:clear_prov_req()
		return false
	end
	local inventory = self.inventory
	if not inventory then
		self:clear_prov_req()
		return false
	end
	-- This can change in realtime so we get it before is_dirty check.
	self.busy_value = stop:get_occupancy()
	add_workload(workload, 1)

	-- Elide order reading for clean stops, unless this order has never been read.
	if (not force) and not self.unread and (not stop:is_dirty()) then
		return false
	end

	-- Early clear provides/reqs
	self:clear_prov_req()

	local inputs = self.combinator_input == "green" and comb.green_inputs
		or comb.red_inputs
	local arity = self.arity
	local stop_amfc = stop.allowed_min_fluid_capacity
	local stop_amisc = stop.allowed_min_item_slot_capacity

	if (stop_amfc or 0) == 0 and (stop_amisc or 0) == 0 then
		-- No capacity, record a failure note
		self:set_status(OrderStatus.no_capacity)
	elseif self.status == OrderStatus.no_capacity then
		-- Capacity restored, clear failure note
		self:set_status(OrderStatus.unknown)
	end

	-- Opts
	---@type "and" | "or"
	local network_matching_mode
	---@type string
	local network
	---@type boolean
	local stacked_requests
	---@type boolean
	local round_to_stacks
	---@type nil|"all"|"scaled"|"dump"|"none"
	local reservation_type

	if arity == "primary" then
		network_matching_mode = comb:get_order_primary_network_matching_mode()
		network = comb:get_order_primary_network()
		stacked_requests = comb:get_order_primary_stacked_requests()
		round_to_stacks = comb:get_order_primary_round_to_stacks()
		reservation_type = comb:get_order_primary_reservation_type()
	else
		network_matching_mode = comb:get_order_secondary_network_matching_mode()
		network = comb:get_order_secondary_network()
		stacked_requests = comb:get_order_secondary_stacked_requests()
		round_to_stacks = comb:get_order_secondary_round_to_stacks()
		reservation_type = comb:get_order_secondary_reservation_type()
	end
	local is_each = network == "signal-each"

	-- Direct config options
	self.network_matching_mode = network_matching_mode
	self.stacked_requests = stacked_requests
	self.round_to_stacks = round_to_stacks
	self.reservation_type = reservation_type
	self.priority = stop.priority or 0
	self.max_item_slots = stop_amisc or 0
	self.max_fluid_capacity = stop_amfc or 0
	self.thresh_depletion_fraction = stop.auto_threshold_fraction
	self.thresh_fullness_fraction = stop.train_fullness_fraction
	self.provide_single_item = stop.produce_single_item
	self.fullness_when_providing = stop.fullness_when_providing
	local depletion_fraction = self.thresh_depletion_fraction or 1
	local fullness_fraction = self.thresh_fullness_fraction or 0
	local thresh_fullness_slots = (stop_amisc or 0) * fullness_fraction
	local thresh_fullness_fluid = (stop_amfc or 0) * fullness_fraction

	-- Workload for accumulating settings
	add_workload(workload, 8)

	-- Provides
	local provides = self.provides
	if comb.mode == "station" then
		-- Implement auto-provide setting.
		if
			stop.is_producer
			and not stop.is_consumer
			and not comb:get_provide_subset()
		then
			local auto_provides = inventory.inventory or EMPTY
			assign(provides, auto_provides)
			if workload then add_workload(workload, table_size(auto_provides)) end
		end
	end

	if next(self.thresh_depletion) then self.thresh_depletion = {} end
	if next(self.thresh_in) then self.thresh_in = {} end
	if next(self.networks) then self.networks = {} end
	local requests = self.requests
	local requested_fluids = self.requested_fluids
	local thresh_depletion = self.thresh_depletion
	local thresh_in = self.thresh_in

	-- Signal enumeration
	---@type SignalSet?
	local quality_spread = nil
	---@type int32?
	local all_items_value
	---@type int32?
	local all_fluids_value
	for signal_key, count in
		pairs(inputs or EMPTY --[[@as SignalCounts]])
	do
		local genus, species = classify_key(signal_key)
		if genus == "cargo" then
			if count > 0 then
				-- Provide
				provides[signal_key] = count
			elseif count < 0 and stop.is_consumer then
				-- Request
				---@type uint
				local requested_amt = abs(count)
				local stack_size = key_to_stacksize(signal_key) or 1
				if species == "item" then
					if stacked_requests then
						requested_amt = requested_amt * stack_size
					end
					-- XXX: TYPES: Numeric bullshit: this cast should not be needed.
					---@cast requested_amt uint
					requests[signal_key] = requested_amt
				else
					requested_fluids[signal_key] = requested_amt
				end
				local dt = compute_depletion_threshold(
					requested_amt,
					depletion_fraction,
					signal_key,
					species,
					stack_size,
					stop_amfc,
					stop_amisc
				)
				if dt then
					thresh_depletion[signal_key] = dt
					thresh_in[signal_key] = dt
				else
					-- No threshold could be computed...
					-- TODO: evaluate what to do here, just remove item from order perhaps?
					thresh_depletion[signal_key] = 2000000000
					thresh_in[signal_key] = 2000000000
				end
			end
		elseif genus == "virtual" then
			if signal_key == "cybersyn2-priority" then
				self.priority = count
			elseif signal_key == "cybersyn2-all-items" then
				all_items_value = count
			elseif signal_key == "cybersyn2-all-fluids" then
				all_fluids_value = count
			elseif is_each or signal_key == network then
				self.networks[signal_key] = count
			end
		elseif genus == "quality" then
			-- Quality spread
			quality_spread = quality_spread or {}
			quality_spread[signal_key] = true
		end
	end
	self.quality_spread = quality_spread
	if workload then add_workload(workload, 2 * table_size(inputs or EMPTY)) end

	-- TODO: if quality spread, collpase ordered items to normal quality...?

	-- Default networks
	if next(self.networks) == nil then
		if is_each then
			-- No networks specified for "each" mode: treat as empty
		elseif network then
			-- Default to the network specified on the combinator
			self.networks[network] = mod_settings.default_netmask
		elseif stop.default_networks then
			-- Legacy fallback for very old saves. Should be safe to leave in.
			assign(self.networks, stop.default_networks)
		end
	end
	add_workload(workload, 2)

	-- Order types
	if stop.is_consumer and all_items_value and (all_items_value < 0) then
		if next(requests) then
			self.item_mode = "or"
			self.request_stacks = abs(all_items_value)
		else
			self.item_mode = "all"
			self.request_stacks = abs(all_items_value)
		end
	elseif next(requests) or next(requested_fluids) then
		self.item_mode = "and"
		self.request_stacks = nil
	else
		self.item_mode = "none"
		self.request_stacks = nil
	end

	self.or_fluid_qty = nil
	self.or_fluid_mask = nil
	if
		stop.is_consumer
		and all_fluids_value
		and all_fluids_value < 0
		and next(requested_fluids)
	then
		self.or_fluid_qty = abs(all_fluids_value)
		self.or_fluid_mask = {}
		for signal_key in pairs(requested_fluids) do
			self.or_fluid_mask[signal_key] = true
		end
	end

	-- Manual item thresholds.
	if next(self.thresh_explicit) then self.thresh_explicit = {} end
	local thresh_explicit = self.thresh_explicit
	if
		(self.item_mode == "and")
		and not quality_spread
		and (stop.threshold_item_in or stop.thresholds_in)
	then
		local generic_item_threshold = stop.threshold_item_in
		local direct_thresholds = stop.thresholds_in or EMPTY
		for signal_key in pairs(requests) do
			local direct_threshold = direct_thresholds[signal_key]
			if direct_threshold then
				thresh_in[signal_key] = direct_threshold
				thresh_explicit[signal_key] = direct_threshold
			elseif generic_item_threshold then
				local th = generic_item_threshold * (key_to_stacksize(signal_key) or 1)
				thresh_in[signal_key] = th
				thresh_explicit[signal_key] = th
			end
		end
		if workload then add_workload(workload, table_size(requests)) end
	end

	-- Manual fluid thresholds
	if not self.or_fluid_qty
		and (stop.threshold_fluid_in or stop.thresholds_in)
	then
		local generic_fluid_threshold = stop.threshold_fluid_in
		local direct_thresholds = stop.thresholds_in or EMPTY
		for signal_key in pairs(requested_fluids) do
			local direct_threshold = direct_thresholds[signal_key]
			if direct_threshold then
				thresh_in[signal_key] = direct_threshold
				thresh_explicit[signal_key] = direct_threshold
			elseif generic_fluid_threshold then
				thresh_in[signal_key] = generic_fluid_threshold
				thresh_explicit[signal_key] = generic_fluid_threshold
			end
		end

		if workload then add_workload(workload, table_size(requested_fluids)) end
	end

	-- Compute final thresholds
	self.thresh_min_slots = floor(thresh_fullness_slots)
	self.thresh_min_fluid = floor(thresh_fullness_fluid)

	return true
end

---Determine if this requesting order is a netmatch for the given provider.
---Must always be called from requester side, as that side determines order
---matching mode.
---@param provider Cybersyn.Order
---@return boolean
---@return string?
---@return int?
function Order:matches_networks(provider)
	local rmode = self.network_matching_mode
	local rnet = self.networks
	local pnet = provider.networks
	if rmode == "and" then
		return network_match_and(rnet, pnet)
	else
		return network_match_or(rnet, pnet)
	end
end

---Is this order requesting anything? Note that this does not consider whether
---the order is requiesting but satisfied; merely if it is requesting at all.
---@return boolean
function Order:is_requester() return (self.item_mode ~= "none") end

---Is this order providing anything? Note that this does not consider whether
---the provided resource is available in the underlying inventory; merely if
---there is an offer.
---@return boolean
function Order:is_provider() return next(self.provides) ~= nil end

---Determine if this order is requesting the given item. Note that this does
---not check whether the request is satisfied by the underlying inventory, only
---if a request is present at all.
---@param signal_key string?
---@return boolean
function Order:is_requesting(signal_key)
	if not signal_key then return false end
	local item_mode = self.item_mode
	if item_mode == "none" then return false end
	local sig = key_to_signal(signal_key)
	if not sig then return false end
	if sig.type == "fluid" then
		if self.requested_fluids[signal_key] then
			return true
		else
			return false
		end
	elseif sig.type == "item" then
		local quality_spread = self.quality_spread
		if item_mode == "all" then
			if quality_spread then
				if quality_spread[sig.quality or "normal"] then
					return true
				else
					return false
				end
			else
				return true
			end
		else
			-- and/or
			local requests = self.requests
			if quality_spread then
				if quality_spread[sig.quality or "normal"] and requests[sig.name] then
					return true
				else
					return false
				end
			else
				if requests[signal_key] then
					return true
				else
					return false
				end
			end
		end
	end
	return false
end

---Get logistically-corrected provided quantity for the given item.
---@param signal_key SignalKey
function Order:get_provided_qty(signal_key)
	local inv_qty = self.inventory:qty(signal_key, false, true)
	local provided_qty = self.provides[signal_key] or 0
	return min(inv_qty, provided_qty)
end

---Add all items provided by this order to the given vector.
---@param vector SignalCounts
function Order:add_provides(vector)
	local inv = self.inventory
	local has = inv.inventory or EMPTY
	local outflow = inv.outflow or EMPTY
	for signal_key, count in pairs(self.provides or EMPTY) do
		local inv_qty = max((has[signal_key] or 0) - (outflow[signal_key] or 0), 0)
		local actual_qty = min(inv_qty, count)
		if actual_qty > 0 then
			vector[signal_key] = (vector[signal_key] or 0) + actual_qty
		end
	end
end

---Get requested quantities for the given item, both corrected and base.
---@param signal_key SignalKey
---@return uint requested_qty Base request for the given item.
---@return uint needed_qty Logistically-corrected requested quantity for the given item.
function Order:get_requested_qty(signal_key)
	local inv_qty = self.inventory:qty(signal_key, true, false)
	local requested_qty = 0
	local sig = key_to_signal(signal_key)
	if not sig then return 0, 0 end
	if sig.type == "fluid" then
		requested_qty = self.requested_fluids[signal_key] or 0
	else
		requested_qty = self.requests[signal_key] or 0
	end
	return requested_qty, max(requested_qty - inv_qty, 0)
end

---Add raw requested quantities (not compensated by inventory/inflow) to the given vector.
---@param vector SignalCounts
function Order:add_requests(vector)
	for signal_key, count in pairs(self.requests or EMPTY) do
		vector[signal_key] = (vector[signal_key] or 0) + count
	end
	for signal_key, count in pairs(self.requested_fluids or EMPTY) do
		vector[signal_key] = (vector[signal_key] or 0) + count
	end
end

---Get the signal keys of all cargos that satisfy a request.
---@param order Cybersyn.Order
---@param signal_key SignalKey Key of the requested cargo.
---@return SignalKey[]
local function get_accepted_keys(order, signal_key)
	local spread = order.quality_spread
	if not spread or key_is_fluid(signal_key) then return { signal_key } end
	local keys = {}
	for quality in pairs(spread) do
		keys[#keys + 1] = exploded_signal_to_key(signal_key, "item", quality)
	end
	return keys
end

---Determine if providers on matching networks have at least the given quantity.
---@param order Cybersyn.Order
---@param keys SignalKey[] Cargos to count towards the quantity.
---@param qty uint
---@param stock Cybersyn.Internal.ProviderStock
---@return boolean
local function is_in_stock(order, keys, qty, stock)
	-- Usually decides shortages without matching any networks.
	local max_available = 0
	for _, key in pairs(keys) do
		local cargo = stock[key]
		if cargo then max_available = max_available + cargo.total end
	end
	if max_available < qty then return false end

	local available = 0
	for _, key in pairs(keys) do
		-- Orders sharing an inventory offer the same stock, so count it only once.
		local counted = {}
		for _, offer in pairs(stock[key] and stock[key].offers or EMPTY) do
			local provider = offer.order
			local prev_qty = counted[provider.inventory] or 0
			if
				offer.qty > prev_qty
				and provider.node_id ~= order.node_id
				and order:matches_networks(provider)
			then
				available = available + offer.qty - prev_qty
				if available >= qty then return true end
				counted[provider.inventory] = offer.qty
			end
		end
	end
	return false
end

---Add requested quantities compensated by inventory/inflow to the given vector.
---@param vector SignalCounts
---@param stock Cybersyn.Internal.ProviderStock? If given, deficits that the providers have enough stock to cover are left out. Does not apply to OR requests, as their quantities are not per cargo.
function Order:add_deficits(vector, stock)
	local inv = self.inventory
	local has = inv.inventory or EMPTY
	local inflow = inv.inflow or EMPTY

	---@param requests SignalCounts
	---@param is_or boolean
	local function add(requests, is_or)
		for signal_key, count in pairs(requests) do
			local keys = get_accepted_keys(self, signal_key)
			local deficit = count
			for _, key in pairs(keys) do
				deficit = deficit - (has[key] or 0) - (inflow[key] or 0)
			end
			if
				deficit > 0
				and (is_or or not stock or not is_in_stock(self, keys, deficit, stock))
			then
				vector[signal_key] = (vector[signal_key] or 0) + deficit
			end
		end
	end
	add(self.requests or EMPTY, self.item_mode == "or")
	add(self.requested_fluids or EMPTY, self.or_fluid_qty ~= nil)
end

---Determine if this order either provides or request cargo with the given name.
---@param cargo_name string?
function Order:matches_cargo_name(cargo_name)
	if not cargo_name then return false end
	for signal_key in pairs(self.provides or EMPTY) do
		local sig = key_to_signal(signal_key)
		if sig and sig.name == cargo_name then return true end
	end
	for signal_key in pairs(self.requests or EMPTY) do
		local sig = key_to_signal(signal_key)
		if sig and sig.name == cargo_name then return true end
	end
	for signal_key in pairs(self.requested_fluids or EMPTY) do
		local sig = key_to_signal(signal_key)
		if sig and sig.name == cargo_name then return true end
	end
	return false
end

---@param network_name string?
function Order:matches_network_name(network_name)
	if not network_name then return false end
	local networks = self.networks
	if networks and networks[network_name] then return true end
	return false
end

---@class Cybersyn.Internal.Needs
---@field fluids SignalCounts? Explicit fluid needs.
---@field items SignalCounts? Explicit item needs.
---@field spread SignalSet? Quality spread for needs supporting it.
---@field and_spread SignalCounts? Needs for "and" mode with quality spread.
---@field or_stacks uint? If set, the number of stacks requested for "or" mode.
---@field or_mask SignalSet? If set, the set of items requested for "or" mode. Should be considered spread over qualities if spread is set.
---@field or_fluid_qty uint? Fluid quantity requested for "or" mode.
---@field or_fluid_mask SignalSet? Fluids allowed to satisfy an "or" mode fluid request.
---@field all_stacks uint? If set, the number of stacks requested for "all" mode. `spread` applies if set.
---@field singleton_key SignalKey? The sole cargo needed by a non-exotic order.
---@field thresh SignalCounts? Per-item request thresholds.
---@field thresh_min_slots uint Minimum item slots dictated by fullness fraction.
---@field thresh_min_fluid uint Minimum fluid quantity dictated by fullness fraction.

---@param items SignalCounts?
---@param fluids SignalCounts?
---@return SignalKey?
local function get_singleton_need_key(items, fluids)
	local item_key = items and next(items)
	if item_key then
		---@cast items SignalCounts
		if next(items, item_key) or (fluids and next(fluids)) then return nil end
		return item_key
	end

	local fluid_key = fluids and next(fluids)
	if fluid_key then
		---@cast fluids SignalCounts
		if next(fluids, fluid_key) then return nil end
	end
	return fluid_key
end

---Determine if this order is requesting any items above relevant thresholds.
---If so generate a Needs object.
---@param workload Core.Thread.Workload
---@return Cybersyn.Internal.Needs? needs
function Order:compute_needs(workload)
	if self.item_mode == "none" then return nil end

	local req_inv = self.inventory.inventory or EMPTY
	local req_inflow = self.inventory.inflow or EMPTY
	local thresh = self.thresh_in or EMPTY
	local thresh_explicit = self.thresh_explicit or EMPTY
	local spread = self.quality_spread
	local requests = self.requests
	local requested_fluids = self.requested_fluids
	local requested_stacks = self.request_stacks or 0
	local depletion_fraction = self.thresh_depletion_fraction or 1
	local thresh_min_slots = self.thresh_min_slots or 0
	local thresh_min_fluid = self.thresh_min_fluid or 0
	local thresh_was_preset = (thresh_min_slots > 0) or (thresh_min_fluid > 0)
	local requested_fluid_or_qty = self.or_fluid_qty
	local requested_fluid_or_mask = self.or_fluid_mask
	local game_tick = game.tick
	add_workload(workload, 2)

	-- Explicit needs
	local items = {}
	local fluids = {}
	---@type uint?
	local fluid_or_need_qty = nil
	if requested_fluid_or_qty and requested_fluid_or_mask then
		local has = 0
		for key in pairs(requested_fluid_or_mask) do
			has = has + (req_inv[key] or 0) + (req_inflow[key] or 0)
		end
		if workload then
			add_workload(workload, table_size(requested_fluid_or_mask))
		end
		local deficit = requested_fluid_or_qty - has
		local fluid_threshold = min(
			ceil(requested_fluid_or_qty * depletion_fraction),
			self.max_fluid_capacity or 0
		)
		if
			deficit > 0
			and deficit >= fluid_threshold
			and deficit >= thresh_min_fluid
		then
			---@cast deficit uint
			fluid_or_need_qty = deficit
		end
	end
	-- Explicit fluids
	local met_thresh = false
	local min_thresh = nil
	local total_fluid_deficit = 0
	if not requested_fluid_or_qty then
		for key, qty in pairs(requested_fluids) do
			local has = (req_inv[key] or 0) + (req_inflow[key] or 0)
			local deficit = qty - has
			if deficit > 0 then
				local item_threshold = thresh[key] or 0
				if deficit >= item_threshold then
					fluids[key] = deficit
					total_fluid_deficit = total_fluid_deficit + deficit
					if (not min_thresh) or (item_threshold < min_thresh) then
						min_thresh = item_threshold
					end
				end
				if deficit >= item_threshold then met_thresh = true end
			end
		end
		if workload then
			add_workload(workload, table_size(requested_fluids))
		end
	end
	-- A deficit below the train fullness threshold can never be satisfied, and
	-- would otherwise reserve provider stock indefinitely.
	if
		not met_thresh
		or (not next(fluids))
		or (total_fluid_deficit < thresh_min_fluid)
	then
		---@diagnostic disable-next-line: assign-type-mismatch
		fluids = nil
	else
		if not thresh_was_preset and min_thresh then
			thresh_min_fluid = min_thresh
		end
	end

	-- Explicit items
	if self.item_mode == "and" and not spread then
		met_thresh = false
		min_thresh = nil
		local total_deficit_stacks = 0
		for key, qty in pairs(requests) do
			local has = (req_inv[key] or 0) + (req_inflow[key] or 0)
			local deficit = qty - has
			if self.round_to_stacks then
				deficit = round_item_to_stack(key, deficit)
			end
			if deficit > 0 then
				local item_threshold = thresh[key] or 0
				if deficit >= item_threshold then
					items[key] = deficit
					local stack_size = key_to_stacksize(key) or 1
					total_deficit_stacks = total_deficit_stacks
						+ ceil(deficit / stack_size)
					local thresh_stacks = ceil(item_threshold / stack_size)
					if (not min_thresh) or (thresh_stacks < min_thresh) then
						min_thresh = thresh_stacks
					end
				end
				if deficit >= item_threshold then met_thresh = true end
			end
		end
		if workload then add_workload(workload, table_size(requests)) end
		-- A deficit below the train fullness threshold can never be satisfied,
		-- and would otherwise reserve provider stock indefinitely.
		if
			not met_thresh
			or (not next(items))
			or (total_deficit_stacks < thresh_min_slots)
		then
			---@diagnostic disable-next-line: assign-type-mismatch
			items = nil
		else
			if not thresh_was_preset and min_thresh then
				thresh_min_slots = min_thresh
			end
		end
		if items or fluids or fluid_or_need_qty then
			---@type Cybersyn.Internal.Needs
			local res = {
				items = items,
				fluids = fluids,
				or_fluid_qty = fluid_or_need_qty,
				or_fluid_mask = fluid_or_need_qty
						and requested_fluid_or_mask
					or nil,
				singleton_key = get_singleton_need_key(items, fluids),
				thresh = thresh,
				thresh_min_slots = thresh_min_slots,
				thresh_min_fluid = thresh_min_fluid,
			}
			return res
		else
			return nil
		end
	end
	---@diagnostic disable-next-line: assign-type-mismatch
	if (not items) or (not next(items)) then items = nil end

	-- For exotica, we need inv net of inflow
	local inv_net = self.inventory:net(true, false, workload)

	-- AND with spread
	if self.item_mode == "and" then
		-- Unspread case was handled above.
		---@cast spread SignalSet
		local spread_net = tlib.t_reduce(
			inv_net,
			{},
			function(spread_net, key, count)
				-- These came from the inventory so no need to check for nil.
				local sig = key_to_signal(key) --[[@as SignalID]]
				local name = sig.name --[[@as string]]
				if sig and requests[name] and spread[sig.quality or "normal"] then
					spread_net[name] = (spread_net[name] or 0) + count
				end
				return spread_net
			end
		)
		if workload then add_workload(workload, table_size(inv_net)) end

		local and_spread = {}
		met_thresh = false
		min_thresh = nil
		for key, qty in pairs(requests) do
			local deficit = qty - (spread_net[key] or 0)
			if deficit > 0 then
				local item_threshold = thresh[key] or 0
				if deficit >= item_threshold then
					and_spread[key] = deficit
					local stack_size = key_to_stacksize(key) or 1
					local thresh_stacks = ceil(item_threshold / stack_size)
					if (not min_thresh) or (thresh_stacks < min_thresh) then
						min_thresh = thresh_stacks
					end
					met_thresh = true
				end
			end
		end
		if workload then add_workload(workload, table_size(requests)) end
		if (not met_thresh) or (not next(and_spread)) then
			---@diagnostic disable-next-line: assign-type-mismatch
			and_spread = nil
		else
			if not thresh_was_preset and min_thresh then
				thresh_min_slots = min_thresh
			end
		end

		if and_spread then
			---@type Cybersyn.Internal.Needs
			local res = {
				fluids = fluids,
				thresh = thresh,
				thresh_min_slots = thresh_min_slots,
				thresh_min_fluid = thresh_min_fluid,
				and_spread = and_spread,
				spread = spread,
				or_fluid_qty = fluid_or_need_qty,
				or_fluid_mask = fluid_or_need_qty
						and requested_fluid_or_mask
					or nil,
			}
			return res
		end
	elseif self.item_mode == "or" then
		-- OR order
		local net_stacks, or_mask
		if spread then
			net_stacks = tlib.t_reduce(inv_net, 0, function(stacks, key, count)
				local sig = key_to_signal(key) --[[@as SignalID]]
				local name = sig.name --[[@as string]]
				if requests[name] and spread[sig.quality or "normal"] then
					local stack_size = key_to_stacksize(key) or 1
					stacks = stacks + ceil(count / stack_size)
				end
				return stacks
			end)
			if workload then add_workload(workload, table_size(inv_net)) end
			-- OR mask = cartesian product (requests x quality masks)
			or_mask = {}
			for req_key in pairs(requests) do
				for qual_key in pairs(spread) do
					local combined_key = exploded_signal_to_key(req_key, "item", qual_key)
					or_mask[combined_key] = true
				end
			end
			if workload then
				add_workload(workload, table_size(requests) * table_size(spread))
			end
		else
			net_stacks = tlib.t_reduce(inv_net, 0, function(stacks, key, count)
				if requests[key] then
					local stack_size = key_to_stacksize(key) or 1
					stacks = stacks + ceil(count / stack_size)
				end
				return stacks
			end)
			if workload then add_workload(workload, table_size(inv_net)) end
			or_mask = requests
		end
		local stack_threshold = min(
			requested_stacks * (depletion_fraction or 0),
			self.max_item_slots or 0
		)
		---@type int
		local deficit_stacks = requested_stacks - net_stacks
		if
			deficit_stacks >= stack_threshold
			and deficit_stacks >= thresh_min_slots
			and deficit_stacks > 0
		then
			---@type Cybersyn.Internal.Needs
			local res = {
				fluids = fluids,
				-- thresh_explicit = thresh_explicit,
				thresh_min_slots = max(stack_threshold, thresh_min_slots) --[[@as uint]],
				thresh_min_fluid = thresh_min_fluid,
				or_stacks = deficit_stacks,
				or_fluid_qty = fluid_or_need_qty,
				or_fluid_mask = fluid_or_need_qty
						and requested_fluid_or_mask
					or nil,
				-- This is OK; don't waste cpu generating a new mask when we can
				-- just use the input table as a mask.
				---@diagnostic disable-next-line: assign-type-mismatch
				or_mask = or_mask,
				spread = spread,
			}
			return res
		end
	elseif self.item_mode == "all" then
		-- ALL order
		local net_stacks
		if spread then
			net_stacks = tlib.t_reduce(inv_net, 0, function(stacks, key, count)
				local sig = key_to_signal(key) --[[@as SignalID]]
				if spread[sig.quality or "normal"] then
					local stack_size = key_to_stacksize(key) or 1
					stacks = stacks + ceil(count / stack_size)
				end
				return stacks
			end)
			if workload then add_workload(workload, table_size(inv_net)) end
		else
			net_stacks = tlib.t_reduce(inv_net, 0, function(stacks, key, count)
				local stack_size = key_to_stacksize(key) or 1
				stacks = stacks + ceil(count / stack_size)
				return stacks
			end)
			if workload then add_workload(workload, table_size(inv_net)) end
		end
		local stack_threshold = min(
			requested_stacks * (depletion_fraction or 0),
			self.max_item_slots or 0
		)
		---@type int
		local deficit_stacks = requested_stacks - net_stacks
		if
			deficit_stacks >= stack_threshold
			and deficit_stacks >= thresh_min_slots
			and deficit_stacks > 0
		then
			---@type Cybersyn.Internal.Needs
			local res = {
				fluids = fluids,
				-- thresh_explicit = thresh_explicit,
				thresh_min_slots = max(stack_threshold, thresh_min_slots) --[[@as uint]],
				thresh_min_fluid = thresh_min_fluid,
				all_stacks = deficit_stacks,
				or_fluid_qty = fluid_or_need_qty,
				or_fluid_mask = fluid_or_need_qty
						and requested_fluid_or_mask
					or nil,
				spread = spread,
			}
			return res
		end
	end

	-- Fallthrough: explicit fluids or fluid OR needs only here.
	if fluids or fluid_or_need_qty then
		---@type Cybersyn.Internal.Needs
		local res = {
			fluids = fluids,
			thresh = thresh,
			thresh_min_slots = thresh_min_slots,
			thresh_min_fluid = thresh_min_fluid,
			or_fluid_qty = fluid_or_need_qty,
			or_fluid_mask = fluid_or_need_qty
					and requested_fluid_or_mask
				or nil,
		}
		return res
	else
		return nil
	end
end

---Get this order's current needs.
---@param workload Core.Thread.Workload
---@param ignore_cache boolean? If `true`, the needs will be recomputed from scratch even if not stale.
function Order:get_needs(workload, ignore_cache)
	local is_stale = self.needs_stale
	if (not ignore_cache) and not is_stale then
		return self.needs
	else
		if not ignore_cache then
			trace(
				"Needs for order",
				self.node_id,
				"are stale because of dispatch loop activity, recomputing"
			)
		end
		local needs = self:compute_needs(workload)
		if not needs then
			if self.status ~= OrderStatus.no_capacity then
				self:set_status(OrderStatus.fulfilled)
			end
		end
		self.needs = needs
		self.needs_stale = nil
		return needs
	end
end

---Mark the order as needing nothing, without computation.
function Order:clear_needs()
	self.needs = nil
	self.needs_stale = nil
	self:set_status(OrderStatus.unknown)
end

---Flag this order's needs as stale, forcing the dispatch loop to recompute them
---from scratch next time they are referenced. This should be called whenever
---a delivery is made against this order.
function Order:mark_needs_as_stale()
	local orders = self.inventory.orders or EMPTY
	for _, order in pairs(orders) do
		order.needs_stale = true
	end
end

---@class (exact) Cybersyn.Internal.Satisfaction
---@field fluids SignalCounts? Satisfied fluid manifest
---@field items SignalCounts? Satisfied item manifest
---@field total_fluid uint32 Total satisfied fluid quantity
---@field total_stacks uint32 Total satisfied item stacks

---Determine if this order can provide anything that meets the given needs.
---@param workload Core.Thread.Workload
---@param needs Cybersyn.Internal.Needs
---@return Cybersyn.Internal.Satisfaction? satisfaction
function Order:satisfy_needs(workload, needs)
	local total_stacks = 0
	local total_fluid = 0

	local prov_thresh_min_stacks = self.fullness_when_providing
			and (self.thresh_min_slots or 0)
		or 0
	local prov_thresh_min_fluid = self.fullness_when_providing
			and (self.thresh_min_fluid or 0)
		or 0

	local thresh = needs.thresh or EMPTY
	local thresh_min_stacks =
		max(needs.thresh_min_slots or 0, prov_thresh_min_stacks)
	local thresh_min_fluid =
		max(needs.thresh_min_fluid or 0, prov_thresh_min_fluid)

	local prov_inv = self.inventory.inventory or EMPTY
	local prov_outflow = self.inventory.outflow or EMPTY
	local prov_inflow = self.inventory.inflow or EMPTY
	local provides = self.provides
	local provide_single_item = self.provide_single_item

	-- Fluids
	local fluids = nil
	local needs_fluids = needs.fluids
	if needs_fluids then
		fluids = {}
		for key, qty in pairs(needs_fluids) do
			local outflow = prov_outflow[key] or 0
			local available =
				min((prov_inv[key] or 0) - outflow, (provides[key] or 0) - outflow, qty)
			if available > 0 and available >= (thresh[key] or 0) then
				fluids[key] = available
				total_fluid = total_fluid + available
			end
		end
		if workload then add_workload(workload, table_size(needs_fluids)) end
		if total_fluid == 0 or total_fluid < thresh_min_fluid then
			fluids = nil
			total_fluid = 0
		else
			trace("Providing order", self.node_id, "fluids: fluid match", fluids)
		end
	end

	-- Fluid OR
	local or_fluid_qty = needs.or_fluid_qty
	local or_fluid_mask = needs.or_fluid_mask
	if or_fluid_qty and or_fluid_mask then
		local best_key = nil
		local best_qty = 0
		local provides_size = 0
		for key, qty in pairs(provides) do
			provides_size = provides_size + 1
			if or_fluid_mask[key] then
				local outflow = prov_outflow[key] or 0
				local available =
					min((prov_inv[key] or 0) - outflow, qty - outflow)
				if available > 0 then
					available = min(available, or_fluid_qty)
					if available > best_qty then
						best_key = key
						best_qty = available
					end
				end
			end
		end
		if workload then add_workload(workload, provides_size) end
		if best_key then
			fluids = fluids or {}
			fluids[best_key] = best_qty
			total_fluid = total_fluid + best_qty
		end
		if total_fluid == 0 or total_fluid < thresh_min_fluid then
			fluids = nil
			total_fluid = 0
		else
			trace("Providing order", self.node_id, "fluids: fluid OR match", fluids)
		end
	end

	-- Explicit items
	local items = nil
	local needs_items = needs.items
	if needs_items then
		items = {}
		for key, qty in pairs(needs_items) do
			local outflow = prov_outflow[key] or 0
			local available =
				min((prov_inv[key] or 0) - outflow, (provides[key] or 0) - outflow, qty)
			if self.round_to_stacks then
				available = round_item_to_stack(key, available)
			end
			if available > 0 and available >= (thresh[key] or 0) then
				items[key] = available
			end
		end
		if workload then add_workload(workload, table_size(needs_items)) end
	end

	-- AND spread
	local qualities = needs.spread
	local and_spread = needs.and_spread
	if and_spread and qualities then
		-- TODO: probably unnecessary, we can just mutate and_spread
		local mutable_and_spread = assign({}, and_spread)
		if workload then add_workload(workload, table_size(and_spread)) end

		items = tlib.t_reduce(provides, {}, function(itm, key, qty)
			local outflow = prov_outflow[key] or 0
			local avail = min((prov_inv[key] or 0) - outflow, qty - outflow)
			if avail > 0 then
				local sig = key_to_signal(key) --[[@as SignalID]]
				local name = sig.name --[[@as string]]
				local as_name = mutable_and_spread[name] or 0
				local wanted = min(as_name, avail)
				if wanted > 0 and qualities[sig.quality or "normal"] then
					itm[key] = wanted
					mutable_and_spread[name] = as_name - wanted
				end
			end
			return itm
		end)
		if workload then add_workload(workload, table_size(provides)) end
	end

	-- OR
	local or_mask = needs.or_mask
	local or_stacks = needs.or_stacks
	if or_mask and or_stacks and (or_stacks >= thresh_min_stacks) then
		items = tlib.t_reduce(provides, {}, function(itm, key, qty)
			local outflow = prov_outflow[key] or 0
			local avail = min((prov_inv[key] or 0) - outflow, qty - outflow)
			local matches_quality = true
			local mask_key = key
			if qualities then
				local sig = key_to_signal(key) --[[@as SignalID]]
				mask_key = sig.name --[[@as string]]
				---@diagnostic disable-next-line: undefined-field
				matches_quality = qualities[sig.quality or "normal"]
			end
			if
				avail > 0
				and or_stacks > 0
				and matches_quality
				and or_mask[mask_key]
			then
				local stack_size = key_to_stacksize(key) or 1
				local avail_stacks = ceil(avail / stack_size)
				if avail_stacks > or_stacks then
					avail = or_stacks * stack_size
					or_stacks = 0
				elseif avail_stacks == or_stacks then
					or_stacks = 0
				else
					or_stacks = or_stacks - avail_stacks
				end
				itm[key] = avail
			end
			return itm
		end)
		if workload then add_workload(workload, table_size(provides)) end
	end

	-- ALL
	local all_stacks = needs.all_stacks
	if all_stacks and all_stacks >= thresh_min_stacks then
		items = tlib.t_reduce(provides, {}, function(itm, key, qty)
			local outflow = prov_outflow[key] or 0
			local avail = min((prov_inv[key] or 0) - outflow, qty - outflow)
			local matches_quality = true
			if qualities then
				local sig = key_to_signal(key) --[[@as SignalID]]
				---@diagnostic disable-next-line: undefined-field
				matches_quality = qualities[sig.quality or "normal"]
			end
			if avail > 0 and all_stacks > 0 and matches_quality then
				local stack_size = key_to_stacksize(key) or 1
				local avail_stacks = ceil(avail / stack_size)
				if avail_stacks > all_stacks then
					avail = all_stacks * stack_size
					all_stacks = 0
				elseif avail_stacks == all_stacks then
					all_stacks = 0
				else
					all_stacks = all_stacks - avail_stacks
				end
				itm[key] = avail
			end
			return itm
		end)
		if workload then add_workload(workload, table_size(provides)) end
	end

	-- Item cleanup phase.
	if not items or (not next(items)) then
		-- Empty case
		total_stacks = 0
	elseif provide_single_item then
		-- Single-item case
		-- Provide only a single item type, the one with the highest stack count
		local max_key = nil
		local max_stacks = 0
		local max_qty = 0
		for key, qty in pairs(items) do
			local stack_size = key_to_stacksize(key) or 1
			local stacks = ceil(qty / stack_size)
			if stacks > max_stacks then
				max_stacks = stacks
				max_key = key
				max_qty = qty
			end
		end
		if workload then add_workload(workload, table_size(items)) end
		if max_key then
			total_stacks = max_stacks
			if total_stacks >= thresh_min_stacks then
				items = {
					[max_key] = max_qty,
				}
			else
				total_stacks = 0
			end
		else
			total_stacks = 0
		end
	else
		-- General case, total up the stacks.
		total_stacks = tlib.t_reduce(items, 0, function(stacks, key, qty)
			local stack_size = key_to_stacksize(key) or 1
			stacks = stacks + ceil(qty / stack_size)
			return stacks
		end)
		if workload then add_workload(workload, table_size(items)) end
	end
	-- Verify items still meet threshold
	if total_stacks == 0 or total_stacks < thresh_min_stacks then
		items = nil
		total_stacks = 0
	end

	if items then
		---@type Cybersyn.Internal.Satisfaction
		local res = {
			items = items,
			fluids = fluids,
			total_fluid = total_fluid,
			total_stacks = total_stacks,
		}
		trace(
			"Providing order",
			self.node_id,
			": found item match above threshold",
			res
		)
		return res
	elseif fluids then
		---@type Cybersyn.Internal.Satisfaction
		local res = {
			fluids = fluids,
			total_fluid = total_fluid,
			total_stacks = total_stacks,
		}
		trace("Providing order", self.node_id, ": fluid only match")
		return res
	else
		return nil
	end
end
