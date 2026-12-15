local cs2 = _G.cs2

local events = require("lib.core.event")
local strace = require("lib.core.strace")

---@type Cybersyn.Storage
storage = storage --[[@as Cybersyn.Storage]]

---@class (exact) Cybersyn.ModSettings
---@field public enable_logistics boolean Enable or disable scheduling globally.
---@field public reservation_scale_time integer Time in seconds for scaled reservations to reach full strength.
---@field public debug boolean Enable debug mode.
---@field public debug_level "NONE"|"WARN"|"INFO"|"DEBUG"|"TRACE"
---@field public warmup_time number Warmup time in seconds.
---@field public vehicle_warmup_time number Warmup time in seconds for vehicles.
---@field public train_stuck_timeout number Number of seconds of inactivity before a train is considered stuck.
---@field public train_requester_prod_interval number Interval in seconds at a requester between prod events.
---@field public queue_limit uint Max trains in a queue, beyond local train limit.
---@field public excess_delivery_limit uint Max global deliveries that may address a station, beyond its local train limit.
---@field public default_auto_threshold_fraction number Default depletion threshold for trains, expressed as a fraction (0.0 to 1.0).
---@field public default_train_fullness_fraction number Default train fullness threshold for deliveries, expressed as a fraction (0.0 to 1.0).
---@field public default_netmask int32 Default netmask.
---@field public default_primary_wire "red"|"green" Default primary wire for new combinators.
---@field public shared_inventory_prefer_parallel boolean Whether to limit deliveries to shared inventory stations to one per cycle, to encourage parallelization across stations rather than queueing at a single station.
---@field public directional_routing boolean Whether to set a direction when making coordinate stops to force them to arrive in the same direction as the train stop.
---@field public auto_clear_tainted boolean Whether to automatically clear the taint from empty trains.

---@type Cybersyn.ModSettings
---@diagnostic disable-next-line: missing-fields
local mod_settings = {}

cs2.mod_settings = mod_settings

---Reload mod settings table from Factorio settings.
local function update_mod_settings()
	mod_settings.enable_logistics =
		settings.global["cybersyn2-setting-enable-logistics"].value --[[@as boolean]]
	mod_settings.reservation_scale_time =
		settings.global["cybersyn2-setting-reservation-scale-time"].value --[[@as integer]]
	local debug_level = settings.global["cybersyn2-setting-debug-level"].value --[[@as string]]
	mod_settings.debug = debug_level ~= "NONE"
	---@diagnostic disable-next-line: assign-type-mismatch
	mod_settings.debug_level = debug_level
	mod_settings.warmup_time =
		settings.global["cybersyn2-setting-warmup-time"].value --[[@as number]]
	mod_settings.vehicle_warmup_time =
		settings.global["cybersyn2-setting-vehicle-warmup-time"].value --[[@as number]]
	mod_settings.train_stuck_timeout =
		settings.global["cybersyn2-setting-train-stuck-time"].value --[[@as number]]
	mod_settings.train_requester_prod_interval =
		settings.global["cybersyn2-setting-train-requester-prod-interval"].value --[[@as number]]
	mod_settings.queue_limit =
		settings.global["cybersyn2-setting-queue-limit"].value --[[@as uint]]
	mod_settings.excess_delivery_limit =
		settings.global["cybersyn2-setting-excess-delivery-limit"].value --[[@as uint]]
	mod_settings.default_auto_threshold_fraction = settings.global["cybersyn2-setting-default-auto-threshold-percent"].value --[[@as uint]]
		/ 100.0
	mod_settings.default_train_fullness_fraction = settings.global["cybersyn2-setting-default-train-fullness-percent"].value --[[@as uint]]
		/ 100.0
	mod_settings.default_netmask =
		settings.global["cybersyn2-setting-default-netmask"].value --[[@as int32]]
	mod_settings.default_primary_wire =
		settings.global["cybersyn2-setting-default-primary-wire"].value --[[@as "red"|"green"]]
	mod_settings.shared_inventory_prefer_parallel =
		settings.global["cybersyn2-setting-shared-inventory-prefer-parallel"].value --[[@as boolean]]
	mod_settings.directional_routing =
		settings.global["cybersyn2-setting-directional-routing"].value --[[@as boolean]]
	mod_settings.auto_clear_tainted =
		settings.global["cybersyn2-setting-auto-clear-tainted"].value --[[@as boolean]]
end
cs2.update_mod_settings = update_mod_settings

-- Initial loading of settings
update_mod_settings()

-- On init we must treat settings as having been changed
events.bind("on_startup", function()
	update_mod_settings()
	events.raise("cs2.mod_settings_changed", nil)
end)

-- Change settings when settings change
events.bind(defines.events.on_runtime_mod_setting_changed, function(event)
	update_mod_settings()
	events.raise("cs2.mod_settings_changed", event.setting)
end)

-- Startup settings change
events.bind("on_configuration_changed", function()
	local experimental =
		settings.startup["cybersyn2-setting-enable-experimental"].value --[[@as boolean]]
	if storage.is_experimental and not experimental then
		error(
			"Cybersyn 2: This save was made with experimental features enabled and cannot be loaded with the setting disabled."
		)
	end
	storage.is_experimental = experimental
end)
cs2.is_experimental =
	settings.startup["cybersyn2-setting-enable-experimental"].value --[[@as boolean]]

-- Update debug log level when settings change
events.bind("cs2.mod_settings_changed", function(setting_name)
	if setting_name == nil or setting_name == "cybersyn2-setting-debug-level" then
		local debug_level = mod_settings.debug_level
		---@diagnostic disable-next-line: assign-type-mismatch
		if debug_level == "NONE" then debug_level = "ERROR" end
		strace.set_log_level_name(debug_level)
	end
end)
