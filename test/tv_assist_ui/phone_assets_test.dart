// 06C 手机网页资产：离线、无外链、动作齐全、不缓存按键、不泄露敏感内容。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final html = File('assets/tv_assist/index.html');
  final css = File('assets/tv_assist/app.css');
  final js = File('assets/tv_assist/phone.js');

  test('手机页面资产齐全且只引用本地 CSS/JS', () {
    expect(html.existsSync(), isTrue);
    expect(css.existsSync(), isTrue);
    expect(js.existsSync(), isTrue);
    final source = html.readAsStringSync();
    expect(source, contains('width=device-width'));
    expect(source, contains('assets/app.css'));
    expect(source, contains('assets/phone.js'));
    expect(source, isNot(contains('fonts.googleapis')));
    expect(source, isNot(contains('cdn.')));
    expect(source, isNot(contains('<script src="http')));
    expect(source, isNot(contains('<link rel="stylesheet" href="http')));
  });

  test('手机页面包含约定动作与输入限制', () {
    final source = html.readAsStringSync();
    for (final id in [
      'phase-pill',
      'stage-manual',
      'short-code',
      'stage-waiting',
      'stage-connected',
      'import-url',
      'content-tools',
      'tool-live',
      'tool-epg',
      'tool-subtitle',
      'tool-push',
      'live-url',
      'epg-url',
      'subtitle-file',
      'push-url',
      'pending-banner',
      'search-input',
      'remote-card',
      'btn-playpause',
      'toast',
    ]) {
      expect(source, contains('id="$id"'), reason: 'missing $id');
    }
    for (final action in [
      'direction',
      'confirm',
      'back',
      'pause',
      'volumeUp',
      'volumeDown',
      'previousEpisode',
      'nextEpisode',
    ]) {
      expect(source, contains('data-action="$action"'), reason: action);
    }
    final script = js.readAsStringSync();
    for (final action in [
      'submitImport',
      'submitLive',
      'submitEpg',
      'submitSubtitle',
      'pushPlayback',
      'search',
    ]) {
      expect(script, contains("'$action'"), reason: action);
    }
    expect(script, contains("PROTOCOL = '2'"));
    expect(script, contains('X-Misa-Pending'));
    expect(script, contains('X-Misa-Session'));
    expect(script, contains('MAX_SUBTITLE_BYTES'));
    expect(script, contains('pendingAction'));
    expect(source, contains('maxlength="2048"'));
    expect(source, contains('maxlength="80"'));
    expect(source, contains('maxlength="120"'));
    expect(script, contains('MAX_SUBTITLE_NAME'));
    expect(source, contains('inputmode="numeric"'));
    expect(source, contains('viewport-fit=cover'));
    expect(source, contains('empty-tv-banner'));
    expect(script, contains('applyContentEmphasis'));
    expect(script, contains('__stale'));
    expect(script, contains('latestByElement'));
    expect(script, contains('pendingToken'));
    expect(script, contains('verifyCode'));
    expect(source, contains('verify-code'));
  });

  test('手机脚本不缓存按键、不重放、不写入本地存储', () {
    final source = js.readAsStringSync();
    expect(source, contains('compositionstart'));
    expect(source, contains('compositionend'));
    expect(source, contains('isComposing'));
    expect(source, contains('pointerdown'));
    expect(source, contains('AbortController'));
    expect(source, contains('requestId'));
    expect(source, contains('newRequestId'));
    expect(source, contains('preview'));
    expect(source, isNot(contains('localStorage')));
    expect(source, isNot(contains('sessionStorage')));
    expect(source, isNot(contains('indexedDB')));
    expect(source, isNot(contains('console.log')));
    expect(source, isNot(contains('eval(')));
    expect(source, isNot(contains('setTimeout(() => sendAction')));
    expect(source, contains('stopLongPress'));
    expect(source, contains('pageshow'));
    expect(source, contains('clearSessionTokens'));
    expect(source, contains('noPlayer'));
  });

  test('手机脚本不展示电视配置、历史或本地路径', () {
    final source = js.readAsStringSync();
    expect(source, isNot(contains('localPath')));
    expect(source, isNot(contains('apiKey')));
    expect(source, isNot(contains('Authorization')));
    expect(source, isNot(contains('file://')));
    expect(source, isNot(contains('C:/')));
    final markup = html.readAsStringSync();
    expect(markup, isNot(contains('apiKey')));
    expect(markup, isNot(contains('file://')));
    expect(markup, isNot(contains('C:/')));
    expect(markup, contains('不显示电视上的订阅原文'));
  });

  test('手机页不能替电视批准配对或本机确认操作', () {
    final markup = html.readAsStringSync();
    final script = js.readAsStringSync();
    expect(markup, isNot(contains('data-action="approve"')));
    expect(markup, isNot(contains('data-action="confirmPairing"')));
    expect(markup, isNot(contains('data-action="allow"')));
    expect(script, isNot(contains('/assist/approve')));
    expect(script, isNot(contains("action: 'approve'")));
    expect(script, isNot(contains('confirmPairing')));
  });

  test('手机 CSS 无外链字体/CDN，触控热区至少 48px', () {
    final source = css.readAsStringSync();
    expect(source, isNot(contains('@import')));
    expect(source, isNot(contains('url(http')));
    expect(source, isNot(contains('fonts.googleapis')));
    expect(source, contains('min-height: 48px'));
    expect(source, contains('safe-area-inset'));
    expect(source, contains('orientation: landscape'));
    expect(source, contains('touch-action: manipulation'));
  });
}
