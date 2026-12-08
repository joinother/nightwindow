#!/usr/bin/env node
'use strict';
/**
 * 阶段 3：实况反馈数据质量体检与预报精度复盘脚本（零外部依赖）
 *
 * 从 /var/lib/nightwindow/feedback.jsonl 产出两张结构化报表：
 *   1) 数据质量体检（有效样本、过滤样本、rev=2 纠错占比、独立网格/夜数、扩展特征覆盖率）
 *   2) 预报精度诊断（整体 MAE & 偏置方向、云量分桶、高湿 vs 干爽、低露点差结霜风险、活跃网格 & 暗夜点晴空兑现率）
 *
 * 支持输出可读 Markdown（默认）或 --json（供每月 1 号喂给 DeepSeek 生成调参建议）。
 *
 * 用法：
 *   node server/feedback-report.js --input /var/lib/nightwindow/feedback.jsonl --since 2026-12-08
 *   node server/feedback-report.js --input /var/lib/nightwindow/feedback.jsonl --since 2026-12-01 --json
 */
const fs = require('fs');
const { grid05Key, OBS_CLOUD } = require('./feedback');
const { parseFeedbackLines } = require('./build-regional-bias');

const GRID_RE = /^(-?\d{1,2}\.\d),(-?\d{1,3}\.\d)$/;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

function round1(x) {
  return Math.round(x * 10) / 10;
}

function summarizeBucket(rows) {
  if (!rows || rows.length === 0) {
    return { count: 0, mae: null, bias: null, clearRate: null };
  }
  let absSum = 0;
  let errSum = 0;
  let clearCount = 0;
  for (const r of rows) {
    const err = r.obsCloud - r.predicted;
    absSum += Math.abs(err);
    errSum += err;
    if (r.actual <= 1) clearCount++;
  }
  const n = rows.length;
  return {
    count: n,
    mae: round1(absSum / n),
    // 正值 = 实际云量高于预报（预报偏乐观）；负值 = 实际云量低于预报（预报偏悲观）
    bias: round1(errSum / n),
    clearRate: round1((clearCount * 100) / n)
  };
}

function generateFeedbackReport(records, opts = {}) {
  const since = String(opts.since || '').trim();
  const days = opts.days !== undefined ? Number(opts.days) : 0;
  const nowMs = opts.nowMs !== undefined ? Number(opts.nowMs) : Date.now();
  let effectiveSince = since;
  if (days > 0) {
    const cut = new Date(nowMs - days * 86400 * 1000 + 8 * 3600 * 1000).toISOString().slice(0, 10);
    if (!effectiveSince || cut > effectiveSince) effectiveSince = cut;
  }

  let totalRaw = records.length;
  let skippedPreSince = 0;
  let invalid = 0;
  let rev2Count = 0;
  let withHumidity = 0;
  let withDewSpread = 0;
  let withBortle = 0;

  const validRows = [];
  const grids01 = new Set();
  const grids05 = new Set();
  const nights = new Set();

  for (const rec of records) {
    const gm = GRID_RE.exec(String(rec.city_grid || ''));
    const date = String(rec.date || '');
    const received = String(rec.received || date);
    const predicted = Number(rec.predicted);
    const actual = Number(rec.actual);
    if (!gm || !DATE_RE.test(date) || !Number.isFinite(predicted) || predicted < 0 || predicted > 100
      || !Number.isInteger(actual) || actual < 0 || actual > 3) {
      invalid++;
      continue;
    }
    if (effectiveSince && received < effectiveSince) {
      skippedPreSince++;
      continue;
    }
    const lat = Number(gm[1]);
    const lon = Number(gm[2]);
    const g05 = grid05Key(lat, lon);
    grids01.add(rec.city_grid);
    grids05.add(g05);
    nights.add(date);
    if (Number(rec.rev || 1) >= 2) rev2Count++;

    const hum = Number.isFinite(Number(rec.humidity)) && rec.humidity !== undefined ? Number(rec.humidity) : null;
    const dew = Number.isFinite(Number(rec.dew_spread)) && rec.dew_spread !== undefined ? Number(rec.dew_spread) : null;
    const bortle = Number.isFinite(Number(rec.bortle)) && rec.bortle !== undefined ? Number(rec.bortle) : null;
    if (hum !== null) withHumidity++;
    if (dew !== null) withDewSpread++;
    if (bortle !== null) withBortle++;

    validRows.push({
      grid01: rec.city_grid,
      grid05: g05,
      date,
      predicted,
      actual,
      obsCloud: OBS_CLOUD[actual],
      humidity: hum,
      dewSpread: dew,
      bortle
    });
  }

  const n = validRows.length;
  const cloudBuckets = {
    '0-20% (报晴)': summarizeBucket(validRows.filter((r) => r.predicted <= 20)),
    '21-50% (报少云)': summarizeBucket(validRows.filter((r) => r.predicted > 20 && r.predicted <= 50)),
    '51-80% (报多云)': summarizeBucket(validRows.filter((r) => r.predicted > 50 && r.predicted <= 80)),
    '81-100% (报阴)': summarizeBucket(validRows.filter((r) => r.predicted > 80))
  };

  const humiditySplit = {
    '高湿 (>=80%)': summarizeBucket(validRows.filter((r) => r.humidity !== null && r.humidity >= 80)),
    '干爽 (<80%)': summarizeBucket(validRows.filter((r) => r.humidity !== null && r.humidity < 80))
  };

  const dewSplit = {
    '结霜/薄雾风险 (露点差<=2°C)': summarizeBucket(validRows.filter((r) => r.dewSpread !== null && r.dewSpread <= 2)),
    '常规干度 (露点差>2°C)': summarizeBucket(validRows.filter((r) => r.dewSpread !== null && r.dewSpread > 2))
  };

  // Top 活跃 0.5° 网格
  const byGrid05 = new Map();
  for (const r of validRows) {
    if (!byGrid05.has(r.grid05)) byGrid05.set(r.grid05, []);
    byGrid05.get(r.grid05).push(r);
  }
  const topGrids = [...byGrid05.entries()]
    .sort((a, b) => b[1].length - a[1].length)
    .slice(0, 10)
    .map(([grid, rows]) => ({
      grid,
      nights: new Set(rows.map((r) => r.date)).size,
      ...summarizeBucket(rows)
    }));

  // 暗夜观测点表现（Bortle <= 4）
  const darkRows = validRows.filter((r) => r.bortle !== null && r.bortle <= 4);

  return {
    generatedAt: new Date(nowMs).toISOString(),
    since: effectiveSince || 'all',
    quality: {
      totalRaw,
      validSamples: n,
      skippedPreSince,
      invalid,
      rev2Count,
      rev2RatioPct: n > 0 ? round1((rev2Count * 100) / n) : 0,
      distinctGrids01: grids01.size,
      distinctGrids05: grids05.size,
      distinctNights: nights.size,
      featureCoveragePct: {
        humidity: n > 0 ? round1((withHumidity * 100) / n) : 0,
        dewSpread: n > 0 ? round1((withDewSpread * 100) / n) : 0,
        bortle: n > 0 ? round1((withBortle * 100) / n) : 0
      }
    },
    overall: summarizeBucket(validRows),
    cloudBuckets,
    humiditySplit,
    dewSplit,
    darkSitesBortleLe4: summarizeBucket(darkRows),
    topGrids
  };
}

function formatMarkdown(rep) {
  const q = rep.quality;
  const o = rep.overall;
  const fmtSigned = (v) => (v === null ? '—' : ((v > 0 ? '+' : '') + v + '%'));
  const fmtVal = (v, suffix = '') => (v === null ? '—' : (v + suffix));
  const lines = [
    '# 今夜星 · 实况反馈数据质量与预报精度复盘',
    '',
    `- 生成时间：${rep.generatedAt}`,
    `- 统计起点：${rep.since}`,
    '',
    '## 1. 数据质量体检',
    '',
    `| 指标 | 数值 |`,
    `| --- | --- |`,
    `| 原始总行数 / 有效样本 | ${q.totalRaw} / **${q.validSamples}**（过滤早于起点 ${q.skippedPreSince}、非法 ${q.invalid}） |`,
    `| 覆盖 0.1° / 0.5° 网格数 | ${q.distinctGrids01} / ${q.distinctGrids05} |`,
    `| 独立观测夜数 | ${q.distinctNights} 晚 |`,
    `| 纠错记录（rev=2） | ${q.rev2Count} 条（${q.rev2RatioPct}%） |`,
    `| 扩展特征覆盖率 | 湿度 ${q.featureCoveragePct.humidity}%｜露点差 ${q.featureCoveragePct.dewSpread}%｜Bortle ${q.featureCoveragePct.bortle}% |`,
    '',
    '## 2. 总体预报精度',
    '',
    `- **平均绝对误差（MAE）**：${fmtVal(o.mae, '%')}`,
    `- **系统性偏差（实况 - 预报）**：${fmtSigned(o.bias)}（正值表示预报偏乐观，负值表示预报偏悲观）`,
    `- **实况可观测晴空率（0/1 档）**：${fmtVal(o.clearRate, '%')}`,
    '',
    '## 3. 分场景误差归因',
    '',
    '| 分组 | 样本数 | MAE | 偏差（实况-预报） | 实况晴/少云率 |',
    '| --- | ---: | ---: | ---: | ---: |'
  ];

  const appendMap = (m) => {
    for (const [label, s] of Object.entries(m)) {
      lines.push(`| ${label} | ${s.count} | ${fmtVal(s.mae, '%')} | ${fmtSigned(s.bias)} | ${fmtVal(s.clearRate, '%')} |`);
    }
  };
  appendMap(rep.cloudBuckets);
  appendMap(rep.humiditySplit);
  appendMap(rep.dewSplit);
  lines.push(`| 暗夜观测区 (Bortle≤4) | ${rep.darkSitesBortleLe4.count} | ${fmtVal(rep.darkSitesBortleLe4.mae, '%')} | ${fmtSigned(rep.darkSitesBortleLe4.bias)} | ${fmtVal(rep.darkSitesBortleLe4.clearRate, '%')} |`);

  if (rep.topGrids.length > 0) {
    lines.push('', '## 4. Top 活跃 0.5° 区域网格', '', '| 0.5° 网格 | 样本数 | 独立夜数 | MAE | 偏差 | 实况晴/少云率 |', '| --- | ---: | ---: | ---: | ---: | ---: |');
    for (const g of rep.topGrids) {
      lines.push(`| ${g.grid} | ${g.count} | ${g.nights} | ${fmtVal(g.mae, '%')} | ${fmtSigned(g.bias)} | ${fmtVal(g.clearRate, '%')} |`);
    }
  }
  return lines.join('\n') + '\n';
}

function parseCli(argv) {
  const opts = {
    input: process.env.NW_FEEDBACK_FILE || '/var/lib/nightwindow/feedback.jsonl',
    since: '',
    days: 0,
    asJson: false
  };
  for (let i = 0; i < argv.length; i++) {
    const k = argv[i];
    if (k === '--input' && argv[i + 1]) opts.input = argv[++i];
    else if (k === '--since' && argv[i + 1]) opts.since = argv[++i];
    else if (k === '--days' && argv[i + 1]) opts.days = Number(argv[++i]);
    else if (k === '--json') opts.asJson = true;
  }
  return opts;
}

function main() {
  const opts = parseCli(process.argv.slice(2));
  const raw = fs.existsSync(opts.input) ? fs.readFileSync(opts.input, 'utf8') : '';
  const rep = generateFeedbackReport(parseFeedbackLines(raw), opts);
  process.stdout.write(opts.asJson ? (JSON.stringify(rep, null, 2) + '\n') : formatMarkdown(rep));
}

if (require.main === module) {
  main();
}

module.exports = {
  generateFeedbackReport,
  formatMarkdown,
  summarizeBucket
};
