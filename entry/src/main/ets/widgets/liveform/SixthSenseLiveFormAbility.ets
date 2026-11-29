import { formInfo, LiveFormExtensionAbility, LiveFormInfo } from '@kit.FormKit';
import { UIExtensionContentSession } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TripSessionStore } from '../WidgetController';

const DOMAIN = 0x0002;
const TAG = 'SixthSenseLiveForm';

// Active state of the API 20 interactive "SIXT Key" widget: renders CarDriveOutPage
// in an area larger than the widget itself ("break-out-of-frame" animation).
export default class SixthSenseLiveFormAbility extends LiveFormExtensionAbility {
  onLiveFormCreate(liveFormInfo: LiveFormInfo, session: UIExtensionContentSession): void {
    const storage: LocalStorage = new LocalStorage();
    storage.setOrCreate('context', this.context);
    storage.setOrCreate('formId', liveFormInfo.formId);
    storage.setOrCreate('borderRadius', liveFormInfo.borderRadius);
    const rect: formInfo.Rect = liveFormInfo.rect;
    storage.setOrCreate('formRect', rect);
    storage.setOrCreate('sessionId', TripSessionStore.getSessionId(this.context));
    hilog.info(DOMAIN, TAG, 'onLiveFormCreate %{public}s rect=%{public}s', liveFormInfo.formId, JSON.stringify(rect));
    session.loadContent('widgets/liveform/CarDriveOutPage', storage);
  }

  onLiveFormDestroy(liveFormInfo: LiveFormInfo): void {
    hilog.info(DOMAIN, TAG, 'onLiveFormDestroy %{public}s', liveFormInfo.formId);
  }
}
