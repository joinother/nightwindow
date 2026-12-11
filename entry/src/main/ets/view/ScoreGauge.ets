/**
 * 深空天文仪表盘（暗色熏黑玻璃表盘 + 双指针平滑扫动动画）
 * 白金主针 = 观星综合指数；绯红副针 = 银河可见指数
 */
@ComponentV2
export struct ScoreGauge {
  @Param score: number = 0;
  @Param refScore: number = 0;
  @Param gaugeSize: number = 104;
  @Param mwLabel: string = '银河';

  private ctx: CanvasRenderingContext2D =
    new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private ready: boolean = false;
  private lastDrawW: number = 0;
  private lastDrawH: number = 0;

  // 平滑插值状态（60fps 阻尼缓动）
  private curScore: number = 0;
  private curRef: number = 0;
  private startScore: number = 0;
  private startRef: number = 0;
  private targetScore: number = 0;
  private targetRef: number = 0;
  private animStartMs: number = 0;
  private animTimer: number = -1;
  private readonly ANIM_MS: number = 520;

  @Monitor('score', 'refScore', 'gaugeSize', 'mwLabel')
  onValueChange(): void {
    this.startAnimateTo(this.score, this.refScore);
    if (this.ready) {
      this.draw();
    }
  }

  aboutToAppear(): void {
    this.curScore = this.score;
    this.curRef = this.refScore;
    this.targetScore = this.score;
    this.targetRef = this.refScore;
  }

  aboutToDisappear(): void {
    this.stopAnim();
  }

  private stopAnim(): void {
    if (this.animTimer > 0) {
      clearInterval(this.animTimer);
      this.animTimer = -1;
    }
  }

  private startAnimateTo(nextScore: number, nextRef: number): void {
    const s: number = Math.max(0, Math.min(100, nextScore));
    const r: number = Math.max(0, Math.min(100, nextRef));
    if (!this.ready) {
      this.curScore = s;
      this.curRef = r;
      this.targetScore = s;
      this.targetRef = r;
      return;
    }
    if (Math.abs(s - this.curScore) < 0.2 && Math.abs(r - this.curRef) < 0.2) {
      this.curScore = s;
      this.curRef = r;
      this.draw();
      return;
    }
    this.startScore = this.curScore;
    this.startRef = this.curRef;
    this.targetScore = s;
    this.targetRef = r;
    this.animStartMs = Date.now();
    this.stopAnim();
    this.animTimer = setInterval(() => {
      const tRaw: number = Math.min(1, (Date.now() - this.animStartMs) / this.ANIM_MS);
      // easeOutQuart：起步灵动、落位沉稳有阻尼感
      const ease: number = 1 - Math.pow(1 - tRaw, 4);
      this.curScore = this.startScore + (this.targetScore - this.startScore) * ease;
      this.curRef = this.startRef + (this.targetRef - this.startRef) * ease;
      this.draw();
      if (tRaw >= 1) {
        this.curScore = this.targetScore;
        this.curRef = this.targetRef;
        this.stopAnim();
        this.draw();
      }
    }, 16);
  }

  build() {
    Canvas(this.ctx)
      .width(this.gaugeSize)
      .height(this.gaugeSize)
      .onReady(() => {
        this.ready = true;
        this.curScore = this.score;
        this.curRef = this.refScore;
        this.draw();
      })
      .onAreaChange((_old: Area, now: Area) => {
        const w: number = Number(now.width);
        const h: number = Number(now.height);
        if (this.ready && (Math.abs(w - this.lastDrawW) > 1 || Math.abs(h - this.lastDrawH) > 1)) {
          this.lastDrawW = w;
          this.lastDrawH = h;
          this.draw();
        }
      })
  }

  /** 评分 0..100 映射到表盘 135° 起、顺时针 270° */
  private angleFor(v: number): number {
    const t: number = Math.max(0, Math.min(100, v)) / 100;
    return (135 + t * 270) * Math.PI / 180;
  }

  /** 分数对应的语义高光色 */
  private scoreAccent(v: number): string {
    if (v >= 80) return '#5FD46F';
    if (v >= 60) return '#B5D45E';
    if (v >= 40) return '#E8C547';
    if (v >= 20) return '#F29A3E';
    return '#E85642';
  }

  private draw(): void {
    if (!this.ready) return;
    const c: CanvasRenderingContext2D = this.ctx;
    const s: number = this.gaugeSize;
    const cx: number = s / 2;
    const cy: number = s / 2;
    const R: number = s / 2 - 2;

    c.clearRect(0, 0, s, s);

    // 1. 深空熏黑半透表盘底面（与星空背景融为一体）
    const face: CanvasGradient = c.createRadialGradient(cx, cy - R * 0.25, R * 0.08, cx, cy, R);
    face.addColorStop(0, 'rgba(32, 36, 48, 0.72)');
    face.addColorStop(0.75, 'rgba(14, 16, 22, 0.78)');
    face.addColorStop(1, 'rgba(8, 10, 14, 0.86)');
    c.beginPath();
    c.arc(cx, cy, R - 1, 0, Math.PI * 2);
    c.fillStyle = face;
    c.fill();

    // 2. 极细星光金属外圈（上亮下暗微高光）
    const bezel: CanvasGradient = c.createLinearGradient(0, 0, 0, s);
    bezel.addColorStop(0, 'rgba(255, 255, 255, 0.36)');
    bezel.addColorStop(0.5, 'rgba(255, 255, 255, 0.14)');
    bezel.addColorStop(1, 'rgba(255, 255, 255, 0.24)');
    c.beginPath();
    c.arc(cx, cy, R - 1, 0, Math.PI * 2);
    c.lineWidth = 1.2;
    c.strokeStyle = bezel;
    c.stroke();

    // 3. 暗底弧轨（0..100 全程微亮底槽）
    const bandR: number = R * 0.76;
    c.beginPath();
    c.arc(cx, cy, bandR, this.angleFor(0), this.angleFor(100));
    c.lineWidth = R * 0.10;
    c.lineCap = 'round';
    c.strokeStyle = 'rgba(255, 255, 255, 0.10)';
    c.stroke();

    // 4. 分段光谱弧带（克制低饱和底色，提示红→橙→黄→绿等级区间）
    const zones: number[] = [0, 25, 50, 75, 100];
    const zoneColors: string[] = [
      'rgba(216, 67, 46, 0.42)',
      'rgba(232, 137, 43, 0.44)',
      'rgba(217, 182, 43, 0.44)',
      'rgba(76, 175, 80, 0.48)'
    ];
    c.lineCap = 'butt';
    for (let i = 0; i < 4; i++) {
      c.beginPath();
      c.arc(cx, cy, bandR, this.angleFor(zones[i]), this.angleFor(zones[i + 1]));
      c.lineWidth = R * 0.085;
      c.strokeStyle = zoneColors[i];
      c.stroke();
    }

    // 5. 动态进度高亮弧（随 curScore 实时延展，视觉反馈极强）
    if (this.curScore > 0.5) {
      c.beginPath();
      c.arc(cx, cy, bandR, this.angleFor(0), this.angleFor(this.curScore));
      c.lineWidth = R * 0.105;
      c.lineCap = 'round';
      c.strokeStyle = this.scoreAccent(this.curScore);
      c.stroke();
    }

    // 6. 精细天文刻度与数字（0 / 20 / 40 / 60 / 80 / 100）
    for (let k = 0; k <= 20; k++) {
      const v: number = k * 5;
      const a: number = this.angleFor(v);
      const major: boolean = (k % 4 === 0);
      const r1: number = R * 0.92;
      const r2: number = R * (major ? 0.84 : 0.88);
      c.beginPath();
      c.moveTo(cx + Math.cos(a) * r1, cy + Math.sin(a) * r1);
      c.lineTo(cx + Math.cos(a) * r2, cy + Math.sin(a) * r2);
      c.strokeStyle = major ? 'rgba(255, 255, 255, 0.62)' : 'rgba(255, 255, 255, 0.22)';
      c.lineWidth = major ? 1.1 : 0.7;
      c.stroke();

      if (major) {
        const rt: number = R * 0.58;
        const tickFont: number = Math.max(6.2, Math.round(s * 0.074 * 10) / 10);
        c.font = tickFont.toString() + 'vp sans-serif';
        c.fillStyle = 'rgba(255, 255, 255, 0.58)';
        c.textAlign = 'center';
        c.textBaseline = 'middle';
        c.fillText(v.toString(), cx + Math.cos(a) * rt, cy + Math.sin(a) * rt);
      }
    }

    // 6.5 表盘底部开口内嵌红针副读数窗（银河指数，精密仪表风格，按表盘直径自适应缩放）
    const scale: number = s / 108;
    const mwNum: string = Math.round(this.curRef).toString();
    const subY: number = cy + R * 0.56;
    const valY: number = cy + R * 0.79;
    const lbl: string = this.mwLabel.length > 0 ? this.mwLabel : 'MW';
    const subFont: number = Math.max(6.0, Math.round((lbl.length > 4 ? 6.8 : 8) * scale * 10) / 10);
    const valFont: number = Math.max(8.5, Math.round(11 * scale * 10) / 10);
    c.font = subFont.toString() + 'vp sans-serif';
    const textW: number = c.measureText(lbl).width;
    const dashW: number = 6 * scale;
    const gapW: number = 3 * scale;
    const totalW: number = dashW + gapW + textW;
    const startX: number = cx - totalW / 2;
    // 顶部极细绯红短标线，一眼呼应红针
    c.beginPath();
    c.moveTo(startX, subY);
    c.lineTo(startX + dashW, subY);
    c.lineWidth = Math.max(1.2, 1.6 * scale);
    c.lineCap = 'round';
    c.strokeStyle = '#FF645C';
    c.stroke();

    c.fillStyle = 'rgba(255, 255, 255, 0.72)';
    c.textAlign = 'left';
    c.textBaseline = 'middle';
    c.fillText(lbl, startX + dashW + gapW, subY);

    c.font = '500 ' + valFont.toString() + 'vp sans-serif';
    c.fillStyle = this.curRef >= 40 ? '#FF8B84' : 'rgba(255, 255, 255, 0.90)';
    c.textAlign = 'center';
    c.textBaseline = 'middle';
    c.fillText(mwNum, cx, valY);

    // 7. 银河指数副针（绯红色、短细）
    const aRef: number = this.angleFor(this.curRef);
    c.beginPath();
    c.moveTo(cx - Math.cos(aRef) * R * 0.12, cy - Math.sin(aRef) * R * 0.12);
    c.lineTo(cx + Math.cos(aRef) * R * 0.52, cy + Math.sin(aRef) * R * 0.52);
    c.lineWidth = 1.6;
    c.strokeStyle = '#FF645C';
    c.lineCap = 'round';
    c.stroke();

    // 8. 观星综合主针（高亮纯白、修长醒目）
    const aCur: number = this.angleFor(this.curScore);
    c.beginPath();
    c.moveTo(cx - Math.cos(aCur) * R * 0.18, cy - Math.sin(aCur) * R * 0.18);
    c.lineTo(cx + Math.cos(aCur) * R * 0.70, cy + Math.sin(aCur) * R * 0.70);
    c.lineWidth = 2.2;
    c.strokeStyle = '#FFFFFF';
    c.lineCap = 'round';
    c.stroke();

    // 9. 中心琥珀金轴帽
    c.beginPath();
    c.arc(cx, cy, R * 0.115, 0, Math.PI * 2);
    const hub: CanvasGradient = c.createLinearGradient(cx - 5, cy - 5, cx + 5, cy + 5);
    hub.addColorStop(0, '#F5D68A');
    hub.addColorStop(1, '#A67E32');
    c.fillStyle = hub;
    c.fill();

    c.beginPath();
    c.arc(cx, cy, R * 0.045, 0, Math.PI * 2);
    c.fillStyle = '#14161D';
    c.fill();
  }
}
