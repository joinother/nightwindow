import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { computeNightRiseSet, julianDay, moonEq, MoonState, RiseSetEvents } from '../core/astro/Astro';
import { resolveNightTheme } from '../core/astro/AstroTheme';
import { ScoreResult } from '../core/data/Models';
import { moonPhaseName } from '../core/score/Score';
import { outOfChina } from '../core/geo/Coord';

/** 桌面万能卡片渲染快照（EntryAbility 与 EntryFormAbility 共享） */
export interface WidgetSnapshot {
  city: string;
  shortCity: string;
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
  bgIndex: number;
  dateKey: string;
  updatedClock: string;
}

export class WidgetStore {
  private static readonly STORE: string = 'widget_snapshot';
  private static readonly KEY_SNAP: string = 'snap_v1';
  private static readonly KEY_IDS: string = 'form_ids_v1';

  /** 与主程序一致的「今夜」观测基准日（凌晨 0–8 点归属前一晚） */
  static todayYmd(): number[] {
    const d: Date = new Date();
    if (d.getHours() < 8) d.setDate(d.getDate() - 1);
    return [d.getFullYear(), d.getMonth() + 1, d.getDate()];
  }

  static dateKeyOf(ymd: number[]): string {
    return ymd[0].toString() + '-'
      + (ymd[1] < 10 ? '0' : '') + ymd[1].toString() + '-'
      + (ymd[2] < 10 ? '0' : '') + ymd[2].toString();
  }

  static nowClock(): string {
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
    return {
      city: '成都市',
      shortCity: '成都市',
      lat: lat,
      lon: lon,
      bortle: 8,
      scoreText: '--',
      scoreVal: -1,
      mwVal: -1,
      mwText: '点开同步预报',
      grade: '待同步',
      gradeColor: '#9CA3AF',
      windowText: '打开今夜星更新',
      sunText: rs.sunSummary,
      astroText: rs.astroSummary,
      moonText: moonPhaseName(ms.age) + ' ' + Math.round(ms.f * 100).toString() + '%',
      bgIndex: defBg,
      dateKey: WidgetStore.dateKeyOf(ymd),
      updatedClock: WidgetStore.nowClock()
    };
  }

  /** 同步读取并按当前观测夜重算离线日月起落与月相（供 onAddForm 零延迟返回真实数据） */
  static readLiveSnapshotSync(ctx: common.Context): WidgetSnapshot {
    let snap: WidgetSnapshot = WidgetStore.buildDefaultSnapshot();
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: WidgetStore.STORE });
      const raw: string = p.getSync(WidgetStore.KEY_SNAP, '') as string;
      if (raw.length > 0) {
        snap = JSON.parse(raw) as WidgetSnapshot;
      }
    } catch (e) {
      // 读取失败回退默认离线天文快照
    }
    snap.city = WidgetStore.cleanCityName(snap.city || '成都市');
    snap.shortCity = snap.shortCity && snap.shortCity.length > 0
      ? WidgetStore.cleanCityName(snap.shortCity)
      : WidgetStore.makeShortCity(snap.city);
    if (snap.scoreVal === undefined) {
      const parsed: number = Number(snap.scoreText);
      snap.scoreVal = isNaN(parsed) ? -1 : parsed;
    }
    if (snap.mwVal === undefined) {
      snap.mwVal = -1;
    }

    const ymd: number[] = WidgetStore.todayYmd();
    const todayKey: string = WidgetStore.dateKeyOf(ymd);
    const tz: number = !outOfChina(snap.lat, snap.lon)
      ? 8
      : Math.max(-12, Math.min(12, Math.round(snap.lon / 15.0)));
    const rs: RiseSetEvents = computeNightRiseSet(ymd[0], ymd[1], ymd[2], snap.lat, snap.lon, tz);
    snap.sunText = rs.sunSummary;
    snap.astroText = rs.astroSummary;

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
      snap.mwText = '点开同步今夜';
      snap.grade = '待同步';
      snap.gradeColor = '#9CA3AF';
      snap.windowText = '轻触同步今夜预报';
      snap.moonText = moonPhaseName(ms.age) + ' ' + Math.round(ms.f * 100).toString() + '%';
      snap.bgIndex = resolveNightTheme(ymd, nextRes, 0).bgIndex;
    }
    return snap;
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
      'sunText': snap.sunText,
      'astroText': snap.astroText,
      'moonText': snap.moonText,
      'bgIndex': snap.bgIndex,
      'updatedClock': snap.updatedClock
    };
    return formBindingData.createFormBindingData(data);
  }

  /** 注册桌面卡片 formId（同步写盘） */
  static addFormIdSync(ctx: common.Context, formId: string): void {
    if (formId.length === 0) return;
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: WidgetStore.STORE });
      const ids: string[] = WidgetStore.readIdsFromPref(p);
      if (ids.indexOf(formId) < 0) {
        ids.push(formId);
        p.putSync(WidgetStore.KEY_IDS, JSON.stringify(ids));
        p.flush().catch(() => {});
      }
    } catch (e) {
      console.warn('WidgetStore addFormIdSync failed');
    }
  }

  /** 移除已删除的桌面卡片 formId */
  static removeFormIdSync(ctx: common.Context, formId: string): void {
    if (formId.length === 0) return;
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: WidgetStore.STORE });
      const ids: string[] = WidgetStore.readIdsFromPref(p).filter((id: string) => id !== formId);
      p.putSync(WidgetStore.KEY_IDS, JSON.stringify(ids));
      p.flush().catch(() => {});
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

  /** 主 App 更新今夜数据后，保存快照并推送给所有已添加到桌面的卡片 */
  static async syncFromApp(ctx: common.Context, snap: WidgetSnapshot): Promise<void> {
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: WidgetStore.STORE });
      p.putSync(WidgetStore.KEY_SNAP, JSON.stringify(snap));
      await p.flush();
      const ids: string[] = WidgetStore.readIdsFromPref(p);
      if (ids.length === 0) return;
      const binding: formBindingData.FormBindingData = WidgetStore.toBindingData(snap);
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
