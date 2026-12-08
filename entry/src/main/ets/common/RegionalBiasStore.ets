import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { ApiSource } from '../core/weather/ApiSource';
import { ApiAuth } from '../core/weather/ApiAuth';
import { Logger } from './Logger';

/**
 * 阶段 2：区域气象模型偏置图谱本地缓存与冷启动融合（GET /v1/bias）。
 *  - 每 7 天最多拉取一次带 ECDSA 签名的区域静态偏置表（按 0.5° 粗网格索引）；
 *  - 个人本地校准未满 3 个独立夜晚时，按 100% / 70% / 40% 平滑权重兜底；
 *  - 满 3 晚后完全交回用户个人本地校准（FeedbackStore），尊重常去观测点的微气候。
 */
export class RegionalBiasStore {
  private static readonly STORE: string = 'regional_bias';
  private static readonly KEY_DATA: string = 'grids_json';
  private static readonly KEY_TS: string = 'fetched_at';
  private static readonly TTL_MS: number = 7 * 24 * 60 * 60 * 1000;
  private static readonly PATH: string = '/v1/bias';

  private static memLoaded: boolean = false;
  private static memGrids: Record<string, number> = {};

  static grid05Key(lat: number, lon: number): string {
    return (Math.round(lat * 2) / 2).toFixed(1) + ',' + (Math.round(lon * 2) / 2).toFixed(1);
  }

  /** 将区域冷启动偏置与个人本地校准平滑融合 */
  static blendWithLocal(localNights: number, localBias: number, regionalBias: number): number {
    if (localNights >= 3) {
      return localBias;
    }
    if (regionalBias === 0) {
      return 0;
    }
    if (localNights === 2) {
      return Math.round(regionalBias * 0.4);
    }
    if (localNights === 1) {
      return Math.round(regionalBias * 0.7);
    }
    return regionalBias;
  }

  private static async loadCache(ctx: common.Context): Promise<void> {
    if (RegionalBiasStore.memLoaded) return;
    try {
      const p: preferences.Preferences = await preferences.getPreferences(ctx, RegionalBiasStore.STORE);
      const raw: string = p.getSync(RegionalBiasStore.KEY_DATA, '{}') as string;
      const parsed: Record<string, number> = JSON.parse(raw) as Record<string, number>;
      RegionalBiasStore.memGrids = parsed;
      RegionalBiasStore.memLoaded = true;
    } catch (e) {
      RegionalBiasStore.memGrids = {};
      RegionalBiasStore.memLoaded = true;
    }
  }

  /** 读取当前坐标所在 0.5° 网格的区域模型偏置（[-15, +15]，无数据时返回 0） */
  static async biasAt(ctx: common.Context, lat: number, lon: number): Promise<number> {
    await RegionalBiasStore.loadCache(ctx);
    const k: string = RegionalBiasStore.grid05Key(lat, lon);
    const v: number | undefined = RegionalBiasStore.memGrids[k];
    if (v === undefined || !Number.isFinite(v)) return 0;
    return Math.max(-15, Math.min(15, Math.round(v)));
  }

  /** 若缓存已满 7 天（或首次启动），静默拉取最新区域偏置图谱，返回是否有更新 */
  static async syncIfStale(ctx: common.Context): Promise<boolean> {
    try {
      const p: preferences.Preferences = await preferences.getPreferences(ctx, RegionalBiasStore.STORE);
      const lastTs: number = Number(p.getSync(RegionalBiasStore.KEY_TS, '0') as string);
      if (Number.isFinite(lastTs) && lastTs > 0 && Date.now() - lastTs < RegionalBiasStore.TTL_MS) {
        await RegionalBiasStore.loadCache(ctx);
        return false;
      }
      const headers: Record<string, string> = ApiAuth.buildHeaders('GET', RegionalBiasStore.PATH);
      const req: http.HttpRequest = http.createHttp();
      const res: http.HttpResponse = await req.request(ApiSource.BASE + RegionalBiasStore.PATH, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      req.destroy();
      if (res.responseCode !== 200) return false;
      const rawBody: string = typeof res.result === 'string' ? res.result : '';
      if (!ApiAuth.verifyResponse(res.header, rawBody)) {
        Logger.error('regional bias response signature rejected');
        return false;
      }
      const doc: Record<string, Object> = JSON.parse(rawBody) as Record<string, Object>;
      if (doc['ok'] !== true) return false;
      const gridsObj: Record<string, Object> | undefined = doc['grids'] as Record<string, Object> | undefined;
      const flat: Record<string, number> = {};
      if (gridsObj !== undefined && gridsObj !== null) {
        for (const gk of Object.keys(gridsObj)) {
          const entry: Record<string, Object> = gridsObj[gk] as Record<string, Object>;
          const bVal: number = Number(entry['bias']);
          if (Number.isFinite(bVal)) {
            flat[gk] = Math.max(-15, Math.min(15, Math.round(bVal)));
          }
        }
      }
      RegionalBiasStore.memGrids = flat;
      RegionalBiasStore.memLoaded = true;
      await p.put(RegionalBiasStore.KEY_DATA, JSON.stringify(flat));
      await p.put(RegionalBiasStore.KEY_TS, Date.now().toString());
      await p.flush();
      Logger.info('regional bias synced: ' + Object.keys(flat).length.toString() + ' grids');
      return true;
    } catch (e) {
      return false;
    }
  }
}
