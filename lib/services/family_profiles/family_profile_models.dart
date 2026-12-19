// 04A 家庭档案与儿童权限：对外数据形状。
//
// 边界（与执行单 C1 一致）：
// - 本模块不读写 AppState、本地存储、真实密码、真实备份或网络；
// - 身份匹配只按 id，绝不按名字（允许重名，重名只能靠头像与附加标识区分）；
// - [FamilyMember] 只用于展示与提交草稿：新建时 id 为空，由宿主运行时生成；
// - isDefault 只能由宿主维护，本模块的编辑与新建不会改动它。

/// 家庭档案的展示 / 提交快照。
typedef FamilyMember = ({
  String id,
  String name,
  String avatarKey,
  bool child,
  bool isDefault,
  int maxRating,
  bool allowSearch,
  bool allowDownloads,
});

/// 内容限制：设备下限或成员个人设置，逐项取更严的一方生效。
typedef FamilyLimits = ({int maxRating, bool allowSearch, bool allowDownloads});

/// 家庭档案可发起的操作类别。
enum FamilyAction { create, edit, switchMember, exportData, importData }

/// 操作权限结论：直接允许、需要家长验证、拒绝。
enum FamilyAccess { allow, verify, deny }

/// 允许的分级区间。数值越小越严格，18 表示不限。
const int familyRatingMin = 0;
const int familyRatingMax = 18;

/// 界面可选的分级档位（与宿主可读分级一致）。
const List<int> familyRatingChoices = <int>[0, 6, 12, 16, 18];

/// 内置头像键：默认头像；宿主已有档案使用 `avatar_builtin_default`。
const String familyDefaultAvatarKey = 'avatar_builtin_default';

/// 模块内置的头像键集合；未知键在界面回退为默认头像，不改写宿主数据。
const List<String> familyProfileAvatarKeys = <String>[
  familyDefaultAvatarKey,
  'avatar_builtin_star',
  'avatar_builtin_cat',
  'avatar_builtin_leaf',
  'avatar_builtin_moon',
  'avatar_builtin_bolt',
];

/// 内容入口类别。宿主必须在这些入口使用同一套判定。
abstract final class FamilySurface {
  static const String search = 'search';
  static const String recommend = 'recommend';
  static const String history = 'history';
  static const String favorite = 'favorite';
  static const String follow = 'follow';
  static const String download = 'download';
  static const String reminder = 'reminder';
  static const String push = 'push';

  /// 全部合法取值；未知取值一律按不可见处理。
  static const List<String> all = <String>[
    search,
    recommend,
    history,
    favorite,
    follow,
    download,
    reminder,
    push,
  ];
}
