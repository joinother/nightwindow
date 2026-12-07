import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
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
}

export class FeedbackStats {
  count: number = 0;
  bias: number = 0;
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

  /** 计算当前时刻所属的夜间 2 小时实况桶（18:00–06:59 开放，白天 07:00–17:59 禁用以防白天晴天污染夜间预报） */
  static currentNightSlot(): NightSlotInfo {
    const out: NightSlotInfo = new NightSlotInfo();
    const now: Date = new Date();
    const h: number = now.getHours();
    const inNight: boolean = h >= 18 || h <= 6;
    out.inNight = inNight;

    const base: Date = new Date(now.getTime());
    if (h < 8) {
      base.setDate(base.getDate() - 1);
    }
    const y: number = base.getFullYear();
    const m: number = base.getMonth() + 1;
    const d: number = base.getDate();
    out.dateKey = y.toString() + '-' + FeedbackStore.pad2(m) + '-' + FeedbackStore.pad2(d);

    let bucket: number = 18;
    let endH: number = 20;
    if (h >= 18 && h <= 19) { bucket = 18; endH = 20; }
    else if (h >= 20 && h <= 21) { bucket = 20; endH = 22; }
    else if (h >= 22 && h <= 23) { bucket = 22; endH = 0; }
    else if (h >= 0 && h <= 1) { bucket = 0; endH = 2; }
    else if (h >= 2 && h <= 3) { bucket = 2; endH = 4; }
    else if (h >= 4 && h <= 6) { bucket = 4; endH = 7; }

    out.bucketHour = bucket;
    out.slotKey = out.dateKey + '#' + FeedbackStore.pad2(bucket);
    const sMark: string = bucket < 12 ? '⁺¹' : '';
    const eMark: string = (endH === 0 || endH < 12) ? '⁺¹' : '';
    out.slotLabel = FeedbackStore.pad2(bucket) + ':00' + sMark + '–' + FeedbackStore.pad2(endH) + ':00' + eMark;
    out.hourIdx = h >= 18 ? Math.min(12, h - 18) : (h <= 6 ? Math.min(12, h + 6) : 0);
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
      const tsStr: string = parts.length > 3 ? parts[3] : '0';
      const gridStr: string = parts.length > 4 ? parts[4] : '';
      all[k] = parts[0] + '|' + parts[1] + '|1|' + tsStr + (gridStr.length > 0 ? ('|' + gridStr) : '');
    }
    const p: preferences.Preferences = await FeedbackStore.open(ctx);
    await p.put(FeedbackStore.KEY, JSON.stringify(all));
    await p.flush();
  }

  static async has(ctx: common.Context, slotKey: string): Promise<boolean> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    return all[slotKey] !== undefined;
  }

  /** 统计有效实况样本数与学到的「预报云量偏差」（满 3 次起自动生效，范围 [-20, +20]） */
  static async stats(ctx: common.Context): Promise<FeedbackStats> {
    const out: FeedbackStats = new FeedbackStats();
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    let diff: number = 0;
    let n: number = 0;
    for (const k of Object.keys(all)) {
      const parts: string[] = all[k].split('|');
      const v: number = Number(parts[0]);
      const p: number = parts.length > 1 ? Number(parts[1]) : -1;
      if (v < 0 || v > 3 || p < 0) continue;
      diff += FeedbackStore.OBS_CLOUD[v] - p;
      n++;
    }
    out.count = n;
    out.bias = n < 3 ? 0 : Math.max(-20, Math.min(20, Math.round(diff / n)));
    return out;
  }

  static async cloudBias(ctx: common.Context): Promise<number> {
    const s: FeedbackStats = await FeedbackStore.stats(ctx);
    return s.bias;
  }

  /** 保存指定夜间 2 小时桶的实况反馈（记录当小时未经偏置污染的原始预报云量与 0.1° 网格） */
  static async save(
    ctx: common.Context,
    slotKey: string,
    value: number,
    predicted: number = -1,
    lat: number = 0,
    lon: number = 0
  ): Promise<void> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const predClamped: number = predicted < 0 ? -1 : Math.max(0, Math.min(100, Math.round(predicted)));
    const gridStr: string = (lat !== 0 || lon !== 0) ? FeedbackStore.gridOf(lat, lon) : '';
    all[slotKey] = value.toString() + '|' + predClamped.toString()
      + '|0|' + Date.now().toString() + (gridStr.length > 0 ? ('|' + gridStr) : '');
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
