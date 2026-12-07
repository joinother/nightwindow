import { I18n, LangCode } from '../common/I18n';
import { PermissionSnapshot } from '../common/PermissionCenter';
import { PrivacyStatus } from '../common/PrivacyService';

/**
 * 统一的「隐私与权限」二级视图：
 * 视觉与主抽屉 DataSheet 完全统一——纯 #121212 底面、细分割线与清晰排版层级，无冗余边框卡片；
 * 顶部导航栏固定，下方独立 Scroll，推入/返回不打断主抽屉滚动位置。
 */
@ComponentV2
export struct PrivacyCenterView {
  @Param activeTab: string = 'permissions'; // 'permissions' | 'privacy'
  @Param curLang: LangCode = 'zh-Hans';
  @Param isMini: boolean = false;
  @Param permSnap: PermissionSnapshot = new PermissionSnapshot();
  @Param privacyStatus: PrivacyStatus = new PrivacyStatus();
  @Param permEpoch: number = 0;
  @Param shareStats: boolean = true;
  @Param fbCount: number = 0;

  @Event onBack: () => void = () => {};
  @Event onTabChange: (tab: string) => void = () => {};
  @Event onRequestLocation: () => void = () => {};
  @Event onRequestCalendar: () => void = () => {};
  @Event onOpenSystemSettings: () => void = () => {};
  @Event onToggleShare: (val: boolean) => void = () => {};
  @Event onClearCalibration: () => void = () => {};
  @Event onRequestPrivacyConsent: () => void = () => {};
  @Event onOpenHostedPrivacy: () => void = () => {};
  @Event onRevokePrivacy: () => void = () => {};

  private subScroller: Scroller = new Scroller();

  private t(key: string): string {
    return I18n.tFor(this.curLang, key);
  }

  private tf(key: string, a0: string): string {
    return I18n.tFor(this.curLang, key).replace('{0}', a0);
  }

  private locStatusLabel(): string {
    if (this.permSnap.locationPrecise) return this.t('perm_loc_precise');
    if (this.permSnap.locationGranted) return this.t('perm_loc_fuzzy');
    return this.t('perm_loc_denied');
  }

  private locStatusColor(): string {
    if (this.permSnap.locationPrecise) return '#7BE082';
    if (this.permSnap.locationGranted) return '#F5C869';
    return '#8C8C8C';
  }

  private hostedBadgeLabel(): string {
    if (!this.privacyStatus.hosted) return this.t('perm_hosted_local');
    if (this.privacyStatus.requireResign) return this.t('perm_hosted_resign');
    if (this.privacyStatus.agreed) return this.t('perm_hosted_agreed');
    return this.t('perm_hosted_unsigned');
  }

  private hostedBadgeColor(): string {
    if (this.privacyStatus.hosted && this.privacyStatus.agreed && !this.privacyStatus.requireResign) {
      return '#7BE082';
    }
    if (this.privacyStatus.hosted) return '#F5C869';
    return '#8C8C8C';
  }

  private sidePad(): number {
    return this.isMini ? 16 : 24;
  }

  build() {
    Column() {
      // 固定顶栏：左返回，右轻量极简标签切换（与主抽屉一致的克制风格，预留右上角关闭按钮空间）
      Row({ space: 12 }) {
        Row({ space: 4 }) {
          Text('‹')
            .fontSize(18)
            .fontColor('#CCCCCC')
          Text(this.t('perm_back'))
            .fontSize(14)
            .fontColor('#E6FFFFFF')
        }
        .padding({ top: 6, bottom: 6, right: 8 })
        .onClick(() => { this.onBack(); })

        Blank()

        Row({ space: 18 }) {
          this.TabItem('permissions', this.t('perm_tab_manage'))
          this.TabItem('privacy', this.t('perm_tab_policy'))
        }
        .padding({ right: 34 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({
        left: this.sidePad(),
        right: this.sidePad(),
        top: 16,
        bottom: 10
      })

      Divider().color('#26FFFFFF')

      // 独立滚动体
      Scroll(this.subScroller) {
        Column() {
          if (this.activeTab === 'permissions') {
            this.PermissionsBody()
          } else {
            this.PolicyBody()
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({
          left: this.sidePad(),
          right: this.sidePad(),
          top: 14,
          bottom: 40
        })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .nestedScroll({
        scrollForward: NestedScrollMode.PARENT_FIRST,
        scrollBackward: NestedScrollMode.SELF_FIRST
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#121212')
  }

  @Builder
  TabItem(tabKey: string, label: string) {
    Column({ space: 5 }) {
      Text(label)
        .fontSize(14)
        .fontColor(this.activeTab === tabKey ? '#FFFFFF' : '#808080')
        .fontWeight(this.activeTab === tabKey ? FontWeight.Medium : FontWeight.Regular)
      Column()
        .width(18)
        .height(2)
        .borderRadius(1)
        .backgroundColor(this.activeTab === tabKey ? '#FFFFFF' : '#00000000')
    }
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 4, bottom: 2 })
    .onClick(() => {
      if (this.activeTab !== tabKey) {
        this.onTabChange(tabKey);
        this.subScroller.scrollEdge(Edge.Top);
      }
    })
  }

  @Builder
  StatusDot(color: string, label: string) {
    Row({ space: 5 }) {
      Column()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(color)
      Text(label)
        .fontSize(11)
        .fontColor(color)
        .maxLines(1)
    }
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  PermissionsBody() {
    Column() {
      // 顶部简洁声明与华为官方托管状态
      Row({ space: 10 }) {
        Column({ space: 4 }) {
          Text(this.t('perm_hero_title'))
            .fontSize(15)
            .fontColor('#FFFFFF')
            .fontWeight(FontWeight.Medium)
          Text(this.t('perm_hero_sub'))
            .fontSize(11)
            .fontColor('#999999')
            .lineHeight(16)
          Row({ space: 6 }) {
            this.StatusDot(this.hostedBadgeColor(), this.hostedBadgeLabel())
          }
          .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.privacyStatus.hosted && (!this.privacyStatus.agreed || this.privacyStatus.requireResign)) {
          Text(this.t('perm_hosted_resign_btn'))
            .fontSize(12)
            .fontColor('#0A0A0A')
            .fontWeight(FontWeight.Medium)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor('#F2FFFFFF')
            .onClick(() => { this.onRequestPrivacyConsent(); })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 4, bottom: 16 })

      Divider().color('#4DFFFFFF')

      // —— 一、可授权敏感权限 ——
      Text(this.t('perm_sec_sensitive'))
        .fontSize(11)
        .fontColor('#808080')
        .width('100%')
        .padding({ top: 16, bottom: 4 })

      // 位置信息
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Row({ space: 8 }) {
            Text(this.t('perm_loc_title'))
              .fontSize(15)
              .fontColor('#FFFFFF')
            this.StatusDot(this.locStatusColor(), this.locStatusLabel())
          }
          .alignItems(VerticalAlign.Center)
          Text(this.t('perm_loc_desc'))
            .fontSize(11)
            .fontColor('#999999')
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (!this.permSnap.locationGranted) {
          Text(this.t('perm_btn_grant'))
            .fontSize(12)
            .fontColor('#0A0A0A')
            .fontWeight(FontWeight.Medium)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor('#F2FFFFFF')
            .onClick(() => { this.onRequestLocation(); })
        } else if (!this.permSnap.locationPrecise) {
          Column({ space: 6 }) {
            Text(this.t('perm_btn_upgrade_precise'))
              .fontSize(11)
              .fontColor('#0A0A0A')
              .fontWeight(FontWeight.Medium)
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(11)
              .backgroundColor('#F2FFFFFF')
              .onClick(() => { this.onRequestLocation(); })
            Text(this.t('perm_btn_manage_sys'))
              .fontSize(11)
              .fontColor('#CCCCCC')
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(11)
              .backgroundColor('#1FFFFFFF')
              .onClick(() => { this.onOpenSystemSettings(); })
          }
          .alignItems(HorizontalAlign.End)
        } else {
          Text(this.t('perm_btn_manage_sys'))
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor('#1FFFFFFF')
            .onClick(() => { this.onOpenSystemSettings(); })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 14, bottom: 14 })

      Divider().color('#33FFFFFF')

      // 日历读写
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Row({ space: 8 }) {
            Text(this.t('perm_cal_title'))
              .fontSize(15)
              .fontColor('#FFFFFF')
            this.StatusDot(
              this.permSnap.calendarGranted ? '#7BE082' : '#8C8C8C',
              this.permSnap.calendarGranted ? this.t('perm_granted') : this.t('perm_denied')
            )
          }
          .alignItems(VerticalAlign.Center)
          Text(this.t('perm_cal_desc'))
            .fontSize(11)
            .fontColor('#999999')
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (!this.permSnap.calendarGranted) {
          Text(this.t('perm_btn_grant'))
            .fontSize(12)
            .fontColor('#0A0A0A')
            .fontWeight(FontWeight.Medium)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor('#F2FFFFFF')
            .onClick(() => { this.onRequestCalendar(); })
        } else {
          Text(this.t('perm_btn_manage_sys'))
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor('#1FFFFFFF')
            .onClick(() => { this.onOpenSystemSettings(); })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 14, bottom: 10 })

      Text(this.t('perm_revoke_tip'))
        .fontSize(10.5)
        .fontColor('#737373')
        .lineHeight(15)
        .padding({ bottom: 16 })

      Divider().color('#4DFFFFFF')

      // —— 二、数据与隐私控制 ——
      Text(this.t('perm_sec_controls'))
        .fontSize(11)
        .fontColor('#808080')
        .width('100%')
        .padding({ top: 16, bottom: 4 })

      // 帮助改进观星指数（统一归口于此，不再与外层设置重复）
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(this.t('feedback_title'))
            .fontSize(15)
            .fontColor('#FFFFFF')
          Text(this.t('perm_share_sub'))
            .fontSize(11)
            .fontColor('#999999')
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.shareStats })
          .selectedColor('#5BA4F5')
          .onChange((isOn: boolean) => {
            if (isOn !== this.shareStats) {
              this.onToggleShare(isOn);
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 14, bottom: 14 })

      Divider().color('#33FFFFFF')

      // 本地实况校准记录
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(this.t('perm_cal_data_title'))
            .fontSize(15)
            .fontColor('#FFFFFF')
          Text(this.fbCount > 0
            ? this.tf('perm_cal_data_count', this.fbCount.toString())
            : this.t('perm_cal_data_empty'))
            .fontSize(11)
            .fontColor('#999999')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.fbCount > 0) {
          Text(this.t('perm_cal_data_clear'))
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor('#1FFFFFFF')
            .onClick(() => { this.onClearCalibration(); })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 14, bottom: 16 })

      Divider().color('#4DFFFFFF')

      // —— 三、基础系统能力说明 ——
      Text(this.t('perm_sec_system'))
        .fontSize(11)
        .fontColor('#808080')
        .width('100%')
        .padding({ top: 16, bottom: 4 })

      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(this.t('perm_net_title'))
            .fontSize(14)
            .fontColor('#CCCCCC')
          Text(this.t('perm_net_desc'))
            .fontSize(11)
            .fontColor('#8C8C8C')
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text(this.permSnap.internet ? this.t('perm_net_on') : this.t('perm_net_off'))
          .fontSize(11)
          .fontColor(this.permSnap.internet ? '#9AD6FF' : '#8C8C8C')
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 12, bottom: 12 })

      Divider().color('#33FFFFFF')

      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(this.t('perm_sensor_title'))
            .fontSize(14)
            .fontColor('#CCCCCC')
          Text(this.t('perm_sensor_desc'))
            .fontSize(11)
            .fontColor('#8C8C8C')
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text(this.t('perm_sensor_tag'))
          .fontSize(11)
          .fontColor('#8C8C8C')
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 12, bottom: 16 })

      Divider().color('#4DFFFFFF')

      // —— 四、系统操作与撤回同意（与外层 SheetActionRow 同款极简行）——
      Row({ space: 8 }) {
        Text(this.t('perm_open_sys_btn'))
          .fontSize(14)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
        Text('›')
          .fontSize(13)
          .fontColor('#666666')
      }
      .width('100%')
      .padding({ top: 15, bottom: 15 })
      .onClick(() => { this.onOpenSystemSettings(); })

      Divider().color('#33FFFFFF')

      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text(this.t('perm_revoke_title'))
            .fontSize(14)
            .fontColor('#FF7A7A')
          Text(this.t('perm_revoke_sub'))
            .fontSize(11)
            .fontColor('#8C8C8C')
            .lineHeight(15)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text('›')
          .fontSize(13)
          .fontColor('#80FF7A7A')
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: 15, bottom: 15 })
      .onClick(() => { this.onRevokePrivacy(); })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  PolicyBody() {
    Column() {
      // 头部信息与官方托管全文链接
      Column({ space: 6 }) {
        Text(this.t('privacy_policy_title'))
          .fontSize(17)
          .fontColor('#FFFFFF')
          .fontWeight(FontWeight.Medium)
        Text(this.t('policy_meta'))
          .fontSize(11)
          .fontColor('#8C8C8C')

        Row({ space: 10 }) {
          this.StatusDot(this.hostedBadgeColor(), this.hostedBadgeLabel())
          Blank()
          if (this.privacyStatus.statementUrl.length > 0) {
            Text(this.t('policy_open_hosted'))
              .fontSize(11.5)
              .fontColor('#8BC8FF')
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(12)
              .backgroundColor('#1FFFFFFF')
              .onClick(() => { this.onOpenHostedPrivacy(); })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 6 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ top: 4, bottom: 16 })

      Divider().color('#4DFFFFFF')

      this.PolicyRow(this.t('policy_s1_t'), this.t('policy_s1_b'))
      Divider().color('#26FFFFFF')
      this.PolicyRow(this.t('policy_s2_t'), this.t('policy_s2_b'))
      Divider().color('#26FFFFFF')
      this.PolicyRow(this.t('policy_s3_t'), this.t('policy_s3_b'))
      Divider().color('#26FFFFFF')
      this.PolicyRow(this.t('policy_s4_t'), this.t('policy_s4_b'))
      Divider().color('#26FFFFFF')
      this.PolicyRow(this.t('policy_s5_t'), this.t('policy_s5_b'))

      Divider().color('#4DFFFFFF')

      Row({ space: 8 }) {
        Text(this.t('policy_goto_perm'))
          .fontSize(14)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
        Text('›')
          .fontSize(13)
          .fontColor('#666666')
      }
      .width('100%')
      .padding({ top: 15, bottom: 15 })
      .onClick(() => {
        this.onTabChange('permissions');
        this.subScroller.scrollEdge(Edge.Top);
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  PolicyRow(title: string, body: string) {
    Column({ space: 5 }) {
      Text(title)
        .fontSize(14)
        .fontColor('#FFFFFF')
        .fontWeight(FontWeight.Medium)
      Text(body)
        .fontSize(11.5)
        .fontColor('#B3B3B3')
        .lineHeight(18)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 14, bottom: 14 })
  }
}
