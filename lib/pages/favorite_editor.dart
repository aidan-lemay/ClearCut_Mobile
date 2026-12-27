import 'package:clearcut_mobile/main.dart';
import 'package:clearcut_mobile/services/favorites.dart';
import 'package:flutter/material.dart';

/// Opens the editor for a favorite's custom name and talkgroup list.
Future<bool> showFavoriteEditor(
  BuildContext context,
  MyAppState appState,
  Map<String, dynamic> favorite,
) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (context) => _FavoriteEditorDialog(
      appState: appState,
      favorite: favorite,
    ),
  );
  return saved == true;
}

class _FavoriteEditorDialog extends StatefulWidget {
  final MyAppState appState;
  final Map<String, dynamic> favorite;

  const _FavoriteEditorDialog({
    required this.appState,
    required this.favorite,
  });

  @override
  State<_FavoriteEditorDialog> createState() => _FavoriteEditorDialogState();
}

class _FavoriteEditorDialogState extends State<_FavoriteEditorDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _searchController;
  final _selected = <int, Map<String, dynamic>>{};

  List<Map<String, dynamic>> _talkgroups = [];
  bool _loading = true;
  String? _loadError;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _nameController =
        TextEditingController(text: favoriteCustomName(widget.favorite) ?? '');
    _searchController = TextEditingController();
    for (final tg in widget.favorite['talkgroups'] as List) {
      if (tg is Map) {
        final id = tg['id'];
        if (id is int) {
          _selected[id] = {
            'id': id,
            'name': tg['name'] is String && (tg['name'] as String).trim().isNotEmpty
                ? (tg['name'] as String).trim()
                : 'Talkgroup $id',
          };
        }
      }
    }
    _load();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final loaded = await widget.appState
          .fetchTalkgroups(widget.favorite['systemId'] as String);
      if (!mounted) return;
      final list = <Map<String, dynamic>>[];
      for (final tg in loaded) {
        if (tg is Map && tg['id'] is int) {
          final id = tg['id'] as int;
          list.add({
            'id': id,
            'name': tg['name'] is String && (tg['name'] as String).trim().isNotEmpty
                ? (tg['name'] as String).trim()
                : 'Talkgroup $id',
            if (tg['description'] is String) 'description': tg['description'],
          });
        }
      }
      setState(() {
        _talkgroups = list;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = "Couldn't load talkgroups.";
      });
    }
  }

  List<Map<String, dynamic>> _availableTalkgroups() {
    final known = {for (final tg in _talkgroups) tg['id'] as int};
    return [
      ..._talkgroups,
      for (final tg in _selected.values)
        if (!known.contains(tg['id'])) tg,
    ];
  }

  void _save() {
    if (_selected.isEmpty) {
      setState(() => _error = 'Choose at least one talkgroup.');
      return;
    }
    final ok = widget.appState.updateFavorite(
      widget.favorite,
      name: _nameController.text,
      talkgroups: _selected.values.toList(),
    );
    if (!ok) {
      setState(() => _error = 'A favorite with those talkgroups already exists.');
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchController.text.trim().toLowerCase();
    final available = _availableTalkgroups();
    final filtered = available.where((tg) {
      if (query.isEmpty) return true;
      final name = (tg['name'] as String? ?? '').toLowerCase();
      final description = (tg['description'] as String? ?? '').toLowerCase();
      return name.contains(query) ||
          description.contains(query) ||
          tg['id'].toString().contains(query);
    }).toList();

    return AlertDialog(
      title: Text('Edit Favorite'),
      content: SizedBox(
        width: double.maxFinite,
        height: MediaQuery.of(context).size.height * 0.58,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              key: Key('favorite-name-input'),
              controller: _nameController,
              maxLength: 200,
              decoration: InputDecoration(
                labelText: 'Favorite name',
                helperText: 'Leave blank to show the talkgroup names.',
              ),
              onChanged: (_) {
                if (_error.isNotEmpty) setState(() => _error = '');
              },
            ),
            TextField(
              key: Key('favorite-talkgroup-search'),
              controller: _searchController,
              decoration: InputDecoration(
                labelText: 'Search talkgroups',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
            SizedBox(height: 8),
            Text('${_selected.length} chosen'),
            if (_loadError != null) ...[
              SizedBox(height: 4),
              Row(
                children: [
                  Expanded(child: Text(_loadError!)),
                  TextButton(onPressed: _load, child: Text('Retry')),
                ],
              ),
            ],
            if (_error.isNotEmpty) ...[
              SizedBox(height: 4),
              Text(_error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? Center(child: CircularProgressIndicator())
                  : filtered.isEmpty
                      ? Center(child: Text('No talkgroups match that search.'))
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final tg = filtered[index];
                            final id = tg['id'] as int;
                            final checked = _selected.containsKey(id);
                            final description =
                                (tg['description'] as String? ?? '').trim();
                            return CheckboxListTile(
                              key: ValueKey('favorite-tg-$id'),
                              value: checked,
                              dense: true,
                              title: Text(tg['name'] as String),
                              subtitle: Text(
                                'ID $id${description.isEmpty ? '' : ' · $description'}',
                              ),
                              onChanged: (value) {
                                setState(() {
                                  if (value == true) {
                                    _selected[id] = {
                                      'id': id,
                                      'name': tg['name'],
                                    };
                                  } else {
                                    _selected.remove(id);
                                  }
                                  if (_error.isNotEmpty) _error = '';
                                });
                              },
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('Cancel'),
        ),
        TextButton(
          key: Key('favorite-name-save'),
          onPressed: _save,
          child: Text('Save'),
        ),
      ],
    );
  }
}
