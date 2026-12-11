import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { connection } from '@kit.NetworkKit';
import { DayData, HourlyWeather } from '../data/Models';
import { TZ_UNKNOWN } from '../astro/TzUtil';
import { CrowdNowcast, WeatherBundle, WeatherSourceKind } from './WeatherTypes';
import { ApiSource } from './ApiSource';
import { Logger } from '../../common/Logger';

/**
 * 天气取数：多源降级 + 30 分钟缓存。
 *
 * 华为 Weather Kit 已排除：官方文档明确「仅面向系统应用开放，暂不对外开放」，
 * 第三方应用无法申请，因此境内主源只有和风天气。
 *
 * L0 今夜星服务端（阿里云 ECS，代调和风，Key 不下发到客户端）
 * L1 本地缓存（30 分钟内直接用，超时仍作兜底）
 * L2 无预报（返回 ok=false，界面要明示）
 */
export class WeatherRepo {
  private static readonly STORE: string = 'weather_cache';
  /** 缓存条目上限：每条约 2KB，50 条约 100KB */
  private static readonly MAX_ENTRIES: number = 50;
  private static readonly TTL: number = 30 * 60 * 1000;
  /** 本地兜底缓存最长有效 24 小时，超期切纯离线天文（不展示隔夜旧预报） */
  private static readonly STALE_MAX: number = 24 * 60 * 60 * 1000;
  /**
   * 是否允许境外源兜底（历史开关，境外源已移除，保留常量避免改动面过大）。
   */
  private static readonly ALLOW_FOREIGN: boolean = false;

  private static key(lat: number, lon: number, withAir: boolean = true): string {
    const base: string = (Math.round(lat * 10) / 10).toFixed(1) + ','
      + (Math.round(lon * 10) / 10).toFixed(1);
    // 网格点不带空气质量，单独缓存，避免和首屏互相污染
    return withAir ? base : (base + ':g');
  }

  private static async saveCache(ctx: common.Context, k: string, d: DayData,
    source: string, ageSec: number = 0): Promise<void> {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, WeatherRepo.STORE);
    // 用上游已存放的时长回退时间戳，避免「服务端刚过期、客户端还以为新鲜」
    const stamp: number = Date.now() - Math.max(0, ageSec) * 1000;
    const payload: Record<string, string> = {
      'source': source,
      'ts': stamp.toString(),
      'json': JSON.stringify(WeatherRepo.toJson(d))
    };
    await p.put(k, JSON.stringify(payload));
    await WeatherRepo.prune(ctx, p);
    await p.flush();
  }

  /** 超过上限时删掉最老的条目（按 payload 里的 ts 排序） */
  private static async prune(ctx: common.Context, p: preferences.Preferences): Promise<void> {
    try {
      const all: Object = await p.getAll();
      const map: Record<string, Object> = all as Record<string, Object>;
      const keys: string[] = Object.keys(map);
      if (keys.length <= WeatherRepo.MAX_ENTRIES) return;

      const stamped: string[] = [];
      const tsOf: Map<string, number> = new Map();
      for (const key of keys) {
        if (key === 'throttle') continue;
        let ts: number = 0;
        try {
          const meta: Record<string, string> = JSON.parse(map[key] as string) as Record<string, string>;
          ts = Number(meta['ts']);
        } catch (e) {
          ts = 0;
        }
        tsOf.set(key, ts);
        stamped.push(key);
      }
      stamped.sort((a: string, b: string) => (tsOf.get(a) as number) - (tsOf.get(b) as number));
      const excess: number = stamped.length - WeatherRepo.MAX_ENTRIES;
      for (let i = 0; i < excess; i++) {
        await p.delete(stamped[i]);
      }
      console.info('NightWindow cache pruned ' + excess.toString());
    } catch (e) {
      console.warn('prune failed');
    }
  }

  private static async readCache(ctx: common.Context, k: string): Promise<WeatherBundle | null> {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, WeatherRepo.STORE);
    const raw: string = p.getSync(k, '') as string;
    if (raw.length === 0) return null;
    try {
      const meta: Record<string, string> = JSON.parse(raw) as Record<string, string>;
      const d: DayData = WeatherRepo.fromJson(meta['json']);
      const ts: number = Number(meta['ts']);
      const b: WeatherBundle = new WeatherBundle();
      b.day = d;
      b.source = meta['source'];
      b.updatedAt = ts;
      b.stale = Date.now() - ts > WeatherRepo.TTL;
      b.ok = true;
      return b;
    } catch (e) {
      return null;
    }
  }

  /** DayData ⇄ JSON（只需要能存能读，字段固定） */
  private static toJson(d: DayData): string {
    const arr: string[] = [];
    for (const h of d.hourly) {
      arr.push([h.cloud, h.cloudLow, h.cloudMid, h.cloudHigh, h.visibility, h.humidity,
        h.pressure, h.windSpeed, h.windDir, h.precip, h.temp, h.dewPoint].join(','));
    }
    const head: string[] = [
      d.date, d.transp.toString(), d.seeing.toString(), d.aod.toString(),
      d.aqi.toString(), d.pm25.toString(), d.pm10.toString(), d.airCat,
      d.tzOffsetMin.toString()
    ];
    return JSON.stringify({ 'head': head, 'rows': arr });
  }

  private static fromJson(s: string): DayData {
    const o: Record<string, Object> = JSON.parse(s) as Record<string, Object>;
    const head: string[] = o['head'] as string[];
    const rows: string[] = o['rows'] as string[];
    const d: DayData = new DayData();
    d.date = head[0];
    d.transp = Number(head[1]);
    d.seeing = Number(head[2]);
    d.aod = Number(head[3]);
    d.aqi = head.length > 4 ? Number(head[4]) : -1;
    d.pm25 = head.length > 5 ? Number(head[5]) : -1;
    d.pm10 = head.length > 6 ? Number(head[6]) : -1;
    d.airCat = head.length > 7 ? head[7] : '';
    d.tzOffsetMin = head.length > 8 ? Number(head[8]) : TZ_UNKNOWN;
    for (const r of rows) {
      const f: string[] = r.split(',');
      const h: HourlyWeather = new HourlyWeather();
      h.cloud = Number(f[0]);
      h.cloudLow = Number(f[1]);
      h.cloudMid = Number(f[2]);
      h.cloudHigh = Number(f[3]);
      h.visibility = Number(f[4]);
      h.humidity = Number(f[5]);
      h.pressure = Number(f[6]);
      h.windSpeed = Number(f[7]);
      h.windDir = Number(f[8]);
      h.precip = Number(f[9]);
      h.temp = Number(f[10]);
      h.dewPoint = f.length > 11 ? Number(f[11]) : -999;
      d.hourly.push(h);
    }
    // 兼容旧版 13 槽（18:00..06:00）与 19 槽（16:00..10:00⁺¹）本地缓存：平滑升维到 24 槽正午-正午载体（12:00..11:00⁺¹）
    if (d.hourly.length === 13) {
      const padded: HourlyWeather[] = [];
      for (let i = 0; i < 6; i++) padded.push(d.hourly[0]);
      for (const h of d.hourly) padded.push(h);
      const last: HourlyWeather = d.hourly[12];
      for (let i = 0; i < 5; i++) padded.push(last);
      d.hourly = padded;
    } else if (d.hourly.length === 19) {
      const padded: HourlyWeather[] = [];
      for (let i = 0; i < 4; i++) padded.push(d.hourly[0]);
      for (const h of d.hourly) padded.push(h);
      padded.push(d.hourly[18]);
      d.hourly = padded;
    }
    return d;
  }

  /**
   * 手动刷新限流。
   * 天气 API 按次计费，刷新必须克制：
   *   · 两次手动刷新至少间隔 5 分钟
   *   · 每天最多 12 次
   */
  static async canManualRefresh(ctx: common.Context): Promise<Record<string, number>> {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, WeatherRepo.STORE);
    const raw: string = p.getSync('throttle', '') as string;
    const now: number = Date.now();
    const day: string = new Date(now).toISOString().substring(0, 10);

    let last: number = 0;
    let count: number = 0;
    let dayKey: string = day;
    if (raw.length > 0) {
      try {
        const o: Record<string, string> = JSON.parse(raw) as Record<string, string>;
        last = Number(o['last']);
        count = Number(o['count']);
        dayKey = o['day'];
      } catch (e) {
        last = 0;
      }
    }
    if (dayKey !== day) count = 0;

    const COOLDOWN: number = 5 * 60 * 1000;
    const DAILY: number = 12;
    const result: Record<string, number> = { 'ok': 0, 'waitMin': 0, 'left': 0 };
    if (count >= DAILY) {
      result['ok'] = 0;
      result['left'] = 0;
      result['waitMin'] = -1;
      return result;
    }
    const elapsed: number = now - last;
    if (last > 0 && elapsed < COOLDOWN) {
      result['ok'] = 0;
      result['waitMin'] = Math.ceil((COOLDOWN - elapsed) / 60000);
      result['left'] = DAILY - count;
      return result;
    }
    result['ok'] = 1;
    result['left'] = DAILY - count;
    return result;
  }

  /** 记录一次手动刷新 */
  static async markManualRefresh(ctx: common.Context): Promise<void> {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, WeatherRepo.STORE);
    const raw: string = p.getSync('throttle', '') as string;
    const now: number = Date.now();
    const day: string = new Date(now).toISOString().substring(0, 10);
    let count: number = 0;
    if (raw.length > 0) {
      try {
        const o: Record<string, string> = JSON.parse(raw) as Record<string, string>;
        if (o['day'] === day) count = Number(o['count']);
      } catch (e) {
        count = 0;
      }
    }
    const payload: Record<string, string> = {
      'last': now.toString(), 'day': day, 'count': (count + 1).toString()
    };
    await p.put('throttle', JSON.stringify(payload));
    await p.flush();
  }

  /** 仅读本地新鲜缓存（<30 分钟），供启动秒开 */
  static async readFresh(ctx: common.Context, lat: number, lon: number,
    withAir: boolean = true): Promise<WeatherBundle | null> {
    const k: string = WeatherRepo.key(lat, lon, withAir);
    const cached: WeatherBundle | null = await WeatherRepo.readCache(ctx, k);
    if (cached !== null && !cached.stale) return cached;
    return null;
  }

  /** 将 168h（/v1/week）拆出的今夜数据直接复用为今夜预报，省掉一次 /v1/wx 上游调用 */
  static async fromWeekTonight(ctx: common.Context, lat: number, lon: number, day: DayData,
    ageSec: number, stale: boolean, degraded: string, crowd: CrowdNowcast | null = null): Promise<WeatherBundle> {
    const k: string = WeatherRepo.key(lat, lon, true);
    const updatedAt: number = Date.now() - Math.max(0, ageSec) * 1000;
    await WeatherRepo.saveCache(ctx, k, day, WeatherSourceKind.QWEATHER, ageSec);
    const b: WeatherBundle = new WeatherBundle();
    b.day = day;
    b.source = '今夜星服务端';
    b.updatedAt = updatedAt;
    b.stale = stale;
    b.degraded = degraded;
    b.crowd = crowd;
    b.ok = true;
    return b;
  }

  /** 快速检查设备当前是否有可用默认网络（需 GET_NETWORK_INFO；异常时默认返回 true 避免误拦） */
  static isOnline(): boolean {
    try {
      const handle: connection.NetHandle = connection.getDefaultNetSync();
      return handle.netId !== 0;
    } catch (e) {
      return true;
    }
  }

  /** 主入口：拿今夜的天气，失败按 L2（≤24h 本地缓存）→ L3（纯离线天文，绝不造假分）降级 */
  static async load(ctx: common.Context, lat: number, lon: number,
    forceRefresh: boolean = false, withAir: boolean = true): Promise<WeatherBundle> {
    const k: string = WeatherRepo.key(lat, lon, withAir);

    if (!forceRefresh) {
      const cached: WeatherBundle | null = await WeatherRepo.readCache(ctx, k);
      if (cached !== null && !cached.stale) return cached;
    }

    // 无网时直接跳过 HTTP 超时，秒切 L2 本地缓存或 L3 离线天文
    if (!WeatherRepo.isOnline()) {
      const offlineCache: WeatherBundle | null = await WeatherRepo.readCache(ctx, k);
      if (offlineCache !== null && Date.now() - offlineCache.updatedAt <= WeatherRepo.STALE_MAX) {
        offlineCache.stale = true;
        offlineCache.degraded = 'offline';
        return offlineCache;
      }
      const noneOff: WeatherBundle = new WeatherBundle();
      noneOff.ok = false;
      noneOff.degraded = 'offline';
      noneOff.source = WeatherSourceKind.NONE;
      return noneOff;
    }

    // L0 今夜星服务端（Key 只在服务端；限额触发时自动返回 24h 陈旧缓存并带 stale/degraded）
    const qw: DayData | null = await ApiSource.wx(lat, lon);
    if (qw !== null) {
      const updatedAt: number = Date.now() - Math.max(0, ApiSource.lastAgeSec) * 1000;
      await WeatherRepo.saveCache(ctx, k, qw, WeatherSourceKind.QWEATHER, ApiSource.lastAgeSec);
      const b: WeatherBundle = new WeatherBundle();
      b.day = qw;
      b.source = '今夜星服务端';
      b.updatedAt = updatedAt;
      b.stale = ApiSource.lastStale;
      b.degraded = ApiSource.lastDegraded;
      b.crowd = ApiSource.lastCrowd;
      b.ok = true;
      return b;
    }

    const reason: string = ApiSource.lastDegraded.length > 0 ? ApiSource.lastDegraded : 'offline';

    // L2 本地缓存兜底（仅 24 小时内有效）
    const stale: WeatherBundle | null = await WeatherRepo.readCache(ctx, k);
    if (stale !== null && Date.now() - stale.updatedAt <= WeatherRepo.STALE_MAX) {
      stale.stale = true;
      stale.degraded = reason;
      Logger.info('weather: fallback to local cache reason=' + reason);
      return stale;
    }

    // L3 无可用预报：切纯离线天文模式，界面明示，不造假分数
    const none: WeatherBundle = new WeatherBundle();
    none.ok = false;
    none.degraded = reason;
    none.source = WeatherSourceKind.NONE;
    return none;
  }
}
