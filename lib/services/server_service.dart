import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:sendzap/services/foreground_service_handler.dart';

class ServerService {
  HttpServer? _server;
  String? _serverIp;
  int _port = 8888;
  List<PlatformFile> _selectedFiles = [];
  String? _currentPin;

  bool get isRunning => _server != null;
  String? get serverIp => _serverIp;
  int get port => _port;
  String? get currentPin => _currentPin;
  String? get serverUrl =>
      isRunning && _serverIp != null ? 'http://$_serverIp:$_port' : null;
  String? get pingUrl =>
      isRunning && _serverIp != null ? 'http://$_serverIp:$_port/ping' : null;

  bool _isPrivateLocalIp(String ip) {
    if (ip.startsWith('192.168.') || ip.startsWith('10.')) {
      return true;
    }

    final parts = ip.split('.');
    if (parts.length != 4 || parts.first != '172') {
      return false;
    }

    final secondOctet = int.tryParse(parts[1]);
    return secondOctet != null && secondOctet >= 16 && secondOctet <= 31;
  }

  /// Sets the selected files and access PIN for the active server session.
  void setServerData(List<PlatformFile> files, String pin) {
    _selectedFiles = List.from(files);
    _currentPin = pin;
  }

  /// Dynamically updates the list of files served by the /api/files endpoint.
  void updateFiles(List<PlatformFile> newFiles) {
    _selectedFiles = List.from(newFiles);
  }

  /// Format file byte size into human readable string (KB, MB, GB).
  String _formatFileSize(int bytes) {
    if (bytes <= 0) return '0 B';
    const suffixes = ['B', 'KB', 'MB', 'GB', 'TB'];
    final i = (log(bytes) / log(1024)).floor();
    final size = bytes / pow(1024, i);
    return '${size.toStringAsFixed(size >= 10 || i == 0 ? 0 : 1)} ${suffixes[i]}';
  }

  /// Loads assets/index.html safely from rootBundle or file fallback.
  Future<String> _loadIndexHtml() async {
    try {
      return await rootBundle.loadString('assets/index.html');
    } catch (e) {
      final file = File('assets/index.html');
      if (await file.exists()) {
        return await file.readAsString();
      }
      return '<html><body><h1>SendZap Web UI</h1></body></html>';
    }
  }

  /// Resolves the device's local IPv4 address (Wi-Fi/Hotspot).
  Future<String?> getLocalIpAddress() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );

      // Priority 1: Check known hotspot/Wi-Fi interface names (wlan, ap, softap, rndis)
      for (final interface in interfaces) {
        final name = interface.name.toLowerCase();
        if (name.contains('wlan') ||
            name.contains('ap') ||
            name.contains('softap') ||
            name.contains('rndis')) {
          for (final addr in interface.addresses) {
            if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
              final ip = addr.address;
              if (_isPrivateLocalIp(ip)) {
                return ip;
              }
            }
          }
        }
      }

      // Priority 2: Check all non-loopback interfaces for private IPv4 ranges (192.168.x.x, 10.x.x.x, 172.x.x.x)
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
            final ip = addr.address;
            if (_isPrivateLocalIp(ip)) {
              return ip;
            }
          }
        }
      }

      // Priority 3: Fallback to any non-loopback IPv4 address found in NetworkInterface.list
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
            return addr.address;
          }
        }
      }
    } catch (_) {}

    // Priority 4: Fallback to NetworkInfo getWifiIP()
    try {
      final info = NetworkInfo();
      final wifiIp = await info.getWifiIP();
      if (wifiIp != null &&
          wifiIp.isNotEmpty &&
          wifiIp != '0.0.0.0' &&
          wifiIp != '127.0.0.1') {
        return wifiIp;
      }
    } catch (_) {}

    return null;
  }

  /// Middleware attaching CORS and No-Cache headers.
  Middleware _corsAndConnectionMiddleware() {
    return (Handler innerHandler) {
      return (Request request) async {
        debugPrint('SendZap HTTP Request: ${request.method} ${request.requestedUri}');
        final response = await innerHandler(request);
        return response.change(headers: {
          'Access-Control-Allow-Origin': '*',
          'Cache-Control': 'no-cache, no-store, must-revalidate',
        });
      };
    };
  }

  /// Builds the Shelf Router with API endpoints.
  Router _createRouter() {
    final router = Router();

    // GET / -> Serve index.html cleanly as UTF-8 bytes with explicit Content-Length
    router.get('/', (Request request) async {
      final htmlStr = await _loadIndexHtml();
      final bytes = utf8.encode(htmlStr);
      return Response.ok(
        bytes,
        headers: {
          'content-type': 'text/html; charset=utf-8',
          'content-length': '${bytes.length}',
        },
      );
    });

    // GET /ping -> Test endpoint
    router.get('/ping', (Request request) {
      final bytes = utf8.encode('pong');
      return Response.ok(
        bytes,
        headers: {
          'content-type': 'text/plain; charset=utf-8',
          'content-length': '${bytes.length}',
        },
      );
    });

    // POST /api/verify -> Validate PIN
    router.post('/api/verify', (Request request) async {
      try {
        final body = await request.readAsString();
        final Map<String, dynamic> data = jsonDecode(body);
        final submittedPin = data['pin']?.toString();

        if (_currentPin != null && submittedPin == _currentPin) {
          final bytes = utf8.encode(jsonEncode({'success': true}));
          return Response.ok(
            bytes,
            headers: {
              'content-type': 'application/json; charset=utf-8',
              'content-length': '${bytes.length}',
            },
          );
        }

        final bytes = utf8.encode(jsonEncode({'success': false, 'error': 'Invalid PIN'}));
        return Response(
          401,
          body: bytes,
          headers: {
            'content-type': 'application/json; charset=utf-8',
            'content-length': '${bytes.length}',
          },
        );
      } catch (e) {
        final bytes = utf8.encode(jsonEncode({'success': false, 'error': 'Malformed request'}));
        return Response.badRequest(
          body: bytes,
          headers: {
            'content-type': 'application/json; charset=utf-8',
            'content-length': '${bytes.length}',
          },
        );
      }
    });

    // GET /api/files -> List selected files
    router.get('/api/files', (Request request) {
      final filesList = _selectedFiles.asMap().entries.map((entry) {
        final index = entry.key;
        final file = entry.value;
        final sizeBytes = (file.path != null && File(file.path!).existsSync())
            ? File(file.path!).lengthSync()
            : (file.lengthSync() ?? 0);

        return {
          'id': '$index',
          'name': file.name,
          'size': _formatFileSize(sizeBytes),
          'url': '/download/$index',
        };
      }).toList();

      final bytes = utf8.encode(jsonEncode(filesList));
      return Response.ok(
        bytes,
        headers: {
          'content-type': 'application/json; charset=utf-8',
          'content-length': '${bytes.length}',
        },
      );
    });

    // GET /download/<id> -> Stream file via File(path).openRead()
    router.get('/download/<id>', (Request request, String id) async {
      final index = int.tryParse(id);
      if (index == null ||
          _selectedFiles.isEmpty ||
          index < 0 ||
          index >= _selectedFiles.length) {
        return Response.notFound(
          'File not found or no longer shared.',
          headers: {'content-type': 'text/plain; charset=utf-8'},
        );
      }

      final platformFile = _selectedFiles[index];
      final path = platformFile.path;
      if (path == null) {
        return Response.notFound(
          jsonEncode({'error': 'File path unavailable'}),
          headers: {'content-type': 'application/json'},
        );
      }

      final file = File(path);
      if (!await file.exists()) {
        return Response.notFound(
          jsonEncode({'error': 'File does not exist on disk'}),
          headers: {'content-type': 'application/json'},
        );
      }

      final fileSize = await file.length();
      final fileStream = file.openRead();

      return Response.ok(
        fileStream,
        headers: {
          'content-type': 'application/octet-stream',
          'content-disposition':
              'attachment; filename="${Uri.encodeComponent(platformFile.name)}"',
          'content-length': '$fileSize',
          'accept-ranges': 'bytes',
        },
      );
    });

    return router;
  }

  /// Starts the embedded HTTP server on all IPv4 interfaces and advertises the detected local IP.
  Future<bool> startServer({
    int port = 8888,
    List<PlatformFile>? selectedFiles,
    String? pin,
    bool allowLoopbackFallback = false,
  }) async {
    if (selectedFiles != null && pin != null) {
      setServerData(selectedFiles, pin);
    }

    if (_server != null) {
      return true;
    }

    _port = port;
    try {
      _serverIp = await getLocalIpAddress();
      if (_serverIp == null || _serverIp == '127.0.0.1') {
        if (allowLoopbackFallback) {
          _serverIp = '127.0.0.1';
        } else {
          _serverIp = null;
          _currentPin = null;
          return false;
        }
      }

      // Start Android foreground service BEFORE binding the server.
      // This ensures Android doesn't restrict network access or kill the process.
      try {
        if (Platform.isAndroid) {
          final result = await FlutterForegroundTask.startService(
            serviceId: 888,
            notificationTitle: 'SendZap Server Active',
            notificationText: 'Sharing on http://$_serverIp:$_port',
            callback: startForegroundCallback,
          );
          if (result is ServiceRequestFailure) {
            // Log but don't fail — the server may still work in debug mode
          }
        }
      } catch (_) {
        // Foreground service may fail on non-Android or older devices
      }

      final router = _createRouter();
      final handler = const Pipeline()
          .addMiddleware(_corsAndConnectionMiddleware())
          .addHandler(router.call);

      try {
        _server = await shelf_io.serve(
          handler,
          InternetAddress.anyIPv6,
          _port,
          shared: false,
        );
        debugPrint('SendZap server bound to anyIPv6 (dual-stack) on port $_port');
      } catch (e) {
        debugPrint('Failed to bind anyIPv6: $e. Falling back to anyIPv4...');
        _server = await shelf_io.serve(
          handler,
          InternetAddress.anyIPv4,
          _port,
          shared: false,
        );
        debugPrint('SendZap server bound to anyIPv4 on port $_port');
      }
      _port = _server!.port;

      try {
        await WakelockPlus.enable();
      } catch (_) {}

      return true;
    } catch (e) {
      // Stop the foreground service if server failed to start
      try {
        if (Platform.isAndroid) {
          await FlutterForegroundTask.stopService();
        }
      } catch (_) {}
      _server = null;
      _serverIp = null;
      _currentPin = null;
      return false;
    }
  }

  /// Stops the server cleanly.
  Future<void> stopServer() async {
    try {
      await WakelockPlus.disable();
    } catch (_) {}

    // Stop the Android foreground service
    try {
      if (Platform.isAndroid) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}

    if (_server != null) {
      await _server!.close(force: true);
      _server = null;
      _serverIp = null;
      _currentPin = null;
      _selectedFiles.clear();
    }
  }
}
