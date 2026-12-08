import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:app_settings/app_settings.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:sendzap/services/server_service.dart';

void main() {
  // Initialize port for foreground task <-> UI communication.
  FlutterForegroundTask.initCommunicationPort();
  runApp(const SendZapApp());
}

class SendZapApp extends StatelessWidget {
  final ServerService? serverService;

  const SendZapApp({super.key, this.serverService});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SendZap',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF6C5CE7),
        scaffoldBackgroundColor: const Color(0xFF0F0F1A),
        cardTheme: const CardThemeData(
          color: Color(0xFF1A1A2E),
          elevation: 2,
        ),
      ),
      home: FileSelectionScreen(serverService: serverService),
    );
  }
}

class FileSelectionScreen extends StatefulWidget {
  final ServerService? serverService;

  const FileSelectionScreen({super.key, this.serverService});

  @override
  State<FileSelectionScreen> createState() => _FileSelectionScreenState();
}

class _FileSelectionScreenState extends State<FileSelectionScreen>
    with WidgetsBindingObserver {
  late final ServerService _serverService;
  List<PlatformFile> _selectedFiles = [];
  bool _isLoading = false;
  String? _currentPin;
  StreamSubscription<dynamic>? _connectivitySubscription;
  String? _localIp;
  bool _hasValidLocalNetwork = false;
  bool _isCheckingNetwork = false;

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

  @override
  void initState() {
    super.initState();
    _serverService = widget.serverService ?? ServerService();
    WidgetsBinding.instance.addObserver(this);
    _clearTemporaryCache();
    _initConnectivity();
    _initForegroundTask();
  }

  /// Initialize the foreground task service configuration.
  void _initForegroundTask() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'sendzap_server',
        channelName: 'SendZap File Server',
        channelDescription:
            'Keeps the SendZap HTTP server alive while sharing files.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  static const _permissionChannel =
      MethodChannel('com.hybridtheorylabs.sendzap/permissions');

  /// Request notification and local network permissions required for server operation on modern Android.
  Future<void> _requestNotificationPermission() async {
    if (!Platform.isAndroid) return;
    final notificationPermission =
        await FlutterForegroundTask.checkNotificationPermission();
    if (notificationPermission != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    try {
      if (await Permission.nearbyWifiDevices.isDenied) {
        await Permission.nearbyWifiDevices.request();
      }
    } catch (_) {}
    try {
      await _permissionChannel.invokeMethod('requestLocalNetworkPermission');
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _updateNetworkStateWithRetry();
    }
  }

  Future<void> _initConnectivity() async {
    try {
      _connectivitySubscription =
          Connectivity().onConnectivityChanged.listen((_) {
        _updateNetworkStateWithRetry(maxAttempts: 1);
      });
    } catch (_) {}
    await _updateNetworkStateWithRetry(maxAttempts: 1);
  }

  /// Checks for a valid local network interface with a retry loop (up to 3 attempts, 1s delay)
  /// to handle OS delays in assigning IP addresses when toggling Hotspot/Wi-Fi.
  Future<void> _updateNetworkStateWithRetry({
    int maxAttempts = 3,
    Duration delay = const Duration(seconds: 1),
  }) async {
    if (_isCheckingNetwork) return;

    if (mounted) {
      setState(() {
        _isCheckingNetwork = true;
      });
    } else {
      _isCheckingNetwork = true;
    }

    try {
      for (int attempt = 0; attempt < maxAttempts; attempt++) {
        final ip = await _serverService.getLocalIpAddress();
        final bool hasValidIp = ip != null &&
            _isPrivateLocalIp(ip) &&
            ip != '127.0.0.1' &&
            ip != '0.0.0.0';

        if (!hasValidIp && _serverService.isRunning) {
          await _serverService.stopServer();
          _currentPin = null;
        }

        if (mounted) {
          setState(() {
            _localIp = ip;
            _hasValidLocalNetwork = hasValidIp;
          });
        }

        if (hasValidIp) {
          break;
        }

        if (attempt < maxAttempts - 1) {
          await Future.delayed(delay);
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isCheckingNetwork = false;
        });
      } else {
        _isCheckingNetwork = false;
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySubscription?.cancel();
    _serverService.stopServer();
    try {
      WakelockPlus.disable();
    } catch (_) {}
    super.dispose();
  }

  Future<void> _clearTemporaryCache() async {
    try {
      await FilePicker.clearTemporaryFiles();
    } catch (_) {}
  }

  Future<void> _clearSelection() async {
    setState(() {
      _selectedFiles = [];
    });
    if (_serverService.isRunning) {
      _serverService.updateFiles(_selectedFiles);
    }
    try {
      await FilePicker.clearTemporaryFiles();
    } catch (_) {}
  }

  void _removeFileAt(int index) {
    if (index >= 0 && index < _selectedFiles.length) {
      setState(() {
        _selectedFiles.removeAt(index);
      });
      if (_serverService.isRunning) {
        _serverService.updateFiles(_selectedFiles);
      }
    }
  }

  Future<void> _toggleServer() async {
    if (!_hasValidLocalNetwork) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'A valid local network (Wi-Fi or Hotspot) is required to start the server.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    }

    if (_serverService.isRunning) {
      await _serverService.stopServer();
      _currentPin = null;
      _selectedFiles.clear();
      try {
        await FilePicker.clearTemporaryFiles();
      } catch (_) {}
    } else {
      // Request notification permission before starting server (needed for foreground service on Android 13+)
      await _requestNotificationPermission();

      final pin = (Random().nextInt(9000) + 1000).toString();
      _currentPin = pin;
      final success = await _serverService.startServer(
        selectedFiles: _selectedFiles,
        pin: pin,
      );
      if (!success && mounted) {
        _currentPin = null;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Failed to start HTTP server on port 8888'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  /// Defensive permission request logic based on OS platform and version.
  Future<bool> _requestStoragePermissions() async {
    if (kIsWeb) {
      // Web handles file picking via standard browser file inputs natively.
      return true;
    }

    if (Platform.isAndroid) {
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      final sdkInt = androidInfo.version.sdkInt;

      if (sdkInt >= 33) {
        // Android 13+ (API 33+) uses Scoped Storage media permissions
        Map<Permission, PermissionStatus> statuses = await [
          Permission.photos,
          Permission.videos,
        ].request();

        final photosGranted = statuses[Permission.photos]?.isGranted == true ||
            statuses[Permission.photos]?.isLimited == true;
        final videosGranted = statuses[Permission.videos]?.isGranted == true ||
            statuses[Permission.videos]?.isLimited == true;

        if (photosGranted || videosGranted) {
          return true;
        }

        // Check legacy storage status or SAF fallback
        final legacyStatus = await Permission.storage.status;
        return legacyStatus.isGranted || legacyStatus.isLimited;
      } else {
        // Android 12 and lower uses READ/WRITE_EXTERNAL_STORAGE
        final status = await Permission.storage.request();
        return status.isGranted || status.isLimited;
      }
    } else if (Platform.isIOS) {
      final status = await Permission.photos.request();
      return status.isGranted || status.isLimited;
    }

    // Windows, macOS, Linux
    return true;
  }

  /// Triggers permission check and opens file picker if granted.
  Future<void> _handleFileSelection() async {
    setState(() {
      _isLoading = true;
    });

    try {
      // Execute permission_handler checks on mobile platforms (Android/iOS) only.
      // Desktop platforms (Windows, macOS, Linux) and Web bypass permission checks.
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final bool hasPermission = await _requestStoragePermissions();

        if (!hasPermission && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(
                children: [
                  Icon(Icons.error_outline, color: Colors.white),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Storage permission denied. Please grant permission to select files.',
                    ),
                  ),
                ],
              ),
              backgroundColor: Colors.redAccent.shade700,
              duration: const Duration(seconds: 4),
              action: SnackBarAction(
                label: 'SETTINGS',
                textColor: Colors.white,
                onPressed: () {
                  openAppSettings();
                },
              ),
            ),
          );
          return;
        }
      }

      // Open file picker retrieving file paths without loading full byte data into cache
      // ignore: deprecated_member_use
      final List<PlatformFile> files = await FilePicker.pickFiles(
        // ignore: deprecated_member_use
        withData: false,
      );

      if (files.isNotEmpty) {
        final existingPaths = _selectedFiles
            .where((f) => f.path != null)
            .map((f) => f.path!)
            .toSet();
        final existingNames = _selectedFiles
            .where((f) => f.path == null)
            .map((f) => f.name)
            .toSet();

        final newUniqueFiles = files.where((f) {
          if (f.path != null) {
            return !existingPaths.contains(f.path);
          } else {
            return !existingNames.contains(f.name);
          }
        }).toList();

        if (newUniqueFiles.isNotEmpty) {
          setState(() {
            _selectedFiles = [..._selectedFiles, ...newUniqueFiles];
          });
          if (_serverService.isRunning) {
            _serverService.updateFiles(_selectedFiles);
            if (_currentPin != null && _serverService.currentPin == null) {
              _serverService.setServerData(_selectedFiles, _currentPin!);
            }
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error selecting files: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  /// Format file byte size into human readable string (KB, MB, GB).
  String _formatFileSize(int bytes) {
    if (bytes <= 0) return '0 B';
    const suffixes = ['B', 'KB', 'MB', 'GB', 'TB'];
    final i = (log(bytes) / log(1024)).floor();
    final size = bytes / pow(1024, i);
    return '${size.toStringAsFixed(size >= 10 || i == 0 ? 0 : 1)} ${suffixes[i]}';
  }

  IconData _getFileIcon(String? extension) {
    if (extension == null) return Icons.insert_drive_file_outlined;
    final ext = extension.toLowerCase();
    if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'svg'].contains(ext)) {
      return Icons.image_outlined;
    } else if (['mp4', 'mkv', 'mov', 'avi', 'webm'].contains(ext)) {
      return Icons.video_library_outlined;
    } else if (['mp3', 'wav', 'aac', 'flac', 'm4a'].contains(ext)) {
      return Icons.audio_file_outlined;
    } else if (['pdf', 'doc', 'docx', 'txt', 'md'].contains(ext)) {
      return Icons.description_outlined;
    } else if (['zip', 'rar', '7z', 'tar', 'gz'].contains(ext)) {
      return Icons.folder_zip_outlined;
    }
    return Icons.insert_drive_file_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: primaryColor.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.bolt_rounded, color: primaryColor),
            ),
            const SizedBox(width: 12),
            const Text(
              'SendZap',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF16162A),
        elevation: 0,
      ),
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(20.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Network Status / Server Control Section
              if (!_hasValidLocalNetwork)
                Card(
                  key: const Key('local_network_warning_card'),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: Colors.amber.shade700.withValues(alpha: 0.5),
                      width: 1.5,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(20.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.amber.shade900
                                    .withValues(alpha: 0.3),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(
                                Icons.wifi_off_rounded,
                                color: Colors.amberAccent,
                                size: 28,
                              ),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Text(
                                'Local Network Required',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'SendZap transfers files over a local connection. Connect to the same Wi-Fi network as the receiver, or enable your Personal Hotspot.',
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade300,
                            height: 1.4,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 44,
                                child: ElevatedButton.icon(
                                  key: const Key('open_network_settings_button'),
                                  onPressed: () {
                                    try {
                                      AppSettings.openAppSettings(
                                          type: AppSettingsType.hotspot);
                                    } catch (_) {
                                      try {
                                        AppSettings.openAppSettings(
                                            type: AppSettingsType.wifi);
                                      } catch (_) {}
                                    }
                                  },
                                  icon: const Icon(Icons.settings_outlined,
                                      size: 18),
                                  label: const Text(
                                    'Open Settings',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold),
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: primaryColor,
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            SizedBox(
                              height: 44,
                              child: OutlinedButton.icon(
                                key: const Key('check_again_button'),
                                onPressed: _isCheckingNetwork
                                    ? null
                                    : () => _updateNetworkStateWithRetry(),
                                icon: _isCheckingNetwork
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.amberAccent,
                                        ),
                                      )
                                    : const Icon(Icons.refresh_rounded,
                                        size: 18),
                                label: const Text(
                                  'Check Again',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.amberAccent,
                                  side: BorderSide(
                                      color: Colors.amber.shade600),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              else
                Card(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: _serverService.isRunning
                          ? Colors.greenAccent.withValues(alpha: 0.5)
                          : primaryColor.withValues(alpha: 0.3),
                      width: 1.5,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(20.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.dns_outlined,
                                  color: _serverService.isRunning
                                      ? Colors.greenAccent
                                      : Colors.grey,
                                ),
                                const SizedBox(width: 10),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'HTTP Server',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (_localIp != null)
                                      Text(
                                        'IP: $_localIp',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Colors.grey.shade400,
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: _serverService.isRunning
                                    ? Colors.greenAccent.withValues(alpha: 0.15)
                                    : Colors.redAccent.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      color: _serverService.isRunning
                                          ? Colors.greenAccent
                                          : Colors.redAccent,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _serverService.isRunning
                                        ? 'Running'
                                        : 'Stopped',
                                    style: TextStyle(
                                      color: _serverService.isRunning
                                          ? Colors.greenAccent
                                          : Colors.redAccent,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (_serverService.isRunning &&
                            _serverService.serverUrl != null) ...[
                          const SizedBox(height: 16),
                          // Wakelock Warning Text Block
                          Container(
                            key: const Key('wakelock_warning_banner'),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.amber.shade900
                                  .withValues(alpha: 0.25),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: Colors.amber.shade600,
                                width: 1,
                              ),
                            ),
                            child: const Row(
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  color: Colors.amberAccent,
                                  size: 20,
                                ),
                                SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'Keep this app open and screen on. Transfers will fail if you minimize the app.',
                                    style: TextStyle(
                                      color: Colors.amberAccent,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          // Prominent QR Code Generator
                          Center(
                            child: Container(
                              key: const Key('qr_code_container'),
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(16),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.3),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                                border: Border.all(
                                  color: primaryColor.withValues(alpha: 0.5),
                                  width: 2,
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  QrImageView(
                                    data: _serverService.serverUrl!,
                                    version: QrVersions.auto,
                                    size: 200.0,
                                    backgroundColor: Colors.white,
                                    eyeStyle: const QrEyeStyle(
                                      eyeShape: QrEyeShape.square,
                                      color: Color(0xFF0F0F1A),
                                    ),
                                    dataModuleStyle: const QrDataModuleStyle(
                                      dataModuleShape: QrDataModuleShape.square,
                                      color: Color(0xFF0F0F1A),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  const Text(
                                    'Scan with camera to connect',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF4A5568),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          // Server URL Row (Manual Fallback)
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.black38,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: Colors.white10,
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.link,
                                    size: 18, color: Colors.grey),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: SelectableText(
                                    _serverService.serverUrl!,
                                    key: const Key('server_url_text'),
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      color: Colors.greenAccent,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: const Key('copy_url_button'),
                                  tooltip: 'Copy URL',
                                  icon: const Icon(Icons.copy, size: 18),
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(
                                          text: _serverService.serverUrl!),
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                            'Server URL copied to clipboard!'),
                                        duration: Duration(seconds: 2),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          // PIN Display Row
                          if (_currentPin != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.indigo.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: Colors.indigo.withValues(alpha: 0.3),
                                ),
                              ),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.lock_outline,
                                          size: 18,
                                          color: Colors.indigoAccent),
                                      const SizedBox(width: 8),
                                      const Text(
                                        'Security PIN:',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: Colors.grey,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        _currentPin!,
                                        key: const Key('server_pin_text'),
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontFamily: 'monospace',
                                          fontWeight: FontWeight.bold,
                                          letterSpacing: 3,
                                          color: Colors.indigoAccent,
                                        ),
                                      ),
                                    ],
                                  ),
                                  IconButton(
                                    key: const Key('copy_pin_button'),
                                    tooltip: 'Copy PIN',
                                    icon: const Icon(Icons.copy,
                                        size: 18, color: Colors.indigoAccent),
                                    onPressed: () {
                                      Clipboard.setData(
                                        ClipboardData(text: _currentPin!),
                                      );
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                              'Security PIN copied to clipboard!'),
                                          duration: Duration(seconds: 2),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                        ],
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          height: 44,
                          child: ElevatedButton.icon(
                            key: const Key('server_toggle_button'),
                            onPressed: _toggleServer,
                            icon: Icon(
                              _serverService.isRunning
                                  ? Icons.stop_circle_outlined
                                  : Icons.play_circle_outline,
                            ),
                            label: Text(
                              _serverService.isRunning
                                  ? 'Stop Server'
                                  : 'Start Server',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _serverService.isRunning
                                  ? Colors.redAccent.shade700
                                  : primaryColor,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 20),

              // Header Action Card
              Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: primaryColor.withValues(alpha: 0.3),
                    width: 1,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Column(
                    children: [
                      Icon(
                        Icons.cloud_upload_outlined,
                        size: 48,
                        color: primaryColor,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Select Files to Send',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Choose photos, videos, or documents to share',
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.grey.shade400,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      SizedBox(
                        width: double.infinity,
                        height: 50,
                        child: ElevatedButton.icon(
                          key: const Key('select_files_button'),
                          onPressed: _isLoading ? null : _handleFileSelection,
                          icon: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.add_circle_outline),
                          label: Text(
                            _isLoading
                                ? 'Requesting Access...'
                                : 'Select Files',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: primaryColor,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),

              // Files List Header
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Selected Files',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Row(
                    children: [
                      if (_selectedFiles.isNotEmpty) ...[
                        TextButton.icon(
                          key: const Key('clear_selection_button'),
                          onPressed: _clearSelection,
                          icon: const Icon(
                            Icons.delete_outline,
                            size: 18,
                            color: Colors.redAccent,
                          ),
                          label: const Text(
                            'Clear Selection',
                            style: TextStyle(
                              color: Colors.redAccent,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: primaryColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${_selectedFiles.length} items',
                          style: TextStyle(
                            color: primaryColor,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Files List View / Empty State
              _selectedFiles.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40.0),
                      child: Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.folder_open_outlined,
                              size: 64,
                              color: Colors.grey.shade700,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'No files selected yet',
                              style: TextStyle(
                                fontSize: 16,
                                color: Colors.grey.shade500,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Tap "Select Files" to choose media or documents',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: _selectedFiles.length,
                      separatorBuilder: (context, index) =>
                          const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final file = _selectedFiles[index];
                        final fileSize = file.lengthSync() ?? 0;
                        return Card(
                          margin: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor:
                                  primaryColor.withValues(alpha: 0.15),
                              child: Icon(
                                _getFileIcon(file.extension),
                                color: primaryColor,
                              ),
                            ),
                            title: Text(
                              file.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              file.path ?? 'Path unavailable',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade500,
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black26,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    _formatFileSize(fileSize),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                IconButton(
                                  key: Key('remove_file_$index'),
                                  icon: const Icon(Icons.close,
                                      size: 18, color: Colors.grey),
                                  tooltip: 'Remove File',
                                  onPressed: () => _removeFileAt(index),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ],
          ),
        ),
      ),
    );
  }
}
