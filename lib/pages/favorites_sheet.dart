import 'package:flutter/material.dart';

/// Picks a saved favorite, showing its talkgroups and system.
///
/// The caller decides what to do with the chosen favorite. Returns null if the
/// sheet is dismissed.
Future<Map<String, dynamic>?> showFavoritesSheet(
  BuildContext context, {
  required List<Map<String, dynamic>> favorites,
  required Map<String, String> systemNames,
}) {
  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text('Favorites',
                style: Theme.of(context).textTheme.titleMedium),
          ),
          if (favorites.isEmpty)
            const ListTile(
              leading: Icon(Icons.favorite_border),
              title: Text('No favorites yet.'),
              subtitle: Text('Add one from a call stream.'),
            ),
          for (final favorite in favorites)
            ListTile(
              leading: Icon(Icons.favorite),
              title: Text(
                  favorite['talkgroups'].map((tg) => tg['name']).join(', ')),
              subtitle: Text(
                  '${systemNames[favorite['systemId']] ?? favorite['systemId']}'),
              onTap: () => Navigator.of(context).pop(favorite),
            ),
        ],
      ),
    ),
  );
}
