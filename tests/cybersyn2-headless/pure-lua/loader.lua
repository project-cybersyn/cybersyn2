local sources = require("__cybersyn2-tests__.generated-sources")
local factories = {}

for name, source in pairs(sources) do
	local chunk, err =
		load("return function(_ENV)\n" .. source .. "\nend", "@" .. name, "t")
	if not chunk then error(err) end
	factories[name] = chunk()
end

local globals = {}
for _, name in ipairs({
	"assert",
	"error",
	"getmetatable",
	"ipairs",
	"load",
	"next",
	"pairs",
	"pcall",
	"print",
	"rawequal",
	"rawget",
	"rawlen",
	"rawset",
	"select",
	"setmetatable",
	"tonumber",
	"tostring",
	"type",
	"xpcall",
	"_VERSION",
	"debug",
	"math",
	"string",
	"table",
	"utf8",
}) do
	globals[name] = _G[name]
end
-- The legacy bitfield mock uses Lua 5.4's math.tointeger.
globals.math = setmetatable({
	tointeger = function(value)
		if type(value) == "number" and value % 1 == 0 then return value end
	end,
}, { __index = math })

local function suite(name)
	local env = setmetatable({
		arg = { "cybersyn2" },
		package = { path = "", preload = {}, loaded = {} },
	}, { __index = globals })
	env._G = env

	env.loadfile = function(path, _, module_env)
		local name = path:match("^cybersyn2\\(.+)%.lua$")
		if not name then return nil, "Invalid source path: " .. path end
		name = name:gsub("\\", ".")
		local factory = factories[name]
		if not factory then return nil, "Missing source: " .. name end
		return function() return factory(module_env or env) end
	end

	env.require = function(module)
		local loaded = env.package.loaded
		if loaded[module] ~= nil then return loaded[module] end
		local factory = env.package.preload[module]
		local result
		if factory then
			result = factory(module)
		else
			factory = assert(factories[module], "Missing source: " .. module)
			result = factory(env)
		end
		loaded[module] = result or true
		return loaded[module]
	end

	return assert(factories["pure-lua." .. name])(env)
end

return suite
