import { DayData } from '../data/Models';

/** 数据来源标记，用于「数据」页展示与降级判断 */
export enum WeatherSourceKind {
  WEATHER_KIT = '华为 Weather Kit',
  QWEATHER = '和风天气',
  OPEN_METEO = 'Open-Meteo（开发用）',
  CACHE = '本地缓存',
  NONE = '无预报'
}

/** 阶段 1：周边 0.5° 网格近 2 小时匿名实况聚合（严格 K >= 3） */
export class CrowdNowcast {
  n: number = 0;         // 独立匿名反馈来源数（>= 3）
  level: number = 0;     // 0 无云透亮 / 1 少量薄云 / 2 多云遮挡 / 3 阴天无星
  obsCloud: number = 0;  // 对应客观云量中值（5 / 25 / 55 / 90）
  updatedAt: number = 0; // 最近一次反馈 epoch ms
}

/** 一次取数的结果 */
@ObservedV2
export class WeatherBundle {
  @Trace day: DayData = new DayData();
  @Trace source: string = WeatherSourceKind.NONE;
  @Trace updatedAt: number = 0;   // epoch ms
  @Trace stale: boolean = false;  // 是否来自缓存或陈旧兜底
  @Trace degraded: string = '';   // '' | 'quota' | 'offline'
  @Trace ok: boolean = false;
  @Trace crowd: CrowdNowcast | null = null;
}
