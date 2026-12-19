// MISA-06-01 B：配对服务测试共用工具（可控时钟、隔离 HTTP 客户端、原始 Socket）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/services/tv_assist/tv_assist_service.dart';
import 'package:kniephos/services/tv_assist/tv_assist_types.dart';

class FakeClock {
  FakeClock([DateTime? start])
    : now = start ?? DateTime(2026, 12, 18, 12, 0, 0);

  DateTime now;

  void advance(Duration duration) {
    now = now.add(duration);
  }
}

class ApiResult {
  ApiResult(this.status, this.headers, this.body);

  final int status;
  final Map<String, String> headers;
  final String body;

  Map<String, dynamic> get map {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Map<String, dynamic> get state {
    final raw = map['state'];
    return raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  }

  String get text => body;
}

/// 每个实例拥有独立连接池/会话状态，模拟两部互不共享状态的手机。
class PhoneClient {
  PhoneClient(this.port)
    : _client = HttpClient()..connectionTimeout = const Duration(seconds: 5);

  final int port;
  final HttpClient _client;

  Future<ApiResult> send(
    String method,
    String path, {
    Map<String, String> headers = const <String, String>{},
    Object? jsonBody,
    String? rawBody,
    String? contentType,
    bool followRedirects = true,
  }) async {
    final request = await _client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    request.followRedirects = followRedirects;
    headers.forEach((key, value) => request.headers.set(key, value));
    List<int>? bytes;
    if (jsonBody != null) {
      bytes = utf8.encode(jsonEncode(jsonBody));
      request.headers.contentType = ContentType(
        'application',
        'json',
        charset: 'utf-8',
      );
    } else if (rawBody != null) {
      bytes = utf8.encode(rawBody);
      if (contentType != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, contentType);
      }
    }
    if (bytes != null) {
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    final headerMap = <String, String>{};
    response.headers.forEach((name, values) {
      headerMap[name.toLowerCase()] = values.join(', ');
    });
    return ApiResult(response.statusCode, headerMap, text);
  }

  Future<ApiResult> getState({String? token, String? pending}) => send(
    'GET',
    '/assist/state',
    headers: <String, String>{
      'x-misa-session': ?token,
      'x-misa-pending': ?pending,
    },
  );

  Future<ApiResult> apply({
    required String requestId,
    String? secret,
    String? shortCode,
    String phoneLabel = 'Pixel 8',
    String protocolVersion = kTvAssistProtocolVersion,
  }) => send(
    'POST',
    '/assist/apply',
    jsonBody: <String, dynamic>{
      'protocolVersion': protocolVersion,
      'requestId': requestId,
      'secret': ?secret,
      'shortCode': ?shortCode,
      'phoneLabel': phoneLabel,
    },
  );

  Future<ApiResult> action(String token, Map<String, dynamic> body) => send(
    'POST',
    '/assist/action',
    headers: <String, String>{'x-misa-session': token},
    jsonBody: body,
  );

  Future<ApiResult> bearerAction(String token, Map<String, dynamic> body) =>
      send(
        'POST',
        '/assist/action',
        headers: <String, String>{'authorization': 'Bearer $token'},
        jsonBody: body,
      );

  void close() {
    _client.close(force: true);
  }
}

Map<String, dynamic> actionBody(
  String requestId,
  String action, {
  Map<String, dynamic>? params,
  String sessionId = '',
  String protocolVersion = kTvAssistProtocolVersion,
  int clientTimeMs = 0,
}) => <String, dynamic>{
  'protocolVersion': protocolVersion,
  'requestId': requestId,
  'sessionId': sessionId,
  'action': action,
  'params': ?params,
  'clientTimeMs': clientTimeMs,
};

TvAssistLimits looseLimits({
  int maxPairAttempts = 5,
  int maxPendingRequests = 1,
  int maxActionsPerSecond = 100000,
  int maxQueueDepth = 8,
  int maxDirectionRepeats = 15,
  Duration minDirectionRepeatInterval = const Duration(milliseconds: 45),
  Duration maxActionTimeout = const Duration(seconds: 8),
  int maxBodyBytes = 16 * 1024,
  int maxActionBodyBytes = 544 * 1024,
  int maxDedupeEntries = 200,
  Duration approvedTokenGrace = const Duration(seconds: 30),
  int ipRequestsPerTenSeconds = 100000,
  int ipFailedPairAttempts = 10,
  Duration maxHoldAge = const Duration(seconds: 6),
  Duration pendingOperationTtl = const Duration(seconds: 90),
  int maxReceiptEntries = 32,
}) => TvAssistLimits(
  maxPairAttempts: maxPairAttempts,
  maxPendingRequests: maxPendingRequests,
  maxActionsPerSecond: maxActionsPerSecond,
  maxQueueDepth: maxQueueDepth,
  maxDirectionRepeats: maxDirectionRepeats,
  minDirectionRepeatInterval: minDirectionRepeatInterval,
  maxActionTimeout: maxActionTimeout,
  maxBodyBytes: maxBodyBytes,
  maxActionBodyBytes: maxActionBodyBytes,
  maxDedupeEntries: maxDedupeEntries,
  approvedTokenGrace: approvedTokenGrace,
  ipRequestsPerTenSeconds: ipRequestsPerTenSeconds,
  ipFailedPairAttempts: ipFailedPairAttempts,
  maxHoldAge: maxHoldAge,
  pendingOperationTtl: pendingOperationTtl,
  maxReceiptEntries: maxReceiptEntries,
);

Future<TvAssistService> startAssist({
  FakeClock? clock,
  String Function()? currentMemberIdProvider,
  bool Function()? memberAllowedProvider,
  bool Function(TvAssistAction action)? allowsActionProvider,
  bool Function(TvAssistAction action)? targetAvailableProvider,
  bool Function()? localConfirmRequiredProvider,
  bool Function()? hasSubscriptionProvider,
  TvAssistLimits? limits,
  String Function(String path)? assetReader,
  String memberId = 'member-1',
  String tvName = '客厅电视',
  String hostAddress = '127.0.0.1',
  int port = 0,
}) async {
  final service = TvAssistService(
    now: clock == null ? null : () => clock.now,
    currentMemberIdProvider: currentMemberIdProvider,
    memberAllowedProvider: memberAllowedProvider,
    allowsActionProvider: allowsActionProvider,
    targetAvailableProvider: targetAvailableProvider,
    localConfirmRequiredProvider: localConfirmRequiredProvider,
    hasSubscriptionProvider: hasSubscriptionProvider,
    limits: limits ?? looseLimits(),
  );
  await service.start(
    memberId: memberId,
    tvName: tvName,
    assetReader: assetReader,
    bindAddress: InternetAddress.loopbackIPv4,
    port: port,
    hostAddress: hostAddress,
  );
  return service;
}

typedef ConnectedPhone = ({
  String token,
  String sessionId,
  String pendingToken,
  Map<String, dynamic> payload,
  String approveRequestId,
});

/// 手机提交申请并由电视批准，换回会话令牌。
Future<ConnectedPhone> pairAndApprove(
  TvAssistService service,
  PhoneClient client, {
  String phoneLabel = 'Pixel 8',
  bool viaShortCode = false,
  String requestId = 'pair-1',
}) async {
  final pairing = service.pairing;
  if (pairing == null) fail('启动后应有配对入口');
  final applied = await client.apply(
    requestId: requestId,
    secret: viaShortCode ? null : pairing.secret,
    shortCode: viaShortCode ? pairing.shortCode : null,
    phoneLabel: phoneLabel,
  );
  expect(applied.status, 200);
  expect(applied.map['ok'], isTrue, reason: applied.body);
  final payload = Map<String, dynamic>.from(
    applied.map['payload'] as Map? ?? const <String, dynamic>{},
  );
  final pendingToken = payload['pendingToken'] as String;
  final pending = await service.pendingRequests();
  expect(pending, hasLength(1));
  final approveId = pending.first.requestId;
  final approved = await service.approve(approveId);
  expect(approved.phase, TvAssistPhase.connected);
  final polled = await client.getState(pending: pendingToken);
  expect(polled.status, 200);
  expect(polled.map['ok'], isTrue, reason: polled.body);
  final token = polled.map['sessionToken'] as String?;
  expect(token, isNotNull);
  expect(token!.isNotEmpty, isTrue);
  return (
    token: token,
    sessionId: pairing.sessionId,
    pendingToken: pendingToken,
    payload: payload,
    approveRequestId: approveId,
  );
}

Future<String> rawHttp(int port, String request) async {
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    port,
    timeout: const Duration(seconds: 5),
  );
  final chunks = <int>[];
  final done = Completer<void>();
  socket.listen(
    chunks.addAll,
    onDone: () {
      if (!done.isCompleted) done.complete();
    },
    onError: (_) {
      if (!done.isCompleted) done.complete();
    },
  );
  socket.write(request);
  await socket.flush();
  await done.future.timeout(
    const Duration(seconds: 5),
    onTimeout: () {
      socket.destroy();
    },
  );
  socket.destroy();
  return utf8.decode(chunks, allowMalformed: true);
}

int rawStatus(String raw) {
  final match = RegExp(r'^HTTP/1\.\d (\d{3})').firstMatch(raw);
  return match == null ? -1 : int.parse(match.group(1)!);
}

String rawBody(String raw) {
  final index = raw.indexOf('\r\n\r\n');
  return index < 0 ? '' : raw.substring(index + 4);
}

void addServiceTearDown(
  TvAssistService service,
  Iterable<PhoneClient> clients,
) {
  addTearDown(() async {
    for (final client in clients) {
      client.close();
    }
    await service.dispose();
  });
}
