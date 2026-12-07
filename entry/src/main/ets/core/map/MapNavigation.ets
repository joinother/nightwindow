import { navi, petalMaps, mapCommon } from '@kit.MapKit';
import { common, bundleManager } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { wgs84ToGcj02, LatLon, distanceKm } from '../geo/Coord';
import { I18n } from '../../common/I18n';

/** 端内驾车路线规划结果 */
export class PlannedRoute {
  points: Array<mapCommon.LatLng> = [];
  distanceM: number = 0;
  durationS: number = 0;
  distanceText: string = '';
  durationText: string = '';
  destName: string = '';
  destLatWgs: number = 0;
  destLonWgs: number = 0;
}

/** 外部导航软件选项 */
export class NaviAppOption {
  id: string = '';
  label: string = '';
  sub: string = '';

  constructor(id: string, label: string, sub: string) {
    this.id = id;
    this.label = label;
    this.sub = sub;
  }
}

export class MapNavigation {
  /** 格式化距离（m → 850 m / 78.4 km） */
  static formatDistance(m: number): string {
    if (m < 1000) return Math.round(m).toString() + ' m';
    const km: number = m / 1000;
    return (km >= 100 ? Math.round(km).toString() : km.toFixed(1)) + ' km';
  }

  /** 格式化时长（s → 42 分钟 / 1 小时 26 分） */
  static formatDuration(sec: number): string {
    const mins: number = Math.max(1, Math.round(sec / 60));
    if (mins < 60) return I18n.tf('dur_min', mins.toString());
    const h: number = Math.floor(mins / 60);
    const rem: number = mins % 60;
    return rem > 0
      ? I18n.tf('dur_hr_min', h.toString(), rem.toString())
      : I18n.tf('dur_hr', h.toString());
  }

  /**
   * 调用华为 Map Kit 端内驾车路线规划（起点/终点均为 WGS-84，内部自动转 GCJ-02）
   * 返回折线点集 + 真实驾车距离与时间；若跨海/超距无法驾车返回 null。
   */
  static async planDriving(
    ctx: common.Context,
    fromLatWgs: number, fromLonWgs: number,
    toLatWgs: number, toLonWgs: number,
    destName: string
  ): Promise<PlannedRoute | null> {
    if (distanceKm(fromLatWgs, fromLonWgs, toLatWgs, toLonWgs) < 0.15) {
      return null;
    }
    const orig: LatLon = wgs84ToGcj02(fromLatWgs, fromLonWgs);
    const dest: LatLon = wgs84ToGcj02(toLatWgs, toLonWgs);
    const params: navi.DrivingRouteParams = {
      origins: [{ latitude: orig.lat, longitude: orig.lon }],
      destination: { latitude: dest.lat, longitude: dest.lon },
      language: I18n.mapLanguage()
    };
    const res: navi.RouteResult = await navi.getDrivingRoutes(ctx, params);
    if (res === undefined || res.routes === undefined || res.routes.length === 0) {
      return null;
    }
    const route: navi.Route = res.routes[0];
    const pts: Array<mapCommon.LatLng> = [];
    if (route.overviewPolyline !== undefined && route.overviewPolyline.length >= 2) {
      for (const p of route.overviewPolyline) pts.push(p);
    } else if (route.steps !== undefined) {
      for (const step of route.steps) {
        if (step.roads === undefined) continue;
        for (const road of step.roads) {
          if (road.polyline === undefined) continue;
          for (const p of road.polyline) pts.push(p);
        }
      }
    }
    if (pts.length < 2) return null;

    let totalDist: number = 0;
    let totalDur: number = 0;
    if (route.steps !== undefined) {
      for (const step of route.steps) {
        if (step.distance !== undefined) totalDist += step.distance;
        if (step.durationInTraffic !== undefined && step.durationInTraffic > 0) {
          totalDur += step.durationInTraffic;
        } else if (step.duration !== undefined) {
          totalDur += step.duration;
        }
      }
    }

    const out: PlannedRoute = new PlannedRoute();
    out.points = pts;
    out.distanceM = totalDist;
    out.durationS = totalDur;
    out.distanceText = MapNavigation.formatDistance(totalDist);
    out.durationText = MapNavigation.formatDuration(totalDur);
    out.destName = destName;
    out.destLatWgs = toLatWgs;
    out.destLonWgs = toLonWgs;
    return out;
  }

  /** 检测当前设备可用的导航应用列表 */
  static detectApps(): NaviAppOption[] {
    const list: NaviAppOption[] = [
      new NaviAppOption('petal_navi', I18n.t('navi_petal_navi'), I18n.t('navi_petal_navi_sub')),
      new NaviAppOption('petal_plan', I18n.t('navi_petal_plan'), I18n.t('navi_petal_plan_sub'))
    ];
    try {
      if (bundleManager.canOpenLink('amapuri://route/plan/')) {
        list.push(new NaviAppOption('amap', I18n.t('navi_amap'), I18n.t('navi_drive_sub')));
      }
    } catch (e) {}
    try {
      if (bundleManager.canOpenLink('baidumap://map/direction')) {
        list.push(new NaviAppOption('baidu', I18n.t('navi_baidu'), I18n.t('navi_drive_sub')));
      }
    } catch (e) {}
    try {
      if (bundleManager.canOpenLink('qqmap://map/routeplan')) {
        list.push(new NaviAppOption('qqmap', I18n.t('navi_qq'), I18n.t('navi_drive_sub')));
      }
    } catch (e) {}
    return list;
  }

  /** 生成与居中图钉同风格的暗金目的地大头针 PixelMap（anchor 0.5, 1.0 精准锚定针尖） */
  static async createDestPinPixelMap(): Promise<image.PixelMap> {
    const w: number = 64;
    const h: number = 88;
    const buf: ArrayBuffer = new ArrayBuffer(w * h * 4);
    const px: Uint8Array = new Uint8Array(buf);
    const cx: number = 32;
    const cy: number = 28;

    const blend = (x: number, y: number, r: number, g: number, b: number, a: number): void => {
      if (x < 0 || x >= w || y < 0 || y >= h || a <= 0) return;
      const idx: number = (y * w + x) * 4;
      const sa: number = Math.max(0, Math.min(1, a));
      const da: number = px[idx + 3] / 255;
      const outA: number = sa + da * (1 - sa);
      if (outA <= 0) return;
      px[idx] = Math.round((r * sa + px[idx] * da * (1 - sa)) / outA);
      px[idx + 1] = Math.round((g * sa + px[idx + 1] * da * (1 - sa)) / outA);
      px[idx + 2] = Math.round((b * sa + px[idx + 2] * da * (1 - sa)) / outA);
      px[idx + 3] = Math.round(outA * 255);
    };

    // 1. 针尖地面投影椭圆
    for (let y: number = 76; y < h; y++) {
      for (let x: number = 16; x < 48; x++) {
        const dx: number = (x - cx) / 12;
        const dy: number = (y - 83) / 4;
        const d: number = Math.sqrt(dx * dx + dy * dy);
        if (d < 1) blend(x, y, 0, 0, 0, (1 - d) * 0.55);
      }
    }

    // 2. 银白细针（从球底连到精确针尖 y=83）
    for (let y: number = 46; y <= 83; y++) {
      for (let x: number = cx - 4; x <= cx + 4; x++) {
        const dist: number = Math.abs(x - cx);
        if (dist <= 3.2) {
          const edge: number = Math.max(0, Math.min(1, 3.2 - dist));
          blend(x, y, 255, 255, 255, edge * 0.96);
        }
      }
    }

    // 3. 大头针圆头（白环 + 深空黑底 + 暖金星核）
    for (let y: number = 0; y <= 56; y++) {
      for (let x: number = 4; x <= 60; x++) {
        const d: number = Math.hypot(x - cx, y - cy);
        if (d <= 24) {
          // 轻微外阴影
          const alpha: number = Math.max(0, Math.min(1, 24 - d));
          blend(x, y, 0, 0, 0, alpha * 0.35);
        }
        if (d <= 21) {
          // 白色外描边环
          const alpha: number = Math.max(0, Math.min(1, 21 - d));
          blend(x, y, 255, 255, 255, alpha);
        }
        if (d <= 16.5) {
          // 深空黑底
          const alpha: number = Math.max(0, Math.min(1, 16.5 - d));
          blend(x, y, 20, 22, 28, alpha);
        }
        if (d <= 8.5) {
          // 暖金圆心
          const alpha: number = Math.max(0, Math.min(1, 8.5 - d));
          blend(x, y, 245, 200, 105, alpha);
        }
      }
    }

    const opts: image.InitializationOptions = {
      size: { width: w, height: h },
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      alphaType: image.AlphaType.UNPREMUL,
      editable: false
    };
    return await image.createPixelMap(buf, opts);
  }

  /** 按用户选择拉起外部导航应用（自动 WGS-84 → GCJ-02） */
  static async launchApp(
    ctx: common.UIAbilityContext,
    appId: string,
    destLatWgs: number, destLonWgs: number, destName: string
  ): Promise<boolean> {
    const gcj: LatLon = wgs84ToGcj02(destLatWgs, destLonWgs);
    const safeName: string = destName.length > 0 ? destName : I18n.t('navi_dest_default');
    const encName: string = encodeURIComponent(safeName);

    if (appId === 'petal_navi') {
      try {
        const p: petalMaps.NaviParams = {
          destinationPosition: { latitude: gcj.lat, longitude: gcj.lon },
          destinationName: safeName,
          vehicleType: petalMaps.VehicleType.DRIVING
        };
        await petalMaps.openMapNavi(ctx, p);
        return true;
      } catch (e) {
        // 部分设备未开启直接导航时平滑降级到花瓣地图路线规划
        try {
          const rp: petalMaps.RoutePlanParams = {
            destinationPosition: { latitude: gcj.lat, longitude: gcj.lon },
            destinationName: safeName,
            vehicleType: petalMaps.VehicleType.DRIVING
          };
          await petalMaps.openMapRoutePlan(ctx, rp);
          return true;
        } catch (e2) {
          return false;
        }
      }
    }

    if (appId === 'petal_plan') {
      try {
        const rp: petalMaps.RoutePlanParams = {
          destinationPosition: { latitude: gcj.lat, longitude: gcj.lon },
          destinationName: safeName,
          vehicleType: petalMaps.VehicleType.DRIVING
        };
        await petalMaps.openMapRoutePlan(ctx, rp);
        return true;
      } catch (e) {
        return false;
      }
    }

    let url: string = '';
    if (appId === 'amap') {
      url = 'amapuri://route/plan/?dlat=' + gcj.lat.toFixed(6)
        + '&dlon=' + gcj.lon.toFixed(6)
        + '&dname=' + encName
        + '&dev=0&t=0&sourceApplication=nightwindow';
    } else if (appId === 'baidu') {
      url = 'baidumap://map/direction?destination=name:' + encName
        + '|latlng:' + gcj.lat.toFixed(6) + ',' + gcj.lon.toFixed(6)
        + '&coord_type=gcj02&mode=driving&src=nightwindow';
    } else if (appId === 'qqmap') {
      url = 'qqmap://map/routeplan?type=drive&to=' + encName
        + '&tocoord=' + gcj.lat.toFixed(6) + ',' + gcj.lon.toFixed(6)
        + '&referer=nightwindow';
    }
    if (url.length === 0) return false;
    try {
      await ctx.openLink(url, { appLinkingOnly: false });
      return true;
    } catch (e) {
      return false;
    }
  }
}
