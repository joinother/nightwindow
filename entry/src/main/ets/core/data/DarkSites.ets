import { ViirsBortle } from '../map/ViirsBortle';
import { geoLocationManager } from '@kit.LocationKit';
import { I18n } from '../../common/I18n';

/**
 * 全球动态暗夜站点搜索引擎：
 *  1. 结合本地 NASA VIIRS 全球光污染栅格做同心圆径向扫描，随地理位置实时变化；
 *  2. 融合国内外 34 处著名陆地暗夜圣地（优先规避近海盲区）；
 *  3. 对动态发现的 VIIRS 暗夜点支持异步逆地理编码补全真实区县/山地地名。
 */
@ObservedV2
export class DarkSite {
  @Trace name: string;
  @Trace lat: number;
  @Trace lon: number;
  @Trace bortle: number;

  constructor(name: string, lat: number, lon: number, bortle: number) {
    this.name = name;
    this.lat = lat;
    this.lon = lon;
    this.bortle = bortle;
  }
}

@ObservedV2
export class DarkHint {
  @Trace name: string = '';
  @Trace bortle: number = 0;
  @Trace km: number = 0;
  @Trace bearing: string = '';
  @Trace lat: number = 0;
  @Trace lon: number = 0;
  @Trace isDynamic: boolean = false;
  /** 实测今夜观星综合分（-1 表示尚未核验天气） */
  @Trace score: number = -1;
  /** 是否已升级为「今夜附近优选」（实测高分晴夜机位） */
  @Trace isClearBest: boolean = false;
  /** 实测天气状态标签（如「今夜 76 分」/「今晚多云」/「今晚有雨」，空串表示未核验） */
  @Trace weatherTag: string = '';
  /** 今晚天气是否不佳（阴雨/厚云时置 true，卡片弱化提醒防白跑） */
  @Trace weatherPoor: boolean = false;
}

const SITES: DarkSite[] = [
  // 西南 & 青藏
  new DarkSite('冷湖镇', 38.75, 93.34, 1),
  new DarkSite('阿里暗夜公园', 32.50, 80.10, 1),
  new DarkSite('纳木错', 30.75, 90.95, 2),
  new DarkSite('稻城亚丁', 28.45, 100.34, 1),
  new DarkSite('牛背山', 29.75, 102.37, 1),
  new DarkSite('巴朗山', 30.87, 102.90, 2),
  new DarkSite('西岭雪山', 30.75, 103.17, 3),
  new DarkSite('峨眉山金顶', 29.52, 103.33, 3),
  new DarkSite('丽江高美古', 26.70, 100.03, 2),
  new DarkSite('泸沽湖', 27.70, 100.78, 2),
  new DarkSite('轿子雪山', 26.08, 102.84, 3),
  new DarkSite('梵净山', 27.91, 108.70, 3),
  // 西北 & 华北 & 东北
  new DarkSite('茶卡盐湖', 36.74, 99.08, 1),
  new DarkSite('敦煌鸣沙山外', 39.95, 94.30, 2),
  new DarkSite('喀纳斯', 48.72, 87.03, 1),
  new DarkSite('秦岭太白山', 33.95, 107.75, 3),
  new DarkSite('兴隆观测站', 40.40, 117.57, 4),
  new DarkSite('密云不老屯', 40.55, 116.98, 4),
  new DarkSite('海坨山', 40.60, 115.80, 4),
  new DarkSite('丰宁坝上草原', 41.68, 116.16, 3),
  new DarkSite('呼伦贝尔草原', 49.45, 119.95, 2),
  new DarkSite('长白山北坡', 42.06, 128.06, 2),
  // 华东 & 华中 & 华南
  new DarkSite('天荒坪', 30.47, 119.57, 4),
  new DarkSite('黄山光明顶', 30.13, 118.17, 3),
  new DarkSite('明堂山', 30.87, 116.17, 3),
  new DarkSite('武功山', 27.46, 114.17, 3),
  new DarkSite('神农架', 31.46, 110.35, 2),
  new DarkSite('南昆山', 23.64, 113.89, 4),
  new DarkSite('大鹏西涌暗夜社区', 22.48, 114.55, 4),
  new DarkSite('合欢山暗空公园', 24.14, 121.28, 2),
  // 全球代表性暗夜保护区
  new DarkSite('富士山五合目', 35.39, 138.73, 4),
  new DarkSite('阿苏山草千里', 32.88, 131.05, 3),
  new DarkSite('阿塔卡马沙漠', -22.91, -68.20, 1),
  new DarkSite('莫纳克亚山', 19.82, -155.47, 1),
  new DarkSite('特卡波湖', -44.00, 170.48, 1),
  new DarkSite('约书亚树国家公园', 33.87, -115.90, 2),
  new DarkSite('拉帕尔马岛', 28.76, -17.89, 1),
  new DarkSite('比利牛斯暗夜区', 42.94, 0.14, 2),
  new DarkSite('辛格韦德利', 64.26, -21.13, 2)
];

const RAD: number = Math.PI / 180.0;
const resolvedNameCache: Map<string, string> = new Map();

function coordCacheKey(lat: number, lon: number): string {
  return I18n.lang() + ':' + (Math.round(lat * 10) / 10).toFixed(1) + ',' + (Math.round(lon * 10) / 10).toFixed(1);
}

/** 两点球面距离（km） */
function distanceKm(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const dLat: number = (lat2 - lat1) * RAD;
  const dLon: number = (lon2 - lon1) * RAD;
  const a: number = Math.sin(dLat / 2) * Math.sin(dLat / 2)
    + Math.cos(lat1 * RAD) * Math.cos(lat2 * RAD) * Math.sin(dLon / 2) * Math.sin(dLon / 2);
  return 6371 * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

/** 方位（八方向） */
function bearingOf(lat1: number, lon1: number, lat2: number, lon2: number): string {
  const y: number = Math.sin((lon2 - lon1) * RAD) * Math.cos(lat2 * RAD);
  const x: number = Math.cos(lat1 * RAD) * Math.sin(lat2 * RAD)
    - Math.sin(lat1 * RAD) * Math.cos(lat2 * RAD) * Math.cos((lon2 - lon1) * RAD);
  let deg: number = Math.atan2(y, x) / RAD;
  deg = (deg + 360) % 360;
  return I18n.bearing(Math.round(deg / 45) % 8);
}

/** 球面正算：从 (lat, lon) 沿 azimuthDeg 走 km 公里后的经纬度 */
function offsetPoint(lat: number, lon: number, azimuthDeg: number, km: number): number[] {
  const ang: number = km / 6371.0;
  const brng: number = azimuthDeg * RAD;
  const lat1: number = lat * RAD;
  const lon1: number = lon * RAD;
  const sinLat2: number = Math.sin(lat1) * Math.cos(ang) + Math.cos(lat1) * Math.sin(ang) * Math.cos(brng);
  const lat2: number = Math.asin(Math.max(-1, Math.min(1, sinLat2)));
  const lon2: number = lon1 + Math.atan2(
    Math.sin(brng) * Math.sin(ang) * Math.cos(lat1),
    Math.cos(ang) - Math.sin(lat1) * Math.sin(lat2)
  );
  let lonDeg: number = lon2 / RAD;
  if (lonDeg > 180) lonDeg -= 360;
  if (lonDeg < -180) lonDeg += 360;
  return [lat2 / RAD, lonDeg];
}

/** 查找精选陆地暗夜圣地中最近的一处 */
function nearestCurated(lat: number, lon: number, targetBortle: number): DarkHint | null {
  let best: DarkSite | null = null;
  let bestKm: number = 1e9;
  for (const s of SITES) {
    if (s.bortle > targetBortle) continue;
    const km: number = distanceKm(lat, lon, s.lat, s.lon);
    if (km < 8) continue; // 已在该处附近，不重复推荐自己
    if (km < bestKm) {
      bestKm = km;
      best = s;
    }
  }
  if (best === null) return null;
  const hint: DarkHint = new DarkHint();
  hint.name = I18n.darkSiteName(best.name);
  hint.bortle = best.bortle;
  hint.km = Math.round(bestKm);
  hint.bearing = bearingOf(lat, lon, best.lat, best.lon);
  hint.lat = best.lat;
  hint.lon = best.lon;
  hint.isDynamic = false;
  return hint;
}

/**
 * 找当前位置附近最近的暗夜区（随地理位置实时变化）：
 *  - 若当前已在 Bortle 1–2 暗夜区，无需推荐转移，返回 null；
 *  - 目标暗度：至少比当前暗 2 档且不差于 Bortle 4（当前 Bortle 3 则寻 Bortle 1–2）；
 *  - 先检索全球精选暗夜圣地，再用本地 NASA VIIRS 栅格做同心圆径向扫描，取真正更近的暗夜点。
 */
export function nearestDarkSite(lat: number, lon: number, currentBortle: number): DarkHint | null {
  if (currentBortle <= 2) return null;
  const targetBortle: number = currentBortle <= 3 ? 2 : Math.min(4, currentBortle - 2);
  const curated: DarkHint | null = nearestCurated(lat, lon, targetBortle);

  // 若 VIIRS 全球栅格已就绪，动态径向搜索真正最近的暗夜区
  if (ViirsBortle.isReady()) {
    const radii: number[] = [20, 35, 55, 85, 130, 190, 280, 420];
    let dynLat: number = 0;
    let dynLon: number = 0;
    let dynBortle: number = 9;
    let dynKm: number = 1e9;

    for (const r of radii) {
      // 如果精选暗夜圣地已经比本圈更近，直接采用陆地命名圣地，体验最好
      if (curated !== null && curated.km <= r * 1.25) {
        return curated;
      }
      let ringBestBortle: number = 99;
      let ringBestLat: number = 0;
      let ringBestLon: number = 0;
      for (let d: number = 0; d < 24; d++) {
        const pt: number[] = offsetPoint(lat, lon, d * 15, r);
        const pLat: number = pt[0];
        const pLon: number = pt[1];
        if (pLat > 82 || pLat < -72) continue;
        const b: number = ViirsBortle.bortleInt(pLat, pLon);
        if (b <= targetBortle && b < ringBestBortle) {
          ringBestBortle = b;
          ringBestLat = pLat;
          ringBestLon = pLon;
        }
      }
      if (ringBestBortle <= targetBortle) {
        dynLat = ringBestLat;
        dynLon = ringBestLon;
        dynBortle = ringBestBortle;
        dynKm = r;
        break;
      }
    }

    if (dynKm < 1e8) {
      // 如果精选陆地暗夜圣地在动态点的 1.35 倍距离内，优先给出知名可驾车到达的地标名
      if (curated !== null && curated.km <= dynKm * 1.35) {
        return curated;
      }
      const hint: DarkHint = new DarkHint();
      const bearing: string = bearingOf(lat, lon, dynLat, dynLon);
      const cachedName: string | undefined = resolvedNameCache.get(coordCacheKey(dynLat, dynLon));
      hint.name = cachedName !== undefined ? cachedName : I18n.tf('dark_dir_zone', bearing);
      hint.bortle = dynBortle;
      hint.km = Math.round(dynKm);
      hint.bearing = bearing;
      hint.lat = dynLat;
      hint.lon = dynLon;
      hint.isDynamic = cachedName === undefined;
      return hint;
    }
  }

  return curated;
}

/** 精简冗长的中文行政区划后缀（如「昌吉回族自治州」→「昌吉」、「阜康市」→「阜康」），保留可读地名且不误伤两字短名 */
export function shortenAdminName(raw: string, stripDistrictUnit: boolean = false): string {
  const s: string = raw.trim();
  if (s.length <= 2) return s;
  let out: string = s.replace(
    /(?:维吾尔|回族|藏族|羌族|彝族|苗族|土家族|蒙古族|蒙古|哈萨克|柯尔克孜|傣族|景颇族|傈僳族|白族|哈尼族|壮族|布依族|侗族|朝鲜族|黎族|水族|瑶族|满族|畲族|东乡族|撒拉族|保安族|裕固族|怒族|独龙族|拉祜族|佤族|纳西族|仡佬族|毛南族|仫佬族|普米族|阿昌族|锡伯族|塔吉克|鄂温克|鄂伦春|达斡尔|布朗族|基诺族|门巴族|珞巴族)+自治[州县区旗]$/,
    ''
  );
  if (out === s) {
    out = s.replace(/自治[州县区旗]$|特别行政区$|林区$|地区$|盟$|市$/, '');
  }
  if (stripDistrictUnit && out === s) {
    out = s.replace(/[县区旗]$/, '');
  }
  return out.length >= 2 ? out : s;
}

/**
 * 异步把动态 VIIRS 暗夜点解析为真实陆地地名（县/区/镇）；
 * 若逆地理编码返回空（例如近海无人海域），则回退到最近陆地暗夜圣地。
 */
export async function resolveDarkHintName(originLat: number, originLon: number,
  currentBortle: number, hint: DarkHint): Promise<DarkHint> {
  if (!hint.isDynamic) return hint;
  try {
    const avail: boolean = geoLocationManager.isGeocoderAvailable();
    if (!avail) return hint;
    const req: geoLocationManager.ReverseGeoCodeRequest = {
      latitude: hint.lat,
      longitude: hint.lon,
      maxItems: 1,
      locale: I18n.geoLocale()
    };
    const addrs: Array<geoLocationManager.GeoAddress> = await geoLocationManager.getAddressesFromLocation(req);
    if (addrs !== undefined && addrs.length > 0) {
      const a: geoLocationManager.GeoAddress = addrs[0];
      const city: string = shortenAdminName(a.locality !== undefined ? a.locality : '');
      const dist: string = shortenAdminName(a.subLocality !== undefined ? a.subLocality : '');
      const admin: string = shortenAdminName((a.administrativeArea !== undefined ? a.administrativeArea : '').replace(/省$/, ''));
      const label: string = dist.length > 0
        ? (city.length > 0 && dist !== city ? (city + '·' + dist) : dist)
        : (city.length > 0 ? city : admin);
      if (label.length > 0) {
        const fullName: string = I18n.tf('dark_nearby', label);
        resolvedNameCache.set(coordCacheKey(hint.lat, hint.lon), fullName);
        const named: DarkHint = new DarkHint();
        named.name = fullName;
        named.bortle = hint.bortle;
        named.km = hint.km;
        named.bearing = hint.bearing;
        named.lat = hint.lat;
        named.lon = hint.lon;
        named.isDynamic = false;
        named.score = hint.score;
        named.isClearBest = hint.isClearBest;
        named.weatherTag = hint.weatherTag;
        named.weatherPoor = hint.weatherPoor;
        return named;
      }
    }
    // 逆地理无陆地地址（大概率落在海面），优先回退到最近陆地暗夜圣地
    const targetBortle: number = currentBortle <= 3 ? 2 : Math.min(4, currentBortle - 2);
    const land: DarkHint | null = nearestCurated(originLat, originLon, targetBortle);
    if (land !== null && land.km <= 600) {
      return land;
    }
  } catch (e) {
    // 忽略逆地理异常，保留方位暗夜区名称
  }
  return hint;
}

/** 根据地图 49 点真实格网或服务端缓存晴夜点，构造「今夜附近优选」卡片数据（0 额外天气配额） */
export function buildClearSpotHint(
  originLat: number,
  originLon: number,
  spotLat: number,
  spotLon: number,
  bortle: number,
  score: number,
  weatherTag: string
): DarkHint {
  const km: number = Math.max(1, Math.round(distanceKm(originLat, originLon, spotLat, spotLon)));
  const bearing: string = bearingOf(originLat, originLon, spotLat, spotLon);
  const hint: DarkHint = new DarkHint();
  hint.lat = spotLat;
  hint.lon = spotLon;
  hint.bortle = bortle;
  hint.km = km;
  hint.bearing = bearing;
  hint.score = Math.round(score);
  hint.isClearBest = true;
  hint.weatherTag = weatherTag;
  hint.weatherPoor = false;

  // 若 25 km 内有知名暗夜地标，直接采用可读地标名；否则查本地地名缓存或异步逆地理补全
  let landmark: DarkSite | null = null;
  let bestDist: number = 25;
  for (const s of SITES) {
    const d: number = distanceKm(spotLat, spotLon, s.lat, s.lon);
    if (d < bestDist) {
      bestDist = d;
      landmark = s;
    }
  }
  if (landmark !== null) {
    hint.name = I18n.darkSiteName(landmark.name);
    hint.isDynamic = false;
  } else {
    const cachedName: string | undefined = resolvedNameCache.get(coordCacheKey(spotLat, spotLon));
    hint.name = cachedName !== undefined ? cachedName : I18n.tf('dark_dir_zone', bearing);
    hint.isDynamic = cachedName === undefined;
  }
  return hint;
}
