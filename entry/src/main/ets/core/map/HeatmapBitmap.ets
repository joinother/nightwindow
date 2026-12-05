import { image } from '@kit.ImageKit';
import { GridPoint } from './IndexGrid';
import { CHINA_CITIES } from './ChinaCities';
import { ViirsBortle } from './ViirsBortle';
import { wgs84ToGcj02, gcj02ToWgs84, LatLon } from '../geo/Coord';

/** 兜底光穹点（仅在 VIIRS 离线栅格尚未解码完成的最初几十毫秒使用） */
class LightDome {
  lat: number = 0;
  lon: number = 0;
  bortle: number = 5;
  radiusKm: number = 40;
}

/**
 * 全球端侧连续色场位图生成器：
 *  1. 严格按 Web Mercator 纬度投影映射像素行，保证洲际/全球尺度下与花瓣地图零偏移；
 *  2. 支持输出视口 bounds 与气象采样网格 gridBounds 解耦：局部放大时直接复用已缓存气象网格 + 离线 VIIRS 端侧重绘，0 网络请求；
 *  3. 全球尺度支持 edgeMargin=0 的东西两半球无缝拼接，覆盖完整 360° 零缺口。
 */
export class HeatmapBitmap {
  private static readonly STOPS: number[] = [0, 20, 40, 60, 80, 100];
  private static readonly R_STOPS: number[] = [0xD8, 0xE8, 0xD9, 0xA8, 0x4C, 0x4C];
  private static readonly G_STOPS: number[] = [0x43, 0x89, 0xB6, 0xC2, 0xAF, 0xAF];
  private static readonly B_STOPS: number[] = [0x2E, 0x2B, 0x2B, 0x56, 0x50, 0x50];

  private static cubic(p0: number, p1: number, p2: number, p3: number, t: number): number {
    const t2: number = t * t;
    const t3: number = t2 * t;
    return 0.5 * (
      (2 * p1) +
      (-p0 + p2) * t +
      (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 +
      (-p0 + 3 * p1 - 3 * p2 + p3) * t3
    );
  }

  private static sampleGrid(values: number[], n: number, row: number, col: number): number {
    const r: number = Math.max(0, Math.min(n - 1, row));
    const c: number = Math.max(0, Math.min(n - 1, col));
    return values[r * n + c];
  }

  private static bicubic(values: number[], n: number, fy: number, fx: number): number {
    const cfy: number = Math.max(0, Math.min(n - 1.0001, fy));
    const cfx: number = Math.max(0, Math.min(n - 1.0001, fx));
    const r1: number = Math.floor(cfy);
    const c1: number = Math.floor(cfx);
    const ty: number = cfy - r1;
    const tx: number = cfx - c1;

    const rowVals: number[] = [0, 0, 0, 0];
    for (let m = -1; m <= 2; m++) {
      const r: number = r1 + m;
      const p0: number = HeatmapBitmap.sampleGrid(values, n, r, c1 - 1);
      const p1: number = HeatmapBitmap.sampleGrid(values, n, r, c1);
      const p2: number = HeatmapBitmap.sampleGrid(values, n, r, c1 + 1);
      const p3: number = HeatmapBitmap.sampleGrid(values, n, r, c1 + 2);
      rowVals[m + 1] = HeatmapBitmap.cubic(p0, p1, p2, p3, tx);
    }
    const v: number = HeatmapBitmap.cubic(rowVals[0], rowVals[1], rowVals[2], rowVals[3], ty);
    return Math.max(0, Math.min(100, v));
  }

  private static smoothstep(x: number): number {
    const t: number = Math.max(0, Math.min(1, x));
    return t * t * (3 - 2 * t);
  }

  private static latToMercY(latDeg: number): number {
    const clamped: number = Math.max(-85.051, Math.min(85.051, latDeg));
    const rad: number = clamped * Math.PI / 180.0;
    return Math.log(Math.tan(Math.PI / 4.0 + rad / 2.0));
  }

  private static mercYToLat(mercY: number): number {
    return (2.0 * Math.atan(Math.exp(mercY)) - Math.PI / 2.0) * 180.0 / Math.PI;
  }

  private static collectNearbyDomes(swLat: number, neLat: number,
    swLon: number, neLon: number): LightDome[] {
    const domes: LightDome[] = [];
    const padLat: number = 2.2;
    const padLon: number = 2.6;
    for (const c of CHINA_CITIES) {
      if (c.lat < swLat - padLat || c.lat > neLat + padLat) continue;
      if (c.lon < swLon - padLon || c.lon > neLon + padLon) continue;
      const g: LatLon = wgs84ToGcj02(c.lat, c.lon);
      const d: LightDome = new LightDome();
      d.lat = g.lat;
      d.lon = g.lon;
      d.bortle = c.bortle;
      d.radiusKm = c.bortle >= 9 ? 52 : (c.bortle >= 8 ? 40 : (c.bortle >= 6 ? 30 : 32));
      domes.push(d);
    }
    return domes;
  }

  private static fallbackBortle(lat: number, lon: number, cosLat: number, domes: LightDome[]): number {
    let b: number = 3.2;
    for (const d of domes) {
      const dy: number = (lat - d.lat) * 111.0;
      const dx: number = (lon - d.lon) * 111.0 * cosLat;
      const dist2: number = dx * dx + dy * dy;
      const r2: number = d.radiusKm * d.radiusKm;
      if (dist2 > r2 * 6.25) continue;
      const w: number = Math.exp(-dist2 / (r2 * 0.72));
      if (d.bortle >= 6) {
        const est: number = 3.2 + (d.bortle - 3.2) * w;
        if (est > b) b = est;
      } else if (d.bortle <= 4) {
        const darkEst: number = b - (b - d.bortle) * w;
        if (darkEst < b) b = darkEst;
      }
    }
    return Math.max(1, Math.min(9, b));
  }

  /**
   * 生成全球平滑透明热力位图（Web Mercator 投影对齐）。
   *
   * @param pts 气象采样点（可为空数组，退回 uniformDarkPotential 渲染纯 VIIRS 暗夜分布）
   * @param n 采样网格边长（如 5）
   * @param swLat/neLat/swLon/neLon 输出贴图的地理范围
   * @param width/height 位图宽高
   * @param uniformDarkPotential 无气象网格时的基准暗夜潜力分
   * @param edgeMargin 外缘羽化比例（区域贴图用 0.08，全球两半球无缝拼接用 0）
   * @param gridSwLat/gridNeLat/gridSwLon/gridNeLon 气象采样点实际覆盖的范围（默认与输出范围相同）
   */
  static async render(pts: GridPoint[], n: number,
    swLat: number, neLat: number, swLon: number, neLon: number,
    width: number = 128, height: number = 128,
    uniformDarkPotential: number = 82,
    edgeMargin: number = 0.08,
    gridSwLat: number = swLat, gridNeLat: number = neLat,
    gridSwLon: number = swLon, gridNeLon: number = neLon): Promise<image.PixelMap> {
    const hasGrid: boolean = pts.length >= n * n && n >= 2
      && (gridNeLat > gridSwLat) && (gridNeLon > gridSwLon);
    const darkScores: number[] = [];
    if (hasGrid) {
      for (let i = 0; i < n * n; i++) {
        darkScores.push(pts[i].darkScore);
      }
    }

    const useViirs: boolean = ViirsBortle.isReady();
    const midLat: number = (swLat + neLat) * 0.5;
    const midLon: number = (swLon + neLon) * 0.5;
    // 局部视口（<15°）在境内做一次 GCJ-02→WGS-84 偏移校正；大洲/全球尺度偏移 <0.002° 可忽略
    let offLat: number = 0;
    let offLon: number = 0;
    if ((neLat - swLat) < 15 && (neLon - swLon) < 20) {
      const midWgs: LatLon = gcj02ToWgs84(midLat, midLon);
      offLat = midWgs.lat - midLat;
      offLon = midWgs.lon - midLon;
    }

    const domes: LightDome[] = useViirs ? [] : HeatmapBitmap.collectNearbyDomes(swLat, neLat, swLon, neLon);
    const cosLat: number = Math.max(0.2, Math.cos(midLat * Math.PI / 180));

    const mercNorth: number = HeatmapBitmap.latToMercY(neLat);
    const mercSouth: number = HeatmapBitmap.latToMercY(swLat);
    const mercSpan: number = mercNorth - mercSouth;
    const gridLatSpan: number = Math.max(1e-6, gridNeLat - gridSwLat);
    const gridLonSpan: number = Math.max(1e-6, gridNeLon - gridSwLon);

    const buf: ArrayBuffer = new ArrayBuffer(width * height * 4);
    const rgba: Uint8Array = new Uint8Array(buf);
    const stops: number[] = HeatmapBitmap.STOPS;
    const rS: number[] = HeatmapBitmap.R_STOPS;
    const gS: number[] = HeatmapBitmap.G_STOPS;
    const bS: number[] = HeatmapBitmap.B_STOPS;

    const maxX: number = Math.max(1, width - 1);
    const maxY: number = Math.max(1, height - 1);
    const doFade: boolean = edgeMargin > 0.001;

    let offset: number = 0;
    for (let py = 0; py < height; py++) {
      const ny: number = py / maxY;                 // 0 (北) .. 1 (南)
      const lat: number = HeatmapBitmap.mercYToLat(mercNorth - ny * mercSpan);
      const fy: number = hasGrid ? ((lat - gridSwLat) / gridLatSpan) * (n - 1) : 0;
      const fadeY: number = doFade
        ? HeatmapBitmap.smoothstep(Math.min(ny, 1 - ny) / edgeMargin) : 1.0;

      for (let px = 0; px < width; px++) {
        const nx: number = px / maxX;               // 0 (西) .. 1 (东)
        const lon: number = swLon + nx * (neLon - swLon);
        const fx: number = hasGrid ? ((lon - gridSwLon) / gridLonSpan) * (n - 1) : 0;
        const fadeX: number = doFade
          ? HeatmapBitmap.smoothstep(Math.min(nx, 1 - nx) / edgeMargin) : 1.0;

        const darkPotential: number = hasGrid
          ? HeatmapBitmap.bicubic(darkScores, n, fy, fx)
          : uniformDarkPotential;
        const bortle: number = useViirs
          ? ViirsBortle.bortleFloat(lat + offLat, lon + offLon)
          : HeatmapBitmap.fallbackBortle(lat, lon, cosLat, domes);
        const score: number = Math.max(0, Math.min(100, darkPotential * ((10 - bortle) / 9)));

        let idx: number = 0;
        while (idx < stops.length - 2 && score > stops[idx + 1]) idx++;
        const span: number = stops[idx + 1] - stops[idx];
        const k: number = span <= 0 ? 0 : (score - stops[idx]) / span;

        const r: number = Math.round(rS[idx] + (rS[idx + 1] - rS[idx]) * k);
        const g: number = Math.round(gS[idx] + (gS[idx + 1] - gS[idx]) * k);
        const b: number = Math.round(bS[idx] + (bS[idx + 1] - bS[idx]) * k);
        const alpha: number = Math.round(148 * fadeX * fadeY);

        rgba[offset++] = r;
        rgba[offset++] = g;
        rgba[offset++] = b;
        rgba[offset++] = alpha;
      }
    }

    const opts: image.InitializationOptions = {
      size: { width: width, height: height },
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      alphaType: image.AlphaType.UNPREMUL,
      editable: false
    };
    return await image.createPixelMap(buf, opts);
  }
}
