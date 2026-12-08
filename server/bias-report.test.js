'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const { buildRegionalBiasFromRecords, trimmedMean } = require('./build-regional-bias');
const { generateFeedbackReport, formatMarkdown } = require('./feedback-report');

test('Phase 2: trimmedMean suppresses extreme outliers cleanly', () => {
  const vals = [-90, 10, 12, 11, 13, 12, 10, 11, 12, 95];
  const m = trimmedMean(vals, 0.1);
  assert.ok(Math.abs(m - 11.375) < 0.01);
});

test('Phase 2: buildRegionalBiasFromRecords enforces since, minNights, minSamples, rev=2 dedup, and clamp [-15, 15]', () => {
  const nowMs = Date.parse('2027-01-15T12:00:00Z');
  const records = [];

  // 1) 内测旧数据（2026-12-07）必须被 since=2026-12-08 过滤
  for (let i = 0; i < 40; i++) {
    records.push({
      received: '2026-12-07',
      city_grid: '22.9,113.9',
      date: `2026-12-${String((i % 20) + 1).padStart(2, '0')}`,
      hour: 22,
      predicted: 10,
      actual: 3
    });
  }

  // 2) 达标网格 30.5,104.0：16 个独立夜 × 2 条 = 32 条样本，预报 20%、实况 2 档(55%) -> 误差 +35%，钳制到 +15
  for (let d = 1; d <= 16; d++) {
    const date = `2026-12-${String(d + 8).padStart(2, '0')}`;
    records.push({ received: date, city_grid: '30.6,104.1', date, hour: 20, predicted: 20, actual: 2 });
    records.push({ received: date, city_grid: '30.6,104.1', date, hour: 22, predicted: 20, actual: 2 });
  }
  // 附带一条 rev=2 纠错覆盖最后一条（不增加样本数）
  records.push({ received: '2026-12-24', city_grid: '30.6,104.1', date: '2026-12-24', hour: 22, predicted: 20, actual: 1, rev: 2 });

  // 3) 未达标网格 39.9,116.4：仅 10 晚（<15），不应输出
  for (let d = 1; d <= 10; d++) {
    const date = `2026-12-${String(d + 10).padStart(2, '0')}`;
    records.push({ received: date, city_grid: '39.9,116.4', date, hour: 20, predicted: 50, actual: 0 });
    records.push({ received: date, city_grid: '39.9,116.4', date, hour: 22, predicted: 50, actual: 0 });
    records.push({ received: date, city_grid: '39.9,116.4', date, hour: 0, predicted: 50, actual: 0 });
  }

  const doc = buildRegionalBiasFromRecords(records, {
    nowMs,
    since: '2026-12-08',
    windowDays: 90,
    minNights: 15,
    minSamples: 30,
    maxBias: 15
  });

  assert.equal(doc.qualifiedGrids, 1);
  assert.equal(doc.grids['23.0,114.0'], undefined);
  assert.equal(doc.grids['40.0,116.5'], undefined);
  assert.deepEqual(doc.grids['30.5,104.0'], { bias: 15, nights: 16, samples: 32 });
});

test('Phase 3: generateFeedbackReport computes quality, MAE, humidity/dew splits, dark sites, and Markdown', () => {
  const records = [
    { received: '2026-12-07', city_grid: '22.9,113.9', date: '2026-12-07', hour: 22, predicted: 50, actual: 3 },
    { received: '2026-12-09', city_grid: '30.6,104.1', date: '2026-12-09', hour: 22, predicted: 15, actual: 2, humidity: 88, dew_spread: 1, bortle: 7 },
    { received: '2026-12-10', city_grid: '29.7,91.1', date: '2026-12-10', hour: 22, predicted: 35, actual: 0, humidity: 35, dew_spread: 12, bortle: 2 },
    { received: '2026-12-10', city_grid: '29.7,91.1', date: '2026-12-10', hour: 0, predicted: 10, actual: 0, humidity: 32, dew_spread: 11, bortle: 2, rev: 2 }
  ];
  const rep = generateFeedbackReport(records, { since: '2026-12-08' });
  assert.equal(rep.quality.totalRaw, 4);
  assert.equal(rep.quality.skippedPreSince, 1);
  assert.equal(rep.quality.validSamples, 3);
  assert.equal(rep.quality.rev2Count, 1);
  assert.equal(rep.quality.featureCoveragePct.humidity, 100);
  assert.equal(rep.darkSitesBortleLe4.count, 2);
  assert.equal(rep.darkSitesBortleLe4.clearRate, 100);
  assert.equal(rep.humiditySplit['高湿 (>=80%)'].count, 1);
  assert.equal(rep.humiditySplit['高湿 (>=80%)'].bias, 40); // 55 - 15 = +40% (预报偏乐观)

  const md = formatMarkdown(rep);
  assert.ok(md.includes('数据质量体检'));
  assert.ok(md.includes('高湿 (>=80%)'));
  assert.ok(md.includes('29.5,91.0'));
});

test('Phase 2 HTTP contract: GET /v1/bias returns signed grids and reloads on mtime change', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'nw-bias-'));
  const biasFile = path.join(dir, 'regional-bias.json');
  const secret = 'test-bias-secret';
  const { hmacHex } = require('./auth');
  const modPath = require.resolve('./server');
  delete require.cache[modPath];

  const prevEnv = {
    NW_CACHE_FILE: process.env.NW_CACHE_FILE,
    NW_USAGE_FILE: process.env.NW_USAGE_FILE,
    NW_FEEDBACK_FILE: process.env.NW_FEEDBACK_FILE,
    NW_BIAS_FILE: process.env.NW_BIAS_FILE,
    NW_REQ_SECRET: process.env.NW_REQ_SECRET,
    NW_AUTH_MODE: process.env.NW_AUTH_MODE
  };
  process.env.NW_CACHE_FILE = path.join(dir, 'wx-cache.json');
  process.env.NW_USAGE_FILE = path.join(dir, 'qw-usage.json');
  process.env.NW_FEEDBACK_FILE = path.join(dir, 'feedback.jsonl');
  process.env.NW_BIAS_FILE = biasFile;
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

  const getBias = () => new Promise((resolve, reject) => {
    const ts = String(Date.now());
    const nonce = 'nonce-' + Math.random().toString(36).slice(2) + 'abcdef';
    const sig = hmacHex(secret, `GET\n/v1/bias\n${ts}\n${nonce}`);
    const req = http.request({
      host: '127.0.0.1', port, path: '/v1/bias', method: 'GET',
      headers: { 'X-NW-Ts': ts, 'X-NW-Nonce': nonce, 'X-NW-Req-Sig': sig }
    }, (res) => {
      let data = '';
      res.on('data', (c) => (data += c));
      res.on('end', () => resolve({ status: res.statusCode, body: JSON.parse(data) }));
    });
    req.on('error', reject);
    req.end();
  });

  // 1) 文件不存在时安全返回空表
  const r1 = await getBias();
  assert.equal(r1.status, 200);
  assert.deepEqual(r1.body.grids, {});

  // 2) 写入偏置文件后立即热加载
  fs.writeFileSync(biasFile, JSON.stringify({
    updatedAt: '2026-12-20T04:00:00Z',
    grids: { '30.5,104.0': { bias: 11, nights: 18, samples: 40 } }
  }));
  const r2 = await getBias();
  assert.equal(r2.status, 200);
  assert.equal(r2.body.grids['30.5,104.0'].bias, 11);
});
