#!/usr/bin/env node
'use strict';
/**
 * 阶段 2：区域气象模型偏置离线建模脚本（零外部依赖）
 *
 * 读取 /var/lib/nightwindow/feedback.jsonl，过滤内测脏日与非法记录，
 * 按 0.5° 粗网格统计近 90 天（滑动窗口）的 10% 截尾均值误差：
 *   error = OBS_CLOUD[actual] - predicted
 * 仅当某网格同时满足「独立观测夜 >= 15 且 有效样本 >= 30」时才产出偏置（钳制 [-15, +15]），
 * 输出到 /var/lib/nightwindow/regional-bias.json，供 GET /v1/bias 与客户端冷启动兜底使用。
 *
 * 用法：
 *   node server/build-regional-bias.js \
 *     --input /var/lib/nightwindow/feedback.jsonl \
 *     --out /var/lib/nightwindow/regional-bias.json \
 *     --since 2026-12-08
 */
const fs = require('fs');
const path = require('path');
const { grid05Key, OBS_CLOUD } = require('./feedback');

const GRID_RE = /^(-?\d{1,2}\.\d),(-?\d{1,3}\.\d)$/;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

function trimmedMean(values, trimRatio = 0.1) {
  if (!values || values.length === 0) return 0;
  const sorted = values.slice().sort((a, b) => a - b);
  const k = Math.floor(sorted.length * trimRatio);
  const slice = (k > 0 && sorted.length - 2 * k >= 1)
    ? sorted.slice(k, sorted.length - k)
    : sorted;
  const sum = slice.reduce((acc, v) => acc + v, 0);
  return sum / slice.length;
}

function parseFeedbackLines(text) {
  const out = [];
  for (const rawLine of String(text || '').split('\n')) {
    const line = rawLine.trim();
    if (!line) continue;
    try {
      const obj = JSON.parse(line);
      if (obj && typeof obj === 'object') out.push(obj);
    } catch {
      // 跳过损坏行
    }
  }
  return out;
}

function buildRegionalBiasFromRecords(records, opts = {}) {
  const nowMs = opts.nowMs !== undefined ? Number(opts.nowMs) : Date.now();
  const windowDays = opts.windowDays !== undefined ? Number(opts.windowDays) : 90;
  const minNights = opts.minNights !== undefined ? Number(opts.minNights) : 15;
  const minSamples = opts.minSamples !== undefined ? Number(opts.minSamples) : 30;
  const maxBias = opts.maxBias !== undefined ? Number(opts.maxBias) : 15;
  const sinceDate = String(opts.since || process.env.NW_BIAS_SINCE || '2026-12-08').trim();

  const cutoffDate = new Date(nowMs - windowDays * 86400 * 1000 + 8 * 3600 * 1000)
    .toISOString().slice(0, 10);
  const effectiveSince = sinceDate > cutoffDate ? sinceDate : cutoffDate;

  // 第一遍：按 (city_grid, date, hour, predicted) 合并 rev=2 纠错记录，避免同一观测被重复计入
  const deduped = [];
  const revIndex = new Map();
  for (const rec of records) {
    const gm = GRID_RE.exec(String(rec.city_grid || ''));
    if (!gm) continue;
    const lat = Number(gm[1]);
    const lon = Number(gm[2]);
    const date = String(rec.date || '');
    const received = String(rec.received || date);
    if (!DATE_RE.test(date)) continue;
    if (received < effectiveSince || date < cutoffDate) continue;

    const predicted = Number(rec.predicted);
    const actual = Number(rec.actual);
    if (!Number.isFinite(predicted) || predicted < 0 || predicted > 100) continue;
    if (!Number.isInteger(actual) || actual < 0 || actual > 3) continue;

    const gKey = grid05Key(lat, lon);
    const hourKey = Number.isInteger(rec.hour) ? rec.hour : -1;
    const rev = Number(rec.rev || 1);
    const matchKey = `${rec.city_grid}|${date}|${hourKey}|${Math.round(predicted)}`;

    if (rev >= 2 && revIndex.has(matchKey)) {
      const idx = revIndex.get(matchKey);
      deduped[idx] = { gKey, date, error: OBS_CLOUD[actual] - predicted };
    } else {
      const idx = deduped.length;
      deduped.push({ gKey, date, error: OBS_CLOUD[actual] - predicted });
      revIndex.set(matchKey, idx);
    }
  }

  // 第二遍：按 0.5° 网格聚合
  const byGrid = new Map();
  for (const item of deduped) {
    let bucket = byGrid.get(item.gKey);
    if (!bucket) {
      bucket = { nights: new Set(), errors: [] };
      byGrid.set(item.gKey, bucket);
    }
    bucket.nights.add(item.date);
    bucket.errors.push(item.error);
  }

  const grids = {};
  let qualifiedGrids = 0;
  for (const [gKey, bucket] of [...byGrid.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    const nights = bucket.nights.size;
    const samples = bucket.errors.length;
    if (nights < minNights || samples < minSamples) continue;
    const rawBias = trimmedMean(bucket.errors, 0.1);
    const clamped = Math.max(-maxBias, Math.min(maxBias, Math.round(rawBias)));
    grids[gKey] = {
      bias: clamped,
      nights,
      samples
    };
    qualifiedGrids++;
  }

  return {
    schemaVersion: 1,
    updatedAt: new Date(nowMs).toISOString(),
    since: effectiveSince,
    windowDays,
    minNights,
    minSamples,
    totalValidSamples: deduped.length,
    totalCandidateGrids: byGrid.size,
    qualifiedGrids,
    grids
  };
}

function parseCli(argv) {
  const opts = {
    input: process.env.NW_FEEDBACK_FILE || '/var/lib/nightwindow/feedback.jsonl',
    out: process.env.NW_BIAS_FILE || '/var/lib/nightwindow/regional-bias.json',
    since: process.env.NW_BIAS_SINCE || '2026-12-08',
    windowDays: 90,
    minNights: 15,
    minSamples: 30,
    maxBias: 15,
    dryRun: false
  };
  for (let i = 0; i < argv.length; i++) {
    const k = argv[i];
    if (k === '--input' && argv[i + 1]) opts.input = argv[++i];
    else if (k === '--out' && argv[i + 1]) opts.out = argv[++i];
    else if (k === '--since' && argv[i + 1]) opts.since = argv[++i];
    else if (k === '--window-days' && argv[i + 1]) opts.windowDays = Number(argv[++i]);
    else if (k === '--min-nights' && argv[i + 1]) opts.minNights = Number(argv[++i]);
    else if (k === '--min-samples' && argv[i + 1]) opts.minSamples = Number(argv[++i]);
    else if (k === '--max-bias' && argv[i + 1]) opts.maxBias = Number(argv[++i]);
    else if (k === '--dry-run') opts.dryRun = true;
  }
  return opts;
}

function main() {
  const opts = parseCli(process.argv.slice(2));
  const raw = fs.existsSync(opts.input) ? fs.readFileSync(opts.input, 'utf8') : '';
  const records = parseFeedbackLines(raw);
  const doc = buildRegionalBiasFromRecords(records, opts);
  const text = JSON.stringify(doc, null, 2) + '\n';
  if (opts.dryRun) {
    process.stdout.write(text);
    return;
  }
  fs.mkdirSync(path.dirname(opts.out), { recursive: true });
  const tmp = opts.out + '.tmp';
  fs.writeFileSync(tmp, text, { encoding: 'utf8', mode: 0o644 });
  fs.renameSync(tmp, opts.out);
  console.log(`regional-bias built: samples=${doc.totalValidSamples} candidateGrids=${doc.totalCandidateGrids} qualified=${doc.qualifiedGrids} -> ${opts.out}`);
}

if (require.main === module) {
  main();
}

module.exports = {
  buildRegionalBiasFromRecords,
  parseFeedbackLines,
  trimmedMean
};
