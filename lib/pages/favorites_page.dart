import 'package:clearcut_mobile/main.dart';
import 'package:clearcut_mobile/pages/account_section.dart';
import 'package:clearcut_mobile/pages/favorite_editor.dart';
import 'package:clearcut_mobile/pages/listener_page.dart';
import 'package:clearcut_mobile/services/favorites.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// The app bar's favorites shortcut, shown on every page.
class FavoritesToggleButton extends StatelessWidget {
  final bool isShowingFavorites;
  final VoidCallback onPressed;

  FavoritesToggleButton({
    required this.isShowingFavorites,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(isShowingFavorites ? Icons.favorite : Icons.favorite_border),
      tooltip: 'Favorites',
      onPressed: onPressed,
    );
  }
}

class FavoritesPage extends StatelessWidget {
  /// Whether opening a favorite replaces the current page instead of going on
  /// top of it.
  final bool replacePageOnOpen;

  FavoritesPage({this.replacePageOnOpen = false});

  Future<void> _editFavorite(BuildContext context,
      Map<String, dynamic> favorite, MyAppState appState) async {
    final saved = await showFavoriteEditor(context, appState, favorite);
    if (saved && context.mounted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text('Favorite updated.')));
    }
  }

  void _open(BuildContext context, Map<String, dynamic> favorite) {
    final route = MaterialPageRoute(
      builder: (context) => ListenerPage(
        selectedTalkgroups: favorite['talkgroups'],
        currentSystem: favorite['systemId'],
      ),
    );
    if (replacePageOnOpen) {
      Navigator.pushReplacement(context, route);
    } else {
      Navigator.push(context, route);
    }
  }

  @override
  Widget build(BuildContext context) {
    var appState = context.watch<MyAppState>();

    // Favorites from different systems can share talkgroup names.
    final systemNames = {
      for (final system in appState.allSystems) system['id']: system['name']
    };

    return Column(
      children: [
        if (appState.accountSignedIn &&
            appState.accountConflict != null &&
            !appState.favoritesConflictCardIgnored)
          AccountSection(card: true),
        Expanded(
          child: appState.favorites.isEmpty
              ? Center(
                  child: Text('No favorites yet.'),
                )
              : ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: appState.favorites.length,
                  // ignore: deprecated_member_use
                  onReorder:
                      appState.moveFavorite, // Works on older Flutter too
                  itemBuilder: (context, index) {
                    final favorite = appState.favorites[index];
                    final customName = favoriteCustomName(favorite);
                    final talkgroupNames = favoriteTalkgroupNames(favorite);
                    final talkgroupIds =
                        favorite['talkgroups'].map((tg) => tg['id']);
                    final systemName =
                        systemNames[favorite['systemId']] ??
                            favorite['systemId'];

                    return ListTile(
                      key: ValueKey(
                          '${favorite['systemId']}:${talkgroupIds.join(',')}'),
                      leading: ReorderableDragStartListener(
                        index: index,
                        child: Icon(Icons.drag_handle),
                      ),
                      title: Text(favoriteDisplayName(favorite)),
                      subtitle: Text(customName == null
                          ? systemName
                          : '$systemName · $talkgroupNames'),
                      onLongPress: () =>
                          _editFavorite(context, favorite, appState),
                      onTap: () => _open(context, favorite),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Edit favorite',
                            icon: Icon(Icons.edit),
                            onPressed: () =>
                                _editFavorite(context, favorite, appState),
                          ),
                          IconButton(
                          tooltip: 'Remove favorite',
                          onPressed: () async {
                            bool? confirmDelete = await showDialog(
                              context: context,
                              builder: (BuildContext context) {
                                return AlertDialog(
                                  title: Text("Confirm Deletion"),
                                  content: Text(
                                      "Are you sure you want to remove this favorite?"),
                                  actions: [
                                    TextButton(
                                      onPressed: () {
                                        Navigator.of(context)
                                            .pop(false); // Cancel deletion
                                      },
                                      child: Text("Cancel"),
                                    ),
                                    TextButton(
                                      onPressed: () {
                                        Navigator.of(context)
                                            .pop(true); // Confirm deletion
                                      },
                                      child: Text("Delete"),
                                    ),
                                  ],
                                );
                              },
                            );

                            if (confirmDelete == true) {
                              appState.removeFavorite(favorite['systemId'],
                                  favorite['talkgroups']);
                            }
                          },
                          icon: Icon(Icons.delete)),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
