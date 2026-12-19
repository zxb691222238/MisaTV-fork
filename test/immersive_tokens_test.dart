import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/immersive/immersive_tokens.dart';

/// 沉浸 / TV 设计令牌的自洽性：数值关系不能被改坏。
void main() {
  test('字号阶梯严格递减', () {
    const sizes = <double>[
      ImmersiveTokens.fontDisplay,
      ImmersiveTokens.fontH1,
      ImmersiveTokens.fontH2,
      ImmersiveTokens.fontH3,
      ImmersiveTokens.fontBody,
      ImmersiveTokens.fontLabel,
      ImmersiveTokens.fontCaption,
    ];
    for (var i = 1; i < sizes.length; i++) {
      expect(sizes[i], lessThan(sizes[i - 1]));
    }
  });

  test('间距阶梯递增', () {
    const spaces = <double>[
      ImmersiveTokens.space4,
      ImmersiveTokens.space8,
      ImmersiveTokens.space12,
      ImmersiveTokens.space16,
      ImmersiveTokens.space24,
      ImmersiveTokens.space32,
      ImmersiveTokens.space48,
    ];
    for (var i = 1; i < spaces.length; i++) {
      expect(spaces[i], greaterThan(spaces[i - 1]));
    }
  });

  test('焦点放大倍数：卡片 > 按钮 > 标签，且不会溢出容器', () {
    expect(ImmersiveTokens.scaleCard, greaterThan(ImmersiveTokens.scaleButton));
    expect(ImmersiveTokens.scaleButton, greaterThan(ImmersiveTokens.scaleChip));
    expect(ImmersiveTokens.scaleCard, lessThan(1.2));
    expect(ImmersiveTokens.ringWidth, greaterThan(0));
  });

  test('焦点发光跟随强调色', () {
    const accent = Color(0xFF4ADE80);
    expect(ImmersiveTokens.focusRing(accent), accent);
    expect(ImmersiveTokens.focusGlow(accent).a, closeTo(0.42, 0.01));
    final shadow = ImmersiveTokens.focusShadow(accent).single;
    expect(shadow.blurRadius, 30);
    expect(shadow.offset, const Offset(0, 12));
  });

  test('表面层级由暗到亮', () {
    expect(
      ImmersiveTokens.surface1.computeLuminance(),
      greaterThan(ImmersiveTokens.canvas.computeLuminance()),
    );
    expect(
      ImmersiveTokens.surface2.computeLuminance(),
      greaterThan(ImmersiveTokens.surface1.computeLuminance()),
    );
  });
}
