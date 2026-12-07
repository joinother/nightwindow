import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Logger } from './Logger';

/**
 * 本地反馈存储：{ 'YYYY-MM-DD': 'val|predicted|uploaded|ts|grid' }
 * 0 全晴(5%)  1 少云(25%)  2 多云(55%)  3 阴天(90%)  4 没出去
 */
export class FeedbackRecord {
  dateKey: string = '';
  value: number = 0;
  predicted: number = -1;
  ts: number = 0;
  cityGrid: string = '';
}

export class FeedbackStats {
  count: number = 0;
  bias: number = 0;
}

export class FeedbackStore {
  private static readonly NAME: string = 'feedback';
  private static readonly KEY: string = 'records';
  /** 各档对应的实际云量中值（用于本地偏差学习） */
  private static readonly OBS_CLOUD: number[] = [5, 25, 55, 90];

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

  /** 读取某一晚用户已选档位（-1 表示未记录） */
  static async get(ctx: common.Context, dateKey: string): Promise<number> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const raw: string | undefined = all[dateKey];
    if (raw === undefined || raw.length === 0) return -1;
    const v: number = Number(raw.split('|')[0]);
    return Number.isInteger(v) && v >= 0 && v <= 4 ? v : -1;
  }

  /** 待上报的记录（批量上报用） */
  static async pending(ctx: common.Context): Promise<FeedbackRecord[]> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const out: FeedbackRecord[] = [];
    for (const k of Object.keys(all)) {
      const parts: string[] = all[k].split('|');
      const uploaded: string = parts.length > 2 ? parts[2] : '0';
      if (uploaded === '1') continue;
      const r: FeedbackRecord = new FeedbackRecord();
      r.dateKey = k;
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

  static async has(ctx: common.Context, dateKey: string): Promise<boolean> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    return all[dateKey] !== undefined;
  }

  /** 统计有效实况样本数与学到的「预报云量偏差」（满 3 晚起自动生效，范围 [-20, +20]） */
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

  /** 保存当晚实况反馈（记住未经偏置污染的原始预报云量与 0.1° 网格） */
  static async save(
    ctx: common.Context,
    dateKey: string,
    value: number,
    predicted: number = -1,
    lat: number = 0,
    lon: number = 0
  ): Promise<void> {
    const all: Record<string, string> = await FeedbackStore.readAll(ctx);
    const predClamped: number = predicted < 0 ? -1 : Math.max(0, Math.min(100, Math.round(predicted)));
    const gridStr: string = (lat !== 0 || lon !== 0) ? FeedbackStore.gridOf(lat, lon) : '';
    all[dateKey] = value.toString() + '|' + predClamped.toString()
      + '|0|' + Date.now().toString() + (gridStr.length > 0 ? ('|' + gridStr) : '');
    const p: preferences.Preferences = await FeedbackStore.open(ctx);
    await p.put(FeedbackStore.KEY, JSON.stringify(all));
    await p.flush();
    Logger.info('feedback saved: ' + dateKey + ' = ' + value.toString() + ' pred=' + predClamped.toString());
  }

  /** 清空本地全部实况记录并重置偏差校准 */
  static async clearAll(ctx: common.Context): Promise<void> {
    const p: preferences.Preferences = await FeedbackStore.open(ctx);
    await p.put(FeedbackStore.KEY, '{}');
    await p.flush();
    Logger.info('feedback cleared');
  }
}
