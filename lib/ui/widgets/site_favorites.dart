import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../models/site_config.dart';

class SiteFavoriteButton extends StatelessWidget {
  const SiteFavoriteButton({super.key, required this.site});
  final SourceBean site;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final profile = app.activeProfileId;
    final saved = app.isFavoriteSite(site.key);
    return IconButton(
      tooltip: saved ? '取消收藏站点' : '收藏站点',
      visualDensity: VisualDensity.compact,
      icon: Icon(
        saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      ),
      color: saved ? Theme.of(context).colorScheme.primary : null,
      onPressed: profile == null
          ? null
          : () => app.toggleFavoriteSite(profile, site.key),
    );
  }
}

Future<bool> showSiteFavorites(BuildContext context) async {
  final app = AppScope.of(context);
  final items = app.favoriteSites().toList();
  final selected = await showModalBottomSheet<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('站点收藏夹')),
            if (items.isEmpty) const ListTile(title: Text('点击站点旁的爱心即可收藏')),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: items.length,
                itemBuilder: (_, index) {
                  final item = items[index];
                  final site = item.site;
                  final id = item.profile.id;
                  return ListTile(
                    title: Text(site.displayName),
                    subtitle: Text(item.profile.name),
                    trailing: IconButton(
                      tooltip: '取消收藏站点',
                      icon: const Icon(Icons.favorite_rounded),
                      onPressed: () {
                        update(() => items.remove(item));
                        app.toggleFavoriteSite(id, site.key);
                      },
                    ),
                    onTap: !app.isSiteUsable(site)
                        ? null
                        : () async {
                            if (id != app.activeProfileId) {
                              await app.activateProfile(id);
                            }
                            if (app.activeProfileId != id ||
                                !(app.config?.sites.any(
                                      (s) => s.key == site.key,
                                    ) ??
                                    false)) {
                              return;
                            }
                            await app.setActiveSite(site.key);
                            if (ctx.mounted) Navigator.pop(ctx, true);
                          },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
  return selected ?? false;
}
