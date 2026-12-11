import { TonightViewModel, DayScore, CITIES } from '../viewmodel/TonightViewModel';
import { ScoreResult, City, DayData, HourlyWeather } from '../core/data/Models';
import { DarkHint, resolveDarkHintName, buildClearSpotHint, shortenAdminName } from '../core/data/DarkSites';
import { FeedbackStats, FeedbackStore, NightSlotInfo } from '../common/FeedbackStore';
import { FavoritePlace, FavoriteStore } from '../common/FavoriteStore';
import { WindowReminder, ReminderOutcome } from '../common/WindowReminder';
import { WidgetSnapshot, WidgetStore } from '../common/WidgetStore';
import { LocationStore, SavedLocation } from '../common/LocationStore';
import { I18n, LangCode, LangOption, LangPref, SUPPORTED_LANGS } from '../common/I18n';
import { getCloudBias, setCloudBias } from '../core/score/Score';
import { FeedbackUploader } from '../common/FeedbackUploader';
import { RegionalBiasStore } from '../common/RegionalBiasStore';
import { WeatherRepo } from '../core/weather/WeatherRepo';
import { CrowdNowcast, WeatherBundle } from '../core/weather/WeatherTypes';
import { GridPoint, IndexGrid } from '../core/map/IndexGrid';
import { HeatmapBitmap } from '../core/map/HeatmapBitmap';
import { ViirsBortle } from '../core/map/ViirsBortle';
import { PlaceCandidate, PlaceSearch } from '../core/map/PlaceSearch';
import { MapNavigation, PlannedRoute, NaviAppOption } from '../core/map/MapNavigation';
import { ApiGridPoint, ApiSource, NearbyClearSpot } from '../core/weather/ApiSource';
import { Logger } from '../common/Logger';
import { PermissionCenter, PermissionSnapshot } from '../common/PermissionCenter';
import { PrivacyService, PrivacyStatus } from '../common/PrivacyService';
import { ScoreGauge } from '../view/ScoreGauge';
import { AnimatedScoreText, SmoothFadeText, HeroChip } from '../view/AnimatedScoreText';
import { NightCloudChart } from '../view/NightCloudChart';
import { MoonPhaseView } from '../view/MoonPhaseView';
import { PrivacyCenterView } from '../view/PrivacyCenterView';
import { common, Want, bundleManager } from '@kit.AbilityKit';
import { display, window, curves } from '@kit.ArkUI';
import { sensor } from '@kit.SensorServiceKit';
import { MapComponent, mapCommon, map } from '@kit.MapKit';
import { image } from '@kit.ImageKit';
import { BusinessError, Callback } from '@kit.BasicServicesKit';
import { wgs84ToGcj02, gcj02ToWgs84, LatLon, distanceKm } from '../core/geo/Coord';
import { deviceTzOffsetMin, formatClockAt, formatUtcTag } from '../core/astro/TzUtil';
import { geoLocationManager } from '@kit.LocationKit';
import { abilityAccessCtrl, Permissions } from '@kit.AbilityKit';

/**
 * 首屏：极简全屏海报 + 一镜到底纵滑「未来七天」+ 居中弹出花瓣地图 + 右下角 i 统一收口。
 */
@Entry
@ComponentV2
struct Index {
  // —— 弹层与地图状态（V2：@Local）——
  @Local showSheet: boolean = false;
  @Local sheetPage: string = 'main'; // 'main' | 'permissions' | 'privacy'
  @Local permSnap: PermissionSnapshot = new PermissionSnapshot();
  @Local privacyStatus: PrivacyStatus = new PrivacyStatus();
  @Local permEpoch: number = 0;
  @Local showMap: boolean = false;
  private privacyServicesStarted: boolean = false;
  @Local langEpoch: number = 0;
  @Local curLang: LangCode = 'zh-Hans';
  @Local curLangPref: LangPref = 'auto';
  @Local showLangPicker: boolean = false;
  @Local shareStats: boolean = true;
  @Local fbTodayVal: number = -1;
  @Local fbCount: number = 0;
  @Local fbBias: number = 0;
  @Local fbInNight: boolean = false;
  @Local fbSlotLabel: string = '';
  @Local gridLoading: boolean = false;
  @Local gridHint: string = '';
  @Local mapError: string = '';
  @Local pinDragging: boolean = false;
  @Local searchText: string = '';
  @Local searching: boolean = false;
  @Local searchResults: PlaceCandidate[] = [];

  // —— 收藏地点 & 端内路线规划 & 外部导航拉起 ——
  @Local favorites: FavoritePlace[] = [];
  @Local routeInfo: string = '';
  @Local routePlanning: boolean = false;
  @Local routeError: string = '';
  @Local showNaviPicker: boolean = false;
  @Local naviApps: NaviAppOption[] = [];
  @Local naviDestName: string = '';
  // —— 弹层显式入场/退场动画进度（0=收起 1=展开，彻底保证 MapComponent 与弹层都有顺滑退下动画）——
  @Local mapModalAnim: number = 0;
  @Local naviPickerAnim: number = 0;
  private mapClosing: boolean = false;
  private naviClosing: boolean = false;
  private naviDestLat: number = 0;
  private naviDestLon: number = 0;
  private gpsLat: number = 0;
  private gpsLon: number = 0;
  private routePolyline: map.MapPolyline | null = null;
  private routeEndMarker: map.Marker | null = null;
  private routeEndPinPm: image.PixelMap | null = null;
  private routeSeq: number = 0;
  private darkResolveSeq: number = 0;
  private pendingRouteDest: DarkHint | null = null;

  // —— 滚动与视口（离散宽度档位，避免桌面端拖窗逐像素触发整树重绘）——
  @Local widthTier: number = 4; // 0:<330 | 1:330..419 | 2:420..579 | 3:580..639 | 4:>=640
  private lastViewportH: number = 0;
  private resizeInsetsTimer: number = -1;
  private darkWxVerifiedKey: string = '';
  @Local scrollProgress: number = 0; // 0 = 停在首屏海报，1 = 已滚入七天预报
  private scroller: Scroller = new Scroller();
  private sheetScroller: Scroller = new Scroller();

  // —— 下拉刷新 ——
  @Local refreshing: boolean = false;
  @Local refreshPrompt: ResourceStr = '下拉刷新';
  @Local refreshHint: string = '';
  private refreshBusy: boolean = false;
  private hintTimer: number = -1;

  // —— 定位 ——
  private userLat: number = 0;
  private userLon: number = 0;
  @Local locMode: string = 'auto'; // 'auto' = 启动自动跟随 GPS；'manual' = 重启保留用户手动所选地点
  @Local locating: boolean = false;
  @Local locHint: string = '';
  @Local locAccuracy: number = -1;
  @Local locSource: string = '';

  // —— 挖孔屏安全区 ——
  @Local insetTop: number = 0;
  @Local insetBottom: number = 0;
  @Local insetLeft: number = 0;
  @Local insetRight: number = 0;

  // —— 重力视差 & A/B 双槽交叉淡入背景 ——
  @Local tiltX: number = 0;
  @Local tiltY: number = 0;
  @Local bgIndex: number = 0;
  @Local bgLayerA: number = 0;
  @Local bgLayerB: number = 0;
  @Local bgLayerBOpacity: number = 0;
  @Local bgLayerBMounted: boolean = false;
  private activeBgLayer: number = 0;
  private waitingBgLayer: number = -1;
  private bgSwapToken: number = 0;
  private bgSwapTimer: number = -1;

  /** 与 AstroTheme.BgSlot 严格同序的版权归属 */
  private bgCredit: string[] = [
    'ESA/Hubble & NASA · Pillars of Creation · CC BY 4.0',
    'ESA/Hubble & NASA · Bubble Nebula · CC BY 4.0',
    'ESA/Hubble & NASA · Sombrero Galaxy · CC BY 4.0',
    'NASA · Moonrise over Kennedy Space Center · Public Domain',
    'ESA/Hubble & NASA · NGC 2014 & NGC 2020 · CC BY 4.0',
    'ESA/Hubble & NASA · Whirlpool Galaxy M51 · CC BY 4.0',
    'ESA/Hubble & NASA · AG Carinae · CC BY 4.0',
    'ESO / S. Brunier · Milky Way Core · CC BY 4.0',
    'ESA/Hubble & NASA · Lagoon Nebula · CC BY 4.0',
    'ESA/Hubble & NASA · Jupiter & Europa · CC BY 4.0',
    'ESA/Hubble & NASA · Einstein Ring · CC BY 4.0',
    'NASA · City Lights from ISS · Public Domain'
  ];
  private bgList: Resource[] = [
    $r('app.media.bg_pillars'),
    $r('app.media.bg_heic1608a'),
    $r('app.media.bg_opo0328a'),
    $r('app.media.bg_nasa_moonrise'),
    $r('app.media.bg_heic2007a'),
    $r('app.media.bg_heic0506a'),
    $r('app.media.bg_heic2105a'),
    $r('app.media.bg_eso_milkyway'),
    $r('app.media.bg_heic1808a'),
    $r('app.media.bg_heic2017a'),
    $r('app.media.bg_potw2050a'),
    $r('app.media.bg_nasa_city')
  ];

  @Local mapOptions: mapCommon.MapOptions = {
    position: { target: { latitude: 30.67, longitude: 104.06 }, zoom: 9 },
    dayNightMode: mapCommon.DayNightMode.NIGHT,
    myLocationControlsEnabled: true
  };

  @Local clock: string = '';

  // —— 业务状态住在 ViewModel 里 ——
  private vm: TonightViewModel = new TonightViewModel();
  private mapCtl: map.MapComponentController | null = null;
  private heatmapOverlays: map.ImageOverlay[] = [];
  private heatmapPixelMaps: image.PixelMap[] = [];
  private worldOverlayActive: boolean = false;
  private mapBoxW: number = 0;
  private overlaySwLat: number = 0;
  private overlayNeLat: number = 0;
  private overlaySwLon: number = 0;
  private overlayNeLon: number = 0;
  private cachedGridPts: GridPoint[] = [];
  private cachedGridN: number = 0;
  private cachedGridSwLat: number = 0;
  private cachedGridNeLat: number = 0;
  private cachedGridSwLon: number = 0;
  private cachedGridNeLon: number = 0;
  private cachedGridTs: number = 0;
  private cachedGridQuotaPaused: boolean = false;
  private winRef: window.Window | null = null;
  private insetsBound: boolean = false;
  private tiltBound: boolean = false;
  private tiltSamples: number = 0;
  private readonly onAbilityFgCb: () => void = () => { this.handleAppForeground(); };
  private readonly onAbilityBgCb: () => void = () => { this.handleAppBackground(); };
  private baseGX: number = 0;
  private baseGY: number = 0;
  private hasBase: boolean = false;
  private screenRot: number = 0;
  private lastSwipeMs: number = 0;
  private lastSampleLat: number = 0;
  private lastSampleLon: number = 0;
  private lastSampleZoom: number = -1;
  private lastSampleTs: number = 0;
  private lastAvgDark: number = 82;
  private sampleCount: number = 0;
  private gridSeq: number = 0;
  private locActionSeq: number = 0;
  private userDraggedMap: boolean = false;
  private lastSysLangEpoch: number = 0;
  private ignoreIdleUntil: number = 0;
  private searchSeq: number = 0;
  private searchTimer: number = -1;
  private weatherReqSeq: number = 0;
  private idleTimer: number = -1;
  private gridFetchTimer: number = -1;
  private pinWeatherTimer: number = -1;
  private pinWeatherPending: boolean = false;
  private minuteTimer: number = -1;
  private mapMoveStartCb: Callback<number> = () => {};
  private mapIdleCb: Callback<void> = () => {};
  private mapMyLocCb: Callback<void> = () => {};

  @Computed
  get result(): ScoreResult {
    return this.vm.result;
  }

  @Computed
  get weekRows(): DayScore[] {
    return this.vm.weekRows;
  }

  @Computed
  get darkHint(): DarkHint | null {
    return this.vm.darkHint;
  }

  @Computed
  get cityName2(): string {
    return this.vm.cityName;
  }

  private static tierOfWidth(w: number): number {
    if (w <= 0) return 4;
    if (w < 330) return 0;
    if (w < 420) return 1;
    if (w < 580) return 2;
    if (w < 640) return 3;
    return 4;
  }

  /** 窄屏/分屏/手机宽度（<420vp） */
  @Computed
  get isCompact(): boolean {
    return this.widthTier <= 1;
  }

  /** 平板悬浮小窗/极窄窗口（<330vp） */
  @Computed
  get isMini(): boolean {
    return this.widthTier === 0;
  }

  private tr(key: string): string {
    const _e: number = this.langEpoch;
    return I18n.tFor(this.curLang, key);
  }

  private trf(key: string, a0?: string, a1?: string, a2?: string): string {
    const _e: number = this.langEpoch;
    return I18n.tfFor(this.curLang, key, a0, a1, a2);
  }

  /** 即时切换应用与桌面卡片语言（零重启，同步全部界面、逆地理地名与桌面卡片） */
  private switchLanguage(pref: LangPref): void {
    const ctx: common.Context = getContext(this) as common.Context;
    const nextLang: LangCode = I18n.setPref(ctx, pref);
    this.curLang = nextLang;
    this.curLangPref = pref;
    this.langEpoch++;
    this.vm.langEpoch++;
    this.refreshPrompt = I18n.tFor(nextLang, 'pull_to_refresh');
    this.vm.refresh();
    this.syncDarkHintName();
    if (this.vm.cityIndex < 0 && (this.vm.city.lat !== 0 || this.vm.city.lon !== 0)) {
      this.reverseGeocodePlace(this.vm.city.lat, this.vm.city.lon);
    }
    this.syncThemeBg(false);
    // 无论当前停留在哪一晚，切语言后立即强制把新语言同步到所有桌面卡片
    if (this.vm.dayOffset !== 0) {
      WidgetStore.repushInCurrentLang(ctx);
    }
    this.showLangPicker = false;
  }

  /** 下拉刷新：先过限流，再强制绕缓存重取 */
  private async pullToRefresh(): Promise<void> {
    if (this.refreshBusy) return;
    this.refreshBusy = true;
    const ctx: common.Context = getContext(this) as common.Context;
    const gate: Record<string, number> = await WeatherRepo.canManualRefresh(ctx);
    if (gate['ok'] !== 1) {
      this.refreshing = false;
      this.refreshBusy = false;
      this.refreshPrompt = I18n.t('pull_to_refresh');
      this.showHint(gate['waitMin'] < 0
        ? I18n.t('refresh_limit_day')
        : I18n.tf('refresh_wait_min', gate['waitMin'].toString()));
      return;
    }
    this.refreshing = true;
    this.refreshHint = '';
    let ok: boolean = false;
    try {
      await this.loadAllWeather(true);
      ok = this.vm.weatherOk;
      if (ok) await WeatherRepo.markManualRefresh(ctx);
    } catch (e) {
      const err = e as Error;
      console.error('NightWindow refresh error: ' + err.message);
      ok = false;
    }
    this.refreshPrompt = ok
      ? (this.vm.weatherStale ? I18n.t('refresh_cached') : I18n.t('refresh_ok'))
      : (this.vm.weatherDegraded === 'quota' ? I18n.t('refresh_quota') : I18n.t('refresh_fail'));
    setTimeout(() => {
      this.refreshing = false;
      this.refreshBusy = false;
      this.refreshPrompt = I18n.t('pull_to_refresh');
    }, 900);
  }

  /** 顶部的短提示，带平滑浮现与淡出退场，2 秒后自动消失 */
  private showHint(text: string): void {
    console.info('NightWindow hint: ' + text);
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
      this.refreshHint = text;
    });
    if (this.hintTimer > 0) clearTimeout(this.hintTimer);
    this.hintTimer = setTimeout(() => {
      this.hintTimer = -1;
      this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseIn }, () => {
        this.refreshHint = '';
      });
    }, 2000);
  }

  /**
   * 统一拉取气象（168h 复用省流）：
   *  - 非强制刷新先用本地 <30m 缓存秒出；
   *  - 单次 /v1/week（168h）同时覆盖「今夜 + 未来七天」，避免并发打 24h + 168h 双倍扣配额；
   *  - 若 /v1/week 未含今夜或失败，再走 WeatherRepo.load（/v1/wx → 24h 本地缓存 → L3 离线天文）。
   */
  private async loadAllWeather(force: boolean): Promise<void> {
    if (!PrivacyService.isAllowed(this.privacyStatus)) return;
    const seq: number = ++this.weatherReqSeq;
    const lat: number = this.vm.city.lat;
    const lon: number = this.vm.city.lon;
    const ctx: common.Context = getContext(this) as common.Context;
    // 切换城市/区域时同步切到该区域 50 km 内近 30 天的独立云量偏差（绝不串用旧城市偏差），并即时对齐目的地时钟
    this.updateClock();
    this.applyLearnedBias();

    try {
      if (!force) {
        const fast: WeatherBundle | null = await WeatherRepo.readFresh(ctx, lat, lon);
        if (seq !== this.weatherReqSeq) return;
        if (fast !== null) {
          this.vm.applyWeather(fast);
          this.updateClock();
          this.syncFeedbackSlotState();
          this.syncThemeBg(true);
        }
      }

      // 断网时免等 HTTP 超时，立即走 L2 本地缓存或 L3 离线天文
      if (!WeatherRepo.isOnline()) {
        const off: WeatherBundle = await WeatherRepo.load(ctx, lat, lon, false);
        if (seq !== this.weatherReqSeq) return;
        this.vm.applyWeather(off);
        this.updateClock();
        this.syncFeedbackSlotState();
        this.syncThemeBg(true);
        Logger.info('weather(offline): ok=' + off.ok + ' stale=' + off.stale);
        return;
      }

      const days: DayData[] = await ApiSource.week(lat, lon, force);
      if (seq !== this.weatherReqSeq) return;
      if (days.length > 0) {
        this.vm.setWeek(days);
        this.updateClock();
        this.syncFeedbackSlotState();
        const todayStr: string = this.vm.todayKey();
        let tonight: DayData | null = null;
        for (const d of days) {
          if (d.date === todayStr) {
            tonight = d;
            break;
          }
        }
        // 凌晨 04:00–05:59 昨晚剩余槽位不足 3 小时时，/v1/week 已返回干净的下一晚预报，直接复用 days[0] 不再重复打 /v1/wx
        if (tonight === null) {
          tonight = days[0];
        }
        if (tonight !== null) {
          const b: WeatherBundle = await WeatherRepo.fromWeekTonight(
            ctx, lat, lon, tonight,
            ApiSource.lastWeekAgeSec, ApiSource.lastWeekStale, ApiSource.lastWeekDegraded,
            ApiSource.lastWeekCrowd);
          if (seq !== this.weatherReqSeq) return;
          this.vm.applyWeather(b);
          this.updateClock();
          this.syncFeedbackSlotState();
          this.syncThemeBg(true);
          if (!this.promoteNearbyBestFromServer()) {
            this.verifyDarkHintWeather(seq);
          }
          Logger.info('weather(168h): ok=true stale=' + b.stale + ' degraded=' + b.degraded);
          return;
        }
      }

      // 若 /v1/week 已明确触发频控或限额，不再重复打 /v1/wx，直接走本地缓存或 L3 离线天文
      if (ApiSource.lastWeekDegraded === 'rate_limited' || ApiSource.lastWeekDegraded === 'quota') {
        const cached: WeatherBundle | null = await WeatherRepo.readFresh(ctx, lat, lon);
        if (seq !== this.weatherReqSeq) return;
        if (cached !== null) {
          cached.stale = true;
          cached.degraded = ApiSource.lastWeekDegraded;
          this.vm.applyWeather(cached);
          this.updateClock();
          this.syncFeedbackSlotState();
          this.syncThemeBg(true);
          return;
        }
        const none: WeatherBundle = new WeatherBundle();
        none.ok = false;
        none.degraded = ApiSource.lastWeekDegraded;
        this.vm.applyWeather(none);
        this.updateClock();
        this.syncFeedbackSlotState();
        this.syncThemeBg(true);
        return;
      }

      // 兜底：/v1/week 失败或凌晨窗口不足时走 /v1/wx + 本地缓存 + L3 离线天文
      const b: WeatherBundle = await WeatherRepo.load(ctx, lat, lon, force);
      if (seq !== this.weatherReqSeq) return;
      this.vm.applyWeather(b);
      this.updateClock();
      this.syncFeedbackSlotState();
      this.syncThemeBg(true);
      this.verifyDarkHintWeather(seq);
      Logger.info('weather(wx): ok=' + b.ok + ' source=' + b.source
        + ' stale=' + b.stale + ' degraded=' + b.degraded);
    } catch (e) {
      console.warn('loadAllWeather failed');
    }
  }

  private async flushFeedback(): Promise<void> {
    if (!PrivacyService.isAllowed(this.privacyStatus)) return;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await FeedbackUploader.flush(ctx, this.vm.city.lat, this.vm.city.lon, '1.0.0');
    } catch (e) {
      console.warn('flushFeedback failed');
    }
  }

  private scheduleFeedbackUpload(): void {
    if (!PrivacyService.isAllowed(this.privacyStatus)) return;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      FeedbackUploader.scheduleFlush(ctx, this.vm.city.lat, this.vm.city.lon, '1.0.0', 4000);
    } catch (e) {
      console.warn('scheduleFeedbackUpload failed');
    }
  }

  private flushFeedbackPendingNow(): void {
    if (!PrivacyService.isAllowed(this.privacyStatus)) return;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      FeedbackUploader.flushPendingNow(ctx, this.vm.city.lat, this.vm.city.lon, '1.0.0').catch(() => {});
    } catch (e) {
      console.warn('flushFeedbackPendingNow failed');
    }
  }

  private async syncFeedbackSlotState(): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const slot: NightSlotInfo = FeedbackStore.currentNightSlot(
        this.vm.tzOffsetMin, this.vm.city.lat, this.vm.city.lon);
      this.fbInNight = slot.inNight;
      this.fbSlotLabel = slot.slotLabel;
      this.fbTodayVal = slot.inNight ? await FeedbackStore.get(ctx, slot.slotKey) : -1;
    } catch (e) {
      // ignore
    }
  }

  private async applyLearnedBias(): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const prevBias: number = getCloudBias();
      const st: FeedbackStats = await FeedbackStore.stats(ctx, this.vm.city.lat, this.vm.city.lon);
      const regBias: number = await RegionalBiasStore.biasAt(ctx, this.vm.city.lat, this.vm.city.lon);
      const effectiveBias: number = RegionalBiasStore.blendWithLocal(st.count, st.bias, regBias);
      this.fbCount = st.count;
      this.fbBias = effectiveBias;
      await this.syncFeedbackSlotState();
      setCloudBias(effectiveBias);
      if (effectiveBias !== prevBias) {
        this.vm.refresh();
        if (this.vm.dayOffset === 0) this.pushWidgetSnapshot();
        Logger.info('cloud bias updated: ' + effectiveBias.toFixed(1)
          + ' (localNights=' + st.count.toString() + ', reg=' + regBias.toString() + ')');
      }
    } catch (e) {
      console.warn('applyLearnedBias failed');
    }
  }

  /** 阶段 1：构造周边今夜实况速报文案（仅当 n >= 3 且与当前预报存在明显偏差或晴/阴反转时返回非空） */
  private crowdNowcastText(): string {
    if (this.vm.dayOffset !== 0 || this.vm.isAstroOnly) return '';
    const c: CrowdNowcast | null = this.vm.crowdNowcast;
    if (c === null || c.n < 3) return '';
    const slot: NightSlotInfo = FeedbackStore.currentNightSlot(
      this.vm.tzOffsetMin, this.vm.city.lat, this.vm.city.lon);
    let rawPred: number = Math.max(0, Math.min(100, Math.round(this.result.cloudPct - getCloudBias())));
    if (this.vm.currentHourly.length > slot.hourIdx) {
      rawPred = Math.max(0, Math.min(100, Math.round(this.vm.currentHourly[slot.hourIdx].cloud)));
    }
    const diff: number = c.obsCloud - rawPred;
    const reversed: boolean = (rawPred >= 55 && c.level <= 1) || (rawPred <= 30 && c.level >= 2);
    if (Math.abs(diff) < 20 && !reversed) {
      return '';
    }
    const levelLabel: string = I18n.tFor(this.curLang, 'fb_opt_' + c.level.toString());
    if (diff <= -15) {
      return I18n.tfFor(this.curLang, 'crowd_nowcast_better', c.n.toString(), levelLabel);
    }
    if (diff >= 15) {
      return I18n.tfFor(this.curLang, 'crowd_nowcast_worse', c.n.toString(), levelLabel);
    }
    return I18n.tfFor(this.curLang, 'crowd_nowcast_sync', c.n.toString(), levelLabel);
  }

  /** 记录当前夜间 2 小时时段的天空实况（0 无云透亮 / 1 少量薄云 / 2 多云遮挡 / 3 阴天无星），对齐当小时预报云量且同档去重 */
  private async recordTonightFeedback(val: number): Promise<void> {
    try {
      const slot: NightSlotInfo = FeedbackStore.currentNightSlot(
        this.vm.tzOffsetMin, this.vm.city.lat, this.vm.city.lon);
      this.fbInNight = slot.inNight;
      this.fbSlotLabel = slot.slotLabel;
      if (!slot.inNight) {
        this.showHint(I18n.tFor(this.curLang, 'fb_daytime_hint'));
        return;
      }
      // 同一 2 小时时段内重复点击已选中的同一档，直接跳过避免重复上报
      if (val === this.fbTodayVal) {
        return;
      }
      const ctx: common.Context = getContext(this) as common.Context;
      // 优先取当前小时的原始预报云量与无隐私气象特征（湿度/露点差/Bortle）
      let rawPredicted: number = Math.max(0, Math.min(100, Math.round(this.result.cloudPct - getCloudBias())));
      let curHumidity: number = -1;
      let curDewSpread: number = -999;
      if (this.vm.currentHourly.length > slot.hourIdx) {
        const hp: HourlyWeather = this.vm.currentHourly[slot.hourIdx];
        rawPredicted = Math.max(0, Math.min(100, Math.round(hp.cloud)));
        if (Number.isFinite(hp.humidity) && hp.humidity >= 0 && hp.humidity <= 100) {
          curHumidity = Math.round(hp.humidity);
        }
        if (Number.isFinite(hp.temp) && Number.isFinite(hp.dewPoint) && hp.dewPoint > -500) {
          curDewSpread = Math.round(hp.temp - hp.dewPoint);
        }
      }
      await FeedbackStore.save(
        ctx, slot.slotKey, val, rawPredicted,
        this.vm.city.lat, this.vm.city.lon,
        curHumidity, curDewSpread, this.vm.city.bortle
      );
      this.fbTodayVal = val;
      const st: FeedbackStats = await FeedbackStore.stats(ctx, this.vm.city.lat, this.vm.city.lon);
      this.fbCount = st.count;
      this.fbBias = st.bias;
      setCloudBias(st.bias);
      this.vm.refresh();
      this.syncThemeBg(false);
      if (st.count >= 3) {
        const biasStr: string = (st.bias > 0 ? '+' : '') + st.bias.toString();
        this.showHint(I18n.tfFor(this.curLang, 'fb_saved_calibrated', st.count.toString(), biasStr));
      } else {
        this.showHint(I18n.tfFor(this.curLang, 'fb_saved_progress', st.count.toString()));
      }
      if (this.shareStats) {
        // 4 秒防抖合并上报，防止手滑连续切换产生中间态脏记录
        this.scheduleFeedbackUpload();
      }
    } catch (e) {
      console.warn('recordTonightFeedback failed');
    }
  }

  /** 清空本地实况样本并归零云量偏置 */
  private async resetFeedbackCalibration(): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await FeedbackStore.clearAll(ctx);
      this.fbTodayVal = -1;
      this.fbCount = 0;
      this.fbBias = 0;
      setCloudBias(0);
      this.vm.refresh();
      this.syncThemeBg(false);
      this.showHint(I18n.tFor(this.curLang, 'fb_cleared'));
    } catch (e) {
      console.warn('resetFeedbackCalibration failed');
    }
  }

  private async loadSharePref(): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      this.shareStats = await FeedbackUploader.shareEnabled(ctx);
    } catch (e) {
      this.shareStats = true;
    }
  }

  private async toggleShare(on: boolean): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await FeedbackUploader.setShare(ctx, on);
      this.showHint(I18n.tFor(this.curLang, on ? 'fb_share_on_hint' : 'fb_share_off_hint'));
      if (on) this.flushFeedback();
    } catch (e) {
      console.warn('toggleShare failed');
    }
  }

  private updatedClock(): string {
    if (this.vm.weatherUpdated <= 0) return '—';
    const d: Date = new Date(this.vm.weatherUpdated);
    const h: number = d.getHours();
    const m: number = d.getMinutes();
    return (h < 10 ? '0' : '') + h.toString() + ':' + (m < 10 ? '0' : '') + m.toString();
  }

  /** 将当前选中夜的最佳观测窗口加入系统日历并提前 30 分钟提醒（Calendar Kit 零审批） */
  private async scheduleWindowReminder(): Promise<void> {
    if (this.vm.isAstroOnly || this.result.window === null) {
      this.showHint(I18n.t('no_window_remind'));
      return;
    }
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const res: ReminderOutcome = await WindowReminder.addWindowReminder(
      ctx,
      this.cityName2,
      this.vm.ymd,
      this.result.window,
      this.result.total,
      this.vm.mwScore,
      this.result.targetName,
      this.result.bortle,
      this.vm.sunRiseSetText,
      this.vm.astroNightText,
      this.vm.tzOffsetMin
    );
    this.showHint(res.message);
  }

  /** 用系统浏览器打开工信部备案查询页 */
  private openBeianLink(): void {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: 'https://beian.miit.gov.cn/'
      };
      ctx.startAbility(want).catch((e: BusinessError) => {
        console.warn('openBeianLink failed: ' + e.code);
      });
    } catch (e) {
      console.warn('openBeianLink error');
    }
  }

  /** 启动时仅在已获授权的前提下静默定位：auto 模式下更新观测点；manual 模式下仅静默缓存 GPS 起点供路线规划，绝不覆盖用户手动所选地址 */
  private async autoLocateIfGranted(): Promise<void> {
    const seq: number = this.locActionSeq;
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const tokenId: number = info.appInfo.accessTokenId;
      const at = abilityAccessCtrl.createAtManager();
      const coarseOk: boolean =
        at.checkAccessTokenSync(tokenId, 'ohos.permission.APPROXIMATELY_LOCATION')
          === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
      if (!coarseOk) return;
      const fineOk: boolean =
        at.checkAccessTokenSync(tokenId, 'ohos.permission.LOCATION')
          === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;

      try {
        const last: geoLocationManager.Location = geoLocationManager.getLastLocation();
        this.gpsLat = last.latitude;
        this.gpsLon = last.longitude;
        if (seq === this.locActionSeq && this.locMode === 'auto' && !this.showMap) {
          this.applyLocatedPosition(last.latitude, last.longitude, fineOk ? last.accuracy : -1);
        }
      } catch (e) {
        // 无缓存位置
      }

      const req: geoLocationManager.CurrentLocationRequest = {
        priority: fineOk ? geoLocationManager.LocationRequestPriority.ACCURACY
          : geoLocationManager.LocationRequestPriority.FIRST_FIX,
        scenario: geoLocationManager.LocationRequestScenario.UNSET,
        maxAccuracy: fineOk ? 50 : 0,
        timeoutMs: 8000
      };
      const loc: geoLocationManager.Location = await geoLocationManager.getCurrentLocation(req);
      this.gpsLat = loc.latitude;
      this.gpsLon = loc.longitude;
      // 若期间用户已切到手动选点、拖图、搜地或打开地图，绝不用延迟返回的静默 GPS 覆盖用户选择
      if (seq !== this.locActionSeq || this.locMode !== 'auto' || this.locSource === '地图选点'
        || this.locSource === '搜索选点' || this.locSource === '收藏地点' || this.showMap) return;
      this.applyLocatedPosition(loc.latitude, loc.longitude, fineOk ? loc.accuracy : -1);
    } catch (e) {
      // 静默定位失败不影响默认城市
    }
  }

  /** 启动第 0 帧恢复上次保存的地点与模式 */
  private restoreSavedLocation(ctx: common.Context): void {
    const saved: SavedLocation | null = LocationStore.readSync(ctx);
    if (saved === null) return;
    this.locMode = saved.mode === 'manual' ? 'manual' : 'auto';
    this.locSource = saved.source || '';
    if (saved.cityIndex >= 0 && saved.cityIndex < CITIES.length) {
      this.userLat = 0;
      this.userLon = 0;
      this.vm.setCity(saved.cityIndex);
    } else {
      this.userLat = saved.lat;
      this.userLon = saved.lon;
      this.vm.setCustomLocation(saved.name, saved.lat, saved.lon, saved.bortle);
    }
  }

  /** 将当前地点与定位模式落盘（退出重开 App 生效） */
  private persistCurrentLocation(): void {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const loc: SavedLocation = {
        mode: this.locMode,
        name: this.vm.city.name,
        lat: this.vm.city.lat,
        lon: this.vm.city.lon,
        bortle: this.vm.city.bortle,
        cityIndex: this.vm.cityIndex,
        source: this.locSource
      };
      LocationStore.saveSync(ctx, loc);
    } catch (e) {
      console.warn('persistCurrentLocation failed');
    }
  }

  /** 两档一次性定位（仅由用户主动点击右下角定位按钮触发，完全符合按需授权合规规范） */
  private async useMyLocation(): Promise<void> {
    if (this.locating && this.locMode === 'auto') return;
    this.locating = true;
    this.locHint = I18n.t('locating');
    let seq: number = -1;
    let appliedCached: boolean = false;
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const perms: Permissions[] = [
        'ohos.permission.APPROXIMATELY_LOCATION',
        'ohos.permission.LOCATION'
      ];
      const at = abilityAccessCtrl.createAtManager();
      const res = await at.requestPermissionsFromUser(ctx, perms);
      const coarseOk: boolean = res.authResults.length > 0 && res.authResults[0] === 0;
      const fineOk: boolean = res.authResults.length > 1 && res.authResults[1] === 0;
      if (!coarseOk) {
        this.locHint = I18n.t('loc_denied_short');
        this.showHint(I18n.t('loc_denied_hint'));
        this.locating = false;
        return;
      }

      seq = ++this.locActionSeq;
      this.locMode = 'auto';
      this.userDraggedMap = false;
      this.clearRoute();
      if (this.mapCtl !== null) {
        try {
          this.mapCtl.setMyLocationEnabled(true);
        } catch (e) {
          console.warn('setMyLocationEnabled after grant failed');
        }
      }

      try {
        const last: geoLocationManager.Location = geoLocationManager.getLastLocation();
        if (this.mapCtl !== null) {
          try { this.mapCtl.setMyLocation(last); } catch (e) {}
        }
        if (seq === this.locActionSeq && this.locMode === 'auto') {
          this.applyLocatedPosition(last.latitude, last.longitude, fineOk ? last.accuracy : -1);
          this.showHint(I18n.t('loc_returned'));
          appliedCached = true;
        }
      } catch (e) {
        // 无缓存跳过
      }

      const req: geoLocationManager.CurrentLocationRequest = {
        priority: fineOk ? geoLocationManager.LocationRequestPriority.ACCURACY
          : geoLocationManager.LocationRequestPriority.FIRST_FIX,
        scenario: geoLocationManager.LocationRequestScenario.UNSET,
        maxAccuracy: fineOk ? 50 : 0,
        timeoutMs: 8000
      };
      const loc: geoLocationManager.Location = await geoLocationManager.getCurrentLocation(req);
      // 始终静默缓存最新 GPS 供路线规划起点使用
      this.gpsLat = loc.latitude;
      this.gpsLon = loc.longitude;
      if (this.mapCtl !== null) {
        try { this.mapCtl.setMyLocation(loc); } catch (e) {}
      }
      // 关键防竞态：若等待高精度定位期间用户已拖动地图、选了新城市或切为手动模式，绝不回弹覆盖用户所选位置
      if (seq !== this.locActionSeq || this.locMode !== 'auto') {
        return;
      }
      this.applyLocatedPosition(loc.latitude, loc.longitude, fineOk ? loc.accuracy : -1);
      if (!appliedCached) {
        this.showHint(I18n.t('loc_returned'));
      }
    } catch (e) {
      if (seq === this.locActionSeq && !appliedCached) {
        const err = e as BusinessError;
        this.locHint = I18n.tf('loc_fail_code', err.code.toString());
        this.showHint(I18n.t('loc_fail_hint'));
      }
    } finally {
      if (seq === -1 || seq === this.locActionSeq) {
        this.locating = false;
      }
    }
  }

  /** 直接以真实经纬度算分与查天气，并用系统逆地理编码解析到区/街道 */
  private applyLocatedPosition(lat: number, lon: number, accuracy: number): void {
    const movedKm: number = this.userLat !== 0 ? distanceKm(this.userLat, this.userLon, lat, lon) : 999;
    this.gpsLat = lat;
    this.gpsLon = lon;
    this.userLat = lat;
    this.userLon = lon;
    this.locAccuracy = accuracy;
    if (accuracy > 0) {
      this.locSource = '精确定位';
      this.locHint = '±' + Math.round(accuracy).toString() + ' m';
    } else {
      this.locSource = '城市级';
      this.locHint = I18n.t('loc_city');
    }

    // 兜底名：若已有解析出的街道名且位移 < 0.5km 则保留，否则先用最近城市过渡
    const curLocLabel: string = I18n.t('loc_current');
    let fallbackName: string = this.vm.cityIndex === -1 && movedKm < 0.5 ? this.vm.city.name : curLocLabel;
    if (fallbackName === curLocLabel) {
      let bestKm: number = 1e9;
      for (const c of CITIES) {
        const km: number = distanceKm(lat, lon, c.lat, c.lon);
        if (km < bestKm) {
          bestKm = km;
          if (km < 80) fallbackName = I18n.cityName(c.name);
        }
      }
    }

    const bortle: number = IndexGrid.bortleAt(lat, lon, 6);
    this.vm.setCustomLocation(fallbackName, lat, lon, bortle);
    this.persistCurrentLocation();
    this.syncDarkHintName();
    this.syncThemeBg(true);
    if (movedKm >= 1) {
      this.vm.setWeek([]);
      this.loadAllWeather(false);
    }
    this.reverseGeocodePlace(lat, lon);
    if (this.showMap && this.mapCtl !== null) {
      this.flyMapTo(lat, lon, 11);
    }
  }

  private formatCoord(lat: number, lon: number): string {
    const ns: string = lat >= 0 ? 'N' : 'S';
    const ew: string = lon >= 0 ? 'E' : 'W';
    return Math.abs(lat).toFixed(2) + '°' + ns + ' · ' + Math.abs(lon).toFixed(2) + '°' + ew;
  }

  /** 调用鸿蒙原生逆地理编码（WGS-84），国内到区县·街道，境外到城市·国家 */
  private reverseGeocodePlace(lat: number, lon: number): void {
    try {
      if (!geoLocationManager.isGeocoderAvailable()) return;
      const targetLat: number = lat;
      const targetLon: number = lon;
      const req: geoLocationManager.ReverseGeoCodeRequest = {
        latitude: lat,
        longitude: lon,
        locale: I18n.geoLocale(),
        maxItems: 1
      };
      geoLocationManager.getAddressesFromLocation(req,
        (err: BusinessError, list: Array<geoLocationManager.GeoAddress>) => {
          if (err || !list || list.length === 0) return;
          // 防止拖动过快时旧逆地理回调覆盖新位置名
          if (distanceKm(this.vm.city.lat, this.vm.city.lon, targetLat, targetLon) > 2) return;
          const a: geoLocationManager.GeoAddress = list[0];
          const country: string = (a.countryName ?? '').trim();
          const admin: string = (a.administrativeArea ?? '').trim();
          const city: string = (a.locality ?? '').trim();
          const dist: string = (a.subLocality ?? '').trim();
          const road: string = (a.roadName ?? '').trim();
          const subRoad: string = (a.subRoadName ?? '').trim();
          const place: string = (a.placeName ?? '').trim();

          let label: string = '';
          if (dist.length > 0 && road.length > 0 && road !== dist) {
            label = dist + ' · ' + road;
          } else if (dist.length > 0 && subRoad.length > 0 && subRoad !== dist) {
            label = dist + ' · ' + subRoad;
          } else if (city.length > 0 && dist.length > 0 && dist !== city) {
            label = shortenAdminName(city) + ' · ' + shortenAdminName(dist);
          } else if (dist.length > 0) {
            label = shortenAdminName(dist);
          } else if (city.length > 0) {
            const shortCity: string = shortenAdminName(city);
            label = (country.length > 0 && country !== '中国' && country !== '中华人民共和国')
              ? (shortCity + ' · ' + country)
              : shortCity;
          } else if (admin.length > 0) {
            label = (country.length > 0 && country !== '中国' && country !== '中华人民共和国')
              ? (admin + ' · ' + country)
              : admin;
          } else if (place.length > 0) {
            label = place.length > 14 ? place.substring(0, 14) : place;
          } else if (country.length > 0) {
            label = country;
          }
          if (label.length > 0 && this.vm.cityIndex === -1) {
            this.vm.updateCityName(label);
            this.persistCurrentLocation();
            if (this.vm.dayOffset === 0) this.pushWidgetSnapshot();
            console.info('NightWindow geocode -> ' + label);
          }
        });
    } catch (e) {
      console.warn('reverseGeocodePlace failed');
    }
  }

  private applyCity(i: number): void {
    this.vm.setCity(i);
    this.syncThemeBg(true);
    this.vm.setWeek([]);
    this.loadAllWeather(false);
  }

  /** 手动选择城市时切换为 manual 模式并落盘，退出重开后保持所选城市 */
  private selectManualCity(i: number): void {
    this.locActionSeq++;
    this.locMode = 'manual';
    this.userDraggedMap = false;
    this.userLat = 0;
    this.userLon = 0;
    this.locSource = '快捷城市';
    this.locAccuracy = -1;
    this.locHint = '';
    this.clearRoute();
    this.applyCity(i);
    this.persistCurrentLocation();
    this.syncDarkHintName();
    if (this.showMap && this.mapCtl !== null) {
      this.flyMapTo(this.vm.city.lat, this.vm.city.lon, 9);
    }
  }

  /** 地图平滑飞到指定 WGS-84 坐标并触发重采样 */
  private flyMapTo(latWgs: number, lonWgs: number, zoom: number): void {
    if (this.mapCtl === null) return;
    this.userDraggedMap = false;
    this.ignoreIdleUntil = Date.now() + 950;
    const g: LatLon = wgs84ToGcj02(latWgs, lonWgs);
    try {
      this.mapCtl.animateCamera(map.newLatLng({ latitude: g.lat, longitude: g.lon }, zoom), 360);
    } catch (e) {
      console.warn('flyMapTo failed');
    }
    this.sampleCount = 0;
    this.lastSampleTs = 0;
    setTimeout(() => {
      if (this.showMap && this.mapCtl !== null) {
        this.drawIndexGrid(this.mapCtl);
      }
    }, 440);
  }

  /** 搜索框输入变化：立即展示离线联想，停顿 420ms 后触发全球在线 POI / 地理编码搜索 */
  private onSearchInput(val: string): void {
    this.searchText = val;
    if (this.searchTimer > 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const q: string = val.trim();
    if (q.length === 0) {
      this.searchResults = [];
      this.searching = false;
      return;
    }
    this.searchResults = PlaceSearch.searchLocal(q);
    this.searchTimer = setTimeout(() => {
      this.runSearch(q);
    }, 420);
  }

  /** 执行全球地点搜索 */
  private async runSearch(keyword?: string): Promise<void> {
    const q: string = (keyword !== undefined ? keyword : this.searchText).trim();
    if (q.length === 0) {
      this.searchResults = [];
      this.searching = false;
      return;
    }
    const seq: number = ++this.searchSeq;
    this.searching = true;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const list: PlaceCandidate[] = await PlaceSearch.search(ctx, q);
      if (seq !== this.searchSeq) return;
      this.searchResults = list;
    } catch (e) {
      console.warn('NightWindow runSearch failed');
    } finally {
      if (seq === this.searchSeq) this.searching = false;
    }
  }

  /** 点选搜索候选：飞向该点、图钉精准落位并立即切到该处算分与拉取气象 */
  private pickSearchResult(c: PlaceCandidate): void {
    if (this.searchTimer > 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq++;
    this.searching = false;
    this.searchText = '';
    this.searchResults = [];

    this.locActionSeq++;
    this.locMode = 'manual';
    this.userDraggedMap = false;
    this.userLat = c.latWgs;
    this.userLon = c.lonWgs;
    this.locSource = '搜索选点';
    this.locAccuracy = -1;
    this.locHint = '';
    this.clearRoute();
    const bortle: number = IndexGrid.bortleAt(c.latWgs, c.lonWgs, c.bortle);
    this.vm.setCustomLocation(c.name, c.latWgs, c.lonWgs, bortle);
    this.persistCurrentLocation();
    this.syncDarkHintName();
    this.syncThemeBg(true);
    this.vm.setWeek([]);
    this.loadAllWeather(false);
    this.flyMapTo(c.latWgs, c.lonWgs, c.zoom);
  }

  /** 若当前「最近暗夜」是动态 VIIRS 扫描点，异步逆地理编码补全真实陆地地名 */
  private syncDarkHintName(): void {
    const h: DarkHint | null = this.vm.darkHint;
    if (h === null || !h.isDynamic) return;
    const seq: number = ++this.darkResolveSeq;
    const oLat: number = this.vm.city.lat;
    const oLon: number = this.vm.city.lon;
    const curBortle: number = this.vm.city.bortle;
    resolveDarkHintName(oLat, oLon, curBortle, h).then((resolved: DarkHint) => {
      if (seq !== this.darkResolveSeq) return;
      if (resolved.name !== h.name || resolved.lat !== h.lat) {
        this.vm.setDarkHint(resolved);
      }
    });
  }

  /**
   * 混合推荐 A 层（0 额外配额）：读取 /v1/week 顺带返回的周边热缓存晴夜候选点。
   * 仅当本地今夜观星分偏低（<65）且周边存在明显更优暗夜晴点时升级为「今夜附近优选」。
   */
  private promoteNearbyBestFromServer(): boolean {
    if (this.vm.dayOffset !== 0 || this.vm.isAstroOnly) return false;
    const spot: NearbyClearSpot | null = ApiSource.lastWeekBestSpot;
    if (spot === null || this.result.total >= 65) return false;
    const km: number = distanceKm(this.vm.city.lat, this.vm.city.lon, spot.lat, spot.lon);
    if (km < 25 || km > 300) return false;
    const bortle: number = IndexGrid.bortleAt(spot.lat, spot.lon, 4);
    if (bortle > 5) return false;
    const cloudFactor: number = Math.max(0.15, 1 - (spot.cloud / 100) * 0.85);
    const bortleFactor: number = Math.max(0.2, (10 - bortle) / 9);
    const moonFactor: number = Math.max(0.55, 1 - (this.result.moonIllum / 100) * 0.35);
    const estScore: number = Math.max(0, Math.min(98,
      Math.round(100 * cloudFactor * (0.45 + 0.55 * bortleFactor) * moonFactor)));
    if (estScore < 60 || estScore < this.result.total + 15) return false;
    const cur: DarkHint | null = this.vm.darkHint;
    if (cur !== null && cur.isClearBest && cur.score >= estScore) return true;
    const best: DarkHint = buildClearSpotHint(
      this.vm.city.lat, this.vm.city.lon, spot.lat, spot.lon,
      bortle, estScore, this.trf('dark_wx_score', estScore.toString()));
    this.vm.setDarkHint(best);
    this.syncDarkHintName();
    return true;
  }

  /**
   * 混合推荐 B 层（0 额外配额）：直接复用地图已拉回的 49 点实测气象格网，
   * 自动挑选周边 15–260 km 内 Bortle ≤ 5、实测分 ≥ 60 且明显优于当前城市的高分机位。
   */
  private promoteNearbyBestFromGrid(okPts: GridPoint[]): void {
    if (this.vm.dayOffset !== 0 || this.vm.isAstroOnly || okPts.length === 0) return;
    let bestPt: GridPoint | null = null;
    let bestWgs: LatLon | null = null;
    let bestKm: number = 1e9;
    for (const g of okPts) {
      if (!g.ok || g.bortle > 5 || g.score < 60) continue;
      if (g.score < this.result.total + 10) continue;
      const wgs: LatLon = gcj02ToWgs84(g.lat, g.lon);
      const km: number = distanceKm(this.vm.city.lat, this.vm.city.lon, wgs.lat, wgs.lon);
      if (km < 15 || km > 260) continue;
      if (bestPt === null || g.score > bestPt.score + 1 || (Math.abs(g.score - bestPt.score) <= 1 && km < bestKm)) {
        bestPt = g;
        bestWgs = wgs;
        bestKm = km;
      }
    }
    if (bestPt === null || bestWgs === null) return;
    const cur: DarkHint | null = this.vm.darkHint;
    if (cur !== null && cur.isClearBest && cur.score >= bestPt.score + 3) return;
    const rounded: number = Math.round(bestPt.score);
    const best: DarkHint = buildClearSpotHint(
      this.vm.city.lat, this.vm.city.lon, bestWgs.lat, bestWgs.lon,
      bestPt.bortle, rounded, this.trf('dark_wx_score', rounded.toString()));
    this.vm.setDarkHint(best);
    this.syncDarkHintName();
  }

  /** 将核验后的实测评分与天气状态写入暗夜推荐卡片 */
  private applyDarkHintWeather(h: DarkHint, r: ScoreResult): void {
    h.score = r.total;
    if (r.wet) {
      h.weatherPoor = true;
      h.weatherTag = this.tr('dark_wx_rain');
    } else if (r.total < 35) {
      h.weatherPoor = true;
      h.weatherTag = this.tr('dark_wx_cloudy');
    } else {
      h.weatherPoor = false;
      h.weatherTag = this.trf('dark_wx_score', r.total.toString());
      if (r.total >= 60 && r.total >= this.result.total + 15) {
        h.isClearBest = true;
      }
    }
  }

  /**
   * 混合推荐 C 层（极低成本防白跑核验）：
   *  - 若最近暗夜区与当前城市落在同一 0.5° 格点，直接本地重算（0 次请求）；
   *  - 仅在当前城市今晚不佳（<45 分）且跨格点时，发起最多 1 次轻量 /v1/wx（不含空气质量）核验。
   */
  private async verifyDarkHintWeather(reqSeq: number): Promise<void> {
    if (this.vm.dayOffset !== 0 || this.vm.isAstroOnly || !WeatherRepo.isOnline()) return;
    const h: DarkHint | null = this.vm.darkHint;
    if (h === null || h.isClearBest || h.weatherTag.length > 0) return;

    const sameGrid: boolean = Math.round(h.lat * 2) === Math.round(this.vm.city.lat * 2)
      && Math.round(h.lon * 2) === Math.round(this.vm.city.lon * 2);
    const localDay: DayData | null = this.vm.tonightDay();
    if (sameGrid && localDay !== null) {
      const r: ScoreResult = IndexGrid.scoreAt(localDay, h.lat, h.lon, h.bortle, this.vm.ymd);
      this.applyDarkHintWeather(h, r);
      return;
    }

    if (this.result.total >= 45 || this.vm.weatherDegraded.length > 0) return;
    const key: string = h.lat.toFixed(2) + ',' + h.lon.toFixed(2) + '|' + this.vm.todayKey();
    if (key === this.darkWxVerifiedKey) return;
    this.darkWxVerifiedKey = key;

    try {
      const day: DayData | null = await ApiSource.wx(h.lat, h.lon, false);
      if (reqSeq !== this.weatherReqSeq || day === null) return;
      const cur: DarkHint | null = this.vm.darkHint;
      if (cur === null || cur.isClearBest
        || Math.abs(cur.lat - h.lat) > 0.02 || Math.abs(cur.lon - h.lon) > 0.02) {
        return;
      }
      const r: ScoreResult = IndexGrid.scoreAt(day, cur.lat, cur.lon, cur.bortle, this.vm.ymd);
      this.applyDarkHintWeather(cur, r);
    } catch (e) {
      // 核验失败静默忽略，保留纯暗夜距离提示
    }
  }

  /** 加载本地收藏地点 */
  private async loadFavorites(): Promise<void> {
    const ctx: common.Context = getContext(this) as common.Context;
    this.favorites = await FavoriteStore.load(ctx);
  }

  private isCurrentFavorited(): boolean {
    return FavoriteStore.isSaved(this.favorites, this.vm.city.lat, this.vm.city.lon);
  }

  /** 收藏 / 取消收藏当前选中位置（带平滑胶囊进退动画） */
  private async toggleCurrentFavorite(): Promise<void> {
    const ctx: common.Context = getContext(this) as common.Context;
    const wasSaved: boolean = this.isCurrentFavorited();
    const next: FavoritePlace[] = await FavoriteStore.toggle(
      ctx, this.favorites, this.vm.city.name, this.vm.city.lat, this.vm.city.lon, this.vm.city.bortle);
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      this.favorites = next;
    });
    this.showHint(wasSaved ? I18n.tf('fav_removed', this.vm.city.name) : I18n.tf('fav_added', this.vm.city.name));
  }

  /** 切换到指定收藏地点（切为 manual 模式并持久化） */
  private pickFavorite(fp: FavoritePlace): void {
    this.locActionSeq++;
    this.locMode = 'manual';
    this.userDraggedMap = false;
    this.userLat = fp.lat;
    this.userLon = fp.lon;
    this.locSource = '收藏地点';
    this.locAccuracy = -1;
    this.locHint = '';
    this.clearRoute();
    const bortle: number = IndexGrid.bortleAt(fp.lat, fp.lon, fp.bortle);
    this.vm.setCustomLocation(fp.name, fp.lat, fp.lon, bortle);
    this.persistCurrentLocation();
    this.syncDarkHintName();
    this.syncThemeBg(true);
    this.vm.setWeek([]);
    this.loadAllWeather(false);
    if (this.showMap && this.mapCtl !== null) {
      this.flyMapTo(fp.lat, fp.lon, 10);
    }
  }

  private async removeFavorite(id: string): Promise<void> {
    const ctx: common.Context = getContext(this) as common.Context;
    const next: FavoritePlace[] = await FavoriteStore.removeById(ctx, this.favorites, id);
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, () => {
      this.favorites = next;
    });
  }

  /** 清除地图上已绘制的驾车路线与终点图钉（带路线浮条退下动画） */
  private clearRoute(animate: boolean = true): void {
    this.routeSeq++;
    this.routePlanning = false;
    if (animate && (this.routeInfo.length > 0 || this.routeError.length > 0)) {
      this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseIn }, () => {
        this.routeInfo = '';
        this.routeError = '';
      });
    } else {
      this.routeInfo = '';
      this.routeError = '';
    }
    if (this.routePolyline !== null) {
      try { this.routePolyline.remove(); } catch (e) {}
      this.routePolyline = null;
    }
    if (this.routeEndMarker !== null) {
      try { this.routeEndMarker.remove(); } catch (e) {}
      this.routeEndMarker = null;
    }
    if (this.routeEndPinPm !== null) {
      try { this.routeEndPinPm.release(); } catch (e) {}
      this.routeEndPinPm = null;
    }
  }

  /** 解析驾车起点（优先真实 GPS 位置，否则退回当前定位/缓存） */
  private async resolveOriginWgs(): Promise<LatLon | null> {
    if (this.gpsLat !== 0 || this.gpsLon !== 0) {
      return new LatLon(this.gpsLat, this.gpsLon);
    }
    try {
      const last: geoLocationManager.Location = geoLocationManager.getLastLocation();
      this.gpsLat = last.latitude;
      this.gpsLon = last.longitude;
      return new LatLon(last.latitude, last.longitude);
    } catch (e) {
      // 无系统定位缓存
    }
    if (this.userLat !== 0 || this.userLon !== 0) {
      return new LatLon(this.userLat, this.userLon);
    }
    return new LatLon(this.vm.city.lat, this.vm.city.lon);
  }

  /** 在花瓣地图内规划并绘制驾车路线（从当前 GPS → 目标坐标） */
  private async planRouteTo(destLatWgs: number, destLonWgs: number, destName: string): Promise<void> {
    if (this.mapCtl === null) return;
    const seq: number = ++this.routeSeq;
    this.routePlanning = true;
    this.routeError = '';
    this.routeInfo = '';
    if (this.routePolyline !== null) {
      try { this.routePolyline.remove(); } catch (e) {}
      this.routePolyline = null;
    }
    if (this.routeEndMarker !== null) {
      try { this.routeEndMarker.remove(); } catch (e) {}
      this.routeEndMarker = null;
    }
    if (this.routeEndPinPm !== null) {
      try { this.routeEndPinPm.release(); } catch (e) {}
      this.routeEndPinPm = null;
    }

    try {
      const origin: LatLon | null = await this.resolveOriginWgs();
      if (seq !== this.routeSeq || this.mapCtl === null) return;
      if (origin === null) {
        this.routeError = I18n.t('route_need_loc');
        this.routePlanning = false;
        return;
      }
      if (distanceKm(origin.lat, origin.lon, destLatWgs, destLonWgs) < 0.2) {
        this.routeError = I18n.t('route_too_close');
        this.routePlanning = false;
        return;
      }
      const ctx: common.Context = getContext(this) as common.Context;
      const planned: PlannedRoute | null = await MapNavigation.planDriving(
        ctx, origin.lat, origin.lon, destLatWgs, destLonWgs, destName);
      if (seq !== this.routeSeq || this.mapCtl === null || !this.showMap) return;
      if (planned === null) {
        this.routeError = I18n.t('route_unavail');
        this.routePlanning = false;
        return;
      }

      const opts: mapCommon.MapPolylineOptions = {
        points: planned.points,
        color: 0xFF38BDF8,
        width: 12,
        visible: true,
        zIndex: 8,
        jointType: mapCommon.JointType.ROUND,
        startCap: mapCommon.CapStyle.ROUND,
        endCap: mapCommon.CapStyle.ROUND
      };
      this.routePolyline = await this.mapCtl.addPolyline(opts);

      // 在驾车路线真实终点处落一枚地理锚定的暗金图钉，确保图钉与路线终点严丝合缝
      const endPt: mapCommon.LatLng = planned.points[planned.points.length - 1];
      const pinPm: image.PixelMap = await MapNavigation.createDestPinPixelMap();
      if (seq !== this.routeSeq || this.mapCtl === null || !this.showMap) {
        try { pinPm.release(); } catch (e) {}
        return;
      }
      this.routeEndPinPm = pinPm;
      const markerOpts: mapCommon.MarkerOptions = {
        position: endPt,
        icon: pinPm,
        anchorU: 0.5,
        anchorV: 0.94,
        zIndex: 12,
        clickable: false,
        annotations: [{
          content: I18n.tf('route_dest', destName),
          color: 0xFFFFFFFF,
          fontSize: 13,
          strokeColor: 0xDD0A0A0A,
          strokeWidth: 3
        }]
      };
      this.routeEndMarker = await this.mapCtl.addMarker(markerOpts);
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
        this.routeInfo = I18n.tf('route_drive', planned.durationText, planned.distanceText);
      });

      // 自动缩放视口完整框住起终点路线，并短暂屏蔽图钉重选
      let minLat: number = planned.points[0].latitude;
      let maxLat: number = minLat;
      let minLon: number = planned.points[0].longitude;
      let maxLon: number = minLon;
      for (const p of planned.points) {
        if (p.latitude < minLat) minLat = p.latitude;
        if (p.latitude > maxLat) maxLat = p.latitude;
        if (p.longitude < minLon) minLon = p.longitude;
        if (p.longitude > maxLon) maxLon = p.longitude;
      }
      this.ignoreIdleUntil = Date.now() + 1400;
      const bounds: mapCommon.LatLngBounds = {
        southwest: { latitude: minLat, longitude: minLon },
        northeast: { latitude: maxLat, longitude: maxLon }
      };
      this.mapCtl.animateCamera(map.newLatLngBounds(bounds, 100), 420);
    } catch (e) {
      if (seq === this.routeSeq) {
        this.routeError = I18n.t('route_err');
      }
    } finally {
      if (seq === this.routeSeq) {
        this.routePlanning = false;
      }
    }
  }

  /** 从「最近暗夜」一键打开地图并规划驾车路线 */
  private openMapWithDarkSite(hint: DarkHint): void {
    this.locActionSeq++;
    this.locMode = 'manual';
    this.userDraggedMap = false;
    this.userLat = hint.lat;
    this.userLon = hint.lon;
    this.locSource = '地图选点';
    this.locAccuracy = -1;
    this.vm.setCustomLocation(hint.name, hint.lat, hint.lon, hint.bortle);
    this.persistCurrentLocation();
    this.syncDarkHintName();
    this.syncThemeBg(true);
    this.vm.setWeek([]);
    this.loadAllWeather(false);
    this.pendingRouteDest = hint;
    this.openMap(hint.lat, hint.lon);
  }

  /** 打开外部导航应用选择器（带弹簧升起入场动画） */
  private openNaviPicker(latWgs: number, lonWgs: number, name: string): void {
    this.naviDestLat = latWgs;
    this.naviDestLon = lonWgs;
    this.naviDestName = name.length > 0 ? name : I18n.t('navi_dest_default');
    this.naviApps = MapNavigation.detectApps();
    this.naviClosing = false;
    this.naviPickerAnim = 0;
    this.showNaviPicker = true;
    setTimeout(() => {
      if (!this.showNaviPicker || this.naviClosing) return;
      this.getUIContext().animateTo({ duration: 260, curve: curves.springMotion(0.42, 0.88) }, () => {
        this.naviPickerAnim = 1;
      });
    }, 16);
  }

  /** 关闭外部导航选择器（先播放退下淡出动画，结束后再卸载） */
  private closeNaviPicker(): void {
    if (!this.showNaviPicker || this.naviClosing) return;
    this.naviClosing = true;
    this.getUIContext().animateTo({
      duration: 200,
      curve: Curve.EaseIn,
      onFinish: () => {
        this.naviClosing = false;
        this.showNaviPicker = false;
      }
    }, () => {
      this.naviPickerAnim = 0;
    });
  }

  /** 执行跳转外部导航应用 */
  private async launchNaviApp(appId: string): Promise<void> {
    this.closeNaviPicker();
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const ok: boolean = await MapNavigation.launchApp(
      ctx, appId, this.naviDestLat, this.naviDestLon, this.naviDestName);
    if (!ok) {
      this.showHint(I18n.t('navi_not_found'));
    }
  }

  /** 将当前日期/天象解析出的主题背景同步（带平滑交叉淡入） */
  private syncThemeBg(animate: boolean): void {
    if (this.vm.dayOffset === 0) {
      this.pushWidgetSnapshot();
    }
    const idx: number = this.vm.theme.bgIndex;
    if (idx < 0 || idx >= this.bgList.length) return;
    if (!animate) {
      this.bgIndex = idx;
      this.bgLayerA = idx;
      this.bgLayerB = idx;
      this.bgLayerBOpacity = 0;
      this.bgLayerBMounted = false;
      this.activeBgLayer = 0;
      return;
    }
    this.crossFadeBg(idx);
  }

  /** 将今夜最新观测快照同步给所有已添加到桌面的万能卡片（0 额外气象接口开销） */
  private pushWidgetSnapshot(): void {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const astroOnly: boolean = this.vm.isAstroOnly;
      const winText: string = astroOnly
        ? I18n.t('astro_only_mode')
        : (this.result.window !== null
          ? this.result.window.text
          : (this.result.wet ? I18n.t('rain_card') : I18n.t('no_window_card')));
      const moonPct: number = Math.round(this.result.moonIllum * 100);
      const moonBrief: string = this.vm.moonPhaseLabel + ' ' + moonPct.toString() + '%';
      const shortMeta: string = astroOnly
        ? (moonBrief + ' · B' + this.vm.city.bortle.toString())
        : (I18n.tf('card_cloud_val', Math.round(this.result.cloudPct).toString()) + ' · ' + moonBrief);
      const snap: WidgetSnapshot = {
        city: WidgetStore.cleanCityName(this.cityName2),
        shortCity: WidgetStore.makeShortCity(this.cityName2),
        rawCity: this.vm.city.name,
        lat: this.vm.city.lat,
        lon: this.vm.city.lon,
        bortle: this.vm.city.bortle,
        scoreText: astroOnly ? '--' : this.result.total.toString(),
        scoreVal: astroOnly ? -1 : this.result.total,
        mwVal: astroOnly ? -1 : this.vm.mwScore,
        mwText: astroOnly ? I18n.t('astro_only_badge') : I18n.tf('card_mw_val', this.vm.mwScore.toString()),
        grade: astroOnly ? I18n.t('astro_only_badge') : this.result.grade,
        gradeColor: astroOnly ? '#9CA3AF' : this.gradeColor(this.result.total),
        windowText: winText,
        sunText: this.vm.sunRiseSetText,
        astroText: this.vm.astroNightText,
        moonText: moonBrief + ' · ' + this.result.targetName,
        shortMeta: shortMeta,
        bgIndex: this.vm.theme.bgIndex,
        dateKey: this.vm.todayKey(),
        updatedClock: formatClockAt(this.vm.tzOffsetMin),
        astroOnly: astroOnly,
        wet: this.result.wet,
        hasWindow: this.result.window !== null && !this.result.wet,
        rawWindowText: this.result.window !== null ? this.result.window.text : '',
        cloudPct: this.result.cloudPct,
        moonAge: this.result.moonAge,
        moonIllum: this.result.moonIllum,
        rawTarget: this.result.rawTargetName,
        tzOffsetMin: this.vm.tzOffsetMin
      };
      WidgetStore.syncFromApp(ctx, snap);
    } catch (e) {
      // 卡片同步异常不影响主界面
    }
  }

  /** 分数对应的语义色（用于等级色点） */
  private gradeColor(score: number): string {
    if (score >= 80) return '#5FD46F';
    if (score >= 60) return '#B5D45E';
    if (score >= 40) return '#E8C547';
    if (score >= 20) return '#F29A3E';
    return '#E85642';
  }

  private commitBgFade(targetLayer: number, token: number): void {
    if (token !== this.bgSwapToken) return;
    this.waitingBgLayer = -1;
    if (this.bgSwapTimer > 0) {
      clearTimeout(this.bgSwapTimer);
      this.bgSwapTimer = -1;
    }
    this.activeBgLayer = targetLayer;
    this.getUIContext().animateTo({
      duration: 360,
      curve: Curve.EaseInOut,
      onFinish: () => {
        if (this.activeBgLayer === 0 && this.waitingBgLayer !== 1) {
          this.bgLayerBMounted = false;
        }
      }
    }, () => {
      this.bgLayerBOpacity = targetLayer === 1 ? 1 : 0;
    });
  }

  /** A/B 双槽交叉淡入：把新图装进隐藏槽，等解码完成后再在 0↔1 之间平滑插值 */
  private crossFadeBg(next: number): void {
    if (next === this.bgIndex) return;
    this.bgIndex = next;
    const targetLayer: number = this.activeBgLayer === 0 ? 1 : 0;
    const token: number = ++this.bgSwapToken;
    if (this.bgSwapTimer > 0) {
      clearTimeout(this.bgSwapTimer);
      this.bgSwapTimer = -1;
    }

    const wasBMounted: boolean = this.bgLayerBMounted;
    if (targetLayer === 1) {
      this.bgLayerBMounted = true;
    }

    const alreadyLoaded: boolean = (targetLayer === 0
      ? this.bgLayerA === next
      : (wasBMounted && this.bgLayerB === next));
    if (alreadyLoaded) {
      this.commitBgFade(targetLayer, token);
      return;
    }

    this.waitingBgLayer = targetLayer;
    if (targetLayer === 0) {
      this.bgLayerA = next;
    } else {
      this.bgLayerB = next;
    }
    this.bgSwapTimer = setTimeout(() => {
      this.commitBgFade(targetLayer, token);
    }, 120);
  }

  /** 分数 → 平滑 RGB（红→橙→黄→黄绿→绿） */
  private scoreRgb(v: number): number {
    const stops: number[] = [0, 20, 40, 60, 80, 100];
    const cols: number[] = [0xD8432E, 0xE8892B, 0xD9B62B, 0xA8C256, 0x4CAF50, 0x4CAF50];
    const t: number = Math.max(0, Math.min(100, v));
    let i: number = 0;
    while (i < stops.length - 2 && t > stops[i + 1]) i++;
    const span: number = stops[i + 1] - stops[i];
    const k: number = span <= 0 ? 0 : (t - stops[i]) / span;
    const c0: number = cols[i];
    const c1: number = cols[i + 1];
    const r: number = Math.round((c0 >> 16 & 0xFF) + ((c1 >> 16 & 0xFF) - (c0 >> 16 & 0xFF)) * k);
    const g: number = Math.round((c0 >> 8 & 0xFF) + ((c1 >> 8 & 0xFF) - (c0 >> 8 & 0xFF)) * k);
    const b: number = Math.round((c0 & 0xFF) + ((c1 & 0xFF) - (c0 & 0xFF)) * k);
    return (r << 16) | (g << 8) | b;
  }

  private myLat(): number {
    return this.userLat !== 0 ? this.userLat : this.vm.city.lat;
  }

  private myLon(): number {
    return this.userLon !== 0 ? this.userLon : this.vm.city.lon;
  }

  private centerOnTarget(ctrl: map.MapComponentController): void {
    const g: LatLon = wgs84ToGcj02(this.myLat(), this.myLon());
    try {
      ctrl.moveCamera(map.newLatLng({ latitude: g.lat, longitude: g.lon }, 9));
    } catch (e) {
      console.warn('center camera failed');
    }
    setTimeout(() => {
      try {
        ctrl.moveCamera(map.newLatLng({ latitude: g.lat, longitude: g.lon }, 9));
      } catch (e) {
        console.warn('recenter failed');
      }
    }, 200);
  }

  /** 将花瓣地图内置指南针移到关闭按钮正下方，彻底避免旋转地图时与 × 重叠 */
  private syncCompassPosition(ctrl: map.MapComponentController | null): void {
    if (ctrl === null || this.mapBoxW <= 80) return;
    try {
      ctrl.setCompassPosition({
        positionX: vp2px(Math.max(16, this.mapBoxW - 50)),
        positionY: vp2px(60)
      });
    } catch (e) {
      console.warn('setCompassPosition failed');
    }
  }

  /** 释放全部热力图层与 PixelMap，避免多次平移/缩放累积显存 */
  private releaseHeatmap(): void {
    for (const ov of this.heatmapOverlays) {
      try { ov.remove(); } catch (e) {}
    }
    this.heatmapOverlays = [];
    for (const pm of this.heatmapPixelMaps) {
      try { pm.release(); } catch (e) {}
    }
    this.heatmapPixelMaps = [];
    this.worldOverlayActive = false;
    this.overlaySwLat = 0;
    this.overlayNeLat = 0;
    this.overlaySwLon = 0;
    this.overlayNeLon = 0;
  }

  /** 原子替换地图热力贴图（先贴新图再删旧图，缩放/平移零闪烁且及时释放显存） */
  private async commitOverlays(ctrl: map.MapComponentController,
    specs: Array<mapCommon.ImageOverlayParams>, pms: image.PixelMap[],
    isWorld: boolean, swLat: number, neLat: number, swLon: number, neLon: number): Promise<void> {
    if (!this.showMap || this.mapCtl !== ctrl) {
      for (const pm of pms) {
        try { pm.release(); } catch (e) {}
      }
      return;
    }
    const added: map.ImageOverlay[] = [];
    for (const sp of specs) {
      added.push(await ctrl.addImageOverlay(sp));
    }
    const oldOvs: map.ImageOverlay[] = this.heatmapOverlays;
    const oldPms: image.PixelMap[] = this.heatmapPixelMaps;
    this.heatmapOverlays = added;
    this.heatmapPixelMaps = pms;
    this.worldOverlayActive = isWorld;
    this.overlaySwLat = swLat;
    this.overlayNeLat = neLat;
    this.overlaySwLon = swLon;
    this.overlayNeLon = neLon;
    for (const ov of oldOvs) {
      try { ov.remove(); } catch (e) {}
    }
    for (const pm of oldPms) {
      try { pm.release(); } catch (e) {}
    }
  }

  /** 判断当前可见视口是否完全被某地理范围覆盖 */
  private boundsContain(bSwLat: number, bNeLat: number, bSwLon: number, bNeLon: number,
    vLatMin: number, vLatMax: number, vLonMin: number, vLonMax: number): boolean {
    if (bNeLat <= bSwLat || bNeLon <= bSwLon) return false;
    // 留出 8% 羽化安全边，避免边缘半透明区露进视口
    const mLat: number = (bNeLat - bSwLat) * 0.08;
    const mLon: number = (bNeLon - bSwLon) * 0.08;
    return vLatMin >= (bSwLat + mLat) && vLatMax <= (bNeLat - mLat)
      && vLonMin >= (bSwLon + mLon) && vLonMax <= (bNeLon - mLon);
  }

  /**
   * 全球响应式观星指数色场（带视口包含缓存 + 东西两半球无缝全球覆盖）：
   *  - 洲际/全球尺度（>4200km）：一次性拼贴西半球 [-180..0] + 东半球 [0..180] 两张 Web Mercator 无缝图，
   *    彻底消除全球缩放缺口，且后续全球缩放/平移 0 重新加载；
   *  - 区域尺度命中当前贴图范围（含 +35% 外扩余量）：直接 0 刷新、0 网络请求；
   *  - 局部深放大（超出单图清晰度但仍在 10 分钟已缓存气象网格内）：端侧 5ms 用缓存气象 × VIIRS 重绘高清贴图，0 网络请求；
   *  - 拖出或缩出缓存区：毫秒级先出 VIIRS 预览，再后台同步 5×5 气象网格并热替换。
   */
  private async drawIndexGrid(ctrl: map.MapComponentController, forceWeather: boolean = false): Promise<void> {
    const seq: number = ++this.gridSeq;
    try {
      const proj0: map.Projection = ctrl.getProjection();
      const region: mapCommon.VisibleRegion = proj0.getVisibleRegion();
      const lats: number[] = [region.farLeft.latitude, region.farRight.latitude,
        region.nearLeft.latitude, region.nearRight.latitude];
      const lons: number[] = [region.farLeft.longitude, region.farRight.longitude,
        region.nearLeft.longitude, region.nearRight.longitude];
      let visLatMin: number = lats[0];
      let visLatMax: number = lats[0];
      let visLonMin: number = lons[0];
      let visLonMax: number = lons[0];
      for (let i = 1; i < 4; i++) {
        visLatMin = Math.min(visLatMin, lats[i]);
        visLatMax = Math.max(visLatMax, lats[i]);
        visLonMin = Math.min(visLonMin, lons[i]);
        visLonMax = Math.max(visLonMax, lons[i]);
      }

      const cam: mapCommon.CameraPosition = ctrl.getCameraPosition();
      const visLatSpan: number = Math.max(0.05, visLatMax - visLatMin);
      const visSpanKm: number = visLatSpan * 111;
      // 跨 180° 经线或极低缩放（zoom <= 4.3 / 跨度 > 4200km）进入完整 360° 全球两半球模式
      const isGlobalScale: boolean = (cam.zoom <= 4.3) || (visSpanKm > 4200)
        || (visLonMax - visLonMin > 130) || (visLonMax <= visLonMin);

      this.lastSampleLat = cam.target.latitude;
      this.lastSampleLon = cam.target.longitude;
      this.lastSampleZoom = cam.zoom;
      this.sampleCount = this.sampleCount + 1;

      if (isGlobalScale) {
        if (this.worldOverlayActive && this.heatmapOverlays.length === 2) {
          // 全球两半球已覆盖完整 360° × [-82°..82°]，继续缩放/平移完全无需重载
          return;
        }
        this.gridLoading = true;
        // 完整覆盖 Web Mercator 极地边界 [-85.05°..+85.05°]，世界尺度任意旋转不露北极/南极边角
        const westPm: image.PixelMap = await HeatmapBitmap.render(
          [], 0, -85.05, 85.05, -180, 0, 256, 256, this.lastAvgDark, 0);
        const eastPm: image.PixelMap = await HeatmapBitmap.render(
          [], 0, -85.05, 85.05, 0, 180, 256, 256, this.lastAvgDark, 0);
        if (seq !== this.gridSeq || !this.showMap || this.mapCtl !== ctrl) {
          try { westPm.release(); } catch (e) {}
          try { eastPm.release(); } catch (e) {}
          return;
        }
        const westSpec: mapCommon.ImageOverlayParams = {
          bounds: {
            southwest: { latitude: -85.05, longitude: -180 },
            northeast: { latitude: 85.05, longitude: 0 }
          },
          image: westPm,
          zIndex: 5
        };
        const eastSpec: mapCommon.ImageOverlayParams = {
          bounds: {
            southwest: { latitude: -85.05, longitude: 0 },
            northeast: { latitude: 85.05, longitude: 180 }
          },
          image: eastPm,
          zIndex: 5
        };
        await this.commitOverlays(ctrl, [westSpec, eastSpec], [westPm, eastPm],
          true, -85.05, 85.05, -180, 180);
        this.gridHint = I18n.t('grid_world');
        return;
      }

      // 区域模式 1：如果当前贴图已经完全覆盖可见视口且清晰度足够（未深度放大 >3.2 倍），直接命中零重载！
      const ovLatSpan: number = this.overlayNeLat - this.overlaySwLat;
      if (!forceWeather && !this.worldOverlayActive && this.heatmapOverlays.length > 0
        && this.boundsContain(this.overlaySwLat, this.overlayNeLat, this.overlaySwLon, this.overlayNeLon,
          visLatMin, visLatMax, visLonMin, visLonMax)
        && ovLatSpan <= visLatSpan * 3.2) {
        return;
      }

      // 区域模式 2：如果可见视口仍在 10 分钟内的已缓存气象网格内（例如深度放大查看街区/山头），
      // 100% 端侧复用缓存气象 × 离线 VIIRS 实时重绘高清贴图，0 网络请求、不闪烁提示！
      const cacheFresh: boolean = this.cachedGridPts.length >= this.cachedGridN * this.cachedGridN
        && this.cachedGridN >= 2
        && (Date.now() - this.cachedGridTs < 10 * 60 * 1000);
      if (!forceWeather && cacheFresh && this.boundsContain(
        this.cachedGridSwLat, this.cachedGridNeLat, this.cachedGridSwLon, this.cachedGridNeLon,
        visLatMin, visLatMax, visLonMin, visLonMax)) {
        const subPadLat: number = visLatSpan * 0.25;
        const subPadLon: number = Math.max(0.05, visLonMax - visLonMin) * 0.25;
        const subSwLat: number = Math.max(this.cachedGridSwLat, visLatMin - subPadLat);
        const subNeLat: number = Math.min(this.cachedGridNeLat, visLatMax + subPadLat);
        const subSwLon: number = Math.max(this.cachedGridSwLon, visLonMin - subPadLon);
        const subNeLon: number = Math.min(this.cachedGridNeLon, visLonMax + subPadLon);
        const pmLocal: image.PixelMap = await HeatmapBitmap.render(
          this.cachedGridPts, this.cachedGridN,
          subSwLat, subNeLat, subSwLon, subNeLon,
          128, 128, this.lastAvgDark, 0.08,
          this.cachedGridSwLat, this.cachedGridNeLat, this.cachedGridSwLon, this.cachedGridNeLon);
        if (seq !== this.gridSeq || !this.showMap || this.mapCtl !== ctrl) {
          try { pmLocal.release(); } catch (e) {}
          return;
        }
        const localSpec: mapCommon.ImageOverlayParams = {
          bounds: {
            southwest: { latitude: subSwLat, longitude: subSwLon },
            northeast: { latitude: subNeLat, longitude: subNeLon }
          },
          image: pmLocal,
          zIndex: 5
        };
        await this.commitOverlays(ctrl, [localSpec], [pmLocal],
          false, subSwLat, subNeLat, subSwLon, subNeLon);
        return;
      }

      // 区域模式 3：拖出或缩出缓存区 → 外扩 +35% 范围拉取一次（让后续缩放/小幅拖动全部命中缓存）
      this.gridLoading = true;
      const padLat: number = visLatSpan * 0.35;
      const padLon: number = Math.max(0.05, visLonMax - visLonMin) * 0.35;
      const reqLatMin: number = Math.max(-82, visLatMin - padLat);
      const reqLatMax: number = Math.min(82, visLatMax + padLat);
      const reqLonMin: number = Math.max(-179.5, visLonMin - padLon);
      const reqLonMax: number = Math.min(179.5, visLonMax + padLon);

      // 阶段 A：毫秒级先出当前区域 VIIRS 连续色场（缩放/切换零空白等待）
      const previewPm: image.PixelMap = await HeatmapBitmap.render(
        [], 0, reqLatMin, reqLatMax, reqLonMin, reqLonMax, 128, 128, this.lastAvgDark, 0.08);
      if (seq !== this.gridSeq || !this.showMap || this.mapCtl !== ctrl) {
        try { previewPm.release(); } catch (e) {}
        return;
      }
      const previewSpec: mapCommon.ImageOverlayParams = {
        bounds: {
          southwest: { latitude: reqLatMin, longitude: reqLonMin },
          northeast: { latitude: reqLatMax, longitude: reqLonMax }
        },
        image: previewPm,
        zIndex: 5
      };
      await this.commitOverlays(ctrl, [previewSpec], [previewPm],
        false, reqLatMin, reqLatMax, reqLonMin, reqLonMax);

      // 阶段 B：防抖 500ms 后再拉取 4×4 实时气象网格（连续切地点时仅发最后一次，保护单点天气额度）
      if (this.gridFetchTimer > 0) {
        clearTimeout(this.gridFetchTimer);
        this.gridFetchTimer = -1;
      }
      this.gridHint = I18n.t('grid_viirs_sync');
      this.gridFetchTimer = setTimeout(() => {
        this.gridFetchTimer = -1;
        this.fetchRegionalWeatherGrid(ctrl, seq, reqLatMin, reqLatMax, reqLonMin, reqLonMax);
      }, 500);
    } catch (e) {
      const err = e as Error;
      console.error('NightWindow grid error: ' + err.message);
      this.gridHint = I18n.t('grid_viirs_only');
      if (seq === this.gridSeq) {
        this.gridLoading = false;
      }
    }
  }

  /** 阶段 B：异步拉取 4×4 实时气象网格并叠加到当前地图区域缓存 */
  private async fetchRegionalWeatherGrid(
    ctrl: map.MapComponentController, seq: number,
    reqLatMin: number, reqLatMax: number, reqLonMin: number, reqLonMax: number
  ): Promise<void> {
    if (seq !== this.gridSeq || !this.showMap || this.mapCtl !== ctrl) return;
    try {
      this.lastSampleTs = Date.now();
      this.gridHint = I18n.t('grid_syncing');

      const ctx: common.Context = getContext(this) as common.Context;
      const n: number = 4;
      const pts: GridPoint[] = await IndexGrid.buildBounds(ctx, reqLatMin, reqLatMax, reqLonMin, reqLonMax, n,
        this.vm.ymd);
      if (seq !== this.gridSeq || !this.showMap || this.mapCtl !== ctrl) return;

      const degraded: string = ApiSource.lastGridDegraded;
      const quotaPaused: boolean = degraded === 'grid_paused' || degraded === 'quota';
      const okPts: GridPoint[] = pts.filter((g: GridPoint) => g.ok);
      if (okPts.length === 0) {
        this.gridHint = quotaPaused ? I18n.t('grid_quota_guard') : I18n.t('grid_viirs_only');
        return;
      }

      let sumScore: number = 0;
      let sumDark: number = 0;
      for (const g of okPts) {
        sumScore += g.score;
        sumDark += g.darkScore;
      }
      const avg: number = sumScore / okPts.length;
      const avgDark: number = sumDark / okPts.length;
      this.lastAvgDark = avgDark;
      for (const g of pts) {
        if (!g.ok) {
          g.score = avg;
          g.darkScore = avgDark;
          g.ok = true;
        }
      }

      const sw: GridPoint = pts[0];
      const ne: GridPoint = pts[pts.length - 1];
      const swLat: number = Math.max(-82, Math.min(sw.lat, ne.lat));
      const neLat: number = Math.min(82, Math.max(sw.lat, ne.lat));
      const swLon: number = Math.max(-179.5, Math.min(sw.lon, ne.lon));
      const neLon: number = Math.min(179.5, Math.max(sw.lon, ne.lon));

      // 存入区域气象缓存，后续该区域内任意放大/小幅平移全部零网络命中
      this.cachedGridPts = pts;
      this.cachedGridN = n;
      this.cachedGridSwLat = swLat;
      this.cachedGridNeLat = neLat;
      this.cachedGridSwLon = swLon;
      this.cachedGridNeLon = neLon;
      this.cachedGridTs = Date.now();
      this.cachedGridQuotaPaused = quotaPaused;
      this.promoteNearbyBestFromGrid(okPts);

      const pm: image.PixelMap = await HeatmapBitmap.render(
        pts, n, swLat, neLat, swLon, neLon, 128, 128, avgDark, 0.08);
      if (seq !== this.gridSeq || !this.showMap || this.mapCtl !== ctrl) {
        try { pm.release(); } catch (e) {}
        return;
      }
      const wxSpec: mapCommon.ImageOverlayParams = {
        bounds: {
          southwest: { latitude: swLat, longitude: swLon },
          northeast: { latitude: neLat, longitude: neLon }
        },
        image: pm,
        zIndex: 5
      };
      await this.commitOverlays(ctrl, [wxSpec], [pm], false, swLat, neLat, swLon, neLon);
      this.gridHint = quotaPaused
        ? I18n.t('grid_cached')
        : I18n.tf('grid_ok', okPts.length.toString(), pts.length.toString());
    } catch (e) {
      const err = e as Error;
      console.error('NightWindow grid error: ' + err.message);
      this.gridHint = I18n.t('grid_viirs_only');
    } finally {
      if (seq === this.gridSeq) {
        this.gridLoading = false;
      }
    }
  }

  /** 将地图当前正中图钉落点提交为观测点（支持拖图停稳防抖提交 & 关图前强制立即落盘，避免快速关闭丢失拖图结果） */
  private commitMapCenter(ctrl: map.MapComponentController, immediateWeather: boolean): void {
    try {
      const pos: mapCommon.CameraPosition = ctrl.getCameraPosition();
      const wgs: LatLon = gcj02ToWgs84(pos.target.latitude, pos.target.longitude);
      const movedFromCity: number = distanceKm(this.vm.city.lat, this.vm.city.lon, wgs.lat, wgs.lon);
      this.userDraggedMap = false;
      if (movedFromCity < 0.25) return;

      const bortle: number = IndexGrid.bortleAt(wgs.lat, wgs.lon, 5);
      this.locActionSeq++;
      this.locMode = 'manual';
      this.userLat = wgs.lat;
      this.userLon = wgs.lon;
      this.locSource = '地图选点';
      this.locAccuracy = -1;
      this.routeError = '';
      this.vm.setCustomLocation(this.formatCoord(wgs.lat, wgs.lon), wgs.lat, wgs.lon, bortle);
      this.persistCurrentLocation();
      this.syncDarkHintName();
      this.syncThemeBg(true);
      this.reverseGeocodePlace(wgs.lat, wgs.lon);

      if (immediateWeather) {
        if (this.pinWeatherTimer > 0) { clearTimeout(this.pinWeatherTimer); this.pinWeatherTimer = -1; }
        this.pinWeatherPending = false;
        if (movedFromCity >= 1) {
          this.vm.setWeek([]);
          this.loadAllWeather(false);
        }
      } else if (movedFromCity >= 3) {
        // 防抖 850ms 再拉气象：用户连续拖图找暗夜地时只更新地名与 Bortle，不连环打爆接口
        this.pinWeatherPending = true;
        if (this.pinWeatherTimer > 0) clearTimeout(this.pinWeatherTimer);
        this.pinWeatherTimer = setTimeout(() => {
          this.pinWeatherTimer = -1;
          this.pinWeatherPending = false;
          this.vm.setWeek([]);
          this.loadAllWeather(false);
        }, 850);
      }
    } catch (e) {
      console.warn('NightWindow commitMapCenter failed');
    }
  }

  /** 地图停稳后：自动选中正中图钉落点 + 智能判断缓存命中再决定是否刷新热力图 */
  private handleMapSettled(ctrl: map.MapComponentController): void {
    if (!this.showMap || this.mapCtl !== ctrl) return;
    try {
      const now: number = Date.now();
      // 1. 选点模式下（无激活路线时）用户手动拖动停止：图钉自动选中中心位置
      if ((this.userDraggedMap || now >= this.ignoreIdleUntil) && this.routeInfo.length === 0) {
        this.commitMapCenter(ctrl, false);
      }

      // 2. 交由 drawIndexGrid 内部做视口包含缓存判断：命中时 0 重载、0 网络请求
      this.drawIndexGrid(ctrl, false);
    } catch (e) {
      console.warn('NightWindow handleMapSettled failed');
    }
  }

  private openMap(targetLat?: number, targetLon?: number): void {
    this.showSheet = false;
    this.sampleCount = 0;
    this.lastSampleTs = 0;
    this.pinDragging = false;
    this.userDraggedMap = false;
    this.searchText = '';
    this.searchResults = [];
    this.clearRoute(false);
    this.ignoreIdleUntil = Date.now() + 1100;
    const lat: number = targetLat !== undefined ? targetLat : this.myLat();
    const lon: number = targetLon !== undefined ? targetLon : this.myLon();
    const g: LatLon = wgs84ToGcj02(lat, lon);
    this.mapOptions = {
      position: { target: { latitude: g.lat, longitude: g.lon }, zoom: 9 },
      dayNightMode: mapCommon.DayNightMode.NIGHT,
      myLocationControlsEnabled: true
    };
    this.mapClosing = false;
    this.mapModalAnim = 0;
    this.showMap = true;
    setTimeout(() => {
      if (!this.showMap || this.mapClosing) return;
      this.getUIContext().animateTo({ duration: 320, curve: curves.springMotion(0.42, 0.88) }, () => {
        this.mapModalAnim = 1;
      });
    }, 16);
  }

  private closeMap(): void {
    if (!this.showMap || this.mapClosing) return;
    this.mapClosing = true;
    // 关键保护：若用户刚拖完地图就立刻点关闭（尚未熬完 320ms 停稳防抖），关图前先强制提交当前图钉中心
    if (this.mapCtl !== null && this.userDraggedMap && this.routeInfo.length === 0) {
      this.commitMapCenter(this.mapCtl, true);
    }
    if (this.idleTimer > 0) { clearTimeout(this.idleTimer); this.idleTimer = -1; }
    if (this.gridFetchTimer > 0) { clearTimeout(this.gridFetchTimer); this.gridFetchTimer = -1; }
    if (this.pinWeatherTimer > 0) { clearTimeout(this.pinWeatherTimer); this.pinWeatherTimer = -1; }
    if (this.searchTimer > 0) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
    if (this.pinWeatherPending) {
      this.pinWeatherPending = false;
      this.vm.setWeek([]);
      this.loadAllWeather(false);
    }
    this.gridSeq++;
    this.pinDragging = false;
    this.userDraggedMap = false;
    this.searchResults = [];
    this.pendingRouteDest = null;

    // 先播放平滑向下退场 + 遮罩淡出动画，动画完成后再释放原生 MapComponent 图层并卸载
    this.getUIContext().animateTo({
      duration: 240,
      curve: Curve.EaseIn,
      onFinish: () => {
        this.finishCloseMap();
      }
    }, () => {
      this.mapModalAnim = 0;
    });
  }

  private finishCloseMap(): void {
    this.showMap = false;
    this.clearRoute(false);
    if (this.mapCtl !== null) {
      try {
        const ev: map.MapEventManager = this.mapCtl.getEventManager();
        // 关键：严禁把业务回调传给 ev.off(type, cb)！华为 MapKit 运行时在 off(type, cb) 中会触发传入的 cb，
        // 导致关图瞬间误触发 myLocationButtonClick → 立刻弹回当前位置。不传第二参数即可注销全部监听。
        ev.off('cameraMoveStart');
        ev.off('cameraIdle');
        ev.off('myLocationButtonClick');
      } catch (e) {
        console.warn('detach map camera listeners failed');
      }
    }
    this.releaseHeatmap();
    this.mapCtl = null;
    this.mapClosing = false;
  }

  /** 检查应用是否已获定位授权（不弹窗） */
  private hasLocationPermission(): boolean {
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const at = abilityAccessCtrl.createAtManager();
      return at.checkAccessTokenSync(info.appInfo.accessTokenId, 'ohos.permission.APPROXIMATELY_LOCATION')
        === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (e) {
      return false;
    }
  }

  private mapCallback: (err: BusinessError, ctrl: map.MapComponentController) => void = (
    err: BusinessError, ctrl: map.MapComponentController) => {
    if (err) {
      this.mapError = 'code=' + err.code + ' ' + err.message;
      return;
    }
    this.mapError = '';
    this.mapCtl = ctrl;
    this.heatmapOverlays = [];
    this.worldOverlayActive = false;
    try {
      // 始终显示右下角原生定位按钮；仅在已获授权时开启蓝点图层，点击按钮时按需触发定位授权与切回自动跟随
      ctrl.setMyLocationControlsEnabled(true);
      if (this.hasLocationPermission()) {
        ctrl.setMyLocationEnabled(true);
      }
    } catch (e) {
      console.warn('setMyLocationControlsEnabled failed');
    }
    this.syncCompassPosition(ctrl);

    // 绑定原生相机移动/停稳与右下角定位按钮点击事件
    try {
      const ev: map.MapEventManager = ctrl.getEventManager();
      this.mapMoveStartCb = (reason: number) => {
        if (!this.showMap || this.mapClosing) return;
        this.pinDragging = true;
        // reason === 1 表示用户手指直接拖动地图：立刻解除开图防误触锁，并作废任何飞行中的异步 GPS 定位回调
        if (reason === 1) {
          this.userDraggedMap = true;
          this.ignoreIdleUntil = 0;
          this.locActionSeq++;
        }
        if (this.idleTimer > 0) { clearTimeout(this.idleTimer); this.idleTimer = -1; }
        if (this.gridFetchTimer > 0) { clearTimeout(this.gridFetchTimer); this.gridFetchTimer = -1; }
        if (this.pinWeatherTimer > 0) { clearTimeout(this.pinWeatherTimer); this.pinWeatherTimer = -1; }
        if (this.searchResults.length > 0) this.searchResults = [];
      };
      this.mapIdleCb = () => {
        if (!this.showMap || this.mapClosing) return;
        this.pinDragging = false;
        if (this.idleTimer > 0) clearTimeout(this.idleTimer);
        this.idleTimer = setTimeout(() => {
          this.handleMapSettled(ctrl);
        }, 320);
      };
      this.mapMyLocCb = () => {
        if (!this.showMap || this.mapClosing) return;
        this.useMyLocation();
      };
      ev.on('cameraMoveStart', this.mapMoveStartCb);
      ev.on('cameraIdle', this.mapIdleCb);
      ev.on('myLocationButtonClick', this.mapMyLocCb);
    } catch (e) {
      console.warn('bind map camera listeners failed');
    }

    setTimeout(() => {
      if (this.showMap && this.mapCtl !== null) {
        this.drawIndexGrid(ctrl, false);
        if (this.pendingRouteDest !== null) {
          const dest: DarkHint = this.pendingRouteDest;
          this.pendingRouteDest = null;
          this.planRouteTo(dest.lat, dest.lon, dest.name);
        }
      }
    }, 160);
  }

  /** 每分钟更新时间，跨天自动重算并重取天气，并同步夜间 2 小时实况分桶状态 */
  private tickMinute(): void {
    this.updateClock();
    this.syncFeedbackSlotState();
    if (this.vm.syncToday()) {
      console.info('NightWindow date rolled over, refreshing');
      this.vm.refresh();
      this.syncThemeBg(true);
      this.loadAllWeather(true);
    }
  }

  private updateClock(): void {
    const tz: number = this.vm.tzOffsetMin;
    const hhmm: string = formatClockAt(tz);
    this.clock = tz !== deviceTzOffsetMin() ? (hhmm + ' · ' + formatUtcTag(tz)) : hhmm;
  }

  /** 重力感应：机身倾斜映射成 -1..1，驱动背景景深视差（仅前台启用 + 静止死区节流降功耗） */
  private bindTilt(): void {
    if (this.tiltBound) return;
    if (AppStorage.get<boolean>('appInForeground') === false) return;
    try {
      this.screenRot = display.getDefaultDisplaySync().rotation;
      this.hasBase = false;
      this.tiltSamples = 0;
      sensor.on(sensor.SensorId.GRAVITY, (d: sensor.GravityResponse) => {
        if (!this.hasBase) {
          this.baseGX = d.x;
          this.baseGY = d.y;
          this.hasBase = true;
          return;
        }
        this.baseGX = this.baseGX * 0.997 + d.x * 0.003;
        this.baseGY = this.baseGY * 0.997 + d.y * 0.003;

        const dx: number = d.x - this.baseGX;
        const dy: number = d.y - this.baseGY;

        // 鸿蒙 display.rotation 顺时针计数：0=竖屏 1=右横(挖孔右) 2=倒竖 3=左横(挖孔左)
        let hx: number = dx;
        let vy: number = dy;
        if (this.screenRot === 1) {
          hx = dy; vy = -dx;
        } else if (this.screenRot === 3) {
          hx = -dy; vy = dx;
        } else if (this.screenRot === 2) {
          hx = -dx; vy = -dy;
        }

        const nx: number = Math.max(-1, Math.min(1, hx / 3.0));
        const ny: number = Math.max(-1, Math.min(1, vy / 3.0));
        const nextX: number = this.tiltX * 0.86 + nx * 0.14;
        const nextY: number = this.tiltY * 0.86 + ny * 0.14;

        // 静止死区：机身放平不动时不触发 @Local 脏标记，避免无意义全屏重绘降功耗
        if (Math.abs(nextX - this.tiltX) > 0.008 || Math.abs(nextY - this.tiltY) > 0.008) {
          this.tiltX = nextX;
          this.tiltY = nextY;
        }

        if (this.tiltSamples < 3) {
          this.tiltSamples = this.tiltSamples + 1;
          console.info('NightWindow tilt rot=' + this.screenRot + ' raw=' + d.x.toFixed(2) + '/'
            + d.y.toFixed(2) + ' -> ' + this.tiltX.toFixed(2) + '/' + this.tiltY.toFixed(2));
        }
      }, { interval: 66000000 });
      this.tiltBound = true;
      Logger.info('tilt sensor bound rot=' + this.screenRot.toString());
    } catch (e) {
      console.warn('tilt sensor unavailable');
    }
  }

  /** 立即释放重力传感器（退后台 / 页面隐藏 / 撤回隐私 / 销毁时必须调用，杜绝后台功耗占用） */
  private unbindTilt(): void {
    const wasBound: boolean = this.tiltBound;
    this.tiltBound = false;
    this.hasBase = false;
    if (!wasBound) return;
    try {
      sensor.off(sensor.SensorId.GRAVITY);
      Logger.info('tilt sensor unbound');
    } catch (e) {
      console.warn('sensor off failed');
    }
  }

  private syncScreenRotation(): void {
    try {
      const rot: number = display.getDefaultDisplaySync().rotation;
      if (rot !== this.screenRot) {
        this.screenRot = rot;
        this.hasBase = false;
        this.tiltX = 0;
        this.tiltY = 0;
        this.tiltSamples = 0;
        console.info('NightWindow rotation changed -> ' + rot);
      }
    } catch (e) {
      console.warn('syncScreenRotation failed');
    }
  }

  private async applySafeInsets(): Promise<void> {
    try {
      this.syncScreenRotation();
      const win: window.Window = await window.getLastWindow(getContext(this));
      this.winRef = win;
      if (!this.insetsBound) {
        this.insetsBound = true;
        win.on('windowSizeChange', (sz: window.Size) => {
          const w: number = px2vp(sz.width);
          const h: number = px2vp(sz.height);
          if (w > 100) {
            const nextTier: number = Index.tierOfWidth(w);
            if (nextTier !== this.widthTier) {
              this.widthTier = nextTier;
            }
          }
          if (h > 200) {
            this.lastViewportH = h;
          }
          // 桌面端拖窗时防抖同步安全区，彻底消除逐像素 5 次同步 IPC 造成的卡顿
          if (this.resizeInsetsTimer > 0) clearTimeout(this.resizeInsetsTimer);
          this.resizeInsetsTimer = setTimeout(() => {
            this.resizeInsetsTimer = -1;
            this.applySafeInsets();
          }, 120);
        });
      }
      const sys: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cut: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const rect: window.Rect = win.getWindowProperties().windowRect;
      const winW: number = px2vp(rect.width);
      const winH: number = px2vp(rect.height);
      if (winW > 100) {
        const nextTier: number = Index.tierOfWidth(winW);
        if (nextTier !== this.widthTier) {
          this.widthTier = nextTier;
        }
      }
      if (winH > 200) {
        this.lastViewportH = winH;
      }
      const nextTop: number = px2vp(Math.max(sys.topRect.height, cut.topRect.height));
      const nextBottom: number = px2vp(cut.bottomRect.height);
      const nextLeft: number = px2vp(Math.max(sys.leftRect.width, cut.leftRect.width));
      const nextRight: number = px2vp(Math.max(sys.rightRect.width, cut.rightRect.width));
      const changed: boolean = Math.abs(nextTop - this.insetTop) > 0.5
        || Math.abs(nextBottom - this.insetBottom) > 0.5
        || Math.abs(nextLeft - this.insetLeft) > 0.5
        || Math.abs(nextRight - this.insetRight) > 0.5;
      if (changed) {
        this.insetTop = nextTop;
        this.insetBottom = nextBottom;
        this.insetLeft = nextLeft;
        this.insetRight = nextRight;
        console.info('NightWindow insets top=' + this.insetTop + ' bottom=' + this.insetBottom
          + ' left=' + this.insetLeft + ' right=' + this.insetRight
          + ' win=' + Math.round(winW) + 'x' + Math.round(winH));
      }
    } catch (e) {
      console.warn('applySafeInsets failed');
    }
  }

  /** 启动须在隐私同意后才能运行的联网、定位与重力传感器服务（幂等，只启动一次） */
  private startPrivacyGatedServices(): void {
    if (this.privacyServicesStarted) return;
    this.privacyServicesStarted = true;
    this.bindTilt();
    this.flushFeedback();
    // 先同步尝试读取系统缓存定位再发首帧天气，避免先白查默认城市再立刻重查用户所在城市
    const reqSeqBeforeLocate: number = this.weatherReqSeq;
    this.autoLocateIfGranted();
    if (this.weatherReqSeq === reqSeqBeforeLocate) {
      this.loadAllWeather(false);
    }
    // 每 7 天静默同步一次区域模型偏置表，供冷启动（本地 < 3 晚）平滑兜底
    const ctx: common.Context = getContext(this) as common.Context;
    RegionalBiasStore.syncIfStale(ctx).then((updated: boolean) => {
      if (updated) this.applyLearnedBias();
    }).catch(() => {});
  }

  /** 刷新权限快照与华为官方隐私托管状态 */
  private refreshPermissionsAndPrivacy(forcePrivacy: boolean): void {
    this.permSnap = PermissionCenter.checkAll();
    this.privacyStatus = PrivacyService.queryStatus(forcePrivacy);
    this.permEpoch++;
  }

  /** 收到华为应用市场隐私弹框签署状态变更事件 */
  private onPrivacyStateEvent(agreed: boolean): void {
    this.refreshPermissionsAndPrivacy(true);
    if (agreed || PrivacyService.isAllowed(this.privacyStatus)) {
      this.startPrivacyGatedServices();
    }
  }

  /** 打开右下角 i 抽屉（同步刷新权限与隐私状态） */
  private openDataSheet(page: string = 'main'): void {
    this.sheetPage = page;
    this.refreshPermissionsAndPrivacy(false);
    this.showSheet = true;
  }

  /** 权限中心：申请或管理位置权限 */
  private async handleCenterRequestLocation(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const beforeGranted: boolean = this.permSnap.locationGranted;
    this.permSnap = await PermissionCenter.requestLocation(ctx);
    this.permEpoch++;
    if (this.permSnap.locationGranted) {
      if (!beforeGranted) {
        this.showHint(this.tr('perm_toast_loc_ok'));
      }
      this.autoLocateIfGranted();
    }
  }

  /** 权限中心：申请或管理日历权限 */
  private async handleCenterRequestCalendar(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const beforeGranted: boolean = this.permSnap.calendarGranted;
    this.permSnap = await PermissionCenter.requestCalendar(ctx);
    this.permEpoch++;
    if (this.permSnap.calendarGranted && !beforeGranted) {
      this.showHint(this.tr('perm_toast_cal_ok'));
    }
  }

  /** 权限中心：打开系统应用权限设置页 */
  private async handleOpenSystemSettings(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const ok: boolean = await PermissionCenter.openSystemAppSettings(ctx);
    if (ok) {
      this.showHint(this.tr('perm_toast_sys_open'));
    }
  }

  /** 权限中心：主动拉起华为官方标准化隐私弹框重新同意 */
  private async handleRequestPrivacyConsent(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.privacyStatus = await PrivacyService.requestConsent(ctx);
    this.permEpoch++;
    if (PrivacyService.isAllowed(this.privacyStatus)) {
      this.showHint(this.tr('perm_toast_consent_ok'));
      this.startPrivacyGatedServices();
    }
  }

  /** 权限中心：浏览器打开华为官方托管隐私全文 */
  private handleOpenHostedPrivacy(): void {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    PrivacyService.openPrivacyUrl(ctx, this.privacyStatus.statementUrl);
  }

  /** 权限中心：弹原生确认框后撤回华为官方隐私同意并退出应用 */
  private promptRevokePrivacyConsent(): void {
    try {
      this.getUIContext().showAlertDialog({
        title: this.tr('perm_revoke_dialog_title'),
        message: this.tr('perm_revoke_dialog_msg'),
        autoCancel: true,
        alignment: DialogAlignment.Center,
        primaryButton: {
          value: this.tr('perm_revoke_cancel'),
          fontColor: '#CCCCCC',
          action: () => {}
        },
        secondaryButton: {
          value: this.tr('perm_revoke_confirm'),
          fontColor: '#FF6B6B',
          action: () => {
            this.executeRevokePrivacyConsent();
          }
        }
      });
    } catch (e) {
      this.executeRevokePrivacyConsent();
    }
  }

  private executeRevokePrivacyConsent(): void {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.unbindTilt();
    FeedbackUploader.cancelScheduled();
    this.shareStats = false;
    FeedbackUploader.setShare(ctx, false);
    const revoked: boolean = PrivacyService.revokeConsent();
    if (!revoked) {
      this.showHint(this.tr('perm_revoke_failed'));
      return;
    }
    this.privacyServicesStarted = false;
    this.showSheet = false;
    ctx.terminateSelf().catch((err: BusinessError) => {
      Logger.error('terminateSelf after revoke failed code=' + err.code.toString());
    });
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.curLang = I18n.init(ctx);
    this.curLangPref = I18n.pref();
    this.lastSysLangEpoch = AppStorage.get<number>('sysLangEpoch') ?? 0;
    this.refreshPrompt = I18n.tFor(this.curLang, 'pull_to_refresh');
    this.restoreSavedLocation(ctx);
    this.vm.refresh();
    this.syncThemeBg(false);
    this.applySafeInsets();
    this.applyLearnedBias();
    // 异步解码全球离线 NASA VIIRS 光污染栅格（266KB，~30ms），纯离线数据，不受隐私联网门禁阻断
    ViirsBortle.init(ctx).then((ready: boolean) => {
      if (ready) {
        const realBortle: number = IndexGrid.bortleAt(this.vm.city.lat, this.vm.city.lon, this.vm.city.bortle);
        this.vm.city.bortle = realBortle;
        this.vm.refresh();
        this.syncDarkHintName();
        if (this.vm.dayOffset === 0) this.pushWidgetSnapshot();
      }
    });
    this.loadFavorites();
    this.loadSharePref();
    this.updateClock();
    if (this.minuteTimer > 0) clearInterval(this.minuteTimer);
    this.minuteTimer = setInterval(() => { this.tickMinute(); }, 60000);

    // 监听 UIAbility 前后台事件：避免退后台仅触发 onBackground 不触发 onPageHide、或回前台 onPageShow 早于 onForeground 导致传感器失步
    ctx.eventHub.on('nw_foreground', this.onAbilityFgCb);
    ctx.eventHub.on('nw_background', this.onAbilityBgCb);

    // 接入华为官方隐私管理服务（@kit.AppGalleryKit）：未签署前严禁发起联网、定位与重力传感器监听
    PrivacyService.subscribeStateChange(ctx, (agreed: boolean) => {
      this.onPrivacyStateEvent(agreed);
    });
    this.refreshPermissionsAndPrivacy(true);
    if (PrivacyService.isAllowed(this.privacyStatus)) {
      this.startPrivacyGatedServices();
    } else if (this.privacyStatus.hosted && this.privacyStatus.requireResign) {
      // 托管协议版本更新时主动拉起官方标准化隐私弹框重新征询
      this.handleRequestPrivacyConsent();
    }
  }

  private handleAppForeground(): void {
    this.updateClock();
    this.syncFeedbackSlotState();
    if (this.minuteTimer <= 0) {
      this.minuteTimer = setInterval(() => { this.tickMinute(); }, 60000);
    }
    if (PrivacyService.isAllowed(this.privacyStatus)) {
      if (!this.privacyServicesStarted) {
        this.startPrivacyGatedServices();
      } else {
        this.bindTilt();
      }
    }
  }

  private handleAppBackground(): void {
    // 华为功耗标准：退后台/灭屏必须立刻停掉传感器与周期定时器，零后台硬件占用
    this.unbindTilt();
    if (this.minuteTimer > 0) { clearInterval(this.minuteTimer); this.minuteTimer = -1; }
    if (this.idleTimer > 0) { clearTimeout(this.idleTimer); this.idleTimer = -1; }
    if (this.bgSwapTimer > 0) { clearTimeout(this.bgSwapTimer); this.bgSwapTimer = -1; }
    // 若有挂起的实况反馈防抖任务，退后台前立即补刷最终值
    this.flushFeedbackPendingNow();
  }

  onPageShow(): void {
    const prevLocGranted: boolean = this.permSnap.locationGranted;
    this.refreshPermissionsAndPrivacy(true);
    this.handleAppForeground();
    if (PrivacyService.isAllowed(this.privacyStatus) && this.privacyServicesStarted) {
      if (!prevLocGranted && this.permSnap.locationGranted) {
        this.autoLocateIfGranted();
      }
    }

    const sysEpoch: number = AppStorage.get<number>('sysLangEpoch') ?? 0;
    if (sysEpoch !== this.lastSysLangEpoch) {
      this.lastSysLangEpoch = sysEpoch;
      if (I18n.pref() === 'auto') {
        this.curLang = I18n.lang();
        this.curLangPref = I18n.pref();
        this.langEpoch++;
        this.vm.langEpoch++;
        this.refreshPrompt = I18n.tFor(this.curLang, 'pull_to_refresh');
        this.vm.refresh();
        this.syncDarkHintName();
        this.syncThemeBg(false);
      }
    }
  }

  onPageHide(): void {
    this.handleAppBackground();
  }

  onBackPress(): boolean {
    if (this.showNaviPicker) {
      this.closeNaviPicker();
      return true;
    }
    if (this.showMap) {
      this.closeMap();
      return true;
    }
    return false;
  }

  aboutToDisappear(): void {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      ctx.eventHub.off('nw_foreground', this.onAbilityFgCb);
      ctx.eventHub.off('nw_background', this.onAbilityBgCb);
    } catch (e) {
      // ignore
    }
    PrivacyService.unsubscribeStateChange();
    FeedbackUploader.cancelScheduled();
    if (this.minuteTimer > 0) { clearInterval(this.minuteTimer); this.minuteTimer = -1; }
    if (this.idleTimer > 0) { clearTimeout(this.idleTimer); this.idleTimer = -1; }
    if (this.gridFetchTimer > 0) { clearTimeout(this.gridFetchTimer); this.gridFetchTimer = -1; }
    if (this.pinWeatherTimer > 0) { clearTimeout(this.pinWeatherTimer); this.pinWeatherTimer = -1; }
    if (this.searchTimer > 0) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
    if (this.hintTimer > 0) { clearTimeout(this.hintTimer); this.hintTimer = -1; }
    if (this.bgSwapTimer > 0) { clearTimeout(this.bgSwapTimer); this.bgSwapTimer = -1; }
    if (this.resizeInsetsTimer > 0) { clearTimeout(this.resizeInsetsTimer); this.resizeInsetsTimer = -1; }
    this.releaseHeatmap();
    this.unbindTilt();
  }

  build() {
    Stack() {
      // —— 1. 常驻星空背景（A/B 双槽按需挂载 + Medium 插值降拖窗重采样开销 + 景深视差）——
      Image(this.bgList[this.bgLayerA])
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
        .interpolation(ImageInterpolation.Medium)
        .blur(this.scrollProgress > 0.01 ? this.scrollProgress * 36 : 0)
        .scale({ x: 1.06, y: 1.06 })
        .translate({ x: this.tiltX * 10, y: this.tiltY * 10 })
        .onComplete((e) => {
          if (e !== undefined && e.loadingStatus === 1 && this.waitingBgLayer === 0) {
            this.commitBgFade(0, this.bgSwapToken);
          }
        })

      if (this.bgLayerBMounted) {
        Image(this.bgList[this.bgLayerB])
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .interpolation(ImageInterpolation.Medium)
          .blur(this.scrollProgress > 0.01 ? this.scrollProgress * 36 : 0)
          .opacity(this.bgLayerBOpacity)
          .scale({ x: 1.06, y: 1.06 })
          .translate({ x: this.tiltX * 10, y: this.tiltY * 10 })
          .onComplete((e) => {
            if (e !== undefined && e.loadingStatus === 1 && this.waitingBgLayer === 1) {
              this.commitBgFade(1, this.bgSwapToken);
            }
          })
      }

      Column().width('100%').height('100%').linearGradient({ angle: 90, colors: this.sideVeil })
      Column().width('100%').height('100%').linearGradient({ angle: 180, colors: this.veilColors })
      Column().width('100%').height('100%').linearGradient({ angle: 180, colors: this.topVeil })

      // 向下滚动进入「七天预报」时的渐进暗罩
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .opacity(this.scrollProgress * 0.72)
        .hitTestBehavior(HitTestMode.None)

      // —— 2. 一镜到底主内容：顶部下拉刷新（前景自然下移，绝不叠字）+ 往下滚看未来七天 ——
      Refresh({ refreshing: $$this.refreshing, builder: this.RefreshHeader() }) {
        Scroll(this.scroller) {
          Column() {
            // 第一屏：100% 全屏海报
            this.HeroSection()

            // 第二屏：向下滚动自然浮现的「未来七天」
            this.WeekSection()
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollable(ScrollDirection.Vertical)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onAreaChange((_old: Area, now: Area) => {
          const w: number = Number(now.width);
          const h: number = Number(now.height);
          if (w > 100) {
            const nextTier: number = Index.tierOfWidth(w);
            if (nextTier !== this.widthTier) {
              this.widthTier = nextTier;
            }
          }
          if (h > 200) {
            this.lastViewportH = h;
          }
        })
        .onDidScroll(() => {
          const y: number = this.scroller.currentOffset().yOffset;
          this.scrollProgress = Math.max(0, Math.min(1, y / 260));
        })
      }
      .width('100%')
      .height('100%')
      .pullToRefresh(true)
      .onRefreshing(() => { this.pullToRefresh(); })
      .onStateChange((st: RefreshStatus) => {
        if (st === RefreshStatus.Drag) this.refreshPrompt = I18n.t('pull_to_refresh');
        else if (st === RefreshStatus.OverDrag) this.refreshPrompt = I18n.t('release_to_refresh');
        else if (st === RefreshStatus.Refresh) this.refreshPrompt = I18n.t('refreshing');
      })

      // —— 3. 居中从底向上弹出的「华为花瓣地图」浮窗框（点击城市名触发）——
      if (this.showMap) {
        this.MapModalOverlay()
      }

      // —— 4. 导航软件选择弹层（花瓣地图 / 高德 / 百度 / 腾讯）——
      if (this.showNaviPicker) {
        this.NaviPickerOverlay()
      }

      // —— 5. 顶部短提示胶囊（置顶于所有弹层之上，支持收藏/刷新/限流提示，平滑浮现与淡出）——
      if (this.refreshHint.length > 0) {
        Row() {
          Text(this.refreshHint)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 16, right: 16, top: 7, bottom: 7 })
            .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
            .borderWidth(0.5)
            .borderColor('#38FFFFFF')
            .borderRadius(16)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .position({ top: 76 + this.insetTop, left: 0 })
        .hitTestBehavior(HitTestMode.None)
        .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut })
          .combine(TransitionEffect.translate({ y: -10 }).animation({ duration: 200, curve: Curve.EaseOut })))
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0A0A')
    .bindSheet($$this.showSheet, this.DataSheet(), {
      width: this.isCompact ? '100%' : 560,
      showClose: true,
      preferType: SheetType.BOTTOM,
      height: SheetSize.LARGE,
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      scrollSizeMode: ScrollSizeMode.CONTINUOUS,
      dragBar: true,
      backgroundColor: '#121212',
      onDisappear: () => {
        this.sheetPage = 'main';
        this.flushFeedbackPendingNow();
      }
    })
  }

  /** 下拉刷新头：自带顶部安全区留白，前景整体下移时不与城市名重叠 */
  @Builder
  RefreshHeader() {
    Row({ space: 8 }) {
      LoadingProgress()
        .width(16)
        .height(16)
        .color('#FFFFFF')
      Text(this.refreshPrompt)
        .fontSize(12)
        .fontColor('#E6E6E6')
        .textShadow({ radius: 8, color: '#B3000000' })
    }
    .width('100%')
    .height(48 + this.insetTop)
    .padding({ top: this.insetTop })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
  }

  /** 第一屏：极简星空海报（无 Dock、无左上菜单，点城市弹出居中地图，点右下 i 看详情与设置） */
  @Builder
  HeroSection() {
    Stack({ alignContent: Alignment.BottomStart }) {
      // 顶部居中：城市名（点击弹出居中花瓣地图）+ 日期时间 + 天象/节气小胶囊
      Column() {
        Row({ space: 4 }) {
          Text(this.cityName2)
            .fontSize(this.isMini ? 17 : (this.isCompact ? 19 : 21))
            .minFontSize(this.isMini ? 13 : 15)
            .maxFontSize(this.isMini ? 17 : (this.isCompact ? 19 : 21))
            .fontColor('#FFFFFF')
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
            .textShadow({ radius: 12, color: '#B3000000' })
          Text('▾')
            .fontSize(13)
            .fontColor('#CCFFFFFF')
            .flexShrink(0)
            .textShadow({ radius: 10, color: '#B3000000' })
        }
        .constraintSize({ maxWidth: this.isMini ? '92%' : (this.isCompact ? '88%' : '76%') })
        .padding({ left: 12, right: 10, top: this.isMini ? 4 : 6, bottom: this.isMini ? 4 : 6 })
        .borderRadius(18)
        .onClick(() => { this.openMap(); })

        Text(this.vm.dateText + ' · ' + this.clock)
          .fontSize(this.isMini ? 10 : 11)
          .fontColor('#CCCCCC')
          .textShadow({ radius: 10, color: '#B3000000' })
          .margin({ top: 1 })
          .onClick(() => { this.openMap(); })

        if (this.vm.theme.badge.length > 0) {
          Text(this.vm.theme.badge)
            .fontSize(10)
            .fontColor('#F2F2F2')
            .padding({ left: 10, right: 10, top: 3, bottom: 3 })
            .borderRadius(10)
            .backgroundColor('#4D000000')
            .borderWidth(0.5)
            .borderColor('#38FFFFFF')
            .margin({ top: 5 })
            .onClick(() => { this.openDataSheet('main'); })
        }
      }
      .alignItems(HorizontalAlign.Center)
      .width('100%')
      .padding({
        top: (this.isMini ? 6 : 12) + this.insetTop,
        left: (this.isMini ? 12 : 20) + Math.max(this.insetLeft, this.insetRight),
        right: (this.isMini ? 12 : 20) + Math.max(this.insetLeft, this.insetRight)
      })
      .position({ top: 0, left: 0 })

      // 左下主视觉：清晰分层（等级胶囊 + 滚动大数字 & 熏黑深空仪表盘 + 明确标注的观测窗口与关键因子）
      Column() {
        // 第 1 层：语义色点等级胶囊 + 指数标题（稳重静止，仅变化时原地轻淡入）
        Row({ space: this.isMini ? 8 : 10 }) {
          Row({ space: 6 }) {
            Column()
              .width(7)
              .height(7)
              .borderRadius(4)
              .backgroundColor(this.vm.isAstroOnly ? '#9CA3AF' : this.gradeColor(this.result.total))
              .animation({ duration: 240, curve: Curve.EaseOut })
            SmoothFadeText({
              text: this.vm.isAstroOnly ? this.tr('astro_only_badge') : this.result.grade,
              textSize: this.isMini ? 12 : 13,
              textColor: '#FFFFFF',
              weight: FontWeight.Medium
            })
          }
          .padding({ left: 9, right: 11, top: 4, bottom: 4 })
          .borderRadius(14)
          .backgroundColor('#59000000')
          .borderWidth(0.5)
          .borderColor('#33FFFFFF')

          SmoothFadeText({
            text: this.vm.isAstroOnly ? this.tr('astro_only_title')
              : (this.vm.dayOffset === 0 ? this.tr('tonight_index') : this.tr('night_index')),
            textSize: this.isMini ? 11 : 12,
            textColor: '#CCFFFFFF',
            spacing: 1,
            shadowRadius: 10
          })
        }
        .alignItems(VerticalAlign.Center)

        if (this.vm.isAstroOnly) {
          Row() {
            Text('--')
              .fontSize(this.isMini ? 76 : (this.isCompact ? 104 : 132))
              .maxFontScale(1.1)
              .fontColor('#B3FFFFFF')
              .fontWeight(FontWeight.Lighter)
              .letterSpacing(this.isMini ? -2 : -4)
              .textShadow({ radius: 30, color: '#000000' })

            Column({ space: 5 }) {
              Text(this.trf('moon_illum_line', Math.round(this.result.moonIllum * 100).toString()))
                .fontSize(this.isMini ? 11 : 13)
                .fontColor('#E6E6E6')
                .textShadow({ radius: 8, color: '#B3000000' })
              Text(this.trf('moon_age_days', this.result.moonAge.toFixed(1)) + ' · '
                + (this.result.moonAltDeg > 0
                  ? this.trf('alt_deg', Math.round(this.result.moonAltDeg).toString())
                  : this.tr('below_horizon')))
                .fontSize(this.isMini ? 10 : 11)
                .fontColor('#B3B3B3')
                .textShadow({ radius: 8, color: '#B3000000' })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ left: this.isMini ? 12 : 22, bottom: this.isMini ? 12 : 26 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)
          .margin({ top: 4 })

          Text(this.vm.degradedNote)
            .fontSize(this.isMini ? 11 : 13)
            .fontColor('#F2C27B')
            .textShadow({ radius: 12, color: '#B3000000' })
            .margin({ top: 10 })

          Flex({ wrap: FlexWrap.Wrap }) {
            HeroChip({ label: this.tr('target_label'), value: this.result.targetName })
              .margin({ right: 6, bottom: 6 })
            HeroChip({ label: this.tr('peak_label'), value: Math.round(this.result.alt).toString() + '°' })
              .margin({ right: 6, bottom: 6 })
            HeroChip({ label: this.tr('light_label'), value: 'Bortle ' + this.result.bortle.toString() })
              .margin({ right: 6, bottom: 6 })
          }
          .width('100%')
          .padding({ right: (!this.isMini && this.isCompact) ? 46 : 0 })
          .margin({ top: 8 })
        } else {
          // 第 2 层：声明式滚动大数字 + 暗色深空天文仪表盘（同源绑定，按窗口宽度自适应尺寸）
          Row() {
            AnimatedScoreText({
              value: this.vm.result.total,
              textSize: this.isMini ? 76 : (this.isCompact ? 110 : 142),
              textColor: '#FFFFFF',
              weight: FontWeight.Lighter,
              spacing: this.isMini ? -3 : -6,
              shadowRadius: 30,
              shadowColor: '#000000'
            })

            Text('/100')
              .fontSize(this.isMini ? 13 : (this.isCompact ? 17 : 20))
              .fontColor('#B3FFFFFF')
              .textShadow({ radius: 10, color: '#B3000000' })
              .margin({
                left: this.isMini ? 3 : 6,
                bottom: this.isMini ? 14 : (this.isCompact ? 22 : 28)
              })

            ScoreGauge({
              score: this.vm.result.total,
              refScore: this.vm.mwScore,
              gaugeSize: this.isMini ? 76 : (this.isCompact ? 92 : 108),
              mwLabel: this.tr('mw_short')
            })
              .margin({
                left: this.isMini ? 10 : (this.isCompact ? 16 : 22),
                bottom: this.isMini ? 8 : (this.isCompact ? 15 : 20)
              })
          }
          .alignItems(VerticalAlign.Bottom)
          .margin({ top: 2 })

          // 第 3 层：一眼看懂的观测窗口 + 自动换行信息标签（小窗下自动折行，绝不截断或撞到 i 按钮）
          Column({ space: this.isMini ? 7 : 10 }) {
            Row({ space: 6 }) {
              Text(this.tr('best_window'))
                .fontSize(this.isMini ? 10 : 11)
                .fontColor('#99FFFFFF')
                .textShadow({ radius: 8, color: '#B3000000' })
              SmoothFadeText({
                text: this.result.window !== null
                  ? this.result.window.text
                  : (this.result.wet ? this.tr('no_window_rain') : this.tr('no_window_night')),
                textSize: this.isMini ? 13 : 15,
                textColor: this.result.window === null ? '#CCFFFFFF' : '#FFFFFF',
                weight: FontWeight.Medium,
                spacing: 0.3,
                shadowRadius: 12
              })
            }
            .alignItems(VerticalAlign.Center)

            if (this.result.window === null && this.vm.nextAvailableNight !== null) {
              Row({ space: 6 }) {
                Text(this.tr('nearest_avail'))
                  .fontSize(this.isMini ? 10 : 11)
                  .fontColor('#99FFFFFF')
                  .textShadow({ radius: 8, color: '#B3000000' })
                Text(this.vm.nextAvailableNight!.weekday + ' ' + this.vm.nextAvailableNight!.windowText + ' ›')
                  .fontSize(this.isMini ? 11 : 12)
                  .fontColor('#E6FFFFFF')
                  .textShadow({ radius: 10, color: '#B3000000' })
              }
              .onClick(() => {
                if (this.vm.nextAvailableNight !== null
                  && this.vm.setNightOffset(this.vm.nextAvailableNight!.absOffset)) {
                  this.syncThemeBg(true);
                }
              })
            }

            Flex({ wrap: FlexWrap.Wrap }) {
              HeroChip({ label: this.tr('target_label'), value: this.result.targetName })
                .margin({ right: 6, bottom: 6 })
              HeroChip({ label: this.tr('limit_label'), value: this.result.limit })
                .margin({ right: 6, bottom: 6 })
              HeroChip({ label: this.tr('light_label'), value: 'Bortle ' + this.result.bortle.toString() })
                .margin({ right: 6, bottom: 6 })
            }
            .width('100%')
            .padding({ right: (!this.isMini && this.isCompact) ? 46 : 0 })

            if (this.vm.degradedNote.length > 0) {
              Text(this.vm.degradedNote)
                .fontSize(this.isMini ? 10 : 11)
                .fontColor('#E6C07B')
                .textShadow({ radius: 8, color: '#B3000000' })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .margin({ top: this.isMini ? 8 : 12 })
          .onClick(() => { this.openDataSheet('main'); })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({
        left: (this.isMini ? 16 : (this.isCompact ? 20 : 28)) + this.insetLeft,
        right: (this.isMini ? 16 : (this.isCompact ? 20 : 28)) + this.insetRight,
        bottom: (this.isMini ? 52 : 66) + this.insetBottom
      })
      .constraintSize({ maxWidth: 580 + this.insetLeft + this.insetRight })

      // 底部居中极轻提示：下滑/上推看未来七天
      Column({ space: 1 }) {
        Text(this.tr('week_title'))
          .fontSize(this.isMini ? 10 : 11)
          .fontColor('#B3FFFFFF')
          .textShadow({ radius: 8, color: '#B3000000' })
        Text('⌄')
          .fontSize(this.isMini ? 12 : 14)
          .fontColor('#99FFFFFF')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .opacity(Math.max(0, 1 - this.scrollProgress * 4))
      .position({ left: 0, bottom: (this.isMini ? 10 : 16) + this.insetBottom })
      .onClick(() => {
        if (this.lastViewportH > 0) {
          this.scroller.scrollTo({ xOffset: 0, yOffset: this.lastViewportH * 0.85, animation: true });
        }
      })

      // 右下角统一收口：圆形毛玻璃 i 按钮（小窗下贴底对齐，彻底避让上方信息标签）
      Stack({ alignContent: Alignment.Center }) {
        Text('i')
          .fontSize(this.isMini ? 13 : 15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
      }
      .width(this.isMini ? 32 : 38)
      .height(this.isMini ? 32 : 38)
      .borderRadius(this.isMini ? 16 : 19)
      .backgroundBlurStyle(BlurStyle.COMPONENT_THIN)
      .borderWidth(0.5)
      .borderColor('#40FFFFFF')
      .position({
        right: (this.isMini ? 12 : 24) + this.insetRight,
        bottom: (this.isMini ? 12 : 52) + this.insetBottom
      })
      .onClick(() => { this.openDataSheet('main'); })

      // 右下角版权署名（窄屏/小窗下收进 ⓘ 详情页，避免与底栏「未来七天」重叠；遵循鸿蒙 UX 规范最小 10fp）
      if (!this.isCompact) {
        Text(this.bgCredit[this.bgIndex])
          .fontSize(10)
          .fontColor('#D9D9D9')
          .textAlign(TextAlign.End)
          .maxLines(2)
          .constraintSize({ maxWidth: 320 })
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(8)
          .backgroundColor('#40000000')
          .position({ right: 16 + this.insetRight, bottom: 12 + this.insetBottom })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .parallelGesture(
      PanGesture({ direction: PanDirection.Horizontal, distance: 28 })
        .onActionEnd((e: GestureEvent) => {
          const now: number = Date.now();
          if (Math.abs(e.offsetX) <= 50 || now - this.lastSwipeMs < 320) return;
          this.lastSwipeMs = now;
          try {
            // 符合移动端直觉：往左滑 (offsetX < 0) 翻到下一晚 (+1)，往右滑 (offsetX > 0) 回到上一晚 (-1)
            const delta: number = e.offsetX < 0 ? 1 : -1;
            if (this.vm.changeNight(delta)) {
              this.syncThemeBg(true);
            } else {
              this.showHint(delta < 0 ? I18n.t('already_tonight') : I18n.t('only_7_nights'));
            }
          } catch (err) {
            const error = err as Error;
            console.error('NightWindow swipe failed: ' + error.message);
          }
        })
    )
  }

  /** 第二屏（主页往下滚呈现）：未来七天预报 + 最近暗夜（统一暗色圆角磨砂卡片体系，横竖屏严格齐边） */
  @Builder
  WeekSection() {
    Column({ space: 14 }) {
      Row() {
        Column() {
          Text(this.tr('week_title'))
            .fontSize(16)
            .fontColor('#FFFFFF')
            .fontWeight(FontWeight.Medium)
          Text(this.vm.weekSummary)
            .fontSize(12)
            .fontColor('#A6A6A6')
            .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Start)

        Blank()

        if (this.vm.dayOffset !== 0) {
          Text(this.tr('back_tonight'))
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor('#26FFFFFF')
            .onClick(() => {
              if (this.vm.setNightOffset(0)) {
                this.syncThemeBg(true);
              }
              this.scroller.scrollEdge(Edge.Top);
            })
        }
      }
      .width('100%')
      .padding({ left: 6, right: 6, top: 28, bottom: 2 })

      // 统一的未来七天圆角卡片：选中行内缩圆角高亮，绝不向两侧凸出
      Column() {
        ForEach(this.weekRows, (row: DayScore, idx: number) => {
          Column() {
            if (idx > 0
              && row.absOffset !== this.vm.dayOffset
              && this.weekRows[idx - 1].absOffset !== this.vm.dayOffset) {
              Divider()
                .color('#1FFFFFFF')
                .margin({ left: 16, right: 16 })
            }
            Row() {
              Column() {
                Text(row.label)
                  .fontSize(this.isCompact ? 14 : 15)
                  .fontColor('#FFFFFF')
                  .fontWeight(row.absOffset === this.vm.dayOffset ? FontWeight.Medium : FontWeight.Regular)
                  .maxLines(1)
                Text(row.badge.length > 0 ? (row.weekday + ' · ' + row.badge) : row.weekday)
                  .fontSize(this.isCompact ? 10 : 11)
                  .fontColor(row.badge.length > 0 ? '#E6E6E6' : '#A6A6A6')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .width(this.isMini ? 78 : (this.isCompact ? 92 : 150))

              Text(row.windowText)
                .fontSize(this.isCompact ? 11 : 12)
                .fontColor('#E6E6E6')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)

              Text(row.hasWeather ? row.total.toString() : '--')
                .fontSize(this.isCompact ? 22 : 26)
                .fontColor(row.hasWeather ? '#FFFFFF' : '#80FFFFFF')
                .fontWeight(FontWeight.Lighter)
                .width(this.isCompact ? 38 : 56)
                .textAlign(TextAlign.End)

              Text(row.grade)
                .fontSize(this.isCompact ? 10 : 11)
                .fontColor('#B3B3B3')
                .width(this.isCompact ? 28 : 38)
                .textAlign(TextAlign.End)

              Text('›')
                .fontSize(14)
                .fontColor('#66FFFFFF')
                .margin({ left: this.isCompact ? 4 : 8 })
            }
            .width('100%')
            .padding({
              left: this.isCompact ? 11 : 16,
              right: this.isCompact ? 10 : 14,
              top: this.isCompact ? 12 : 14,
              bottom: this.isCompact ? 12 : 14
            })
            .borderRadius(14)
            .backgroundColor(row.absOffset === this.vm.dayOffset ? '#1EFFFFFF' : Color.Transparent)
            .borderWidth(row.absOffset === this.vm.dayOffset ? 0.5 : 0)
            .borderColor('#33FFFFFF')
            .onClick(() => {
              if (this.vm.setNightOffset(row.absOffset)) {
                this.syncThemeBg(true);
              }
              this.scroller.scrollEdge(Edge.Top);
            })
          }
        }, (row: DayScore) => row.label + '|' + (row.hasWeather ? '1' : '0')
          + '|' + row.total.toString() + '|' + row.windowText + '|' + row.grade
          + '|' + row.badge + '|d' + this.vm.dayOffset.toString())
      }
      .width('100%')
      .padding(6)
      .borderRadius(20)
      .backgroundColor('#12FFFFFF')
      .borderWidth(0.5)
      .borderColor('#24FFFFFF')

      // 与上方七天卡片完全同款语言、同宽齐边的「最近暗夜 / 今夜附近优选」动态推荐卡片（小窗/窄屏自动上下分排，不挤按钮）
      if (this.darkHint !== null) {
        if (this.isCompact) {
          Column({ space: 10 }) {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                Text(this.darkHint!.isClearBest ? this.tr('best_nearby') : this.tr('nearest_dark'))
                  .fontSize(10)
                  .fontColor(this.darkHint!.isClearBest ? '#F0C66B'
                    : (this.darkHint!.weatherPoor ? '#9CA3AF' : '#7BE082'))
                  .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                  .borderRadius(8)
                  .backgroundColor(this.darkHint!.isClearBest ? '#29F0C66B'
                    : (this.darkHint!.weatherPoor ? '#249CA3AF' : '#247BE082'))
                Text(this.darkHint!.name)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .fontWeight(FontWeight.Medium)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
              .width('100%')
              Text(this.darkHint!.bearing + ' ' + this.darkHint!.km.toString()
                + ' km · Bortle ' + this.darkHint!.bortle.toString()
                + (this.darkHint!.weatherTag.length > 0 ? (' · ' + this.darkHint!.weatherTag) : ''))
                .fontSize(11)
                .fontColor(this.darkHint!.weatherPoor ? '#D4A574'
                  : (this.darkHint!.isClearBest ? '#E8D5A3' : '#A6A6A6'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')

            Row({ space: 8 }) {
              Text(this.tr('view_route'))
                .fontSize(11)
                .fontColor('#FFFFFF')
                .textAlign(TextAlign.Center)
                .layoutWeight(1)
                .padding({ top: 7, bottom: 7 })
                .borderRadius(14)
                .backgroundColor('#24FFFFFF')
                .borderWidth(0.5)
                .borderColor('#38FFFFFF')
                .onClick(() => { this.openMapWithDarkSite(this.darkHint!); })

              Text(this.tr('navigate'))
                .fontSize(11)
                .fontColor('#0A0A0A')
                .fontWeight(FontWeight.Medium)
                .textAlign(TextAlign.Center)
                .layoutWeight(1)
                .padding({ top: 7, bottom: 7 })
                .borderRadius(14)
                .backgroundColor('#E6FFFFFF')
                .onClick(() => {
                  this.openNaviPicker(this.darkHint!.lat, this.darkHint!.lon, this.darkHint!.name);
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 14, bottom: 14 })
          .borderRadius(18)
          .backgroundColor('#12FFFFFF')
          .borderWidth(0.5)
          .borderColor(this.darkHint!.isClearBest ? '#4AF0C66B' : '#24FFFFFF')
        } else {
          Row({ space: 10 }) {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                Text(this.darkHint!.isClearBest ? this.tr('best_nearby') : this.tr('nearest_dark'))
                  .fontSize(10)
                  .fontColor(this.darkHint!.isClearBest ? '#F0C66B'
                    : (this.darkHint!.weatherPoor ? '#9CA3AF' : '#7BE082'))
                  .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                  .borderRadius(8)
                  .backgroundColor(this.darkHint!.isClearBest ? '#29F0C66B'
                    : (this.darkHint!.weatherPoor ? '#249CA3AF' : '#247BE082'))
                Text(this.darkHint!.name)
                  .fontSize(15)
                  .fontColor('#FFFFFF')
                  .fontWeight(FontWeight.Medium)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              Text(this.darkHint!.bearing + ' ' + this.darkHint!.km.toString()
                + ' km · Bortle ' + this.darkHint!.bortle.toString()
                + (this.darkHint!.weatherTag.length > 0 ? (' · ' + this.darkHint!.weatherTag) : ''))
                .fontSize(11)
                .fontColor(this.darkHint!.weatherPoor ? '#D4A574'
                  : (this.darkHint!.isClearBest ? '#E8D5A3' : '#A6A6A6'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text(this.tr('view_route'))
              .fontSize(11)
              .fontColor('#FFFFFF')
              .padding({ left: 12, right: 12, top: 7, bottom: 7 })
              .borderRadius(14)
              .backgroundColor('#24FFFFFF')
              .borderWidth(0.5)
              .borderColor('#38FFFFFF')
              .onClick(() => { this.openMapWithDarkSite(this.darkHint!); })

            Text(this.tr('navigate'))
              .fontSize(11)
              .fontColor('#0A0A0A')
              .fontWeight(FontWeight.Medium)
              .padding({ left: 13, right: 13, top: 7, bottom: 7 })
              .borderRadius(14)
              .backgroundColor('#E6FFFFFF')
              .onClick(() => {
                this.openNaviPicker(this.darkHint!.lat, this.darkHint!.lon, this.darkHint!.name);
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 20, right: 18, top: 16, bottom: 16 })
          .borderRadius(20)
          .backgroundColor('#12FFFFFF')
          .borderWidth(0.5)
          .borderColor(this.darkHint!.isClearBest ? '#4AF0C66B' : '#24FFFFFF')
        }
      }

      Text('新ICP备2026008516号-3A')
        .fontSize(10)
        .fontColor('#66FFFFFF')
        .padding({ top: 10, bottom: 36 + this.insetBottom })
        .onClick(() => { this.openBeianLink(); })
    }
    .width('100%')
    .padding({
      left: (this.isMini ? 12 : (this.isCompact ? 16 : 24)) + Math.max(this.insetLeft, this.insetRight),
      right: (this.isMini ? 12 : (this.isCompact ? 16 : 24)) + Math.max(this.insetLeft, this.insetRight)
    })
    .constraintSize({ maxWidth: 760 })
  }

  /** 居中从下往上弹出的华为花瓣地图浮窗框 */
  @Builder
  MapModalOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      // 半透明背景遮罩：点击空白处平滑退下关闭
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#8C000000')
        .opacity(this.mapModalAnim)
        .onClick(() => { this.closeMap(); })

      // 居中圆角地图承载框（从底部弹簧升起）
      Stack({ alignContent: Alignment.Center }) {
        MapComponent({ mapOptions: this.mapOptions, mapCallback: this.mapCallback })
          .width('100%')
          .height('100%')

        // 正中固定图钉（仅在选点模式下显示；路线预览模式下隐藏，改由真实地理锚定的终点图钉精准钉在路线终点）
        if (this.routeInfo.length === 0) {
          Column() {
            // 图钉上方浮标：显示当前选中的地点名与实时 Bortle 等级（防多语长地名裁剪）
            Text(this.pinDragging
              ? this.tr('release_to_pick')
              : (this.cityName2 + ' · B' + this.vm.city.bortle.toString()))
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: '84%' })
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .borderRadius(12)
              .backgroundColor('#B30D0D0D')
              .borderWidth(0.5)
              .borderColor('#4DFFFFFF')
              .margin({ bottom: 6 })
              .translate({ y: this.pinDragging ? -10 : 0 })
              .animation({ duration: 180, curve: Curve.EaseOut })

            // 图钉本体（圆头 + 细针，拖动时轻盈抬起）
            Column() {
              Stack({ alignContent: Alignment.Center }) {
                Column()
                  .width(6)
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor('#F5C869')
              }
              .width(18)
              .height(18)
              .borderRadius(9)
              .backgroundColor('#E6141414')
              .borderWidth(2)
              .borderColor('#FFFFFF')
              Column()
                .width(2)
                .height(14)
                .borderRadius(1)
                .backgroundColor('#FFFFFF')
            }
            .translate({ y: this.pinDragging ? -10 : 0 })
            .animation({ duration: 180, curve: Curve.EaseOut })

            // 地面投影点：精准锚定地图视觉中心
            Column()
              .width(this.pinDragging ? 6 : 10)
              .height(this.pinDragging ? 3 : 4)
              .borderRadius(3)
              .backgroundColor(this.pinDragging ? '#4D000000' : '#99000000')
              .animation({ duration: 180, curve: Curve.EaseOut })
          }
          .alignItems(HorizontalAlign.Center)
          .offset({ y: -28 })
          .hitTestBehavior(HitTestMode.None)
          .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut })
            .combine(TransitionEffect.scale({ x: 0.88, y: 0.88 }).animation({ duration: 180, curve: Curve.EaseOut })))
        }

        // 顶部栏：搜索框 +（大屏展示格点状态）+ 始终可见的关闭按钮 + 收藏/快捷城市条
        Column({ space: this.isMini ? 6 : 8 }) {
          Row({ space: 8 }) {
            // 全球搜索框（小窗自动占满剩余宽度，绝不把右上角 × 挤出屏幕）
            Row({ space: 6 }) {
              Text('⌕')
                .fontSize(this.isMini ? 13 : 14)
                .fontColor('#B3FFFFFF')
              TextInput({
                placeholder: this.isMini ? this.tr('search_ph_compact') : this.tr('search_ph_full'),
                text: this.searchText
              })
                .layoutWeight(1)
                .height(this.isMini ? 34 : 36)
                .fontSize(this.isMini ? 11 : 12)
                .placeholderFont({ size: this.isMini ? 11 : 12 })
                .fontColor('#FFFFFF')
                .placeholderColor('#8CFFFFFF')
                .backgroundColor(Color.Transparent)
                .padding({ left: 0, right: 0 })
                .enterKeyType(EnterKeyType.Search)
                .onChange((val: string) => { this.onSearchInput(val); })
                .onSubmit(() => { this.runSearch(); })
              if (this.searchText.length > 0) {
                Text('×')
                  .fontSize(15)
                  .fontColor('#B3FFFFFF')
                  .padding({ left: 4, right: 2 })
                  .onClick(() => {
                    this.searchText = '';
                    this.searchResults = [];
                    this.searching = false;
                  })
              }
              if (this.searching) {
                LoadingProgress()
                  .width(13)
                  .height(13)
                  .color('#FFFFFF')
              }
            }
            .layoutWeight(this.widthTier <= 3 ? 1 : 0)
            .width(this.widthTier <= 3 ? undefined : '44%')
            .constraintSize(this.widthTier <= 3 ? { minWidth: 0 } : { minWidth: 180, maxWidth: 340 })
            .padding({ left: this.isMini ? 10 : 12, right: this.isMini ? 8 : 10 })
            .borderRadius(18)
            .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
            .borderWidth(0.5)
            .borderColor('#40FFFFFF')

            if (this.widthTier >= 4 && this.gridHint.length > 0) {
              Text(this.gridHint)
                .fontSize(10)
                .fontColor('#CCCCCC')
                .padding({ left: 10, right: 10, top: 7, bottom: 7 })
                .borderRadius(16)
                .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
                .borderWidth(0.5)
                .borderColor('#26FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
            }

            if (this.widthTier >= 4) {
              Blank()
            }

            // 圆形关闭按钮（任何窗口尺寸下均固定在右上角完整可点）
            Stack({ alignContent: Alignment.Center }) {
              Column()
                .width(11)
                .height(1.6)
                .borderRadius(1)
                .backgroundColor('#FFFFFF')
                .rotate({ angle: 45 })
              Column()
                .width(11)
                .height(1.6)
                .borderRadius(1)
                .backgroundColor('#FFFFFF')
                .rotate({ angle: -45 })
            }
            .width(this.isMini ? 32 : 34)
            .height(this.isMini ? 32 : 34)
            .borderRadius(this.isMini ? 16 : 17)
            .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
            .borderWidth(0.5)
            .borderColor('#33FFFFFF')
            .onClick(() => { this.closeMap(); })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // 搜索结果下拉卡片（有结果时浮在快捷城市条上方）
          if (this.searchResults.length > 0) {
            Scroll() {
              Column() {
                ForEach(this.searchResults, (item: PlaceCandidate, idx: number) => {
                  Column() {
                    if (idx > 0) {
                      Divider().color('#24FFFFFF').margin({ left: 12, right: 12 })
                    }
                    Row({ space: 8 }) {
                      Column({ space: 2 }) {
                        Text(item.name)
                          .fontSize(13)
                          .fontColor('#FFFFFF')
                          .fontWeight(FontWeight.Medium)
                          .maxLines(1)
                        if (item.subtitle.length > 0) {
                          Text(item.subtitle)
                            .fontSize(10)
                            .fontColor('#A6A6A6')
                            .maxLines(1)
                        }
                      }
                      .alignItems(HorizontalAlign.Start)
                      .layoutWeight(1)

                      Text('Bortle ' + item.bortle.toString())
                        .fontSize(10)
                        .fontColor(item.bortle <= 3 ? '#7BE082' : (item.bortle <= 6 ? '#E6C66A' : '#F28B66'))
                        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                        .borderRadius(10)
                        .backgroundColor('#26FFFFFF')
                    }
                    .width('100%')
                    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                    .onClick(() => { this.pickSearchResult(item); })
                  }
                }, (item: PlaceCandidate) => item.name + item.latWgs.toFixed(3))
              }
            }
            .width('100%')
            .constraintSize({ maxWidth: 380, maxHeight: 220 })
            .borderRadius(16)
            .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
            .borderWidth(0.5)
            .borderColor('#38FFFFFF')
            .scrollBar(BarState.Off)
          } else {
            // 收藏地点 + 快捷城市切换条（横滑，点选立即飞向该处并更新主屏）
            Scroll() {
              Row({ space: 6 }) {
                ForEach(this.favorites, (fp: FavoritePlace) => {
                  Row({ space: 4 }) {
                    Text('★')
                      .fontSize(10)
                      .fontColor('#F5C869')
                    Text(fp.name)
                      .fontSize(11)
                      .fontColor('#FFFFFF')
                      .fontWeight(FontWeight.Medium)
                    Text('B' + fp.bortle.toString())
                      .fontSize(10)
                      .fontColor('#B3FFFFFF')
                  }
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .borderRadius(14)
                  .backgroundColor('#991A160B')
                  .borderWidth(0.6)
                  .borderColor('#80F5C869')
                  .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut })
                    .combine(TransitionEffect.scale({ x: 0.82, y: 0.82 }).animation({ duration: 200, curve: Curve.EaseOut })))
                  .onClick(() => { this.pickFavorite(fp); })
                }, (fp: FavoritePlace) => fp.id)

                if (this.favorites.length > 0) {
                  Column()
                    .width(1)
                    .height(14)
                    .backgroundColor('#38FFFFFF')
                    .margin({ left: 2, right: 2 })
                }

                ForEach(CITIES, (c: City, i: number) => {
                  Text(I18n.cityNameFor(this.curLang, c.name))
                    .fontSize(11)
                    .maxLines(1)
                    .fontColor(this.vm.cityIndex === i ? '#0A0A0A' : '#E6E6E6')
                    .fontWeight(this.vm.cityIndex === i ? FontWeight.Medium : FontWeight.Regular)
                    .padding({ left: 11, right: 11, top: 6, bottom: 6 })
                    .borderRadius(14)
                    .backgroundColor(this.vm.cityIndex === i ? '#E6FFFFFF' : '#73000000')
                    .borderWidth(0.5)
                    .borderColor(this.vm.cityIndex === i ? '#FFFFFF' : '#33FFFFFF')
                    .onClick(() => { this.selectManualCity(i); })
                }, (c: City) => c.name + '_' + this.curLang)
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }
          if (this.widthTier <= 2 && this.searchResults.length === 0) {
            // 小窗/竖屏精简单行色标 + 状态标签，彻底避开底部操作栏与地图控件，绝不裁剪多语言文字
            Row({ space: 6 }) {
              Row({ space: 8 }) {
                this.CompactLegendDot('#4CAF50', '80+')
                this.CompactLegendDot('#A8C256', '60')
                this.CompactLegendDot('#D9B62B', '40')
                this.CompactLegendDot('#E8892B', '20')
                this.CompactLegendDot('#D8432E', '<20')
              }
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .borderRadius(10)
              .backgroundColor('#800D0D0D')
              .borderWidth(0.5)
              .borderColor('#26FFFFFF')

              if (!this.isMini && this.gridHint.length > 0) {
                Text(this.gridHint)
                  .fontSize(10)
                  .fontColor('#CCCCCC')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .flexShrink(1)
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .borderRadius(10)
                  .backgroundColor('#800D0D0D')
                  .borderWidth(0.5)
                  .borderColor('#26FFFFFF')
              }
            }
            .width('100%')
            .hitTestBehavior(HitTestMode.None)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding({ left: this.isMini ? 10 : 14, right: this.isMini ? 10 : 14, top: this.isMini ? 10 : 14 })
        .position({ top: 0, left: 0 })

        // 左下：磨砂图例（仅宽屏展示，中窄屏已合并到顶部极简单行色标，避免与底部按钮互相遮挡或裁剪）
        if (this.widthTier >= 3) {
          Column({ space: 5 }) {
            Text(this.tr('legend_title')).fontSize(10).fontColor('#B3B3B3').maxLines(1)
            LegendRow({ color: '#4CAF50', label: this.tr('legend_80') })
            LegendRow({ color: '#A8C256', label: this.tr('legend_60') })
            LegendRow({ color: '#D9B62B', label: this.tr('legend_40') })
            LegendRow({ color: '#E8892B', label: this.tr('legend_20') })
            LegendRow({ color: '#D8432E', label: this.tr('legend_0') })
          }
          .alignItems(HorizontalAlign.Start)
          .padding(10)
          .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
          .borderWidth(0.5)
          .borderColor('#26FFFFFF')
          .borderRadius(12)
          .position({ left: 14, bottom: 38 })
          .hitTestBehavior(HitTestMode.None)
        }

        // 底部居中：路线结果浮条 + 当前图钉快捷操作条（小窗紧凑化并避让右下地图原生控件）
        Column({ space: 6 }) {
          if (this.routeInfo.length > 0 || this.routeError.length > 0) {
            Row({ space: 6 }) {
              Text(this.routeInfo.length > 0 ? this.routeInfo : this.routeError)
                .fontSize(this.isMini ? 10 : 11)
                .fontColor(this.routeInfo.length > 0 ? '#7DD3FC' : '#F2C27B')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: this.isMini ? 170 : 320 })
              Text('×')
                .fontSize(13)
                .fontColor('#B3FFFFFF')
                .padding({ left: 4, right: 2 })
                .onClick(() => { this.clearRoute(); })
            }
            .padding({ left: 10, right: 8, top: 5, bottom: 5 })
            .borderRadius(14)
            .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
            .borderWidth(0.5)
            .borderColor(this.routeInfo.length > 0 ? '#5938BDF8' : '#4DF2C27B')
            .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut })
              .combine(TransitionEffect.translate({ y: 12 }).animation({ duration: 200, curve: Curve.EaseOut })))
          }

          Row({ space: this.isMini ? 4 : 6 }) {
            // 收藏 / 已收藏
            Row({ space: 3 }) {
              Text(this.isCurrentFavorited() ? '★' : '☆')
                .fontSize(this.isMini ? 11 : 12)
                .fontColor(this.isCurrentFavorited() ? '#F5C869' : '#FFFFFF')
              Text(this.isCurrentFavorited() ? this.tr('fav_btn_on') : this.tr('fav_btn_off'))
                .fontSize(this.isMini ? 10 : 11)
                .maxLines(1)
                .fontColor(this.isCurrentFavorited() ? '#F5C869' : '#FFFFFF')
            }
            .padding({
              left: this.isMini ? 9 : 12,
              right: this.isMini ? 9 : 12,
              top: 7,
              bottom: 7
            })
            .borderRadius(16)
            .backgroundColor(this.isCurrentFavorited() ? '#40F5C869' : '#26FFFFFF')
            .animation({ duration: 200, curve: Curve.EaseOut })
            .onClick(() => { this.toggleCurrentFavorite(); })

            // 端内路线规划 / 退出路线
            Row({ space: 4 }) {
              if (this.routePlanning) {
                LoadingProgress()
                  .width(11)
                  .height(11)
                  .color('#7DD3FC')
              }
              Text(this.routePlanning
                ? this.tr('route_planning')
                : (this.routeInfo.length > 0 ? this.tr('route_exit') : this.tr('route_btn')))
                .fontSize(this.isMini ? 10 : 11)
                .maxLines(1)
                .fontColor('#FFFFFF')
            }
            .padding({
              left: this.isMini ? 9 : 12,
              right: this.isMini ? 9 : 12,
              top: 7,
              bottom: 7
            })
            .borderRadius(16)
            .backgroundColor(this.routeInfo.length > 0 ? '#4038BDF8' : '#26FFFFFF')
            .animation({ duration: 200, curve: Curve.EaseOut })
            .onClick(() => {
              if (this.routePlanning) return;
              if (this.routeInfo.length > 0) {
                this.clearRoute();
              } else {
                this.planRouteTo(this.vm.city.lat, this.vm.city.lon, this.cityName2);
              }
            })

            // 拉起外部导航软件
            Text(this.tr('navigate'))
              .fontSize(this.isMini ? 10 : 11)
              .maxLines(1)
              .fontColor('#0A0A0A')
              .fontWeight(FontWeight.Medium)
              .padding({
                left: this.isMini ? 11 : 14,
                right: this.isMini ? 11 : 14,
                top: 7,
                bottom: 7
              })
              .borderRadius(16)
              .backgroundColor('#F2FFFFFF')
              .onClick(() => {
                this.openNaviPicker(this.vm.city.lat, this.vm.city.lon, this.cityName2);
              })
          }
          .padding(this.isMini ? 3 : 4)
          .borderRadius(20)
          .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
          .borderWidth(0.5)
          .borderColor('#38FFFFFF')
        }
        .width('100%')
        .padding({ left: 8, right: this.isMini ? 52 : 8 })
        .alignItems(this.isMini ? HorizontalAlign.Start : HorizontalAlign.Center)
        .position({ bottom: this.isMini ? 38 : 44, left: 0 })
        .hitTestBehavior(HitTestMode.None)

        // 右下：花瓣地图审图号（避让地图自带右下定位按钮与左下 Logo；最小 10fp 满足 UX 规范）
        Text(this.isMini ? 'GS(2024)1955' : this.tr('map_credit'))
          .fontSize(10)
          .fontColor('#B3FFFFFF')
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          .borderRadius(8)
          .backgroundColor('#59000000')
          .position({ right: this.isMini ? 52 : 62, bottom: this.isMini ? 12 : 16 })
          .hitTestBehavior(HitTestMode.None)
      }
      .width(this.isMini ? '96%' : (this.isCompact ? '94%' : '88%'))
      .height(this.isMini ? '88%' : (this.isCompact ? '84%' : '78%'))
      .constraintSize({ maxWidth: 820, maxHeight: 580 })
      .onAreaChange((_old: Area, now: Area) => {
        const w: number = Number(now.width);
        if (w > 80 && Math.abs(w - this.mapBoxW) > 1) {
          this.mapBoxW = w;
          this.syncCompassPosition(this.mapCtl);
        }
      })
      .borderRadius(this.isMini ? 18 : 26)
      .clip(true)
      .backgroundColor('#0F0F0F')
      .borderWidth(0.8)
      .borderColor('#38FFFFFF')
      .shadow({ radius: 40, color: '#B3000000', offsetY: 12 })
      .margin({
        top: this.insetTop,
        bottom: this.insetBottom,
        left: this.insetLeft,
        right: this.insetRight
      })
      .opacity(this.mapModalAnim)
      .scale({ x: 0.94 + 0.06 * this.mapModalAnim, y: 0.94 + 0.06 * this.mapModalAnim })
      .translate({ y: (1 - this.mapModalAnim) * 88 })
    }
    .width('100%')
    .height('100%')
  }

  /** 外部导航软件选择弹层（花瓣地图原生导航 + 自动检测高德/百度/腾讯地图，带显式进退场动画） */
  @Builder
  NaviPickerOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .opacity(this.naviPickerAnim)
        .onClick(() => { this.closeNaviPicker(); })

      Column({ space: 10 }) {
        Row() {
          Column({ space: 2 }) {
            Text(this.tr('navi_title'))
              .fontSize(15)
              .fontColor('#FFFFFF')
              .fontWeight(FontWeight.Medium)
            Text(this.trf('navi_to', this.naviDestName))
              .fontSize(11)
              .fontColor('#A6A6A6')
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text('×')
            .fontSize(18)
            .fontColor('#B3FFFFFF')
            .padding({ left: 10, right: 4 })
            .onClick(() => { this.closeNaviPicker(); })
        }
        .width('100%')
        .padding({ bottom: 4 })

        ForEach(this.naviApps, (app: NaviAppOption) => {
          Row() {
            Column({ space: 2 }) {
              Text(app.label)
                .fontSize(13)
                .fontColor('#FFFFFF')
                .fontWeight(FontWeight.Medium)
              Text(app.sub)
                .fontSize(10)
                .fontColor('#999999')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text('›')
              .fontSize(16)
              .fontColor('#80FFFFFF')
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .borderRadius(14)
          .backgroundColor('#1AFFFFFF')
          .borderWidth(0.5)
          .borderColor('#26FFFFFF')
          .onClick(() => { this.launchNaviApp(app.id); })
        }, (app: NaviAppOption) => app.id)
      }
      .width('82%')
      .constraintSize({ maxWidth: 360 })
      .padding(18)
      .borderRadius(22)
      .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
      .borderWidth(0.8)
      .borderColor('#38FFFFFF')
      .shadow({ radius: 32, color: '#B3000000', offsetY: 8 })
      .opacity(this.naviPickerAnim)
      .scale({ x: 0.94 + 0.06 * this.naviPickerAnim, y: 0.94 + 0.06 * this.naviPickerAnim })
      .translate({ y: (1 - this.naviPickerAnim) * 42 })
    }
    .width('100%')
    .height('100%')
  }

  /** 右下角 i 按钮的统一抽屉：底层主滚动流保持原滚动位置，二级「隐私与权限」独立层平滑侧滑推入 */
  @Builder
  DataSheet() {
    Stack() {
      Scroll(this.sheetScroller) {
        Column() {
        // 命中天象 / 节气时置顶展示
        if (this.vm.theme.title.length > 0) {
          Column() {
            Text(this.vm.theme.title)
              .fontSize(15)
              .fontColor('#FFFFFF')
              .fontWeight(FontWeight.Medium)
            Text(this.vm.theme.detail)
              .fontSize(12)
              .fontColor('#CCCCCC')
              .margin({ top: 4 })
              .lineHeight(18)
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ bottom: 14 })

          Divider().color('#33FFFFFF').margin({ bottom: 14 })
        }

        // 观测窗口 + 零审批日历提醒入口
        Row({ space: 8 }) {
          Text(this.vm.dateText)
            .fontSize(12)
            .fontColor('#999999')
          Blank()
          Text(this.vm.isAstroOnly ? this.tr('astro_only_short')
            : (this.result.window === null
              ? (this.result.wet ? this.tr('rain_no_window') : this.tr('no_window_short'))
              : this.result.window.text))
            .fontSize(13)
            .fontColor('#FFFFFF')
          if (!this.vm.isAstroOnly && this.result.window !== null) {
            Text(this.tr('add_reminder'))
              .fontSize(10)
              .fontColor('#E6FFFFFF')
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .borderRadius(10)
              .backgroundColor('#1FFFFFFF')
              .borderWidth(0.5)
              .borderColor('#33FFFFFF')
              .onClick(() => { this.scheduleWindowReminder(); })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ bottom: 10 })

        // 阶段 1：周边今夜实况速报（仅当 0.5° 网格近 2 小时独立来源 >= 3 且与预报偏差明显时显示）
        if (this.crowdNowcastText().length > 0) {
          Row({ space: 6 }) {
            Column()
              .width(5)
              .height(5)
              .borderRadius(2.5)
              .backgroundColor('#7AD7F0')
            Text(this.crowdNowcastText())
              .fontSize(11)
              .fontColor('#D9FFFFFF')
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 7, bottom: 7 })
          .margin({ bottom: 10 })
          .borderRadius(8)
          .backgroundColor('#14FFFFFF')
          .borderWidth(0.5)
          .borderColor('#26FFFFFF')
          .alignItems(VerticalAlign.Center)
        }

        // §7.1 极简逐时云量曲线 + 最佳窗口带（随当地真实日落→日出动态展开，可点按/滑动查看任意小时）
        if (!this.vm.isAstroOnly && this.vm.currentHourly.length > 1) {
          NightCloudChart({
            hourly: this.vm.currentHourly,
            winStart: this.result.window !== null ? this.result.window.start : -1,
            winEnd: this.result.window !== null ? this.result.window.end : -1,
            rangeStart: this.vm.chartStartSlot,
            rangeEnd: this.vm.chartEndSlot,
            langEpoch: this.langEpoch
          })
        }

        // 今夜太阳起落与天文夜（纯离线计算，紧贴逐时云量图，L3 离线模式下照常可用）
        if (this.vm.sunRiseSetText.length > 0 || this.vm.astroNightText.length > 0) {
          if (this.isMini) {
            Column({ space: 3 }) {
              Text(this.vm.sunRiseSetText)
                .fontSize(11)
                .fontColor('#999999')
              Text(this.vm.astroNightText)
                .fontSize(11)
                .fontColor('#B3B3B3')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding({ top: 2, bottom: 12 })
          } else {
            Row() {
              Text(this.vm.sunRiseSetText)
                .fontSize(11)
                .fontColor('#999999')
              Blank()
              Text(this.vm.astroNightText)
                .fontSize(11)
                .fontColor('#B3B3B3')
            }
            .width('100%')
            .padding({ top: 2, bottom: 12 })
          }
        }

        Divider().color('#33FFFFFF')

        // 综合分
        Row() {
          Column() {
            Text(this.tr('total_score'))
              .fontSize(16)
              .fontColor('#FFFFFF')
            Text(this.tr('total_formula'))
              .fontSize(11)
              .fontColor('#999999')
              .margin({ top: 4 })
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Text(this.vm.isAstroOnly ? '--'
            : (this.result.weather.toString() + ' × ' + this.result.sky.toString() + ' = ' + this.result.total.toString()))
            .fontSize(15)
            .fontColor('#FFFFFF')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 14, bottom: 14 })

        Divider().color('#33FFFFFF')

        // 天气分
        Row() {
          Column() {
            Text(this.vm.isAstroOnly ? this.tr('weather_score_none') : this.trf('weather_score', this.result.weather.toString()))
              .fontSize(16)
              .fontColor('#FFFFFF')
            Text(this.vm.isAstroOnly
              ? this.tr('weather_unavail_note')
              : this.tr('weather_parts')
                .replace('{0}', this.result.cloud.toString())
                .replace('{1}', this.result.transp.toString())
                .replace('{2}', this.result.seeing.toString())
                .replace('{3}', this.result.dew.toString())
                .replace('{4}', this.result.wind.toString()))
              .fontSize(11)
              .fontColor('#999999')
              .margin({ top: 4 })
            if (!this.vm.isAstroOnly && this.vm.nightTempNote.length > 0) {
              Text(this.vm.nightTempNote)
                .fontSize(11)
                .fontColor('#B3B3B3')
                .margin({ top: 4 })
            }
            if (!this.vm.isAstroOnly && this.vm.airNote.length > 0) {
              Text(this.vm.airNote)
                .fontSize(11)
                .fontColor('#B3B3B3')
                .margin({ top: 3 })
            }
          }
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ top: 14, bottom: 14 })

        if (this.result.wet) {
          Text(this.tr('rain_zero_note'))
            .fontSize(12)
            .fontColor('#FF6B6B')
            .width('100%')
            .padding({ top: 2, bottom: 12 })
        }

        // 当前天空实况校准（仅夜间 18:00–06:59 开放，按 2 小时时段分桶对齐当小时云量，同档自动去重）
        if (!this.vm.isAstroOnly && this.vm.dayOffset === 0) {
          Column({ space: 8 }) {
            Row({ space: 6 }) {
              Text(this.tr('fb_title'))
                .fontSize(12)
                .fontColor('#CCCCCC')
              if (this.fbInNight && this.fbSlotLabel.length > 0) {
                Text(this.fbSlotLabel)
                  .fontSize(10)
                  .fontColor('#8C8C8C')
              }
              Blank()
              if (this.fbCount > 0) {
                Text(this.tr('fb_reset'))
                  .fontSize(11)
                  .fontColor('#8C8C8C')
                  .padding({ left: 8, top: 2, bottom: 2 })
                  .onClick(() => { this.resetFeedbackCalibration(); })
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            if (this.fbInNight) {
              Row({ space: 6 }) {
                ForEach([0, 1, 2, 3], (val: number) => {
                  Text(this.tr('fb_opt_' + val.toString()))
                    .fontSize(10.5)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .textAlign(TextAlign.Center)
                    .layoutWeight(1)
                    .fontColor(this.fbTodayVal === val ? '#0A0A0A' : '#E6E6E6')
                    .fontWeight(this.fbTodayVal === val ? FontWeight.Medium : FontWeight.Regular)
                    .padding({ top: 7, bottom: 7, left: 3, right: 3 })
                    .borderRadius(12)
                    .backgroundColor(this.fbTodayVal === val ? '#F2FFFFFF' : '#18FFFFFF')
                    .borderWidth(0.5)
                    .borderColor(this.fbTodayVal === val ? '#FFFFFF' : '#2BFFFFFF')
                    .onClick(() => { this.recordTonightFeedback(val); })
                }, (val: number) => val.toString() + '_' + this.curLang + '_' + this.fbTodayVal.toString() + '_' + this.fbSlotLabel)
              }
              .width('100%')
            }

            Text(!this.fbInNight
              ? (this.fbCount >= 3
                ? (this.trf('fb_active', this.fbCount.toString(),
                  (this.fbBias > 0 ? '+' : '') + this.fbBias.toString()) + ' · ' + this.tr('fb_daytime_hint'))
                : this.tr('fb_daytime_hint'))
              : (this.fbCount >= 3
                ? this.trf('fb_active', this.fbCount.toString(),
                  (this.fbBias > 0 ? '+' : '') + this.fbBias.toString())
                : (this.fbCount > 0
                  ? this.trf('fb_progress', this.fbCount.toString())
                  : this.tr('fb_prompt'))))
              .fontSize(10.5)
              .fontColor(this.fbCount >= 3 ? '#7BE082' : '#8C8C8C')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ top: 2, bottom: 14 })
        }

        Divider().color('#33FFFFFF')

        // 银河指数
        Row() {
          Column() {
            Text(this.vm.isAstroOnly ? this.tr('mw_score_none') : this.trf('mw_score', this.vm.mwScore.toString()))
              .fontSize(16)
              .fontColor('#FFFFFF')
            Text(this.vm.isAstroOnly
              ? this.tr('mw_unavail_note')
              : (this.tr('mw_parts')
                .replace('{0}', Math.round(this.vm.mwParts.alt).toString() + '°')
                .replace('{1}', this.vm.mwParts.moonPart.toFixed(2))
                .replace('{2}', this.vm.mwParts.bortlePart.toFixed(2))
                .replace('{3}', this.vm.mwParts.transpPart.toFixed(2))
                .replace('{4}', this.vm.mwParts.cloudPart.toFixed(2))
                + (this.vm.mwParts.precipPart < 1
                  ? this.trf('mw_precip_mul', this.vm.mwParts.precipPart.toFixed(2))
                  : '')))
              .fontSize(11)
              .fontColor('#999999')
              .margin({ top: 4 })
          }
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ top: 14, bottom: 14 })

        Divider().color('#33FFFFFF')

        // 天空分
        Row() {
          Column() {
            Text(this.trf('sky_score', this.result.sky.toString()))
              .fontSize(16)
              .fontColor('#FFFFFF')
            Text('Bortle ' + this.result.bortle.toString() + this.trf('limit_mag_part', this.vm.limitMagText))
              .fontSize(11)
              .fontColor('#999999')
              .margin({ top: 4 })
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Text(this.locSource.length > 0
            ? this.cityName2 + ' · ' + (this.locAccuracy > 0
                ? '±' + Math.round(this.locAccuracy).toString() + ' m'
                : this.tr('loc_city'))
            : this.cityName2)
            .fontSize(12)
            .fontColor('#999999')
        }
        .width('100%')
        .padding({ top: 14, bottom: 14 })

        Divider().color('#33FFFFFF')

        // 月相（§5.1 真实明暗界线 Canvas + 月相名 + 照亮比例与月出/月落时刻）
        Row({ space: 12 }) {
          MoonPhaseView({ moonAge: this.result.moonAge, moonSize: 36 })
          Column() {
            Text(this.vm.moonPhaseLabel)
              .fontSize(16)
              .fontColor('#FFFFFF')
            Text(this.trf('moon_detail_line', this.result.moonAge.toFixed(1),
              Math.round(this.result.moonIllum * 100).toString()))
              .fontSize(11)
              .fontColor('#999999')
              .margin({ top: 4 })
            if (this.vm.moonRiseSetText.length > 0) {
              Text(this.vm.moonRiseSetText)
                .fontSize(11)
                .fontColor('#B3B3B3')
                .margin({ top: 3 })
            }
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Text(this.result.moonAltDeg > 0
            ? this.trf('alt_deg', Math.round(this.result.moonAltDeg).toString())
            : this.tr('below_horizon'))
            .fontSize(12)
            .fontColor('#999999')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 14, bottom: 14 })

        Divider().color('#33FFFFFF')

        // 目标与主要限制
        Row() {
          Column() {
            Text(this.result.targetName)
              .fontSize(16)
              .fontColor('#FFFFFF')
            Text(this.trf('target_alt_line', Math.round(this.result.alt).toString()))
              .fontSize(11)
              .fontColor('#999999')
              .margin({ top: 4 })
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Text(this.trf('main_limit_line', this.result.limit))
            .fontSize(12)
            .fontColor('#FFFFFF')
        }
        .width('100%')
        .padding({ top: 14, bottom: 14 })

        Divider().color('#33FFFFFF')

        // 数据来源与新鲜度
        Row() {
          Column() {
            Text(this.tr('data_source'))
              .fontSize(14)
              .fontColor('#CCCCCC')
            Text(this.vm.degradedNote.length > 0
              ? this.vm.degradedNote
              : (this.vm.weatherOk
                ? ((this.vm.weatherSource === '今夜星服务端' ? this.tr('source_server') : this.vm.weatherSource)
                  + (this.vm.weatherStale ? this.tr('cached_tag') : '')
                  + ' · ' + this.updatedClock())
                : this.tr('no_wx_offline')))
              .fontSize(11)
              .fontColor(this.vm.weatherOk && this.vm.degradedNote.length === 0 ? '#999999' : '#E6C07B')
              .margin({ top: 4 })
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Text(this.tr('refresh_btn'))
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor('#1FFFFFFF')
            .onClick(() => {
              this.showSheet = false;
              this.pullToRefresh();
            })
        }
        .width('100%')
        .padding({ top: 14, bottom: 18 })

        // —— 收藏的观星地点 ——
        Divider().color('#4DFFFFFF')

        Row() {
          Text(this.tr('favorites_title'))
            .fontSize(11)
            .fontColor('#808080')
          Blank()
          Text(this.isCurrentFavorited() ? this.tr('fav_saved_btn') : this.tr('fav_add_btn'))
            .fontSize(11)
            .fontColor(this.isCurrentFavorited() ? '#F5C869' : '#CCCCCC')
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(12)
            .backgroundColor(this.isCurrentFavorited() ? '#29F5C869' : '#1AFFFFFF')
            .onClick(() => { this.toggleCurrentFavorite(); })
        }
        .width('100%')
        .padding({ top: 16, bottom: 8 })

        if (this.favorites.length === 0) {
          Text(this.tr('fav_empty'))
            .fontSize(12)
            .fontColor('#737373')
            .width('100%')
            .padding({ top: 4, bottom: 14 })
        } else {
          Column({ space: 8 }) {
            ForEach(this.favorites, (fp: FavoritePlace) => {
              Row({ space: 8 }) {
                Text('★')
                  .fontSize(12)
                  .fontColor('#F5C869')
                Column({ space: 2 }) {
                  Text(fp.name)
                    .fontSize(14)
                    .fontColor('#FFFFFF')
                    .maxLines(1)
                  Text('Bortle ' + fp.bortle.toString() + ' · ' + fp.lat.toFixed(2) + '°, ' + fp.lon.toFixed(2) + '°')
                    .fontSize(10)
                    .fontColor('#8C8C8C')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .onClick(() => {
                  this.showSheet = false;
                  this.pickFavorite(fp);
                })

                Text(this.tr('navigate'))
                  .fontSize(11)
                  .fontColor('#CCCCCC')
                  .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                  .borderRadius(10)
                  .backgroundColor('#1FFFFFFF')
                  .onClick(() => {
                    this.showSheet = false;
                    this.openNaviPicker(fp.lat, fp.lon, fp.name);
                  })

                Text('×')
                  .fontSize(15)
                  .fontColor('#80FFFFFF')
                  .padding({ left: 6, right: 4, top: 2, bottom: 2 })
                  .onClick(() => { this.removeFavorite(fp.id); })
              }
              .width('100%')
              .padding({ left: 12, right: 10, top: 10, bottom: 10 })
              .borderRadius(12)
              .backgroundColor('#14FFFFFF')
            }, (fp: FavoritePlace) => fp.id)
          }
          .width('100%')
          .padding({ bottom: 14 })
        }

        // —— 以下收纳原「我的」常用功能与关于 ——
        Divider().color('#4DFFFFFF')

        Text(this.tr('settings_title'))
          .fontSize(11)
          .fontColor('#808080')
          .width('100%')
          .padding({ top: 16, bottom: 6 })

        SheetActionRow({
          title: this.tr('map_entry'),
          value: this.cityName2,
          onTap: () => { this.openMap(); }
        })
        SheetActionRow({
          title: this.tr('lang_setting'),
          value: I18n.prefLabelFor(this.curLang, this.curLangPref),
          onTap: () => {
            this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
              this.showLangPicker = !this.showLangPicker;
            });
          }
        })
        if (this.showLangPicker) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(SUPPORTED_LANGS, (opt: LangOption) => {
              Text(opt.code === 'auto' ? I18n.tFor(this.curLang, 'lang_auto') : opt.nativeName)
                .fontSize(12)
                .fontColor(this.curLangPref === opt.code ? '#0A0A0A' : '#E6E6E6')
                .fontWeight(this.curLangPref === opt.code ? FontWeight.Medium : FontWeight.Regular)
                .padding({ left: 11, right: 11, top: 6, bottom: 6 })
                .margin({ right: 8, bottom: 8 })
                .borderRadius(14)
                .backgroundColor(this.curLangPref === opt.code ? '#F2FFFFFF' : '#1AFFFFFF')
                .borderWidth(0.5)
                .borderColor(this.curLangPref === opt.code ? '#FFFFFF' : '#2EFFFFFF')
                .onClick(() => { this.switchLanguage(opt.code); })
            }, (opt: LangOption) => opt.code + '_' + this.curLang + '_' + this.curLangPref)
          }
          .width('100%')
          .padding({ top: 4, bottom: 8 })
        }
        SheetActionRow({
          title: this.tr('perm_center_title'),
          value: this.trf('perm_summary_val', this.permSnap.grantedSensitiveCount.toString()),
          onTap: () => {
            this.refreshPermissionsAndPrivacy(true);
            this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
              this.sheetPage = 'permissions';
            });
          }
        })
        SheetActionRow({
          title: this.tr('version_title'),
          value: this.tr('version_val'),
          onTap: () => {}
        })
        SheetActionRow({
          title: this.tr('credits_title'),
          value: 'ESA/Hubble · ESO · NASA VIIRS',
          onTap: () => {}
        })
        SheetActionRow({
          title: this.tr('beian_title'),
          value: '新ICP备2026008516号-3A',
          onTap: () => { this.openBeianLink(); }
        })
        }
        .width('100%')
        .padding({
          left: this.isMini ? 16 : 24,
          right: this.isMini ? 16 : 24,
          top: 44,
          bottom: 40
        })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .nestedScroll({
        scrollForward: NestedScrollMode.PARENT_FIRST,
        scrollBackward: NestedScrollMode.SELF_FIRST
      })

      if (this.sheetPage !== 'main') {
        PrivacyCenterView({
          activeTab: this.sheetPage,
          curLang: this.curLang,
          isMini: this.isMini,
          permSnap: this.permSnap,
          privacyStatus: this.privacyStatus,
          permEpoch: this.permEpoch,
          shareStats: this.shareStats,
          fbCount: this.fbCount,
          onBack: () => {
            this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseIn }, () => {
              this.sheetPage = 'main';
            });
          },
          onTabChange: (tab: string) => {
            this.sheetPage = tab;
            this.refreshPermissionsAndPrivacy(false);
          },
          onRequestLocation: () => { this.handleCenterRequestLocation(); },
          onRequestCalendar: () => { this.handleCenterRequestCalendar(); },
          onOpenSystemSettings: () => { this.handleOpenSystemSettings(); },
          onToggleShare: (val: boolean) => {
            this.shareStats = val;
            this.toggleShare(val);
          },
          onClearCalibration: () => { this.resetFeedbackCalibration(); },
          onRequestPrivacyConsent: () => { this.handleRequestPrivacyConsent(); },
          onOpenHostedPrivacy: () => { this.handleOpenHostedPrivacy(); },
          onRevokePrivacy: () => { this.promptRevokePrivacyConsent(); }
        })
          .transition(
            TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut })
              .combine(TransitionEffect.translate({ x: 32 }).animation({ duration: 220, curve: Curve.EaseOut }))
          )
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
  }

  @Builder
  CompactLegendDot(color: string, label: string) {
    Row({ space: 3 }) {
      Column()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(color)
      Text(label).fontSize(10).fontColor('#CCCCCC').maxLines(1)
    }
  }

  private veilColors: Array<[ResourceColor, number]> = [
    ['#00000000', 0.58],
    ['#1F000000', 0.80],
    ['#52000000', 1.0]
  ];

  private topVeil: Array<[ResourceColor, number]> = [
    ['#40000000', 0.0],
    ['#00000000', 0.16]
  ];

  private sideVeil: Array<[ResourceColor, number]> = [
    ['#4D000000', 0.0],
    ['#1A000000', 0.20],
    ['#00000000', 0.38]
  ];
}

/** 响应式设置行（替代值传递 @Builder，确保 bindSheet 内切换语言立即同步刷新） */
@ComponentV2
struct SheetActionRow {
  @Param title: string = '';
  @Param value: string = '';
  @Event onTap: () => void = () => {};

  build() {
    Row({ space: 8 }) {
      Text(this.title)
        .fontSize(14)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .flexShrink(1)
      Blank()
      Text(this.value)
        .fontSize(12)
        .fontColor('#999999')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '52%' })
      Text('›')
        .fontSize(13)
        .fontColor('#666666')
    }
    .width('100%')
    .padding({ top: 13, bottom: 13 })
    .onClick(() => { this.onTap(); })
  }
}

/** 响应式地图图例行（替代值传递 @Builder，确保多语言切换与文字不裁剪） */
@ComponentV2
struct LegendRow {
  @Param color: string = '#4CAF50';
  @Param label: string = '';

  build() {
    Row({ space: 6 }) {
      Column()
        .width(9)
        .height(9)
        .borderRadius(5)
        .backgroundColor(this.color)
      Text(this.label)
        .fontSize(10)
        .fontColor('#CCCCCC')
        .maxLines(1)
    }
  }
}
