import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Top-level callback required by flutter_foreground_task.
/// Must be a top-level or static function.
@pragma('vm:entry-point')
void startForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(SendZapTaskHandler());
}

/// Lightweight TaskHandler that keeps the foreground service alive.
/// The actual HTTP server logic lives in ServerService — this handler
/// simply maintains the Android foreground notification so the OS
/// doesn't kill the process or restrict network access.
class SendZapTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    // No-op: server is started from the main isolate via ServerService.
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // No-op: we don't need periodic work, just the foreground service.
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    // No-op: server cleanup is handled by ServerService.stopServer().
  }

  @override
  void onReceiveData(Object data) {
    // No-op: not using task<->main isolate communication.
  }

  @override
  void onNotificationPressed() {
    // Brings the app back to the foreground when notification is tapped.
    FlutterForegroundTask.launchApp();
  }

  @override
  void onNotificationButtonPressed(String id) {
    // No notification buttons configured.
  }

  @override
  void onNotificationDismissed() {
    // No-op.
  }
}
