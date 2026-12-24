import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

// Entry point for "4x4 HRM" — Norwegian 4x4 HR-Gated Running Interval + Auto-Hill Max HR Calibration WatchApp.
class FourByFourApp extends Application.AppBase {
    private var mSession as FourByFourSession;

    public function initialize() {
        AppBase.initialize();
        mSession = new FourByFourSession();
    }

    public function onStart(state as Dictionary?) as Void {
        mSession.setAppActive(true);
        mSession.startAppServices();
    }

    public function onStop(state as Dictionary?) as Void {
        mSession.setAppActive(false);
        mSession.stopAppServices();
    }

    // CIQ 5.2 multitasking hooks: pause restricted Sensor/BLE/backlight mutations while obscured by OS overlays.
    public function onInactive(state as Dictionary?) as Void {
        mSession.setAppActive(false);
    }

    public function onActive(state as Dictionary?) as Void {
        mSession.setAppActive(true);
    }

    public function getInitialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        return [
            new FourByFourView(mSession),
            new FourByFourDelegate(mSession)
        ];
    }
}
