/**
 * 天象 / 二十四节气 / 月相 主题解析引擎（纯函数，零系统依赖）。
 *
 * 优先级（防冲突）：
 *   P0 罕见/重大天象（日食、月食、亮彗星、大流星雨极大、行星冲日、超级满月；支持云端热更覆盖）
 *   P1 月相节点（满月 / 新月）
 *   P2 二十四节气当天（本地太阳黄经精确计算）
 *   P3 常态观星结论 + 按日期确定性轮换多色系背景
 */
import { solarTermOf, moonPhaseEvent } from './Astro';
import { ScoreResult } from '../data/Models';
import { I18n } from '../../common/I18n';

/** 背景资源索引（与 Index.ets 的 bgList 严格同序） */
export class BgSlot {
  static readonly PILLARS: number = 0;    // 创生之柱（青蓝 + 琥珀）
  static readonly BUBBLE: number = 1;     // 气泡星云（冰蓝深空）
  static readonly SOMBRERO: number = 2;   // 草帽星系（极简纯黑银白）
  static readonly MOONRISE: number = 3;   // 午夜蓝红月升起（满月/月食专属）
  static readonly STARBIRTH: number = 4;  // NGC 2014/2020（冰蓝炽红撞色）
  static readonly WHIRLPOOL: number = 5;  // M51 涡旋星系
  static readonly AGCARINAE: number = 6;  // AG Carinae 紫粉星环（纯黑极简）
  static readonly MILKYWAY: number = 7;   // ESO 银河核心（新月/流星雨/高分银河）
  static readonly LAGOON: number = 8;     // 礁湖星云（孔雀绿紫红）
  static readonly JUPITER: number = 9;    // 木星与欧罗巴（行星冲日）
  static readonly EINSTEIN: number = 10;  // 爱因斯坦引力透镜环（日食/奇观）
  static readonly CITY: number = 11;      // ISS 地球城市夜光（光污染对照）
}

/** 固定/云端天象事件定义 */
export class CelestialEvent {
  date: string;       // YYYY-MM-DD
  badge: string;      // 首屏克制标签
  title: string;      // 数据页标题
  detail: string;     // 数据页一句话观测说明
  bgIndex: number;    // 对应背景槽位

  constructor(date: string, badge: string, title: string, detail: string, bgIndex: number) {
    this.date = date;
    this.badge = badge;
    this.title = title;
    this.detail = detail;
    this.bgIndex = bgIndex;
  }
}

/** 最终解析出的当夜主题 */
@ObservedV2
export class NightTheme {
  @Trace bgIndex: number = BgSlot.PILLARS;
  @Trace badge: string = '';      // 空串表示常规夜，不在首屏打扰
  @Trace title: string = '';
  @Trace detail: string = '';
  @Trace priority: number = 3;    // 0=罕见天象 1=月相 2=节气 3=常态
}

/**
 * 2026–2028 重点天象内置表（日食、月食、三大流星雨极大、行星冲日、超级满月）。
 * 突发亮彗星 / 极光预警可通过 setRemoteEvents() 在线热更，无需发版。
 */
const BUILTIN_EVENTS: CelestialEvent[] = [
  // —— 2026 ——
  new CelestialEvent('2026-01-03', '象限仪座流星雨', '象限仪座流星雨极大',
    '北半球三大流星雨之首，极大期短而集中，后半夜辐射点升高后观测更佳', BgSlot.MILKYWAY),
  new CelestialEvent('2026-01-10', '木星冲日', '木星冲日',
    '木星整夜可见且亮度与视直径接近全年极值，双筒即可看清四颗伽利略卫星', BgSlot.JUPITER),
  new CelestialEvent('2026-03-03', '月全食 · 血月', '元宵月全食（红月亮）',
    '月亮完全进入地球本影呈暗古铜红色，中国大部分地区傍晚带食月出可见', BgSlot.MOONRISE),
  new CelestialEvent('2026-08-12', '日全食', '2026 日全食天象',
    '全食带经格陵兰、冰岛与西班牙，全球瞩目年度日食天象', BgSlot.EINSTEIN),
  new CelestialEvent('2026-08-13', '英仙座流星雨', '英仙座流星雨极大',
    '夏季最稳定大流星雨，极大夜近新月无月光干扰，暗夜地可遇明亮火流星', BgSlot.MILKYWAY),
  new CelestialEvent('2026-08-28', '月偏食', '月偏食',
    '地球本影遮挡部分月面，高食分月偏食清晰可见缺角', BgSlot.MOONRISE),
  new CelestialEvent('2026-10-04', '土星冲日', '土星冲日',
    '土星整夜可见，小口径望远镜即可分辨光环与土卫六', BgSlot.SOMBRERO),
  new CelestialEvent('2026-11-17', '狮子座流星雨', '狮子座流星雨极大',
    '流星速度极快常留余迹，后半夜辐射点升起后观测条件更佳', BgSlot.AGCARINAE),
  new CelestialEvent('2026-12-14', '双子座流星雨', '双子座流星雨极大',
    '年度流量最稳的顶级流星雨，流星亮而慢；下半夜无月光干扰适合暗夜守候', BgSlot.MILKYWAY),
  new CelestialEvent('2026-12-24', '超级满月', '年度最大超级满月',
    '满月恰好位于近地点附近，视直径与亮度显著高于平时满月', BgSlot.MOONRISE),

  // —— 2027 ——
  new CelestialEvent('2027-01-03', '象限仪座流星雨', '象限仪座流星雨极大',
    '新年首场大型流星雨，后半夜辐射点升高后流星渐密', BgSlot.MILKYWAY),
  new CelestialEvent('2027-02-11', '木星冲日', '木星冲日',
    '木星达全年最亮，整夜高悬天际，适合行星摄影与目视', BgSlot.JUPITER),
  new CelestialEvent('2027-02-20', '半影月食', '元宵半影月食',
    '满月穿过地球半影区，月面边缘亮度略微变暗', BgSlot.MOONRISE),
  new CelestialEvent('2027-08-02', '日全食', '超长日全食天象',
    '全食带横跨北非与中东，最长全食持续逾 6 分钟', BgSlot.EINSTEIN),
  new CelestialEvent('2027-08-13', '英仙座流星雨', '英仙座流星雨极大',
    '盛夏流星雨极大夜，远离城市光污染面向东北高空守候', BgSlot.MILKYWAY),
  new CelestialEvent('2027-10-18', '土星冲日', '土星冲日',
    '土星整夜可观测，子夜前后升至中天高度最佳', BgSlot.SOMBRERO),
  new CelestialEvent('2027-12-14', '双子座流星雨', '双子座流星雨极大',
    '冬季流量最稳定的大型流星雨，注意防寒防结露', BgSlot.MILKYWAY),

  // —— 2028 ——
  new CelestialEvent('2028-01-04', '象限仪座流星雨', '象限仪座流星雨极大',
    '北半球三大流星雨之一，极大窗口短促建议提前就位', BgSlot.MILKYWAY),
  new CelestialEvent('2028-01-12', '月偏食', '月偏食',
    '地球本影掠过月面边缘，满月出现缺口', BgSlot.MOONRISE),
  new CelestialEvent('2028-03-13', '木星冲日', '木星冲日',
    '春季夜空最耀眼行星，整夜适合行星拍摄', BgSlot.JUPITER),
  new CelestialEvent('2028-07-06', '月偏食', '月偏食',
    '盛夏满月偏食，适合地景搭配拍摄', BgSlot.MOONRISE),
  new CelestialEvent('2028-07-22', '日全食', '2028 日全食',
    '全食带横贯澳大利亚与新西兰', BgSlot.EINSTEIN),
  new CelestialEvent('2028-08-12', '英仙座流星雨', '英仙座流星雨极大',
    '夏夜经典流星雨极大，兼顾银河与流星同框', BgSlot.MILKYWAY),
  new CelestialEvent('2028-10-31', '土星冲日', '土星冲日',
    '秋夜土星冲日，亮度与视直径接近全年极值', BgSlot.SOMBRERO),
  new CelestialEvent('2028-12-14', '双子座流星雨', '双子座流星雨极大',
    '年度收官大型流星雨，流量高且火流星比例可观', BgSlot.MILKYWAY),
  new CelestialEvent('2028-12-31', '跨年月全食', '跨年血月 · 月全食',
    '罕见跨年夜月全食，中国全境可见红月亮全程或大部', BgSlot.MOONRISE)
];

/** 云端热更覆盖表（用于突发亮彗星、极光爆发等，后续由 manifest.json 注入） */
let REMOTE_EVENTS: CelestialEvent[] = [];

export function setRemoteEvents(events: CelestialEvent[]): void {
  REMOTE_EVENTS = events;
}

function pad2(n: number): string {
  return (n < 10 ? '0' : '') + n.toString();
}

function findEvent(dateStr: string): CelestialEvent | null {
  for (const e of REMOTE_EVENTS) {
    if (e.date === dateStr) return e;
  }
  for (const e of BUILTIN_EVENTS) {
    if (e.date === dateStr) return e;
  }
  return null;
}

/** 按节气返回对应的天文观星语义与契合背景 */
function solarTermBg(term: string): number {
  // 冬：冰蓝 / 炽红 / 创生之柱
  if (term === '立冬' || term === '小雪' || term === '大雪'
    || term === '冬至' || term === '小寒' || term === '大寒') {
    return (term === '大雪' || term === '小寒') ? BgSlot.BUBBLE : BgSlot.STARBIRTH;
  }
  // 春：春季星系季（M51 / 草帽星系）
  if (term === '立春' || term === '雨水' || term === '惊蛰'
    || term === '春分' || term === '清明' || term === '谷雨') {
    return (term === '春分' || term === '清明') ? BgSlot.WHIRLPOOL : BgSlot.SOMBRERO;
  }
  // 夏：银河季（银心 / 礁湖星云）
  if (term === '立夏' || term === '小满' || term === '芒种'
    || term === '夏至' || term === '小暑' || term === '大暑') {
    return (term === '夏至' || term === '大暑') ? BgSlot.MILKYWAY : BgSlot.LAGOON;
  }
  // 秋：仙女座与深空星云季
  return (term === '秋分' || term === '霜降') ? BgSlot.PILLARS : BgSlot.AGCARINAE;
}

function solarTermDetail(term: string): string {
  if (term === '冬至') return '全年最长天文夜，深空长曝光窗口充裕，猎户与昴星团高悬';
  if (term === '夏至') return '天文夜最短但银河核心入夜即升，适合拍摄夏季银河拱桥';
  if (term === '春分' || term === '秋分') return '昼夜平分，黄道光与深空星系过渡期，南北天区兼顾';
  if (term === '大雪' || term === '小雪' || term === '小寒' || term === '大寒') {
    return '冬夜空气干冷通透，猎户座 M42 与冬季亮星团进入最佳观测季';
  }
  if (term === '立秋' || term === '处暑' || term === '白露' || term === '寒露' || term === '霜降') {
    return '秋高气爽水汽渐退，仙女座 M31 升入高空，银河斜挂西天';
  }
  if (term === '立夏' || term === '小满' || term === '芒种' || term === '小暑' || term === '大暑') {
    return '夏季银河中心升起，晴夜远离光污染可清晰分辨银心暗尘带';
  }
  return '春季星系季开启，室女座与大熊座方向众多河外星系升入中天';
}

/** 常规夜多色系轮换池（不含 moonrise，留给满月/月食以保持专属感） */
const EVERYDAY_POOL: number[] = [
  BgSlot.PILLARS,
  BgSlot.BUBBLE,
  BgSlot.SOMBRERO,
  BgSlot.STARBIRTH,
  BgSlot.WHIRLPOOL,
  BgSlot.AGCARINAE,
  BgSlot.MILKYWAY,
  BgSlot.LAGOON,
  BgSlot.JUPITER,
  BgSlot.EINSTEIN,
  BgSlot.CITY
];

/** 深空高分银河夜多图轮换池（避免连续多个晴夜始终停在同一张银河图） */
const DARK_SKY_POOL: number[] = [
  BgSlot.MILKYWAY,
  BgSlot.LAGOON,
  BgSlot.PILLARS
];

/** 按日期算确定性整数日序，保证同一天永远对应同一主题背景 */
function daySerial(y: number, m: number, d: number): number {
  return Math.floor(Date.UTC(y, m - 1, d) / 86400000);
}

/** 推算某一天的原始背景槽位（供相邻日防撞校验） */
function baseBgForDate(y: number, m: number, d: number, bortle: number, darkHigh: boolean): number {
  const dateStr: string = y.toString() + '-' + pad2(m) + '-' + pad2(d);
  const evt: CelestialEvent | null = findEvent(dateStr);
  if (evt !== null) return evt.bgIndex;
  const phase: string = moonPhaseEvent(y, m, d);
  if (phase === '满月') return BgSlot.MOONRISE;
  if (phase === '新月') return bortle <= 5 ? BgSlot.MILKYWAY : BgSlot.AGCARINAE;
  const term: string = solarTermOf(y, m, d);
  if (term.length > 0) return solarTermBg(term);
  const serial: number = daySerial(y, m, d);
  if (darkHigh) {
    return DARK_SKY_POOL[((serial % DARK_SKY_POOL.length) + DARK_SKY_POOL.length) % DARK_SKY_POOL.length];
  }
  return EVERYDAY_POOL[((serial % EVERYDAY_POOL.length) + EVERYDAY_POOL.length) % EVERYDAY_POOL.length];
}

/**
 * 解析某一晚的主题与背景图。
 * 同一日期结果完全确定；特殊天象 / 满月 / 二十四节气自动切对应主题图，
 * 且自动避让相邻日期的槽位碰撞，保证每次左右滑动都能切换到不同的星空照片。
 */
export function resolveNightTheme(ymd: number[], result: ScoreResult, mwScore: number): NightTheme {
  const out: NightTheme = new NightTheme();
  const y: number = ymd[0];
  const m: number = ymd[1];
  const d: number = ymd[2];
  const dateStr: string = y.toString() + '-' + pad2(m) + '-' + pad2(d);

  const evt: CelestialEvent | null = findEvent(dateStr);
  const phase: string = moonPhaseEvent(y, m, d);
  // 二十四节气仅在东亚文化圈语言（中/日/韩）展示；欧美语言保留全球天象与月相，不强推中国节气
  const lang: string = I18n.lang();
  const eastAsian: boolean = lang === 'zh-Hans' || lang === 'zh-Hant' || lang === 'ja' || lang === 'ko';
  const term: string = eastAsian ? solarTermOf(y, m, d) : '';

  const termLoc: string = term.length > 0 ? I18n.solarTermName(term) : '';

  // P0: 罕见/重点天象
  if (evt !== null) {
    out.bgIndex = evt.bgIndex;
    out.priority = 0;
    const evtBadgeLoc: string = I18n.eventBadge(evt.badge);
    out.badge = termLoc.length > 0 ? (evtBadgeLoc + ' · ' + termLoc) : evtBadgeLoc;
    out.title = I18n.lang() === 'zh-Hans' ? evt.title : evtBadgeLoc;
    out.detail = I18n.lang() === 'zh-Hans' ? evt.detail : evtBadgeLoc;
    return out;
  }

  // P1: 满月 / 新月节点（新月在市区用纯黑紫粉环 AGCARINAE，与大雪 BUBBLE 错开）
  if (phase === '满月') {
    out.bgIndex = BgSlot.MOONRISE;
    out.priority = 1;
    out.badge = termLoc.length > 0 ? (I18n.t('theme_full_moon') + ' · ' + termLoc) : I18n.t('theme_full_moon');
    out.title = termLoc.length > 0 ? (I18n.t('theme_full_moon_title') + ' · ' + termLoc) : I18n.t('theme_full_moon_title');
    out.detail = I18n.t('theme_full_moon_detail');
    return out;
  }
  if (phase === '新月') {
    out.bgIndex = result.bortle <= 5 ? BgSlot.MILKYWAY : BgSlot.AGCARINAE;
    out.priority = 1;
    out.badge = termLoc.length > 0 ? (I18n.t('theme_new_moon') + ' · ' + termLoc) : I18n.t('theme_new_moon');
    out.title = termLoc.length > 0 ? (I18n.t('theme_new_moon_title') + ' · ' + termLoc) : I18n.t('theme_new_moon_title');
    out.detail = I18n.t('theme_new_moon_detail');
    return out;
  }

  // P2: 二十四节气当天
  if (term.length > 0) {
    out.bgIndex = solarTermBg(term);
    out.priority = 2;
    out.badge = termLoc + ' · ' + I18n.t('theme_solar_term_suffix');
    out.title = I18n.t('theme_solar_term_prefix') + ' · ' + termLoc;
    out.detail = I18n.solarTermDetail(term);
    return out;
  }

  // P3: 常态夜——高分银河夜在 3 张暗夜大图间轮换，其余按日期轮换并避让前后两日已占槽位
  out.priority = 3;
  const darkHigh: boolean = result.total >= 65 && mwScore >= 50;
  let chosen: number = baseBgForDate(y, m, d, result.bortle, darkHigh);

  const prevDt: Date = new Date(Date.UTC(y, m - 1, d - 1));
  const nextDt: Date = new Date(Date.UTC(y, m - 1, d + 1));
  const prevBg: number = baseBgForDate(
    prevDt.getUTCFullYear(), prevDt.getUTCMonth() + 1, prevDt.getUTCDate(), result.bortle, darkHigh);
  const nextBg: number = baseBgForDate(
    nextDt.getUTCFullYear(), nextDt.getUTCMonth() + 1, nextDt.getUTCDate(), result.bortle, darkHigh);

  if (chosen === prevBg || chosen === nextBg) {
    const startPos: number = Math.max(0, EVERYDAY_POOL.indexOf(chosen));
    for (let step: number = 1; step < EVERYDAY_POOL.length; step++) {
      const cand: number = EVERYDAY_POOL[(startPos + step) % EVERYDAY_POOL.length];
      if (cand !== prevBg && cand !== nextBg) {
        chosen = cand;
        break;
      }
    }
  }
  out.bgIndex = chosen;
  return out;
}
