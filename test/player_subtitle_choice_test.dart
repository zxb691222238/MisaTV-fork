import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _app() async {
  final http = AppHttp();
  final tokens = <String, String>{};
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(
      driveTokens: () => tokens,
      localSeed: () => <String, String>{},
    ),
    PySpiderService(driveTokens: () => tokens),
    JarSpiderService(
      driveTokens: () => tokens,
      driveSeed: () => <String, String>{},
      http: http,
    ),
  );
  return AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: tokens,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState app;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    app = await _app();
  });
  tearDown(() => app.dispose());

  test('旧在线字幕和本地文件只恢复到对应集', () async {
    await app.saveSubtitleChoice(
      resource: 's|id',
      episode: '1',
      providerId: 'a',
      id: 'b',
      name: 'c',
    );
    await app.savePlayerSubtitleChoice('s|id', '2', {
      'mode': 'local',
      'path': '2.srt',
    });
    app.subtitleChoices = app.store.loadSubtitleChoices();
    expect(app.playerSubtitleChoiceFor('s|id', '1')?['i'], 'b');
    expect(app.playerSubtitleChoiceFor('s|id', '2')?['path'], '2.srt');
    expect(app.playerSubtitleChoiceFor('s|id', '3'), isNull);
  });

  test('本集优先，跨集恢复最近更新的偏好并隔离相似资源', () async {
    const embedded = {
      'mode': 'embedded',
      'language': 'chi',
      'title': '简体中文',
      'ordinal': '1',
    };
    await app.savePlayerSubtitleChoice('s|id', '1', embedded);
    await app.savePlayerSubtitleChoice('s|id', '2', {'mode': 'off'});
    expect(app.playerSubtitleChoiceFor('s|id', '1'), embedded);
    expect(app.playerSubtitleChoiceFor('s|id', '3')?['mode'], 'off');
    await app.savePlayerSubtitleChoice('s|id', '1', {'mode': 'auto'});
    await app.savePlayerSubtitleChoice('s|id|other', '4', embedded);
    app.subtitleChoices = app.store.loadSubtitleChoices();
    expect(app.playerSubtitleChoiceFor('s|id', '3')?['mode'], 'auto');
    expect(app.playerSubtitleChoiceFor('s|id', '2')?['mode'], 'off');
    expect(app.playerSubtitleChoiceFor('s|id|other', '5'), embedded);
  });
}
