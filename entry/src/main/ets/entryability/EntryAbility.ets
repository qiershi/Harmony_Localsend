import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { abilityAccessCtrl, PermissionRequestResult, Context, Permissions } from '@kit.AbilityKit';

const DOMAIN = 0x0000;

const REQUIRED_PERMISSIONS: Permissions[] = [
  'ohos.permission.INTERNET',
  'ohos.permission.GET_WIFI_INFO',
  'ohos.permission.GET_NETWORK_INFO'
];

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');

    this.requestPermissions();
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }

  private requestPermissions(): void {
    const atManager = abilityAccessCtrl.createAtManager();
    try {
      atManager.requestPermissionsFromUser(this.context, REQUIRED_PERMISSIONS)
        .then((data: PermissionRequestResult) => {
          hilog.info(DOMAIN, 'Permissions', 'Request result: %{public}s', JSON.stringify(data));
        })
        .catch((err: Error) => {
          hilog.error(DOMAIN, 'Permissions', 'Request failed: %{public}s', err.message);
        });
    } catch (err) {
      hilog.error(DOMAIN, 'Permissions', 'Request error: %{public}s', JSON.stringify(err));
    }
  }
}
