import { City, DayData, HourlyWeather, ScoreResult, TargetPoint, Window } from '../core/data/Models';
import { scoreFor, windowFor, DEEP_TARGETS, milkyWayScore, milkyWayParts, MwParts,
  effectiveLimitMag, moonPhaseName } from '../core/score/Score';
import { nearestDarkSite, DarkHint } from '../core/data/DarkSites';
import { CrowdNowcast, WeatherBundle } from '../core/weather/WeatherTypes';
import { NightTheme, resolveNightTheme } from '../core/astro/AstroTheme';
import { RiseSetEvents, computeNightRiseSet, solarNightBaseYmd, nightChartRange } from '../core/astro/Astro';
import {
  TZ_UNKNOWN, resolveTzOffsetMin, shiftYmd, weekdayOfYmd, formatYmdKey
} from '../core/astro/TzUtil';
import { I18n } from '../common/I18n';

/** 一天的概览（七天页用） */
@ObservedV2
export class DayScore {
  @Trace absOffset: number = 0;
  @Trace label: string = '';
  @Trace weekday: string = '';
  @Trace total: number = 0;
  @Trace grade: string = '';
  @Trace windowText: string = '';
  @Trace targetName: string = '';
  @Trace badge: string = '';
  @Trace wet: boolean = false;        // 当晚有中雨以上降水
  @Trace hasWeather: boolean = false; // 是否有真实气象预报（false 时不显示假分）
  @Trace hasWindow: boolean = false;  // 是否有可观测窗口（与语言无关）
}

export const CITIES: City[] = [
  new City('成都市', 30.67, 104.06, 8),
  new City('冷湖镇', 38.75, 93.34, 1),
  new City('北京市', 39.90, 116.41, 9),
  new City('上海市', 31.23, 121.47, 9),
  new City('拉萨市', 29.65, 91.14, 5),
  new City('兴隆站', 40.40, 117.57, 4)
];

/**
 * 状态管理 V2：状态直接住在 ViewModel 里，不再需要往组件搬。
 * 页面用 @Computed 读它，任一 @Trace 字段变化都会驱动刷新。
 */
@ObservedV2
export class TonightViewModel {
  @Trace cityIndex: number = 0;
  @Trace city: City = CITIES[0];
  @Trace langEpoch: number = 0;
  @Trace result: ScoreResult = new ScoreResult();
  @Trace weekRows: DayScore[] = [];
  @Trace darkHint: DarkHint | null = null;
  /** 昨晚评分（表盘红针做对照） */
  @Trace refScore: number = 0;
  @Trace mwScore: number = 0;   // 银河指数（红针）
  @Trace mwParts: MwParts = new MwParts();
  @Trace currentHourly: HourlyWeather[] = [];
  @Trace nightTempNote: string = '';
  @Trace airNote: string = '';
  @Trace sunRiseSetText: string = '';
  @Trace astroNightText: string = '';
  @Trace moonRiseSetText: string = '';
  @Trace theme: NightTheme = new NightTheme();

  /** 天气状态：是否拿到真实预报、来源、更新时间、降级原因 */
  @Trace weatherOk: boolean = false;
  @Trace weatherSource: string = '无预报';
  @Trace weatherUpdated: number = 0;
  @Trace weatherStale: boolean = false;
  @Trace weatherDegraded: string = '';     // '' | 'quota' | 'offline'
  @Trace weatherAttempted: boolean = false;
  @Trace crowdNowcast: CrowdNowcast | null = null;

  /** 今夜真实天气（拿到后覆盖演示数据） */
  private dayNow: DayData | null = null;
  private weekData: DayData[] = [];
  private darkHintOwnerKey: string = '';
  @Trace weekLoaded: boolean = false;
  /** 目标城市当前有效时区偏移（分钟）：优先用和风真实法定/夏令时偏移，离线按经度兜底 */
  @Trace tzOffsetMin: number = 480;
  /** 动态逐时云量图起止槽位（基于 12:00..11:00⁺¹ 24h 完整观测夜载体，随当地真实日落→日出动态变化） */
  @Trace chartStartSlot: number = 6;
  @Trace chartEndSlot: number = 18;
  private apiTzOffsetMin: number = TZ_UNKNOWN;
  private baseYmd: number[] = solarNightBaseYmd(CITIES[0].lat, CITIES[0].lon, 480);

  /** 同步目标时区并按当地真实天文夜结束/日出滚动「今夜」基准日 */
  private updateTzAndBase(): void {
    const nextTz: number = resolveTzOffsetMin(this.city.lat, this.city.lon, this.apiTzOffsetMin);
    const nextBase: number[] = solarNightBaseYmd(this.city.lat, this.city.lon, nextTz);
    const baseChanged: boolean = nextBase[0] !== this.baseYmd[0]
      || nextBase[1] !== this.baseYmd[1]
      || nextBase[2] !== this.baseYmd[2];
    this.tzOffsetMin = nextTz;
    if (baseChanged) {
      this.baseYmd = nextBase;
      this.dateEpoch = this.dateEpoch + 1;
    }
  }

  /** 灌入 7 天真实数据 */
  setWeek(days: DayData[]): void {
    this.weekData = days;
    this.weekLoaded = days.length > 0;
    for (const d of days) {
      if (d.tzOffsetMin !== TZ_UNKNOWN) {
        this.apiTzOffsetMin = d.tzOffsetMin;
        break;
      }
    }
    this.updateTzAndBase();
    this.refresh();
  }

  /** 基准夜的 YYYY-MM-DD（按目标城市当地时区计算，供 168h 复用匹配今夜） */
  todayKey(): string {
    return formatYmdKey(this.baseYmd);
  }

  private dateKeyAt(absOffset: number): string {
    return formatYmdKey(shiftYmd(this.baseYmd, absOffset));
  }

  /** 某一晚是否有真实气象预报（0=今夜看 dayNow 或 weekData；其余看 weekData） */
  hasRealWeatherAt(absOffset: number): boolean {
    if (absOffset === 0 && this.dayNow !== null) return true;
    return this.realDay(this.dateKeyAt(absOffset)) !== null;
  }

  /** 当前页是否处于 L3 纯离线天文模式（已尝试取数但无气象预报，严禁显示假分数） */
  @Computed
  get isAstroOnly(): boolean {
    const _o: number = this.dayOffset;
    const _ok: boolean = this.weatherOk;
    const _wk: boolean = this.weekLoaded;
    const _att: boolean = this.weatherAttempted;
    if (!_att) return false;
    return !this.hasRealWeatherAt(_o);
  }

  /** 缓存陈旧时长的人类可读文案 */
  @Computed
  get weatherAgeText(): string {
    const _l: number = this.langEpoch;
    if (this.weatherUpdated <= 0) return '';
    const diffMin: number = Math.max(0, Math.round((Date.now() - this.weatherUpdated) / 60000));
    if (diffMin < 2) return I18n.t('age_just_now');
    if (diffMin < 60) return I18n.tf('age_min', diffMin.toString());
    const hrs: number = Math.round(diffMin / 60);
    return I18n.tf('age_hr', hrs.toString());
  }

  /** L2/L3 诚实提示文案（正常时为空串，不打扰主屏） */
  @Computed
  get degradedNote(): string {
    const _l: number = this.langEpoch;
    if (this.isAstroOnly) {
      if (this.dayOffset === 0 || !this.weekLoaded) {
        if (this.weatherDegraded === 'quota') {
          return I18n.t('deg_quota_astro');
        }
        if (this.weatherDegraded === 'rate_limited') {
          return I18n.t('deg_rate_astro');
        }
        return I18n.t('deg_no_wx_astro');
      }
      return I18n.t('deg_beyond_7d');
    }
    if (this.weatherOk && this.weatherStale && this.weatherDegraded === 'quota') {
      const age: string = this.weatherAgeText;
      return age.length > 0
        ? I18n.tf('deg_quota_cache_age', age)
        : I18n.t('deg_quota_cache');
    }
    if (this.weatherOk && this.weatherStale && this.weatherDegraded === 'offline') {
      const age: string = this.weatherAgeText;
      return age.length > 0
        ? I18n.tf('deg_off_cache_age', age)
        : I18n.t('deg_off_cache');
    }
    return '';
  }

  /** 找某一天的真实数据，没有就退回示例 */
  private realDay(dateStr: string): DayData | null {
    for (const d of this.weekData) {
      if (d.date === dateStr) return d;
    }
    return null;
  }

  /** 按相对 BASE 的绝对天数偏移取该夜天气（0=今夜，+1=明夜，-1=昨夜） */
  private dayFor(absOffset: number): DayData {
    if (absOffset === 0 && this.dayNow !== null) return this.dayNow;
    if (this.weekData.length > 0) {
      const hit: DayData | null = this.realDay(this.dateKeyAt(absOffset));
      if (hit !== null) return hit;
    }
    const base: number[] = [8, 14, 22, 30, 38, 26, 12];
    const i: number = ((absOffset % base.length) + base.length) % base.length;
    return this.demoDayOffset(base[i]);
  }

  /** 由外部注入取到的天气，然后重算 */
  applyWeather(b: WeatherBundle): void {
    this.weatherAttempted = true;
    this.weatherOk = b.ok;
    this.weatherSource = b.source;
    this.weatherUpdated = b.updatedAt;
    this.weatherStale = b.stale;
    this.weatherDegraded = b.degraded;
    this.crowdNowcast = b.crowd;
    this.dayNow = b.ok ? b.day : null;
    if (b.ok && b.day.tzOffsetMin !== TZ_UNKNOWN) {
      this.apiTzOffsetMin = b.day.tzOffsetMin;
    }
    this.updateTzAndBase();
    this.refresh();
  }

  /** 相对今夜的偏移（0..6） */
  @Trace dayOffset: number = 0;

  @Trace dateEpoch: number = 0;   // 日期或时区跨天时自增，撬动 @Computed 重算

  /** 跨天（过了当地真实天文夜结束/日出）就更新基准日，返回是否发生变化 */
  syncToday(): boolean {
    const t: number[] = solarNightBaseYmd(this.city.lat, this.city.lon, this.tzOffsetMin);
    if (t[0] === this.baseYmd[0] && t[1] === this.baseYmd[1] && t[2] === this.baseYmd[2]) {
      return false;
    }
    this.baseYmd = t;
    this.dateEpoch = this.dateEpoch + 1;
    return true;
  }

  /** 当前夜的年月日 */
  @Computed
  get ymd(): number[] {
    const _v: number = this.dateEpoch;
    const _tz: number = this.tzOffsetMin;
    return shiftYmd(this.baseYmd, this.dayOffset);
  }

  @Computed
  get dateText(): string {
    const _v: number = this.dateEpoch;
    const _tz: number = this.tzOffsetMin;
    const _l: number = this.langEpoch;
    const cur: number[] = shiftYmd(this.baseYmd, this.dayOffset);
    return I18n.formatDateWithWeekday(cur[1], cur[2], weekdayOfYmd(cur));
  }

  /** 切到指定绝对天数偏移（0=今夜 .. 6=第 7 晚，严格对齐 168h 真实预报窗口） */
  setNightOffset(absOffset: number): boolean {
    if (absOffset < 0 || absOffset > 6 || absOffset === this.dayOffset) return false;
    this.dayOffset = absOffset;
    try {
      this.refresh();
    } catch (e) {
      const err = e as Error;
      console.error('NightWindow setNightOffset failed: ' + err.message);
    }
    return true;
  }

  /** 切到下一晚（+1）或上一晚（-1），仅在今夜起未来 7 晚（0..6）内切换 */
  changeNight(delta: number): boolean {
    const next: number = this.dayOffset + delta;
    if (next < 0 || next > 6) return false;
    this.dayOffset = next;
    try {
      this.refresh();
    } catch (e) {
      const err = e as Error;
      console.error('NightWindow changeNight failed: ' + err.message);
    }
    return true;
  }

  /** 派生值：城市名 */
  @Computed
  get cityName(): string {
    const _l: number = this.langEpoch;
    return I18n.cityName(this.city.name);
  }

  /** 换城市并重算（页面不再手工搬运） */
  setCity(i: number): void {
    this.cityIndex = i;
    this.city = CITIES[i];
    this.apiTzOffsetMin = TZ_UNKNOWN;
    this.updateTzAndBase();
    this.refresh();
  }

  /** 使用真实定位坐标（区/街道级）算分与查天气，不再强行吸附到 6 个内置城市 */
  setCustomLocation(name: string, lat: number, lon: number, bortle: number): void {
    this.cityIndex = -1;
    this.city = new City(name, lat, lon, bortle);
    this.apiTzOffsetMin = TZ_UNKNOWN;
    this.updateTzAndBase();
    this.refresh();
  }

  /** 逆地理编码返回更精确的区/街道名后原地更新显示名 */
  updateCityName(name: string): void {
    if (name.length > 0) {
      this.city.name = name;
    }
  }

  private darkHintKey(): string {
    return this.city.lat.toFixed(3) + ',' + this.city.lon.toFixed(3) + '|' + I18n.lang();
  }

  /** 今夜实测天气对象（供零配额同格点暗夜核验复用） */
  tonightDay(): DayData | null {
    return this.dayNow;
  }

  refresh(): void {
    this.result = this.resolve();
    this.weekRows = this.week();
    const dhKey: string = this.darkHintKey();
    if (this.darkHintOwnerKey !== dhKey) {
      this.darkHint = nearestDarkSite(this.city.lat, this.city.lon, this.city.bortle);
      this.darkHintOwnerKey = dhKey;
    }
    this.refScore = this.scoreAt(this.dayOffset - 1);
    const mwDay: DayData = this.dayFor(this.dayOffset);
    const dayTzMin: number = resolveTzOffsetMin(
      this.city.lat,
      this.city.lon,
      mwDay.tzOffsetMin !== TZ_UNKNOWN ? mwDay.tzOffsetMin : this.apiTzOffsetMin
    );
    const rs: RiseSetEvents = computeNightRiseSet(
      this.ymd[0], this.ymd[1], this.ymd[2], this.city.lat, this.city.lon, dayTzMin / 60.0);
    const range: number[] = nightChartRange(rs);
    this.chartStartSlot = range[0];
    this.chartEndSlot = range[1];
    this.sunRiseSetText = rs.sunSummary;
    this.astroNightText = rs.astroSummary;
    this.moonRiseSetText = rs.moonSummary;
    this.currentHourly = this.isAstroOnly ? [] : mwDay.hourly.slice();
    this.nightTempNote = this.buildTempNote(this.currentHourly, this.chartStartSlot, this.chartEndSlot);
    this.airNote = this.isAstroOnly ? '' : this.buildAirNote(mwDay);
    this.mwParts = milkyWayParts(mwDay, this.city, this.ymd);
    this.mwScore = this.isAstroOnly ? 0 : this.mwParts.total;
    this.theme = resolveNightTheme(this.ymd, this.result, this.mwScore);
  }

  /** 夜间气温区间与极简体感提示（§12.1 B9，仅统计真实日落→日出夜间区间，不进评分） */
  private buildTempNote(hourly: HourlyWeather[], startIdx: number, endIdx: number): string {
    if (hourly.length === 0) return '';
    const s: number = Math.max(0, Math.min(hourly.length - 1, startIdx));
    const e: number = Math.max(s, Math.min(hourly.length - 1, endIdx));
    let minT: number = 999;
    let maxT: number = -999;
    for (let i = s; i <= e; i++) {
      const h: HourlyWeather = hourly[i];
      if (h.temp < minT) minT = h.temp;
      if (h.temp > maxT) maxT = h.temp;
    }
    if (minT > 900) return '';
    const lo: number = Math.round(minT);
    const hi: number = Math.round(maxT);
    const tip: string = lo <= 0 ? I18n.t('temp_freezing')
      : lo <= 8 ? I18n.t('temp_cold')
      : lo <= 16 ? I18n.t('temp_cool')
      : I18n.t('temp_mild');
    return I18n.tf('temp_note', lo.toString(), hi.toString(), tip);
  }

  /** 和风实时空气质量摘要（仅今夜拿到实测 AQI 时展示，零冗余） */
  private buildAirNote(d: DayData): string {
    if (d.aqi < 0) return '';
    let s: string = I18n.tf('air_aqi', d.aqi.toString());
    if (d.airCat.length > 0 && (I18n.lang() === 'zh-Hans' || I18n.lang() === 'zh-Hant')) {
      s += '（' + d.airCat + '）';
    }
    if (d.pm25 >= 0) s += ' · PM2.5 ' + d.pm25.toString();
    return s;
  }

  /** §7.3 无窗口/雨夜出口：找未来 7 天里最近一个有窗口的夜晚 */
  @Computed
  get nextAvailableNight(): DayScore | null {
    if (this.isAstroOnly) return null;
    let fallback: DayScore | null = null;
    for (const r of this.weekRows) {
      if (r.absOffset <= this.dayOffset) continue;
      if (!r.hasWeather || r.wet || !r.hasWindow) {
        continue;
      }
      if (r.total >= 30) return r;
      if (fallback === null) fallback = r;
    }
    return fallback;
  }

  /** §5.2 / §5.5 有效肉眼极限星等文案 */
  @Computed
  get limitMagText(): string {
    const _l: number = this.langEpoch;
    const mag: number = effectiveLimitMag(this.result.bortle, this.result.moonIllum, this.result.moonAltDeg);
    return I18n.tf('mag_unit', mag.toFixed(1));
  }

  /** §5.1 月相名称 */
  @Computed
  get moonPhaseLabel(): string {
    const _l: number = this.langEpoch;
    return moonPhaseName(this.result.moonAge);
  }

  /** 七天概览（固定锚定今夜起 0..6 晚，避免切到某晚后列表滑出 7 天预报范围） */
  week(): DayScore[] {
    const out: DayScore[] = [];
    for (let i = 0; i < 7; i++) {
      const absOff: number = i;
      const d: DayData = this.dayFor(absOff);
      const ymd: number[] = shiftYmd(this.baseYmd, absOff);
      let best: ScoreResult | null = null;
      for (const t of DEEP_TARGETS) {
        const w: Window | null = windowFor(d, this.city, t, ymd);
        const r: ScoreResult = scoreFor(d, this.city, t, w, ymd);
        if (best === null || r.total > best.total) best = r;
      }
      const bestRes: ScoreResult = best === null ? new ScoreResult() : best;
      const dayTheme: NightTheme = resolveNightTheme(ymd, bestRes, 0);
      const hasWx: boolean = this.hasRealWeatherAt(absOff);
      const row: DayScore = new DayScore();
      row.absOffset = absOff;
      row.hasWeather = hasWx;
      row.label = I18n.formatShortDate(ymd[1], ymd[2]);
      row.weekday = I18n.weekday(weekdayOfYmd(ymd));
      row.total = hasWx && best !== null ? best.total : 0;
      row.grade = hasWx ? (best === null ? '—' : best.grade) : I18n.t('source_none');
      row.wet = hasWx && best !== null && best.wet;
      row.hasWindow = hasWx && best !== null && best.window !== null && !row.wet;
      row.windowText = !hasWx
        ? I18n.t('astro_only_short')
        : ((best === null || best.window === null)
          ? (row.wet ? I18n.t('rain_short') : I18n.t('no_window_short')) : best.window.text);
      row.targetName = best === null ? '' : best.targetName;
      row.badge = dayTheme.badge;
      out.push(row);
    }
    return out;
  }

  /** 异步补全动态暗夜点的真实地名，或升级为「今夜附近优选」 */
  setDarkHint(hint: DarkHint | null): void {
    this.darkHint = hint;
    this.darkHintOwnerKey = this.darkHintKey();
  }

  /** 七天汇总文案（聚焦七天气象趋势；暗夜推荐统一放在底部专属卡片，不再重复） */
  @Computed
  get weekSummary(): string {
    const _l: number = this.langEpoch;
    if (this.weekRows.length === 0) return '';
    let best: DayScore | null = null;
    for (const r of this.weekRows) {
      if (!r.hasWeather) continue;
      if (best === null || r.total > best.total) best = r;
    }
    if (best === null) {
      return this.weatherDegraded === 'quota'
        ? I18n.t('week_sum_quota')
        : I18n.t('week_sum_no_wx');
    }
    if (best.total >= 30) {
      return I18n.tf('week_sum_best', best.label, best.total.toString());
    }
    return I18n.t('week_sum_weak');
  }

  private demoDayOffset(baseCloud: number): DayData {
    const d: DayData = new DayData();
    d.transp = 0.72;
    d.seeing = 2.1;
    d.aod = 0.15;
    for (let i = 0; i < 24; i++) {
      const h: HourlyWeather = new HourlyWeather();
      h.cloud = Math.min(95, Math.max(0, baseCloud + i * 2));
      d.hourly.push(h);
    }
    return d;
  }

  /** 当前选中的目标（深空取当夜最佳） */
  /** 任意偏移那天的综合分（表盘红针用） */
  scoreAt(offset: number): number {
    const ymd: number[] = shiftYmd(this.baseYmd, offset);
    const day: DayData = this.dayFor(offset);
    let best: number = 0;
    for (const t of DEEP_TARGETS) {
      const w: Window | null = windowFor(day, this.city, t, ymd);
      const r: ScoreResult = scoreFor(day, this.city, t, w, ymd);
      if (r.total > best) best = r.total;
    }
    return best;
  }

  resolve(): ScoreResult {
    const day: DayData = this.dayFor(this.dayOffset);
    let best: ScoreResult | null = null;

    for (const t of DEEP_TARGETS) {
      const w: Window | null = windowFor(day, this.city, t, this.ymd);
      const r: ScoreResult = scoreFor(day, this.city, t, w, this.ymd);
      if (best === null || r.total > best.total) best = r;
    }
    return best === null ? new ScoreResult() : best;
  }

  private demoDay(): DayData {
    const d: DayData = new DayData();
    d.date = '2026-11-07';
    d.transp = 0.72;
    d.seeing = 2.1;
    d.aod = 0.15;

    const clouds: number[] = [
      18, 16, 14, 12, 12, 10, 8, 6, 10, 14, 18, 24,
      30, 36, 40, 44, 42, 38, 34, 32, 30, 28, 26, 24
    ];
    // 演示用的分层构成：低云为主，少量中云，入夜后高云增多
    const lowRatio: number[] = [
      0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.65, 0.6, 0.6, 0.55,
      0.5, 0.45, 0.45, 0.4, 0.4, 0.45, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5
    ];
    const midRatio: number[] = [
      0.2, 0.2, 0.2, 0.2, 0.2, 0.2, 0.2, 0.2, 0.25, 0.25, 0.25, 0.3,
      0.3, 0.3, 0.3, 0.35, 0.35, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3
    ];
    for (let i = 0; i < clouds.length; i++) {
      const h: HourlyWeather = new HourlyWeather();
      h.cloud = clouds[i];
      h.cloudLow = Math.round(clouds[i] * lowRatio[i]);
      h.cloudMid = Math.round(clouds[i] * midRatio[i]);
      h.cloudHigh = Math.max(0, clouds[i] - h.cloudLow - h.cloudMid);
      h.visibility = 22;
      h.humidity = 62;
      h.pressure = 1012;
      h.windSpeed = 6;
      h.temp = 14;
      d.hourly.push(h);
    }
    return d;
  }
}
