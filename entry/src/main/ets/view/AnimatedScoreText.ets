/**
 * 声明式原生数字翻牌组件（HarmonyOS Native NumericTextTransition）：
 * 直接由旧值平滑翻牌至新值（带微模糊与升降方向），不逐帧滚播中间数字，
 * 与 ScoreGauge 同源绑定 vm.result.total / vm.mwScore，绝不脱节。
 */
@ComponentV2
export struct AnimatedScoreText {
  @Param value: number = 0;
  @Param prefix: string = '';
  @Param textSize: number = 142;
  @Param textColor: ResourceColor = '#FFFFFF';
  @Param weight: FontWeight = FontWeight.Lighter;
  @Param spacing: number = 0;
  @Param shadowRadius: number = 10;
  @Param shadowColor: ResourceColor = '#B3000000';

  @Local flipTransition: NumericTextTransition = new NumericTextTransition({
    flipDirection: FlipDirection.UP,
    enableBlur: true
  });
  private lastVal: number = -1;

  aboutToAppear(): void {
    this.lastVal = this.value;
  }

  @Monitor('value')
  onTargetChanged(): void {
    if (this.lastVal >= 0 && this.value !== this.lastVal) {
      const dir: FlipDirection = this.value > this.lastVal
        ? FlipDirection.UP
        : FlipDirection.DOWN;
      this.flipTransition = new NumericTextTransition({
        flipDirection: dir,
        enableBlur: true
      });
    }
    this.lastVal = this.value;
  }

  build() {
    Row() {
      if (this.prefix.length > 0) {
        Text(this.prefix)
          .fontSize(this.textSize)
          .maxFontScale(this.textSize >= 48 ? 1.1 : 1.45)
          .fontColor(this.textColor)
          .fontWeight(this.weight)
          .letterSpacing(this.spacing)
          .textShadow({ radius: this.shadowRadius, color: this.shadowColor })
      }
      Text(Math.max(0, Math.round(this.value)).toString())
        .fontSize(this.textSize)
        .maxFontScale(this.textSize >= 48 ? 1.1 : 1.45)
        .fontColor(this.textColor)
        .fontWeight(this.weight)
        .letterSpacing(this.spacing)
        .textShadow({ radius: this.shadowRadius, color: this.shadowColor })
        .contentTransition(this.flipTransition)
    }
    .alignItems(VerticalAlign.Center)
  }
}

/**
 * 原地轻淡入文本（@ComponentV2）：
 * 内容不变时完全静止、零抖动；仅在文本确实变化时做 220ms 原地轻淡入，无上下跳动。
 */
@ComponentV2
export struct SmoothFadeText {
  @Param text: string = '';
  @Param textSize: number = 14;
  @Param textColor: ResourceColor = '#FFFFFF';
  @Param weight: FontWeight = FontWeight.Normal;
  @Param spacing: number = 0;
  @Param shadowRadius: number = 0;
  @Param shadowColor: ResourceColor = '#B3000000';

  @Local fadeOpacity: number = 1;
  private lastText: string = '';
  private fadeTimer: number = -1;

  aboutToAppear(): void {
    this.lastText = this.text;
  }

  aboutToDisappear(): void {
    if (this.fadeTimer > 0) {
      clearTimeout(this.fadeTimer);
      this.fadeTimer = -1;
    }
  }

  @Monitor('text')
  onTextChanged(): void {
    if (this.lastText.length > 0 && this.text !== this.lastText) {
      if (this.fadeTimer > 0) clearTimeout(this.fadeTimer);
      this.fadeOpacity = 0.25;
      this.fadeTimer = setTimeout(() => {
        this.fadeTimer = -1;
        this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
          this.fadeOpacity = 1;
        });
      }, 16);
    }
    this.lastText = this.text;
  }

  build() {
    Text(this.text)
      .fontSize(this.textSize)
      .fontColor(this.textColor)
      .fontWeight(this.weight)
      .letterSpacing(this.spacing)
      .textShadow(this.shadowRadius > 0 ? { radius: this.shadowRadius, color: this.shadowColor } : undefined)
      .opacity(this.fadeOpacity)
  }
}

/** 响应式微标签组件（静态标题不动，仅数值变化时原地轻淡入） */
@ComponentV2
export struct HeroChip {
  @Param label: string = '';
  @Param value: string = '';

  build() {
    Row({ space: 5 }) {
      Text(this.label)
        .fontSize(10)
        .fontColor('#99FFFFFF')
      SmoothFadeText({
        text: this.value,
        textSize: 11,
        textColor: '#F2FFFFFF',
        weight: FontWeight.Medium
      })
    }
    .padding({ left: 9, right: 10, top: 4, bottom: 4 })
    .borderRadius(10)
    .backgroundColor('#4D000000')
    .borderWidth(0.5)
    .borderColor('#29FFFFFF')
  }
}
