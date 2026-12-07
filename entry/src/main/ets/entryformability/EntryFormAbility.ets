import { formBindingData, FormExtensionAbility, formInfo, formProvider } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { WidgetSnapshot, WidgetStore } from '../common/WidgetStore';

/**
 * 今夜星桌面万能卡片生命周期管理（2×2 口袋卡 + 2×4 宽幅卡）：
 * 0 额外气象接口消耗——优先展示主应用同步的今夜预报快照，并纯本地实时重算日月起落与天文夜。
 */
export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId: string = want.parameters !== undefined
      ? (want.parameters[formInfo.FormParam.IDENTITY_KEY] as string ?? '')
      : '';
    if (formId.length > 0) {
      WidgetStore.addFormIdSync(this.context, formId);
    }
    const snap: WidgetSnapshot = WidgetStore.readLiveSnapshotSync(this.context);
    return WidgetStore.toBindingData(snap);
  }

  onCastToNormalForm(formId: string): void {
    if (formId.length > 0) {
      WidgetStore.addFormIdSync(this.context, formId);
    }
  }

  onUpdateForm(formId: string): void {
    this.pushLatest(formId);
  }

  onFormEvent(formId: string, _message: string): void {
    this.pushLatest(formId);
  }

  onRemoveForm(formId: string): void {
    WidgetStore.removeFormIdSync(this.context, formId);
  }

  onAcquireFormState(_want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }

  private pushLatest(formId: string): void {
    if (formId.length === 0) return;
    const snap: WidgetSnapshot = WidgetStore.readLiveSnapshotSync(this.context);
    const data: formBindingData.FormBindingData = WidgetStore.toBindingData(snap);
    formProvider.updateForm(formId, data).catch((err: BusinessError) => {
      console.warn('EntryFormAbility updateForm failed code=' + err.code + ' ' + err.message);
    });
  }
}
