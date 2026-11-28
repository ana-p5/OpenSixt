import { SurfacesTestPanel } from '../widgets/SurfacesTestPanel';

// Placeholder home screen: shows Person 3's surfaces test panel until Person 4's
// real screens (ShadowVault / CoPilot / Cockpit) land.
@Entry
@Component
struct Index {
  build() {
    Column() {
      SurfacesTestPanel()
    }
    .width('100%')
    .height('100%')
  }
}
