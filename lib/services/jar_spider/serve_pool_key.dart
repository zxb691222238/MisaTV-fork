const _alistLoginPoolSegment = 'alist-login';

String servePoolKeyForJar({
  required String jarKey,
  required bool alistLoginProfile,
  String? suffix,
}) {
  final profile = alistLoginProfile ? '|$_alistLoginPoolSegment' : '';
  return '$jarKey$profile${suffix ?? ''}';
}

bool servePoolKeyMatchesJarProfile({
  required String poolKey,
  required String jarKey,
  required bool alistLoginProfile,
}) {
  if (!poolKey.startsWith('$jarKey|')) return false;
  final firstSegment = poolKey.substring(jarKey.length + 1).split('|').first;
  return (firstSegment == _alistLoginPoolSegment) == alistLoginProfile;
}
