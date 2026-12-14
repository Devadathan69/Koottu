import assert from 'node:assert/strict'
import { createHmac, randomBytes, randomUUID } from 'node:crypto'
import test from 'node:test'

// Only the injected fake transport can deliver a request in this test process.
globalThis.fetch = async () => { throw new Error('Network disabled in SMS tests') }
const { createHandler } = await import('../functions/koottu-sms/index.ts')

const inbound = randomBytes(32)
const outbound = randomBytes(32)
const secret = key => `v1,whsec_${key.toString('base64')}`
const url = 'https://api.minimoth.dev/v1/hooks/supabase/test/synthetic_hook-id'
const phone = '919000000001'
const otp = '001234'
const now = () => Math.floor(Date.now() / 1000)

function payload() {
  return {
    metadata: { uuid: randomUUID(), name: 'send-sms', ip_address: '192.0.2.5' },
    user: {
      id: randomUUID(), email: 'leader@example.invalid',
      user_metadata: { name: 'Private Name' }, phone: null, new_phone: phone,
    },
    sms: { phone, otp },
  }
}

function sign(key, id, timestamp, body) {
  const mac = createHmac('sha256', key).update(`${id}.${timestamp}.${body}`).digest('base64')
  return `v1,${mac}`
}

function signed(data, { key = inbound, id = randomUUID(), timestamp = now() } = {}) {
  // Whitespace matters. Verify the exact signed bytes before decoding the JSON.
  const body = JSON.stringify(data, null, 2)
  return new Request('https://example.invalid/functions/v1/koottu-sms', {
    method: 'POST', body,
    headers: {
      'content-type': 'application/json',
      'webhook-id': id,
      'webhook-timestamp': String(timestamp),
      'webhook-signature': sign(key, id, timestamp, body),
    },
  })
}

function relay(respond = () => Response.json({}), config = {}) {
  const calls = []
  const handler = createHandler({
    inboundSecret: secret(inbound), outboundSecret: secret(outbound), url, ...config,
    send: async (input, init) => {
      calls.push(new Request(input, init))
      return respond()
    },
  })
  return { calls, handler }
}

async function success(response) {
  if (response.status === 204) return
  assert.equal(response.status, 200)
  assert.deepEqual(await response.json(), {})
}

async function failure(response) {
  const text = await response.text()
  if (response.ok) {
    assert.equal(response.status, 200)
    assert.ok(JSON.parse(text).error?.message)
  }
  for (const value of [otp, phone, 'leader@example.invalid', 'synthetic_hook-id', 'provider-detail']) {
    assert.ok(!text.includes(value), 'The error must not echo personal or provider details')
  }
}

for (const [scenario, customize] of [
  ['link a number to an email account', () => {}],
  ['link with only a pending number on older hooks', data => { delete data.sms.phone }],
  ['sign in with a confirmed number', data => {
    data.user.phone = '+' + phone
    delete data.user.new_phone
  }],
  ['sign in with only the current number on older hooks', data => {
    data.user.phone = phone
    delete data.user.new_phone
    delete data.sms.phone
  }],
  ['use the signed login target despite a pending change', data => {
    data.user.phone = phone
    data.user.new_phone = '919000000002'
  }],
]) {
  test(scenario, async () => {
    const { calls, handler } = relay()
    const data = payload()
    customize(data)
    await success(await handler(signed(data)))
    assert.equal(calls.length, 1)
    const [request] = calls
    assert.equal(request.url, url)
    assert.equal(request.method, 'POST')
    assert.notEqual(request.redirect, 'follow')
    assert.match(request.headers.get('content-type'), /^application\/json/)
    const body = await request.text()
    assert.deepEqual(JSON.parse(body), {
      user: { phone: '+' + phone }, sms: { phone: '+' + phone, otp },
    })
    const id = request.headers.get('webhook-id')
    const timestamp = request.headers.get('webhook-timestamp')
    assert.ok(id)
    assert.ok(Math.abs(Number(timestamp) - now()) < 10)
    assert.equal(request.headers.get('webhook-signature'), sign(outbound, id, timestamp, body))
  })
}

for (const [scenario, customize, options] of [
  ['signature made with the downstream key', null, { key: outbound }],
  ['expired timestamp', null, { timestamp: now() - 600 }],
  ['future timestamp', null, { timestamp: now() + 600 }],
  ['invalid mobile', data => { data.user.new_phone = data.sms.phone = '915000000001' }],
  ['mismatched pending and SMS numbers', data => { data.sms.phone = '919000000002' }],
  ['ambiguous pending and current numbers', data => {
    data.user.phone = '919000000002'
    delete data.sms.phone
  }],
  ['short OTP', data => { data.sms.otp = '12345' }],
  ['non-numeric OTP', data => { data.sms.otp = '12345x' }],
  ['numeric OTP instead of a string', data => { data.sms.otp = 123456 }],
  ['wrong hook type', data => { data.metadata.name = 'send-email' }],
  ['oversized signed payload', data => { data.extra = 'x'.repeat(65536) }],
]) {
  test(`reject ${scenario} before dispatch`, async () => {
    const { calls, handler } = relay()
    const data = payload()
    customize?.(data)
    await failure(await handler(signed(data, options)))
    assert.equal(calls.length, 0)
  })
}

for (const [scenario, config] of [
  ['a lookalike host', { url: url.replace('.dev/', '.dev.example.invalid/') }],
  ['an arbitrary path', { url: url.replace('/hooks/supabase/', '/otp/send/') }],
  ['an insecure connection', { url: url.replace('https:', 'http:') }],
  ['identical signing keys', { outboundSecret: secret(inbound) }],
]) {
  test(`reject ${scenario} without sending`, async () => {
    const { calls, handler } = relay(undefined, config)
    await failure(await handler(signed(payload())))
    assert.equal(calls.length, 0)
  })
}

test('accept a rotated signature without forwarding either original signature', async () => {
  const { calls, handler } = relay()
  const request = signed(payload())
  const original = request.headers.get('webhook-signature')
  const old = sign(randomBytes(32), randomUUID(), now(), 'old')
  request.headers.set('webhook-signature', `${old}, ${original}`)
  await success(await handler(request))
  assert.equal(calls.length, 1)
  const forwarded = calls[0].headers.get('webhook-signature')
  assert.ok(!forwarded.includes(original) && !forwarded.includes(old))
})

test('reject a changed body even with otherwise valid signed headers', async () => {
  const original = signed(payload())
  const changed = new Request(original.url, {
    method: 'POST', headers: original.headers, body: (await original.text()) + ' ',
  })
  const { calls, handler } = relay()
  await failure(await handler(changed))
  assert.equal(calls.length, 0)
})

test('coalesce concurrent duplicate deliveries and re-signed Supabase retries', async () => {
  const { calls, handler } = relay(async () => {
    await new Promise(resolve => setTimeout(resolve, 20))
    return new Response(null, { status: 204 })
  })
  const data = payload()
  const request = signed(data)
  const duplicate = request.clone()
  const [first, second] = await Promise.all([handler(request), handler(duplicate)])
  await success(first)
  await success(second)
  // Supabase issues a new webhook-id for a retry of the same metadata.uuid.
  await success(await handler(signed(data)))
  assert.equal(calls.length, 1)
  await success(await handler(signed(payload())))
  assert.equal(calls.length, 2)
})

for (const [scenario, respond] of [
  ['422', () => Response.json({ detail: `provider-detail ${phone} ${otp}` }, { status: 422 })],
  ['redirect', () => Response.redirect('https://example.invalid/elsewhere')],
  ['network failure', () => { throw new Error(`provider-detail ${url} ${otp}`) }],
  ['200 with an error', () => Response.json({ error: { message: 'provider-detail' } })],
  ['invalid JSON', () => new Response('provider-detail')],
]) {
  test(`fail safely on downstream ${scenario}`, async () => {
    const { calls, handler } = relay(respond)
    const data = payload()
    await failure(await handler(signed(data)))
    await failure(await handler(signed(data)))
    assert.equal(calls.length, 1)
  })
}
