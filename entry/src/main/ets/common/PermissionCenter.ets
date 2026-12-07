import { abilityAccessCtrl, bundleManager, common, PermissionRequestResult, Permissions, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

/** 应用权限状态快照 */
export class PermissionSnapshot {
  coarseLocation: boolean = false;
  fineLocation: boolean = false;
  calendarRead: boolean = false;
  calendarWrite: boolean = false;
  internet: boolean = true;
  networkInfo: boolean = true;

  get locationGranted(): boolean {
    return this.coarseLocation;
  }

  get locationPrecise(): boolean {
    return this.coarseLocation && this.fineLocation;
  }

  get calendarGranted(): boolean {
    return this.calendarRead && this.calendarWrite;
  }

  get grantedSensitiveCount(): number {
    return (this.locationGranted ? 1 : 0) + (this.calendarGranted ? 1 : 0);
  }
}

/**
 * 统一权限检测与申请工具：
 *  1. 实时检查 location / calendar / network 等系统权限；
 *  2. 申请时先走 requestPermissionsFromUser，若用户此前已拒绝导致系统不再弹窗
 *     (dialogShownResults === false)，自动无缝拉起 requestPermissionOnSetting 二次授权弹框；
 *  3. 已授权或需要撤回/调整精确度时，一键跳转系统「设置 → 应用和元服务 → 今夜星」。
 */
export class PermissionCenter {
  static readonly LOC_PERMS: Array<Permissions> = [
    'ohos.permission.APPROXIMATELY_LOCATION',
    'ohos.permission.LOCATION'
  ];

  static readonly CAL_PERMS: Array<Permissions> = [
    'ohos.permission.READ_CALENDAR',
    'ohos.permission.WRITE_CALENDAR'
  ];

  /** 同步检测单项权限是否已授予 */
  private static isGranted(at: abilityAccessCtrl.AtManager, tokenId: number, perm: Permissions): boolean {
    try {
      return at.checkAccessTokenSync(tokenId, perm) === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (e) {
      return false;
    }
  }

  /** 读取当前全部声明权限的实时状态 */
  static checkAll(): PermissionSnapshot {
    const snap: PermissionSnapshot = new PermissionSnapshot();
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const tokenId: number = info.appInfo.accessTokenId;
      const at: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      snap.coarseLocation = PermissionCenter.isGranted(at, tokenId, 'ohos.permission.APPROXIMATELY_LOCATION');
      snap.fineLocation = PermissionCenter.isGranted(at, tokenId, 'ohos.permission.LOCATION');
      snap.calendarRead = PermissionCenter.isGranted(at, tokenId, 'ohos.permission.READ_CALENDAR');
      snap.calendarWrite = PermissionCenter.isGranted(at, tokenId, 'ohos.permission.WRITE_CALENDAR');
      snap.internet = PermissionCenter.isGranted(at, tokenId, 'ohos.permission.INTERNET');
      snap.networkInfo = PermissionCenter.isGranted(at, tokenId, 'ohos.permission.GET_NETWORK_INFO');
    } catch (e) {
      console.warn('PermissionCenter.checkAll failed');
    }
    return snap;
  }

  /** 智能申请一组同权限组权限（首次弹窗 → 二次设置弹框 → 兜底跳转系统设置页） */
  private static async requestGroup(
    ctx: common.UIAbilityContext,
    perms: Array<Permissions>
  ): Promise<PermissionSnapshot> {
    try {
      const at: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const res: PermissionRequestResult = await at.requestPermissionsFromUser(ctx, perms);
      const results: Array<number> = res.authResults ?? [];
      const shown: Array<boolean> | undefined = res.dialogShownResults;

      // 筛出仍未授权且本次系统未再弹窗的权限（说明用户此前已拒绝，需走二次设置弹框）
      const needSettingPerms: Array<Permissions> = [];
      for (let i: number = 0; i < perms.length; i++) {
        const granted: boolean = i < results.length && results[i] === 0;
        const dialogShown: boolean = shown !== undefined && i < shown.length ? shown[i] : true;
        if (!granted && !dialogShown) {
          needSettingPerms.push(perms[i]);
        }
      }

      if (needSettingPerms.length > 0) {
        try {
          await at.requestPermissionOnSetting(ctx, needSettingPerms);
        } catch (err) {
          const be: BusinessError = err as BusinessError;
          // 12100011 表示列表内权限均已授权，无需跳转
          if (be.code !== 12100011) {
            console.warn('requestPermissionOnSetting fallback code=' + be.code);
            await PermissionCenter.openSystemAppSettings(ctx);
          }
        }
      }
    } catch (e) {
      const be: BusinessError = e as BusinessError;
      console.warn('PermissionCenter.requestGroup error code=' + (be.code ?? -1));
      await PermissionCenter.openSystemAppSettings(ctx);
    }
    return PermissionCenter.checkAll();
  }

  /** 请求位置权限（支持未授权申请、模糊位置升级精准位置） */
  static async requestLocation(ctx: common.UIAbilityContext): Promise<PermissionSnapshot> {
    const before: PermissionSnapshot = PermissionCenter.checkAll();
    if (before.locationPrecise) {
      await PermissionCenter.openSystemAppSettings(ctx);
      return PermissionCenter.checkAll();
    }
    return await PermissionCenter.requestGroup(ctx, PermissionCenter.LOC_PERMS);
  }

  /** 请求日历读写权限 */
  static async requestCalendar(ctx: common.UIAbilityContext): Promise<PermissionSnapshot> {
    const before: PermissionSnapshot = PermissionCenter.checkAll();
    if (before.calendarGranted) {
      await PermissionCenter.openSystemAppSettings(ctx);
      return PermissionCenter.checkAll();
    }
    return await PermissionCenter.requestGroup(ctx, PermissionCenter.CAL_PERMS);
  }

  /** 跳转系统「设置 → 应用和元服务 → 今夜星」权限管理页 */
  static async openSystemAppSettings(ctx: common.UIAbilityContext): Promise<boolean> {
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      const want: Want = {
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'application_info_entry',
        parameters: {
          pushParams: info.name
        }
      };
      await ctx.startAbility(want);
      return true;
    } catch (e) {
      console.warn('openSystemAppSettings primary failed, trying fallback');
      try {
        const fallbackWant: Want = {
          bundleName: 'com.huawei.hmos.settings',
          abilityName: 'com.huawei.hmos.settings.MainAbility'
        };
        await ctx.startAbility(fallbackWant);
        return true;
      } catch (e2) {
        console.warn('openSystemAppSettings fallback failed');
        return false;
      }
    }
  }
}
