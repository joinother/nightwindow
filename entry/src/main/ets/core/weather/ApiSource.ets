import { http } from '@kit.NetworkKit';
import { DayData, HourlyWeather } from '../data/Models';
import { CrowdNowcast } from './WeatherTypes';
import { Logger } from '../../common/Logger';
import { ApiAuth } from './ApiAuth';
import { TZ_UNKNOWN, parseIsoOffsetMin, shiftYmd, formatYmdKey } from '../astro/TzUtil';

/** 网格里的一个点 */
export class ApiGridPoint {
  lat: number = 0;
  lon: number = 0;
  day: DayData | null = null;
}

/**
 * 今夜星自有服务端（阿里云 ECS，https://skyinstrument.cn/nw）。
 *
 * 值和风 Key 都只在服务端，客户端拿不到；
 * 网格一次请求拿回整片数据，不再逐点打上游。
 */
/** 网格缓存条目 */
class GridEntry {
  ts: number = 0;
  points: ApiGridPoint[] = [];
  degraded: string = '';
  stale: boolean = false;
}

/** 服务端纯内存缓存顺带推算出的周边晴夜候选点（0 次额外上游调用） */
export class NearbyClearSpot {
  lat: number = 0;
  lon: number = 0;
  cloud: number = 0;
  precip: number = 0;
}

/** 7 天逐时预报客户端缓存条目（按服务端 0.5° 格点对齐） */
class WeekEntry {
  at: number = 0;
  days: DayData[] = [];
  ageSec: number = 0;
  stale: boolean = false;
  degraded: string = '';
  crowd: CrowdNowcast | null = null;
  bestSpot: NearbyClearSpot | null = null;
}

export class ApiSource {
  static readonly BASE: string = 'https://skyinstrument.cn/nw';
  /** 上次取数时上游数据已经放了多久（秒），用来校正本地缓存起点 */
  static lastAgeSec: number = 0;
  static lastStale: boolean = false;
  static lastDegraded: string = '';
  static lastCrowd: CrowdNowcast | null = null;
  static lastWeekAgeSec: number = 0;
  static lastWeekStale: boolean = false;
  static lastWeekDegraded: string = '';
  static lastWeekCrowd: CrowdNowcast | null = null;
  static lastWeekBestSpot: NearbyClearSpot | null = null;
  static lastGridStale: boolean = false;
  static lastGridDegraded: string = '';
  static lastHttpCode: number = 0;

  /**
   * 客户端网格缓存。
   *
   * 一次 49 点网格约 109KB，而地图来回缩放/平移会反复请求同一片区域。
   * 服务端虽然也有缓存（不打和风），但下载量一点没省——这一层专门省下载。
   */
  private static gridCache: Map<string, GridEntry> = new Map();
  private static readonly GRID_TTL: number = 10 * 60 * 1000;   // 10 分钟
  private static readonly GRID_MAX: number = 30;               // 最多留 30 片区域

  /** 客户端 7 天预报内存缓存与并发去重（与服务端 0.5° 格点对齐，消除粗/精定位连击与地图微移重复请求） */
  private static weekCache: Map<string, WeekEntry> = new Map();
  private static weekInFlight: Map<string, Promise<DayData[]>> = new Map();
  private static readonly WEEK_TTL: number = 10 * 60 * 1000;   // 10 分钟
  private static readonly WEEK_MAX: number = 30;

  private static weekGridKey(lat: number, lon: number): string {
    const rLat: number = Math.round(lat * 2) / 2;
    const rLon: number = Math.round(lon * 2) / 2;
    return rLat.toFixed(1) + ',' + rLon.toFixed(1);
  }

  private static get(path: string): Promise<Record<string, Object> | null> {
    ApiSource.lastHttpCode = 0;
    const req: http.HttpRequest = http.createHttp();
    const headers: Record<string, string> = ApiAuth.buildHeaders('GET', path);
    return req.request(ApiSource.BASE + path, {
      method: http.RequestMethod.GET,
      header: headers,
      connectTimeout: 8000,
      readTimeout: 15000
    }).then((res: http.HttpResponse) => {
      req.destroy();
      ApiSource.lastHttpCode = res.responseCode;
      if (res.responseCode !== 200) {
        Logger.info('api http ' + res.responseCode.toString());
        return null;
      }
      const raw: string = typeof res.result === 'string' ? res.result : '';
      if (!ApiAuth.verifyResponse(res.header, raw)) {
        Logger.error('api response signature rejected for ' + path);
        return null;
      }
      try {
        return JSON.parse(raw) as Record<string, Object>;
      } catch (e) {
        return null;
      }
    }).catch((e: Error) => {
      req.destroy();
      Logger.info('api fail ' + e.message);
      return null;
    });
  }

  /** 小时 (0..23) → 24 小时完整观测夜槽位下标 (12:00=0 .. 23:00=11, 00:00=12 .. 11:00=23)，覆盖全球含极圈超长冬夜 */
  private static nightSlot(hh: number): number {
    if (hh >= 12 && hh <= 23) return hh - 12;
    if (hh >= 0 && hh <= 11) return hh + 12;
    return -1;
  }

  private static parseHour(o: Record<string, Object>, slot: number): HourlyWeather {
    const w: HourlyWeather = new HourlyWeather();
    w.time = slot;
    w.cloud = Number(o['c']);
    w.cloudLow = w.cloud;   // 上游只给总云量，整层按低云处理（保守）
    w.cloudMid = 0;
    w.cloudHigh = 0;
    w.humidity = Number(o['h']);
    w.temp = Number(o['tp']);
    w.dewPoint = Number(o['dw']);
    w.windSpeed = Number(o['ws']);
    w.windDir = Number(o['wd']);
    w.precip = Number(o['p']);
    w.pressure = Number(o['pr']);
    return w;
  }

  private static cloneHour(src: HourlyWeather, slot: number): HourlyWeather {
    const c: HourlyWeather = new HourlyWeather();
    c.time = slot;
    c.cloud = src.cloud;
    c.cloudLow = src.cloudLow;
    c.cloudMid = src.cloudMid;
    c.cloudHigh = src.cloudHigh;
    c.humidity = src.humidity;
    c.temp = src.temp;
    c.dewPoint = src.dewPoint;
    c.windSpeed = src.windSpeed;
    c.windDir = src.windDir;
    c.precip = src.precip;
    c.pressure = src.pressure;
    return c;
  }

  /** 将稀疏的 24 个正午-正午槽位用最近邻补齐，保证下标严格对应 12:00..11:00⁺¹ */
  private static finalizeNight(
    dateStr: string,
    slots: (HourlyWeather | null)[],
    tzOffsetMin: number = TZ_UNKNOWN
  ): DayData {
    const out: HourlyWeather[] = [];
    for (let i = 0; i < 24; i++) {
      let hit: HourlyWeather | null = slots[i];
      if (hit === null) {
        for (let d = 1; d < 24 && hit === null; d++) {
          if (i + d < 24 && slots[i + d] !== null) hit = slots[i + d];
          else if (i - d >= 0 && slots[i - d] !== null) hit = slots[i - d];
        }
      }
      out.push(hit !== null ? ApiSource.cloneHour(hit, i) : new HourlyWeather());
    }
    const d: DayData = new DayData();
    d.date = dateStr;
    d.hourly = out;
    d.tzOffsetMin = tzOffsetMin;
    let humSum: number = 0;
    let windSum: number = 0;
    for (const h of out) { humSum += h.humidity; windSum += h.windSpeed; }
    const n: number = Math.max(1, out.length);
    // 通透度基准（先用湿度粗估；接入实时 AQI 后由 applyAir 覆盖）
    const hum: number = humSum / n;
    d.transp = Math.max(0.35, Math.min(1, 1 - Math.max(0, (hum - 70) / 30) * 0.45));
    d.seeing = Math.max(0.8, Math.min(4, 1.2 + (windSum / n) / 12));
    d.aod = 0.15;
    return d;
  }

  /** 将和风实时空气质量写入 DayData 并校正通透度与 AOD（weight: 今夜 1.0，次夜 0.5） */
  private static applyAir(d: DayData, airObj: Object | undefined, weight: number): void {
    if (airObj === undefined || airObj === null || weight <= 0) return;
    const air: Record<string, Object> = airObj as Record<string, Object>;
    const aqiVal: number = Number(air['aqi']);
    if (!Number.isFinite(aqiVal) || aqiVal < 0) return;
    const pm25Val: number = air['pm25'] !== undefined ? Number(air['pm25']) : -1;
    const pm10Val: number = air['pm10'] !== undefined ? Number(air['pm10']) : -1;
    const cat: string = typeof air['cat'] === 'string' ? (air['cat'] as string) : '';

    if (weight >= 0.99) {
      d.aqi = Math.round(aqiVal);
      d.pm25 = Number.isFinite(pm25Val) && pm25Val >= 0 ? Math.round(pm25Val) : -1;
      d.pm10 = Number.isFinite(pm10Val) && pm10Val >= 0 ? Math.round(pm10Val) : -1;
      d.airCat = cat;
    }

    let humSum: number = 0;
    for (const h of d.hourly) humSum += h.humidity;
    const hum: number = d.hourly.length > 0 ? humSum / d.hourly.length : 60;
    const realTransp: number = Math.max(0.25, Math.min(1.0,
      1.0 - Math.min(0.55, aqiVal / 360) - Math.max(0, (hum - 70) / 30) * 0.30));
    const realAod: number = (Number.isFinite(pm25Val) && pm25Val >= 0)
      ? Math.max(0.06, Math.min(0.85, 0.06 + (pm25Val / 120) * 0.45))
      : Math.max(0.06, Math.min(0.85, 0.06 + (aqiVal / 220) * 0.45));

    d.transp = d.transp * (1 - weight) + realTransp * weight;
    d.aod = d.aod * (1 - weight) + realAod * weight;
  }

  /** hours 数组 → 对齐到 12:00–11:00⁺¹ 的 24 槽 DayData */
  private static toDay(hours: Record<string, Object>[]): DayData {
    const slots: (HourlyWeather | null)[] = new Array<HourlyWeather | null>(24).fill(null);
    let dateStr: string = hours.length > 0 ? ((hours[0]['t'] as string) ?? '').substring(0, 10) : '';
    let tzOffsetMin: number = TZ_UNKNOWN;
    let matched: number = 0;

    for (let i = 0; i < hours.length; i++) {
      const o: Record<string, Object> = hours[i];
      const t: string = (o['t'] as string) ?? '';
      if (tzOffsetMin === TZ_UNKNOWN && t.length >= 16) {
        tzOffsetMin = parseIsoOffsetMin(t);
      }
      if (t.length < 13) continue;
      const hh: number = Number(t.substring(11, 13));
      const slot: number = ApiSource.nightSlot(hh);
      if (slot < 0 || slots[slot] !== null) continue;
      if (slot <= 11 && t.length >= 10) dateStr = t.substring(0, 10);
      slots[slot] = ApiSource.parseHour(o, slot);
      matched++;
    }

    // 极端情况下无有效时间戳，退回前 24 条
    if (matched === 0) {
      for (let i = 0; i < Math.min(24, hours.length); i++) {
        slots[i] = ApiSource.parseHour(hours[i], i);
      }
    }
    return ApiSource.finalizeNight(dateStr, slots, tzOffsetMin);
  }

  /** 解析服务端返回的周边实况聚合字段（严格校验 n >= 3 与 0..3 档位） */
  private static parseCrowd(raw: Object | undefined): CrowdNowcast | null {
    if (raw === undefined || raw === null) return null;
    const o: Record<string, Object> = raw as Record<string, Object>;
    const n: number = Number(o['n']);
    const level: number = Number(o['level']);
    const obsCloud: number = Number(o['obsCloud']);
    const updatedAt: number = Number(o['updatedAt']);
    if (!Number.isInteger(n) || n < 3) return null;
    if (!Number.isInteger(level) || level < 0 || level > 3) return null;
    if (!Number.isFinite(obsCloud) || obsCloud < 0 || obsCloud > 100) return null;
    const c: CrowdNowcast = new CrowdNowcast();
    c.n = n;
    c.level = level;
    c.obsCloud = Math.round(obsCloud);
    c.updatedAt = Number.isFinite(updatedAt) && updatedAt > 0 ? updatedAt : Date.now();
    return c;
  }

  /** 单点天气（withAir=false 时省去实时空气质量查询，适合暗夜备选点轻量核验） */
  static async wx(lat: number, lon: number, withAir: boolean = true): Promise<DayData | null> {
    ApiSource.lastAgeSec = 0;
    ApiSource.lastStale = false;
    ApiSource.lastDegraded = '';
    ApiSource.lastCrowd = null;
    const j: Record<string, Object> | null =
      await ApiSource.get('/v1/wx?lat=' + lat.toFixed(3) + '&lon=' + lon.toFixed(3) + (withAir ? '&air=1' : ''));
    if (j === null) {
      ApiSource.lastDegraded = ApiSource.lastHttpCode === 429 ? 'rate_limited' : 'offline';
      return null;
    }
    ApiSource.lastStale = j['stale'] === true;
    ApiSource.lastDegraded = typeof j['degraded'] === 'string' ? (j['degraded'] as string) : '';
    ApiSource.lastCrowd = ApiSource.parseCrowd(j['crowd']);
    if (j['ok'] !== true) return null;
    const pts: Record<string, Object>[] = j['points'] as Record<string, Object>[];
    if (pts === undefined || pts.length === 0) return null;
    const ageRaw: Object | undefined = pts[0]['age'];
    ApiSource.lastAgeSec = ageRaw === undefined || ageRaw === null ? 0 : Number(ageRaw);
    const hours: Record<string, Object>[] = pts[0]['hours'] as Record<string, Object>[];
    if (hours === undefined || hours === null || hours.length === 0) return null;
    const day: DayData = ApiSource.toDay(hours);
    ApiSource.applyAir(day, pts[0]['air'], 1.0);
    return day;
  }

  private static parseBestSpot(raw: Object | undefined): NearbyClearSpot | null {
    if (raw === undefined || raw === null) return null;
    const o: Record<string, Object> = raw as Record<string, Object>;
    const lat: number = Number(o['lat']);
    const lon: number = Number(o['lon']);
    const cloud: number = Number(o['cloud']);
    const precip: number = o['precip'] !== undefined ? Number(o['precip']) : 0;
    if (!Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 85 || Math.abs(lon) > 180) {
      return null;
    }
    if (!Number.isFinite(cloud) || cloud < 0 || cloud > 100) return null;
    const s: NearbyClearSpot = new NearbyClearSpot();
    s.lat = lat;
    s.lon = lon;
    s.cloud = Math.round(cloud);
    s.precip = Number.isFinite(precip) && precip >= 0 ? precip : 0;
    return s;
  }

  /**
   * 7 天逐时（168 小时）→ 按 24 小时正午-正午观测夜（12:00..11:00⁺¹）分组。
   */
  static async week(lat: number, lon: number, force: boolean = false): Promise<DayData[]> {
    const cacheKey: string = ApiSource.weekGridKey(lat, lon);
    if (!force) {
      const hit: WeekEntry | undefined = ApiSource.weekCache.get(cacheKey);
      if (hit !== undefined && Date.now() - hit.at < ApiSource.WEEK_TTL) {
        const elapsedSec: number = Math.max(0, Math.round((Date.now() - hit.at) / 1000));
        ApiSource.lastWeekAgeSec = hit.ageSec + elapsedSec;
        ApiSource.lastWeekStale = hit.stale;
        ApiSource.lastWeekDegraded = hit.degraded;
        ApiSource.lastWeekCrowd = hit.crowd;
        ApiSource.lastWeekBestSpot = hit.bestSpot;
        return hit.days;
      }
      const pending: Promise<DayData[]> | undefined = ApiSource.weekInFlight.get(cacheKey);
      if (pending !== undefined) {
        return pending;
      }
    }

    const task: Promise<DayData[]> = ApiSource.fetchWeek(lat, lon, cacheKey);
    ApiSource.weekInFlight.set(cacheKey, task);
    try {
      return await task;
    } finally {
      if (ApiSource.weekInFlight.get(cacheKey) === task) {
        ApiSource.weekInFlight.delete(cacheKey);
      }
    }
  }

  private static async fetchWeek(lat: number, lon: number, cacheKey: string): Promise<DayData[]> {
    ApiSource.lastWeekAgeSec = 0;
    ApiSource.lastWeekStale = false;
    ApiSource.lastWeekDegraded = '';
    ApiSource.lastWeekCrowd = null;
    ApiSource.lastWeekBestSpot = null;
    const j: Record<string, Object> | null =
      await ApiSource.get('/v1/week?lat=' + lat.toFixed(3) + '&lon=' + lon.toFixed(3) + '&air=1');
    const out: DayData[] = [];
    if (j === null) {
      ApiSource.lastWeekDegraded = ApiSource.lastHttpCode === 429 ? 'rate_limited' : 'offline';
      return out;
    }
    ApiSource.lastWeekStale = j['stale'] === true;
    ApiSource.lastWeekDegraded = typeof j['degraded'] === 'string' ? (j['degraded'] as string) : '';
    ApiSource.lastWeekCrowd = ApiSource.parseCrowd(j['crowd']);
    ApiSource.lastWeekBestSpot = ApiSource.parseBestSpot(j['bestSpot']);
    if (j['ok'] !== true) return out;
    const ageRaw: Object | undefined = j['age'];
    ApiSource.lastWeekAgeSec = ageRaw === undefined || ageRaw === null ? 0 : Number(ageRaw);
    const hours: Record<string, Object>[] = j['hours'] as Record<string, Object>[];
    if (hours === undefined || hours === null) return out;

    const byDate: Map<string, (HourlyWeather | null)[]> = new Map();
    const counts: Map<string, number> = new Map();
    const tzByDate: Map<string, number> = new Map();
    let fallbackTzMin: number = TZ_UNKNOWN;
    for (const o of hours) {
      const t: string = (o['t'] as string) ?? '';
      const parsedTz: number = t.length >= 16 ? parseIsoOffsetMin(t) : TZ_UNKNOWN;
      if (fallbackTzMin === TZ_UNKNOWN && parsedTz !== TZ_UNKNOWN) {
        fallbackTzMin = parsedTz;
      }
      if (t.length < 13) continue;
      const hh: number = Number(t.substring(11, 13));
      const slot: number = ApiSource.nightSlot(hh);
      if (slot < 0) continue;
      let dateStr: string = t.substring(0, 10);
      if (hh < 12 && dateStr.length === 10) {
        // 00:00–11:00 归到前一天正午-正午观测夜（纯 UTC 日历减 1 天，免疫本机夏令时跳变）
        const y: number = Number(dateStr.substring(0, 4));
        const m: number = Number(dateStr.substring(5, 7));
        const d: number = Number(dateStr.substring(8, 10));
        if (Number.isFinite(y) && Number.isFinite(m) && Number.isFinite(d)) {
          dateStr = formatYmdKey(shiftYmd([y, m, d], -1));
        }
      }
      let slots: (HourlyWeather | null)[] | undefined = byDate.get(dateStr);
      if (slots === undefined) {
        slots = new Array<HourlyWeather | null>(24).fill(null);
        byDate.set(dateStr, slots);
        counts.set(dateStr, 0);
      }
      if (parsedTz !== TZ_UNKNOWN && !tzByDate.has(dateStr)) {
        tzByDate.set(dateStr, parsedTz);
      }
      if (slots[slot] === null) {
        slots[slot] = ApiSource.parseHour(o, slot);
        counts.set(dateStr, (counts.get(dateStr) as number) + 1);
      }
    }

    for (const dateStr of byDate.keys()) {
      const cnt: number = counts.get(dateStr) ?? 0;
      if (cnt < 4) continue;
      const slots: (HourlyWeather | null)[] = byDate.get(dateStr) as (HourlyWeather | null)[];
      const dayTz: number = tzByDate.has(dateStr) ? (tzByDate.get(dateStr) as number) : fallbackTzMin;
      out.push(ApiSource.finalizeNight(dateStr, slots, dayTz));
    }
    out.sort((a: DayData, b: DayData) => a.date < b.date ? -1 : 1);
    const airObj: Object | undefined = j['air'];
    if (airObj !== undefined && airObj !== null) {
      if (out.length > 0) ApiSource.applyAir(out[0], airObj, 1.0);
      if (out.length > 1) ApiSource.applyAir(out[1], airObj, 0.45);
    }
    if (out.length > 0 && ApiSource.lastWeekDegraded.length === 0) {
      if (ApiSource.weekCache.size >= ApiSource.WEEK_MAX) {
        const oldestKey: string | undefined = ApiSource.weekCache.keys().next().value;
        if (oldestKey !== undefined) ApiSource.weekCache.delete(oldestKey);
      }
      const entry: WeekEntry = new WeekEntry();
      entry.at = Date.now();
      entry.days = out;
      entry.ageSec = ApiSource.lastWeekAgeSec;
      entry.stale = ApiSource.lastWeekStale;
      entry.degraded = ApiSource.lastWeekDegraded;
      entry.crowd = ApiSource.lastWeekCrowd;
      entry.bestSpot = ApiSource.lastWeekBestSpot;
      ApiSource.weekCache.set(cacheKey, entry);
    }
    return out;
  }

  /** 世界视图：按城市点取数（海面太密会全是 400） */
  static async world(): Promise<ApiGridPoint[]> {
    ApiSource.lastGridStale = false;
    ApiSource.lastGridDegraded = '';
    const j: Record<string, Object> | null = await ApiSource.get('/v1/world');
    const out: ApiGridPoint[] = [];
    if (j === null) {
      ApiSource.lastGridDegraded = 'offline';
      return out;
    }
    ApiSource.lastGridStale = j['stale'] === true;
    ApiSource.lastGridDegraded = typeof j['degraded'] === 'string' ? (j['degraded'] as string) : '';
    const pts: Record<string, Object>[] = j['points'] as Record<string, Object>[];
    if (pts === undefined) return out;
    for (const p of pts) {
      const hours: Record<string, Object>[] = p['hours'] as Record<string, Object>[];
      if (hours === undefined || hours === null || hours.length === 0) continue;
      const g: ApiGridPoint = new ApiGridPoint();
      g.lat = Number(p['lat']);
      g.lon = Number(p['lon']);
      g.day = ApiSource.toDay(hours);
      out.push(g);
    }
    return out;
  }

  /** 网格缓存的键：坐标留 2 位（约 1km）、跨度按 10km 归档，缩放几档内算同一片 */
  private static gridKey(lat: number, lon: number, spanKm: number, n: number): string {
    return lat.toFixed(2) + ',' + lon.toFixed(2) + ','
      + Math.round(spanKm / 10).toString() + ',' + n.toString();
  }

  /** 一次取回整片网格（带 10 分钟本地缓存） */
  static async grid(lat: number, lon: number, spanKm: number, n: number): Promise<ApiGridPoint[]> {
    const key: string = ApiSource.gridKey(lat, lon, spanKm, n);
    const hit: GridEntry | undefined = ApiSource.gridCache.get(key);
    if (hit !== undefined && Date.now() - hit.ts < ApiSource.GRID_TTL) {
      console.info('NightWindow gridCache hit ' + key + ' n=' + hit.points.length.toString());
      // 命中就刷新顺序，近似 LRU
      ApiSource.gridCache.delete(key);
      ApiSource.gridCache.set(key, hit);
      ApiSource.lastGridStale = hit.stale;
      ApiSource.lastGridDegraded = hit.degraded;
      return hit.points;
    }
    console.info('NightWindow gridCache miss ' + key);
    ApiSource.lastGridStale = false;
    ApiSource.lastGridDegraded = '';

    const path: string = '/v1/grid?lat=' + lat.toFixed(3) + '&lon=' + lon.toFixed(3)
      + '&span=' + Math.round(spanKm).toString() + '&n=' + n.toString();
    const j: Record<string, Object> | null = await ApiSource.get(path);
    const out: ApiGridPoint[] = [];
    if (j === null) {
      ApiSource.lastGridDegraded = 'offline';
      return out;
    }
    ApiSource.lastGridStale = j['stale'] === true;
    ApiSource.lastGridDegraded = typeof j['degraded'] === 'string' ? (j['degraded'] as string) : '';
    const pts: Record<string, Object>[] = j['points'] as Record<string, Object>[];
    if (pts === undefined) return out;
    let validCount: number = 0;
    for (const p of pts) {
      const g: ApiGridPoint = new ApiGridPoint();
      g.lat = Number(p['lat']);
      g.lon = Number(p['lon']);
      const hours: Record<string, Object>[] = p['hours'] as Record<string, Object>[];
      g.day = (hours === undefined || hours === null || hours.length === 0)
        ? null : ApiSource.toDay(hours);
      if (g.day !== null) validCount++;
      out.push(g);
    }
    if (validCount > 0) {
      const e: GridEntry = new GridEntry();
      e.ts = Date.now();
      e.points = out;
      e.stale = ApiSource.lastGridStale;
      e.degraded = ApiSource.lastGridDegraded;
      ApiSource.gridCache.set(key, e);
      // 超出上限时丢掉最早插入的一片
      while (ApiSource.gridCache.size > ApiSource.GRID_MAX) {
        const oldest: string = ApiSource.gridCache.keys().next().value as string;
        ApiSource.gridCache.delete(oldest);
      }
    }
    return out;
  }
}
