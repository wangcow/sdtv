/// Default subtitle behaviour for every movie, episode and channel.
///
/// mpv on its own turns on any subtitle track a file marks "default" (often
/// a broadcast closed-caption track), which is why captions used to appear
/// unasked. sdtv now always says what it wants.
enum SubtitleMode { off, on }

/// A language choice in Settings → Player.
class SubtitleLanguage {
  const SubtitleLanguage(this.id, this.label, this.codes);

  final String id;
  final String label;

  /// mpv `slang` codes, most likely first (ISO 639-1, then 639-2 B/T).
  final List<String> codes;

  static const all = <SubtitleLanguage>[
    SubtitleLanguage('en', 'English', ['en', 'eng']),
    SubtitleLanguage('es', 'Spanish', ['es', 'spa']),
    SubtitleLanguage('fr', 'French', ['fr', 'fre', 'fra']),
    SubtitleLanguage('de', 'German', ['de', 'ger', 'deu']),
    SubtitleLanguage('pt', 'Portuguese', ['pt', 'por']),
    SubtitleLanguage('it', 'Italian', ['it', 'ita']),
    SubtitleLanguage('ar', 'Arabic', ['ar', 'ara']),
  ];

  static SubtitleLanguage byId(String? id) =>
      all.firstWhere((l) => l.id == id, orElse: () => all.first);

  /// The language after this one, wrapping round.
  SubtitleLanguage get next => step(1);

  /// The language [delta] places on (negative: back), wrapping round.
  SubtitleLanguage step(int delta) {
    final n = all.length;
    return all[((all.indexOf(this) + delta) % n + n) % n];
  }
}

/// Live TV scaling (Settings → Player → Live TV picture).
enum LivePicture { sharp, smooth }

/// mpv `alang` line for an audio language choice; null keeps the file's
/// default track.
String mpvAudioConf(SubtitleLanguage? lang) =>
    lang == null ? '' : 'alang=${lang.codes.join(',')}\n';

/// mpv config lines for the chosen default (written to sdtv.conf, where an
/// option an older mpv lacks only warns instead of stopping playback).
///
/// Off: no track at start; the watch menu can still turn one on.
/// On: the chosen language, even when the audio is in that language too,
/// else whatever track the file marks default.
String mpvSubtitleConf(SubtitleMode mode, SubtitleLanguage lang) {
  switch (mode) {
    case SubtitleMode.off:
      return 'sid=no\n';
    case SubtitleMode.on:
      return 'sid=auto\n'
          'slang=${lang.codes.join(',')}\n'
          'subs-with-matching-audio=yes\n'
          'subs-fallback=default\n';
  }
}
