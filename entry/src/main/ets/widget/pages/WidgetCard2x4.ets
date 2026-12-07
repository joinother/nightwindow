const storage2x4: LocalStorage = new LocalStorage();

/**
 * 今夜星 2×4 宽幅观测桌面卡片：
 * 原比例深空底图 + 左区大分数与双指针光谱指示条 + 右区最佳窗口、日落天文夜与月相推荐目标。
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
      // 不传非等比 sourceSize，确保宽幅卡片下星云与银河严格等比裁切、绝不横向拉伸
      Image(this.safeBg())
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)

      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 115,
          colors: [['#9E000000', 0.0], ['#66000000', 0.48], ['#BF000000', 1.0]]
        })

      Row() {
        // 左半区：地名 + 等级 + 大分数 & 银河 + 彩色光谱指示条
        Column() {
          Row({ space: 6 }) {
            Text(this.city)
              .fontSize(12)
              .fontColor('#F2FFFFFF')
              .fontWeight(FontWeight.Medium)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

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
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Blank()

          Row() {
            Text(this.scoreText)
              .fontSize(48)
              .fontColor('#FFFFFF')
              .fontWeight(FontWeight.Lighter)
              .letterSpacing(-2)
            Text('/100')
              .fontSize(11.5)
              .fontColor('#99FFFFFF')
              .margin({ left: 3, bottom: 9 })
            Blank()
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
            .margin({ bottom: 10 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)

          // 彩色光谱指示条（红→橙→黄→绿；白点=综合分、红点=银河分）
          Stack({ alignContent: Alignment.Start }) {
            Column()
              .width('100%')
              .height(4)
              .borderRadius(2)
              .linearGradient({
                angle: 90,
                colors: [['#D8432E', 0.0], ['#E8892B', 0.30], ['#D9B62B', 0.58], ['#4CAF50', 1.0]]
              })
              .opacity(this.scoreVal >= 0 ? 0.94 : 0.35)

            if (this.mwVal >= 0) {
              Row() {
                Column()
                  .width(6)
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor('#FF645C')
                  .borderWidth(1)
                  .borderColor('#CC0A0A0A')
              }
              .width('100%')
              .padding({ left: (this.clampPct(this.mwVal) * 0.92).toFixed(1) + '%' })
            }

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
              .padding({ left: (this.clampPct(this.scoreVal) * 0.92).toFixed(1) + '%' })
            }
          }
          .width('100%')
          .height(11)
          .margin({ top: 4 })
        }
        .width('46%')
        .height('100%')
        .alignItems(HorizontalAlign.Start)

        // 极细竖向分隔线
        Column()
          .width(0.5)
          .height('80%')
          .backgroundColor('#2EFFFFFF')
          .margin({ left: 12, right: 13 })

        // 右半区：最佳窗口 / 日落与天文夜 / 月相与推荐目标
        Column() {
          Column({ space: 2 }) {
            Row() {
              Text('最佳窗口')
                .fontSize(10)
                .fontColor('#99FFFFFF')
              Blank()
              if (this.updatedClock.length > 0) {
                Text(this.updatedClock)
                  .fontSize(9.5)
                  .fontColor('#73FFFFFF')
              }
              Text('↻')
                .fontSize(12)
                .fontColor('#99FFFFFF')
                .padding({ left: 6 })
                .onClick(() => {
                  postCardAction(this, {
                    action: 'message',
                    params: { action: 'refresh' }
                  });
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Text(this.windowText)
              .fontSize(14.5)
              .fontColor('#FFFFFF')
              .fontWeight(FontWeight.Medium)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          Blank()

          Column({ space: 3 }) {
            if (this.sunText.length > 0) {
              Text(this.sunText)
                .fontSize(10.5)
                .fontColor('#E6FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (this.astroText.length > 0) {
              Text(this.astroText)
                .fontSize(10.5)
                .fontColor('#B3FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (this.moonText.length > 0) {
              Text(this.moonText)
                .fontSize(10.5)
                .fontColor('#CCCCCC')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: 1 })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
        }
        .layoutWeight(1)
        .height('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 15, right: 14, top: 13, bottom: 13 })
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
