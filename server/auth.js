'use strict';

const crypto = require('node:crypto');
const { ExpiringCache } = require('./limits');

const MAX_SKEW_MS = 5 * 60 * 1000;
const NONCE_RE = /^[A-Za-z0-9_-]{16,64}$/;
const HEX64_RE = /^[a-f0-9]{64}$/i;

function parsePrivateKey(raw = '') {
  const trimmed = String(raw || '').trim();
  if (!trimmed) return null;
  const pem = trimmed.includes('BEGIN ') ? trimmed.replace(/\\n/g, '\n')
    : Buffer.from(trimmed, 'base64').toString('utf8');
  return crypto.createPrivateKey(pem);
}

function hmacHex(secret, message) {
  return crypto.createHmac('sha256', secret).update(message, 'utf8').digest('hex');
}

function safeEqualHex(a, b) {
  if (!HEX64_RE.test(a) || !HEX64_RE.test(b)) return false;
  const ba = Buffer.from(a.toLowerCase(), 'hex');
  const bb = Buffer.from(b.toLowerCase(), 'hex');
  return ba.length === bb.length && crypto.timingSafeEqual(ba, bb);
}

function createAuthGuard({
  reqSecret = '',
  authMode = 'strict',
  signPrivateKey = null,
  maxSkewMs = MAX_SKEW_MS,
  maxNonces = 16384,
  now = Date.now
} = {}) {
  const secret = String(reqSecret || '').trim();
  const mode = authMode === 'compat' ? 'compat' : 'strict';
  const priKey = typeof signPrivateKey === 'string' ? parsePrivateKey(signPrivateKey) : signPrivateKey;
  const seenNonces = new ExpiringCache(maxNonces, maxSkewMs, true, now);

  function verifyRequest(req, rawPathAndQuery) {
    if (!secret) return { ok: true, mode: 'disabled' };
    const tsRaw = req.headers['x-nw-ts'];
    const nonce = req.headers['x-nw-nonce'];
    const sig = req.headers['x-nw-req-sig'];

    if (!tsRaw && !nonce && !sig) {
      if (mode === 'compat') return { ok: true, mode: 'compat_unsigned' };
      return { ok: false, error: 'missing_auth' };
    }
    if (typeof tsRaw !== 'string' || typeof nonce !== 'string' || typeof sig !== 'string') {
      return { ok: false, error: 'bad_auth_headers' };
    }
    if (!/^\d{10,16}$/.test(tsRaw)) {
      return { ok: false, error: 'bad_ts' };
    }
    const ts = Number(tsRaw);
    if (!Number.isSafeInteger(ts) || Math.abs(now() - ts) > maxSkewMs) {
      return { ok: false, error: 'expired_ts' };
    }
    if (!NONCE_RE.test(nonce)) {
      return { ok: false, error: 'bad_nonce' };
    }
    if (seenNonces.get(nonce)) {
      return { ok: false, error: 'replay_detected' };
    }
    const method = (req.method || 'GET').toUpperCase();
    const payload = method + '\n' + rawPathAndQuery + '\n' + tsRaw + '\n' + nonce;
    const expected = hmacHex(secret, payload);
    if (!safeEqualHex(expected, sig)) {
      return { ok: false, error: 'bad_sig' };
    }
    seenNonces.set(nonce, true);
    return { ok: true, mode: 'verified' };
  }

  function signResponse(rawBody) {
    if (!priKey) return {};
    const ts = String(now());
    const sig = crypto.sign('sha256', Buffer.from(ts + '\n' + rawBody, 'utf8'), priKey).toString('base64');
    return {
      'X-NW-Res-Ts': ts,
      'X-NW-Res-Sig': sig
    };
  }

  function status() {
    return {
      reqAuth: secret.length > 0,
      mode: secret.length > 0 ? mode : 'disabled',
      resSign: Boolean(priKey)
    };
  }

  return { verifyRequest, signResponse, status };
}

module.exports = { createAuthGuard, parsePrivateKey, hmacHex };
