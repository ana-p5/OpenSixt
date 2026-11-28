import { FormExtensionAbility, formBindingData } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TripSessionStore, WidgetController } from './WidgetController';

const DOMAIN = 0x0002;
const TAG = 'SixthSenseForm';
const FORM_ID_KEY = 'ohos.extra.param.key.form_identity';

interface CardMessage {
  action?: string;
}

// Home-screen service widget for the staged SIXT trip (@kit.FormKit).
export default class SixthSenseFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = (want.parameters?.[FORM_ID_KEY] ?? '') as string;
    hilog.info(DOMAIN, TAG, 'onAddForm %{public}s', formId);
    if (formId.length > 0) {
      TripSessionStore.addFormId(this.context, formId);
      // Must return quickly: show the cached view now, then fetch GET /v1/trip asynchronously.
      WidgetController.refresh(this.context, formId);
    }
    return WidgetController.toBindingData(WidgetController.cachedView(this.context));
  }

  onUpdateForm(formId: string): void {
    hilog.info(DOMAIN, TAG, 'onUpdateForm %{public}s', formId);
    WidgetController.refresh(this.context, formId);
  }

  onFormEvent(formId: string, message: string): void {
    let action = '';
    try {
      action = (JSON.parse(message) as CardMessage).action ?? '';
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'Bad card message: %{public}s', message);
    }
    hilog.info(DOMAIN, TAG, 'onFormEvent %{public}s action=%{public}s', formId, action);
    WidgetController.handleAction(this.context, formId, action);
  }

  onRemoveForm(formId: string): void {
    TripSessionStore.removeFormId(this.context, formId);
  }
}
