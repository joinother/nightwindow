'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const { createAuthGuard, hmacHex } = require('./auth');

test('HMAC request auth verifies valid requests and blocks tampering, replay, and expiry', () => {
  let current = 1796400000000;
  const secret = 'test-secret-0123456789abcdef';
  const guard = createAuthGuard({ reqSecret: secret, authMode: 'strict', now: () => current });

  const path = '/v1/wx?lat=30.670&lon=104.060';
  const nonce = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';
  const ts = String(current);
  const sig = hmacHex(secret, `GET\n${path}\n${ts}\n${nonce}`);

  // Missing headers rejected in strict mode
  assert.deepEqual(guard.verifyRequest({ method: 'GET', headers: {} }, path),
    { ok: false, error: 'missing_auth' });

  // Valid request passes
  assert.deepEqual(guard.verifyRequest({
    method: 'GET',
    headers: { 'x-nw-ts': ts, 'x-nw-nonce': nonce, 'x-nw-req-sig': sig }
  }, path), { ok: true, mode: 'verified' });

  // Replay of same nonce is blocked
  assert.deepEqual(guard.verifyRequest({
    method: 'GET',
    headers: { 'x-nw-ts': ts, 'x-nw-nonce': nonce, 'x-nw-req-sig': sig }
  }, path), { ok: false, error: 'replay_detected' });

  // Tampering any query coordinate invalidates signature
  const nonce2 = 'ffffffffffffffff0000000000000001';
  const sig2 = hmacHex(secret, `GET\n${path}\n${ts}\n${nonce2}`);
  assert.deepEqual(guard.verifyRequest({
    method: 'GET',
    headers: { 'x-nw-ts': ts, 'x-nw-nonce': nonce2, 'x-nw-req-sig': sig2 }
  }, '/v1/wx?lat=30.671&lon=104.060'), { ok: false, error: 'bad_sig' });

  // Expired timestamp is rejected
  const staleTs = String(current - 6 * 60 * 1000);
  const nonce3 = '11111111111111112222222222222222';
  const sig3 = hmacHex(secret, `GET\n${path}\n${staleTs}\n${nonce3}`);
  assert.deepEqual(guard.verifyRequest({
    method: 'GET',
    headers: { 'x-nw-ts': staleTs, 'x-nw-nonce': nonce3, 'x-nw-req-sig': sig3 }
  }, path), { ok: false, error: 'expired_ts' });
});

test('compat mode allows unsigned legacy requests while still blocking tampered signatures', () => {
  const current = 1796400000000;
  const guard = createAuthGuard({ reqSecret: 'sec', authMode: 'compat', now: () => current });
  assert.deepEqual(guard.verifyRequest({ method: 'GET', headers: {} }, '/v1/wx?lat=1&lon=2'),
    { ok: true, mode: 'compat_unsigned' });
  assert.deepEqual(guard.verifyRequest({
    method: 'GET',
    headers: { 'x-nw-ts': String(current), 'x-nw-nonce': 'abcdef0123456789', 'x-nw-req-sig': '0'.repeat(64) }
  }, '/v1/wx?lat=1&lon=2'), { ok: false, error: 'bad_sig' });
});

test('ECDSA P-256 response signature detects any body or timestamp tampering', () => {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const priB64 = Buffer.from(privateKey.export({ type: 'pkcs8', format: 'pem' })).toString('base64');
  const guard = createAuthGuard({ signPrivateKey: priB64, now: () => 1796400000123 });

  const body = JSON.stringify({ ok: true, points: [{ lat: 30.67, lon: 104.06 }] });
  const headers = guard.signResponse(body);
  assert.equal(headers['X-NW-Res-Ts'], '1796400000123');
  assert.ok(headers['X-NW-Res-Sig'].length > 60);

  const verify = (ts, payload) => crypto.verify(
    'sha256',
    Buffer.from(ts + '\n' + payload, 'utf8'),
    publicKey,
    Buffer.from(headers['X-NW-Res-Sig'], 'base64')
  );
  assert.equal(verify(headers['X-NW-Res-Ts'], body), true);
  assert.equal(verify(headers['X-NW-Res-Ts'], body.replace('30.67', '30.68')), false);
  assert.equal(verify('1796400000124', body), false);
});
