import { readFile } from "node:fs/promises";
import { WASI } from "node:wasi";

const wasi = new WASI({ version: "preview1", args: ["DazzleTests", "--testing-library", "swift-testing", "--no-parallel", ...process.argv.slice(3)], preopens: { "/strings": "build/strings" } });
const module = await WebAssembly.compile(await readFile(process.argv[2]));
const instance = await WebAssembly.instantiate(module, wasi.getImportObject());
process.exitCode = wasi.start(instance);
