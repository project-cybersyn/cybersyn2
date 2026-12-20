---@diagnostic disable-next-line: unresolved-require
local things = require("__0-things__.client.client") --[[@as things.client]]

---@type Cybersyn.Storage
storage = storage --[[@as Cybersyn.Storage]]

for _, surface in pairs(game.surfaces) do
	for _, mine in
		pairs(surface.find_entities_filtered({
			name = "cybersyn2-circuit-trigger",
			type = "land-mine",
		}))
	do
		mine.destructible = false
	end
end

for _, combinator in pairs(storage.combinators) do
	local child = things.parent_child_v1.get_child(combinator.id, "_trigger")
	local mine = child and child.entity
	if
		mine
		and mine.valid
		and mine.type == "land-mine"
		and mine.name == "things-land-mine-invisible"
	then
		mine.destructible = false
	end
	for _, key in ipairs({ "_red_latch", "_green_latch" }) do
		local latch_child = things.parent_child_v1.get_child(combinator.id, key)
		local latch = latch_child and latch_child.entity
		if latch and latch.valid and latch.type == "decider-combinator" then
			latch.destructible = false
		end
	end
end
