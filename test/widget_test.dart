import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sendzap/main.dart';
import 'package:sendzap/services/server_service.dart';

class FakeServerService extends ServerService {
  FakeServerService({this.fakeIp});

  String? fakeIp;
  bool _running = false;
  String? _pin;
  int _port = 8888;

  @override
  bool get isRunning => _running;

  @override
  String? get serverIp => _running ? fakeIp : null;

  @override
  int get port => _port;

  @override
  String? get currentPin => _pin;

  @override
  String? get serverUrl =>
      _running && fakeIp != null ? 'http://$fakeIp:$_port' : null;

  @override
  Future<String?> getLocalIpAddress() async => fakeIp;

  @override
  Future<bool> startServer({
    int port = 8888,
    List<PlatformFile>? selectedFiles,
    String? pin,
    bool allowLoopbackFallback = false,
  }) async {
    if (fakeIp == null) return false;
    _port = port;
    _pin = pin;
    _running = true;
    return true;
  }

  @override
  Future<void> stopServer() async {
    _running = false;
    _pin = null;
  }
}

void main() {
  testWidgets('SendZap app launches with initial empty state',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      SendZapApp(serverService: FakeServerService(fakeIp: null)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('SendZap'), findsOneWidget);
    expect(find.byKey(const Key('select_files_button')), findsOneWidget);
    expect(find.text('Select Files'), findsOneWidget);
    expect(find.text('No files selected yet'), findsOneWidget);
    expect(find.byKey(const Key('qr_code_container')), findsNothing);
    expect(find.byKey(const Key('wakelock_warning_banner')), findsNothing);
  });

  testWidgets('Displays local network warning card when offline',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      SendZapApp(serverService: FakeServerService(fakeIp: null)),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('local_network_warning_card')), findsOneWidget);
    expect(find.text('Local Network Required'), findsOneWidget);
    expect(
      find.text(
        'SendZap transfers files over a local connection. Connect to the same Wi-Fi network as the receiver, or enable your Personal Hotspot.',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('open_network_settings_button')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('check_again_button')), findsOneWidget);
    expect(find.text('Check Again'), findsOneWidget);
    expect(find.byKey(const Key('server_toggle_button')), findsNothing);
  });

  testWidgets(
      'Server start and stop transitions render QR, URL, PIN, and warning banner',
      (WidgetTester tester) async {
    final fakeServer = FakeServerService(fakeIp: '192.168.1.50');

    await tester.pumpWidget(SendZapApp(serverService: fakeServer));
    await tester.pumpAndSettle();

    // Initial stopped state on valid local network
    expect(find.byKey(const Key('local_network_warning_card')), findsNothing);
    expect(find.text('HTTP Server'), findsOneWidget);
    expect(find.text('IP: 192.168.1.50'), findsOneWidget);
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('Start Server'), findsOneWidget);
    expect(find.byKey(const Key('qr_code_container')), findsNothing);
    expect(find.byKey(const Key('server_pin_text')), findsNothing);

    // Start server
    await tester.ensureVisible(find.byKey(const Key('server_toggle_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('server_toggle_button')));
    await tester.pumpAndSettle();

    expect(fakeServer.isRunning, isTrue);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('Stop Server'), findsOneWidget);
    expect(find.byKey(const Key('wakelock_warning_banner')), findsOneWidget);
    expect(find.byKey(const Key('qr_code_container')), findsOneWidget);
    expect(find.byKey(const Key('server_url_text')), findsOneWidget);
    expect(find.text('http://192.168.1.50:8888'), findsOneWidget);

    final pinWidget =
        tester.widget<Text>(find.byKey(const Key('server_pin_text')));
    expect(pinWidget.data, matches(RegExp(r'^\d{4}$')));

    // Stop server
    await tester.ensureVisible(find.byKey(const Key('server_toggle_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('server_toggle_button')));
    await tester.pumpAndSettle();

    expect(fakeServer.isRunning, isFalse);
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('Start Server'), findsOneWidget);
    expect(find.byKey(const Key('qr_code_container')), findsNothing);
    expect(find.byKey(const Key('wakelock_warning_banner')), findsNothing);
    expect(find.byKey(const Key('server_pin_text')), findsNothing);
  });
}
