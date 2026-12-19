const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

const [factorioArg, thingsArg, selector = "all", ticksArg = "300"] =
	process.argv.slice(2);
if (!factorioArg || !thingsArg || !/^[1-9]\d*$/.test(ticksArg)) {
	throw new Error(
		"Usage: node tests\\cybersyn2-headless\\run.js <factorio.exe> <0-things directory> [suite[:test]] [ticks]",
	);
}
const factorio = fs.realpathSync(factorioArg);
const things = fs.realpathSync(thingsArg);
const data = path.resolve(path.dirname(factorio), "..", "..", "data");
const repo = path.resolve(__dirname, "..", "..");
const root = fs.mkdtempSync(path.join(os.tmpdir(), "cybersyn2-tests-"));
const mods = path.join(root, "mods");
const userdata = path.join(root, "userdata");
const links = [];

function luaString(text) {
	let equals = "";
	while (text.includes(`]${equals}]`) || text.endsWith(`]${equals}`)) {
		equals += "=";
	}
	return `[${equals}[\n${text}]${equals}]`;
}

function collectSources(directory, prefix, sources) {
	for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
		if (entry.name === "tests" || entry.name.startsWith(".")) continue;
		const name = prefix ? `${prefix}.${entry.name}` : entry.name;
		const file = path.join(directory, entry.name);
		if (entry.isDirectory()) collectSources(file, name, sources);
		else if (entry.isFile() && entry.name.endsWith(".lua")) {
			sources[name.slice(0, -4)] = fs.readFileSync(file, "utf8");
		}
	}
}

try {
	fs.mkdirSync(mods);
	fs.mkdirSync(userdata);
	for (const [name, target] of [
		["0-things", things],
		["cybersyn2", path.join(repo, "mods", "cybersyn2")],
	]) {
		const link = path.join(mods, name);
		fs.symlinkSync(target, link, "junction");
		links.push(link);
	}
	const testMod = path.join(mods, "cybersyn2-tests");
	fs.cpSync(__dirname, testMod, { recursive: true });
	const modRoot = path.join(repo, "mods", "cybersyn2");
	const sources = {};
	for (const directory of ["scripts", "lib", "migrations"]) {
		collectSources(path.join(modRoot, directory), directory, sources);
	}
	sources.settings = fs.readFileSync(path.join(modRoot, "settings.lua"), "utf8");
	collectSources(path.join(__dirname, "pure-lua"), "pure-lua", sources);
	fs.writeFileSync(
		path.join(testMod, "generated-sources.lua"),
		`return {\n${Object.entries(sources)
			.map(([name, source]) => `[ ${luaString(name)} ] = ${luaString(source)},`)
			.join("\n")}\n}\n`,
	);
	fs.writeFileSync(
		path.join(mods, "mod-list.json"),
		JSON.stringify({
			mods: [
				...["base", "0-things", "cybersyn2", "cybersyn2-tests"].map(
					(name) => ({ name, enabled: true }),
				),
				...["quality", "space-age", "elevated-rails", "recycler"].map(
					(name) => ({ name, enabled: false }),
				),
			],
		}),
	);
	const config = path.join(root, "config.ini");
	fs.writeFileSync(config, `[path]\nread-data=${data}\nwrite-data=${userdata}\n`);
	const result = spawnSync(
		factorio,
		[
			"--config",
			config,
			"--mod-directory",
			mods,
			"--test-scenario",
			"cybersyn2-tests/tests",
			"--test-ticks",
			ticksArg,
			"--test-arg",
			selector,
		],
		{ encoding: "utf8" },
	);
	if (result.error) throw result.error;
	const logPath = path.join(userdata, "factorio-current.log");
	if (!fs.existsSync(logPath)) {
		throw new Error(`Factorio produced no log (exit code ${result.status})`);
	}
	const log = fs.readFileSync(logPath, "utf8").split(/\r?\n/);
	for (const line of log) {
		if (/CS2 TEST (PASS|FAIL|COMPLETE)/.test(line)) console.log(line);
	}
	if (
		result.status !== 0 ||
		!log.some((line) => line.endsWith(`CS2 TEST COMPLETE ${selector}`))
	) {
		console.error(
			log
				.filter((line) => !/CS2 TEST (PASS|FAIL|COMPLETE)/.test(line))
				.slice(-40)
				.join("\n"),
		);
		throw new Error(`Factorio test failed or timed out (exit code ${result.status})`);
	}
} finally {
	for (const link of links) fs.unlinkSync(link);
	fs.rmSync(root, { recursive: true, force: true });
}
