local class = require("lib.core.class").class
local tlib = require("lib.core.table")
local stlib = require("lib.core.strace")
local scheduler = require("lib.core.scheduler")
local events = require("lib.core.event")
local pos_lib = require("lib.core.math.pos")
---@diagnostic disable-next-line: unresolved-require
local things = require("__0-things__.client.client") --[[@as things.client]]

---@type Cybersyn.Storage
storage = storage --[[@as Cybersyn.Storage]]

local cs2 = _G.cs2
local Node = cs2.Node
local mod_settings = cs2.mod_settings
local graph = things.graph_v1

local strace = stlib.strace
local TRACE = stlib.TRACE
local INF = math.huge
local tremove = table.remove
local abs = math.abs
local empty = tlib.empty
local EMPTY = tlib.EMPTY_STRICT
local min = math.min
local RAIL_DIRECTION_BACK = defines.rail_direction.back
local next = next
local pairs = pairs

---@class (partial) Cybersyn.TrainStop
local TrainStop = class("TrainStop", Node)
cs2.TrainStop = TrainStop

---@param stop_entity LuaEntity A *valid* train stop entity.
---@return Cybersyn.TrainStop
function TrainStop.new(stop_entity)
	local stop_id = stop_entity.unit_number
	local node = Node.new("stop") --[[@as Cybersyn.TrainStop]]
	setmetatable(node, TrainStop)
	node.entity = stop_entity
	node.entity_id = stop_id
	node.allowed_groups = {}
	node.allowed_layouts = {}
	node:compute_default_topology()
	cs2.raise_node_created(node)
	return node
end

---Get a train stop from storage by id.
---@param id Id?
---@param skip_validation boolean?
---@return Cybersyn.TrainStop?
local function get_stop(id, skip_validation)
	local stop = cs2.get_node(id, skip_validation)
	if stop and stop.type == "stop" then
		return stop --[[@as Cybersyn.TrainStop]]
	else
		return nil
	end
end
cs2.get_stop = get_stop

---Find the stop associated to the given rail using the rail cache.
---@param rail_entity LuaEntity A *valid* rail.
---@return Cybersyn.TrainStop? #The stop state, if found. For performance reasons, this state is not checked for validity.
function TrainStop.find_stop_from_rail(rail_entity)
	local stop_id = storage.rail_id_to_node_id[
		rail_entity.unit_number --[[@as UnitNumber]]
	]
	if stop_id then
		return storage.nodes[stop_id] --[[@as Cybersyn.TrainStop?]]
	end
end
cs2.find_stop_from_rail = TrainStop.find_stop_from_rail

---Check if this is a valid train stop.
function TrainStop:is_valid()
	if not self.is_being_destroyed and self.entity and self.entity.valid then
		return true
	else
		return false
	end
end

function TrainStop:get_entity() return self.entity end

---Determine if a stop accepts the given layout ID.
---@param layout_id uint?
function TrainStop:accepts_layout(layout_id)
	if not layout_id then return false end
	if self.allowed_layouts == nil then return true end
	return self.allowed_layouts[layout_id]
end

---Determine if a train is allowed at this stop.
---@param train Cybersyn.Train A *valid* train.
function TrainStop:allows_train(train)
	local layout_id = train.layout_id
	if not layout_id then return false end
	if self.allowed_layouts == nil then return true end
	return self.allowed_layouts[layout_id]
end

---Given the unit number of a train stop entity, get the stop.
---@param unit_number UnitNumber?
---@param skip_validation? boolean If `true`, blindly returns the storage object without validating actual existence.
---@return Cybersyn.TrainStop?
local function get_stop_from_unit_number(unit_number, skip_validation)
	if not unit_number then return nil end
	return cs2.get_node(storage.stop_id_to_node_id[unit_number], skip_validation) --[[@as Cybersyn.TrainStop?]]
end
cs2.get_stop_from_unit_number = get_stop_from_unit_number

---Determine if a train parked at this stop is reversed relative to the stop.
---@param lua_train LuaTrain
---@return boolean #`true` if the train is parked backwards at this stop, `false` otherwise.
function TrainStop:is_train_reversed(lua_train)
	local back_end = lua_train.get_rail_end(RAIL_DIRECTION_BACK)
	local entity = self.entity --[[@as LuaEntity]]

	if back_end and back_end.rail then
		local back_pos_x, back_pos_y = pos_lib.pos_get(back_end.rail.position)
		local stop_pos_x, stop_pos_y = pos_lib.pos_get(entity.position)
		if
			abs(back_pos_x - stop_pos_x) < 3 and abs(back_pos_y - stop_pos_y) < 3
		then
			return true
		end
	end

	return false
end

function TrainStop:compute_default_topology()
	if Node.compute_default_topology(self) then return true end

	local topology = cs2.get_or_create_train_topology(self
		.entity--[[@cast -?]]
		.surface_index)
	if topology then
		self:set_default_topology(topology.id)
		return true
	else
		return false
	end
end

--------------------------------------------------------------------------------
-- DELIVERIES AND QUEUES
--------------------------------------------------------------------------------

---Enqueue a delivery to travel to this stop. Delivery must already have been
---added via `add_delivery`.
---@param delivery_id Id
function TrainStop:enqueue(delivery_id)
	if not delivery_id or not self.deliveries[delivery_id] then
		strace(
			stlib.ERROR,
			"cs2",
			"train_stop",
			self,
			"message",
			"Enqueued nonexistent delivery.",
			delivery_id
		)
		return false
	end
	self.delivery_queue[#self.delivery_queue + 1] = delivery_id
	self:defer_process_queue()
end

---Remove a delivery from the train stop.
---@param delivery_id Id
function TrainStop:remove_delivery(delivery_id)
	local queue = self.delivery_queue
	local n_queue = #queue
	if n_queue > 0 then
		if queue[1] == delivery_id then
			-- Inline most common cases for performance.
			if n_queue == 1 then
				queue[1] = nil
			else
				tremove(queue, 1)
			end
		else
			-- General case
			self.delivery_queue = tlib.filter(
				queue,
				function(id) return id ~= delivery_id end
			)
		end
	end
	Node.remove_delivery(self, delivery_id)
	self:defer_process_queue()
end

---@param train Cybersyn.Train
---@param luatrain LuaTrain
function TrainStop:train_arrived(train, luatrain)
	local delivery_id = train.delivery_id
	if not delivery_id then
		-- TODO: invalid train state alert?
		return
	end
	local delivery = cs2.get_delivery(delivery_id) --[[@as Cybersyn.TrainDelivery?]]
	if not delivery then return end
	if not self.deliveries[delivery_id] then
		-- Misdirected train
		events.raise("cs2.alert.misdirected_train", train)
		return
	end

	delivery:notify_arrived(self, train, luatrain)
end

---@param train Cybersyn.Train?
---@param luatrain LuaTrain
function TrainStop:train_departed(train, luatrain)
	local delivery_id = train and train.delivery_id
	if delivery_id and self.deliveries[delivery_id] then
		-- When a train makes a delivery...
		local delivery = cs2.get_delivery(delivery_id) --[[@as Cybersyn.TrainDelivery?]]
		-- Clear the delivery. This will also defer queue processing.
		self:remove_delivery(delivery_id)
		-- TODO: consider using the event bus here.
		-- NOTE: notify_departed adds inventory charge rebates so that hopefully
		-- update_inventory can clear them optimistcally.
		if delivery then delivery:notify_departed(self, train, luatrain) end
	end
	-- Then try to opportunistically re-read the station's inventory.
	self:mark_dirty()
	self:update_inventory(nil, true)
end

function TrainStop:get_vehicle_capacities()
	local entity = self.entity --[[@as LuaEntity]]
	local tlimit = entity.trains_limit
	if tlimit == 0 then tlimit = 1000000 end
	return #self.delivery_queue, tlimit, table_size(self.deliveries)
end

---Determine if the queue of this train stop exceeds the user-set global limit.
---@return boolean
function TrainStop:is_queue_full()
	local entity = self.entity --[[@as LuaEntity]]
	local tlimit = entity.trains_limit
	local limit = tlimit and mod_settings.queue_limit + tlimit
		or mod_settings.queue_limit
	if limit == 0 then return false end
	return #self.delivery_queue >= limit
end

---Determine if this stop has met its global delivery limit, regardless of
---local queue
---@return boolean
function TrainStop:has_max_deliveries()
	local entity = self.entity --[[@as LuaEntity]]
	local tlimit = entity.trains_limit
	local limit = tlimit and mod_settings.excess_delivery_limit + tlimit
		or mod_settings.excess_delivery_limit
	if limit == 0 then return false end
	return table_size(self.deliveries) >= limit
end

---Signal all deliveries below the station limit that they can come to the station.
function TrainStop:process_queue()
	local entity = self.entity --[[@as LuaEntity]]
	local queue = self.delivery_queue
	local n = min(entity.trains_limit or 1000, #queue)
	for i = 1, n do
		local delivery_id = queue[i]
		local delivery = cs2.get_delivery(delivery_id) --[[@as Cybersyn.TrainDelivery?]]
		if delivery then delivery:notify_queue(self) end
	end
end

---Defer processing the queue until next frame.
function TrainStop:defer_process_queue()
	if self.deferred_pop_queue then return end
	self.deferred_pop_queue = scheduler.at(game.tick + 1, "pop_stop_queue", self)
	self:defer_notify_deliveries()
end

scheduler.register_handler("pop_stop_queue", function(task)
	local stop = task.data --[[@as Cybersyn.TrainStop]]
	stop.deferred_pop_queue = nil
	if stop:is_valid() then stop:process_queue() end
end)

---Gets the total number of deliveries, present and queued, for this stop.
---@return uint
function TrainStop:get_occupancy() return table_size(self.deliveries) end

--------------------------------------------------------------------------------
-- INVENTORY
--------------------------------------------------------------------------------

function TrainStop:rebuild_inventory()
	local inventory = self:get_inventory()
	if not inventory then return end
	---@cast inventory Cybersyn.StopInventory

	local master_id = self.shared_inventory_master
	if master_id then
		if master_id == self.id then
			stlib.error("ERROR: Stop", self.id, " is its own shared inventory master")
			return
		end

		-- Case: slave; rebuild from master. This must happen even if the slave
		-- has no station combinator, so the master drops the slave's orders.
		local master = cs2.get_stop(master_id)
		if master then master:rebuild_inventory() end
	else
		-- Case: normal inventory, rebuild locally. This also runs without a
		-- station combinator so stale station and slave orders are dropped.
		inventory:rebuild_orders()
		events.raise("cs2.node_inventory_rebuilt", self, inventory)
	end
end

---Reread this stop's inventory combinators.
---@param workload Core.Thread.Workload?
---@return Cybersyn.Combinator? station_combinator The station combinator, if any.
---@return boolean inputs_read Whether all inventory combinator inputs are current.
function TrainStop:read_inventory_combinator_inputs(workload)
	local station_combinator = nil
	local inputs_read = true
	for combinator_id in pairs(self.combinator_set) do
		local combinator = cs2.get_combinator(combinator_id)
		if combinator then
			local mode = combinator.mode
			local is_station = mode == "station"
			if mode == "inventory" or is_station then
				if is_station then station_combinator = combinator end
				combinator:read_inputs(nil, workload)
				if combinator.inputs_dirty then inputs_read = false end
			end
		end
	end
	return station_combinator, inputs_read
end

---Update this stop's inventory
---@param workload Core.Thread.Workload?
---@param is_opportunistic boolean? If `true`, this is an opportunistic update outside the main loop, e.g. when a train leaves a stop.
---@return boolean read_complete Whether the inventory's inputs were successfully read, using the master's latest result for shared slaves.
function TrainStop:update_inventory(workload, is_opportunistic)
	local inventory = self:get_inventory()
	if not inventory then
		error("LOGIC ERROR: Train stop has no inventory" .. self.id)
	end
	---@cast inventory Cybersyn.StopInventory

	-- If shared inventory, forward to master when relevant.
	if self.shared_inventory_master then
		-- Sanity check to prevent recursion
		if self.shared_inventory_master == self.id then
			stlib.error("ERROR: Stop", self.id, " is its own shared inventory master")
			return false
		end

		-- Opportunistic reread at a slave station should forward to master.
		if is_opportunistic then
			local master = cs2.get_stop(self.shared_inventory_master)
			if master then return master:update_inventory(workload, true) end
			stlib.error("ERROR: Stop", self.id, " has no shared inventory master")
			return false
		end
		-- Shared slaves use the result of the master's read without rereading.
		return inventory.last_read_complete == true
	end

	local updated = inventory:update(workload, true, is_opportunistic)
	return updated and inventory.last_read_complete == true
end

--------------------------------------------------------------------------------
-- SHARED INVENTORY
--------------------------------------------------------------------------------

---Get the valid stop represented by a combinator, but only while the
---combinator is in station mode. Shared inventory edges outlive station mode,
---so this decides whether an edge is currently in effect.
---@param comb_id Id?
---@return Cybersyn.TrainStop?
local function get_station_stop(comb_id)
	local comb = comb_id and cs2.get_combinator(comb_id, true)
	if not comb or comb.mode ~= "station" then return nil end
	local stop = comb:get_node("stop") --[[@as Cybersyn.TrainStop?]]
	if stop and stop:is_valid() then return stop end
end

---Get information about this stop's inventory sharing from the Thing graph.
---@return boolean is_sharing `true` if this stop is sharing inventory, `false` otherwise.
---@return Id|nil master_comb_id The shared inventory master combinator id, or `nil` if none.
---@return table<Id, things.GraphEdge>|nil slave_combs A map of shared inventory slave combinator ids to their graph edges, or `nil` if none.
---@return Cybersyn.Combinator|nil station_comb The station combinator for this stop, or `nil` if none.
function TrainStop:get_sharing_info()
	local station_comb = self:get_combinator_with_mode("station")
	if not station_comb then return false, nil, nil, nil end
	local slaves, master =
		graph.get_edges("cybersyn2-shared-inventory", station_comb.id)

	local master_id = master and next(master)
	if (not slaves) or (not next(slaves)) then slaves = nil end
	if master_id or slaves then
		return true, master_id, slaves, station_comb
	else
		return false, nil, nil, station_comb
	end
end

function TrainStop:is_sharing_inventory()
	-- Shortcut here: don't deep-read from Things, but rely on the event
	-- driven caches
	return (self.shared_inventory_master ~= nil) or self.is_master
end

---@return Cybersyn.TrainStop[] slaves All valid slave stops whose shared inventory edge from this stop is in effect.
function TrainStop:get_slaves()
	local station_comb = self:get_combinator_with_mode("station")
	if not station_comb then return EMPTY end
	local slaves = graph.get_edges("cybersyn2-shared-inventory", station_comb.id)

	if (not slaves) or (not next(slaves)) then return EMPTY end
	return tlib.t_map_a(
		slaves,
		function(_, slave_comb_id) return get_station_stop(slave_comb_id) end
	)
end

---Share this stop's inventory to a slave.
---@param slave_comb Cybersyn.Combinator The combinator representing the slave stop.
---@return boolean linked `true` if the link was created, `false` if could not be.
function TrainStop:share_inventory_with(slave_comb)
	local is_sharing, master_comb_id, slave_combs, station_comb =
		self:get_sharing_info()
	if not station_comb then return false end
	-- Slaves can't reshare.
	if master_comb_id then return false end
	-- Already linked.
	if slave_combs and slave_combs[slave_comb.id] then return false end
	-- Create edge
	remote.call(
		"things",
		"modify_edge",
		"cybersyn2-shared-inventory",
		"create",
		station_comb.id,
		slave_comb.id
	)
	return true
end

---Stop sharing this stop's inventory.
function TrainStop:stop_sharing_inventory()
	local is_sharing, master_comb_id, slave_combs, station_comb =
		self:get_sharing_info()
	if not station_comb then return end
	-- Remove all edges
	if master_comb_id then
		remote.call(
			"things",
			"modify_edge",
			"cybersyn2-shared-inventory",
			"delete",
			master_comb_id,
			station_comb.id
		)
	end
	if slave_combs then
		self.is_master = nil
		for slave_comb_id in pairs(slave_combs) do
			remote.call(
				"things",
				"modify_edge",
				"cybersyn2-shared-inventory",
				"delete",
				station_comb.id,
				slave_comb_id
			)
		end
	end
end

---Update inventory to point to shared inventory or internal inventory as
---needed.
---@param master_stop Cybersyn.TrainStop? The master stop to share inventory with, or `nil` to use internal inventory.
function TrainStop:update_inventory_sharing(master_stop)
	if master_stop and master_stop.id ~= self.id then
		-- If slave station, set inventory to master stop
		stlib.info(
			"Updating shared inventory for stop",
			self.id,
			"connecting to master stop",
			master_stop and master_stop.id
		)
		if self:set_inventory(master_stop.inventory_id) then
			self:fail_all_deliveries("INVENTORY_CHANGED")
		end
	else
		-- Reset to internal inventory if we don't have a master.
		stlib.info("Updating stop", self.id, "to its internal inventory")
		if self:set_inventory(self.created_inventory_id) then
			self:fail_all_deliveries("INVENTORY_CHANGED")
		end
	end
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

-- Forward train_arrived events to stops
cs2.on_train_arrived(function(train, cstrain, stop)
	if cstrain and stop then stop:train_arrived(cstrain, train) end
end)

-- Forward train_departed events to stops
cs2.on_train_departed(function(train, cstrain, stop)
	if stop then stop:train_departed(cstrain, train) end
end)

--------------------------------------------------------------------------------
-- Events: High-level shared inventory management
--------------------------------------------------------------------------------

events.bind(
	"cs2.train_stop_shared_inventory_link",
	function(slave_stop, master_stop)
		if slave_stop then slave_stop:update_inventory_sharing(master_stop) end
	end
)

events.bind(
	"cs2.train_stop_shared_inventory_unlink",
	function(slave_stop, master_stop)
		if slave_stop and slave_stop:is_valid() then
			slave_stop:update_inventory_sharing(nil)
		end
		if master_stop and master_stop:is_valid() then
			master_stop:rebuild_inventory()
		end
	end
)

--------------------------------------------------------------------------------
-- Events: Low-level shared inventory graph management
--------------------------------------------------------------------------------

---@param master Cybersyn.TrainStop
---@param slave Cybersyn.TrainStop
local function link(master, slave)
	if slave.shared_inventory_master == master.id then
		-- Already linked
		return
	end
	slave.shared_inventory_master = master.id
	slave.is_master = nil
	master.is_master = true
	events.raise("cs2.train_stop_shared_inventory_link", slave, master)
end

---@param slave Cybersyn.TrainStop
local function unlink(slave)
	if not slave.shared_inventory_master then
		-- Not linked
		return
	end
	local master = cs2.get_stop(slave.shared_inventory_master)
	slave.shared_inventory_master = nil
	if master and not next(master:get_slaves()) then master.is_master = nil end
	events.raise("cs2.train_stop_shared_inventory_unlink", slave, master)
end

---@param stop Cybersyn.TrainStop
local function relink_all(stop)
	if not stop:is_valid() then return end
	local station_comb = stop:get_combinator_with_mode("station")
	if not station_comb then return end
	local slaves, masters =
		graph.get_edges("cybersyn2-shared-inventory", station_comb.id)
	if masters and next(masters) then
		for master_comb_id in pairs(masters) do
			local master_stop = get_station_stop(master_comb_id)
			if master_stop then
				link(master_stop, stop)
				return
			end
		end
	elseif slaves then
		for slave_comb_id in pairs(slaves) do
			local slave_stop = get_station_stop(slave_comb_id)
			if slave_stop then link(stop, slave_stop) end
		end
	end
end

---Unlink everything a station combinator's shared inventory edges link to.
---The edges are read from the graph via the combinator itself, as they remain
---in place after the combinator leaves station mode or the stop.
---@param stop Cybersyn.TrainStop
---@param station_comb Cybersyn.Combinator
local function unlink_all(stop, station_comb)
	local slaves = graph.get_edges("cybersyn2-shared-inventory", station_comb.id)
	if slaves then
		for slave_comb_id in pairs(slaves) do
			local slave_comb = cs2.get_combinator(slave_comb_id, true)
			local slave_stop = slave_comb and slave_comb:get_node("stop") --[[@as Cybersyn.TrainStop?]]
			if slave_stop then
				unlink(slave_stop)
				-- Restore any other link the graph still puts into effect.
				relink_all(slave_stop)
			end
		end
	end
	if not next(stop:get_slaves()) then stop.is_master = nil end
	-- If this stop is a slave, unlink from master.
	unlink(stop)
end

-- Rebuild links when graph edges change.
events.bind(
	"cybersyn2-combinator-on_edge_changed",
	---@param ev things.EventData.on_edge_changed
	function(ev)
		if ev.change == "create" then
			local slave_stop = get_station_stop(ev.to.id)
			local master_stop = get_station_stop(ev.from.id)
			if slave_stop and master_stop then link(master_stop, slave_stop) end
		elseif ev.change == "delete" then
			local slave_comb = cs2.get_combinator(ev.to.id, true)
			local slave_stop = slave_comb and slave_comb:get_node() --[[@as Cybersyn.TrainStop?]]
			if slave_stop then unlink(slave_stop) end
		end
	end
)

-- Rebuild links when status of an entity on either end of an edge changes.
events.bind(
	"cybersyn2-combinator-on_edge_status",
	---@param ev things.EventData.on_edge_status
	function(ev)
		local slave_comb = cs2.get_combinator(ev.edge.to, true)
		local slave_stop = slave_comb and slave_comb:get_node() --[[@as Cybersyn.TrainStop?]]
		if not slave_stop then
			-- Nothing to do here.
			return
		end
		local master_stop = get_station_stop(ev.edge.from)
		if master_stop and get_station_stop(ev.edge.to) then
			link(master_stop, slave_stop)
		else
			unlink(slave_stop)
		end
	end
)

-- Rebuild links when combinators are associated or disassociated.
cs2.on_combinator_node_associated(function(combinator, new_node, old_node)
	if combinator.mode ~= "station" then return end
	if old_node and old_node.type == "stop" then
		local stop = old_node --[[@as Cybersyn.TrainStop]]
		unlink_all(stop, combinator)
		relink_all(stop)
	end
	if new_node and new_node.type == "stop" then
		local stop = new_node --[[@as Cybersyn.TrainStop]]
		relink_all(stop)
	end
end)

-- Rebuild links when a combinator enters or leaves station mode. Its shared
-- inventory edges remain in the graph, but are only in effect in station mode.
events.bind(
	"cs2.combinator_mode_changed",
	---@param combinator Cybersyn.Combinator
	function(combinator, new_mode, prev_mode)
		if new_mode ~= "station" and prev_mode ~= "station" then return end
		local stop = combinator:get_node("stop") --[[@as Cybersyn.TrainStop?]]
		if not stop then return end
		if prev_mode == "station" then unlink_all(stop, combinator) end
		relink_all(stop)
	end
)
