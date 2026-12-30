// node --test tools/lua_agent/
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import net from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { decodeReply, encodeRequest, jsonQuery, MAX_QUERY_BYTES, topic } from "../topic.mjs";
import { formatEntry, parseArgs, splitForUpload } from "../lua.mjs";

const LUA_MJS = fileURLToPath(new URL("../lua.mjs", import.meta.url));

function stringReply(text) {
  const data = Buffer.from(`${text}\0`, "utf8");
  const packet = Buffer.alloc(5 + data.length);
  packet.writeUInt16BE(0x0083, 0);
  packet.writeUInt16BE(1 + data.length, 2);
  packet[4] = 0x06;
  data.copy(packet, 5);
  return packet;
}

/** Reads one request packet from a socket and returns its query text. */
function readQuery(socket) {
  return new Promise(resolve => {
    let buffer = Buffer.alloc(0);
    socket.on("data", chunk => {
      buffer = Buffer.concat([buffer, chunk]);
      if (buffer.length >= 4 && buffer.length >= 4 + buffer.readUInt16BE(2)) {
        resolve(buffer.subarray(9, 4 + buffer.readUInt16BE(2) - 1).toString("utf8"));
      }
    });
  });
}

/** A fake DreamDaemon: answers each query with handler(query) and returns its port. */
async function fakeServer(t, handler, { splitReplies = false } = {}) {
  const server = net.createServer(async socket => {
    const reply = stringReply(await handler(await readQuery(socket)));
    if (!splitReplies) return socket.end(reply);
    // a reply arriving in pieces must still be read whole
    socket.write(reply.subarray(0, 3));
    setTimeout(() => socket.end(reply.subarray(3)), 20);
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  t.after(() => server.close());
  return server.address().port;
}

const fieldsOf = query => {
  const params = new URLSearchParams(query.slice(1));
  return { action: params.get("lua"), format: params.get("format"), ...JSON.parse(params.get("json")) };
};

test("a request packet holds the length, 5 zero bytes, the query and a 0 byte", () => {
  const packet = encodeRequest("?ping");
  assert.deepEqual([...packet], [0x00, 0x83, 0x00, 0x0b, 0, 0, 0, 0, 0, ...Buffer.from("?ping"), 0]);
  assert.throws(() => encodeRequest(`?${"x".repeat(MAX_QUERY_BYTES)}`), /one packet holds/);
});

test("replies decode as string, float or null, and wait for the whole packet", () => {
  const text = stringReply('{"ok":1,"msg":"héllo"}');
  assert.deepEqual(decodeReply(text.subarray(0, 6)), { done: false });
  assert.deepEqual(decodeReply(text), { done: true, value: '{"ok":1,"msg":"héllo"}' });
  const float = Buffer.from([0x00, 0x83, 0x00, 0x05, 0x2a, 0, 0, 0, 0]);
  float.writeFloatLE(2.5, 5);
  assert.deepEqual(decodeReply(float), { done: true, value: 2.5 });
  assert.deepEqual(decodeReply(Buffer.from([0x00, 0x83, 0x00, 0x00])), { done: true, value: null });
});

test("topic() sends the query and reads a reply that arrives in pieces", async t => {
  const port = await fakeServer(t, query => `got ${query}`, { splitReplies: true });
  assert.equal(await topic("lua=states&format=json", { port }), "got ?lua=states&format=json");
});

test("upload pieces fit one packet each and join back into the code, non-ASCII too", () => {
  const code = `print("ünïcödé ${"€".repeat(40000)}")\n`.repeat(3);
  const pieces = splitForUpload(code, "id-1");
  assert.ok(pieces.length > 1);
  assert.equal(pieces.join(""), code);
  for (const data of pieces) assert.ok(Buffer.byteLength(jsonQuery("lua", "upload", { id: "id-1", data })) <= MAX_QUERY_BYTES);
});

test("feed entries print as the run printed them", () => {
  assert.equal(formatEntry({ status: "print", message: "a\tb" }), "a\tb");
  assert.equal(formatEntry({ status: "print", message: "spam", repeats: 2 }), "spam (x3)");
  assert.equal(formatEntry({ status: "error", name: "input", message: "boom" }), "ERROR (input): boom");
  assert.equal(formatEntry({ status: "runtime", message: "bad", file: "a.dm", line: 3, stack: ["x", "y"] }), "RUNTIME: bad (a.dm:3)\n  x\n  y");
});

// runs lua.mjs with its own temp dir, so the saved poll cursors stay out of the real one
function runCli(t, args) {
  const temp = mkdtempSync(join(tmpdir(), "lua-agent-cli-"));
  t.after(() => rmSync(temp, { recursive: true, force: true }));
  return new Promise(resolve => {
    const env = { ...process.env, TEMP: temp, TMP: temp, TMPDIR: temp, LUA_AGENT_PORT: "" };
    const child = spawn(process.execPath, [LUA_MJS, ...args], { env });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", chunk => (stdout += chunk));
    child.stderr.on("data", chunk => (stderr += chunk));
    child.on("close", code => resolve({ code, stdout, stderr }));
  });
}

test("lua.mjs prints the run's output, fetches the rest when the reply was cut, and exits 0", async t => {
  const queries = [];
  const port = await fakeServer(t, query => {
    const fields = fieldsOf(query);
    queries.push(fields);
    if (fields.action === "run") {
      return JSON.stringify({
        ok: true, state: "agent", status: "finished", return_values: [7], output: [{ seq: 1, status: "print", message: "first" }],
        cursor: 1, more: true, sleeping: 0, yielded: 0,
      });
    }
    return JSON.stringify({ ok: true, state: "agent", output: [{ seq: 2, status: "print", message: "second" }], cursor: 3, sleeping: 0, yielded: 0 });
  });
  const result = await runCli(t, ["-e", "print('x')", "--port", String(port), "--state", `test-${process.pid}`]);
  assert.equal(result.stderr, "");
  assert.equal(result.code, 0);
  assert.equal(result.stdout, "first\nsecond\n=> finished [7]\n");
  assert.equal(queries[0].format, "json");
  assert.equal(queries[0].code, "print('x')");
  assert.deepEqual(queries.slice(1).map(q => [q.action, q.since]), [["poll", 1]]);
});

test("lua.mjs uploads code too long for one packet, then runs the upload", async t => {
  const received = { upload: "", run: null };
  const port = await fakeServer(t, query => {
    const fields = fieldsOf(query);
    if (fields.action === "upload") {
      received.upload += fields.data;
      return JSON.stringify({ ok: true, id: fields.id, length: received.upload.length });
    }
    received.run = fields;
    return JSON.stringify({ ok: true, state: "agent", status: "error", message: "boom", output: [], cursor: 0, sleeping: 0, yielded: 0 });
  });
  const code = `-- ${"a".repeat(100000)}\nreturn 1`;
  const dir = mkdtempSync(join(tmpdir(), "lua-agent-test-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, "big.lua"), code);
  const result = await runCli(t, [join(dir, "big.lua"), "--port", String(port), "--state", `test-${process.pid}`]);
  assert.equal(result.code, 1);
  assert.equal(result.stdout, "=> error: boom\n");
  assert.equal(received.upload, code);
  assert.equal(received.run.code, undefined);
  assert.ok(received.run.upload);
});

test("feed entries carry error codes, and event/journal entries print readably", () => {
  assert.equal(formatEntry({ status: "error", name: "input", message: "boom", code: "no_such_var" }), "ERROR (input) [no_such_var]: boom");
  assert.equal(formatEntry({ status: "error", name: "input", message: "boom" }), "ERROR (input): boom");
  assert.equal(
    formatEntry({ status: "event", signal: "atom_explode", source: "/obj/item [0x1]", args: [1], time: 42 }),
    "EVENT atom_explode from /obj/item [0x1] args=[1] (t=42)",
  );
  assert.equal(
    formatEntry({ status: "journal", target: "/obj/item [0x1]", var: "anchored", old: 0, new: 1 }),
    "JOURNAL /obj/item [0x1].anchored: 0 -> 1",
  );
});

test("oversized 0x00a0 replies decode best-effort and fail loudly otherwise", () => {
  const text = Buffer.from('{"ok":1}\0', "utf8");
  const packet = Buffer.alloc(4 + 1 + text.length);
  packet.writeUInt16BE(0x00a0, 0);
  packet.writeUInt16BE(1 + text.length, 2);
  packet[4] = 0x06;
  text.copy(packet, 5);
  assert.deepEqual(decodeReply(packet.subarray(0, 6)), { done: false });
  assert.deepEqual(decodeReply(packet), { done: true, value: '{"ok":1}' });
  const weird = Buffer.from([0x00, 0xa0, 0x00, 0x02, 0x99, 0x00]);
  assert.throws(() => decodeReply(weird), /oversized 0x00a0/);
});

test("parseArgs understands the call command", () => {
  const opt = parseArgs(["call", "snapshot", '{"ref":"[0x1]"}', "--port", "1234"]);
  assert.equal(opt.command, "call");
  assert.equal(opt.action, "snapshot");
  assert.equal(opt.callFields, '{"ref":"[0x1]"}');
  assert.equal(opt.port, 1234);
  assert.equal(parseArgs(["call", "selftest"]).callFields, "{}");
});

test("lua.mjs call sends the action with its JSON fields and prints the reply as JSON", async t => {
  const queries = [];
  const port = await fakeServer(t, query => {
    const fields = fieldsOf(query);
    queries.push(fields);
    return JSON.stringify({ ok: true, action: fields.action, echo: fields });
  });
  const result = await runCli(t, ["call", "mark", '{"name":"smoke"}', "--port", String(port)]);
  assert.equal(result.code, 0);
  assert.equal(result.stderr, "");
  const reply = JSON.parse(result.stdout);
  assert.equal(reply.action, "mark");
  assert.equal(reply.echo.name, "smoke");
  assert.equal(queries[0].action, "mark");
  const port2 = await fakeServer(t, () => JSON.stringify({ ok: false, error: "nope", code: "no_such_mark" }));
  const failed = await runCli(t, ["call", "sincemark", "--port", String(port2)]);
  assert.equal(failed.code, 1);
  assert.equal(JSON.parse(failed.stdout).code, "no_such_mark");
});
