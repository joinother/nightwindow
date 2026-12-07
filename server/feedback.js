'use strict';
/**
 * 匿名云量实况反馈治理与周边今夜实况聚合（阶段 0 + 阶段 1 服务端实现）：
 *  - 隐私边界：日轮换 32 字节随机盐仅驻留内存，绝不落盘、绝不进日志；
 *    `sourceHash = HMAC-SHA256(dailySalt, ip).slice(0, 16)` 仅用于同日内存去重与独立来源计数；
 *  - 阶段 0 防污染：
 *      1) 同槽 3 分钟合并窗口（NW_FB_COALESCE_MS，默认 180000ms），反复改选只落盘 1 条最终值；
 *      2) 落盘后同一槽位仅允许 1 次纠错追加（rev: 2），拒绝刷屏；
 *      3) 单匿名来源每日最多 12 个不同槽位（NW_FB_DAILY_SLOTS）；
 *      4) 兼容可选无隐私气象特征（humidity / dew_spread / bortle）；
 *      5) 进程退出前 flushAll() 同步刷盘，不丢暂存数据。
 *  - 阶段 1 周边实况速报（crowdSummary）：
 *      按 0.5° 粗网格聚合近 2 小时独立来源（K-匿名门槛 n >= 3，一致率 >= 0.6），
 *      返回中位数实况档位与客观云量，附带在 /v1/wx 与 /v1/week 响应中。
 */
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const FEEDBACK_GRID_RE = /^(-?\d{1,2}\.\d),(-?\d{1,3}\.\d)$/;
const FEEDBACK_DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const FEEDBACK_VER_RE = /^[A-Za-z0-9._-]{1,24}$/;
const OBS_CLOUD = [5, 25, 55, 90];

function shanghaiDay(nowMs) {
  // 北京时间（UTC+8）自然日 YYYY-MM-DD
  return new Date(nowMs + 8 * 3600 * 1000).toISOString().slice(0, 10);
}

function grid05Key(lat, lon) {
  const rLat = (Math.round(lat * 2) / 2).toFixed(1);
  const rLon = (Math.round(lon * 2) / 2).toFixed(1);
  return `${rLat},${rLon}`;
}

function createFeedbackManager(opts = {}) {
  const filePath = opts.filePath || process.env.NW_FEEDBACK_FILE || '/var/lib/nightwindow/feedback.jsonl';
  const coalesceMs = opts.coalesceMs !== undefined
    ? Number(opts.coalesceMs)
    : Number(process.env.NW_FB_COALESCE_MS || 180000);
  const maxDailySlots = opts.maxDailySlots !== undefined
    ? Number(opts.maxDailySlots)
    : Number(process.env.NW_FB_DAILY_SLOTS || 12);
  const crowdWindowMs = opts.crowdWindowMs !== undefined
    ? Number(opts.crowdWindowMs)
    : Number(process.env.NW_FB_CROWD_MS || 2 * 60 * 60 * 1000);
  const crowdMinSources = opts.crowdMinSources !== undefined ? Number(opts.crowdMinSources) : 3;
  const nowFn = typeof opts.now === 'function' ? opts.now : () => Date.now();
  const logger = typeof opts.log === 'function' ? opts.log : () => {};

  let saltDay = shanghaiDay(nowFn());
  let dailySalt = crypto.randomBytes(32);

  // 内存同槽合并表：slotKey -> { rec, timer }
  const pendingSlots = new Map();
  // 当日已落盘槽位：slotKey -> { actual, rev }
  const committedSlots = new Map();
  // 当日单来源已用槽位集合：sourceHash -> Set<slotKey>
  const sourceDailySlots = new Map();
  // 近 2 小时周边实况窗口：grid05 -> Map<sourceHash, { actual, ts }>
  const crowdGrid = new Map();

  function rotateDayIfNeeded(nowMs) {
    const today = shanghaiDay(nowMs);
    if (today === saltDay) return;
    // 跨日先将前一日未刷盘的暂存记录安全落盘，再轮换随机盐并清空当日计数表
    flushAll();
    saltDay = today;
    dailySalt = crypto.randomBytes(32);
    committedSlots.clear();
    sourceDailySlots.clear();
  }

  function hashSource(ip, nowMs) {
    rotateDayIfNeeded(nowMs);
    return crypto.createHmac('sha256', dailySalt).update(String(ip || 'unknown')).digest('hex').slice(0, 16);
  }

  function appendLines(lines) {
    if (!lines || lines.length === 0) return;
    fs.mkdirSync(path.dirname(filePath), { recursive: true });
    fs.appendFileSync(filePath, lines.join('\n') + '\n', 'utf8');
  }

  function commitSlot(slotKey) {
    const entry = pendingSlots.get(slotKey);
    if (!entry) return;
    pendingSlots.delete(slotKey);
    if (entry.timer) clearTimeout(entry.timer);
    try {
      appendLines([JSON.stringify(entry.rec)]);
      committedSlots.set(slotKey, {
        actual: entry.rec.actual,
        rev: entry.rec.rev || 1
      });
    } catch (e) {
      logger('feedback write fail:', e.message);
    }
  }

  function flushAll() {
    const lines = [];
    for (const [slotKey, entry] of pendingSlots.entries()) {
      if (entry.timer) clearTimeout(entry.timer);
      lines.push(JSON.stringify(entry.rec));
      committedSlots.set(slotKey, {
        actual: entry.rec.actual,
        rev: entry.rec.rev || 1
      });
    }
    pendingSlots.clear();
    if (lines.length > 0) {
      try {
        appendLines(lines);
      } catch (e) {
        logger('feedback flushAll fail:', e.message);
      }
    }
    return lines.length;
  }

  function recordCrowd(glat, glon, sourceHash, actual, nowMs) {
    const gKey = grid05Key(glat, glon);
    let bucket = crowdGrid.get(gKey);
    if (!bucket) {
      bucket = new Map();
      crowdGrid.set(gKey, bucket);
    }
    bucket.set(sourceHash, { actual, ts: nowMs });
    // 顺手清理超过窗口期的旧网格，防止内存增长
    if (crowdGrid.size > 500) {
      const cutoff = nowMs - crowdWindowMs;
      for (const [k, b] of crowdGrid.entries()) {
        for (const [sh, v] of b.entries()) {
          if (v.ts < cutoff) b.delete(sh);
        }
        if (b.size === 0) crowdGrid.delete(k);
      }
    }
  }

  function validateItem(raw, dayTag) {
    if (!raw || typeof raw !== 'object') return null;
    const grid = String(raw.city_grid || '').trim();
    const gm = FEEDBACK_GRID_RE.exec(grid);
    if (!gm) return null;
    const glat = Number(gm[1]);
    const glon = Number(gm[2]);
    if (!Number.isFinite(glat) || !Number.isFinite(glon)
      || glat < -90 || glat > 90 || glon < -180 || glon > 180) {
      return null;
    }
    const date = String(raw.date || '').trim();
    if (!FEEDBACK_DATE_RE.test(date)) return null;
    const predicted = Number(raw.predicted);
    const actual = Number(raw.actual);
    if (!Number.isFinite(predicted) || predicted < 0 || predicted > 100) return null;
    if (!Number.isInteger(actual) || actual < 0 || actual > 3) return null;
    const verRaw = String(raw.ver || '1.0.0').trim();
    const ver = FEEDBACK_VER_RE.test(verRaw) ? verRaw : 'unknown';

    const rec = {
      received: dayTag,
      city_grid: grid,
      date,
      predicted: Math.round(predicted),
      actual,
      ver
    };
    let hrKey = -1;
    if (raw.hour !== undefined && raw.hour !== null) {
      const hr = Number(raw.hour);
      if (Number.isInteger(hr) && hr >= 0 && hr <= 23) {
        rec.hour = hr;
        hrKey = hr;
      }
    }
    // 可选无隐私气象特征（v1.1+ 扩展，老客户端不传时完全兼容）
    if (raw.humidity !== undefined && raw.humidity !== null) {
      const hum = Number(raw.humidity);
      if (Number.isFinite(hum) && hum >= 0 && hum <= 100) {
        rec.humidity = Math.round(hum);
      }
    }
    if (raw.dew_spread !== undefined && raw.dew_spread !== null) {
      const dew = Number(raw.dew_spread);
      if (Number.isFinite(dew) && dew >= -50 && dew <= 60) {
        rec.dew_spread = Math.round(dew);
      }
    }
    if (raw.bortle !== undefined && raw.bortle !== null) {
      const bt = Number(raw.bortle);
      if (Number.isFinite(bt) && bt >= 1 && bt <= 9) {
        rec.bortle = Math.round(bt);
      }
    }
    return { rec, glat, glon, hrKey };
  }

  function ingest(items, ip) {
    const nowMs = nowFn();
    const dayTag = shanghaiDay(nowMs);
    const sourceHash = hashSource(ip, nowMs);

    let usedSlots = sourceDailySlots.get(sourceHash);
    if (!usedSlots) {
      usedSlots = new Set();
      sourceDailySlots.set(sourceHash, usedSlots);
    }

    let validCount = 0;
    let accepted = 0;
    let coalesced = 0;
    let dropped = 0;

    for (const raw of items) {
      const parsed = validateItem(raw, dayTag);
      if (!parsed) continue;
      validCount++;
      const { rec, glat, glon, hrKey } = parsed;
      const slotKey = `${sourceHash}|${rec.city_grid}|${rec.date}|${hrKey}`;

      // 频控：单来源当日最多 12 个不同槽位（已占用槽位的同槽改选不受此限）
      if (!usedSlots.has(slotKey) && usedSlots.size >= maxDailySlots) {
        dropped++;
        continue;
      }
      usedSlots.add(slotKey);

      // 无论是否已落盘，周边实况窗口始终反映该来源最新实况档位
      recordCrowd(glat, glon, sourceHash, rec.actual, nowMs);

      // 情况 1：该槽位仍在合并窗口内 -> 原地覆盖并重置计时器，不追加写盘
      if (pendingSlots.has(slotKey)) {
        const prev = pendingSlots.get(slotKey);
        if (prev.timer) clearTimeout(prev.timer);
        if (prev.rec.rev) rec.rev = prev.rec.rev;
        const timer = coalesceMs > 0
          ? setTimeout(() => commitSlot(slotKey), coalesceMs)
          : null;
        if (timer && typeof timer.unref === 'function') timer.unref();
        pendingSlots.set(slotKey, { rec, timer });
        coalesced++;
        accepted++;
        if (coalesceMs <= 0) commitSlot(slotKey);
        continue;
      }

      // 情况 2：该槽位已落盘 -> 同值忽略；改值仅允许 1 次纠错（rev: 2）
      if (committedSlots.has(slotKey)) {
        const prev = committedSlots.get(slotKey);
        if (prev.actual === rec.actual || prev.rev >= 2) {
          coalesced++;
          continue;
        }
        rec.rev = 2;
      }

      // 新槽位或纠错记录：进入合并窗口（coalesceMs <= 0 时同步立即落盘）
      if (coalesceMs <= 0) {
        appendLines([JSON.stringify(rec)]);
        committedSlots.set(slotKey, { actual: rec.actual, rev: rec.rev || 1 });
        accepted++;
      } else {
        const timer = setTimeout(() => commitSlot(slotKey), coalesceMs);
        if (timer && typeof timer.unref === 'function') timer.unref();
        pendingSlots.set(slotKey, { rec, timer });
        accepted++;
      }
    }

    if (validCount === 0) {
      throw new Error('no_valid_items');
    }
    logger('feedback ingested:', { validCount, accepted, coalesced, dropped });
    return { ok: true, accepted, coalesced, dropped };
  }

  /**
   * 阶段 1：周边今夜实况速报（0.5° 粗网格，近 2 小时独立来源，K-匿名门槛 n >= 3，一致率 >= 0.6）。
   */
  function crowdSummary(lat, lon) {
    const nowMs = nowFn();
    const cutoff = nowMs - crowdWindowMs;
    const gKey = grid05Key(lat, lon);
    const bucket = crowdGrid.get(gKey);
    if (!bucket || bucket.size < crowdMinSources) return null;

    const vals = [];
    let latestTs = 0;
    for (const [sh, entry] of bucket.entries()) {
      if (entry.ts < cutoff) {
        bucket.delete(sh);
        continue;
      }
      vals.push(entry.actual);
      if (entry.ts > latestTs) latestTs = entry.ts;
    }
    if (vals.length < crowdMinSources) return null;

    vals.sort((a, b) => a - b);
    const mid = vals.length >> 1;
    const median = (vals.length % 2 === 1)
      ? vals[mid]
      : Math.round((vals[mid - 1] + vals[mid]) / 2);
    const agree = vals.filter((v) => Math.abs(v - median) <= 1).length;
    const consensus = agree / vals.length;
    if (consensus < 0.6) return null;

    return {
      n: vals.length,
      level: median,
      obsCloud: OBS_CLOUD[median] ?? 55,
      updatedAt: latestTs
    };
  }

  return {
    ingest,
    flushAll,
    crowdSummary,
    _stats: () => ({
      pending: pendingSlots.size,
      committed: committedSlots.size,
      crowdGrids: crowdGrid.size
    })
  };
}

module.exports = { createFeedbackManager, grid05Key, OBS_CLOUD };
