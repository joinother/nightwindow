import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { FeedbackRecord, FeedbackStore } from './FeedbackStore';
import { ApiSource } from '../core/weather/ApiSource';
import { ApiAuth } from '../core/weather/ApiAuth';
import { Logger } from './Logger';

/**
 * 匿名云量实况反馈批量上报（设计文档 §6.6.7）：
 *  - 隐私边界：无用户 ID、无设备 ID、坐标严格粗化到 0.1°（约 11 km）、服务端不落 IP；
 *  - 安全边界：复用 HMAC-SHA256 上行防篡改防重放 + ECDSA P-256 下行验签；
 *  - 用户在设置中关闭时仅保留本地校准、绝不发任何网络请求；离线时记录留在本地队列等待下次自动补传。
 */
export class FeedbackUploader {
  private static readonly PATH: string = '/v1/feedback';
  private static readonly ENDPOINT: string = ApiSource.BASE + FeedbackUploader.PATH;
  private static readonly SHARE_KEY: string = 'shareStats';
  private static readonly DEBOUNCE_MS: number = 4000;
  private static pendingTimer: number = -1;
  private static pendingCtx: common.Context | null = null;
  private static pendingLat: number = 0;
  private static pendingLon: number = 0;
  private static pendingVer: string = '1.0.0';

  /** 用户是否允许匿名统计（默认开，可随时关闭） */
  static async shareEnabled(ctx: common.Context): Promise<boolean> {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, 'feedback');
    return p.getSync(FeedbackUploader.SHARE_KEY, true) as boolean;
  }

  static async setShare(ctx: common.Context, on: boolean): Promise<void> {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, 'feedback');
    await p.put(FeedbackUploader.SHARE_KEY, on);
    await p.flush();
    if (!on) {
      FeedbackUploader.cancelScheduled();
    }
  }

  /**
   * 4 秒防抖上报：用户在同一夜间时段内连续切换档位时仅在停止点选 4 秒后发 1 次最终值，
   * 彻底消除“手滑切换产生一堆中间脏记录”的问题。
   */
  static scheduleFlush(
    ctx: common.Context,
    lat: number,
    lon: number,
    version: string,
    delayMs: number = FeedbackUploader.DEBOUNCE_MS
  ): void {
    FeedbackUploader.cancelScheduled();
    FeedbackUploader.pendingCtx = ctx;
    FeedbackUploader.pendingLat = lat;
    FeedbackUploader.pendingLon = lon;
    FeedbackUploader.pendingVer = version;
    FeedbackUploader.pendingTimer = setTimeout(() => {
      const c: common.Context | null = FeedbackUploader.pendingCtx;
      const la: number = FeedbackUploader.pendingLat;
      const lo: number = FeedbackUploader.pendingLon;
      const v: string = FeedbackUploader.pendingVer;
      FeedbackUploader.pendingTimer = -1;
      FeedbackUploader.pendingCtx = null;
      if (c !== null) {
        FeedbackUploader.flush(c, la, lo, v).catch(() => {});
      }
    }, Math.max(0, delayMs));
  }

  /** 取消挂起的防抖定时器（撤回隐私同意或组件销毁时调用） */
  static cancelScheduled(): void {
    if (FeedbackUploader.pendingTimer > 0) {
      clearTimeout(FeedbackUploader.pendingTimer);
      FeedbackUploader.pendingTimer = -1;
    }
    FeedbackUploader.pendingCtx = null;
  }

  /** 抽屉关闭或应用退后台时兜底：若有挂起的防抖任务则立刻取消定时器并马上上报 */
  static async flushPendingNow(ctx: common.Context, lat: number, lon: number, version: string): Promise<number> {
    const hadScheduled: boolean = FeedbackUploader.pendingTimer > 0;
    FeedbackUploader.cancelScheduled();
    if (!hadScheduled) {
      return 0;
    }
    return await FeedbackUploader.flush(ctx, lat, lon, version);
  }

  /**
   * 尝试批量上报待传实况记录，返回成功接收条数。
   * 用户关闭或离线时静默返回 0，绝不打扰界面。
   */
  static async flush(ctx: common.Context, lat: number, lon: number, version: string): Promise<number> {
    if (!(await FeedbackUploader.shareEnabled(ctx))) return 0;

    const queue: FeedbackRecord[] = await FeedbackStore.pending(ctx);
    if (queue.length === 0) return 0;
    const usable: FeedbackRecord[] = queue.filter(
      (r: FeedbackRecord) => r.value >= 0 && r.value <= 3 && r.predicted >= 0 && r.predicted <= 100
    );
    if (usable.length === 0) return 0;

    const fallbackGrid: string = FeedbackStore.gridOf(lat, lon);
    const batch: FeedbackRecord[] = usable.slice(0, 30);
    const items: Record<string, string | number>[] = batch.map((r: FeedbackRecord) => {
      const item: Record<string, string | number> = {
        'city_grid': r.cityGrid.length > 0 ? r.cityGrid : fallbackGrid,
        'date': r.dateKey,
        'predicted': Math.round(r.predicted),
        'actual': r.value,
        'ver': version
      };
      if (r.hour >= 0 && r.hour <= 23) {
        item['hour'] = r.hour;
      }
      if (r.humidity >= 0 && r.humidity <= 100) {
        item['humidity'] = Math.round(r.humidity);
      }
      if (r.dewSpread >= -50 && r.dewSpread <= 60) {
        item['dew_spread'] = Math.round(r.dewSpread);
      }
      if (r.bortle >= 1 && r.bortle <= 9) {
        item['bortle'] = Math.round(r.bortle);
      }
      return item;
    });

    try {
      const headers: Record<string, string> = ApiAuth.buildHeaders('POST', FeedbackUploader.PATH);
      headers['Content-Type'] = 'application/json';
      const req: http.HttpRequest = http.createHttp();
      const res: http.HttpResponse = await req.request(FeedbackUploader.ENDPOINT, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify({ items: items }),
        connectTimeout: 8000,
        readTimeout: 8000
      });
      req.destroy();
      const rawBody: string = typeof res.result === 'string' ? res.result : '';
      if (res.responseCode >= 200 && res.responseCode < 300
        && ApiAuth.verifyResponse(res.header, rawBody)) {
        const keys: string[] = batch.map((r: FeedbackRecord) => r.recordKey);
        await FeedbackStore.markUploaded(ctx, keys);
        Logger.info('feedback uploaded: ' + keys.length.toString());
        return keys.length;
      }
      Logger.info('feedback upload rejected: ' + res.responseCode.toString());
    } catch (e) {
      // 离线是常态，不打扰用户
    }
    return 0;
  }
}
