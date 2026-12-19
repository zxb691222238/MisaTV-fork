import 'package:material_ui/material_ui.dart';

import '../../models/vod.dart';
import 'poster_image.dart';
import 'hover_marquee_text.dart';
import 'secondary_long_press.dart';

class PosterCard extends StatefulWidget {
  const PosterCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.onSecondaryLongPress,
    this.onShowSources,
    this.showSource = false,
    this.heroTag,
    this.badge = '',
  });

  final VodItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 鼠标右键按住一段时间（默认 600ms）触发；用于全源聚合搜索。
  final VoidCallback? onSecondaryLongPress;

  /// 点「另有 N 个源」时展开同名跨源候选；null = 只显示文字。
  final VoidCallback? onShowSources;
  final bool showSource;
  final String? heroTag;

  /// 右上角提醒徽标（如收藏有更新）；空 = 不显示。
  final String badge;

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  /// 悬停状态单独走 ValueNotifier，不再 setState 重建整张卡。
  ///
  /// 封面图片放在 [ValueListenableBuilder] 的 child 里缓存：鼠标移入 / 移出
  /// 只重建缩放、蒙层和标题，图片子树原样复用。直接在悬停时 setState 会
  /// 让 `Image.network` 重新参与一次构建，搜索结果这种多来源、慢图场景下
  /// 很容易表现为「鼠标一移上去封面就变空白」。
  final ValueNotifier<bool> _hover = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final poster = ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PosterImage(
            name: item.name,
            year: item.year,
            sources: [(item.cleanPic, item.picHeaders)],
            placeholder: _Placeholder(name: item.name),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Color(0x99000000)],
                stops: [0.55, 1],
              ),
            ),
          ),
          if (item.year.isNotEmpty)
            Positioned(left: 8, top: 8, child: _Badge(text: item.year)),
          if (item.remarks.isNotEmpty)
            Positioned(
              left: 9,
              right: 9,
              bottom: 9,
              child: Text(
                item.remarks,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  shadows: [Shadow(blurRadius: 6, color: Colors.black54)],
                ),
              ),
            ),
          if (widget.badge.isNotEmpty)
            Positioned(
              right: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  widget.badge,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: theme.colorScheme.onPrimary,
                  ),
                ),
              ),
            )
          else if (widget.showSource && item.sourceName.isNotEmpty)
            Positioned(
              right: 8,
              top: 8,
              child: _Badge(text: item.sourceName, light: true),
            ),
        ],
      ),
    );

    final card = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _hover.value = true,
      onExit: (_) => _hover.value = false,
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: ValueListenableBuilder<bool>(
          valueListenable: _hover,
          // 封面子树只随卡片本身（条目 / 主题）重建，悬停只重建下面的
          // 缩放、蒙层与标题。
          child: poster,
          builder: (context, hover, posterChild) {
            final posterArea = ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  posterChild!,
                  if (hover)
                    Positioned.fill(
                      child: Container(
                        color: Colors.black.withValues(alpha: 0.18),
                        child: const Center(
                          child: CircleAvatar(
                            radius: 22,
                            backgroundColor: Colors.white24,
                            child: Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 30,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
            return AnimatedScale(
              scale: hover ? 1.025 : 1,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: widget.heroTag == null
                        ? posterArea
                        : Hero(tag: widget.heroTag!, child: posterArea),
                  ),
                  const SizedBox(height: 8),
                  HoverMarqueeText(
                    item.name,
                    maxLines: 1,
                    externalHover: hover,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  if (item.sameFromOtherSources > 0)
                    _SourceCountLabel(
                      count: item.sameFromOtherSources,
                      onTap: widget.onShowSources,
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );

    // 网格中不再逐卡片播放入场动画：一屏几十个隐式动画会同时驱动重绘。
    final withSecondary =
        (widget.onLongPress != null || widget.onSecondaryLongPress != null)
        ? SecondaryLongPressDetector(
            onLongPress: widget.onSecondaryLongPress,
            // 短按右键保持原有行为（收藏菜单等）；长按右键则改为聚合搜索。
            onTap: widget.onLongPress,
            child: card,
          )
        : card;
    return RepaintBoundary(child: withSecondary);
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.32),
            accent.withValues(alpha: 0.12),
            theme.colorScheme.secondary.withValues(alpha: 0.2),
          ],
        ),
      ),
      child: Center(
        child: Text(
          name.isEmpty ? '?' : name.characters.first,
          style: TextStyle(
            fontSize: 34,
            fontWeight: FontWeight.w800,
            color: Colors.white.withValues(alpha: 0.75),
          ),
        ),
      ),
    );
  }
}

class _SourceCountLabel extends StatelessWidget {
  const _SourceCountLabel({required this.count, this.onTap});

  final int count;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.layers_rounded, size: 12, color: theme.colorScheme.primary),
        const SizedBox(width: 4),
        Text(
          '另有 $count 个源',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
      ],
    );
    // 没有回调时不能包 GestureDetector：opaque 命中区域会吞掉整张卡片的点击。
    if (onTap == null) return row;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: MouseRegion(cursor: SystemMouseCursors.click, child: row),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, this.light = false});
  final String text;
  final bool light;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: light
            ? Colors.white.withValues(alpha: 0.86)
            : Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: light ? Colors.black87 : Colors.white,
        ),
      ),
    );
  }
}
