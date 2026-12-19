local function register(events)
	local suites = {
		["order-needs"] = "__cybersyn2-tests__.suites.order-needs",
		["station-topology"] = "__cybersyn2-tests__.suites.station-topology",
		["pure-doctor"] = "doctor",
		["pure-station-topology"] = "station-topology",
		["pure-volatile-inventory"] = "volatile-inventory",
	}
	local selector = assert(script.test_arg, "Missing test selector")
	local suite_name, test_name = selector:match("^([^:]+):?(.*)$")
	if not suite_name or not test_name then
		error("Invalid test selector: " .. selector)
	end
	if suite_name ~= "all" and not suites[suite_name] then
		error("Unknown test suite: " .. selector)
	end
	if suite_name == "all" and test_name ~= "" then
		error("Cannot select a test from all suites: " .. selector)
	end

	local tests = {}
	for selected_suite, suite_path in pairs(suites) do
		if suite_name == "all" or suite_name == selected_suite then
			local suite
			if selected_suite:match("^pure%-") then
				---@diagnostic disable-next-line: unresolved-require
				local load_suite = require("__cybersyn2-tests__.pure-lua.loader")
				suite = load_suite(suite_path)
			else
				---@diagnostic disable-next-line: unresolved-require
				suite = require(suite_path)
				if type(suite) == "function" then suite = suite(events) end
			end
			for name, test in pairs(suite) do
				if test_name == "" or test_name == name then
					tests[#tests + 1] =
						{ name = selected_suite .. ":" .. name, run = test }
				end
			end
		end
	end
	table.sort(tests, function(a, b) return a.name < b.name end)
	if #tests == 0 then error("No tests selected: " .. selector) end
	local index = 1
	local step
	local failed = false
	events.bind(defines.events.on_tick, function()
		local test = tests[index]
		if not test then return end
		local ok, next_step = pcall(step or test.run)
		if ok and type(next_step) == "function" then
			step = next_step
			return
		end
		if ok and next_step ~= nil then
			ok = false
			next_step = "A test step must return nil or another test step"
		end
		if ok then
			log("CS2 TEST PASS " .. test.name)
		else
			failed = true
			log("CS2 TEST FAIL " .. test.name .. ": " .. tostring(next_step))
		end
		step = nil
		index = index + 1
		if not tests[index] then
			if not failed then log("CS2 TEST COMPLETE " .. selector) end
			script.finish_test(not failed)
		end
	end)
end

return register
