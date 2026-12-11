import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { distanceKm } from '../core/geo/Coord';
import { julianDay, sunAlt, solarNightBaseYmd } from '../core/astro/Astro';
import {
  deviceTzOffsetMin, zonedPartsAt, ZonedParts, shiftYmd, formatYmdKey
} from '../core/astro/TzUtil';
import { Logger } from './Logger';

/**
 * 本地反馈存储：{ 'YYYY-MM-DD#HH': 'val|predicted|uploaded|ts|grid' }
 * 按 2 小时夜间时段分桶（18–20 / 20–22 / 22–24 / 00–02 / 02–04 / 04–07），
 * 同一晚前半夜晴、后半夜阴均可独立记录，且同桶内重复点选自动去重。
 * 0 无云透亮(5%)  1 少量薄云(25%)  2 多云遮挡(55%)  3 阴天无星(90%)
 */
export class FeedbackRecord {
  recordKey: string = '';
  dateKey: string = '';
  hour: number = -1;
  value: number = 0;
  predicted: number = -1;
  ts: number = 0;
  cityGrid: string = '';
  humidity: number = -1;
  dewSpread: number = -999;
  bortle: number = -1;
}

export class FeedbackStats {
  count: number = 0;   // 近 30 天本区域（50km 内）独立观测夜数（同一晚多时段合并计 1 晚）
  slots: number = 0;   // 近 30 天本区域实况时段条数
  bias: number = 0;    // 独立夜数 >= 3 时生效，范围 [-20, +20]
}

export class NightSlotInfo {
  inNight: boolean = false;
  dateKey: string = '';
  bucketHour: number = 18;
  slotKey: string = '';
  slotLabel: string = '';
  hourIdx: number = 0; // 对应 HOURS=[18..23,0..6] 的精确小时下标
}

export class FeedbackStore {
  private static readonly NAME: string = 'feedback';
  private static readonly KEY: string = 'records';
  /** 各档对应的客观云量中值（用于本地偏差学习） */
  private static readonly OBS_CLOUD: number[] = [5, 25, 55, 90];

  private static pad2(n: number): string {
    return (n < 10 ? '0' : '') + n.toString();
  }

  /**
   * 计算当前时刻所属的夜间 2 小时实况桶：
   *  - 有经纬度时按真实太阳高度角（sunAlt < -6°，民用暮光结束至晨光开始）判定入夜，兼顾东北早落与新疆/拉萨早晚出；
   *  - 无经纬度时兜底 18:00–06:59；hourIdx 严格对齐 19 槽宽夜载体（16:00=0 .. 10:00⁺¹=18）。
   */
  static currentNightSlot(tzOffsetMin?: number, lat?: number, lon?: number): NightSlotInfo {
    const out: NightSlotInfo = new NightSlotInfo();
    const tz: number = tzOffsetMin !== undefined ? tzOffsetMin : deviceTzOffsetMin();
    const nowMs: number = Date.now();
    const parts: ZonedParts = zonedPartsAt(nowMs, tz);
    const h: number = parts.hour;

    let inNight: boolean = h >= 18 || h <= 6;
    if (lat !== undefined && lon !== undefined) {
      const hUT: number = parts.hour + parts.minute / 60.0 - tz / 60.0;
      const jdNow: number = julianDay(parts.year, parts.month, parts.day, hUT);
      inNight = sunAlt(jdNow, lat, lon) < -6.0;
    }
    out.inNight = inNight;

    const base: number[] = (lat !== undefined && lon !== undefined)
      ? solarNightBaseYmd(lat, lon, tz, nowMs)
      : (h < 6 ? shiftYmd([parts.year, parts.month, parts.day], -1) : [parts.year, parts.month, parts.day]);
    out.dateKey = formatYmdKey(base);

    const bucket: number = Math.floor(h / 2) * 2;
    const endH: number = (bucket + 2) % 24;

    out.bucketHour = bucket;
    out.slotKey = out.dateKey + '#' + FeedbackStore.pad2(bucket);
    const sMark: string = bucket < 12 ? '⁺¹' : '';
    const eMark: string = (endH === 0 || endH < 12) ? '⁺¹' : '';
    out.slotLabel = FeedbackStore.pad2(bucket) + ':00' + sMark + '–' + FeedbackStore.pad2(endH) + ':00' + eMark;
    out.hourIdx = h >= 12 ? (h - 12) : (h + 12);
    return out;
  }

  private static async open(ctx: common.Context): Promise<preferences.Preferences> {
    return await preferences.getPreferences(ctx, FeedbackStore.NAME);
  }

  private static async readAll(ctx: common.Context): Promise<Record<string, string>> {
    const p: preferences.Preferences = await FeedbackStore.open(ctx);
    const raw: string = p.getSync(FeedbackStore.KEY, '{}') as string;
    try {
      return JSON.parse(raw) as Record<string, string>;
    } catch (e) {
      return {};
    }
  }

  static gridOf(lat: number, lon: number): string {
    return (Math.round(lat * 10) / 10).toFixed(1) + ',' + (Math.round(lon * 10) / 10).toFixed(1);
  }

  /** 读取指定时段桶用户已选档位（-1 表示未记录） */
  static async get(ctx: common.Context, slotKey: string): Promise<number> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const raw: string | undefined = all[slotKey];
    if (raw === undefined || raw.length === 0) return -1;
    const v: number = Number(raw.split('|')[0]);
    return Number.isInteger(v) && v >= 0 && v <= 4 ? v : -1;
  }

  /** 待上报的记录（批量上报用，兼容旧版 YYYY-MM-DD 与新版 YYYY-MM-DD#HH） */
  static async pending(ctx: common.Context): Promise<FeedbackRecord[]> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const out: FeedbackRecord[] = [];
    for (const k of Object.keys(all)) {
      const parts: string[] = all[k].split('|');
      const uploaded: string = parts.length > 2 ? parts[2] : '0';
      if (uploaded === '1') continue;
      const r: FeedbackRecord = new FeedbackRecord();
      r.recordKey = k;
      const hashIdx: number = k.indexOf('#');
      if (hashIdx > 0) {
        r.dateKey = k.substring(0, hashIdx);
        const hr: number = Number(k.substring(hashIdx + 1));
        r.hour = Number.isInteger(hr) && hr >= 0 && hr <= 23 ? hr : -1;
      } else {
        r.dateKey = k;
        r.hour = -1;
      }
      r.value = Number(parts[0]);
      r.predicted = parts.length > 1 ? Number(parts[1]) : -1;
      r.ts = parts.length > 3 ? Number(parts[3]) : 0;
      r.cityGrid = parts.length > 4 ? parts[4] : '';
      r.humidity = parts.length > 5 && parts[5].length > 0 ? Number(parts[5]) : -1;
      r.dewSpread = parts.length > 6 && parts[6].length > 0 ? Number(parts[6]) : -999;
      r.bortle = parts.length > 7 && parts[7].length > 0 ? Number(parts[7]) : -1;
      out.push(r);
    }
    return out;
  }

  /** 标记为已上传 */
  static async markUploaded(ctx: common.Context, keys: string[]): Promise<void> {
    if (keys.length === 0) return;
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    for (const k of keys) {
      const parts: string[] = (all[k] ?? '').split('|');
      if (parts.length < 2) continue;
      parts[2] = '1';
      all[k] = parts.join('|');
    }
    const p: preferences.Preferences = await FeedbackStore.open(ctx);
    await p.put(FeedbackStore.KEY, JSON.stringify(all));
    await p.flush();
  }

  static async has(ctx: common.Context, slotKey: string): Promise<boolean> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    return all[slotKey] !== undefined;
  }

  /**
   * 严谨气象统计：计算当前区域（50 km 内）近 30 天独立观测夜的「预报云量偏差」。
   *  - 同一晚内的多条 2 小时时段先合并取当晚均值，避免同一天气过程连点 3 次产生伪校准；
   *  - 仅在独立观测夜 >= 3 晚时生效，范围限幅 [-20, +20]；
   *  - 换到 50 km 以外的其他城市时自动隔离，绝不串用旧城市偏差。
   */
  static async stats(ctx: common.Context, curLat: number = 0, curLon: number = 0): Promise<FeedbackStats> {
    const out: FeedbackStats = new FeedbackStats();
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const cutoffMs: number = Date.now() - 30 * 24 * 60 * 60 * 1000;
    const hasCurPos: boolean = curLat !== 0 || curLon !== 0;

    // 按日期聚合当晚多时段误差：dateKey -> [diffSum, slotCount]
    const byNight: Map<string, number[]> = new Map<string, number[]>();
    let totalSlots: number = 0;

    for (const k of Object.keys(all)) {
      const parts: string[] = all[k].split('|');
      const v: number = Number(parts[0]);
      const p: number = parts.length > 1 ? Number(parts[1]) : -1;
      const ts: number = parts.length > 3 ? Number(parts[3]) : 0;
      const grid: string = parts.length > 4 ? parts[4] : '';
      if (v < 0 || v > 3 || p < 0) continue;
      // 1. 仅取近 30 天内样本，避免跨季节气候误差残留
      if (ts > 0 && ts < cutoffMs) continue;
      // 2. 50 km 区域隔离：仅采用当前地点附近的历史实况
      if (hasCurPos && grid.length > 0) {
        const gp: string[] = grid.split(',');
        if (gp.length === 2) {
          const gLat: number = Number(gp[0]);
          const gLon: number = Number(gp[1]);
          if (Number.isFinite(gLat) && Number.isFinite(gLon)
            && distanceKm(curLat, curLon, gLat, gLon) > 50) {
            continue;
          }
        }
      }
      const hashIdx: number = k.indexOf('#');
      const dateKey: string = hashIdx > 0 ? k.substring(0, hashIdx) : k;
      const diffVal: number = FeedbackStore.OBS_CLOUD[v] - p;
      const acc: number[] | undefined = byNight.get(dateKey);
      if (acc !== undefined) {
        acc[0] += diffVal;
        acc[1] += 1;
      } else {
        byNight.set(dateKey, [diffVal, 1]);
      }
      totalSlots++;
    }

    out.count = byNight.size;
    out.slots = totalSlots;
    if (byNight.size < 3) {
      out.bias = 0;
      return out;
    }
    let nightMeanSum: number = 0;
    byNight.forEach((acc: number[]) => {
      nightMeanSum += acc[0] / acc[1];
    });
    out.bias = Math.max(-20, Math.min(20, Math.round(nightMeanSum / byNight.size)));
    return out;
  }

  static async cloudBias(ctx: common.Context, curLat: number = 0, curLon: number = 0): Promise<number> {
    const s: FeedbackStats = await FeedbackStore.stats(ctx, curLat, curLon);
    return s.bias;
  }

  /** 保存指定夜间 2 小时桶的实况反馈（记录当小时未经偏置污染的原始预报云量、0.1° 网格及可选无隐私气象特征） */
  static async save(
    ctx: common.Context,
    slotKey: string,
    value: number,
    predicted: number = -1,
    lat: number = 0,
    lon: number = 0,
    humidity: number = -1,
    dewSpread: number = -999,
    bortle: number = -1
  ): Promise<void> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const predClamped: number = predicted < 0 ? -1 : Math.max(0, Math.min(100, Math.round(predicted)));
    const gridStr: string = (lat !== 0 || lon !== 0) ? FeedbackStore.gridOf(lat, lon) : '';
    const humStr: string = (Number.isFinite(humidity) && humidity >= 0 && humidity <= 100)
      ? Math.round(humidity).toString() : '';
    const dewStr: string = (Number.isFinite(dewSpread) && dewSpread >= -50 && dewSpread <= 60)
      ? Math.round(dewSpread).toString() : '';
    const bortleStr: string = (Number.isFinite(bortle) && bortle >= 1 && bortle <= 9)
      ? Math.round(bortle).toString() : '';
    let encoded: string = value.toString() + '|' + predClamped.toString()
      + '|0|' + Date.now().toString() + '|' + gridStr;
    if (humStr.length > 0 || dewStr.length > 0 || bortleStr.length > 0) {
      encoded += '|' + humStr + '|' + dewStr + '|' + bortleStr;
    }
    all[slotKey] = encoded;
    const p: preferences.Preferences = await FeedbackStore.open(ctx);
    await p.put(FeedbackStore.KEY, JSON.stringify(all));
    await p.flush();
    Logger.info('feedback saved: ' + slotKey + ' = ' + value.toString() + ' pred=' + predClamped.toString());
  }

  /** 清空本地全部实况记录并重置偏差校准 */
  static async clearAll(ctx: common.Context): Promise<void> {
    const p: preferences.Preferences = await FeedbackStore.open(ctx);
    await p.put(FeedbackStore.KEY, '{}');
    await p.flush();
    Logger.info('feedback cleared');
  }
}
