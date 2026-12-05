import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';

/**
 * 全球离线 VIIRS 夜间灯光光污染引擎（NASA Black Marble 3km 衍生，0.125° 全球等经纬网格）。
 *
 * - rawfile/bortle_global.png 仅 266 KB，覆盖全球 (-90°..+90°, -180°..+180°)
 * - 首次加载解码为单字节灰度查找表（4.1 MB），随后 O(1) 双线性插值返回精确 Bortle 1.0..9.0
 * - 0 网络请求、0 服务器成本、全球离线可用
 */
export class ViirsBortle {
  private static data: Uint8Array | null = null;
  private static width: number = 0;
  private static height: number = 0;
  private static loading: Promise<boolean> | null = null;

  static isReady(): boolean {
    return ViirsBortle.data !== null && ViirsBortle.width > 0 && ViirsBortle.height > 0;
  }

  /** 启动时异步加载一次；多次调用共享同一 Promise */
  static init(ctx: common.Context): Promise<boolean> {
    if (ViirsBortle.isReady()) return Promise.resolve(true);
    if (ViirsBortle.loading !== null) return ViirsBortle.loading;
    ViirsBortle.loading = ViirsBortle.loadInternal(ctx).finally(() => {
      ViirsBortle.loading = null;
    });
    return ViirsBortle.loading;
  }

  private static async loadInternal(ctx: common.Context): Promise<boolean> {
    let src: image.ImageSource | null = null;
    let pm: image.PixelMap | null = null;
    try {
      const t0: number = Date.now();
      const raw: Uint8Array = await ctx.resourceManager.getRawFileContent('bortle_global.png');
      const copyBuf: ArrayBuffer = raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength);
      src = image.createImageSource(copyBuf);
      const info: image.ImageInfo = await src.getImageInfo();
      const w: number = info.size.width;
      const h: number = info.size.height;
      pm = await src.createPixelMap({
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      const totalBytes: number = pm.getPixelBytesNumber();
      const rgbaBuf: ArrayBuffer = new ArrayBuffer(totalBytes);
      pm.readPixelsToBufferSync(rgbaBuf);
      const rgba: Uint8Array = new Uint8Array(rgbaBuf);
      const count: number = w * h;
      const gray: Uint8Array = new Uint8Array(count);
      for (let i = 0; i < count; i++) {
        gray[i] = rgba[i * 4];
      }
      ViirsBortle.data = gray;
      ViirsBortle.width = w;
      ViirsBortle.height = h;
      console.info('NightWindow ViirsBortle ready ' + w.toString() + 'x' + h.toString()
        + ' in ' + (Date.now() - t0).toString() + 'ms');
      return true;
    } catch (e) {
      const err = e as Error;
      console.error('NightWindow ViirsBortle init failed: ' + err.message);
      return false;
    } finally {
      if (pm !== null) {
        try { pm.release(); } catch (e) {}
      }
      if (src !== null) {
        try { src.release(); } catch (e) {}
      }
    }
  }

  /**
   * 全球任意 WGS-84 经纬度的连续 Bortle 值（1.0 .. 9.0，双线性插值）。
   * 若尚未加载完成，返回 -1 交由调用方走兜底。
   */
  static bortleFloat(latWgs: number, lonWgs: number): number {
    const arr: Uint8Array | null = ViirsBortle.data;
    const w: number = ViirsBortle.width;
    const h: number = ViirsBortle.height;
    if (arr === null || w <= 0 || h <= 0) return -1;

    const clampedLat: number = Math.max(-89.999, Math.min(89.999, latWgs));
    // 经度环绕到 [-180, 180)
    let normLon: number = ((lonWgs + 180.0) % 360.0 + 360.0) % 360.0;
    const fx: number = (normLon / 360.0) * w;
    const fy: number = ((90.0 - clampedLat) / 180.0) * (h - 1);

    const x0: number = Math.floor(fx) % w;
    const x1: number = (x0 + 1) % w;
    const y0: number = Math.max(0, Math.min(h - 1, Math.floor(fy)));
    const y1: number = Math.min(h - 1, y0 + 1);
    const tx: number = fx - Math.floor(fx);
    const ty: number = fy - Math.floor(fy);

    const v00: number = arr[y0 * w + x0];
    const v10: number = arr[y0 * w + x1];
    const v01: number = arr[y1 * w + x0];
    const v11: number = arr[y1 * w + x1];

    const top: number = v00 + (v10 - v00) * tx;
    const bot: number = v01 + (v11 - v01) * tx;
    const v: number = top + (bot - top) * ty;
    return 1.0 + (v / 255.0) * 8.0;
  }

  /** 全球任意 WGS-84 经纬度的整数 Bortle 等级（1 .. 9），未就绪返回 -1 */
  static bortleInt(latWgs: number, lonWgs: number): number {
    const f: number = ViirsBortle.bortleFloat(latWgs, lonWgs);
    if (f < 0) return -1;
    return Math.max(1, Math.min(9, Math.round(f)));
  }
}
