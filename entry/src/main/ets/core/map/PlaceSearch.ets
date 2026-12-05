import { common } from '@kit.AbilityKit';
import { site } from '@kit.MapKit';
import { geoLocationManager } from '@kit.LocationKit';
import { CHINA_CITIES } from './ChinaCities';
import { IndexGrid } from './IndexGrid';
import { gcj02ToWgs84, distanceKm, LatLon } from '../geo/Coord';

/** 地点搜索候选条目（统一存 WGS-84，进地图时再转 GCJ-02） */
export class PlaceCandidate {
  name: string = '';
  subtitle: string = '';
  latWgs: number = 0;
  lonWgs: number = 0;
  bortle: number = 5;
  zoom: number = 10;
}

class PresetPlace {
  name: string;
  region: string;
  lat: number;
  lon: number;
  zoom: number;

  constructor(name: string, region: string, lat: number, lon: number, zoom: number) {
    this.name = name;
    this.region = region;
    this.lat = lat;
    this.lon = lon;
    this.zoom = zoom;
  }
}

/** 热门观星暗夜地与全球主要城市（本地零延迟命中） */
const EXTRA_PLACES: PresetPlace[] = [
  new PresetPlace('牛背山', '四川 · 雅安', 29.758, 102.352, 11),
  new PresetPlace('四姑娘山', '四川 · 阿坝', 31.106, 102.902, 11),
  new PresetPlace('巴朗山', '四川 · 卧龙', 30.896, 102.894, 11),
  new PresetPlace('达瓦更扎', '四川 · 宝兴', 30.695, 102.634, 11),
  new PresetPlace('龙泉山', '四川 · 成都东', 30.560, 104.340, 11),
  new PresetPlace('稻城亚丁', '四川 · 甘孜', 28.458, 100.345, 10),
  new PresetPlace('冷湖赛什腾山', '青海 · 芒崖', 38.607, 93.896, 10),
  new PresetPlace('茶卡盐湖', '青海 · 海西', 36.751, 99.084, 10),
  new PresetPlace('赛里木湖', '新疆 · 博州', 44.595, 81.167, 10),
  new PresetPlace('纳木错', '西藏 · 当雄', 30.733, 90.633, 10),
  new PresetPlace('长白山', '吉林 · 白山', 42.006, 128.055, 10),
  new PresetPlace('兴隆观测站', '河北 · 承德', 40.396, 117.577, 11),
  new PresetPlace('东京', '日本', 35.680, 139.767, 9),
  new PresetPlace('首尔', '韩国', 37.566, 126.978, 9),
  new PresetPlace('新加坡', '新加坡', 1.352, 103.820, 10),
  new PresetPlace('伦敦', '英国', 51.507, -0.128, 9),
  new PresetPlace('巴黎', '法国', 48.857, 2.352, 9),
  new PresetPlace('雷克雅未克', '冰岛', 64.147, -21.943, 9),
  new PresetPlace('纽约', '美国', 40.713, -74.006, 9),
  new PresetPlace('洛杉矶', '美国', 34.052, -118.244, 9),
  new PresetPlace('莫纳克亚天文台', '美国 · 夏威夷', 19.821, -155.468, 10),
  new PresetPlace('阿塔卡马沙漠', '智利 · 暗夜圣地', -24.627, -70.404, 9),
  new PresetPlace('拉帕尔马岛', '西班牙 · 加那利', 28.760, -17.889, 10),
  new PresetPlace('特卡波湖', '新西兰 · 暗夜保护区', -44.005, 170.477, 10),
  new PresetPlace('悉尼', '澳大利亚', -33.869, 151.209, 9)
];

export class PlaceSearch {
  /** 离线秒出匹配（输入联想用） */
  static searchLocal(query: string): PlaceCandidate[] {
    const q: string = query.trim().toLowerCase();
    if (q.length === 0) return [];
    const out: PlaceCandidate[] = [];

    for (const p of EXTRA_PLACES) {
      if (p.name.toLowerCase().includes(q) || p.region.toLowerCase().includes(q)) {
        const c: PlaceCandidate = new PlaceCandidate();
        c.name = p.name;
        c.subtitle = p.region;
        c.latWgs = p.lat;
        c.lonWgs = p.lon;
        c.bortle = IndexGrid.bortleAt(p.lat, p.lon, 4);
        c.zoom = p.zoom;
        out.push(c);
      }
    }
    for (const c0 of CHINA_CITIES) {
      if (c0.name.toLowerCase().includes(q)) {
        if (PlaceSearch.hasNearby(out, c0.lat, c0.lon)) continue;
        const c: PlaceCandidate = new PlaceCandidate();
        c.name = c0.name;
        c.subtitle = '中国';
        c.latWgs = c0.lat;
        c.lonWgs = c0.lon;
        c.bortle = IndexGrid.bortleAt(c0.lat, c0.lon, c0.bortle);
        c.zoom = 9;
        out.push(c);
      }
    }
    return out.slice(0, 6);
  }

  /** 在线全球搜索：优先华为 Map Kit POI（支持任意山头/区县/全球城市），失败退回系统地理编码 */
  static async search(ctx: common.Context, query: string): Promise<PlaceCandidate[]> {
    const q: string = query.trim();
    if (q.length === 0) return [];
    const out: PlaceCandidate[] = PlaceSearch.searchLocal(q);

    // 1. 华为花瓣地图 POI 搜索
    try {
      const params: site.SearchByTextParams = {
        query: q,
        language: 'zh',
        pageSize: 6
      };
      const res: site.SearchByTextResult = await site.searchByText(ctx, params);
      if (res && res.sites && res.sites.length > 0) {
        for (const s of res.sites) {
          if (s.location === undefined) continue;
          const wgs: LatLon = gcj02ToWgs84(s.location.latitude, s.location.longitude);
          if (PlaceSearch.hasNearby(out, wgs.lat, wgs.lon)) continue;
          const c: PlaceCandidate = new PlaceCandidate();
          c.name = (s.name && s.name.length > 0) ? s.name : q;
          c.subtitle = (s.formatAddress && s.formatAddress.length > 0) ? s.formatAddress : '';
          c.latWgs = wgs.lat;
          c.lonWgs = wgs.lon;
          c.bortle = IndexGrid.bortleAt(wgs.lat, wgs.lon, 5);
          c.zoom = 10;
          out.push(c);
          if (out.length >= 8) break;
        }
      }
    } catch (e) {
      console.warn('NightWindow site.searchByText fallback');
    }

    // 2. 系统地理编码兜底（覆盖海外城市与未命中 POI 的地名）
    if (out.length < 4) {
      try {
        if (geoLocationManager.isGeocoderAvailable()) {
          const req: geoLocationManager.GeoCodeRequest = {
            description: q,
            locale: 'zh',
            maxItems: 5
          };
          const list: Array<geoLocationManager.GeoAddress> =
            await geoLocationManager.getAddressesFromLocationName(req);
          for (const a of list) {
            const lat: number = a.latitude ?? 0;
            const lon: number = a.longitude ?? 0;
            if (lat === 0 && lon === 0) continue;
            if (PlaceSearch.hasNearby(out, lat, lon)) continue;
            const c: PlaceCandidate = new PlaceCandidate();
            c.name = (a.placeName && a.placeName.length > 0) ? a.placeName : q;
            const parts: string[] = [];
            if (a.countryName) parts.push(a.countryName);
            if (a.administrativeArea) parts.push(a.administrativeArea);
            if (a.locality && a.locality !== a.administrativeArea) parts.push(a.locality);
            c.subtitle = parts.join(' · ');
            c.latWgs = lat;
            c.lonWgs = lon;
            c.bortle = IndexGrid.bortleAt(lat, lon, 5);
            c.zoom = 10;
            out.push(c);
            if (out.length >= 8) break;
          }
        }
      } catch (e) {
        console.warn('NightWindow geocoder search failed');
      }
    }

    return out.slice(0, 8);
  }

  private static hasNearby(list: PlaceCandidate[], lat: number, lon: number): boolean {
    for (const item of list) {
      if (distanceKm(item.latWgs, item.lonWgs, lat, lon) < 2.5) return true;
    }
    return false;
  }
}
