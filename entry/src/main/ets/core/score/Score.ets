/**
 * 观星指数：一套模型，三个目标分支。
 * 综合分 = 天气分 × 天空分 ÷ 100
 */
import { City, DayData, HourlyWeather, TargetPoint, Window, ScoreResult } from '../data/Models';
import { airmass, altOf, moonEq, moonAlt, angSep, sunAlt, MoonState } from '../astro/Astro';
import { resolveTzOffsetMin } from '../astro/TzUtil';
import { I18n } from '../../common/I18n';

/** 全球深空候选目标（兼顾北半球与南半球） */
export const DEEP_TARGETS: TargetPoint[] = [
  new TargetPoint('仙女座 M31', 0.712, 41.27, 'deep'),
  new TargetPoint('猎户座 M42', 5.588, -5.39, 'deep'),
  new TargetPoint('昴星团 M45', 3.790, 24.11, 'deep'),
  new TargetPoint('银河中心', 17.761, -29.01, 'deep'),
  new TargetPoint('大麦哲伦星云', 5.393, -69.76, 'deep'),
  new TargetPoint('船底座星云', 10.751, -59.87, 'deep')
];

/** 目的地精确时区偏移（小时）：优先取和风真实法定/夏令时偏移，离线回退境内 UTC+8 / 境外经度推算 */
function tzHoursFor(lat: number, lon: number, parsedOffsetMin?: number): number {
  return resolveTzOffsetMin(lat, lon, parsedOffsetMin) / 60.0;
}

export const PLANET_SATURN: TargetPoint = new TargetPoint('土星', 23.00, -6.00, 'planet');
export const MOON_TARGET: TargetPoint = new TargetPoint('月亮', 0, 0, 'moon');

/** 按 18:00 起算的下标取小时数据；数据不足时退回最后一条，避免越界 */
function hourAtSafe(day: DayData, i: number): HourlyWeather | null {
  if (day.hourly.length === 0) return null;
  const idx: number = Math.min(i, day.hourly.length - 1);
  return day.hourly[idx];
}

/** 完整 24 小时正午到次日正午观测夜载体（12:00=0 .. 11:00⁺¹=23），零截断覆盖全球含南北极圈超长冬夜 */
export const NIGHT_START_HOUR: number = 12;
export const NIGHT_SLOT_COUNT: number = 24;
export const HOURS: number[] = [
  12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23,
  0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
];

/** 由用户反馈学到的云量偏差（正=预报偏少，负=预报偏多），单位：百分点 */
let CLOUD_BIAS: number = 0;

export function setCloudBias(v: number): void {
  CLOUD_BIAS = v < -20 ? -20 : (v > 20 ? 20 : v);
}

export function getCloudBias(): number {
  return CLOUD_BIAS;
}

function clamp(v: number, lo: number, hi: number): number {
  return Math.min(hi, Math.max(lo, v));
}

/** 计算目标的最佳窗口 */
export function windowFor(day: DayData, city: City, target: TargetPoint, ymd: number[]): Window | null {
  const minAlt: number = target.kind === 'deep' ? 10 : (target.kind === 'planet' ? 15 : 5);
  const ok: boolean[] = [];

  for (let i = 0; i < HOURS.length; i++) {
    const hh: number = HOURS[i];
    const dd: number = hh < 12 ? ymd[2] + 1 : ymd[2];
    const jd: number = julianDayLocal(ymd[0], ymd[1], dd, hh - tzHoursFor(city.lat, city.lon, day.tzOffsetMin));

    let alt: number = 0;
    if (target.kind === 'moon') {
      alt = moonAlt(jd, city.lat, city.lon);
    } else {
      alt = altOf(target.ra, target.dec, jd, city.lat, city.lon);
    }

    const hw: HourlyWeather | null = hourAtSafe(day, i);
    // 有明显降水（≥0.3mm/h）的小时不纳入最佳窗口
    let good: boolean = hw !== null && hw.cloud <= 45 && hw.precip < 0.3 && alt > minAlt;

    const sunA: number = sunAlt(jd, city.lat, city.lon);
    const moonUp: boolean = moonAlt(jd, city.lat, city.lon) > 0;

    if (target.kind === 'deep') {
      // 深空：天文夜（太阳低于 -18°）且无月
      good = good && sunA < -18 && !moonUp;
    } else if (target.kind === 'planet') {
      // 行星：至少民用暮光结束
      good = good && sunA < -6;
    } else {
      // 月面：天足够暗且月亮已升起
      good = good && sunA < -6 && moonUp;
    }

    ok.push(good);
  }

  let bestStart: number = -1;
  let bestLen: number = 0;
  let curStart: number = -1;
  let curLen: number = 0;
  for (let i = 0; i < ok.length; i++) {
    if (ok[i]) {
      if (curStart < 0) { curStart = i; curLen = 1; } else { curLen++; }
      if (curLen > bestLen) { bestLen = curLen; bestStart = curStart; }
    } else {
      curStart = -1;
      curLen = 0;
    }
  }
  if (bestLen < 1) return null;

  const s: number = HOURS[bestStart];
  const e: number = HOURS[bestStart + bestLen - 1];
  const endRaw: number = e + 1;
  const endH: number = endRaw % 24;
  const sMark: string = s < 12 ? '⁺¹' : '';
  const eMark: string = (endRaw >= 24 || endH < 12) ? '⁺¹' : '';
  const text: string = pad2(s) + ':00' + sMark + ' — ' + pad2(endH) + ':00' + eMark;
  return new Window(bestStart, bestStart + bestLen - 1, text);
}

function pad2(n: number): string {
  return (n < 10 ? '0' : '') + n.toString();
}

/** 本地时间 → 儒略日（hUT = 本地时 - 8） */
function julianDayLocal(y: number, m: number, d: number, hUT: number): number {
  let yy: number = y;
  let mm: number = m;
  if (mm <= 2) { yy -= 1; mm += 12; }
  const A: number = Math.floor(yy / 100);
  const B: number = 2 - A + Math.floor(A / 4);
  return Math.floor(365.25 * (yy + 4716)) + Math.floor(30.6001 * (mm + 1)) + d + B - 1524.5 + hUT / 24;
}

/** 核心评分 */
export function scoreFor(day: DayData, city: City, target: TargetPoint, win: Window | null, ymd: number[]): ScoreResult {
  const res: ScoreResult = new ScoreResult();
  res.rawTargetName = target.name;
  res.targetName = I18n.targetName(target.name);
  res.window = win;

  let seg: HourlyWeather[];
  if (win !== null) {
    seg = day.hourly.slice(win.start, win.end + 1);
  } else {
    // 无窗口时仅统计真实暗夜时段（太阳低于 -6°），避免 16:00/10:00 白天槽稀释夜间云量
    const darkSeg: HourlyWeather[] = [];
    const tzH: number = tzHoursFor(city.lat, city.lon, day.tzOffsetMin);
    const lim: number = Math.min(HOURS.length, day.hourly.length);
    for (let i = 0; i < lim; i++) {
      const hh: number = HOURS[i];
      const dd: number = hh < 12 ? ymd[2] + 1 : ymd[2];
      const jdH: number = julianDayLocal(ymd[0], ymd[1], dd, hh - tzH);
      if (sunAlt(jdH, city.lat, city.lon) < -6) {
        darkSeg.push(day.hourly[i]);
      }
    }
    seg = darkSeg.length > 0 ? darkSeg : day.hourly.slice(6, Math.min(19, day.hourly.length));
  }

  // 云量：分层加权后的有效遮蔽（高空卷云通常较薄，透光影响约按 1/3 折算）
  const effCloud = (h: HourlyWeather): number => {
    const low: number = Math.min(100, 0.94 * h.cloudLow);
    const mid: number = Math.min(100, 0.94 * h.cloudMid);
    const high: number = Math.min(100, 0.32 * h.cloudHigh);
    // 遮蔽叠加，任何一层接近满铺都会压死
    return 100 * (1 - (1 - low / 100) * (1 - mid / 100) * (1 - high / 100));
  };

  let sum: number = 0;
  for (const h of seg) {
    // 没有分层数据时退回总云量
    const layered: boolean = h.cloudLow + h.cloudMid + h.cloudHigh > 0;
    sum += layered ? effCloud(h) : h.cloud;
  }
  const cMean: number = clamp(sum / seg.length + CLOUD_BIAS, 0, 100);
  let varSum: number = 0;
  for (const h of seg) {
    const layered: boolean = h.cloudLow + h.cloudMid + h.cloudHigh > 0;
    const v: number = layered ? effCloud(h) : h.cloud;
    varSum += (v - cMean) * (v - cMean);
  }
  const cSd: number = Math.sqrt(varSum / seg.length);
  const stability: number = 1 - 0.30 * Math.min(1, cSd / 25);
  const cloudS: number = 100 * Math.pow(1 - cMean / 100, 1.35) * stability;

  // 通透：含 AOD 衰减
  const transpS: number = day.transp * Math.exp(-0.6 * day.aod) * 100;

  // 视宁、露点
  const seeingS: number = clamp((3.5 - day.seeing) / 2.5, 0, 1) * 100;
  // 露点：用 Magnus 公式从温度/湿度推算，温差即结露风险
  let dewSpread: number = 6;
  {
    const mid: HourlyWeather = day.hourly[Math.floor(day.hourly.length / 2)];
    if (mid !== undefined && mid.dewPoint > -100) {
      // 有实测露点直接用
      dewSpread = Math.max(0, mid.temp - mid.dewPoint);
    } else if (mid !== undefined) {
      const t: number = mid.temp;
      const rh: number = mid.humidity;
      const g: number = Math.log(Math.max(1, rh) / 100) + 17.62 * t / (243.12 + t);
      dewSpread = Math.max(0, t - 243.12 * g / (17.62 - g));
    }
  }
  const dewS: number = clamp(dewSpread / 8, 0, 1) * 100;

  // 目标高度角 → 大气质量 → 消光
  const midIdx: number = win === null ? 6 : Math.floor((win.start + win.end) / 2);
  const hh: number = HOURS[midIdx];
  const dd: number = hh < 12 ? ymd[2] + 1 : ymd[2];
  const jd: number = julianDayLocal(ymd[0], ymd[1], dd, hh - tzHoursFor(city.lat, city.lon, day.tzOffsetMin));

  const alt: number = target.kind === 'moon' ? moonAlt(jd, city.lat, city.lon)
    : altOf(target.ra, target.dec, jd, city.lat, city.lon);
  res.alt = alt;

  const X: number = airmass(alt);
  const airF: number = alt < 5 ? 0.20 : Math.max(0.45, Math.pow(2.512, -0.12 * (X - 1)));

  // 风：>8 m/s 开始抖，>12 m/s 深空基本废（km/h 换算：≥29 / ≥43）
  let windSum: number = 0;
  for (const h of seg) windSum += h.windSpeed;
  const windAvg: number = windSum / seg.length;
  const windS: number = clamp(100 * (1 - Math.pow(windAvg / 45, 1.6)), 0, 100);

  // 降水：中雨以上一票否决，零星小雨只打折
  //
  // 原来只要某小时 >0.1mm 就归零，结果成都 11/15 夜里两小时飘了 0.8mm，
  // 整夜从 8 分直接变 0 分——比 98% 云量的 11/14 还差，这不合理。
  let maxPrecip: number = 0;
  let sumPrecip: number = 0;
  for (const h of seg) {
    if (h.precip > maxPrecip) maxPrecip = h.precip;
    sumPrecip += h.precip;
  }
  const heavyRain: boolean = maxPrecip >= 1.0 || sumPrecip >= 3.0;
  const drizzle: boolean = !heavyRain && sumPrecip > 0.1;
  const wet: boolean = heavyRain;
  if (wet) {
    res.window = null;
  }

  const weatherRaw: number = 0.50 * cloudS + 0.18 * transpS + 0.13 * seeingS
    + 0.09 * dewS + 0.10 * windS;
  const weather: number = heavyRain ? 0 : weatherRaw * airF * (drizzle ? 0.7 : 1);

  // 天空分：Bortle × 月光压制
  const ms = moonEq(jd);
  const moonAltDeg: number = moonAlt(jd, city.lat, city.lon);
  let sep: number = 180;
  if (target.kind !== 'moon') {
    sep = angSep(ms.ra / 15, ms.dec, target.ra, target.dec);
  }
  const sepF: number = clamp(1 - sep / 120, 0, 1);
  const moonUp: number = moonAltDeg > 0 ? 1 : 0;
  res.moonAge = ms.age;
  res.moonIllum = ms.f;
  res.moonAltDeg = moonAltDeg;
  res.bortle = city.bortle;
  const moonF: number = 1 - 0.62 * ms.f * moonUp * sepF;

  const bF: number = (10 - city.bortle) / 9;
  let skyBase: number = bF;
  if (target.kind === 'planet') skyBase = 0.60 + 0.40 * bF;
  else if (target.kind === 'moon') skyBase = 0.72 + 0.28 * bF;
  const sky: number = 100 * skyBase * moonF;

  res.total = Math.round(weather * sky / 100);
  res.weather = Math.round(weather);
  res.sky = Math.round(sky);
  res.cloud = Math.round(cloudS);
  res.wind = Math.round(windS);
  res.wet = wet;
  res.cloudPct = Math.round(cMean);
  res.transp = Math.round(transpS);
  res.seeing = Math.round(seeingS);
  res.dew = Math.round(dewS);

  // 等级
  if (res.total >= 70) res.grade = I18n.grade(0);
  else if (res.total >= 50) res.grade = I18n.grade(1);
  else if (res.total >= 30) res.grade = I18n.grade(2);
  else res.grade = I18n.grade(3);

  // 主要限制（覆盖降水、光污染、月光、目标高度角与五项气象因子）
  if (wet) {
    res.limit = I18n.limitFactor(0);
  } else if (airF < 0.80) {
    res.limit = I18n.limitFactor(1);
  } else {
    const vals: number[] = [
      res.cloud, res.transp, res.seeing, res.dew, res.wind,
      Math.round(skyBase * 100), Math.round(moonF * 100)
    ];
    let mi: number = 0;
    for (let i = 1; i < vals.length; i++) if (vals[i] < vals[mi]) mi = i;
    res.limit = I18n.limitFactor(mi + 2);
  }

  return res;
}

/**
 * 银河指数：能不能看见银河，和「观星指数」不是一回事。
 *
 * 关键：银河是一整条带子，不能只看银心。
 * 银心（人马座）是夏天的目标，11 月天一黑就落到西边了；
 * 但冬天的银河（猎户座—大犬座段）照样横在天上。
 * 所以取「银道面上几段代表点里的最高点」来判断可见度。
 */
/**
 * 银河指数的可调系数。
 *
 * 这些数没有权威出处，是按经验定的；用户反馈说「银河明明很好却给低分」时，
 * 就改这里，不用动算法结构。
 */
export class MwTuning {
  /** 高度角低于此值即判为不可见（度） */
  static readonly ALT_MIN: number = 10;
  /** 从 ALT_MIN 起，再升高多少度算满分 */
  static readonly ALT_SPAN: number = 55;
  /** 月亮在天上时的满月惩罚（0.75 = 砍掉 75%） */
  static readonly MOON_UP: number = 0.75;
  /** 月亮在地平线下时的满月惩罚 */
  static readonly MOON_DOWN: number = 0.15;
  /**
   * 严格对齐设计文档 §5.2 的 Bortle → 银河可见度系数：
   * B1-2 清晰、B3-4 明显、B5 隐约、B6 极弱需避月、B7-9 不可见（0）。
   */
  static readonly BORTLE_CURVE: number[] = [1.00, 0.95, 0.82, 0.62, 0.35, 0.14, 0.00, 0.00, 0.00];
}

class MwAnchor {
  name: string;
  ra: number;
  dec: number;
  /** 银河各段相对表面亮度权重（银心最亮 1.0，冬季银反中心较暗淡 0.65） */
  prominence: number;

  constructor(name: string, ra: number, dec: number, prominence: number) {
    this.name = name;
    this.ra = ra;
    this.dec = dec;
    this.prominence = prominence;
  }
}

const MW_ANCHORS: MwAnchor[] = [
  new MwAnchor('银心', 17.761, -29.01, 1.00),   // 人马座，夏季核心最亮
  new MwAnchor('船底座', 10.751, -59.87, 0.95), // 南天银河，极亮
  new MwAnchor('天鹅座', 20.700, 42.00, 0.90),  // 北十字，夏秋银河明亮段
  new MwAnchor('仙后座', 1.000, 60.00, 0.75),   // 秋季银河
  new MwAnchor('猎户座', 5.588, -5.39, 0.65)    // 冬季银反中心，对比度明显弱于银心
];

function mwBortleFactor(bortle: number): number {
  const b: number = clamp(bortle, 1, 9);
  const lo: number = Math.floor(b) - 1;
  const hi: number = Math.min(8, lo + 1);
  const frac: number = b - Math.floor(b);
  return MwTuning.BORTLE_CURVE[lo] * (1 - frac) + MwTuning.BORTLE_CURVE[hi] * frac;
}

function effectiveCloudAt(h: HourlyWeather): number {
  if (h.cloudLow + h.cloudMid + h.cloudHigh > 0) {
    const low: number = Math.min(100, 0.94 * h.cloudLow);
    const mid: number = Math.min(100, 0.94 * h.cloudMid);
    const high: number = Math.min(100, 0.32 * h.cloudHigh);
    return 100 * (1 - (1 - low / 100) * (1 - mid / 100) * (1 - high / 100));
  }
  return h.cloud;
}

export function milkyWayScore(day: DayData, city: City, ymd: number[]): number {
  return milkyWayParts(day, city, ymd).total;
}

/** 银河指数分解（含光害曲线、通透度/AOD、季节亮度与降水否决项），供数据页透明解释 */
export class MwParts {
  alt: number = 0;      // 最佳银河段高度角（度）
  altPart: number = 0;  // 高度角 × 季节亮度权重
  moonPart: number = 0;
  bortlePart: number = 0;
  transpPart: number = 1;
  cloudPart: number = 0;
  precipPart: number = 1;
  wet: boolean = false;
  moonIllum: number = 0;
  moonUp: boolean = false;
  avgCloud: number = 0;
  total: number = 0;
}

export function milkyWayParts(day: DayData, city: City, ymd: number[]): MwParts {
  const out: MwParts = new MwParts();
  let bestAstro: number = -1;
  let bestAlt: number = -90;
  let bestAltPart: number = 0;
  const nightIndices: number[] = [];

  for (let i = 0; i < HOURS.length; i++) {
    const hh: number = HOURS[i];
    const dd: number = hh < 12 ? ymd[2] + 1 : ymd[2];
    const jd: number = julianDayLocal(ymd[0], ymd[1], dd, hh - tzHoursFor(city.lat, city.lon, day.tzOffsetMin));
    if (sunAlt(jd, city.lat, city.lon) > -18) continue;
    nightIndices.push(i);

    const mj: MoonState = moonEq(jd);
    const mAlt: number = altOf(mj.ra / 15, mj.dec, jd, city.lat, city.lon);
    const moonUp: boolean = mAlt > 0;
    const moonPart: number = 1 - mj.f * (moonUp ? MwTuning.MOON_UP : MwTuning.MOON_DOWN);

    for (const a of MW_ANCHORS) {
      const alt: number = altOf(a.ra, a.dec, jd, city.lat, city.lon);
      const ap: number = clamp((alt - MwTuning.ALT_MIN) / MwTuning.ALT_SPAN, 0, 1) * a.prominence;
      const astro: number = ap * moonPart;
      if (astro > bestAstro) {
        bestAstro = astro;
        bestAlt = alt;
        bestAltPart = ap;
        out.moonPart = moonPart;
        out.moonIllum = mj.f;
        out.moonUp = moonUp;
      }
    }
  }

  if (bestAstro <= 0 || bestAlt <= 0) return out;
  out.alt = bestAlt;
  out.altPart = bestAltPart;
  out.bortlePart = mwBortleFactor(city.bortle);
  // 银河为低对比度面源，大气通透度与气溶胶/雾霾（和风 AQI）直接决定对比度
  out.transpPart = clamp(day.transp * Math.exp(-0.6 * day.aod), 0, 1);

  // 云量与降水优先按天文夜时段统计，避免黄昏薄云误伤午夜晴窗
  const seg: HourlyWeather[] = [];
  if (nightIndices.length > 0 && day.hourly.length > 0) {
    for (const idx of nightIndices) {
      const hw: HourlyWeather | null = hourAtSafe(day, idx);
      if (hw !== null) seg.push(hw);
    }
  }
  const wxSeg: HourlyWeather[] = seg.length > 0 ? seg : day.hourly;

  let cloudSum: number = 0;
  let maxPrecip: number = 0;
  let sumPrecip: number = 0;
  for (const h of wxSeg) {
    cloudSum += effectiveCloudAt(h);
    if (h.precip > maxPrecip) maxPrecip = h.precip;
    sumPrecip += h.precip;
  }
  const heavyRain: boolean = maxPrecip >= 1.0 || sumPrecip >= 3.0;
  const drizzle: boolean = !heavyRain && sumPrecip > 0.1;
  out.wet = heavyRain;
  out.precipPart = heavyRain ? 0 : (drizzle ? 0.7 : 1);
  out.avgCloud = wxSeg.length > 0 ? clamp(cloudSum / wxSeg.length + CLOUD_BIAS, 0, 100) : 100;
  out.cloudPart = Math.pow(Math.max(0, 1 - out.avgCloud / 100), 1.35);

  const v: number = 100 * out.altPart * out.moonPart * out.bortlePart
    * out.transpPart * out.cloudPart * out.precipPart;
  out.total = Math.round(clamp(v, 0, 100));
  return out;
}

/** 有效肉眼极限星等（§5.2 Bortle 基准 − §5.5 月光压制） */
export function effectiveLimitMag(bortle: number, moonIllum: number, moonAltDeg: number): number {
  const baseTable: number[] = [7.8, 7.3, 6.8, 6.3, 5.8, 5.3, 4.8, 4.3, 3.8];
  const idx: number = Math.max(0, Math.min(8, Math.round(bortle) - 1));
  const base: number = baseTable[idx];
  const altFactor: number = moonAltDeg > 0 ? Math.min(1, moonAltDeg / 35) : 0;
  const dm: number = (0.35 + 2.6 * Math.pow(Math.max(0, Math.min(1, moonIllum)), 0.7)) * altFactor;
  return Math.max(1.5, Math.round((base - dm) * 10) / 10);
}

/** 月龄 → 多语言月相名 */
export function moonPhaseName(age: number): string {
  const a: number = ((age % 29.53) + 29.53) % 29.53;
  if (a < 1.2 || a >= 28.3) return I18n.moonPhase(0);
  if (a < 6.4) return I18n.moonPhase(1);
  if (a < 8.4) return I18n.moonPhase(2);
  if (a < 13.6) return I18n.moonPhase(3);
  if (a < 15.9) return I18n.moonPhase(4);
  if (a < 21.1) return I18n.moonPhase(5);
  if (a < 23.1) return I18n.moonPhase(6);
  return I18n.moonPhase(7);
}
