'use strict';
/**
 * 今夜星 天气代理服务
 *  - 和风 Key 只在服务端，客户端拿不到
 *  - 单点 /v1/wx，多点 /v1/grid（客户端一次拿全网格，不再逐点请求）
 *  - 上游按 0.5° 取整去重 + 30 分钟缓存
 */
const http = require('http');
const fs = require('fs');
const path = require('path');
const { URL } = require('url');
const { UpstreamQuota } = require('./quota');
const { ExpiringCache, createRateLimiter, parseTrustedProxy, clientIp,
  readNumber, readCoordinates, createUpstreamScheduler } = require('./limits');
const { createAuthGuard } = require('./auth');
const { createFeedbackManager } = require('./feedback');

const PORT = Number(process.env.NW_PORT || 8090);
const QW_HOST = process.env.QW_HOST || 'mn6hf38tay.re.qweatherapi.com';
const QW_KEY = process.env.QW_KEY || '';
const TTL_MS = Number(process.env.NW_TTL_MS || 30 * 60 * 1000);
const MAX_KEYS = Number(process.env.NW_MAX_KEYS || 1200);
const CACHE_FILE = process.env.NW_CACHE_FILE || '/var/lib/nightwindow/wx-cache.json';
const FEEDBACK_FILE = process.env.NW_FEEDBACK_FILE || '/var/lib/nightwindow/feedback.jsonl';
const BIAS_FILE = process.env.NW_BIAS_FILE || '/var/lib/nightwindow/regional-bias.json';
const CACHE_VERSION = 1;
const TRUSTED_PROXY = parseTrustedProxy(process.env.NW_TRUSTED_PROXY);
const runUpstream = createUpstreamScheduler();
const auth = createAuthGuard({
  reqSecret: process.env.NW_REQ_SECRET || '',
  authMode: process.env.NW_AUTH_MODE || 'strict',
  signPrivateKey: process.env.NW_SIGN_PRIVATE_KEY_B64 || process.env.NW_SIGN_PRIVATE_KEY || ''
});
const feedbackMgr = createFeedbackManager({
  filePath: FEEDBACK_FILE,
  log: (...a) => console.log(new Date().toISOString(), ...a)
});


// 世界主要城市/暗夜地（世界视图用；点太密会烧配额，75 个足够铺出格局）
const WORLD_CITIES = [
  ['温哥华', 49.28, -123.12], ['西雅图', 47.61, -122.33], ['旧金山', 37.77, -122.42],
  ['洛杉矶', 34.05, -118.24], ['丹佛', 39.74, -104.99], ['凤凰城', 33.45, -112.07],
  ['芝加哥', 41.88, -87.63], ['多伦多', 43.65, -79.38], ['纽约', 40.71, -74.01],
  ['迈阿密', 25.76, -80.19], ['墨西哥城', 19.43, -99.13], ['波哥大', 4.71, -74.07],
  ['利马', -12.05, -77.04], ['圣地亚哥', -33.45, -70.67], ['布宜诺斯艾利斯', -34.60, -58.38],
  ['圣保罗', -23.55, -46.63], ['马瑙斯', -3.12, -60.02], ['雷克雅未克', 64.15, -21.94],
  ['都柏林', 53.35, -6.26], ['伦敦', 51.51, -0.13], ['巴黎', 48.86, 2.35],
  ['马德里', 40.42, -3.70], ['里斯本', 38.72, -9.14], ['罗马', 41.90, 12.50],
  ['柏林', 52.52, 13.40], ['斯德哥尔摩', 59.33, 18.07], ['奥斯陆', 59.91, 10.75],
  ['赫尔辛基', 60.17, 24.94], ['华沙', 52.23, 21.01], ['基辅', 50.45, 30.52],
  ['莫斯科', 55.76, 37.62], ['伊斯坦布尔', 41.01, 28.98], ['雅典', 37.98, 23.73],
  ['开罗', 30.04, 31.24], ['卡萨布兰卡', 33.57, -7.59], ['达喀尔', 14.72, -17.47],
  ['拉各斯', 6.52, 3.38], ['内罗毕', -1.29, 36.82], ['开普敦', -33.92, 18.42],
  ['约翰内斯堡', -26.20, 28.05], ['迪拜', 25.20, 55.27], ['利雅得', 24.71, 46.68],
  ['德黑兰', 35.69, 51.39], ['卡拉奇', 24.86, 67.01], ['孟买', 19.08, 72.88],
  ['新德里', 28.61, 77.21], ['加德满都', 27.72, 85.32], ['拉萨', 29.65, 91.14],
  ['达卡', 23.81, 90.41], ['曼谷', 13.76, 100.50], ['河内', 21.03, 105.85],
  ['西贡', 10.82, 106.63], ['新加坡', 1.35, 103.82], ['吉隆坡', 3.14, 101.69],
  ['雅加达', -6.21, 106.85], ['马尼拉', 14.60, 120.98], ['香港', 22.32, 114.17],
  ['台北', 25.03, 121.57], ['上海', 31.23, 121.47], ['北京', 39.90, 116.41],
  ['成都', 30.67, 104.06], ['乌鲁木齐', 43.83, 87.62], ['首尔', 37.57, 126.98],
  ['东京', 35.68, 139.69], ['札幌', 43.06, 141.35], ['悉尼', -33.87, 151.21],
  ['墨尔本', -37.81, 144.96], ['珀斯', -31.95, 115.86], ['奥克兰', -36.85, 174.76],
  ['檀香山', 21.31, -157.86], ['阿塔卡马', -24.63, -70.40], ['莫纳克亚', 19.82, -155.47],
  ['加那利', 28.30, -16.51], ['夏威夷', 19.60, -155.50], ['南极中山站', -69.37, 76.37]
];

const cache = new Map(); // key -> {ts, hours}
const weekCache = new Map(); // key -> {ts, hours}  7 天逐时，TTL 更长
const airCache = new Map(); // key -> {ts, air}     空气质量，按 0.5° 格点缓存 3 小时
const WEEK_TTL = 3 * 60 * 60 * 1000;
const AIR_TTL = 3 * 60 * 60 * 1000;
const STALE_MAX_MS = Number(process.env.NW_STALE_MAX_MS || 24 * 60 * 60 * 1000);
const WEEK_MAX = Number(process.env.NW_WEEK_MAX || 400);
const AIR_MAX = Number(process.env.NW_AIR_MAX || 400);
const NEG_TTL = 10 * 60 * 1000;
const negCache = new ExpiringCache(1200, NEG_TTL);
const IP_HOURLY_LIMIT = Number(process.env.NW_IP_HOURLY_LIMIT || 120);
const IP_BUCKET_CAP = Number(process.env.NW_IP_BUCKET_CAP || 20000);
const allow = createRateLimiter(IP_BUCKET_CAP, Date.now, IP_HOURLY_LIMIT);

/** 启动时把上次落盘的缓存读回来（保留 24h 内条目用于限额兜底） */
function loadCache() {
  try {
    const obj = JSON.parse(fs.readFileSync(CACHE_FILE, 'utf8'));
    if (obj.v !== CACHE_VERSION || typeof obj.items !== 'object') return;
    const now = Date.now();
    let n = 0;
    for (const k of Object.keys(obj.items)) {
      const v = obj.items[k];
      if (!v || typeof v.ts !== 'number' || now - v.ts >= STALE_MAX_MS) continue;
      if (k.startsWith('a:') && v.air && typeof v.air === 'object') {
        if (airCache.size >= AIR_MAX) continue;
        airCache.set(k, { ts: v.ts, air: v.air });
        n++;
        continue;
      }
      if (Array.isArray(v.hours)) {
        const target = k.startsWith('w:') ? weekCache : cache;
        const maximum = k.startsWith('w:') ? WEEK_MAX : MAX_KEYS;
        if (target.size >= maximum) continue;
        target.set(k, { ts: v.ts, hours: v.hours });
        n++;
      }
    }
    if (n > 0) log('cache restored', n, 'keys');
  } catch (e) {
    // 首次运行或文件损坏，按空缓存启动
  }
}

let saveTimer = null;
let saveInFlight = false;
let saveQueued = false;

function buildCachePayload() {
  const items = {};
  const now = Date.now();
  for (const [k, v] of cache) {
    if (now - v.ts < STALE_MAX_MS) items[k] = { ts: v.ts, hours: v.hours };
  }
  for (const [k, v] of weekCache) {
    if (now - v.ts < STALE_MAX_MS) items[k] = { ts: v.ts, hours: v.hours };
  }
  for (const [k, v] of airCache) {
    if (now - v.ts < STALE_MAX_MS) items[k] = { ts: v.ts, air: v.air };
  }
  return JSON.stringify({ v: CACHE_VERSION, saved: now, items });
}

/** 15 秒合并异步写盘，避免缓存规模增大后同步写盘阻塞事件循环 */
function scheduleSave() {
  if (saveTimer) return;
  saveTimer = setTimeout(() => { saveTimer = null; saveAsync(); }, 15000);
  if (typeof saveTimer.unref === 'function') saveTimer.unref();
}

async function saveAsync() {
  if (saveInFlight) { saveQueued = true; return; }
  saveInFlight = true;
  try {
    const payload = buildCachePayload();
    const dir = path.dirname(CACHE_FILE);
    const tmp = CACHE_FILE + '.tmp';
    await fs.promises.mkdir(dir, { recursive: true });
    await fs.promises.writeFile(tmp, payload, 'utf8');
    await fs.promises.rename(tmp, CACHE_FILE);
  } catch (e) {
    log('cache save failed', e.message);
  } finally {
    saveInFlight = false;
    if (saveQueued) {
      saveQueued = false;
      scheduleSave();
    }
  }
}

/** 原子同步写：供进程退出（SIGTERM/SIGINT）前最后一次落盘 */
function saveNow() {
  try {
    fs.mkdirSync(path.dirname(CACHE_FILE), { recursive: true });
    const tmp = CACHE_FILE + '.tmp';
    fs.writeFileSync(tmp, buildCachePayload(), 'utf8');
    fs.renameSync(tmp, CACHE_FILE);
  } catch (e) {
    log('cache save failed', e.message);
  }
}

function log(...a) { console.log(new Date().toISOString(), ...a); }

function round05(v) { return Math.round(v * 2) / 2; }

function supportedCoordinates(lat, lon) {
  return Number.isFinite(lat) && Number.isFinite(lon) && Math.abs(lat) <= 85 && Math.abs(lon) <= 180;
}

function simplify(h) {
  return {
    t: h.fxTime,
    c: Number(h.cloud),
    ws: Number(h.windSpeed),
    wd: Number(h.wind360),
    h: Number(h.humidity),
    p: Number(h.precip),
    pr: Number(h.pressure),
    tp: Number(h.temp),
    dw: Number(h.dew)
  };
}


// ---- 上游（和风天气）调用计数：月度 48k 硬顶（免费 50k 留 2k 安全垫）+ 80% 保护主页 ----
const QW_USAGE_FILE = process.env.NW_USAGE_FILE || '/var/lib/nightwindow/qw-usage.json';
const quota = new UpstreamQuota(QW_USAGE_FILE, {
  daily: Number(process.env.NW_DAILY_LIMIT || 1500),
  monthly: Number(process.env.NW_MONTHLY_LIMIT || 48000),
  hourly: Number(process.env.NW_HOURLY_LIMIT || 200),
  minute: Number(process.env.NW_MINUTE_LIMIT || 90),
  gridShedRatio: Number(process.env.NW_GRID_SHED_RATIO || 0.8)
});

function effectiveTtlMs() {
  const p = quota.pressure();
  if (p.exhausted) return TTL_MS;
  if (p.ratio >= 0.8) return TTL_MS * 6;
  if (p.ratio >= 0.6) return TTL_MS * 2;
  return TTL_MS;
}

function effectiveWeekTtlMs() {
  const p = quota.pressure();
  if (p.exhausted) return WEEK_TTL;
  if (p.ratio >= 0.8) return WEEK_TTL * 2;
  return WEEK_TTL;
}

function slice24hFromWeek(hours, nowMs) {
  if (!Array.isArray(hours) || hours.length <= 24) return hours;
  let start = 0;
  for (let i = 0; i < hours.length; i++) {
    const t = Date.parse(hours[i].t);
    if (Number.isFinite(t) && t >= nowMs - 3600000) {
      start = i;
      break;
    }
  }
  const sliced = hours.slice(start, start + 24);
  return sliced.length > 0 ? sliced : hours.slice(0, 24);
}

function degradedFromReason(reason) {
  if (reason === 'grid_paused') return 'grid_paused';
  if (reason === 'daily_budget' || reason === 'monthly_budget' || reason === 'hourly_budget'
    || reason === 'minute_budget' || reason === 'upstream_cooldown' || reason === 'upstream_quota') {
    return 'quota';
  }
  return '';
}

function pickStalePoint(key, now) {
  const hit = cache.get(key);
  const wHit = weekCache.get('w:' + key);
  const cOk = hit && (now - hit.ts < STALE_MAX_MS);
  const wOk = wHit && (now - wHit.ts < STALE_MAX_MS);
  if (cOk && wOk) {
    return hit.ts >= wHit.ts
      ? { hours: hit.hours, ts: hit.ts }
      : { hours: slice24hFromWeek(wHit.hours, now), ts: wHit.ts };
  }
  if (cOk) return { hours: hit.hours, ts: hit.ts };
  if (wOk) return { hours: slice24hFromWeek(wHit.hours, now), ts: wHit.ts };
  return null;
}

async function fetchPoint(lat, lon, { priority = 'high' } = {}) {
  if (!supportedCoordinates(lat, lon)) return null;
  const key = round05(lat) + ',' + round05(lon);
  const now = Date.now();
  const ttl = effectiveTtlMs();

  // 1. 命中 24h 新鲜缓存
  const hit = cache.get(key);
  if (hit && now - hit.ts < ttl) {
    cache.delete(key);
    cache.set(key, hit);
    return { hours: hit.hours, ts: hit.ts, stale: false, degraded: '' };
  }

  // 2. 复用同网格的 168h 新鲜缓存（省一半首页上游调用）
  const wHit = weekCache.get('w:' + key);
  if (wHit && now - wHit.ts < effectiveWeekTtlMs()) {
    weekCache.delete('w:' + key);
    weekCache.set('w:' + key, wHit);
    return { hours: slice24hFromWeek(wHit.hours, now), ts: wHit.ts, stale: false, degraded: '' };
  }

  const staleHit = pickStalePoint(key, now);

  // 3. 额度 ≥ 80% 时，低优先级热力图/全球视图直接走缓存，不碰上游
  if (priority === 'low' && quota.pressure().gridPaused) {
    if (staleHit) return { hours: staleHit.hours, ts: staleHit.ts, stale: true, degraded: 'grid_paused' };
    return { hours: null, ts: 0, stale: false, degraded: 'grid_paused' };
  }

  if (negCache.get(key)) {
    if (staleHit) return { hours: staleHit.hours, ts: staleHit.ts, stale: true, degraded: '' };
    return null;
  }

  const got = await runUpstream(key, () => requestPoint(lat, lon, key, priority));
  if (got && got.hours) return { hours: got.hours, ts: got.ts, stale: false, degraded: '' };

  const degraded = degradedFromReason(got && got.blocked);
  if (staleHit) {
    return { hours: staleHit.hours, ts: staleHit.ts, stale: true, degraded: degraded || 'stale' };
  }
  return degraded ? { hours: null, ts: 0, stale: false, degraded } : null;
}

async function requestPoint(lat, lon, key, priority = 'high') {
  const now = Date.now();
  const loc = round05(lon).toFixed(2) + ',' + round05(lat).toFixed(2);
  if (!quota.reserve('24h', { priority })) return { blocked: quota.reason };
  const url = 'https://' + QW_HOST + '/v7/weather/24h?location=' + loc + '&key=' + QW_KEY;
  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), 8000);
  try {
    const res = await fetch(url, { signal: ac.signal, headers: { 'Accept-Encoding': 'identity' } });
    if (!res.ok) {
      if (res.body) await res.body.cancel();
      if (res.status === 402) {
        quota.backoff(res.headers?.get('retry-after'), 3600000);
        log('upstream quota 402');
        return { blocked: 'upstream_quota' };
      }
      if (res.status === 429) {
        quota.backoff(res.headers?.get('retry-after'));
        return { blocked: 'upstream_cooldown' };
      }
      // 400 = 和风不支持该坐标（海面/境外），属正常，短期不再重试
      negCache.set(key, true);
      log('upstream http', res.status);
      return null;
    }
    const body = await res.json();
    if (body.code !== '200' || !Array.isArray(body.hourly)) {
      if (body.code === '402') {
        quota.backoff(null, 3600000);
        log('upstream quota code 402');
        return { blocked: 'upstream_quota' };
      }
      if (body.code === '429') {
        quota.backoff();
        return { blocked: 'upstream_cooldown' };
      }
      negCache.set(key, true);
      log('upstream code', body.code);
      return null;
    }
    const hours = body.hourly.map(simplify);
    // 超上限时循环淘汰最早插入的条目
    while (cache.size >= MAX_KEYS) {
      const oldest = cache.keys().next().value;
      if (oldest === undefined) break;
      cache.delete(oldest);
    }
    cache.set(key, { ts: now, hours });
    scheduleSave();
    return { hours, ts: now };
  } catch (e) {
    negCache.set(key, true);
    log('fetch fail', e.name);
    return null;
  } finally {
    clearTimeout(timer);
  }
}

/** 7 天逐时（168 小时）：一天更新几次就够，缓存 3 小时，超额时 24h 陈旧缓存兜底 */
async function fetchWeek(lat, lon) {
  const key = 'w:' + round05(lat) + ',' + round05(lon);
  const now = Date.now();
  const hit = weekCache.get(key);
  if (hit && now - hit.ts < effectiveWeekTtlMs()) {
    weekCache.delete(key);
    weekCache.set(key, hit);
    return { hours: hit.hours, ts: hit.ts, stale: false, degraded: '' };
  }
  const staleHit = (hit && now - hit.ts < STALE_MAX_MS) ? { hours: hit.hours, ts: hit.ts } : null;
  if (negCache.get(key)) {
    if (staleHit) return { hours: staleHit.hours, ts: staleHit.ts, stale: true, degraded: '' };
    return null;
  }
  const got = await runUpstream(key, () => requestWeek(lat, lon, key));
  if (got && got.hours) return { hours: got.hours, ts: got.ts, stale: false, degraded: '' };

  const degraded = degradedFromReason(got && got.blocked);
  if (staleHit) {
    return { hours: staleHit.hours, ts: staleHit.ts, stale: true, degraded: degraded || 'stale' };
  }
  return degraded ? { hours: null, ts: 0, stale: false, degraded } : null;
}

async function requestWeek(lat, lon, key) {
  const now = Date.now();
  const loc = round05(lon).toFixed(2) + ',' + round05(lat).toFixed(2);
  if (!quota.reserve('168h', { priority: 'high' })) return { blocked: quota.reason };
  const url = 'https://' + QW_HOST + '/v7/weather/168h?location=' + loc + '&key=' + QW_KEY;
  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), 12000);
  try {
    const res = await fetch(url, { signal: ac.signal, headers: { 'Accept-Encoding': 'identity' } });
    if (!res.ok) {
      if (res.body) await res.body.cancel();
      if (res.status === 402) {
        quota.backoff(res.headers?.get('retry-after'), 3600000);
        log('week quota 402');
        return { blocked: 'upstream_quota' };
      }
      if (res.status === 429) {
        quota.backoff(res.headers?.get('retry-after'));
        return { blocked: 'upstream_cooldown' };
      }
      negCache.set(key, true);
      log('week http', res.status);
      return null;
    }
    const body = await res.json();
    if (body.code !== '200' || !Array.isArray(body.hourly)) {
      if (body.code === '402') {
        quota.backoff(null, 3600000);
        log('week quota code 402');
        return { blocked: 'upstream_quota' };
      }
      if (body.code === '429') {
        quota.backoff();
        return { blocked: 'upstream_cooldown' };
      }
      negCache.set(key, true);
      log('week code', body.code);
      return null;
    }
    const hours = body.hourly.map(simplify);
    while (weekCache.size >= WEEK_MAX) {
      const oldest = weekCache.keys().next().value;
      if (oldest === undefined) break;
      weekCache.delete(oldest);
    }
    weekCache.set(key, { ts: now, hours });
    scheduleSave();
    return { hours, ts: now };
  } catch (e) {
    negCache.set(key, true);
    log('week fail', e.name);
    return null;
  } finally {
    clearTimeout(timer);
  }
}

function simplifyAir(body) {
  if (!body || !Array.isArray(body.indexes) || body.indexes.length === 0) return null;
  const idx = body.indexes.find((x) => x && x.code === 'cn-mee')
    || body.indexes.find((x) => x && x.code === 'qaqi')
    || body.indexes[0];
  if (!idx || !Number.isFinite(Number(idx.aqi))) return null;
  const out = {
    aqi: Math.round(Number(idx.aqi)),
    cat: typeof idx.category === 'string' ? idx.category : ''
  };
  if (Array.isArray(body.pollutants)) {
    for (const p of body.pollutants) {
      if (!p || !p.concentration || !Number.isFinite(Number(p.concentration.value))) continue;
      if (p.code === 'pm2p5') out.pm25 = Math.round(Number(p.concentration.value));
      else if (p.code === 'pm10') out.pm10 = Math.round(Number(p.concentration.value));
    }
  }
  return out;
}

function effectiveAirTtlMs() {
  const p = quota.pressure();
  if (p.exhausted) return AIR_TTL;
  if (p.ratio >= 0.8) return AIR_TTL * 2;
  return AIR_TTL;
}

/** 空气质量实况（和风 /airquality/v1/current）：0.5° 格点缓存 3 小时，低优先级不挤占核心天气额度 */
async function fetchAir(lat, lon) {
  if (!supportedCoordinates(lat, lon)) return null;
  const key = 'a:' + round05(lat) + ',' + round05(lon);
  const now = Date.now();
  const hit = airCache.get(key);
  if (hit && now - hit.ts < effectiveAirTtlMs()) {
    airCache.delete(key);
    airCache.set(key, hit);
    return hit.air;
  }
  const staleAir = (hit && now - hit.ts < STALE_MAX_MS) ? hit.air : null;
  if (quota.pressure().gridPaused || negCache.get(key)) {
    return staleAir;
  }
  const got = await runUpstream(key, () => requestAir(lat, lon, key));
  return (got && got.air) ? got.air : staleAir;
}

async function requestAir(lat, lon, key) {
  const now = Date.now();
  const rLat = round05(lat).toFixed(2);
  const rLon = round05(lon).toFixed(2);
  if (!quota.reserve('air', { priority: 'low' })) return null;
  const url = 'https://' + QW_HOST + '/airquality/v1/current/' + rLat + '/' + rLon + '?key=' + QW_KEY;
  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), 6000);
  try {
    const res = await fetch(url, { signal: ac.signal, headers: { 'Accept-Encoding': 'identity' } });
    if (!res.ok) {
      if (res.body) await res.body.cancel();
      if (res.status === 402) {
        quota.backoff(res.headers?.get('retry-after'), 3600000);
        log('air quota 402');
      } else if (res.status === 429) {
        quota.backoff(res.headers?.get('retry-after'));
      } else {
        negCache.set(key, true);
        log('air http', res.status);
      }
      return null;
    }
    const body = await res.json();
    const air = simplifyAir(body);
    if (!air) {
      negCache.set(key, true);
      return null;
    }
    while (airCache.size >= AIR_MAX) {
      const oldest = airCache.keys().next().value;
      if (oldest === undefined) break;
      airCache.delete(oldest);
    }
    airCache.set(key, { ts: now, air });
    scheduleSave();
    return { air, ts: now };
  } catch (e) {
    negCache.set(key, true);
    log('air fail', e.name);
    return null;
  } finally {
    clearTimeout(timer);
  }
}

function haversineKm(lat1, lon1, lat2, lon2) {
  const rad = Math.PI / 180;
  const dLat = (lat2 - lat1) * rad;
  const dLon = (lon2 - lon1) * rad;
  const a = Math.sin(dLat / 2) ** 2
    + Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.sin(dLon / 2) ** 2;
  return 6371 * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

/**
 * 纯内存扫描已有缓存（0 次额外和风调用）：
 * 从周边 25..300 km 的新鲜 0.5° 格点缓存里，挑出今夜夜间云量最低（<=35% 且无明显降水）的候选晴夜点。
 */
function findBestCachedNearby(lat, lon) {
  const now = Date.now();
  const maxAgeMs = 4 * 60 * 60 * 1000;
  const selfCoord = round05(lat) + ',' + round05(lon);
  const seen = new Set([selfCoord]);
  let best = null;
  let bestRank = 1e9;

  const scanMap = (m) => {
    for (const [k, entry] of m.entries()) {
      if (!entry || !Array.isArray(entry.hours) || entry.hours.length < 6) continue;
      if (now - entry.ts > maxAgeMs) continue;
      const coord = k.startsWith('w:') ? k.slice(2) : k;
      if (seen.has(coord)) continue;
      seen.add(coord);
      const parts = coord.split(',');
      const cLat = Number(parts[0]);
      const cLon = Number(parts[1]);
      if (!Number.isFinite(cLat) || !Number.isFinite(cLon)) continue;
      const km = haversineKm(lat, lon, cLat, cLon);
      if (km < 25 || km > 300) continue;

      // 仅看未来 24h 内当地夜间时段（18:00..06:00）平均云量与最大降水
      let cloudSum = 0;
      let cnt = 0;
      let maxP = 0;
      const lim = Math.min(24, entry.hours.length);
      for (let i = 0; i < lim; i++) {
        const h = entry.hours[i];
        if (!h || typeof h.t !== 'string' || h.t.length < 13) continue;
        const hh = Number(h.t.slice(11, 13));
        if (hh < 18 && hh > 6) continue;
        cloudSum += Number.isFinite(h.c) ? h.c : 100;
        if (Number.isFinite(h.p) && h.p > maxP) maxP = h.p;
        cnt++;
      }
      if (cnt < 3 || maxP >= 0.3) continue;
      const meanCloud = cloudSum / cnt;
      if (meanCloud > 35) continue;
      // 云量优先，兼顾车程距离
      const rank = meanCloud + km * 0.06;
      if (rank < bestRank) {
        bestRank = rank;
        best = { lat: cLat, lon: cLon, cloud: Math.round(meanCloud), precip: Number(maxP.toFixed(1)) };
      }
    }
  };

  scanMap(weekCache);
  scanMap(cache);
  return best;
}

async function handleWeek(u) {
  const { lat, lon } = readCoordinates(u.searchParams);
  const wantAir = u.searchParams.get('air') === '1';
  const [got, air] = await Promise.all([
    fetchWeek(lat, lon),
    wantAir ? fetchAir(lat, lon) : Promise.resolve(null)
  ]);
  if (!got || !got.hours) {
    const body = { ok: false, points: [] };
    if (got && got.degraded) body.degraded = got.degraded;
    return body;
  }
  const age = Math.max(0, Math.round((Date.now() - got.ts) / 1000));
  const body = { ok: true, age, hours: got.hours };
  if (air) body.air = air;
  const crowd = feedbackMgr.crowdSummary(lat, lon);
  if (crowd) body.crowd = crowd;
  const bestSpot = findBestCachedNearby(lat, lon);
  if (bestSpot) body.bestSpot = bestSpot;
  if (got.stale) body.stale = true;
  if (got.degraded) body.degraded = got.degraded;
  return body;
}

function buildGrid(lat, lon, spanKm, n) {
  // spanKm 是总跨度，不是步长：步长 = 跨度 /(n-1)
  const half = (n - 1) / 2;
  const dLat = spanKm / (n - 1) / 111.0;
  const dLon = spanKm / (n - 1) / (111.0 * Math.max(0.2, Math.cos(lat * Math.PI / 180)));
  const pts = [];
  for (let i = 0; i < n; i++) {
    for (let j = 0; j < n; j++) {
      pts.push({ lat: lat + (i - half) * dLat, lon: lon + (j - half) * dLon });
    }
  }
  return pts;
}

async function handleGrid(u) {
  const { lat, lon } = readCoordinates(u.searchParams);
  const span = readNumber(u.searchParams, 'span', 100, 5000, 150);
  const n = readNumber(u.searchParams, 'n', 3, 9, 7, true);

  const pts = buildGrid(lat, lon, span, n);
  // 去重：同一 0.5° 只取一次上游
  const uniq = new Map();
  for (const point of pts) {
    if (supportedCoordinates(point.lat, point.lon)) {
      uniq.set(round05(point.lat) + ',' + round05(point.lon), point);
    }
  }
  const keys = Array.from(uniq.keys());
  const out = new Map();

  const CONC = 6;
  for (let i = 0; i < keys.length; i += CONC) {
    const slice = keys.slice(i, i + CONC);
    await Promise.all(slice.map(async (k) => {
      const p = uniq.get(k);
      const got = await fetchPoint(p.lat, p.lon, { priority: 'low' });
      if (got) out.set(k, got);
    }));
  }

  const nowMs = Date.now();
  let oldestSec = 0;
  let anyStale = false;
  let degraded = '';
  const points = pts.map((p) => {
    const got = supportedCoordinates(p.lat, p.lon)
      ? out.get(round05(p.lat) + ',' + round05(p.lon)) || null : null;
    if (got && got.stale) anyStale = true;
    if (got && got.degraded && !degraded) degraded = got.degraded;
    const hasHours = !!(got && got.hours);
    const age = hasHours ? Math.max(0, Math.round((nowMs - got.ts) / 1000)) : null;
    if (age !== null && age > oldestSec) oldestSec = age;
    return {
      lat: Number(p.lat.toFixed(4)),
      lon: Number(p.lon.toFixed(4)),
      age,
      hours: hasHours ? got.hours : null
    };
  });
  const ok = points.filter((p) => p.hours).length;
  const body = { ok: ok > 0, okPoints: ok, total: points.length, span, n, oldestAge: oldestSec, points };
  if (anyStale) body.stale = true;
  if (degraded) body.degraded = degraded;
  return body;
}

async function handleWorld() {
  const out = [];
  let anyStale = false;
  let degraded = '';
  const CONC = 8;
  for (let i = 0; i < WORLD_CITIES.length; i += CONC) {
    const slice = WORLD_CITIES.slice(i, i + CONC);
    const rows = await Promise.all(slice.map(async ([name, lat, lon]) => {
      const got = await fetchPoint(lat, lon, { priority: 'low' });
      if (got && got.stale) anyStale = true;
      if (got && got.degraded && !degraded) degraded = got.degraded;
      const hasHours = !!(got && got.hours);
      const age = hasHours ? Math.max(0, Math.round((Date.now() - got.ts) / 1000)) : null;
      return { name, lat, lon, age, hours: hasHours ? got.hours : null };
    }));
    for (const r of rows) out.push(r);
  }
  const ok = out.filter((p) => p.hours).length;
  const body = { ok: ok > 0, okPoints: ok, total: out.length, points: out };
  if (anyStale) body.stale = true;
  if (degraded) body.degraded = degraded;
  return body;
}

async function handleWx(u) {
  const { lat, lon } = readCoordinates(u.searchParams);
  const wantAir = u.searchParams.get('air') === '1';
  const [got, air] = await Promise.all([
    fetchPoint(lat, lon, { priority: 'high' }),
    wantAir ? fetchAir(lat, lon) : Promise.resolve(null)
  ]);
  const hasHours = !!(got && got.hours);
  const age = hasHours ? Math.max(0, Math.round((Date.now() - got.ts) / 1000)) : null;
  const pt = { lat, lon, age, hours: hasHours ? got.hours : null };
  if (air) pt.air = air;
  const body = { ok: hasHours, oldestAge: age ?? 0, points: [pt] };
  const crowd = feedbackMgr.crowdSummary(lat, lon);
  if (crowd) body.crowd = crowd;
  if (got && got.stale) body.stale = true;
  if (got && got.degraded) body.degraded = got.degraded;
  return body;
}

const MAX_FEEDBACK_BODY = 16 * 1024;
const MAX_FEEDBACK_ITEMS = 30;

function readJsonBody(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let settled = false;
    req.on('data', (chunk) => {
      if (settled) return;
      total += chunk.length;
      if (total > maxBytes) {
        settled = true;
        reject(new Error('body_too_large'));
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (settled) return;
      settled = true;
      try {
        const text = Buffer.concat(chunks).toString('utf8');
        resolve(text.length > 0 ? JSON.parse(text) : {});
      } catch (e) {
        reject(new Error('bad_json'));
      }
    });
    req.on('error', () => {
      if (settled) return;
      settled = true;
      reject(new Error('read_error'));
    });
  });
}

/**
 * 接收客户端匿名云量实况反馈（POST /v1/feedback）：
 * 隐私边界：不落盘 IP/UA/设备号，仅通过内存日轮换随机盐做同槽去重与合并覆盖，
 * 并维护近 2 小时 0.5° 粗网格周边实况速报（K-匿名 n >= 3）。
 */
let biasCacheMtime = -1;
let biasCacheDoc = { ok: true, updatedAt: '', grids: {} };

/**
 * 阶段 2：读取区域气象模型偏置图谱（GET /v1/bias），按文件 mtime 内存缓存，
 * 文件尚未生成时安全返回空表，客户端冷启动（本地 < 3 晚）平滑兜底。
 */
function handleBias() {
  try {
    const st = fs.statSync(BIAS_FILE);
    if (st.mtimeMs !== biasCacheMtime) {
      const parsed = JSON.parse(fs.readFileSync(BIAS_FILE, 'utf8'));
      const grids = (parsed && typeof parsed.grids === 'object' && !Array.isArray(parsed.grids))
        ? parsed.grids : {};
      biasCacheDoc = {
        ok: true,
        updatedAt: typeof parsed.updatedAt === 'string' ? parsed.updatedAt : '',
        grids
      };
      biasCacheMtime = st.mtimeMs;
    }
    return biasCacheDoc;
  } catch {
    biasCacheMtime = -1;
    biasCacheDoc = { ok: true, updatedAt: '', grids: {} };
    return biasCacheDoc;
  }
}

async function handleFeedback(req, ip) {
  if ((req.method || 'GET').toUpperCase() !== 'POST') {
    throw new Error('method_not_allowed');
  }
  const body = await readJsonBody(req, MAX_FEEDBACK_BODY);
  if (!body || !Array.isArray(body.items) || body.items.length === 0) {
    throw new Error('bad_items');
  }
  if (body.items.length > MAX_FEEDBACK_ITEMS) {
    throw new Error('too_many_items');
  }
  return feedbackMgr.ingest(body.items, ip);
}

const server = http.createServer(async (req, res) => {
  const ip = clientIp(req, TRUSTED_PROXY);
  const send = (code, obj, sign = false) => {
    const s = JSON.stringify(obj);
    const extraHeaders = sign ? auth.signResponse(s) : {};
    res.writeHead(code, Object.assign({
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      'Content-Length': Buffer.byteLength(s)
    }, extraHeaders));
    res.end(s);
  };

  try {
    const u = new URL(req.url, 'http://x');
    if (u.pathname === '/healthz') {
      return send(200, { ok: true, up: process.uptime(),
        auth: auth.status(),
        cache: { wx: cache.size, week: weekCache.size, air: airCache.size,
          caps: { wx: MAX_KEYS, week: WEEK_MAX, air: AIR_MAX, ipBuckets: IP_BUCKET_CAP } },
        qw: quota.snapshot() });
    }
    const authRes = auth.verifyRequest(req, u.pathname + u.search);
    if (!authRes.ok) return send(401, { ok: false, error: authRes.error });
    if (!allow(ip)) return send(429, { ok: false, error: 'rate_limited' });
    if (u.pathname === '/v1/wx') return send(200, await handleWx(u), true);
    if (u.pathname === '/v1/grid') return send(200, await handleGrid(u), true);
    if (u.pathname === '/v1/world') return send(200, await handleWorld(), true);
    if (u.pathname === '/v1/week') return send(200, await handleWeek(u), true);
    if (u.pathname === '/v1/bias') return send(200, handleBias(), true);
    if (u.pathname === '/v1/feedback') return send(200, await handleFeedback(req, ip), true);
    send(404, { ok: false, error: 'not_found' });
  } catch (e) {
    send(400, { ok: false, error: e.message });
  }
});

server.on('close', () => {
  clearTimeout(saveTimer);
  feedbackMgr.flushAll();
});

if (require.main === module) {
  loadCache();
  server.listen(PORT, '127.0.0.1', () => log('nightwindow-api listening on', PORT,
    'cache keys', cache.size, 'qwd', quota.snapshot().dayCalls));

  for (const sig of ['SIGTERM', 'SIGINT']) {
    process.on(sig, () => {
      log('shutting down, flushing cache & pending feedback', sig);
      saveNow();
      feedbackMgr.flushAll();
      process.exit(0);
    });
  }
}

module.exports = { server };
