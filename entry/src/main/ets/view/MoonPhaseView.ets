/**
 * 真实月相明暗界线 Canvas 组件（§5.1）：
 *  - 按月龄 θ = 2π × (age / 29.53) 精确绘制 limb 圆弧 + 椭圆明暗界线；
 *  - 盈月（age < 14.77）亮面在右，亏月（age >= 14.77）亮面在左；
 *  - 极简单色白灰，无多余装饰。
 */
@ComponentV2
export struct MoonPhaseView {
  @Param moonAge: number = 0;
  @Param moonSize: number = 38;

  private ctx: CanvasRenderingContext2D =
    new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private ready: boolean = false;

  @Monitor('moonAge', 'moonSize')
  onAgeChanged(): void {
    this.draw();
  }

  build() {
    Canvas(this.ctx)
      .width(this.moonSize)
      .height(this.moonSize)
      .onReady(() => {
        this.ready = true;
        this.draw();
      })
  }

  private draw(): void {
    if (!this.ready) return;
    const c: CanvasRenderingContext2D = this.ctx;
    const s: number = this.moonSize;
    const cx: number = s / 2;
    const cy: number = s / 2;
    const r: number = s / 2 - 2;

    c.clearRect(0, 0, s, s);

    // 暗面月盘底色 + 极细外轮廓
    c.beginPath();
    c.arc(cx, cy, r, 0, Math.PI * 2);
    c.fillStyle = '#222429';
    c.fill();
    c.lineWidth = 0.8;
    c.strokeStyle = 'rgba(255,255,255,0.22)';
    c.stroke();

    const age: number = ((this.moonAge % 29.53) + 29.53) % 29.53;
    const theta: number = (age / 29.53) * Math.PI * 2;
    const waxing: boolean = age < 14.765;
    const cosT: number = Math.cos(theta);
    const steps: number = 44;

    // 亮面多边形：外半圆 limb + 椭圆明暗界线
    c.beginPath();
    if (waxing) {
      // 盈月：右半圆 limb（顶部 -π/2 顺时针到底部 +π/2）
      c.arc(cx, cy, r, -Math.PI / 2, Math.PI / 2, false);
      // 椭圆界线：从底部 φ=π 回到顶部 φ=0
      for (let i: number = steps; i >= 0; i--) {
        const phi: number = (i / steps) * Math.PI;
        const x: number = cx + r * cosT * Math.sin(phi);
        const y: number = cy - r * Math.cos(phi);
        c.lineTo(x, y);
      }
    } else {
      // 亏月：左半圆 limb（顶部 -π/2 逆时针到底部 +π/2）
      c.arc(cx, cy, r, -Math.PI / 2, Math.PI / 2, true);
      // 椭圆界线：从底部 φ=π 回到顶部 φ=0
      for (let i: number = steps; i >= 0; i--) {
        const phi: number = (i / steps) * Math.PI;
        const x: number = cx - r * cosT * Math.sin(phi);
        const y: number = cy - r * Math.cos(phi);
        c.lineTo(x, y);
      }
    }
    c.closePath();
    c.fillStyle = '#EAECEF';
    c.fill();
  }
}
