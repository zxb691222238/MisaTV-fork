// 04A 测试共用夹具与宿主包装。不是测试套件（文件名不以 _test 结尾）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

FamilyMember familyMember({
  String id = 'a',
  String name = '爸爸',
  String? avatarKey,
  bool child = false,
  bool isDefault = false,
  int maxRating = 18,
  bool allowSearch = true,
  bool allowDownloads = true,
}) => (
  id: id,
  name: name,
  avatarKey: avatarKey ?? familyDefaultAvatarKey,
  child: child,
  isDefault: isDefault,
  maxRating: maxRating,
  allowSearch: allowSearch,
  allowDownloads: allowDownloads,
);

FamilyLimits familyLimits({
  int maxRating = 18,
  bool allowSearch = true,
  bool allowDownloads = true,
}) => (
  maxRating: maxRating,
  allowSearch: allowSearch,
  allowDownloads: allowDownloads,
);

class RequestRecorder {
  RequestRecorder({this.defaultResult = true});

  bool defaultResult;
  final List<({FamilyAction action, FamilyMember target})> calls =
      <({FamilyAction action, FamilyMember target})>[];
  Future<bool> Function(FamilyAction action, FamilyMember target)? handler;

  Future<bool> onRequest(FamilyAction action, FamilyMember target) {
    calls.add((action: action, target: target));
    final custom = handler;
    if (custom != null) return custom(action, target);
    return Future<bool>.value(defaultResult);
  }

  List<FamilyAction> get actions =>
      calls.map((call) => call.action).toList(growable: false);
}

void useScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

ThemeData familyTestTheme({Brightness brightness = Brightness.light}) {
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorSchemeSeed: const Color(0xFF2F6B4F),
  );
}

Widget familyHost(Widget child, {Brightness brightness = Brightness.light}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: familyTestTheme(brightness: brightness),
    home: Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(child: child),
        ),
      ),
    ),
  );
}
