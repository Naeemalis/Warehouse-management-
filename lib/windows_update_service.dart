import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Checks and installs signed-by-transport GitHub Releases for the Windows app.
/// Release assets must include NaeemSoft-WMS-Setup.exe and GitHub's SHA-256 digest.
class WindowsUpdateService {
  WindowsUpdateService._();

  static const String currentVersion =
      String.fromEnvironment('APP_VERSION', defaultValue: '0.1.0');
  static const String _releaseApi =
      'https://api.github.com/repos/Naeemalis/Warehouse-management-/releases/latest';
  static const String _installerName = 'NaeemSoft-WMS-Setup.exe';
  static const int _maxInstallerBytes = 300 * 1024 * 1024;

  static Future<WindowsUpdateRelease?> checkForUpdate() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(Uri.parse(_releaseApi));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, 'NaeemSoft-WMS-Updater');
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != HttpStatus.ok) return null;
      final body = await response.transform(utf8.decoder).join();
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic> ||
          data['draft'] == true ||
          data['prerelease'] == true) {
        return null;
      }

      final tag = (data['tag_name'] as String? ?? '').trim();
      final version = tag.startsWith('v') ? tag.substring(1) : tag;
      if (!_isValidVersion(version) || !_isNewer(version, currentVersion)) {
        return null;
      }

      final assets = data['assets'];
      if (assets is! List) return null;
      for (final item in assets) {
        if (item is! Map<String, dynamic> ||
            item['name'] != _installerName) {
          continue;
        }
        final url = item['browser_download_url'] as String?;
        final digest = item['digest'] as String?;
        if (url == null ||
            !url.startsWith('https://github.com/') ||
            digest == null ||
            !digest.startsWith('sha256:')) {
          return null;
        }
        return WindowsUpdateRelease(
          version: version,
          downloadUrl: url,
          sha256: digest.substring('sha256:'.length).toLowerCase(),
        );
      }
      return null;
    } catch (_) {
      // An unavailable update service must never prevent offline startup.
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static bool _isValidVersion(String value) =>
      RegExp(r'^\d+\.\d+\.\d+$').hasMatch(value);

  static bool _isNewer(String candidate, String current) {
    if (!_isValidVersion(candidate) || !_isValidVersion(current)) return false;
    final next = candidate.split('.').map(int.parse).toList();
    final installed = current.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (next[i] != installed[i]) return next[i] > installed[i];
    }
    return false;
  }

  static Future<void> downloadAndInstall(WindowsUpdateRelease release) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Windows updates are available only on Windows.');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    Directory? tempDirectory;
    try {
      tempDirectory = await Directory.systemTemp.createTemp('naeemsoft-wms-update-');
      final installer = File('${tempDirectory.path}\\$_installerName');
      final request = await client.getUrl(Uri.parse(release.downloadUrl));
      request.headers.set(HttpHeaders.userAgentHeader, 'NaeemSoft-WMS-Updater');
      final response = await request.close().timeout(const Duration(minutes: 3));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Installer download failed: HTTP ${response.statusCode}');
      }
      if (response.contentLength <= 0 ||
          response.contentLength > _maxInstallerBytes) {
        throw const HttpException('Installer size is invalid.');
      }

      final sink = installer.openWrite();
      await response.pipe(sink).timeout(const Duration(minutes: 5));
      final bytes = await installer.readAsBytes();
      if (bytes.isEmpty || bytes.length > _maxInstallerBytes) {
        throw const HttpException('Downloaded installer size is invalid.');
      }
      final actualDigest = sha256.convert(bytes).toString();
      if (actualDigest != release.sha256) {
        throw const HttpException('Installer SHA-256 verification failed.');
      }

      // Inno Setup requests elevation, replaces app files, and relaunches WMS.
      await Process.start(
        installer.path,
        const ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'],
        mode: ProcessStartMode.detached,
      );
      exit(0);
    } catch (_) {
      if (tempDirectory != null && await tempDirectory.exists()) {
        try {
          await tempDirectory.delete(recursive: true);
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}

class WindowsUpdateRelease {
  const WindowsUpdateRelease({
    required this.version,
    required this.downloadUrl,
    required this.sha256,
  });

  final String version;
  final String downloadUrl;
  final String sha256;
}
