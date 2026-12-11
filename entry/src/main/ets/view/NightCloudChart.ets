import { HourlyWeather } from '../core/data/Models';
import { HOURS } from '../core/score/Score';
import { I18n } from '../common/I18n';

/**
 * 极简夜间逐时云量曲线 + 最佳窗口带（§7.1）：
 *  - 单色白层级 + 微透窗口带 + 有雨时显示淡蓝降水柱；
 *  - 随目的地真实日落→日出动态展开横轴（覆盖 16:00–10:00⁺¹ 宽夜载体）；
 *  - 支持点按/滑动查看任意夜间小时的云量、降水、温度、风速。
 */
@ComponentV2
export struct NightCloudChart {
  @Param hourly: HourlyWeather[] = [];
  @Param winStart: number = -1;
  @Param winEnd: number = -1;
  @Param rangeStart: number = 6;
  @Param rangeEnd: number = 18;
  @Param langEpoch: number = 0;

  @Local selectedIdx: number = 10;
  private ctx: CanvasRenderingContext2D =
    new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private ready: boolean = false;
  private chartW: number = 300;
  private resizeDrawTimer: number = -1;
  private readonly CHART_H: number = 112;
  private readonly PAD_L: number = 34;
  private readonly PAD_R: number = 10;
  private readonly PAD_T: number = 12;
  private readonly PAD_B: number = 22;

  private effStart(): number {
    const maxI: number = Math.max(0, this.hourly.length - 1);
    return Math.max(0, Math.min(maxI, this.rangeStart));
  }

  private effEnd(): number {
    const maxI: number = Math.max(0, this.hourly.length - 1);
    const s: number = this.effStart();
    return Math.max(s, Math.min(maxI, this.rangeEnd));
  }

  aboutToAppear(): void {
    this.pickDefaultHour();
  }

  aboutToDisappear(): void {
    if (this.resizeDrawTimer > 0) {
      clearTimeout(this.resizeDrawTimer);
      this.resizeDrawTimer = -1;
    }
  }

  @Monitor('hourly', 'winStart', 'winEnd', 'rangeStart', 'rangeEnd')
  onDataChanged(): void {
    this.pickDefaultHour();
    this.draw();
  }

  @Monitor('selectedIdx')
  onSelectionChanged(): void {
    this.draw();
  }

  private pickDefaultHour(): void {
    if (this.hourly.length === 0) return;
    const s: number = this.effStart();
    const e: number = this.effEnd();
    if (this.winStart >= 0 && this.winEnd >= this.winStart) {
      const mid: number = Math.floor((this.winStart + this.winEnd) / 2);
      this.selectedIdx = Math.max(s, Math.min(e, mid));
      return;
    }
    let best: number = s;
    for (let i: number = s + 1; i <= e; i++) {
      if (this.hourly[i].cloud < this.hourly[best].cloud) best = i;
    }
    this.selectedIdx = best;
  }

  private hourLabel(idx: number): string {
    const h: number = idx >= 0 && idx < HOURS.length ? HOURS[idx] : 0;
    return (h < 10 ? '0' : '') + h.toString() + ':00';
  }

  private selectedSummary(): string {
    const _l: number = this.langEpoch;
    if (this.hourly.length === 0) return '';
    const idx: number = Math.max(this.effStart(), Math.min(this.effEnd(), this.selectedIdx));
    const hw: HourlyWeather = this.hourly[idx];
    let txt: string = this.hourLabel(idx) + ' · ' + I18n.t('cloud_short') + ' ' + Math.round(hw.cloud).toString() + '%';
    if (hw.precip >= 0.1) {
      txt += ' · ' + I18n.t('rain_short_unit') + ' ' + hw.precip.toFixed(1) + 'mm';
    }
    txt += ' · ' + Math.round(hw.temp).toString() + '°C';
    if (hw.windSpeed > 0) {
      txt += ' · ' + I18n.t('wind_short') + ' ' + Math.round(hw.windSpeed).toString() + 'km/h';
    }
    return txt;
  }

  private updateIndexFromX(localX: number): void {
    const s: number = this.effStart();
    const e: number = this.effEnd();
    const span: number = e - s;
    if (span <= 0) return;
    const plotW: number = Math.max(1, this.chartW - this.PAD_L - this.PAD_R);
    const ratio: number = Math.max(0, Math.min(1, (localX - this.PAD_L) / plotW));
    const idx: number = s + Math.round(ratio * span);
    if (idx !== this.selectedIdx) {
      this.selectedIdx = idx;
    }
  }

  private draw(): void {
    if (!this.ready || this.chartW <= 40) return;
    const c: CanvasRenderingContext2D = this.ctx;
    const w: number = this.chartW;
    const h: number = this.CHART_H;
    const s0: number = this.effStart();
    const s1: number = this.effEnd();
    const span: number = s1 - s0;
    const n: number = span + 1;

    c.clearRect(0, 0, w, h);
    if (this.hourly.length < 2 || n < 2) return;

    const plotL: number = this.PAD_L;
    const plotR: number = w - this.PAD_R;
    const plotT: number = this.PAD_T;
    const plotB: number = h - this.PAD_B;
    const plotW: number = Math.max(1, plotR - plotL);
    const plotH: number = Math.max(1, plotB - plotT);

    const xOf = (globalIdx: number): number => plotL + ((globalIdx - s0) / span) * plotW;
    const yOfCloud = (cloud: number): number => {
      const clamped: number = Math.max(0, Math.min(100, cloud));
      return plotB - (clamped / 100) * plotH;
    };

    // 1. 极淡横向参考发丝线（0% / 50% / 100%）
    c.lineWidth = 0.6;
    c.strokeStyle = 'rgba(255,255,255,0.09)';
    c.fillStyle = 'rgba(255,255,255,0.45)';
    c.font = '10vp sans-serif';
    c.textAlign = 'right';
    c.textBaseline = 'middle';
    const levels: number[] = [0, 50, 100];
    for (const lv of levels) {
      const y: number = yOfCloud(lv);
      c.beginPath();
      c.moveTo(plotL, y);
      c.lineTo(plotR, y);
      c.stroke();
      c.fillText(lv.toString() + '%', plotL - 5, y);
    }

    // 2. 最佳窗口柔和亮带（winEnd 对应结束前一小时的起点，右边界延伸到 winEnd+1 与文案严格对齐）
    if (this.winStart >= 0 && this.winEnd >= this.winStart && this.winStart <= s1 && (this.winEnd + 1) >= s0) {
      const wStart: number = Math.max(s0, Math.min(s1, this.winStart));
      const wEnd: number = Math.max(wStart + 1, Math.min(s1, this.winEnd + 1));
      const x1: number = xOf(wStart);
      const x2: number = xOf(wEnd);
      c.fillStyle = 'rgba(255,255,255,0.08)';
      c.fillRect(x1, plotT, Math.max(4, x2 - x1), plotH);
      // 窗口顶边细白指示线
      c.fillStyle = 'rgba(255,255,255,0.52)';
      c.fillRect(x1, plotT, Math.max(4, x2 - x1), 1.5);
    }

    // 3. 降水微柱（仅在有降水小时出现，不制造多余视觉干扰）
    const barW: number = Math.max(3, Math.min(10, plotW / (n * 2.2)));
    for (let i: number = s0; i <= s1; i++) {
      const p: number = this.hourly[i].precip;
      if (p < 0.08) continue;
      const ratio: number = Math.min(1, p / 4.0);
      const bh: number = Math.max(4, ratio * plotH * 0.65);
      const cx: number = xOf(i);
      c.fillStyle = 'rgba(125,211,252,0.45)';
      c.fillRect(cx - barW / 2, plotB - bh, barW, bh);
    }

    // 4. 云量平滑折线下方微渐隐填充
    c.beginPath();
    c.moveTo(xOf(s0), plotB);
    for (let i: number = s0; i <= s1; i++) {
      c.lineTo(xOf(i), yOfCloud(this.hourly[i].cloud));
    }
    c.lineTo(xOf(s1), plotB);
    c.closePath();
    const grad: CanvasGradient = c.createLinearGradient(0, plotT, 0, plotB);
    grad.addColorStop(0, 'rgba(255,255,255,0.16)');
    grad.addColorStop(1, 'rgba(255,255,255,0.01)');
    c.fillStyle = grad;
    c.fill();

    // 5. 纯白云量折线
    c.beginPath();
    for (let i: number = s0; i <= s1; i++) {
      const x: number = xOf(i);
      const y: number = yOfCloud(this.hourly[i].cloud);
      if (i === s0) c.moveTo(x, y);
      else c.lineTo(x, y);
    }
    c.lineWidth = 1.8;
    c.lineJoin = 'round';
    c.lineCap = 'round';
    c.strokeStyle = 'rgba(255,255,255,0.92)';
    c.stroke();

    // 6. 当前选中小时竖向参考线与圆点
    const sel: number = Math.max(s0, Math.min(s1, this.selectedIdx));
    const sx: number = xOf(sel);
    const sy: number = yOfCloud(this.hourly[sel].cloud);
    c.beginPath();
    c.moveTo(sx, plotT);
    c.lineTo(sx, plotB);
    c.lineWidth = 0.8;
    c.strokeStyle = 'rgba(255,255,255,0.32)';
    c.stroke();

    c.beginPath();
    c.arc(sx, sy, 3.6, 0, Math.PI * 2);
    c.fillStyle = '#121212';
    c.fill();
    c.lineWidth = 1.8;
    c.strokeStyle = '#FFFFFF';
    c.stroke();

    // 7. 横轴时间刻度（按真实日落→日出动态均匀分布 5 个刻度）
    c.fillStyle = 'rgba(255,255,255,0.50)';
    c.font = '10vp sans-serif';
    c.textBaseline = 'top';
    const ticks: number[] = [];
    for (let k: number = 0; k <= 4; k++) {
      const ti: number = s0 + Math.round((span * k) / 4);
      if (ticks.length === 0 || ticks[ticks.length - 1] !== ti) {
        ticks.push(ti);
      }
    }
    for (let k: number = 0; k < ticks.length; k++) {
      const ti: number = ticks[k];
      c.textAlign = k === 0 ? 'left' : (k === ticks.length - 1 ? 'right' : 'center');
      c.fillText(this.hourLabel(ti), xOf(ti), plotB + 6);
    }
  }

  build() {
    Column({ space: 6 }) {
      Row() {
        Text(this.langEpoch >= 0 ? I18n.t('hourly_cloud') : '')
          .fontSize(11)
          .fontColor('#8C8C8C')
        Blank()
        Text(this.selectedSummary())
          .fontSize(11)
          .fontColor('#E6E6E6')
      }
      .width('100%')

      Canvas(this.ctx)
        .width('100%')
        .height(this.CHART_H)
        .onAreaChange((_old: Area, now: Area) => {
          const w: number = Number(now.width);
          if (w > 40 && Math.abs(w - this.chartW) > 1) {
            this.chartW = w;
            // 拖拉窗口时合并高频重绘，避免 PC 端逐像素清画布引发卡顿
            if (this.resizeDrawTimer > 0) {
              clearTimeout(this.resizeDrawTimer);
            }
            this.resizeDrawTimer = setTimeout(() => {
              this.resizeDrawTimer = -1;
              this.draw();
            }, 32);
          }
        })
        .onReady(() => {
          this.ready = true;
          this.draw();
        })
        .onTouch((e: TouchEvent) => {
          if (e.touches.length > 0 && (e.type === TouchType.Down || e.type === TouchType.Move)) {
            this.updateIndexFromX(e.touches[0].x);
          }
        })
    }
    .width('100%')
    .padding({ top: 12, bottom: 10 })
  }
}
