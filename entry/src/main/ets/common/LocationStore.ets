import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/** 持久化保存的用户观星地点选择（区分自动定位与手动选点） */
export interface SavedLocation {
  /** 'auto' = 启动自动跟随 GPS；'manual' = 固定保留用户手动选定的地点 */
  mode: string;
  name: string;
  lat: number;
  lon: number;
  bortle: number;
  /** >=0 表示内置 CITIES[i]，-1 表示自定义经纬度 */
  cityIndex: number;
  source: string;
}

export class LocationStore {
  private static readonly STORE: string = 'location_pref';
  private static readonly KEY: string = 'saved_loc_v1';

  /** 同步读取上次保存的地点（供 aboutToAppear 第 0 帧直出，避免先闪成都再跳走） */
  static readSync(ctx: common.Context): SavedLocation | null {
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: LocationStore.STORE });
      const raw: string = p.getSync(LocationStore.KEY, '') as string;
      if (raw.length === 0) return null;
      const loc: SavedLocation = JSON.parse(raw) as SavedLocation;
      if (typeof loc.lat !== 'number' || typeof loc.lon !== 'number'
        || isNaN(loc.lat) || isNaN(loc.lon)) {
        return null;
      }
      return loc;
    } catch (e) {
      return null;
    }
  }

  /** 保存当前选点与定位模式 */
  static saveSync(ctx: common.Context, loc: SavedLocation): void {
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: LocationStore.STORE });
      p.putSync(LocationStore.KEY, JSON.stringify(loc));
      p.flush().catch(() => {});
    } catch (e) {
      console.warn('LocationStore saveSync failed');
    }
  }
}
