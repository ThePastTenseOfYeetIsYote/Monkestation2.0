#!/usr/bin/env node
// lua.mjs: runs Lua in a local game server through its Lua world topic (/datum/world_topic/lua).
// No Lua editor, client, CDP or admin login needed; the server only answers 127.0.0.1.
//
//   node tools/lua_agent/lua.mjs -e '<lua>'          run code
//   node tools/lua_agent/lua.mjs <file.lua | ->      run a file, or stdin
//   node tools/lua_agent/lua.mjs poll [--since N]    later output of the state (sleeping tasks, timers, signal handlers)
//   node tools/lua_agent/lua.mjs info | states | reset
//   node tools/lua_agent/lua.mjs call ACTION [JSON]  any topic action (snapshot, find, mobs, logs, mark, selftest, ...), reply printed as JSON
//
// Options:
//   --state NAME   Lua state (default "agent"). New states get the globals SS13 and agent (lua/agent.lua).
//   --wait SECONDS after the run, keep printing output while the state has sleeping or yielded tasks
//   --port N       DreamDaemon's port (default: $LUA_AGENT_PORT, else found from the running dreamdaemon.exe)
//   --host HOST    default 127.0.0.1
//   --json         print the raw JSON reply
//
// Output: every print, runtime and error of the run in order, then "=> status: return values".
// Exit code: 0 finished, 1 Lua error, 2 no server / bad reply, 3 tasks still sleeping or yielded.

import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { jsonQuery, topic, MAX_QUERY_BYTES } from "./topic.mjs";

const USAGE = "usage: lua.mjs [-e CODE | FILE | - | poll | info | states | reset | call ACTION [JSON]] [--state NAME] [--wait S] [--port N] [--host H] [--json]";

export function parseArgs(argv) {
  const opt = { command: "run", code: null, file: null, state: "agent", wait: 0, port: null, host: "127.0.0.1", json: false, since: null, action: null, callFields: "{}" };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    const value = () => {
      if (i + 1 >= argv.length) throw new Error(`${arg} needs a value\n${USAGE}`);
      return argv[++i];
    };
    if (arg === "-e") opt.code = value();
    else if (arg === "--state") opt.state = value();
    else if (arg === "--wait") opt.wait = Number(value());
    else if (arg === "--port") opt.port = Number(value());
    else if (arg === "--host") opt.host = value();
    else if (arg === "--since") opt.since = Number(value());
    else if (arg === "--json") opt.json = true;
    else if (arg === "call") {
      opt.command = "call";
      opt.action = value();
      opt.callFields = i + 1 < argv.length && !argv[i + 1].startsWith("--") ? value() : "{}";
    } else if (["poll", "info", "states", "reset"].includes(arg)) opt.command = arg;
    else if (arg === "-h" || arg === "--help") throw new Error(USAGE);
    else if (!arg.startsWith("--") && opt.file == null) opt.file = arg;
    else throw new Error(`unknown argument ${arg}\n${USAGE}`);
  }
  if (opt.command === "run" && opt.code == null && opt.file == null) throw new Error(USAGE);
  return opt;
}

/** TCP ports dreamdaemon.exe listens on, from tasklist + netstat (Windows only). */
export function findDreamDaemonPorts() {
  if (process.platform !== "win32") return [];
  let tasks, netstat;
  try {
    tasks = execFileSync("tasklist", ["/fo", "csv", "/nh"], { encoding: "utf8" });
    netstat = execFileSync("netstat", ["-ano", "-p", "TCP"], { encoding: "utf8" });
  } catch {
    return [];
  }
  const pids = new Set();
  for (const line of tasks.split(/\r?\n/)) {
    const cells = line.split('","').map(cell => cell.replace(/^"|"$/g, ""));
    if (/^(dreamdaemon|dd)\.exe$/i.test(cells[0] ?? "")) pids.add(cells[1]);
  }
  const ports = [];
  for (const line of netstat.split(/\r?\n/)) {
    const cols = line.trim().split(/\s+/);
    if (cols[0] !== "TCP" || cols[3] !== "LISTENING" || !pids.has(cols[4])) continue;
    const port = Number(cols[1].slice(cols[1].lastIndexOf(":") + 1));
    if (port && !ports.includes(port)) ports.push(port);
  }
  return ports;
}

/**
 * Splits `code` into pieces whose upload queries fit one topic packet. Pieces are cut by characters and measured
 * as the encoded query, so non-ASCII code (which percent-encodes to more bytes) gets smaller pieces.
 */
export function splitForUpload(code, id, limit = MAX_QUERY_BYTES - 1024) {
  const pieces = [];
  let start = 0;
  let size = 30000;
  while (start < code.length) {
    let piece = code.slice(start, start + size);
    while (Buffer.byteLength(jsonQuery("lua", "upload", { id, data: piece })) > limit) {
      size = Math.max(1, Math.floor(size * 0.7));
      piece = code.slice(start, start + size);
    }
    pieces.push(piece);
    start += piece.length;
  }
  return pieces;
}

/** One line per feed entry, as the run printed it. */
export function formatEntry(entry) {
  const status = entry.status;
  const repeats = entry.repeats ? ` (x${entry.repeats + 1})` : "";
  if (status === "print") return `${entry.message ?? ""}${repeats}`;
  if (status === "runtime") {
    const stack = Array.isArray(entry.stack) ? `\n  ${entry.stack.join("\n  ")}` : "";
    return `RUNTIME: ${entry.message} (${entry.file}:${entry.line})${stack}`;
  }
  if (status === "error" || status === "panic") return `ERROR (${entry.name ?? "?"})${entry.code ? ` [${entry.code}]` : ""}: ${entry.message}`;
  if (status === "event") return `EVENT ${entry.signal ?? "?"} from ${entry.source ?? "?"} args=${JSON.stringify(entry.args ?? null)}${entry.time != null ? ` (t=${entry.time})` : ""}`;
  if (status === "journal") return `JOURNAL ${entry.target ?? "?"}.${entry.var ?? "?"}: ${JSON.stringify(entry.old ?? null)} -> ${JSON.stringify(entry.new ?? null)}`;
  const values = entry.return_values?.length ? ` ${JSON.stringify(entry.return_values)}` : "";
  return `[${entry.name ?? "task"}] ${status}${values}${entry.message ? `: ${entry.message}` : ""}`;
}

const cursorFile = (port, state) => join(tmpdir(), "lua_agent", `${port}-${state.replace(/[^\w.-]/g, "_")}.cursor`);

function saveCursor(port, state, cursor) {
  try {
    mkdirSync(join(tmpdir(), "lua_agent"), { recursive: true });
    writeFileSync(cursorFile(port, state), String(cursor));
  } catch {}
}

function loadCursor(port, state) {
  try {
    return Number(readFileSync(cursorFile(port, state), "utf8")) || 0;
  } catch {
    return 0;
  }
}

async function main() {
  const opt = parseArgs(process.argv.slice(2));
  let ports = opt.port ? [opt.port] : process.env.LUA_AGENT_PORT ? [Number(process.env.LUA_AGENT_PORT)] : findDreamDaemonPorts();
  if (!ports.length) {
    console.error("no DreamDaemon port: is the server running? Pass --port or set LUA_AGENT_PORT.");
    return 2;
  }

  let port = null;
  const call = async (action, fields = {}) => {
    const query = jsonQuery("lua", action, fields);
    const candidates = port ? [port] : ports;
    let lastError;
    for (const candidate of candidates) {
      try {
        const raw = await topic(query, { host: opt.host, port: candidate, timeout: 600000 });
        if (raw == null) throw new Error(`port ${candidate} gave no reply: not this repo's server, or the lua topic is missing (old build)`);
        const reply = JSON.parse(raw);
        port = candidate;
        return reply;
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError;
  };

  const printReply = reply => {
    if (opt.json) {
      console.log(JSON.stringify(reply, null, 1));
      return;
    }
    for (const entry of reply.output ?? []) console.log(formatEntry(entry));
  };

  // prints every entry after `since`, following "more" until the state's feed is drained
  const drain = async since => {
    let cursor = since;
    for (;;) {
      const reply = await call("poll", { state: opt.state, since: cursor });
      if (!reply.ok) throw new Error(reply.error);
      printReply(reply);
      cursor = reply.cursor;
      if (!reply.more) return reply;
    }
  };

  if (opt.command === "info" || opt.command === "states" || opt.command === "reset") {
    const reply = await call(opt.command, { state: opt.state });
    console.log(JSON.stringify(reply, null, 1));
    return reply.ok ? 0 : 1;
  }

  if (opt.command === "call") {
    let fields = {};
    try {
      fields = JSON.parse(opt.callFields);
    } catch (error) {
      console.error(`call fields are not valid JSON: ${error.message}`);
      return 2;
    }
    const reply = await call(opt.action, fields);
    console.log(JSON.stringify(reply, null, 1));
    return reply.ok ? 0 : 1;
  }

  if (opt.command === "poll") {
    const reply = await drain(opt.since ?? loadCursor(port ?? ports[0], opt.state));
    saveCursor(port, opt.state, reply.cursor);
    return reply.sleeping || reply.yielded ? 3 : 0;
  }

  const code = opt.code ?? readFileSync(opt.file === "-" ? 0 : opt.file, "utf8");
  let fields = { state: opt.state, code };
  if (Buffer.byteLength(jsonQuery("lua", "run", fields)) > MAX_QUERY_BYTES - 1024) {
    const id = `${process.pid}-${Date.now()}`;
    for (const data of splitForUpload(code, id)) {
      const reply = await call("upload", { id, data });
      if (!reply.ok) throw new Error(reply.error);
    }
    fields = { state: opt.state, upload: id };
  }
  const reply = await call("run", fields);
  if (!reply.ok) {
    console.error(`lua topic: ${reply.error}`);
    return 2;
  }
  printReply(reply);
  let last = reply;
  if (reply.more) last = await drain(reply.cursor);
  if (!opt.json) {
    const values = reply.return_values?.length ? ` ${JSON.stringify(reply.return_values)}` : "";
    console.log(reply.status === "error" ? `=> error: ${reply.message}` : `=> ${reply.status}${values}`);
  }
  const deadline = Date.now() + opt.wait * 1000;
  while ((last.sleeping || last.yielded) && Date.now() < deadline) {
    await new Promise(resolve => setTimeout(resolve, 250));
    last = await drain(last.cursor);
  }
  saveCursor(port, opt.state, last.cursor);
  if (reply.status === "error" || reply.status === "panic") return 1;
  if (last.sleeping || last.yielded) {
    if (!opt.json) console.log(`(${last.sleeping} sleeping, ${last.yielded} yielded: \`lua.mjs poll --state ${opt.state}\` prints their output)`);
    return 3;
  }
  return 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main().then(
    code => process.exit(code),
    error => {
      console.error(error.message);
      process.exit(2);
    },
  );
}
