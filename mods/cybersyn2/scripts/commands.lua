--------------------------------------------------------------------------------
-- Console commands
--------------------------------------------------------------------------------

local cs2 = _G.cs2
local doctor = require("scripts.doctor")

commands.add_command(
	"cs2-doctor",
	{ "cybersyn2-commands.doctor-command-help" },
	function(data)
		local parameter = (data.parameter or ""):match("^%s*(.-)%s*$")
		if parameter ~= "" and parameter ~= "fix" then
			game.print({ "cybersyn2-doctor.usage" })
			return
		end
		for _, message in ipairs(doctor.run(parameter == "fix")) do
			game.print(message, {
				skip = defines.print_skip.never,
				sound = defines.print_sound.never,
			})
			log(message)
		end
	end
)

commands.add_command(
	"cs2-shutdown",
	{ "cybersyn2-commands.shutdown-command-help" },
	function(ev)
		if ev.parameter == "force" then
			cs2.shutdown(true)
		else
			cs2.shutdown(false)
		end
	end
)

commands.add_command(
	"cs2-restart",
	{ "cybersyn2-commands.restart-command-help" },
	function() cs2.restart() end
)

commands.add_command(
	"cs2-reset-gui-positions",
	{ "cybersyn2-commands.reset-gui-positions-command-help" },
	function(data)
		local player_index = data.player_index
		local player_state = cs2.get_player_state(player_index)
		if not player_state then return end
		player_state.combinator_gui_pos = nil
		player_state.stop_gui_pos = nil
		player_state.train_gui_pos = nil
		player_state.manager_gui_pos = nil
	end
)
