import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/** 收藏的观星地点 */
export class FavoritePlace {
  id: string = '';
  name: string = '';
  lat: number = 0;
  lon: number = 0;
  bortle: number = 5;
  addedAt: number = 0;
}

interface RawFavorite {
  id?: string;
  name?: string;
  lat?: number;
  lon?: number;
  bortle?: number;
  addedAt?: number;
}

/**
 * 地点收藏持久化存储（ArkData Preferences）：
 *  - 支持收藏任意定位点 / 地图图钉点 / 搜索地点 / 暗夜区；
 *  - 2 km 内自动去重，最多保留 20 个常用观星点。
 */
export class FavoriteStore {
  private static readonly STORE_NAME: string = 'nightwindow_favorites';
  private static readonly KEY: string = 'places_v1';
  private static readonly MAX_ITEMS: number = 20;

  static async load(ctx: common.Context): Promise<FavoritePlace[]> {
    try {
      const p: preferences.Preferences = await preferences.getPreferences(ctx, FavoriteStore.STORE_NAME);
      const raw: string = p.getSync(FavoriteStore.KEY, '[]') as string;
      const arr: RawFavorite[] = JSON.parse(raw) as RawFavorite[];
      const out: FavoritePlace[] = [];
      for (const item of arr) {
        if (item.name === undefined || item.lat === undefined || item.lon === undefined) continue;
        const fp: FavoritePlace = new FavoritePlace();
        fp.id = item.id !== undefined ? item.id : (item.lat.toFixed(3) + '_' + item.lon.toFixed(3));
        fp.name = item.name;
        fp.lat = item.lat;
        fp.lon = item.lon;
        fp.bortle = item.bortle !== undefined ? item.bortle : 5;
        fp.addedAt = item.addedAt !== undefined ? item.addedAt : 0;
        out.push(fp);
      }
      return out;
    } catch (e) {
      return [];
    }
  }

  static async save(ctx: common.Context, list: FavoritePlace[]): Promise<void> {
    try {
      const p: preferences.Preferences = await preferences.getPreferences(ctx, FavoriteStore.STORE_NAME);
      p.putSync(FavoriteStore.KEY, JSON.stringify(list));
      await p.flush();
    } catch (e) {
      console.warn('FavoriteStore save failed');
    }
  }

  /** 判断某坐标是否已在收藏夹中（约 2 km 内视为同一地点） */
  static findIndex(list: FavoritePlace[], lat: number, lon: number): number {
    for (let i: number = 0; i < list.length; i++) {
      if (Math.abs(list[i].lat - lat) < 0.02 && Math.abs(list[i].lon - lon) < 0.02) {
        return i;
      }
    }
    return -1;
  }

  static isSaved(list: FavoritePlace[], lat: number, lon: number): boolean {
    return FavoriteStore.findIndex(list, lat, lon) >= 0;
  }

  /** 切换收藏状态：已收藏则取消，未收藏则置顶加入并持久化 */
  static async toggle(ctx: common.Context, list: FavoritePlace[],
    name: string, lat: number, lon: number, bortle: number): Promise<FavoritePlace[]> {
    const next: FavoritePlace[] = [];
    const idx: number = FavoriteStore.findIndex(list, lat, lon);
    if (idx >= 0) {
      for (let i: number = 0; i < list.length; i++) {
        if (i !== idx) next.push(list[i]);
      }
    } else {
      const fp: FavoritePlace = new FavoritePlace();
      fp.id = lat.toFixed(4) + '_' + lon.toFixed(4) + '_' + Date.now().toString();
      fp.name = name;
      fp.lat = lat;
      fp.lon = lon;
      fp.bortle = bortle;
      fp.addedAt = Date.now();
      next.push(fp);
      for (let i: number = 0; i < list.length && next.length < FavoriteStore.MAX_ITEMS; i++) {
        next.push(list[i]);
      }
    }
    await FavoriteStore.save(ctx, next);
    return next;
  }

  static async removeById(ctx: common.Context, list: FavoritePlace[], id: string): Promise<FavoritePlace[]> {
    const next: FavoritePlace[] = [];
    for (const item of list) {
      if (item.id !== id) next.push(item);
    }
    await FavoriteStore.save(ctx, next);
    return next;
  }
}
