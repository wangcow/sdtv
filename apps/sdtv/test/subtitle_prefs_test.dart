import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/services/settings_store.dart';
import 'package:sdtv/services/subtitle_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('Off asks mpv for no subtitle track', () {
    final conf = mpvSubtitleConf(SubtitleMode.off, SubtitleLanguage.byId('en'));
    expect(conf.trim(), 'sid=no');
  });

  test('On picks the language, even when audio matches it', () {
    final conf = mpvSubtitleConf(SubtitleMode.on, SubtitleLanguage.byId('fr'));
    expect(conf, contains('sid=auto'));
    expect(conf, contains('slang=fr,fre,fra'));
    expect(conf, contains('subs-with-matching-audio=yes'));
  });

  test('language list wraps and unknown ids fall back to English', () {
    expect(SubtitleLanguage.byId('xx').id, 'en');
    expect(SubtitleLanguage.all.last.next.id, 'en');
  });

  test('store defaults to Off and remembers choices', () async {
    SharedPreferences.setMockInitialValues({});
    final store = SettingsStore(await SharedPreferences.getInstance());
    expect(store.subtitleMode, SubtitleMode.off);
    expect(store.subtitleLanguage.id, 'en');
    await store.setSubtitleMode(SubtitleMode.on);
    await store.setSubtitleLanguage(SubtitleLanguage.byId('es'));
    expect(store.subtitleMode, SubtitleMode.on);
    expect(store.subtitleLanguage.id, 'es');
  });

  test('audio language: file default unless chosen', () async {
    expect(mpvAudioConf(null), '');
    expect(mpvAudioConf(SubtitleLanguage.byId('es')), 'alang=es,spa\n');
    SharedPreferences.setMockInitialValues({});
    final store = SettingsStore(await SharedPreferences.getInstance());
    expect(store.audioLanguage, isNull);
    await store.setAudioLanguage(SubtitleLanguage.byId('de'));
    expect(store.audioLanguage!.id, 'de');
    await store.setAudioLanguage(null);
    expect(store.audioLanguage, isNull);
  });

  test('live picture defaults to Sharp', () async {
    SharedPreferences.setMockInitialValues({});
    final store = SettingsStore(await SharedPreferences.getInstance());
    expect(store.livePicture, LivePicture.sharp);
    await store.setLivePicture(LivePicture.smooth);
    expect(store.livePicture, LivePicture.smooth);
  });
}
