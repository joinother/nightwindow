import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { computeNightRiseSet, julianDay, moonEq, MoonState, RiseSetEvents, solarNightBaseYmd } from '../core/astro/Astro';
import { resolveNightTheme } from '../core/astro/AstroTheme';
import { ScoreResult } from '../core/data/Models';
import { moonPhaseName } from '../core/score/Score';
import {
  resolveTzOffsetMin, nightBaseYmd, formatYmdKey, formatClockAt
} from '../core/astro/TzUtil';
import { I18n } from './I18n';

/** 桌面万能卡片渲染快照（EntryAbility 与 EntryFormAbility 共享；含语言无关原始字段，任意时刻均可按当前语言重译全部文案） */
export interface WidgetSnapshot {
  city: string;
  shortCity: string;
  rawCity?: string;
  lat: number;
  lon: number;
  bortle: number;
  scoreText: string;
  scoreVal: number;
  mwVal: number;
  mwText: string;
  grade: string;
  gradeColor: string;
  windowText: string;
  sunText: string;
  astroText: string;
  moonText: string;
  shortMeta: string;
  bgIndex: number;
  dateKey: string;
  updatedClock: string;
  astroOnly?: boolean;
  wet?: boolean;
  hasWindow?: boolean;
  rawWindowText?: string;
  cloudPct?: number;
  moonAge?: number;
  moonIllum?: number;
  rawTarget?: string;
  tzOffsetMin?: number;
}

export class WidgetStore {
  /** 快照与 formId 分库存储 + 每次读前清进程内缓存，彻底杜绝 EntryAbility 与 FormExtensionAbility 双进程覆盖 */
  private static readonly STORE_SNAP: string = 'widget_snap_v2';
  private static readonly STORE_IDS: string = 'widget_ids_v2';
  private static readonly KEY_SNAP: string = 'snap_v1';
  private static readonly KEY_IDS: string = 'form_ids_v1';

  private static openFreshPref(ctx: common.Context, storeName: string): preferences.Preferences {
    try {
      preferences.removePreferencesFromCacheSync(ctx, storeName);
    } catch (e) {
      // 首次无缓存忽略
    }
    return preferences.getPreferencesSync(ctx, { name: storeName });
  }

  /** 与主程序一致的「今夜」观测基准日（凌晨 0–5 点归属前一晚，06:00 起切入今晚） */
  static todayYmd(tzOffsetMin?: number): number[] {
    if (tzOffsetMin !== undefined) {
      return nightBaseYmd(tzOffsetMin);
    }
    const d: Date = new Date();
    if (d.getHours() < 6) d.setDate(d.getDate() - 1);
    return [d.getFullYear(), d.getMonth() + 1, d.getDate()];
  }

  static dateKeyOf(ymd: number[]): string {
    return formatYmdKey(ymd);
  }

  static nowClock(tzOffsetMin?: number): string {
    if (tzOffsetMin !== undefined) {
      return formatClockAt(tzOffsetMin);
    }
    const d: Date = new Date();
    const h: number = d.getHours();
    const m: number = d.getMinutes();
    return (h < 10 ? '0' : '') + h.toString() + ':' + (m < 10 ? '0' : '') + m.toString();
  }

  /** 去掉冗长括号尾注并提炼 2×2 卡片可完整显示的短地名（如「双流区 · 大件路(文星段)」→「双流区」、「成都 · 简阳市」→「简阳市」） */
  static cleanCityName(raw: string): string {
    return raw.replace(/[（(][^）)]*[）)]/g, '').trim();
  }

  static makeShortCity(raw: string): string {
    const clean: string = WidgetStore.cleanCityName(raw);
    if (clean.length <= 5) return clean;
    const parts: string[] = clean.split('·').map((s: string) => s.trim()).filter((s: string) => s.length > 0);
    if (parts.length >= 2) {
      // 「双流区 · 大件路」取行政区「双流区」；「成都 · 简阳市」取更具体的「简阳市」
      const first: string = parts[0];
      const second: string = parts[parts.length - 1];
      if (first.endsWith('区') || first.endsWith('县') || first.endsWith('镇')) {
        return first;
      }
      if (second.length <= 6) {
        return second;
      }
      return first;
    }
    return clean;
  }

  /** 默认离线快照（首次未打开主 App 直接加卡片时也能给出真实天文信息） */
  private static buildDefaultSnapshot(): WidgetSnapshot {
    const ymd: number[] = WidgetStore.todayYmd();
    const lat: number = 30.67;
    const lon: number = 104.06;
    const rs: RiseSetEvents = computeNightRiseSet(ymd[0], ymd[1], ymd[2], lat, lon, 8);
    const jdMid: number = julianDay(ymd[0], ymd[1], ymd[2], 16);
    const ms: MoonState = moonEq(jdMid);
    const dummyRes: ScoreResult = new ScoreResult();
    dummyRes.bortle = 8;
    const defBg: number = resolveNightTheme(ymd, dummyRes, 0).bgIndex;
    const defCity: string = I18n.cityName('成都市');
    return {
      city: defCity,
      shortCity: defCity,
      rawCity: '成都市',
      lat: lat,
      lon: lon,
      bortle: 8,
      scoreText: '--',
      scoreVal: -1,
      mwVal: -1,
      mwText: I18n.t('card_tap_sync'),
      grade: I18n.t('card_pending'),
      gradeColor: '#9CA3AF',
      windowText: I18n.t('card_open_update'),
      sunText: rs.sunSummary,
      astroText: rs.astroSummary,
      moonText: moonPhaseName(ms.age) + ' ' + Math.round(ms.f * 100).toString() + '%',
      shortMeta: moonPhaseName(ms.age) + ' ' + Math.round(ms.f * 100).toString() + '% · B' + dummyRes.bortle.toString(),
      bgIndex: defBg,
      dateKey: WidgetStore.dateKeyOf(ymd),
      updatedClock: WidgetStore.nowClock(),
      astroOnly: true,
      wet: false,
      hasWindow: false,
      rawWindowText: '',
      cloudPct: -1,
      moonAge: ms.age,
      moonIllum: ms.f,
      rawTarget: ''
    };
  }

  /** 根据语言无关原始字段按当前 I18n.lang() 重新生成卡片全部展示文案 */
  private static applyLocalizedTexts(snap: WidgetSnapshot): void {
    const baseCity: string = snap.rawCity && snap.rawCity.length > 0 ? snap.rawCity : (snap.city || '成都市');
    snap.city = I18n.cityName(WidgetStore.cleanCityName(baseCity));
    snap.shortCity = WidgetStore.makeShortCity(snap.city);

    const tzMin: number = resolveTzOffsetMin(snap.lat, snap.lon, snap.tzOffsetMin);
    const tz: number = tzMin / 60.0;
    const ymd: number[] = solarNightBaseYmd(snap.lat, snap.lon, tzMin);
    const rs: RiseSetEvents = computeNightRiseSet(ymd[0], ymd[1], ymd[2], snap.lat, snap.lon, tz);
    snap.sunText = rs.sunSummary;
    snap.astroText = rs.astroSummary;

    const jdMid: number = julianDay(ymd[0], ymd[1], ymd[2], 24 - tz);
    const ms: MoonState = moonEq(jdMid);
    const mAge: number = snap.moonAge !== undefined ? snap.moonAge : ms.age;
    const mIllum: number = snap.moonIllum !== undefined ? snap.moonIllum : ms.f;
    const moonBrief: string = moonPhaseName(mAge) + ' ' + Math.round(mIllum * 100).toString() + '%';

    const isPending: boolean = snap.scoreVal < 0 && snap.astroOnly !== true;
    const isAstro: boolean = snap.astroOnly === true && snap.scoreVal < 0;

    if (isPending) {
      snap.mwText = I18n.t('card_tap_sync');
      snap.grade = I18n.t('card_pending');
      snap.windowText = I18n.t('card_open_update');
      snap.moonText = moonBrief;
      snap.shortMeta = moonBrief + ' · B' + snap.bortle.toString();
      return;
    }

    if (isAstro) {
      snap.mwText = I18n.t('astro_only_badge');
      snap.grade = I18n.t('astro_only_badge');
      snap.windowText = I18n.t('astro_only_mode');
      const tgt: string = snap.rawTarget && snap.rawTarget.length > 0 ? I18n.targetName(snap.rawTarget) : '';
      snap.moonText = tgt.length > 0 ? (moonBrief + ' · ' + tgt) : moonBrief;
      snap.shortMeta = moonBrief + ' · B' + snap.bortle.toString();
      return;
    }

    // 正常在线评分快照：全部字段均实时按当前语言生成
    const s: number = snap.scoreVal;
    snap.grade = s >= 70 ? I18n.grade(0) : (s >= 50 ? I18n.grade(1) : (s >= 30 ? I18n.grade(2) : I18n.grade(3)));
    if (snap.mwVal >= 0) {
      snap.mwText = I18n.tf('card_mw_val', snap.mwVal.toString());
    }
    if (snap.hasWindow === true && snap.rawWindowText && snap.rawWindowText.length > 0) {
      snap.windowText = snap.rawWindowText;
    } else if (snap.hasWindow === false) {
      snap.windowText = snap.wet === true ? I18n.t('rain_card') : I18n.t('no_window_card');
    }
    const tgt: string = snap.rawTarget && snap.rawTarget.length > 0 ? I18n.targetName(snap.rawTarget) : '';
    snap.moonText = tgt.length > 0 ? (moonBrief + ' · ' + tgt) : moonBrief;
    if (snap.cloudPct !== undefined && snap.cloudPct >= 0) {
      snap.shortMeta = I18n.tf('card_cloud_val', Math.round(snap.cloudPct).toString()) + ' · ' + moonBrief;
    } else {
      snap.shortMeta = moonBrief + ' · B' + snap.bortle.toString();
    }
  }

  /** 同步读取并按当前观测夜与当前语言重算全部卡片文案（读前清缓存，确保跨进程一定拿到主 App 最新快照与语言） */
  static readLiveSnapshotSync(ctx: common.Context): WidgetSnapshot {
    I18n.init(ctx);
    let snap: WidgetSnapshot = WidgetStore.buildDefaultSnapshot();
    try {
      const p: preferences.Preferences = WidgetStore.openFreshPref(ctx, WidgetStore.STORE_SNAP);
      const raw: string = p.getSync(WidgetStore.KEY_SNAP, '') as string;
      if (raw.length > 0) {
        snap = JSON.parse(raw) as WidgetSnapshot;
      }
    } catch (e) {
      // 读取失败回退默认离线天文快照
    }
    if (snap.scoreVal === undefined) {
      const parsed: number = Number(snap.scoreText);
      snap.scoreVal = isNaN(parsed) ? -1 : parsed;
    }
    if (snap.mwVal === undefined) {
      snap.mwVal = -1;
    }

    const tzMin: number = resolveTzOffsetMin(snap.lat, snap.lon, snap.tzOffsetMin);
    const tz: number = tzMin / 60.0;
    const ymd: number[] = solarNightBaseYmd(snap.lat, snap.lon, tzMin);
    const todayKey: string = WidgetStore.dateKeyOf(ymd);

    // 跨到新一晚时诚实更新月相并按当天节气/天象/日期自动切换背景图，绝不拿昨夜分数冒充今夜
    if (snap.dateKey !== todayKey) {
      const jdMid: number = julianDay(ymd[0], ymd[1], ymd[2], 24 - tz);
      const ms: MoonState = moonEq(jdMid);
      const nextRes: ScoreResult = new ScoreResult();
      nextRes.bortle = snap.bortle;
      snap.dateKey = todayKey;
      snap.scoreText = '--';
      snap.scoreVal = -1;
      snap.mwVal = -1;
      snap.astroOnly = false;
      snap.hasWindow = false;
      snap.rawWindowText = '';
      snap.cloudPct = -1;
      snap.moonAge = ms.age;
      snap.moonIllum = ms.f;
      snap.rawTarget = '';
      snap.gradeColor = '#9CA3AF';
      snap.bgIndex = resolveNightTheme(ymd, nextRes, 0).bgIndex;
    }

    WidgetStore.applyLocalizedTexts(snap);
    return snap;
  }

  /** 语言切换时立刻按当前语言重译已保存的今夜快照并推送到全部运行中桌面卡片 */
  static async repushInCurrentLang(ctx: common.Context): Promise<void> {
    try {
      const snap: WidgetSnapshot = WidgetStore.readLiveSnapshotSync(ctx);
      await WidgetStore.syncFromApp(ctx, snap);
    } catch (e) {
      console.warn('WidgetStore repushInCurrentLang failed');
    }
  }

  static toBindingData(snap: WidgetSnapshot): formBindingData.FormBindingData {
    const data: Record<string, Object> = {
      'city': WidgetStore.cleanCityName(snap.city),
      'shortCity': WidgetStore.makeShortCity(snap.city),
      'scoreText': snap.scoreText,
      'scoreVal': snap.scoreVal,
      'mwVal': snap.mwVal,
      'mwText': snap.mwText,
      'grade': snap.grade,
      'gradeColor': snap.gradeColor,
      'windowText': snap.windowText,
      'winLabel': I18n.t('best_window'),
      'sunText': snap.sunText,
      'astroText': snap.astroText,
      'moonText': snap.moonText,
      'shortMeta': snap.shortMeta,
      'bgIndex': snap.bgIndex,
      'updatedClock': snap.updatedClock
    };
    return formBindingData.createFormBindingData(data);
  }

  /** 注册桌面卡片 formId（独立分库 + 同步落盘） */
  static addFormIdSync(ctx: common.Context, formId: string): void {
    if (formId.length === 0) return;
    try {
      const p: preferences.Preferences = WidgetStore.openFreshPref(ctx, WidgetStore.STORE_IDS);
      const ids: string[] = WidgetStore.readIdsFromPref(p);
      if (ids.indexOf(formId) < 0) {
        ids.push(formId);
        p.putSync(WidgetStore.KEY_IDS, JSON.stringify(ids));
        p.flushSync();
      }
    } catch (e) {
      console.warn('WidgetStore addFormIdSync failed');
    }
  }

  /** 移除已删除的桌面卡片 formId */
  static removeFormIdSync(ctx: common.Context, formId: string): void {
    if (formId.length === 0) return;
    try {
      const p: preferences.Preferences = WidgetStore.openFreshPref(ctx, WidgetStore.STORE_IDS);
      const ids: string[] = WidgetStore.readIdsFromPref(p).filter((id: string) => id !== formId);
      p.putSync(WidgetStore.KEY_IDS, JSON.stringify(ids));
      p.flushSync();
    } catch (e) {
      console.warn('WidgetStore removeFormIdSync failed');
    }
  }

  private static readIdsFromPref(p: preferences.Preferences): string[] {
    const raw: string = p.getSync(WidgetStore.KEY_IDS, '[]') as string;
    try {
      const arr: string[] = JSON.parse(raw) as string[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  /** 主 App 更新今夜数据后，同步落盘并向系统所有已上架桌面卡片即时推送（纯本地 IPC，0 网络/0 额度） */
  static async syncFromApp(ctx: common.Context, snap: WidgetSnapshot): Promise<void> {
    try {
      const pSnap: preferences.Preferences = WidgetStore.openFreshPref(ctx, WidgetStore.STORE_SNAP);
      pSnap.putSync(WidgetStore.KEY_SNAP, JSON.stringify(snap));
      pSnap.flushSync();

      const idSet: Set<string> = new Set<string>();
      // 1. 优先直接向系统 FormManager 查询本应用当前桌面上全部运行中卡片（绝不漏推）
      try {
        const running: Array<formInfo.RunningFormInfo> = await formProvider.getPublishedRunningFormInfos();
        for (const info of running) {
          if (info.formId && info.formId.length > 0) {
            idSet.add(info.formId);
          }
        }
      } catch (e) {
        // 兼容低版本 API，回退本地持久化列表
      }
      // 2. 合并本地分库记录的 formId
      try {
        const pIds: preferences.Preferences = WidgetStore.openFreshPref(ctx, WidgetStore.STORE_IDS);
        for (const id of WidgetStore.readIdsFromPref(pIds)) {
          if (id.length > 0) idSet.add(id);
        }
      } catch (e) {}

      if (idSet.size === 0) return;
      const binding: formBindingData.FormBindingData = WidgetStore.toBindingData(snap);
      const ids: string[] = Array.from(idSet);
      for (const formId of ids) {
        formProvider.updateForm(formId, binding).catch((err: BusinessError) => {
          console.warn('WidgetStore updateForm failed id=' + formId + ' code=' + err.code);
        });
      }
    } catch (e) {
      console.warn('WidgetStore syncFromApp failed');
    }
  }
}
