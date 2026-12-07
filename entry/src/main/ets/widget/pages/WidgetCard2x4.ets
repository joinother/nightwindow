const storage2x4: LocalStorage = new LocalStorage();

/**
 * 今夜星 2×4 宽幅整体海报卡片：
 * 去掉左右割裂的中线，按一整张宽幅深空海报统一排版：
 * 顶栏（地名 + 等级 + 天文夜 + 刷新）→ 中央主视觉（左大分数 & 银河 / 右最佳窗口）→ 贯穿全宽彩色光谱尺 → 底栏（日落日出 / 月相与目标）。
 */
@Entry(storage2x4)
@Component
struct WidgetCard2x4 {
  @LocalStorageProp('city') city: string = '成都市';
  @LocalStorageProp('scoreText') scoreText: string = '--';
  @LocalStorageProp('scoreVal') scoreVal: number = -1;
  @LocalStorageProp('mwVal') mwVal: number = -1;
  @LocalStorageProp('mwText') mwText: string = '点开同步';
  @LocalStorageProp('grade') grade: string = '待同步';
  @LocalStorageProp('gradeColor') gradeColor: string = '#9CA3AF';
  @LocalStorageProp('windowText') windowText: string = '轻触打开今夜星';
  @LocalStorageProp('winLabel') winLabel: string = '最佳窗口';
  @LocalStorageProp('sunText') sunText: string = '';
  @LocalStorageProp('astroText') astroText: string = '';
  @LocalStorageProp('moonText') moonText: string = '';
  @LocalStorageProp('bgIndex') bgIndex: number = 0;
  @LocalStorageProp('updatedClock') updatedClock: string = '';

  private readonly bgList: Resource[] = [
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

  private safeBg(): Resource {
    const idx: number = this.bgIndex >= 0 && this.bgIndex < this.bgList.length ? this.bgIndex : 0;
    return this.bgList[idx];
  }

  private clampPct(v: number): number {
    return Math.max(0, Math.min(100, v));
  }

  build() {
    Stack() {
      // 整张宽幅深空背景，保持真实纵横比，中间无任何隔断
      Image(this.safeBg())
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)

      // 柔和的上下暗角渐变：让中间星云自然透出，同时确保上下文字通透清晰
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [['#73000000', 0.0], ['#2E000000', 0.42], ['#BF000000', 1.0]]
        })

      Column() {
        // 1. 统一顶栏：地名 + 等级胶囊  |  天文夜 + 刷新
        Row({ space: 6 }) {
          Text(this.city)
            .fontSize(12.5)
            .fontColor('#F5FFFFFF')
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 130 })

          Row({ space: 4 }) {
            Column()
              .width(6)
              .height(6)
              .borderRadius(3)
              .backgroundColor(this.gradeColor)
            Text(this.grade)
              .fontSize(10)
              .fontColor('#E6FFFFFF')
          }
          .padding({ left: 6, right: 7, top: 2, bottom: 2 })
          .borderRadius(9)
          .backgroundColor('#59000000')

          Blank()

          if (this.astroText.length > 0) {
            Text(this.astroText)
              .fontSize(10)
              .fontColor('#B3FFFFFF')
              .maxLines(1)
          }

          Text('↻')
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .padding({ left: 4 })
            .onClick(() => {
              postCardAction(this, {
                action: 'message',
                params: { action: 'refresh' }
              });
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Blank()

        // 2. 统一主视觉行（无竖线割裂）：左大分数 & 银河读数  |  右最佳观测窗口
        Row() {
          Row() {
            Text(this.scoreText)
              .fontSize(48)
              .fontColor('#FFFFFF')
              .fontWeight(FontWeight.Lighter)
              .letterSpacing(-2)
            Text('/100')
              .fontSize(11.5)
              .fontColor('#99FFFFFF')
              .margin({ left: 2, bottom: 9 })

            Row({ space: 4 }) {
              Column()
                .width(8)
                .height(1.8)
                .borderRadius(1)
                .backgroundColor('#FF645C')
              Text(this.mwText)
                .fontSize(10.5)
                .fontColor('#D9FFFFFF')
                .maxLines(1)
            }
            .alignItems(VerticalAlign.Center)
            .margin({ left: 10, bottom: 10 })
          }
          .alignItems(VerticalAlign.Bottom)

          Blank()

          Column({ space: 2 }) {
            Text(this.winLabel)
              .fontSize(9.5)
              .fontColor('#99FFFFFF')
            Text(this.windowText)
              .fontSize(15)
              .fontColor('#FFFFFF')
              .fontWeight(FontWeight.Medium)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.End)
          .margin({ bottom: 6 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)

        // 3. 贯穿整张卡片的彩色光谱指示尺（仅保留一枚纯白主圆点指示综合分，清爽不拥挤）
        Stack({ alignContent: Alignment.Start }) {
          Column()
            .width('100%')
            .height(3.5)
            .borderRadius(2)
            .linearGradient({
              angle: 90,
              colors: [['#D8432E', 0.0], ['#E8892B', 0.30], ['#D9B62B', 0.58], ['#4CAF50', 1.0]]
            })
            .opacity(this.scoreVal >= 0 ? 0.92 : 0.35)

          if (this.scoreVal >= 0) {
            Row() {
              Column()
                .width(8.5)
                .height(8.5)
                .borderRadius(4.5)
                .backgroundColor('#FFFFFF')
                .borderWidth(1.5)
                .borderColor('#CC0A0A0A')
            }
            .width('100%')
            .padding({ left: (this.clampPct(this.scoreVal) * 0.96).toFixed(1) + '%' })
          }
        }
        .width('100%')
        .height(10)
        .margin({ top: 3, bottom: 5 })

        // 4. 统一底栏：左太阳节律 · 右月相与推荐目标
        Row({ space: 8 }) {
          if (this.sunText.length > 0) {
            Text(this.sunText)
              .fontSize(10)
              .fontColor('#CCFFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Blank()
          if (this.moonText.length > 0) {
            Text(this.moonText)
              .fontSize(10)
              .fontColor('#CCCCCC')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 11 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0A0A')
    .onClick(() => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: { source: 'widget_2x4' }
      });
    })
  }
}
