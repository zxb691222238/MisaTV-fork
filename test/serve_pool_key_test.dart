import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/jar_spider/serve_pool_key.dart';

void main() {
  group('serve pool key profiles', () {
    const jarKey = 'jar-md5';

    test('separates AList pools while preserving jar ownership', () {
      final plain = servePoolKeyForJar(
        jarKey: jarKey,
        alistLoginProfile: false,
        suffix: '|play-123',
      );
      final alist = servePoolKeyForJar(
        jarKey: jarKey,
        alistLoginProfile: true,
        suffix: '|play-123',
      );

      expect(plain, 'jar-md5|play-123');
      expect(alist, 'jar-md5|alist-login|play-123');
      expect(alist.split('|').first, jarKey);
    });

    test('warm lookup profiles cannot cross between plain and AList pools', () {
      final plain = servePoolKeyForJar(
        jarKey: jarKey,
        alistLoginProfile: false,
        suffix: '|play-123',
      );
      final alist = servePoolKeyForJar(
        jarKey: jarKey,
        alistLoginProfile: true,
        suffix: '|play-123',
      );

      expect(
        servePoolKeyMatchesJarProfile(
          poolKey: plain,
          jarKey: jarKey,
          alistLoginProfile: false,
        ),
        isTrue,
      );
      expect(
        servePoolKeyMatchesJarProfile(
          poolKey: plain,
          jarKey: jarKey,
          alistLoginProfile: true,
        ),
        isFalse,
      );
      expect(
        servePoolKeyMatchesJarProfile(
          poolKey: alist,
          jarKey: jarKey,
          alistLoginProfile: true,
        ),
        isTrue,
      );
      expect(
        servePoolKeyMatchesJarProfile(
          poolKey: alist,
          jarKey: jarKey,
          alistLoginProfile: false,
        ),
        isFalse,
      );
    });

    test('warm lookup requires the exact jar key', () {
      expect(
        servePoolKeyMatchesJarProfile(
          poolKey: 'jar-md5-extra|alist-login',
          jarKey: jarKey,
          alistLoginProfile: true,
        ),
        isFalse,
      );
    });
  });
}
