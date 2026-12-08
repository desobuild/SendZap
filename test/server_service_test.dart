import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sendzap/services/server_service.dart';

base class MockPlatformFile extends PlatformFile {
  @override
  final String name;
  @override
  final String path;
  final int _size;

  MockPlatformFile(this.name, this.path, this._size);

  @override
  int lengthSync() => _size;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  group('ServerService Tests', () {
    late ServerService serverService;
    late Directory tempDir;
    late File tempFile;

    setUp(() async {
      serverService = ServerService();
      tempDir = await Directory.systemTemp.createTemp('sendzap_test_');
      tempFile = File('${tempDir.path}/test_sendzap.txt');
      await tempFile.writeAsString('Hello SendZap Stream!');
    });

    tearDown(() async {
      await serverService.stopServer();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('Initial server state is not running', () {
      expect(serverService.isRunning, isFalse);
      expect(serverService.serverIp, isNull);
      expect(serverService.serverUrl, isNull);
      expect(serverService.pingUrl, isNull);
    });

    test('getLocalIpAddress returns an IP string or null', () async {
      final ip = await serverService.getLocalIpAddress();
      expect(ip, anyOf(isNull, isA<String>()));
    });

    test('GET / serves index.html markers and /ping returns pong', () async {
      final started = await serverService.startServer(
        port: 0,
        pin: '1234',
        selectedFiles: [],
        allowLoopbackFallback: true,
      );
      expect(started, isTrue);
      expect(serverService.isRunning, isTrue);
      expect(serverService.port, greaterThan(0));

      final baseUrl = 'http://127.0.0.1:${serverService.port}';

      final rootRes = await http.get(Uri.parse('$baseUrl/'));
      expect(rootRes.statusCode, 200);
      expect(rootRes.headers['content-type'], contains('text/html'));
      expect(rootRes.headers['content-length'], isNotNull);
      expect(rootRes.headers['access-control-allow-origin'], '*');
      expect(rootRes.headers['cache-control'], contains('no-cache'));
      expect(rootRes.body, contains('<title>SendZap - File Share</title>'));
      expect(rootRes.body, contains('/api/verify'));
      expect(rootRes.body, contains('downloadSelected'));

      final pingRes = await http.get(Uri.parse('$baseUrl/ping'));
      expect(pingRes.statusCode, 200);
      expect(pingRes.body, 'pong');
    });

    test('POST /api/verify validates PIN and handles malformed payloads',
        () async {
      final started = await serverService.startServer(
        port: 0,
        pin: '5678',
        selectedFiles: [],
        allowLoopbackFallback: true,
      );
      expect(started, isTrue);
      final baseUrl = 'http://127.0.0.1:${serverService.port}';

      // Incorrect PIN -> 401
      final badRes = await http.post(
        Uri.parse('$baseUrl/api/verify'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'pin': '1111'}),
      );
      expect(badRes.statusCode, 401);
      final badData = jsonDecode(badRes.body) as Map<String, dynamic>;
      expect(badData['success'], isFalse);

      // Missing PIN key -> 401
      final missingRes = await http.post(
        Uri.parse('$baseUrl/api/verify'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({}),
      );
      expect(missingRes.statusCode, 401);

      // Malformed JSON -> 400
      final malformedRes = await http.post(
        Uri.parse('$baseUrl/api/verify'),
        headers: {'content-type': 'application/json'},
        body: '{invalid-json',
      );
      expect(malformedRes.statusCode, 400);
      final malformedData =
          jsonDecode(malformedRes.body) as Map<String, dynamic>;
      expect(malformedData['success'], isFalse);

      // Correct PIN -> 200
      final goodRes = await http.post(
        Uri.parse('$baseUrl/api/verify'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'pin': '5678'}),
      );
      expect(goodRes.statusCode, 200);
      final goodData = jsonDecode(goodRes.body) as Map<String, dynamic>;
      expect(goodData['success'], isTrue);
    });

    test('GET /api/files returns metadata and GET /download/<id> streams bytes',
        () async {
      final secondFile = File('${tempDir.path}/archive.bin');
      await secondFile.writeAsBytes([1, 2, 3, 4, 5]);

      final platformFiles = [
        MockPlatformFile(
          'test_sendzap.txt',
          tempFile.path,
          tempFile.lengthSync(),
        ),
        MockPlatformFile(
          'archive.bin',
          secondFile.path,
          secondFile.lengthSync(),
        ),
      ];

      final started = await serverService.startServer(
        port: 0,
        pin: '9999',
        selectedFiles: platformFiles,
        allowLoopbackFallback: true,
      );
      expect(started, isTrue);
      final baseUrl = 'http://127.0.0.1:${serverService.port}';

      // Test GET /api/files
      final filesRes = await http.get(Uri.parse('$baseUrl/api/files'));
      expect(filesRes.statusCode, 200);
      expect(filesRes.headers['content-type'], contains('application/json'));
      final filesList = jsonDecode(filesRes.body) as List;
      expect(filesList.length, 2);
      expect(filesList[0], {
        'id': '0',
        'name': 'test_sendzap.txt',
        'size': '21 B',
        'url': '/download/0',
      });
      expect(filesList[1]['id'], '1');
      expect(filesList[1]['name'], 'archive.bin');
      expect(filesList[1]['url'], '/download/1');

      // Test GET /download/0 streaming
      final downloadRes = await http.get(Uri.parse('$baseUrl/download/0'));
      expect(downloadRes.statusCode, 200);
      expect(downloadRes.body, 'Hello SendZap Stream!');
      expect(downloadRes.headers['content-type'], 'application/octet-stream');
      expect(
        downloadRes.headers['content-disposition'],
        contains('attachment; filename="test_sendzap.txt"'),
      );
      expect(downloadRes.headers['content-length'], '${tempFile.lengthSync()}');

      // Test GET /download/1 binary bytes
      final binRes = await http.get(Uri.parse('$baseUrl/download/1'));
      expect(binRes.statusCode, 200);
      expect(binRes.bodyBytes, [1, 2, 3, 4, 5]);
    });

    test('updateFiles dynamically updates /api/files without server restart',
        () async {
      await serverService.startServer(
        port: 0,
        pin: '1234',
        selectedFiles: [],
        allowLoopbackFallback: true,
      );
      final baseUrl = 'http://127.0.0.1:${serverService.port}';

      final initialRes = await http.get(Uri.parse('$baseUrl/api/files'));
      expect(initialRes.statusCode, 200);
      final initialList = jsonDecode(initialRes.body) as List;
      expect(initialList, isEmpty);

      final platformFile = MockPlatformFile(
        'test_sendzap.txt',
        tempFile.path,
        tempFile.lengthSync(),
      );

      serverService.updateFiles([platformFile]);

      final updatedRes = await http.get(Uri.parse('$baseUrl/api/files'));
      expect(updatedRes.statusCode, 200);
      final updatedList = jsonDecode(updatedRes.body) as List;
      expect(updatedList.length, 1);
      expect(updatedList[0]['name'], 'test_sendzap.txt');
    });

    test('GET /download/<invalid_id> and missing disk file return 404',
        () async {
      final deletedFile = File('${tempDir.path}/vanished.txt');
      await deletedFile.writeAsString('temporary');
      final platformFile = MockPlatformFile(
        'vanished.txt',
        deletedFile.path,
        deletedFile.lengthSync(),
      );
      await deletedFile.delete();

      await serverService.startServer(
        port: 0,
        pin: '1234',
        selectedFiles: [platformFile],
        allowLoopbackFallback: true,
      );
      final baseUrl = 'http://127.0.0.1:${serverService.port}';

      // Out-of-bounds index
      final outOfBoundsRes = await http.get(Uri.parse('$baseUrl/download/99'));
      expect(outOfBoundsRes.statusCode, 404);
      expect(outOfBoundsRes.body, 'File not found or no longer shared.');

      // Non-numeric ID
      final nonNumericRes = await http.get(Uri.parse('$baseUrl/download/abc'));
      expect(nonNumericRes.statusCode, 404);

      // Deleted file on disk
      final missingDiskRes = await http.get(Uri.parse('$baseUrl/download/0'));
      expect(missingDiskRes.statusCode, 404);
    });

    test('stopServer resets server state cleanly', () async {
      await serverService.startServer(
        port: 0,
        pin: '4321',
        selectedFiles: [],
        allowLoopbackFallback: true,
      );
      expect(serverService.isRunning, isTrue);

      await serverService.stopServer();
      expect(serverService.isRunning, isFalse);
      expect(serverService.serverIp, isNull);
      expect(serverService.currentPin, isNull);
      expect(serverService.serverUrl, isNull);
    });
  });
}
