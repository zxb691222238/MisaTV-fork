// MISA-05-02 A1：统一播放入口的成员/订阅/媒体范围权限。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/playback/persistent_playback.dart';

PersistentPlaybackRequest _request({
  String memberId = 'viewer-a',
  String scopeKind = 'subscription',
  String subscriptionId = 'sub1',
  String mediaScopeId = '',
  String workId = 'site|show',
  String episodeToken = 'S-E17',
  String resourceRef = 'record-1',
}) => PersistentPlaybackRequest(
  requestId: 'r1',
  memberId: memberId,
  scopeKind: scopeKind,
  subscriptionId: subscriptionId,
  mediaScopeId: mediaScopeId,
  workId: workId,
  episodeToken: episodeToken,
  sourceKind: PersistentPlaybackSource.download,
  resourceRef: resourceRef,
);

bool _allows(
  PersistentPlaybackRequest request, {
  String activeProfileId = 'sub1',
  bool Function(String, String, String, String)? allowsScope,
}) => allowsPersistentPlayback(
  request,
  activeMemberId: 'viewer-a',
  activeProfileId: activeProfileId,
  allowsVod: (VodItem item) => item.sourceKey == 'site' && item.id == 'show',
  allowsScope: allowsScope,
);

void main() {
  test('成员与订阅范围锁定', () {
    expect(_allows(_request()), isTrue);
    expect(_allows(_request(memberId: 'viewer-b')), isFalse);
    expect(
      _allows(_request(subscriptionId: 'sub2'), activeProfileId: 'sub1'),
      isFalse,
    );
    expect(
      _allows(_request(subscriptionId: 'default'), activeProfileId: 'sub1'),
      isTrue,
    );
  });

  test('伪造作品/集/资源引用被拒绝', () {
    expect(_allows(_request(workId: 'site')), isFalse);
    expect(_allows(_request(workId: 'other|show')), isFalse);
    expect(_allows(_request(episodeToken: 'IDX3')), isFalse);
    expect(_allows(_request(resourceRef: '')), isFalse);
  });

  test('媒体库/服务器要求范围前缀和宿主授权', () {
    expect(
      _allows(
        _request(
          scopeKind: 'mediaLibrary',
          subscriptionId: '',
          mediaScopeId: 'lib1',
          workId: 'library:lib1:work',
        ),
      ),
      isTrue,
    );
    expect(
      _allows(
        _request(
          scopeKind: 'mediaLibrary',
          subscriptionId: '',
          mediaScopeId: 'lib1',
          workId: 'library:lib2:work',
        ),
      ),
      isFalse,
    );
    expect(
      _allows(
        _request(
          scopeKind: 'mediaServer',
          subscriptionId: '',
          mediaScopeId: 'srv1',
          workId: 'server:srv1:item',
        ),
        allowsScope: (kind, scope, work, ref) => false,
      ),
      isFalse,
    );
    expect(
      _allows(
        _request(
          scopeKind: 'mediaServer',
          subscriptionId: '',
          mediaScopeId: 'srv1',
          workId: 'server:srv1:item',
        ),
        allowsScope: (kind, scope, work, ref) => true,
      ),
      isTrue,
    );
  });
}
