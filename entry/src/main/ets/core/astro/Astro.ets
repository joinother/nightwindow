import { I18n } from '../../common/I18n';
import { ZonedParts, zonedPartsAt, shiftYmd } from './TzUtil';

/**
 * 天文计算内核：纯函数，不依赖任何 @ohos 系统能力。
 * 口径与原型一致（Meeus 简化星历）。
 */

const RAD: number = Math.PI / 180.0;

/** 儒略日 */
export function julianDay(y: number, m: number, d: number, hUT: number): number {
  let yy: number = y;
  let mm: number = m;
  if (mm <= 2) {
    yy -= 1;
    mm += 12;
  }
  const A: number = Math.floor(yy / 100);
  const B: number = 2 - A + Math.floor(A / 4);
  return Math.floor(365.25 * (yy + 4716)) + Math.floor(30.6001 * (mm + 1)) + d + B - 1524.5 + hUT / 24;
}

/** 月亮赤经赤纬、照亮比例、月龄 */
export class MoonState {
  ra: number;
  dec: number;
  f: number;
  age: number;

  constructor(ra: number, dec: number, f: number, age: number) {
    this.ra = ra;
    this.dec = dec;
    this.f = f;
    this.age = age;
  }
}

export function moonEq(jd: number): MoonState {
  const T: number = (jd - 2451545.0) / 36525;
  const Lp: number = (218.3164477 + 481267.88123421 * T) % 360;
  const Dm: number = (297.8501921 + 445267.1114034 * T) % 360;
  const M: number = (357.5291092 + 35999.0502909 * T) % 360;
  const Mp: number = (134.9633964 + 477198.8675055 * T) % 360;
  const F: number = (93.2720950 + 483202.0175233 * T) % 360;

  const lon: number = Lp + 6.289 * Math.sin(Mp * RAD) - 1.274 * Math.sin((2 * Dm - Mp) * RAD)
    + 0.658 * Math.sin(2 * Dm * RAD) + 0.214 * Math.sin(2 * Mp * RAD)
    - 0.186 * Math.sin(M * RAD) - 0.114 * Math.sin(2 * F * RAD);
  const lat: number = 5.128 * Math.sin(F * RAD) + 0.281 * Math.sin((Mp + F) * RAD)
    - 0.278 * Math.sin((F - Mp) * RAD) - 0.173 * Math.sin((2 * Dm - F) * RAD);

  const eps: number = 23.439291 - 0.0130042 * T;
  const x: number = Math.cos(lat * RAD) * Math.cos(lon * RAD);
  const y: number = Math.cos(eps * RAD) * Math.cos(lat * RAD) * Math.sin(lon * RAD)
    - Math.sin(eps * RAD) * Math.sin(lat * RAD);
  const z: number = Math.sin(eps * RAD) * Math.cos(lat * RAD) * Math.sin(lon * RAD)
    + Math.cos(eps * RAD) * Math.sin(lat * RAD);

  const ra: number = Math.atan2(y, x) / RAD;
  const dec: number = Math.asin(z) / RAD;

  const L0: number = (280.4665 + 36000.7698 * T) % 360;
  const sunLon: number = L0 + 1.9146 * Math.sin(M * RAD) + 0.0200 * Math.sin(2 * M * RAD);
  const el: number = ((lon - sunLon) % 360 + 360) % 360;

  return new MoonState(ra, dec, (1 - Math.cos(el * RAD)) / 2, el / 360 * 29.53);
}

/** 太阳（黄经）— 用于暮光 */
export function sunEclipticLon(jd: number): number {
  const T: number = (jd - 2451545.0) / 36525;
  const L0: number = (280.4665 + 36000.7698 * T) % 360;
  const M: number = (357.5291092 + 35999.0502909 * T) % 360;
  return (L0 + 1.9146 * Math.sin(M * RAD) + 0.0200 * Math.sin(2 * M * RAD)) % 360;
}

/** 太阳赤经赤纬 */
export class RaDec {
  ra: number;
  dec: number;
  constructor(ra: number, dec: number) {
    this.ra = ra;
    this.dec = dec;
  }
}

export function sunRaDec(jd: number): RaDec {
  const lon: number = sunEclipticLon(jd);
  const T: number = (jd - 2451545.0) / 36525;
  const eps: number = 23.439291 - 0.0130042 * T;
  const x: number = Math.cos(lon * RAD);
  const y: number = Math.cos(eps * RAD) * Math.sin(lon * RAD);
  const z: number = Math.sin(eps * RAD) * Math.sin(lon * RAD);
  return new RaDec(Math.atan2(y, x) / RAD, Math.asin(z) / RAD);
}

/** 高度角（ra 单位：小时；dec 单位：度） */
export function altOf(raH: number, decDeg: number, jd: number, lat: number, lon: number): number {
  const gmst: number = 280.46061837 + 360.98564736629 * (jd - 2451545.0);
  const lst: number = ((gmst + lon) % 360 + 360) % 360;
  const H: number = (lst - raH * 15) * RAD;
  const phi: number = lat * RAD;
  const dec: number = decDeg * RAD;
  const alt: number = Math.asin(Math.sin(phi) * Math.sin(dec) + Math.cos(phi) * Math.cos(dec) * Math.cos(H));
  return alt / RAD;
}

/** 月亮高度角 */
export function moonAlt(jd: number, lat: number, lon: number): number {
  const m: MoonState = moonEq(jd);
  return altOf(m.ra / 15, m.dec, jd, lat, lon);
}

/** 大气质量（Kasten-Young） */
export function airmass(alt: number): number {
  if (alt <= 0) return 40;
  return 1 / (Math.sin(alt * RAD) + 0.50572 * Math.pow(alt + 6.07995, -1.6364));
}

/** 角距（度） */
export function angSep(ra1H: number, dec1: number, ra2H: number, dec2: number): number {
  const a1: number = ra1H * 15 * RAD;
  const a2: number = ra2H * 15 * RAD;
  const d1: number = dec1 * RAD;
  const d2: number = dec2 * RAD;
  const c: number = Math.sin(d1) * Math.sin(d2) + Math.cos(d1) * Math.cos(d2) * Math.cos(a1 - a2);
  return Math.acos(Math.min(1, Math.max(-1, c))) / RAD;
}

/** 世界时 → 本地时间字符串（东八区） */
export function hourText(hourIndex: number, baseHour: number): string {
  const h: number = (baseHour + hourIndex) % 24;
  return (h < 10 ? '0' : '') + h.toString() + ':00';
}

/** 太阳高度角（用于判断天文夜） */
export function sunAlt(jd: number, lat: number, lon: number): number {
  const sd: RaDec = sunRaDec(jd);
  return altOf(sd.ra / 15, sd.dec, jd, lat, lon);
}

/** 太阳真黄经归一化到 [0, 360) */
function norm360(deg: number): number {
  return ((deg % 360) + 360) % 360;
}

/** 二十四节气名称（按太阳黄经 0° 起每 15° 排列） */
const SOLAR_TERMS: string[] = [
  '春分', '清明', '谷雨', '立夏', '小满', '芒种',
  '夏至', '小暑', '大暑', '立秋', '处暑', '白露',
  '秋分', '寒露', '霜降', '立冬', '小雪', '大雪',
  '冬至', '小寒', '大寒', '立春', '雨水', '惊蛰'
];

/**
 * 判断东八区某日是否为二十四节气当天（纯本地太阳黄经计算，零依赖）。
 * 若当天 00:00–24:00 太阳黄经跨越 15° 整数倍，则返回对应节气名，否则返回空串。
 */
export function solarTermOf(y: number, m: number, d: number): string {
  const lon0: number = norm360(sunEclipticLon(julianDay(y, m, d, -8)));
  const lon1: number = norm360(sunEclipticLon(julianDay(y, m, d + 1, -8)));
  const k0: number = Math.floor(lon0 / 15);
  const k1: number = Math.floor(lon1 / 15);
  if (k0 !== k1) {
    return SOLAR_TERMS[k1 % 24];
  }
  return '';
}

/**
 * 判断某观测夜（当天 12:00 到次日 12:00 东八区）是否跨越满月（望）或新月（朔）精确时刻。
 * 每个朔望月严格只命中 1 晚，避免连续两天重复触发。
 * 返回 '满月' | '新月' | ''。
 */
export function moonPhaseEvent(y: number, m: number, d: number): string {
  const jd0: number = julianDay(y, m, d, 4);   // 当天 12:00 东八区
  const jd1: number = julianDay(y, m, d, 28);  // 次日 12:00 东八区
  const age0: number = moonEq(jd0).age;
  const age1: number = moonEq(jd1).age;
  const halfCycle: number = 29.53 / 2;
  if (age0 <= halfCycle && age1 > halfCycle) return '满月';
  if (age0 > 27 && age1 < 2.5) return '新月';
  return '';
}

/** 单个观测夜（当地 12:00 → 次日 12:00）的太阳、天文夜与月亮起落时刻（纯离线计算） */
export class RiseSetEvents {
  sunset: string = '';
  sunrise: string = '';
  astroStart: string = '';
  astroEnd: string = '';
  moonrise: string = '';
  moonset: string = '';
  sunSummary: string = '';
  astroSummary: string = '';
  moonSummary: string = '';
  /** 相对当夜基准日 00:00 的小时数（跨午夜 >= 24.0，无事件为 -1） */
  sunsetHour: number = -1;
  sunriseHour: number = -1;
  astroStartHour: number = -1;
  astroEndHour: number = -1;
  isPolarNight: boolean = false;
}

function fmtLocalHour(hLocal: number): string {
  const totalMin: number = Math.round(hLocal * 60);
  const normMin: number = ((totalMin % 1440) + 1440) % 1440;
  const hh: number = Math.floor(normMin / 60);
  const mm: number = normMin % 60;
  return (hh < 10 ? '0' : '') + hh.toString() + ':' + (mm < 10 ? '0' : '') + mm.toString();
}

function bisectCrossing(
  h0: number,
  h1: number,
  f0: number,
  evalFn: (h: number) => number
): number {
  let lo: number = h0;
  let hi: number = h1;
  let vLo: number = f0;
  for (let iter = 0; iter < 10; iter++) {
    const mid: number = (lo + hi) * 0.5;
    const vMid: number = evalFn(mid);
    if ((vLo < 0 && vMid < 0) || (vLo >= 0 && vMid >= 0)) {
      lo = mid;
      vLo = vMid;
    } else {
      hi = mid;
    }
  }
  return (lo + hi) * 0.5;
}

/**
 * 计算某观测夜（当地 12:00 到次日 12:00）的日落、日出、天文夜起止（-18°）、月出、月落。
 * 太阳地平阈值取 -0.833°（含大气折射与视半径）；地心月亮地平阈值取 +0.125°（Meeus 视差+折射修正）。
 */
export function computeNightRiseSet(
  y: number,
  m: number,
  d: number,
  lat: number,
  lon: number,
  tzHours: number
): RiseSetEvents {
  const out: RiseSetEvents = new RiseSetEvents();
  const baseJd0: number = julianDay(y, m, d, -tzHours);
  const SUN_H0: number = -0.833;
  const ASTRO_H0: number = -18.0;
  const MOON_H0: number = 0.125;

  const evalSun = (h: number): number => sunAlt(baseJd0 + h / 24.0, lat, lon) - SUN_H0;
  const evalAstro = (h: number): number => sunAlt(baseJd0 + h / 24.0, lat, lon) - ASTRO_H0;
  const evalMoon = (h: number): number => moonAlt(baseJd0 + h / 24.0, lat, lon) - MOON_H0;

  let prevH: number = 12.0;
  let prevSun: number = evalSun(prevH);
  let prevAstro: number = evalAstro(prevH);
  let prevMoon: number = evalMoon(prevH);

  let sunsetH: number = -1;
  let sunriseH: number = -1;
  let astroStartH: number = -1;
  let astroEndH: number = -1;
  let moonriseH: number = -1;
  let moonsetH: number = -1;

  // 10 分钟步长扫完 24 小时，遇过零点再二分 10 次（精度 ~0.6 秒）
  const stepH: number = 10.0 / 60.0;
  for (let i = 1; i <= 144; i++) {
    const h: number = 12.0 + i * stepH;
    const curSun: number = evalSun(h);
    const curAstro: number = evalAstro(h);
    const curMoon: number = evalMoon(h);

    if (sunsetH < 0 && prevSun >= 0 && curSun < 0) {
      sunsetH = bisectCrossing(prevH, h, prevSun, evalSun);
      out.sunset = fmtLocalHour(sunsetH);
    } else if (sunriseH < 0 && prevSun < 0 && curSun >= 0) {
      sunriseH = bisectCrossing(prevH, h, prevSun, evalSun);
      out.sunrise = fmtLocalHour(sunriseH);
    }

    if (astroStartH < 0 && prevAstro >= 0 && curAstro < 0) {
      astroStartH = bisectCrossing(prevH, h, prevAstro, evalAstro);
      out.astroStart = fmtLocalHour(astroStartH);
    } else if (astroEndH < 0 && prevAstro < 0 && curAstro >= 0) {
      astroEndH = bisectCrossing(prevH, h, prevAstro, evalAstro);
      out.astroEnd = fmtLocalHour(astroEndH);
    }

    if (moonriseH < 0 && prevMoon < 0 && curMoon >= 0) {
      moonriseH = bisectCrossing(prevH, h, prevMoon, evalMoon);
      out.moonrise = fmtLocalHour(moonriseH);
    } else if (moonsetH < 0 && prevMoon >= 0 && curMoon < 0) {
      moonsetH = bisectCrossing(prevH, h, prevMoon, evalMoon);
      out.moonset = fmtLocalHour(moonsetH);
    }

    prevH = h;
    prevSun = curSun;
    prevAstro = curAstro;
    prevMoon = curMoon;
  }

  // 全站统一航旅风跨天上标 ⁺¹（凡跨过 00:00 的次日时刻加 ⁺¹，极简且零歧义）
  const markNextDay = (hm: string, hVal: number): string => hVal >= 24.0 ? (hm + '⁺¹') : hm;

  // 太阳文案
  const sunsetLabel: string = I18n.t('sunset') + ' ' + markNextDay(out.sunset, sunsetH);
  const sunriseLabel: string = I18n.t('sunrise') + ' ' + markNextDay(out.sunrise, sunriseH);
  if (sunsetH >= 0 && sunriseH >= 0) {
    out.sunSummary = sunsetLabel + ' · ' + sunriseLabel;
  } else if (sunsetH >= 0) {
    out.sunSummary = sunsetLabel;
  } else if (sunriseH >= 0) {
    out.sunSummary = sunriseLabel;
  } else {
    out.sunSummary = evalSun(24.0) >= 0 ? I18n.t('polar_day') : I18n.t('polar_night');
  }

  // 天文夜文案
  if (astroStartH >= 0 && astroEndH >= 0) {
    out.astroSummary = I18n.t('astro_night') + ' ' + markNextDay(out.astroStart, astroStartH)
      + ' — ' + markNextDay(out.astroEnd, astroEndH);
  } else if (evalAstro(24.0) < 0) {
    out.astroSummary = I18n.t('astro_all_night');
  } else {
    out.astroSummary = I18n.t('astro_no_night');
  }

  // 月亮起落文案（按观测夜先后顺序排列，次日时刻统一带 ⁺¹）
  const moonriseLabel: string = I18n.t('moonrise') + ' ' + markNextDay(out.moonrise, moonriseH);
  const moonsetLabel: string = I18n.t('moonset') + ' ' + markNextDay(out.moonset, moonsetH);
  if (moonriseH >= 0 && moonsetH >= 0) {
    out.moonSummary = moonriseH <= moonsetH
      ? (moonriseLabel + ' · ' + moonsetLabel)
      : (moonsetLabel + ' · ' + moonriseLabel);
  } else if (moonriseH >= 0) {
    out.moonSummary = moonriseLabel;
  } else if (moonsetH >= 0) {
    out.moonSummary = moonsetLabel;
  } else {
    out.moonSummary = evalMoon(24.0) >= 0 ? I18n.t('moon_all_night') : I18n.t('moon_below_all');
  }

  out.sunsetHour = sunsetH;
  out.sunriseHour = sunriseH;
  out.astroStartHour = astroStartH;
  out.astroEndHour = astroEndH;
  out.isPolarNight = sunsetH < 0 && sunriseH < 0 && evalSun(24.0) < 0;

  return out;
}

/**
 * 动态跨日基准夜判定：按目的地真实天文夜结束（sunAlt 升过 -18°）翻篇，
 * 高纬无真正天文夜时回退真实日出（sunAlt 升过 -0.833°），极昼/极夜兜底 06:00。
 * 效果：新疆/拉萨凌晨 06:30 仍在漆黑天文夜里时保持“当前这一夜”；东部天亮后自动切入今晚。
 */
export function solarNightBaseYmd(
  lat: number,
  lon: number,
  tzOffsetMin: number,
  epochMs: number = Date.now()
): number[] {
  const parts: ZonedParts = zonedPartsAt(epochMs, tzOffsetMin);
  const today: number[] = [parts.year, parts.month, parts.day];
  const curH: number = parts.hour + parts.minute / 60.0;
  if (curH >= 12.0) return today;

  const prev: number[] = shiftYmd(today, -1);
  const prevRs: RiseSetEvents = computeNightRiseSet(
    prev[0], prev[1], prev[2], lat, lon, tzOffsetMin / 60.0);
  let cutoffH: number = 6.0;
  if (prevRs.astroEndHour >= 24.0) {
    cutoffH = prevRs.astroEndHour - 24.0;
  } else if (prevRs.sunriseHour >= 24.0) {
    cutoffH = prevRs.sunriseHour - 24.0;
  }
  cutoffH = Math.max(3.0, Math.min(11.0, cutoffH));
  return curH < cutoffH ? prev : today;
}

/**
 * 将日落→日出时刻映射到 24 小时完整观测夜载体（12:00=0 .. 11:00⁺¹=23）内的显示区间 [startSlot, endSlot]：
 *  - 中低纬/中国全境：紧贴真实日落与日出（如拉萨 18:00–09:00、哈尔滨冬 15:00–08:00、乌鲁木齐冬 18:00–10:00）；
 *  - 高纬极圈超长冬夜（>65°，如 14:30 日落、10:30⁺¹ 日出）与极夜（全天黑夜）：完整覆盖无截断。
 */
export function nightChartRange(rs: RiseSetEvents): number[] {
  if (rs.isPolarNight) {
    return [0, 23];
  }
  const startH: number = rs.sunsetHour >= 0 ? Math.floor(rs.sunsetHour) : 18;
  const endH: number = rs.sunriseHour >= 0 ? Math.ceil(rs.sunriseHour) : 30;
  let s: number = Math.max(0, Math.min(12, startH - 12));      // 12:00 .. 00:00
  let e: number = Math.max(14, Math.min(23, endH - 12));       // 02:00⁺¹ .. 11:00⁺¹
  if (e - s < 6) {
    s = Math.max(0, Math.min(6, s));
    e = Math.min(23, Math.max(s + 6, e));
  }
  return [s, e];
}
