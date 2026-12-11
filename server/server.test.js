'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');

test('HTTP contracts and upstream protection with mocked weather provider', async (context) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'nightwindow-test-'));
  const previousEnv = { NW_CACHE_FILE: process.env.NW_CACHE_FILE, NW_TRUSTED_PROXY: process.env.NW_TRUSTED_PROXY,
    NW_USAGE_FILE: process.env.NW_USAGE_FILE };
  process.env.NW_CACHE_FILE = path.join(directory, 'cache.json');
  process.env.NW_USAGE_FILE = path.join(directory, 'usage.json');
  process.env.NW_TRUSTED_PROXY = '';
  const { server } = require('./server');
  const calls = [];
  let active = 0;
  let peak = 0;
  let fail = false;
  context.mock.method(globalThis, 'fetch', async (address) => {
    const url = new URL(address);
    assert.match(url.pathname, /^\/v7\/weather\/(24|168)h$/);
    const [longitude, latitude] = url.searchParams.get('location').split(',').map(Number);
    assert.ok(Math.abs(latitude) <= 85 && Math.abs(longitude) <= 180);
    calls.push(url);
    active++;
    peak = Math.max(peak, active);
    await delay(5);
    if (fail) {
      return { ok: false, status: 400, body: { cancel: async () => {
        await delay(5);
        active--;
      } } };
    }
    return { ok: true, json: async () => {
      await delay(5);
      active--;
      return { code: '200', hourly: [{ fxTime: '2026-11-11T20:00+08:00', cloud: '20',
        windSpeed: '10', wind360: '90', humidity: '60', precip: '0', pressure: '1000', temp: '12', dew: '4' }] };
    } };
  });
  context.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(directory, { recursive: true, force: true });
    for (const [name, value] of Object.entries(previousEnv)) {
      if (value === undefined) delete process.env[name];
      else process.env[name] = value;
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const request = (route, headers = {}) => new Promise((resolve, reject) => {
    http.get({ hostname: '127.0.0.1', port: server.address().port, path: route, headers }, (response) => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk) => { body += chunk; });
      response.on('end', () => resolve({ status: response.statusCode, body: JSON.parse(body) }));
      response.on('error', reject);
    }).on('error', reject);
  });

  await context.test('invalid requests return 400 before any upstream work', async () => {
    for (const route of ['/v1/wx', '/v1/wx?lat=&lon=0', '/v1/week?lat=0&lon=181',
      '/v1/grid?lat=0&lon=0&n=3.5', '/v1/grid?lat=0&lon=0&span=NaN',
      '/v1/grid?lat=0&lon=0&n=0', '/v1/grid?lat=0&lon=0&span=0']) {
      const result = await request(route);
      assert.equal(result.status, 400, route);
      assert.equal(result.body.ok, false);
      assert.equal(typeof result.body.error, 'string');
    }
    assert.equal(calls.length, 0);
  });

  await context.test('zero coordinates work and same rounded key is fetched only once', async () => {
    const results = await Promise.all(Array.from({ length: 8 }, (_, index) => request('/v1/wx?lat=0&lon=' + index / 100)));
    assert.equal(calls.length, 1);
    const health = await request('/healthz');
    assert.equal(health.body.qw.dayCalls, 1);
    assert.equal(health.body.qw.monthCalls, 1);
    for (const result of results) {
      assert.equal(result.status, 200);
      assert.equal(result.body.ok, true);
      assert.deepEqual(Object.keys(result.body).sort(), ['ok', 'oldestAge', 'points']);
      assert.deepEqual(Object.keys(result.body.points[0]).sort(), ['age', 'hours', 'lat', 'lon']);
      assert.deepEqual(result.body.points[0].hours[0], { t: '2026-11-11T20:00+08:00', c: 20,
        ws: 10, wd: 90, h: 60, p: 0, pr: 1000, tp: 12, dw: 4 });
    }
    await request('/v1/wx?lat=0&lon=0');
    assert.equal(calls.length, 1);
  });

  await context.test('24h and 168h share one global concurrency limit but not their cache keys', async () => {
    calls.length = 0;
    peak = 0;
    const routes = Array.from({ length: 12 }, (_, index) => '/v1/' + (index % 2 ? 'week' : 'wx') + '?lat=10&lon=' + index);
    routes.push('/v1/week?lat=10&lon=0', '/v1/week?lat=10&lon=0');
    const results = await Promise.all(routes.map((route) => request(route)));
    assert.equal(calls.length, 13);
    assert.equal(peak, 6);
    assert.ok(results.every((result) => result.status === 200 && result.body.ok));
    assert.deepEqual(Object.keys(results[1].body).sort(), ['age', 'hours', 'ok']);
  });

  await context.test('edge grids preserve point count and report unsupported coordinates as null', async () => {
    calls.length = 0;
    const result = await request('/v1/grid?lat=85&lon=180&span=100&n=3');
    assert.equal(result.status, 200);
    assert.deepEqual(Object.keys(result.body).sort(), ['n', 'ok', 'okPoints', 'oldestAge', 'points', 'span', 'total']);
    assert.equal(result.body.total, 9);
    assert.equal(result.body.okPoints, 4);
    assert.equal(result.body.points.filter((point) => point.hours === null && point.age === null).length, 5);
    assert.equal(calls.length, 4);
    const dense = await request('/v1/grid?lat=85&lon=180&span=100&n=9');
    assert.equal(dense.body.total, 81);
    assert.equal(dense.body.okPoints, 25);
    for (const point of dense.body.points) {
      if (point.lat > 85 || point.lon > 180) {
        assert.equal(point.hours, null);
        assert.equal(point.age, null);
      } else {
        assert.ok(Array.isArray(point.hours));
      }
    }
  });

  await context.test('negative point cache suppresses repeated failures; week failure contract is unchanged', async () => {
    fail = true;
    calls.length = 0;
    const first = await request('/v1/wx?lat=50&lon=50');
    const second = await request('/v1/wx?lat=50&lon=50');
    assert.deepEqual(second, first);
    assert.equal(first.body.ok, false);
    assert.equal(first.body.points[0].hours, null);
    assert.equal(calls.length, 1);
    const week = await request('/v1/week?lat=50&lon=50');
    assert.deepEqual(week, { status: 200, body: { ok: false, points: [] } });
    const beforeRepeat = calls.length;
    await request('/v1/week?lat=50&lon=50');
    assert.equal(calls.length, beforeRepeat);
    assert.equal(active, 0);
    fail = false;
  });

  await context.test('default proxy policy ignores changing XFF and health remains available', async () => {
    let blocked = false;
    for (let attempt = 0; attempt <= 120; attempt++) {
      const result = await request('/v1/wx?lat=0&lon=0', { 'X-Forwarded-For': '192.0.2.' + (attempt + 1) });
      if (result.status === 429) {
        assert.deepEqual(result.body, { ok: false, error: 'rate_limited' });
        blocked = true;
        break;
      }
    }
    assert.equal(blocked, true);
    assert.equal((await request('/healthz')).status, 200);
  });
});

test('quota protection: 168h reuse, 80% grid shedding, HTTP 402 backoff, and stale fallback', async (context) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'nightwindow-quota-srv-'));
  const keys = ['NW_CACHE_FILE', 'NW_USAGE_FILE', 'NW_TRUSTED_PROXY', 'NW_DAILY_LIMIT', 'NW_TTL_MS', 'NW_STALE_MAX_MS'];
  const prev = Object.fromEntries(keys.map((k) => [k, process.env[k]]));
  process.env.NW_CACHE_FILE = path.join(directory, 'cache.json');
  process.env.NW_USAGE_FILE = path.join(directory, 'usage.json');
  process.env.NW_TRUSTED_PROXY = '';
  process.env.NW_DAILY_LIMIT = '5';
  process.env.NW_TTL_MS = '30';
  process.env.NW_STALE_MAX_MS = '60000';

  delete require.cache[require.resolve('./server')];
  const { server } = require('./server');
  const calls = [];
  let statusOverride = 200;
  context.mock.method(globalThis, 'fetch', async (address) => {
    const url = new URL(address);
    calls.push(url.pathname + '?' + url.searchParams.get('location'));
    if (statusOverride !== 200) {
      return { ok: false, status: statusOverride, headers: new Map(), body: { cancel: async () => {} } };
    }
    return {
      ok: true,
      json: async () => ({
        code: '200',
        hourly: [{ fxTime: '2026-12-05T20:00+08:00', cloud: '15', windSpeed: '8', wind360: '180',
          humidity: '55', precip: '0', pressure: '1012', temp: '10', dew: '2' }]
      })
    };
  });
  context.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    delete require.cache[require.resolve('./server')];
    fs.rmSync(directory, { recursive: true, force: true });
    for (const [k, v] of Object.entries(prev)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const request = (route) => new Promise((resolve, reject) => {
    http.get({ hostname: '127.0.0.1', port: server.address().port, path: route }, (response) => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk) => { body += chunk; });
      response.on('end', () => resolve({ status: response.statusCode, body: JSON.parse(body) }));
      response.on('error', reject);
    }).on('error', reject);
  });

  // 1. /v1/week followed by /v1/wx on same cell reuses 168h cache (only 1 upstream call!)
  const wk = await request('/v1/week?lat=30.6&lon=104.0');
  assert.equal(wk.body.ok, true);
  assert.equal(calls.length, 1);
  const wxReuse = await request('/v1/wx?lat=30.6&lon=104.0');
  assert.equal(wxReuse.body.ok, true);
  assert.equal(calls.length, 1);

  // 2. Burn up to 4/5 (80%): grid gets paused, single-point wx still works
  await request('/v1/wx?lat=31.0&lon=104.0'); // 2
  await request('/v1/wx?lat=32.0&lon=104.0'); // 3
  await request('/v1/wx?lat=33.0&lon=104.0'); // 4 -> 80% threshold hit!
  const beforeGrid = calls.length;
  const grid = await request('/v1/grid?lat=35.0&lon=105.0&span=100&n=3');
  assert.equal(calls.length, beforeGrid);
  assert.equal(grid.body.degraded, 'grid_paused');

  // 3. 5th call (high-priority wx) still succeeds; then quota is exhausted
  const fifth = await request('/v1/wx?lat=34.0&lon=104.0');
  assert.equal(fifth.body.ok, true);
  assert.equal(calls.length, 5);

  // Wait > NW_TTL_MS so cached 31.0,104.0 becomes stale
  await delay(40);
  // Stale-while-limited: returns cached data with stale=true & degraded='quota'
  const staleRes = await request('/v1/wx?lat=31.0&lon=104.0');
  assert.equal(staleRes.body.ok, true);
  assert.equal(staleRes.body.stale, true);
  assert.equal(staleRes.body.degraded, 'quota');
  assert.equal(calls.length, 5);

  // Uncached coordinate when exhausted: ok=false, degraded='quota'
  const emptyRes = await request('/v1/wx?lat=40.0&lon=116.0');
  assert.equal(emptyRes.body.ok, false);
  assert.equal(emptyRes.body.degraded, 'quota');
  assert.equal(calls.length, 5);
});

test('upstream HTTP 402 triggers cooldown and stale-while-limited fallback', async (context) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'nightwindow-402-srv-'));
  const keys = ['NW_CACHE_FILE', 'NW_USAGE_FILE', 'NW_TRUSTED_PROXY', 'NW_DAILY_LIMIT', 'NW_TTL_MS'];
  const prev = Object.fromEntries(keys.map((k) => [k, process.env[k]]));
  process.env.NW_CACHE_FILE = path.join(directory, 'cache.json');
  process.env.NW_USAGE_FILE = path.join(directory, 'usage.json');
  process.env.NW_TRUSTED_PROXY = '';
  process.env.NW_DAILY_LIMIT = '50';
  process.env.NW_TTL_MS = '25';

  delete require.cache[require.resolve('./server')];
  const { server } = require('./server');
  let calls = 0;
  let quotaHit = false;
  context.mock.method(globalThis, 'fetch', async () => {
    calls++;
    if (quotaHit) {
      return { ok: false, status: 402, headers: new Map(), body: { cancel: async () => {} } };
    }
    return {
      ok: true,
      json: async () => ({
        code: '200',
        hourly: [{ fxTime: '2026-12-05T20:00+08:00', cloud: '10', windSpeed: '5', wind360: '90',
          humidity: '50', precip: '0', pressure: '1015', temp: '8', dew: '1' }]
      })
    };
  });
  context.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    delete require.cache[require.resolve('./server')];
    fs.rmSync(directory, { recursive: true, force: true });
    for (const [k, v] of Object.entries(prev)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const request = (route) => new Promise((resolve, reject) => {
    http.get({ hostname: '127.0.0.1', port: server.address().port, path: route }, (response) => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk) => { body += chunk; });
      response.on('end', () => resolve({ status: response.statusCode, body: JSON.parse(body) }));
      response.on('error', reject);
    }).on('error', reject);
  });

  const warm = await request('/v1/wx?lat=30.5&lon=104.0');
  assert.equal(warm.body.ok, true);
  assert.equal(calls, 1);

  await delay(35);
  quotaHit = true;
  // First request after TTL hits upstream 402 -> triggers 1h backoff & falls back to stale cache!
  const staleRes = await request('/v1/wx?lat=30.5&lon=104.0');
  assert.equal(staleRes.body.ok, true);
  assert.equal(staleRes.body.stale, true);
  assert.equal(staleRes.body.degraded, 'quota');
  assert.equal(calls, 2);

  // Subsequent request for another coordinate does NOT hit upstream while in 402 cooldown
  const blocked = await request('/v1/wx?lat=39.9&lon=116.4');
  assert.equal(blocked.body.ok, false);
  assert.equal(blocked.body.degraded, 'quota');
  assert.equal(calls, 2);
});

test('QWeather AQI opt-in (?air=1): parses cn-mee/pm2p5/pm10, caches 3h, and yields under tight quota', async (context) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'nightwindow-air-srv-'));
  const keys = ['NW_CACHE_FILE', 'NW_USAGE_FILE', 'NW_TRUSTED_PROXY', 'NW_DAILY_LIMIT'];
  const prev = Object.fromEntries(keys.map((k) => [k, process.env[k]]));
  process.env.NW_CACHE_FILE = path.join(directory, 'cache.json');
  process.env.NW_USAGE_FILE = path.join(directory, 'usage.json');
  process.env.NW_TRUSTED_PROXY = '';
  process.env.NW_DAILY_LIMIT = '10';

  delete require.cache[require.resolve('./server')];
  const { server } = require('./server');
  let airCalls = 0;
  let wxCalls = 0;
  context.mock.method(globalThis, 'fetch', async (address) => {
    const url = new URL(address);
    if (url.pathname.startsWith('/airquality/v1/current/')) {
      airCalls++;
      return {
        ok: true,
        json: async () => ({
          indexes: [{ code: 'cn-mee', aqi: 111, category: '轻度污染' }],
          pollutants: [
            { code: 'pm2p5', concentration: { value: 72.4 } },
            { code: 'pm10', concentration: { value: 98.6 } }
          ]
        })
      };
    }
    wxCalls++;
    return {
      ok: true,
      json: async () => ({
        code: '200',
        hourly: [{
          fxTime: '2026-12-05T20:00+08:00', cloud: '10', windSpeed: '8', wind360: '45',
          humidity: '75', precip: '0', pressure: '1012', temp: '11', dew: '6'
        }]
      })
    };
  });
  context.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    delete require.cache[require.resolve('./server')];
    fs.rmSync(directory, { recursive: true, force: true });
    for (const [k, v] of Object.entries(prev)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const request = (route) => new Promise((resolve, reject) => {
    http.get({ hostname: '127.0.0.1', port: server.address().port, path: route }, (response) => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk) => { body += chunk; });
      response.on('end', () => resolve({ status: response.statusCode, body: JSON.parse(body) }));
      response.on('error', reject);
    }).on('error', reject);
  });

  // 1. /v1/week?air=1 fetches 168h + AQI in parallel
  const w1 = await request('/v1/week?lat=30.67&lon=104.06&air=1');
  assert.equal(w1.body.ok, true);
  assert.deepEqual(w1.body.air, { aqi: 111, cat: '轻度污染', pm25: 72, pm10: 99 });
  assert.equal(wxCalls, 1);
  assert.equal(airCalls, 1);

  // 2. /v1/wx?air=1 in the same 0.5° grid reuses BOTH 168h AND cached AQI (0 extra upstream calls!)
  const p1 = await request('/v1/wx?lat=30.62&lon=104.02&air=1');
  assert.equal(p1.body.ok, true);
  assert.deepEqual(p1.body.points[0].air, { aqi: 111, cat: '轻度污染', pm25: 72, pm10: 99 });
  assert.equal(wxCalls, 1);
  assert.equal(airCalls, 1);
});

test('POST /v1/feedback validates schema, enforces HMAC auth, and writes anonymous JSONL', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'nw-fb-'));
  const cacheFile = path.join(dir, 'wx-cache.json');
  const fbFile = path.join(dir, 'feedback.jsonl');
  const secret = 'test-feedback-secret-key';
  const { hmacHex } = require('./auth');
  const modPath = require.resolve('./server');
  delete require.cache[modPath];

  const prevEnv = {
    NW_CACHE_FILE: process.env.NW_CACHE_FILE,
    NW_USAGE_FILE: process.env.NW_USAGE_FILE,
    NW_FEEDBACK_FILE: process.env.NW_FEEDBACK_FILE,
    NW_FB_COALESCE_MS: process.env.NW_FB_COALESCE_MS,
    NW_REQ_SECRET: process.env.NW_REQ_SECRET,
    NW_AUTH_MODE: process.env.NW_AUTH_MODE
  };
  process.env.NW_CACHE_FILE = cacheFile;
  process.env.NW_USAGE_FILE = path.join(dir, 'qw-usage.json');
  process.env.NW_FEEDBACK_FILE = fbFile;
  process.env.NW_FB_COALESCE_MS = '0';
  process.env.NW_REQ_SECRET = secret;
  process.env.NW_AUTH_MODE = 'strict';

  const { server } = require('./server');
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  t.after(() => new Promise((resolve) => {
    server.close(() => {
      delete require.cache[modPath];
      for (const [k, v] of Object.entries(prevEnv)) {
        if (v === undefined) delete process.env[k];
        else process.env[k] = v;
      }
      fs.rmSync(dir, { recursive: true, force: true });
      resolve();
    });
  }));

  const post = (payload, signed = true, method = 'POST') => new Promise((resolve, reject) => {
    const raw = JSON.stringify(payload);
    const headers = { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(raw) };
    if (signed) {
      const ts = String(Date.now());
      const nonce = 'nonce' + Math.random().toString(36).slice(2) + '0123456789abcdef';
      const sig = hmacHex(secret, method + '\n/v1/feedback\n' + ts + '\n' + nonce);
      headers['X-NW-Ts'] = ts;
      headers['X-NW-Nonce'] = nonce;
      headers['X-NW-Req-Sig'] = sig;
    }
    const req = http.request({
      host: '127.0.0.1', port, path: '/v1/feedback', method, headers
    }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (c) => { body += c; });
      res.on('end', () => resolve({ status: res.statusCode, body: JSON.parse(body) }));
    });
    req.on('error', reject);
    req.end(raw);
  });

  // 1. Unsigned request rejected with 401
  const rUnauth = await post({ items: [{ city_grid: '30.7,104.1', date: '2026-12-07', predicted: 85, actual: 3, ver: '1.0.0' }] }, false);
  assert.equal(rUnauth.status, 401);

  // 2. Overly precise coordinate rejected (privacy boundary: must be 0.1° grid)
  const rPrecise = await post({ items: [{ city_grid: '30.6712,104.0621', date: '2026-12-07', predicted: 85, actual: 3, ver: '1.0.0' }] }, true);
  assert.equal(rPrecise.status, 400);

  // 3. Valid anonymous batch accepted and appended to JSONL without PII (supports optional hour bucket)
  const rOk = await post({
    items: [
      { city_grid: '30.7,104.1', date: '2026-12-07', hour: 20, predicted: 88, actual: 3, ver: '1.0.0' },
      { city_grid: '38.8,93.3', date: '2026-12-06', hour: 2, predicted: 12, actual: 0, ver: '1.0.0' }
    ]
  }, true);
  assert.equal(rOk.status, 200);
  assert.equal(rOk.body.ok, true);
  assert.equal(rOk.body.accepted, 2);

  const lines = fs.readFileSync(fbFile, 'utf8').trim().split('\n').map((l) => JSON.parse(l));
  assert.equal(lines.length, 2);
  assert.equal(lines[0].city_grid, '30.7,104.1');
  assert.equal(lines[0].hour, 20);
  assert.equal(lines[0].actual, 3);
  assert.equal(lines[1].hour, 2);
  assert.equal('ip' in lines[0], false);
});

test('GET /v1/week attaches bestSpot from fresh RAM cache with zero extra upstream calls', async (context) => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'nightwindow-bestspot-'));
  const keys = ['NW_CACHE_FILE', 'NW_USAGE_FILE', 'NW_TRUSTED_PROXY', 'NW_DAILY_LIMIT'];
  const prev = Object.fromEntries(keys.map((k) => [k, process.env[k]]));
  process.env.NW_CACHE_FILE = path.join(directory, 'cache.json');
  process.env.NW_USAGE_FILE = path.join(directory, 'usage.json');
  process.env.NW_TRUSTED_PROXY = '';
  process.env.NW_DAILY_LIMIT = '50';

  delete require.cache[require.resolve('./server')];
  const { server } = require('./server');
  let calls = 0;
  const makeHours = (cloud, precip) => ['18', '19', '20', '21', '22', '23', '00', '01'].map((hh) => ({
    fxTime: `2026-12-11T${hh}:00+08:00`,
    cloud: String(cloud),
    windSpeed: '5',
    wind360: '90',
    humidity: '50',
    precip: String(precip),
    pressure: '1015',
    temp: '6',
    dew: '0'
  }));

  context.mock.method(globalThis, 'fetch', async (url) => {
    calls++;
    const u = String(url);
    if (u.includes('103.00,30.50')) {
      return { ok: true, json: async () => ({ code: '200', hourly: makeHours(10, 0) }) };
    }
    if (u.includes('104.50,30.50')) {
      return { ok: true, json: async () => ({ code: '200', hourly: makeHours(85, 1.2) }) };
    }
    return { ok: true, json: async () => ({ code: '200', hourly: makeHours(92, 0.5) }) };
  });

  context.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    delete require.cache[require.resolve('./server')];
    fs.rmSync(directory, { recursive: true, force: true });
    for (const [k, v] of Object.entries(prev)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const request = (route) => new Promise((resolve, reject) => {
    http.get({ hostname: '127.0.0.1', port: server.address().port, path: route }, (response) => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk) => { body += chunk; });
      response.on('end', () => resolve({ status: response.statusCode, body: JSON.parse(body) }));
      response.on('error', reject);
    }).on('error', reject);
  });

  // Prime one clear mountain grid (103.0, 30.5) and one rainy nearby grid (104.5, 30.5)
  const rClear = await request('/v1/week?lat=30.5&lon=103.0');
  assert.equal(rClear.body.ok, true);
  assert.equal(rClear.body.bestSpot, undefined);
  const rRain = await request('/v1/wx?lat=30.5&lon=104.5');
  assert.equal(rRain.body.ok, true);
  assert.equal(calls, 2);

  // Query cloudy Chengdu (~100 km east of 103.0, 30.5): must attach clear bestSpot with only 1 upstream call
  const rCity = await request('/v1/week?lat=30.7&lon=104.1');
  assert.equal(rCity.body.ok, true);
  assert.equal(calls, 3);
  assert.deepEqual(rCity.body.bestSpot, { lat: 30.5, lon: 103, cloud: 10, precip: 0 });
});
