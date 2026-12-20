const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const test = require("node:test");
const { executableFrom, findFactorio, libraryPaths, parseArgs } = require("./run");

const selected = process.env.CS2_RUNNER_TEST;
let matched = false;
function runnerTest(name, fn) {
	if (!selected || selected === name) {
		matched = true;
		test(name, fn);
	}
}

runnerTest("parses selectors and validates options", () => {
	assert.deepEqual(
		parseArgs(["--factorio", "install", "pure-doctor:case", "--ticks", "45"]),
		{ factorio: "install", selectors: ["pure-doctor:case"], ticks: "45" },
	);
	assert.throws(() => parseArgs(["--ticks", "0"]), /positive integer/);
	assert.throws(() => parseArgs(["--things"]), /Missing value/);
	assert.throws(() => parseArgs(["--unknown"]), /Unknown option/);
});

runnerTest("discovers Factorio in a secondary Steam library", (t) => {
	const root = fs.mkdtempSync(path.join(os.tmpdir(), "cs2-runner-test-"));
	t.after(() => fs.rmSync(root, { recursive: true, force: true }));
	const steam = path.join(root, "Steam");
	const library = path.join(root, "Steam Library");
	const installation = path.join(library, "steamapps", "common", "Factorio");
	const executable = path.join(
		installation, "bin", "x64", process.platform === "win32" ? "factorio.exe" : "factorio",
	);
	fs.mkdirSync(path.join(steam, "steamapps"), { recursive: true });
	fs.mkdirSync(path.dirname(executable), { recursive: true });
	fs.mkdirSync(path.join(installation, "data", "base"), { recursive: true });
	fs.writeFileSync(executable, "");
	fs.writeFileSync(path.join(installation, "data", "base", "info.json"), "{}");
	const escaped = library.replace(/\\/g, "\\\\").replace(/"/g, '\\"');
	fs.writeFileSync(
		path.join(steam, "steamapps", "libraryfolders.vdf"),
		`"libraryfolders" { "1" { "path" "${escaped}" } }`,
	);
	assert.deepEqual(libraryPaths(`"path" "${escaped}"`), [library]);
	assert.equal(findFactorio([steam]), fs.realpathSync(executable));
	assert.equal(executableFrom(installation), fs.realpathSync(executable));
	assert.equal(executableFrom(executable), fs.realpathSync(executable));
	assert.equal(executableFrom(path.join(root, "missing")), undefined);
});

runnerTest("rejects an invalid explicit Factorio path", () => {
	const result = spawnSync(process.execPath, [
		path.join(__dirname, "run.js"),
		"--factorio", path.join(os.tmpdir(), "cs2-nonexistent-factorio-install"),
	], { encoding: "utf8" });
	assert.notEqual(result.status, 0);
	assert.match(result.stderr, /Factorio installation not found/);
});

if (selected && !matched) throw new Error(`Unknown runner test: ${selected}`);
