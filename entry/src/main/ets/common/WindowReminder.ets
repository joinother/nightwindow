import { abilityAccessCtrl, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';
import { Window } from '../core/data/Models';
import { HOURS } from '../core/score/Score';
import { deviceTzOffsetMin, localWallToEpochMs } from '../core/astro/TzUtil';
import { Logger } from './Logger';
import { I18n } from './I18n';

export class ReminderOutcome {
  ok: boolean = false;
  duplicate: boolean = false;
  denied: boolean = false;
  message: string = '';
}

/**
 * 零审批的系统日历观星提醒（基于 HarmonyOS Calendar Kit）：
 * 仅在用户主动点击「加提醒」时按需请求读写日历权限，不打扰启动流程；
 * 写入指定观星窗口日程并提前 30 分钟提醒，自动去重。
 */
export class WindowReminder {
  private static readonly PERMS: Permissions[] = [
    'ohos.permission.READ_CALENDAR',
    'ohos.permission.WRITE_CALENDAR'
  ];

  private static windowTimeRangeMs(ymd: number[], win: Window, tzOffsetMin: number): number[] {
    const startH: number = HOURS[Math.max(0, Math.min(HOURS.length - 1, win.start))];
    const endIdx: number = Math.max(win.start, Math.min(HOURS.length - 1, win.end));
    const endH: number = HOURS[endIdx] + 1;
    const startDayOffset: number = startH < 12 ? 1 : 0;
    const endDayOffset: number = (endH % 24) < 12 || endH >= 24 ? 1 : 0;
    const startMs: number = localWallToEpochMs(
      ymd[0], ymd[1], ymd[2] + startDayOffset, startH % 24, 0, tzOffsetMin);
    let endMs: number = localWallToEpochMs(
      ymd[0], ymd[1], ymd[2] + endDayOffset, endH % 24, 0, tzOffsetMin);
    if (endMs <= startMs) {
      endMs = startMs + 60 * 60 * 1000;
    }
    return [startMs, endMs];
  }

  static async addWindowReminder(
    ctx: common.UIAbilityContext,
    cityName: string,
    ymd: number[],
    win: Window,
    score: number,
    mwScore: number,
    targetName: string,
    bortle: number,
    sunNote: string,
    astroNote: string,
    tzOffsetMin?: number
  ): Promise<ReminderOutcome> {
    const out: ReminderOutcome = new ReminderOutcome();
    try {
      const at: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const permRes: PermissionRequestResult = await at.requestPermissionsFromUser(ctx, WindowReminder.PERMS);
      const granted: boolean = permRes.authResults.length >= 2
        && permRes.authResults[0] === 0
        && permRes.authResults[1] === 0;
      if (!granted) {
        out.denied = true;
        out.message = I18n.t('cal_denied');
        return out;
      }

      const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
      const cal: calendarManager.Calendar = await mgr.getCalendar();

      const tzMin: number = tzOffsetMin !== undefined ? tzOffsetMin : deviceTzOffsetMin();
      const range: number[] = WindowReminder.windowTimeRangeMs(ymd, win, tzMin);
      const startMs: number = range[0];
      const endMs: number = range[1];
      const title: string = I18n.tf('cal_title', cityName);

      // 按时间段与标题去重，避免重复点击生成多条日程
      try {
        const filter: calendarManager.EventFilter =
          calendarManager.EventFilter.filterByTime(startMs - 60000, endMs + 60000);
        const existing: calendarManager.Event[] = await cal.getEvents(filter);
        for (const ev of existing) {
          if (ev.title === title) {
            out.ok = true;
            out.duplicate = true;
            out.message = I18n.t('cal_dup');
            return out;
          }
        }
      } catch (e) {
        // 查重失败不阻断写入
      }

      const lines: string[] = [
        I18n.tf('cal_line1', score.toString(), mwScore.toString()),
        I18n.tf('cal_line2', targetName, bortle.toString()),
        I18n.tf('cal_line3', win.text)
      ];
      if (sunNote.length > 0 || astroNote.length > 0) {
        lines.push((sunNote.length > 0 ? sunNote : '')
          + (sunNote.length > 0 && astroNote.length > 0 ? ' · ' : '')
          + (astroNote.length > 0 ? astroNote : ''));
      }

      const event: calendarManager.Event = {
        title: title,
        type: calendarManager.EventType.NORMAL,
        startTime: startMs,
        endTime: endMs,
        reminderTime: [30],
        description: lines.join('\n'),
        location: { location: cityName }
      };
      await cal.addEvent(event);
      Logger.info('calendar reminder added: ' + title + ' ' + win.text);
      out.ok = true;
      out.message = I18n.t('cal_added');
      return out;
    } catch (e) {
      const err = e as Error;
      console.error('WindowReminder error: ' + err.message);
      out.message = I18n.t('cal_fail');
      return out;
    }
  }
}
