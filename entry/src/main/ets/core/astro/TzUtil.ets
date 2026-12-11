import { outOfChina } from '../geo/Coord';

/** 尚未拿到接口真实时区偏移时的哨兵值（分钟） */
export const TZ_UNKNOWN: number = 9999;

export interface ZonedParts {
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
  weekday: number;
}

/**
 * 解析 ISO 8601 时间戳末尾的真实时区偏移（分钟），覆盖夏令时与半小时/45分时区：
 *   "2026-12-09T22:00+08:00" ->  480
 *   "2026-12-09T22:00+05:30" ->  330
 *   "2026-12-09T22:00-04:00" -> -240
 *   "2026-12-09T22:00Z"      ->    0
 * 解析失败返回 TZ_UNKNOWN。
 */
export function parseIsoOffsetMin(iso: string): number {
  if (iso.length < 16) return TZ_UNKNOWN;
  const last: string = iso.charAt(iso.length - 1);
  if (last === 'Z' || last === 'z') return 0;

  const tIdx: number = iso.indexOf('T');
  const startSearch: number = tIdx >= 0 ? tIdx + 1 : 10;
  let signIdx: number = -1;
  for (let i = iso.length - 1; i >= startSearch; i--) {
    const ch: string = iso.charAt(i);
    if (ch === '+' || ch === '-') {
      signIdx = i;
      break;
    }
  }
  if (signIdx < 0) return TZ_UNKNOWN;

  const sign: number = iso.charAt(signIdx) === '-' ? -1 : 1;
  const tail: string = iso.substring(signIdx + 1);
  let hh: number = 0;
  let mm: number = 0;
  const colonIdx: number = tail.indexOf(':');
  if (colonIdx >= 0) {
    hh = Number(tail.substring(0, colonIdx));
    mm = Number(tail.substring(colonIdx + 1, colonIdx + 3));
  } else if (tail.length >= 4) {
    hh = Number(tail.substring(0, 2));
    mm = Number(tail.substring(2, 4));
  } else if (tail.length >= 2) {
    hh = Number(tail.substring(0, 2));
    mm = 0;
  } else {
    return TZ_UNKNOWN;
  }
  if (!Number.isFinite(hh) || !Number.isFinite(mm) || hh < 0 || hh > 14 || mm < 0 || mm >= 60) {
    return TZ_UNKNOWN;
  }
  const total: number = sign * (hh * 60 + mm);
  if (total < -720 || total > 840) return TZ_UNKNOWN;
  return total;
}

/** 离线兜底时区偏移（分钟）：中国境内统一 UTC+8，境外按经度推算太阳时区 */
export function fallbackTzOffsetMin(lat: number, lon: number): number {
  if (!outOfChina(lat, lon)) return 480;
  return Math.max(-12, Math.min(12, Math.round(lon / 15.0))) * 60;
}

/** 优先使用接口解析出的真实法定/夏令时偏移，无则回退离线兜底 */
export function resolveTzOffsetMin(lat: number, lon: number, parsedOffsetMin?: number): number {
  if (parsedOffsetMin !== undefined
    && parsedOffsetMin !== TZ_UNKNOWN
    && Number.isFinite(parsedOffsetMin)
    && parsedOffsetMin >= -720
    && parsedOffsetMin <= 840) {
    return Math.round(parsedOffsetMin);
  }
  return fallbackTzOffsetMin(lat, lon);
}

/** 返回设备当前系统时区偏移（分钟，东区为正，如 UTC+8 = 480） */
export function deviceTzOffsetMin(): number {
  return -new Date().getTimezoneOffset();
}

/** 按指定时区偏移（分钟）拆出当地年月日时分与星期（完全不受设备系统时区影响） */
export function zonedPartsAt(epochMs: number, tzOffsetMin: number): ZonedParts {
  const shifted: Date = new Date(epochMs + tzOffsetMin * 60000);
  return {
    year: shifted.getUTCFullYear(),
    month: shifted.getUTCMonth() + 1,
    day: shifted.getUTCDate(),
    hour: shifted.getUTCHours(),
    minute: shifted.getUTCMinutes(),
    weekday: shifted.getUTCDay()
  };
}

/** 纯 UTC 日历加减天数，免疫本机夏令时跳变 */
export function shiftYmd(ymd: number[], deltaDays: number): number[] {
  const dt: Date = new Date(Date.UTC(ymd[0], ymd[1] - 1, ymd[2] + deltaDays));
  return [dt.getUTCFullYear(), dt.getUTCMonth() + 1, dt.getUTCDate()];
}

/** 纯 UTC 计算某 [y, m, d] 的星期几（0=周日 .. 6=周六） */
export function weekdayOfYmd(ymd: number[]): number {
  return new Date(Date.UTC(ymd[0], ymd[1] - 1, ymd[2])).getUTCDay();
}

/** 格式化 [y, m, d] 为 YYYY-MM-DD */
export function formatYmdKey(ymd: number[]): string {
  const mStr: string = (ymd[1] < 10 ? '0' : '') + ymd[1].toString();
  const dStr: string = (ymd[2] < 10 ? '0' : '') + ymd[2].toString();
  return ymd[0].toString() + '-' + mStr + '-' + dStr;
}

/**
 * 计算目标时区当前的「今夜」基准日 [y, m, d]：
 * 当地凌晨 0–5 点仍归属前一晚（18:00–06:00 观测夜），06:00 起自然切入今晚，与 168h 逐时预报完全对齐。
 */
export function nightBaseYmd(tzOffsetMin: number, epochMs: number = Date.now()): number[] {
  const p: ZonedParts = zonedPartsAt(epochMs, tzOffsetMin);
  const base: number[] = [p.year, p.month, p.day];
  return p.hour < 6 ? shiftYmd(base, -1) : base;
}

/** 按目标时区格式化当前 HH:MM 时钟 */
export function formatClockAt(tzOffsetMin: number, epochMs: number = Date.now()): string {
  const p: ZonedParts = zonedPartsAt(epochMs, tzOffsetMin);
  const hStr: string = (p.hour < 10 ? '0' : '') + p.hour.toString();
  const mStr: string = (p.minute < 10 ? '0' : '') + p.minute.toString();
  return hStr + ':' + mStr;
}

/** 格式化紧凑时区标签（如 UTC+8 / UTC+5:30 / UTC-5） */
export function formatUtcTag(tzOffsetMin: number): string {
  const sign: string = tzOffsetMin >= 0 ? '+' : '-';
  const abs: number = Math.abs(Math.round(tzOffsetMin));
  const hh: number = Math.floor(abs / 60);
  const mm: number = abs % 60;
  if (mm === 0) return 'UTC' + sign + hh.toString();
  const mStr: string = (mm < 10 ? '0' : '') + mm.toString();
  return 'UTC' + sign + hh.toString() + ':' + mStr;
}

/** 将目标时区的墙钟时间（y-m-d hour:minute）换算为绝对 UTC 毫秒时间戳（写系统日历用） */
export function localWallToEpochMs(
  y: number,
  m: number,
  d: number,
  hour: number,
  minute: number,
  tzOffsetMin: number
): number {
  return Date.UTC(y, m - 1, d, hour, minute, 0, 0) - tzOffsetMin * 60000;
}
