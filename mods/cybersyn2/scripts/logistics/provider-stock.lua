--------------------------------------------------------------------------------
-- Stock that the providers of a topology have to offer
--------------------------------------------------------------------------------

local cmt = require("lib.core.cmt")
local tlib = require("lib.core.table")
local cs2 = _G.cs2

---@type Cybersyn.Storage
storage = storage --[[@as Cybersyn.Storage]]

local pairs = _G.pairs
local min = math.min
local max = math.max
local EMPTY = tlib.EMPTY_STRICT

---@class Cybersyn.Internal.StockOffer
---@field order Cybersyn.Order The providing order.
---@field qty uint Quantity the order can provide.

---@class Cybersyn.Internal.CargoStock
---@field total uint Sum of all offers. Stock offered by several orders sharing an inventory is included repeatedly.
---@field offers Cybersyn.Internal.StockOffer[]

---@alias Cybersyn.Internal.ProviderStock table<SignalKey, Cybersyn.Internal.CargoStock>

---Get quantities temporarily reserved by the running logistics loop. They are
---a part of inventory outflows until the loop ends.
---@param topology Cybersyn.Topology?
---@return table<Cybersyn.Inventory, SignalCounts>
local function get_reserved(topology)
	local reserved = {}
	local thread = topology and cmt.get(topology.thread_id) --[[@as Cybersyn.LogisticsThread?]]
	for _, reservation in pairs(thread and thread.reservations or EMPTY) do
		local inv, item = reservation.from_inv, reservation.item
		local counts = reserved[inv]
		if not counts then
			counts = {}
			reserved[inv] = counts
		end
		counts[item] = (counts[item] or 0) + reservation.qty
	end
	return reserved
end

---Get everything the providers of a topology can offer, net of deliveries.
---Ignores delivery limits, thresholds and match veto plugins. Also includes
---stops that the dispatch loop is skipping at the moment, for example because
---their combinator is not working.
---@param topology_id Id?
---@return Cybersyn.Internal.ProviderStock
function cs2.get_provider_stock(topology_id)
	---@type Cybersyn.Internal.ProviderStock
	local stock = {}
	local reserved = get_reserved(storage.topologies[topology_id or 0])

	---@param order Cybersyn.Order
	local function add_order(order)
		local inv = order.inventory
		local has = inv.inventory or EMPTY
		local outflow = inv.outflow or EMPTY
		local inv_reserved = reserved[inv] or EMPTY
		for key, limit in pairs(order.provides) do
			local out = max((outflow[key] or 0) - (inv_reserved[key] or 0), 0)
			local qty = min(has[key] or 0, limit) - out
			if qty > 0 then
				local cargo = stock[key]
				if not cargo then
					cargo = { total = 0, offers = {} }
					stock[key] = cargo
				end
				cargo.total = cargo.total + qty
				cargo.offers[#cargo.offers + 1] = { order = order, qty = qty }
			end
		end
	end

	for _, node in pairs(storage.nodes) do
		if
			node.type == "stop"
			and node:get_topology_id() == topology_id
			and not node.shared_inventory_master
		then
			local inv = cs2.get_inventory(node.inventory_id)
			for _, order in pairs((inv and inv.orders) or EMPTY) do
				local stop = order:is_provider() and cs2.get_stop(order.node_id)
				if stop and stop.is_producer then add_order(order) end
			end
		end
	end
	return stock
end
