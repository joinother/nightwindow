import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { errorManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { sensor } from '@kit.SensorServiceKit';
import { Logger } from '../common/Logger';
import { I18n } from '../common/I18n';
import { WidgetStore } from '../common/WidgetStore';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 记录 JS 崩溃，便于从 hilog 里直接看到原因
    try {
      const observer: errorManager.ErrorObserver = {
        onUnhandledException: (errMsg: string) => {
          console.error('NIGHTWINDOW JS ERROR: ' + errMsg);
        },
        onException: (errObject: Error) => {
          console.error('NIGHTWINDOW JS EXCEPTION: ' + errObject.message
            + ' | ' + (errObject.stack ?? ''));
        }
      };
      errorManager.on('error', observer);
    } catch (e) {
      console.warn('errorManager hook failed');
    }
    Logger.info('EntryAbility onCreate fontSizeScale='
      + String(this.context.config?.fontSizeScale ?? 1)
      + ' fontWeightScale=' + String(this.context.config?.fontWeightScale ?? 1));
    I18n.init(this.context);
    AppStorage.setOrCreate('sysLangEpoch', 0);
    AppStorage.setOrCreate('appInForeground', true);
    try {
      this.context.getApplicationContext()
        .setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } catch (e) {
      Logger.error('setColorMode failed');
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        Logger.error('loadContent failed: ' + JSON.stringify(err));
        return;
      }
      this.applyImmersive(windowStage);
    });
  }

  /** 沉浸式：内容延伸到状态栏/导航栏下方，状态栏图标转浅色 */
  private applyImmersive(windowStage: window.WindowStage): void {
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      win.setWindowLayoutFullScreen(true).then(() => {
        Logger.info('full screen ok');
      }).catch((e: BusinessError) => {
        Logger.error('setWindowLayoutFullScreen failed: ' + e.message);
      });

      // 平板窗口场景下系统不会采用应用的状态栏配色，直接隐藏，由页面自绘时间
      win.setWindowSystemBarEnable(['navigation']).then(() => {
        Logger.info('system bar: navigation kept');
      }).catch((e: BusinessError) => {
        Logger.error('setWindowSystemBarEnable failed: ' + e.message);
      });
    } catch (e) {
      Logger.error('applyImmersive failed: ' + JSON.stringify(e));
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    Logger.info('EntryAbility onConfigurationUpdate fontSizeScale='
      + String(newConfig.fontSizeScale ?? 1)
      + ' fontWeightScale=' + String(newConfig.fontWeightScale ?? 1));
    const langTag: string = newConfig.language !== undefined ? newConfig.language : '';
    I18n.syncFromSystemTag(langTag);
    const prev: number = AppStorage.get<number>('sysLangEpoch') ?? 0;
    AppStorage.setOrCreate('sysLangEpoch', prev + 1);
    WidgetStore.repushInCurrentLang(this.context);
  }

  onForeground(): void {
    AppStorage.setOrCreate('appInForeground', true);
    this.context.eventHub.emit('nw_foreground');
    Logger.info('EntryAbility onForeground');
  }

  onBackground(): void {
    AppStorage.setOrCreate('appInForeground', false);
    this.context.eventHub.emit('nw_background');
    // 华为功耗标准兜底：无长时任务的应用退后台必须立即释放重力传感器，杜绝后台占用
    try {
      sensor.off(sensor.SensorId.GRAVITY);
    } catch (e) {
      // 未注册或已释放时忽略
    }
    Logger.info('EntryAbility onBackground (gravity sensor released)');
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    Logger.info('EntryAbility onNewWant');
  }

  onDestroy(): void {
    Logger.info('EntryAbility onDestroy');
  }
}
