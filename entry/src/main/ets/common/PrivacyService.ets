import { common, Want } from '@kit.AbilityKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { Logger } from './Logger';

/** 华为应用市场标准化隐私托管服务状态快照 */
export class PrivacyStatus {
  /** 是否已接入华为标准化隐私声明托管服务 */
  hosted: boolean = false;
  /** 当前全部托管协议是否均已签署同意 */
  agreed: boolean = false;
  /** 协议版本已更新，需要重新签署 */
  requireResign: boolean = false;
  /** 华为官方托管隐私声明 URL */
  statementUrl: string = '';
  /** 用户协议 URL（如有） */
  userAgreementUrl: string = '';
  /** 当前隐私声明版本号 */
  versionCode: number = 0;
  /** 最近一次签署时间戳（ms，未签署为 0） */
  signingTimestamp: number = 0;
  /** 查询错误码（0 表示正常；1006700003 表示未接入隐私托管服务） */
  errorCode: number = 0;
}

/**
 * 华为官方隐私管理服务（@kit.AppGalleryKit / privacyManager）统一封装：
 *  - 查询标准化隐私声明托管链接（getAppPrivacyMgmtInfo）
 *  - 查询当前签署状态与版本匹配（getAppPrivacyResult）
 *  - 主动拉起官方标准化隐私弹框（requestAppPrivacyConsent）
 *  - 撤回隐私同意记录（disableService）
 *  - 订阅隐私签署状态公共事件（usual.event.PRIVACY_STATE_CHANGED）
 */
export class PrivacyService {
  private static readonly EVENT_PRIVACY_CHANGED: string = 'usual.event.PRIVACY_STATE_CHANGED';
  private static readonly CACHE_TTL_MS: number = 2500;

  private static cachedStatus: PrivacyStatus | null = null;
  private static cachedUntilMs: number = 0;
  private static pendingConsent: Promise<PrivacyStatus> | null = null;
  private static subscriber: commonEventManager.CommonEventSubscriber | null = null;

  /** 清除短时缓存（在签署/撤回/回前台后调用） */
  static invalidateCache(): void {
    PrivacyService.cachedStatus = null;
    PrivacyService.cachedUntilMs = 0;
  }

  /**
   * 查询当前官方隐私托管配置与用户签署状态。
   * 注意：底层 IPC 耗时数十毫秒，切勿在高频动画/滚动路径调用；默认自带 2.5s 短缓存。
   */
  static queryStatus(forceRefresh: boolean = false): PrivacyStatus {
    const now: number = Date.now();
    if (!forceRefresh && PrivacyService.cachedStatus !== null && now < PrivacyService.cachedUntilMs) {
      return PrivacyService.cachedStatus;
    }

    const st: PrivacyStatus = new PrivacyStatus();
    try {
      const mgmt: privacyManager.AppPrivacyMgmtInfo = privacyManager.getAppPrivacyMgmtInfo();
      const links: Array<privacyManager.AppPrivacyLink> = mgmt.privacyInfo ?? [];

      let statementLink: privacyManager.AppPrivacyLink | null = null;
      for (let i: number = 0; i < links.length; i++) {
        const link: privacyManager.AppPrivacyLink = links[i];
        if (link.type === privacyManager.AppPrivacyLinkType.PRIVACY_STATEMENT_LINK) {
          statementLink = link;
          st.statementUrl = link.url ?? '';
          st.versionCode = link.versionCode ?? 0;
        } else if (link.type === privacyManager.AppPrivacyLinkType.USER_AGREEMENT_LINK) {
          st.userAgreementUrl = link.url ?? '';
        }
      }

      if (mgmt.type !== privacyManager.AppPrivacyMgmtType.FULL_MODE || statementLink === null) {
        st.hosted = false;
        st.agreed = false;
        st.errorCode = 1006700003;
      } else {
        st.hosted = true;
        const results: Array<privacyManager.AppPrivacyResult> = privacyManager.getAppPrivacyResult();
        st.agreed = PrivacyService.allLinksAgreed(links, results);
        st.requireResign = PrivacyService.hasRequireResign(results);
        st.signingTimestamp = PrivacyService.extractSigningTime(results);
      }
    } catch (e) {
      const be: BusinessError = e as BusinessError;
      const code: number = typeof be.code === 'number' ? be.code : -1;
      st.hosted = false;
      st.agreed = false;
      st.errorCode = code;
      Logger.info('PrivacyService.queryStatus unavailable code=' + code.toString());
    }

    PrivacyService.cachedStatus = st;
    PrivacyService.cachedUntilMs = now + PrivacyService.CACHE_TTL_MS;
    return st;
  }

  /**
   * 隐私门禁判定：
   *  - 已接入官方隐私托管时，必须用户已同意全部当前版本协议（st.agreed === true）才放行联网与传感器；
   *  - 未接入托管环境（例如模拟器不支持 AppGallery PrivacyManager）时不死锁离线/调试预览。
   */
  static isAllowed(status?: PrivacyStatus): boolean {
    const st: PrivacyStatus = status !== undefined ? status : PrivacyService.queryStatus(false);
    if (!st.hosted) return true;
    return st.agreed;
  }

  /** 主动拉起华为官方标准化隐私弹框请求用户同意（用于协议升级重签或用户点击重新同意） */
  static requestConsent(ctx: common.UIAbilityContext): Promise<PrivacyStatus> {
    if (PrivacyService.pendingConsent !== null) {
      return PrivacyService.pendingConsent;
    }
    const task: Promise<PrivacyStatus> = PrivacyService.doRequestConsent(ctx).finally(() => {
      PrivacyService.pendingConsent = null;
    });
    PrivacyService.pendingConsent = task;
    return task;
  }

  private static async doRequestConsent(ctx: common.UIAbilityContext): Promise<PrivacyStatus> {
    PrivacyService.invalidateCache();
    try {
      await privacyManager.requestAppPrivacyConsent(ctx);
    } catch (e) {
      const be: BusinessError = e as BusinessError;
      Logger.error('PrivacyService.requestConsent failed code=' + (be.code ?? -1).toString());
    }
    return PrivacyService.queryStatus(true);
  }

  /** 撤回官方隐私同意记录（下次打开应用将重新弹出华为标准化隐私弹框） */
  static revokeConsent(): boolean {
    try {
      privacyManager.disableService();
      PrivacyService.invalidateCache();
      Logger.info('PrivacyService.disableService succeeded');
      return true;
    } catch (e) {
      const be: BusinessError = e as BusinessError;
      Logger.error('PrivacyService.disableService failed code=' + (be.code ?? -1).toString());
      return false;
    }
  }

  /** 订阅华为应用市场隐私弹框签署结果公共事件 */
  static subscribeStateChange(ctx: common.UIAbilityContext, onStateChanged: (agreed: boolean) => void): void {
    PrivacyService.unsubscribeStateChange();
    let appCloneIndex: number = 0;
    try {
      appCloneIndex = ctx.getApplicationContext().getCurrentAppCloneIndex();
    } catch (e) {
      appCloneIndex = 0;
    }
    const info: commonEventManager.CommonEventSubscribeInfo = {
      events: [PrivacyService.EVENT_PRIVACY_CHANGED]
    };
    commonEventManager.createSubscriber(info).then((sub: commonEventManager.CommonEventSubscriber) => {
      PrivacyService.subscriber = sub;
      try {
        commonEventManager.subscribe(sub, (err: BusinessError, data: commonEventManager.CommonEventData) => {
          if (err) {
            Logger.error('PrivacyService subscribe err code=' + err.code.toString());
            return;
          }
          try {
            const raw: string = data !== undefined && data.data !== undefined ? data.data : '{}';
            const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
            const resultType: number = Number(parsed['resultType'] ?? -1);
            const evAppIndex: number = parsed['appIndex'] !== undefined ? Number(parsed['appIndex']) : 0;
            if (evAppIndex !== appCloneIndex) return;
            PrivacyService.invalidateCache();
            onStateChanged(resultType === 1);
          } catch (pe) {
            Logger.error('PrivacyService parse event failed');
          }
        });
      } catch (se) {
        Logger.error('PrivacyService subscribe call failed');
      }
    }).catch((ce: BusinessError) => {
      Logger.error('PrivacyService createSubscriber failed code=' + (ce.code ?? -1).toString());
    });
  }

  /** 退订隐私状态公共事件 */
  static unsubscribeStateChange(): void {
    if (PrivacyService.subscriber === null) return;
    const sub: commonEventManager.CommonEventSubscriber = PrivacyService.subscriber;
    PrivacyService.subscriber = null;
    try {
      commonEventManager.unsubscribe(sub, () => {});
    } catch (e) {
      // ignore
    }
  }

  /** 使用系统浏览器打开官方托管隐私声明链接 */
  static openPrivacyUrl(ctx: common.UIAbilityContext, url: string): boolean {
    if (url.length === 0) return false;
    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url
      };
      ctx.startAbility(want).catch((e: BusinessError) => {
        Logger.error('openPrivacyUrl failed code=' + e.code.toString());
      });
      return true;
    } catch (e) {
      Logger.error('openPrivacyUrl error');
      return false;
    }
  }

  private static allLinksAgreed(
    links: Array<privacyManager.AppPrivacyLink>,
    results: Array<privacyManager.AppPrivacyResult>
  ): boolean {
    if (links.length === 0) return false;
    for (let i: number = 0; i < links.length; i++) {
      const link: privacyManager.AppPrivacyLink = links[i];
      let targetType: privacyManager.AppPrivacyType;
      if (link.type === privacyManager.AppPrivacyLinkType.PRIVACY_STATEMENT_LINK) {
        targetType = privacyManager.AppPrivacyType.PRIVACY_AGREEMENT;
      } else if (link.type === privacyManager.AppPrivacyLinkType.USER_AGREEMENT_LINK) {
        targetType = privacyManager.AppPrivacyType.USER_AGREEMENT;
      } else {
        return false;
      }
      let matched: boolean = false;
      for (let j: number = 0; j < results.length; j++) {
        const r: privacyManager.AppPrivacyResult = results[j];
        if (r.type === targetType && r.id === link.id && r.versionCode === link.versionCode) {
          if (r.result !== privacyManager.AppPrivacyResultType.FULL_MODE_AGREED) {
            return false;
          }
          matched = true;
        }
      }
      if (!matched) return false;
    }
    return true;
  }

  private static hasRequireResign(results: Array<privacyManager.AppPrivacyResult>): boolean {
    for (let i: number = 0; i < results.length; i++) {
      if (results[i].result === privacyManager.AppPrivacyResultType.REQUIRE_RESIGNING_VERSION_UPDATE) {
        return true;
      }
    }
    return false;
  }

  private static extractSigningTime(results: Array<privacyManager.AppPrivacyResult>): number {
    let latest: number = 0;
    for (let i: number = 0; i < results.length; i++) {
      const ts: number | undefined = results[i].signingTimestamp;
      if (ts !== undefined && ts > latest) {
        latest = ts;
      }
    }
    return latest;
  }
}
