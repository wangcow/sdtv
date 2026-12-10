import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Subtitle files downloaded from OpenSubtitles, kept so a title watched
/// again (or resumed) doesn't spend another of the day's downloads:
/// `~/.cache/sdtv/subs/<title>.<lang>.<fileId>.srt`.
class SubtitleFileCache {
  SubtitleFileCache({Directory? root}) : _root = root;

  final Directory? _root;

  Future<Directory> _dir() async {
    final root = _root;
    if (root != null) return root.create(recursive: true);
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final xdg = Platform.environment['XDG_CACHE_HOME'];
    final base = (xdg != null && xdg.isNotEmpty) ? xdg : '$home/.cache';
    return Directory('$base/sdtv/subs').create(recursive: true);
  }

  static String _stem(String titleKey, String lang) {
    // FNV-1a, 32-bit: a short, stable file name for any title key.
    var h = 0x811c9dc5;
    for (final b in utf8.encode(titleKey)) {
      h = ((h ^ b) * 0x01000193) & 0xffffffff;
    }
    return '${h.toRadixString(16).padLeft(8, '0')}.$lang.';
  }

  Future<List<File>> _files(String titleKey, String lang) async {
    final stem = _stem(titleKey, lang);
    final dir = await _dir();
    final out = <File>[];
    await for (final e in dir.list()) {
      final name = e.uri.pathSegments.last;
      if (e is File && name.startsWith(stem) && name.endsWith('.srt')) {
        out.add(e);
      }
    }
    out.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return out;
  }

  /// The newest file kept for this title and language, or null.
  Future<File?> latest(String titleKey, String lang) async {
    final f = await _files(titleKey, lang);
    return f.isEmpty ? null : f.first;
  }

  /// OpenSubtitles file ids already downloaded for this title.
  Future<Set<int>> fileIds(String titleKey, String lang) async {
    final stem = _stem(titleKey, lang);
    return {
      for (final f in await _files(titleKey, lang))
        ?int.tryParse(
          f.uri.pathSegments.last.substring(stem.length).split('.').first,
        ),
    };
  }

  Future<File> save(
    String titleKey,
    String lang,
    int fileId,
    Uint8List bytes,
  ) async {
    final dir = await _dir();
    final f = File('${dir.path}/${_stem(titleKey, lang)}$fileId.srt');
    return f.writeAsBytes(bytes, flush: true);
  }
}
