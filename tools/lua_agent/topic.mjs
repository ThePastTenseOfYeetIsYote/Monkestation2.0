// BYOND world topic client: sends "?query" to DreamDaemon's port the way world.Export() does and returns
// what world/Topic() returned. No dependencies.
//
// Packet (both directions): 0x00 0x83, payload length as uint16 big-endian, payload.
// Request payload: 5 zero bytes, the query text, a 0 byte.
// Reply payload: a type byte, then 0x06: a 0-terminated string, 0x2a: a float32 little-endian, 0x00: null.

import net from "node:net";

/** Biggest query that fits one packet: the length field is 16 bits and covers 5 zero bytes, the query and its 0 byte. */
export const MAX_QUERY_BYTES = 0xffff - 6;

export function encodeRequest(query) {
  const text = Buffer.from(query, "utf8");
  if (text.length > MAX_QUERY_BYTES) throw new Error(`topic query is ${text.length} bytes; one packet holds ${MAX_QUERY_BYTES}`);
  const packet = Buffer.alloc(4 + 5 + text.length + 1);
  packet.writeUInt16BE(0x0083, 0);
  packet.writeUInt16BE(5 + text.length + 1, 2);
  text.copy(packet, 9);
  return packet;
}

/**
 * Decodes a whole reply packet. Returns { done: false } while `buffer` is still short,
 * else { done: true, value } (string, number or null).
 */
export function decodeReply(buffer) {
  if (buffer.length < 4) return { done: false };
  if (buffer[0] !== 0x00 || buffer[1] !== 0x83) throw new Error(`not a topic reply (starts ${buffer.subarray(0, 2).toString("hex")})`);
  const size = buffer.readUInt16BE(2);
  if (buffer.length < 4 + size) return { done: false };
  if (size === 0) return { done: true, value: null };
  const type = buffer[4];
  const data = buffer.subarray(5, 4 + size);
  switch (type) {
    case 0x00:
      return { done: true, value: null };
    case 0x06: {
      const end = data.indexOf(0);
      return { done: true, value: data.subarray(0, end === -1 ? data.length : end).toString("utf8") };
    }
    case 0x2a:
      return { done: true, value: data.readFloatLE(0) };
    default:
      throw new Error(`unknown topic reply type 0x${type.toString(16)}`);
  }
}

/** Sends one topic and resolves with the reply value. */
export function topic(query, { host = "127.0.0.1", port, timeout = 30000 } = {}) {
  if (!port) return Promise.reject(new Error("no port"));
  const packet = encodeRequest(query.startsWith("?") ? query : `?${query}`);
  return new Promise((resolve, reject) => {
    const socket = net.connect({ host, port });
    let buffer = Buffer.alloc(0);
    let settled = false;
    const finish = (error, value) => {
      if (settled) return;
      settled = true;
      socket.destroy();
      if (error) reject(error);
      else resolve(value);
    };
    socket.setTimeout(timeout, () => finish(new Error(`no topic reply from ${host}:${port} within ${timeout} ms`)));
    socket.on("connect", () => socket.write(packet));
    socket.on("data", chunk => {
      buffer = Buffer.concat([buffer, chunk]);
      try {
        const reply = decodeReply(buffer);
        if (reply.done) finish(null, reply.value);
      } catch (error) {
        finish(error);
      }
    });
    socket.on("error", error => finish(error));
    socket.on("end", () => finish(new Error(`${host}:${port} closed the connection without a whole reply (${buffer.length} bytes)`)));
  });
}

/** `?<keyword>=<action>&format=json&json=<fields>`: the form /datum/world_topic/lua reads (TryRun merges the json field). */
export function jsonQuery(keyword, action, fields = {}) {
  return `?${encodeURIComponent(keyword)}=${encodeURIComponent(action)}&format=json&json=${encodeURIComponent(JSON.stringify(fields))}`;
}
