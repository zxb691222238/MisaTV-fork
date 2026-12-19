// 04A 界面共用：内置头像展示（不读取网络图片，不写宿主资源）。
import 'package:flutter/material.dart';

import '../../../services/family_profiles/family_profile_models.dart';

/// 稳定哈希：同一头像键在任意运行中落到同一配色，避免每次启动换色。
int _stableHash(String value) {
  var hash = 0;
  for (final unit in value.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return hash;
}

const List<List<Color>> _avatarPalettes = <List<Color>>[
  <Color>[Color(0xFF3D6B9E), Color(0xFF22405F)],
  <Color>[Color(0xFF8A5A3B), Color(0xFF5A3521)],
  <Color>[Color(0xFF4D7A57), Color(0xFF2C4A34)],
  <Color>[Color(0xFF7A4A78), Color(0xFF4B2A49)],
  <Color>[Color(0xFF8A6A2F), Color(0xFF57431B)],
  <Color>[Color(0xFF3F6F7A), Color(0xFF234249)],
];

IconData _avatarIcon(String key, bool child) {
  switch (key) {
    case 'avatar_builtin_star':
      return Icons.star_rounded;
    case 'avatar_builtin_cat':
      return Icons.pets_rounded;
    case 'avatar_builtin_leaf':
      return Icons.eco_rounded;
    case 'avatar_builtin_moon':
      return Icons.nightlight_round;
    case 'avatar_builtin_bolt':
      return Icons.bolt_rounded;
    case familyDefaultAvatarKey:
      return Icons.person_rounded;
    default:
      return child ? Icons.child_care_rounded : Icons.person_rounded;
  }
}

/// 圆形内置头像。儿童档案右下角带锁标识，重名档案靠头像继续区分。
class FamilyAvatarView extends StatelessWidget {
  const FamilyAvatarView({
    super.key,
    required this.avatarKey,
    required this.child,
    this.size = 44,
  });

  final String avatarKey;
  final bool child;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette =
        _avatarPalettes[_stableHash(avatarKey) % _avatarPalettes.length];
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: palette,
              ),
            ),
            child: Icon(
              _avatarIcon(avatarKey, child),
              size: size * 0.52,
              color: Colors.white,
            ),
          ),
          if (child)
            Positioned(
              right: -1,
              bottom: -1,
              child: Container(
                width: size * 0.38,
                height: size * 0.38,
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.lock_rounded,
                  size: size * 0.22,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
