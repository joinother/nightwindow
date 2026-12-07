'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createFeedbackManager } = require('./feedback');

function mkTmpFile() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'nw-fb-test-'));
  return path.join(dir, 'feedback.jsonl');
}

function readLines(filePath) {
  if (!fs.existsSync(filePath)) return [];
  return fs.readFileSync(filePath, 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l));
}

test('Phase 0: rapid flips in same slot coalesce into 1 final disk record with zero IP leakage', async () => {
  const filePath = mkTmpFile();
  const mgr = createFeedbackManager({ filePath, coalesceMs: 50 });

  const ip = '112.97.200.88';
  for (const actual of [0, 1, 2, 3]) {
    mgr.ingest([{
      city_grid: '30.7,104.1',
      date: '2026-12-08',
      hour: 22,
      predicted: 72,
      actual,
      ver: '1.1.0',
      humidity: 81,
      dew_spread: 2,
      bortle: 6
    }], ip);
  }
  // 合并窗口内尚未落盘
  assert.equal(readLines(filePath).length, 0);

  await new Promise((r) => setTimeout(r, 90));
  const rows = readLines(filePath);
  assert.equal(rows.length, 1);
  assert.equal(rows[0].actual, 3);
  assert.equal(rows[0].humidity, 81);
  assert.equal(rows[0].dew_spread, 2);
  assert.equal(rows[0].bortle, 6);

  // 严格隐私检验：落盘文件不含 IP 或任何 hash 字段
  const raw = fs.readFileSync(filePath, 'utf8');
  assert.ok(!raw.includes(ip));
  assert.ok(!raw.includes('sourceHash'));
  assert.ok(!raw.includes('salt'));
});

test('Phase 0: distinct IPs write independent records, same IP caps at maxDailySlots, flushAll persists on shutdown', () => {
  const filePath = mkTmpFile();
  const mgr = createFeedbackManager({ filePath, coalesceMs: 60000, maxDailySlots: 3 });

  // 2 个不同来源同槽独立记录
  mgr.ingest([{ city_grid: '30.7,104.1', date: '2026-12-08', hour: 20, predicted: 60, actual: 0 }], '1.1.1.1');
  mgr.ingest([{ city_grid: '30.7,104.1', date: '2026-12-08', hour: 20, predicted: 60, actual: 1 }], '2.2.2.2');

  // 来源 1 再提交 3 个新槽，总共 4 槽 -> 第 4 槽被限额丢弃
  mgr.ingest([{ city_grid: '30.7,104.1', date: '2026-12-08', hour: 22, predicted: 60, actual: 1 }], '1.1.1.1');
  mgr.ingest([{ city_grid: '30.7,104.1', date: '2026-12-08', hour: 0, predicted: 60, actual: 2 }], '1.1.1.1');
  const r4 = mgr.ingest([{ city_grid: '30.7,104.1', date: '2026-12-08', hour: 2, predicted: 60, actual: 3 }], '1.1.1.1');
  assert.equal(r4.dropped, 1);

  // 优雅退出刷盘
  const flushed = mgr.flushAll();
  assert.equal(flushed, 4); // 1.1.1.1 的 3 槽 + 2.2.2.2 的 1 槽
  assert.equal(readLines(filePath).length, 4);
});

test('Phase 0: post-commit allows at most 1 correction (rev=2) and ignores further spam', () => {
  const filePath = mkTmpFile();
  const mgr = createFeedbackManager({ filePath, coalesceMs: 0 });
  const base = { city_grid: '22.9,113.9', date: '2026-12-08', hour: 22, predicted: 40 };

  mgr.ingest([{ ...base, actual: 0 }], '9.9.9.9');
  mgr.ingest([{ ...base, actual: 0 }], '9.9.9.9'); // 同值忽略
  mgr.ingest([{ ...base, actual: 2 }], '9.9.9.9'); // 允许 1 次纠错 rev=2
  mgr.ingest([{ ...base, actual: 3 }], '9.9.9.9'); // 超出纠错上限，忽略

  const rows = readLines(filePath);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].actual, 0);
  assert.equal(rows[1].actual, 2);
  assert.equal(rows[1].rev, 2);
});

test('Phase 1: crowdSummary enforces K-anonymity (n >= 3) and consensus >= 0.6', () => {
  const filePath = mkTmpFile();
  let fakeNow = Date.parse('2026-12-08T14:00:00Z');
  const mgr = createFeedbackManager({ filePath, coalesceMs: 0, now: () => fakeNow });

  const item = (actual) => ({ city_grid: '30.6,104.1', date: '2026-12-08', hour: 22, predicted: 80, actual });

  // 仅 2 个独立来源 -> K-匿名拦截返回 null
  mgr.ingest([item(0)], '10.0.0.1');
  mgr.ingest([item(0)], '10.0.0.2');
  assert.equal(mgr.crowdSummary(30.67, 104.06), null);

  // 第 3 个独立来源进入 -> 达到门槛返回晴空
  mgr.ingest([item(1)], '10.0.0.3');
  const crowd = mgr.crowdSummary(30.67, 104.06);
  assert.ok(crowd);
  assert.equal(crowd.n, 3);
  assert.equal(crowd.level, 0);
  assert.equal(crowd.obsCloud, 5);

  // 同一 IP 反复刷屏不增加独立来源数 n
  mgr.ingest([item(0)], '10.0.0.1');
  assert.equal(mgr.crowdSummary(30.67, 104.06).n, 3);

  // 超过 2 小时后自动过期
  fakeNow += 3 * 60 * 60 * 1000;
  assert.equal(mgr.crowdSummary(30.67, 104.06), null);
});
