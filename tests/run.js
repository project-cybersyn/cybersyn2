const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

const repo = path.resolve(__dirname, "..");
const usage = `Usage: node tests\\run.js [options] [suite[:test] ...]

Runs all main-mod suites and runner tests by default.
Suites: order-needs, station-topology, pure-doctor, pure-station-topology,
        pure-volatile-inventory, runner
Options:
  --factorio <path>  Factorio installation directory or executable
  --things <path>    0-things mod directory (default: sibling checkout)
  --ticks <number>   Factorio tick limit (default: 300)
  --help             Show this help

Examples:
  node tests\\run.js pure-doctor
  node tests\\run.js pure-doctor:test_name station-topology
  node tests\\run.js --factorio "D:\\SteamLibrary\\steamapps\\common\\Factorio"
`;

function parseArgs(args) {
	const options = { selectors: [], ticks: "300" };
	for (let i = 0; i < args.length; i++) {
		const arg = args[i];
		if (arg === "--help" || arg === "-h") {
			options.help = true;
		} else if (["--factorio", "--things", "--ticks"].includes(arg)) {
			if (!args[i + 1] || args[i + 1].startsWith("--")) {
				throw new Error(`Missing value for ${arg}`);
			}
			options[arg.slice(2)] = args[++i];
		} else if (arg.startsWith("-")) {
			throw new Error(`Unknown option: ${arg}`);
		} else {
			options.selectors.push(arg);
		}
	}
	if (!/^[1-9]\d*$/.test(options.ticks)) {
		throw new Error("--ticks must be a positive integer");
	}
	return options;
}

function executableFrom(input) {
	const candidate = path.resolve(input);
	if (!fs.existsSync(candidate)) return undefined;
	const stat = fs.statSync(candidate);
	const executable = stat.isDirectory()
		? path.join(candidate, "bin", "x64", process.platform === "win32" ? "factorio.exe" : "factorio")
		: candidate;
	if (!fs.existsSync(executable) || !fs.statSync(executable).isFile()) {
		return undefined;
	}
	const data = path.resolve(path.dirname(executable), "..", "..", "data");
	if (!fs.existsSync(path.join(data, "base", "info.json"))) return undefined;
	return fs.realpathSync(executable);
}

function libraryPaths(contents) {
	const result = [];
	const pattern = /"path"\s+"((?:\\.|[^"\\])*)"/g;
	for (const match of contents.matchAll(pattern)) {
		result.push(match[1].replace(/\\\\/g, "\\").replace(/\\"/g, '"'));
	}
	return result;
}

function steamRoots() {
	const roots = [];
	if (process.platform === "win32") {
		const registry = spawnSync(
			"reg",
			["query", "HKCU\\Software\\Valve\\Steam", "/v", "SteamPath"],
			{ encoding: "utf8", windowsHide: true },
		);
		if (registry.status === 0) {
			const match = registry.stdout.match(/SteamPath\s+REG_\w+\s+(.+)/i);
			if (match) roots.push(match[1].trim());
		}
		for (const key of ["ProgramFiles(x86)", "ProgramFiles"]) {
			if (process.env[key]) roots.push(path.join(process.env[key], "Steam"));
		}
	} else if (process.platform === "darwin") {
		roots.push(path.join(os.homedir(), "Library", "Application Support", "Steam"));
	} else {
		roots.push(
			path.join(os.homedir(), ".steam", "steam"),
			path.join(os.homedir(), ".local", "share", "Steam"),
		);
	}
	return roots;
}

function findFactorio(roots) {
	const libraries = new Set(roots);
	for (const root of roots) {
		const vdf = path.join(root, "steamapps", "libraryfolders.vdf");
		if (fs.existsSync(vdf)) {
			for (const library of libraryPaths(fs.readFileSync(vdf, "utf8"))) {
				libraries.add(library);
			}
		}
	}
	for (const library of libraries) {
		const executable = executableFrom(
			path.join(library, "steamapps", "common", "Factorio"),
		);
		if (executable) return executable;
	}
}

function run(command, args, env = process.env) {
	const result = spawnSync(command, args, { stdio: "inherit", env });
	if (result.error) throw result.error;
	return result.status === 0;
}

function main(args) {
	const options = parseArgs(args);
	if (options.help) {
		console.log(usage);
		return 0;
	}
	const selectors = options.selectors.length ? options.selectors : ["all"];
	if (selectors.includes("all") && selectors.length !== 1) {
		throw new Error("'all' cannot be combined with other selectors");
	}
	const needsFactorio = selectors.some((selector) => !/^runner(?::|$)/.test(selector));
	let factorio;
	let things;
	if (needsFactorio) {
		factorio = options.factorio
			? executableFrom(options.factorio)
			: findFactorio(steamRoots());
		if (!factorio) {
			throw new Error("Factorio installation not found; supply --factorio <path>.");
		}
		things = path.resolve(options.things || path.join(repo, "..", "0-things"));
		if (!fs.existsSync(path.join(things, "info.json"))) {
			throw new Error(`0-things mod not found at ${things}; supply --things <path>.`);
		}
	}
	let success = true;
	for (const selector of selectors) {
		if (selector === "all" || selector === "runner" || selector.startsWith("runner:")) {
			const testArgs = ["--test"];
			const env = { ...process.env };
			delete env.CS2_RUNNER_TEST;
			if (selector.startsWith("runner:")) {
				const name = selector.slice("runner:".length);
				if (!name) throw new Error("Missing runner test name");
				env.CS2_RUNNER_TEST = name;
			}
			testArgs.push(path.join(__dirname, "run.test.js"));
			if (!run(process.execPath, testArgs, env)) success = false;
		}
		if (selector !== "runner" && !selector.startsWith("runner:")) {
			if (!run(process.execPath, [
				path.join(__dirname, "cybersyn2-headless", "run.js"),
				factorio, things, selector, options.ticks,
			])) success = false;
		}
	}
	return success ? 0 : 1;
}

if (require.main === module) {
	try {
		process.exitCode = main(process.argv.slice(2));
	} catch (error) {
		console.error(`Test runner: ${error.message}`);
		process.exitCode = 1;
	}
}

module.exports = { executableFrom, findFactorio, libraryPaths, parseArgs };
