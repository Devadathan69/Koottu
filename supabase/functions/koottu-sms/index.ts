// Supabase Send SMS hook. Auth alone generates, verifies and expires each OTP.
// The gateway does not require a user JWT. Verify the signed bytes before JSON.
type Config = {
  inboundSecret: string;
  outboundSecret: string;
  url: string;
  send?: typeof fetch;
};

const encoder = new TextEncoder();
const lifetime = 300;
const maxBytes = 64 * 1024;
const endpoint = /^https:\/\/api\.minimoth\.dev\/v1\/hooks\/supabase\/(?:test|live)\/[A-Za-z0-9_-]+$/;

function keyBytes(secret: string) {
  const match = /^(?:v1,)?whsec_([A-Za-z0-9+/]+={0,2})$/.exec(secret);
  if (!match) throw Error();
  const bytes = atob(match[1]);
  if (bytes.length < 24) throw Error();
  return Uint8Array.from(bytes, c => c.charCodeAt(0));
}

function hmac(bytes: Uint8Array<ArrayBuffer>, use: "sign" | "verify") {
  return crypto.subtle.importKey("raw", bytes, { name: "HMAC", hash: "SHA-256" }, false, [use]);
}

async function readBody(req: Request) {
  if (!req.body || Number(req.headers.get("content-length")) > maxBytes) throw Error();
  const reader = req.body.getReader();
  const raw = new Uint8Array(maxBytes);
  let offset = 0;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) return raw.subarray(0, offset);
    if (offset + value.length > maxBytes) {
      await reader.cancel();
      throw Error();
    }
    raw.set(value, offset);
    offset += value.length;
  }
}

function signedBytes(id: string, timestamp: string, body: Uint8Array) {
  const prefix = encoder.encode(id + "." + timestamp + ".");
  const bytes = new Uint8Array(prefix.length + body.length);
  bytes.set(prefix);
  bytes.set(body, prefix.length);
  return bytes;
}

async function authentic(key: CryptoKey, signatures: string, data: Uint8Array<ArrayBuffer>) {
  // Standard Webhooks uses spaces. Supabase may join rotated signatures with ", ".
  for (const entry of signatures.split(/,?\s+/).slice(0, 5)) {
    if (!/^v1,[A-Za-z0-9+/]{43}=$/.test(entry)) continue;
    const sig = Uint8Array.from(atob(entry.slice(3)), c => c.charCodeAt(0));
    if (await crypto.subtle.verify("HMAC", key, sig, data)) return true;
  }
  return false;
}

function india(value: unknown) {
  if (value == null || value === "") return null;
  const match = typeof value === "string" && /^(?:\+?91)?([6-9]\d{9})$/.exec(value);
  if (!match) throw Error();
  return "+91" + match[1];
}

function delivery(raw: Uint8Array) {
  const { user, sms, metadata } = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(raw));
  if (metadata?.name != null && metadata.name !== "send-sms") throw Error();
  if (typeof sms?.otp !== "string" || !/^\d{6}$/.test(sms.otp)) throw Error();
  // First link has only new_phone. Login may still have a stale pending change.
  const phones = new Set([india(user.phone), india(user.new_phone)].filter(Boolean));
  const target = india(sms.phone);
  const phone = target ?? (phones.size === 1 ? [...phones][0] : null);
  if (!phone || !phones.has(phone)) throw Error();
  // No email, user-supplied metadata, session or other Auth fields leave the project.
  return JSON.stringify({ user: { phone }, sms: { phone, otp: sms.otp } });
}

function failure(message: string, http_code = 503) {
  // Supabase inspects the error envelope on a JSON 200. Never echo upstream data.
  return Response.json({ error: { http_code, message } });
}

async function forward(config: Config, key: CryptoKey, id: string, time: string, body: string) {
  try {
    const bytes = signedBytes(id, time, encoder.encode(body));
    const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, bytes));
    const result = await (config.send ?? fetch)(config.url, {
      method: "POST", redirect: "error", signal: AbortSignal.timeout(3200),
      headers: {
        "content-type": "application/json",
        "webhook-id": id,
        "webhook-timestamp": time,
        "webhook-signature": "v1," + btoa(String.fromCharCode(...mac)),
      },
      body,
    });
    if (result.status === 204) return true;
    if (result.status !== 200 && result.status !== 202) {
      await result.body?.cancel();
      return false;
    }
    const response = await result.json();
    return response != null && typeof response === "object" && !Array.isArray(response)
      && !response.error && response.success !== false && response.ok !== false;
  } catch {
    // The provider may already have received the message. Never retry an ambiguous send.
    return false;
  }
}

export function createHandler(config: Config) {
  // Coalesce retries within a warm isolate. Only keyed digests and outcomes are cached.
  const recent = new Map<string, { until: number; sent: Promise<boolean> }>();
  return async (req: Request) => {
    if (req.method !== "POST") return new Response(null, { status: 405 });
    const id = req.headers.get("webhook-id") ?? "";
    const time = req.headers.get("webhook-timestamp") ?? "";
    const now = Math.floor(Date.now() / 1000);
    const reject = () => new Response(null, { status: 401 });
    if (!/^[\w-]{1,128}$/.test(id) || !/^\d{10}$/.test(time)
        || Math.abs(now - Number(time)) > lifetime) return reject();
    let incoming, outgoing;
    try {
      if (!endpoint.test(config.url)) throw Error();
      const first = keyBytes(config.inboundSecret);
      const second = keyBytes(config.outboundSecret);
      if (first.toString() === second.toString()) throw Error();
      incoming = await hmac(first, "verify");
      outgoing = await hmac(second, "sign");
    } catch {
      return failure("SMS hook configuration unavailable");
    }
    let raw;
    try {
      raw = await readBody(req);
      const signatures = req.headers.get("webhook-signature") ?? "";
      if (!await authentic(incoming, signatures, signedBytes(id, time, raw))) return reject();
    } catch {
      return reject();
    }
    let body;
    try {
      body = delivery(raw);
    } catch {
      return failure("Invalid SMS destination or code format", 400);
    }

    // Auth may give the same signed payload a new webhook-id on transport retry.
    const tag = new Uint8Array(await crypto.subtle.sign("HMAC", outgoing, raw));
    const fingerprint = btoa(String.fromCharCode(...tag));
    for (const [key, entry] of recent) if (entry.until < now) recent.delete(key);
    let entry = recent.get(fingerprint);
    if (!entry) {
      if (recent.size >= 2048) return failure("SMS hook busy");
      entry = { until: Number(time) + lifetime + 5, sent: forward(config, outgoing, id, time, body) };
      recent.set(fingerprint, entry);
    }
    if (!await entry.sent) return failure("SMS delivery unavailable");
    return new Response(null, { status: 204 });
  };
}

if (typeof Deno !== "undefined") {
  Deno.serve(createHandler({
    inboundSecret: Deno.env.get("KOOTTU_SMS_HOOK_SECRET") ?? "",
    outboundSecret: Deno.env.get("KOOTTU_MINIMOTH_SECRET") ?? "",
    url: Deno.env.get("KOOTTU_MINIMOTH_URL") ?? "",
  }));
}
