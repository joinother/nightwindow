const storage2x2: LocalStorage = new LocalStorage();

/**
 * 今夜星 2×2 极简口袋桌面卡片：
 * 原比例深空底图 + 完整精炼地名与等级点 + 超轻体大分数 & 银河读数 + 彩色光谱指示条 + 今夜观测窗口。
 */
@Entry(storage2x2)
@Component
struct WidgetCard2x2 {
  @LocalStorageProp('shortCity') shortCity: string = '成都市';
  @LocalStorageProp('scoreText') scoreText: string = '--';
  @LocalStorageProp('scoreVal') scoreVal: number = -1;
  @LocalStorageProp('mwVal') mwVal: number = -1;
  @LocalStorageProp('mwText') mwText: string = '点开同步';
  @LocalStorageProp('grade') grade: string = '待同步';
  @LocalStorageProp('gradeColor') gradeColor: string = '#9CA3AF';
  @LocalStorageProp('windowText') windowText: string = '轻触打开今夜星';
  @LocalStorageProp('bgIndex') bgIndex: number = 0;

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
      // 不传非等比 sourceSize，保持原图真实纵横比、绝不拉伸变形
      Image(this.safeBg())
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)

      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [['#59000000', 0.0], ['#33000000', 0.42], ['#BF000000', 1.0]]
        })

      Column() {
        // 顶栏：精炼完整地名 + 语义色点等级
        Row({ space: 6 }) {
          Text(this.shortCity)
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

        // 核心大数字 + 银河副读数
        Row() {
          Text(this.scoreText)
            .fontSize(44)
            .fontColor('#FFFFFF')
            .fontWeight(FontWeight.Lighter)
            .letterSpacing(-2)
          Text('/100')
            .fontSize(11)
            .fontColor('#99FFFFFF')
            .margin({ left: 2, bottom: 8 })
          Blank()
          Row({ space: 3 }) {
            Column()
              .width(7)
              .height(1.8)
              .borderRadius(1)
              .backgroundColor('#FF645C')
            Text(this.mwText)
              .fontSize(10)
              .fontColor('#D9FFFFFF')
              .maxLines(1)
          }
          .alignItems(VerticalAlign.Center)
          .margin({ bottom: 9 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)

        // 彩色光谱指示条（呼应主屏仪表盘红→橙→黄→绿光谱，白点=综合分、红点=银河分）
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

          if (this.mwVal >= 0) {
            Row() {
              Column()
                .width(5.5)
                .height(5.5)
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
                .width(8)
                .height(8)
                .borderRadius(4)
                .backgroundColor('#FFFFFF')
                .borderWidth(1.5)
                .borderColor('#CC0A0A0A')
            }
            .width('100%')
            .padding({ left: (this.clampPct(this.scoreVal) * 0.92).toFixed(1) + '%' })
          }
        }
        .width('100%')
        .height(10)
        .margin({ top: 3 })

        // 底栏：最佳观测窗口 + 手动刷新
        Row() {
          Text(this.windowText)
            .fontSize(11)
            .fontColor('#F2FFFFFF')
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          Text('↻')
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .padding({ left: 6, top: 2, bottom: 2 })
            .onClick(() => {
              postCardAction(this, {
                action: 'message',
                params: { action: 'refresh' }
              });
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 5 })
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 13, right: 13, top: 11, bottom: 11 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0A0A')
    .onClick(() => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: { source: 'widget_2x2' }
      });
    })
  }
}
