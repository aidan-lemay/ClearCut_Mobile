import 'package:clearcut_mobile/pages/listener_page.dart';
import 'package:clearcut_mobile/pages/systems_page.dart';
import 'package:clearcut_mobile/services/account.dart';
import 'package:clearcut_mobile/services/api.dart';
import 'package:clearcut_mobile/services/favorites.dart';
import 'package:clearcut_mobile/services/alert_notifications.dart';
import 'package:clearcut_mobile/services/apns_push.dart';
import 'package:clearcut_mobile/services/firebase_push.dart';
import 'package:clearcut_mobile/services/notifications.dart';
import 'package:clearcut_mobile/services/start_page.dart';
import 'package:clearcut_mobile/services/theme_color.dart';
import 'package:clearcut_mobile/services/transcript_corrections.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:collection/collection.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'dart:io';

/* Clearcut API Paths:
Audio: https://audio.clearcutradio.app/audio/[SYSTEM NAME]/[TGID]/[FILE NAME]
URL: https://clearcutradio.app
Systems: /api/v1/systems
Talkgroups: /api/v1/talkgroups?system=[SYSTEM NAME]
Calls: /api/v1/calls?system=[SYSTEM NAME]&talkgroup=[TGID]
Stream: /api/v1/stream?system=[SYSTEM NAME]&talkgroup=[TGID]
Multiple TGs Calls: /api/v1/calls?system=[SYSTEM NAME]&talkgroup=[TGID,TGID,TGID]
Multiple TGs Stream: /api/v1/stream?system=us-ny-monroe&talkgroup=[TGID,TGID,TGID]
More Calls: https://clearcutradio.app/api/v1/calls?system=[SYSTEM NAME]&talkgroup=[TGID]&before_ts=[TIMESTAMP OF LAST CALL]
*/

final navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final PushService push =
      Platform.isIOS ? ApnsPushService() : FirebasePushService();
  push.onTap.listen((data) {
    final target = AlertTarget.fromPayload(jsonEncode(data));
    if (target != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        openAlertTarget(target);
      });
    }
  });
  await push.init();
  try {
    await initAlertNotifications(onTap: openAlertTarget);
  } catch (error) {
    print('Error setting up notifications: $error');
  }
  // Opened by tapping a notification while the app wasn't running. That call
  // is shown instead of the start page.
  final target = await launchAlertTarget().catchError((_) => null);
  runApp(MyApp(push: push, openStartPage: target == null));
  if (target != null) {
    WidgetsBinding.instance
        .addPostFrameCallback((_) => openAlertTarget(target));
  }
}

/// Opens the talkgroup a notification came from, with its call highlighted.
/// The call isn't played: that's left to the user.
void openAlertTarget(AlertTarget target) {
  navigatorKey.currentState?.push(MaterialPageRoute(
    builder: (context) => ListenerPage(
      selectedTalkgroups: [
        {'id': target.talkgroupId, 'name': target.talkgroupName}
      ],
      currentSystem: target.systemId,
      highlightCallId: target.callId,
      highlightStartTime: target.startTime,
    ),
  ));
}

class MyApp extends StatelessWidget {
  final PushService push;

  /// Whether to open the start page chosen in Settings, on top of Systems.
  final bool openStartPage;

  const MyApp(
      {super.key,
      this.push = const NoPushService(),
      this.openStartPage = true});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (context) => MyAppState(push: push),
      child: Consumer<MyAppState>(
        builder: (context, appState, _) {
          final theme = appTheme(appState.themeColor);
          return MaterialApp(
            navigatorKey: navigatorKey,
            title: 'Clearcut Mobile',
            themeMode: ThemeMode.dark,
            theme: theme,
            darkTheme: theme,
            home: PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, result) async {
                if (didPop) return;
                final context = navigatorKey.currentContext;
                if (context == null) return;
                final exit = await showDialog<bool>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text('Exit app?'),
                    content: Text('Are you sure you want to exit?'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        child: Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(true),
                        child: Text('Exit'),
                      ),
                    ],
                  ),
                );
                if (exit == true) {
                  SystemNavigator.pop();
                }
              },
              child: MySystemsPage(openStartPage: openStartPage),
            ),
          );
        },
      ),
    );
  }
}

/// How to reconcile favorites that differ between this phone and an account.
enum AccountFavoritesChoice { useAccount, useLocal, merge }

/// Account favorites saved when a sign-in found different favorites on the
/// phone. Kept until the user chooses which copy to keep.
class AccountConflict {
  final List<Map<String, dynamic>> accountFavorites;
  AccountConflict(this.accountFavorites);
}

class MyAppState extends ChangeNotifier with WidgetsBindingObserver {
  static const _accountTokenKey = 'accountToken';
  static const _accountUsernameKey = 'accountUsername';
  static const _accountFavoritesKey = 'accountFavorites';
  static const _favoritesConflictIgnoredKey =
      'favoritesConflictCardIgnored';
  static const _accountConflictResolvedKey =
      'accountConflictResolved';

  dynamic current;
  List<dynamic>? apiData;
  bool systemsFailed = false;

  /// Favorites stored on the phone (the non-account list).
  var _favoritesLocal = <Map<String, dynamic>>[];

  /// Favorites in the signed-in account. The active list while signed in.
  var _favoritesAccount = <Map<String, dynamic>>[];

  /// The active favorites: the account's while signed in, otherwise local.
  List<Map<String, dynamic>> get favorites =>
      accountSignedIn ? _favoritesAccount : _favoritesLocal;

  set favorites(List<Map<String, dynamic>> value) {
    if (accountSignedIn) {
      _favoritesAccount = value;
    } else {
      _favoritesLocal = value;
    }
  }

  /// The favorites saved on the phone before signing in.
  List<Map<String, dynamic>> get localFavorites => _favoritesLocal;

  /// Whether signing out would lose the account favorites if not kept.
  bool get accountFavoritesDifferFromLocal => !_sameFavorites(
      _copyFavorites(_favoritesAccount), _copyFavorites(_favoritesLocal));

  String? _accountToken;
  String? accountUsername;
  AccountConflict? accountConflict;
  String? accountSyncError;

  /// Whether the user hid the differing-favorites card on the Favorites page.
  bool favoritesConflictCardIgnored = false;

  /// Whether the phone/account favorites difference has already been resolved
  /// for this signed-in session. Later syncs adopt the account's copy so the
  /// old pre-login phone list doesn't keep asking.
  bool _accountConflictResolved = false;
  late final Future<void> favoritesLoaded;
  Future<void> _accountSaveChain = Future.value();
  bool _disposed = false;

  /// Systems the user added by ID because the systems list doesn't include
  /// them. Each is `{'id': ..., 'name': ...}`, where the name may be empty.
  var hiddenSystems = <Map<String, dynamic>>[];

  /// The color the app's theme is built from.
  AppThemeColor themeColor = AppThemeColor.green;

  final NotificationController notifications;

  MyAppState({PushService push = const NoPushService()})
      : notifications = NotificationController(
          push,
          showAlert: (data) => showAlert(data).catchError(
              (Object error) => print('Error showing alert: $error')),
          onRulesChanged: (rules) => syncRuleChannels(rules).catchError(
              (Object error) =>
                  print('Error updating notification categories: $error')),
        ) {
    WidgetsBinding.instance.addObserver(this);
    fetchSystems();
    favoritesLoaded = loadFavorites();
    loadHiddenSystems();
    notifications.load();
    _retryCorrections();
    _restoreAccount();
    _loadFavoritesConflictCardIgnored();
    AppThemeColor.load().then((loaded) {
      themeColor = loaded;
      notifyListeners();
    });
    startPageLoaded = StartPage.load().then((loaded) {
      startPage = loaded;
      notifyListeners();
    });
  }

  /// Sends corrections queued while offline or while the relay was busy.
  /// Runs at startup and whenever the app returns to the foreground.
  void _retryCorrections() {
    TranscriptCorrections.sendPending().catchError((Object error) {
      print('Error sending corrections: $error');
      return <String, SendOutcome>{};
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _retryCorrections();
      refreshAccountFavorites();
    }
  }

  /// Picks up favorite changes made on another device, such as a web rename,
  /// without treating them as a sign-in conflict.
  Future<void> refreshAccountFavorites() async {
    final token = _accountToken;
    if (token == null || accountConflict != null) return;
    await _accountSaveChain;
    if (_accountToken != token || _disposed) return;
    try {
      final account = await AccountClient.getFavorites(token);
      if (_accountToken != token || _disposed) return;
      if (jsonEncode(_copyFavorites(_favoritesAccount)) !=
          jsonEncode(_copyFavorites(account))) {
        _favoritesAccount = account;
        await _saveAccountFavorites();
        _notify();
      }
    } catch (_) {
      // Keep the cached account favorites while offline.
    }
  }

  Future<void> setThemeColor(AppThemeColor color) async {
    if (themeColor == color) return;
    themeColor = color;
    notifyListeners();
    await color.save();
  }

  Future<void> _loadFavoritesConflictCardIgnored() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ignored = prefs.getBool(_favoritesConflictIgnoredKey) ?? false;
      if (!_disposed && ignored != favoritesConflictCardIgnored) {
        favoritesConflictCardIgnored = ignored;
        _notify();
      }
    } catch (error) {
      print('Error loading favorites conflict setting: $error');
    }
  }

  /// Hides the differing-favorites card on the Favorites page for good. The
  /// conflict stays visible in Settings > Account until resolved.
  Future<void> ignoreFavoritesConflictCard() async {
    if (favoritesConflictCardIgnored) return;
    favoritesConflictCardIgnored = true;
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_favoritesConflictIgnoredKey, true);
    } catch (error) {
      print('Error saving favorites conflict setting: $error');
    }
  }

  /// The page the app opens on. [startPageLoaded] completes once it's been
  /// read from storage.
  StartPage startPage = StartPage.systems;
  late final Future<void> startPageLoaded;

  void setStartPage(StartPage page) {
    startPage = page;
    page.save();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    notifications.dispose();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  bool get accountSignedIn => _accountToken != null;

  /// Signs in or creates the account, then loads its favorites. Returns true
  /// if the phone and account favorites differ and need a choice.
  Future<bool> signIn(String username, String password,
      {bool create = false}) async {
    final auth = await AccountClient.signIn(username, password, create: create);
    _accountToken = auth.token;
    accountUsername = auth.user.username;
    _favoritesAccount = [];
    accountConflict = null;
    accountSyncError = null;
    _accountConflictResolved = false;
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_accountTokenKey, auth.token);
      await prefs.setString(_accountUsernameKey, auth.user.username);
      await prefs.remove(_accountConflictResolvedKey);
    } catch (error) {
      print('Error saving account session: $error');
    }
    await _syncAccount();
    return accountConflict != null;
  }

  /// Signs out. [keepAccountFavorites] copies the account's favorites to the
  /// phone; otherwise the pre-login phone favorites are shown again.
  Future<void> signOut({required bool keepAccountFavorites}) async {
    final token = _accountToken;
    if (token != null && keepAccountFavorites) {
      _favoritesLocal = _copyFavorites(_favoritesAccount);
    }
    _accountToken = null;
    accountUsername = null;
    accountConflict = null;
    accountSyncError = null;
    _accountConflictResolved = false;
    _favoritesAccount = [];
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_accountTokenKey);
      await prefs.remove(_accountUsernameKey);
      await prefs.remove(_accountFavoritesKey);
      await prefs.remove(_accountConflictResolvedKey);
      if (keepAccountFavorites) {
        await prefs.setString('favorites', jsonEncode(_favoritesLocal));
      }
    } catch (error) {
      print('Error clearing account session: $error');
    }
    if (token != null) {
      try {
        await AccountClient.signOut(token);
      } catch (_) {
        // The phone is signed out either way.
      }
    }
  }

  /// Reads the saved session and checks it with the companion on launch.
  Future<void> _restoreAccount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_accountTokenKey);
      if (token == null) return;
      await favoritesLoaded;
      if (_disposed) return;
      _accountToken = token;
      accountUsername = prefs.getString(_accountUsernameKey);
      final cached = prefs.getString(_accountFavoritesKey);
      if (cached != null) {
        try {
          _favoritesAccount = _decodeStoredFavorites(cached);
        } catch (error) {
          print('Error loading cached account favorites: $error');
        }
      }
      _notify();
      final user = await AccountClient.currentUser(token);
      if (_accountToken != token || _disposed) return;
      if (user == null) {
        // The session expired or was signed out on the web.
        _accountToken = null;
        accountUsername = null;
        _favoritesAccount = [];
        accountConflict = null;
        _accountConflictResolved = false;
        await prefs.remove(_accountTokenKey);
        await prefs.remove(_accountUsernameKey);
        await prefs.remove(_accountFavoritesKey);
        await prefs.remove(_accountConflictResolvedKey);
        _notify();
        return;
      }
      accountUsername = user.username;
      _accountConflictResolved =
          prefs.getBool(_accountConflictResolvedKey) ?? false;
      await prefs.setString(_accountUsernameKey, user.username);
      _notify();
      await _syncAccount();
    } on AccountException catch (error) {
      // Offline: keep the cached sign-in and local favorites.
      if (!_disposed && _accountToken != null) {
        accountSyncError = error.message;
        _notify();
      }
    } catch (error) {
      print('Error restoring account: $error');
    }
  }

  /// Retrying after a network error fetches the account again and compares.
  Future<void> retryAccountSync() async {
    if (!accountSignedIn) return;
    accountSyncError = null;
    _notify();
    await _syncAccount();
  }

  /// Compares local favorites with the account's and syncs when one side is
  /// empty, or waits for [resolveAccountConflict] when both differ.
  Future<void> _syncAccount() async {
    final token = _accountToken;
    if (token == null) return;
    await favoritesLoaded;
    if (_accountToken != token || _disposed) return;
    final List<Map<String, dynamic>> account;
    try {
      account = await AccountClient.getFavorites(token);
    } on AccountException catch (error) {
      if (_accountToken != token || _disposed) return;
      accountSyncError = error.message;
      _notify();
      return;
    }
    if (_accountToken != token || _disposed) return;
    final local = _copyFavorites(_favoritesLocal);
    _favoritesAccount = account;
    await _saveAccountFavorites();
    accountSyncError = null;
    if (_accountConflictResolved || _sameFavorites(local, account)) {
      accountConflict = null;
      if (!_accountConflictResolved) await _setAccountConflictResolved(true);
      _notify();
      return;
    }
    if (local.isEmpty) {
      accountConflict = null;
      await _setAccountConflictResolved(true);
      _notify();
      return;
    }
    if (account.isEmpty) {
      _favoritesAccount = local;
      accountConflict = null;
      await _setAccountConflictResolved(true);
      await _saveAccountFavorites();
      _notify();
      await _pushAccountFavorites(token, local);
      return;
    }
    accountConflict = AccountConflict(account);
    _notify();
  }

  Future<void> _setAccountConflictResolved(bool resolved) async {
    _accountConflictResolved = resolved;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (resolved) {
        await prefs.setBool(_accountConflictResolvedKey, true);
      } else {
        await prefs.remove(_accountConflictResolvedKey);
      }
    } catch (_) {
      // The in-memory flag still applies this session.
    }
  }

  Future<void> resolveAccountConflict(AccountFavoritesChoice choice) async {
    final conflict = accountConflict;
    final token = _accountToken;
    if (conflict == null || token == null) return;
    final account = _copyFavorites(conflict.accountFavorites);
    final local = _copyFavorites(_favoritesLocal);
    final List<Map<String, dynamic>> next;
    switch (choice) {
      case AccountFavoritesChoice.useAccount:
        next = account;
      case AccountFavoritesChoice.useLocal:
        next = local;
      case AccountFavoritesChoice.merge:
        next = _mergeFavorites(local, account);
    }
    favorites = next;
    accountConflict = null;
    accountSyncError = null;
    await _setAccountConflictResolved(true);
    await saveFavorites();
    _notify();
    if (choice != AccountFavoritesChoice.useAccount) {
      await _pushAccountFavorites(token, _copyFavorites(next));
    }
  }

  static List<Map<String, dynamic>> _copyFavorites(
      List<Map<String, dynamic>> source) {
    return [
      for (final favorite in source)
        {
          'systemId': favorite['systemId'],
          if (favoriteCustomName(favorite) != null)
            'name': favoriteCustomName(favorite),
          'talkgroups': [
            for (final tg in favorite['talkgroups'] as List)
              {
                'id': tg['id'],
                'name': tg['name'] is String &&
                        (tg['name'] as String).trim().isNotEmpty
                    ? (tg['name'] as String).trim()
                    : 'Talkgroup ${tg['id']}',
              }
          ],
        }
    ];
  }

  static bool _sameFavorites(List<Map<String, dynamic>> a,
      List<Map<String, dynamic>> b) {
    if (a.length != b.length) return false;
    for (var index = 0; index < a.length; index++) {
      final left = favoriteKey(
          a[index]['systemId'] as String, a[index]['talkgroups'] as List);
      final right = favoriteKey(
          b[index]['systemId'] as String, b[index]['talkgroups'] as List);
      if (left != right) return false;
    }
    return true;
  }

  static List<Map<String, dynamic>> _mergeFavorites(
      List<Map<String, dynamic>> local,
      List<Map<String, dynamic>> account) {
    final merged = <Map<String, dynamic>>[];
    final indexByKey = <String, int>{};
    for (final favorite in [...local, ...account]) {
      final key = favoriteKey(
          favorite['systemId'] as String, favorite['talkgroups'] as List);
      final existing = indexByKey[key];
      if (existing == null) {
        indexByKey[key] = merged.length;
        merged.add(favorite);
      } else if (favoriteCustomName(favorite) != null) {
        // The account list comes second, so its rename wins on a duplicate.
        final updated = Map<String, dynamic>.from(merged[existing]);
        updated['name'] = favoriteCustomName(favorite);
        merged[existing] = updated;
      }
    }
    return merged;
  }

  /// Saves a copy of the current favorites to the account, one request at a
  /// time so quick changes can't land out of order.
  void _saveFavoritesToAccount() {
    final token = _accountToken;
    if (token == null) return;
    if (accountConflict != null) {
      // Keep the pending choice's account side current if the user edits it.
      accountConflict = AccountConflict(_copyFavorites(_favoritesAccount));
      return;
    }
    final snapshot = _copyFavorites(favorites);
    _accountSaveChain =
        _accountSaveChain.then((_) => _pushAccountFavorites(token, snapshot));
  }

  Future<void> _pushAccountFavorites(
      String token, List<Map<String, dynamic>> snapshot) async {
    if (_accountToken != token) return;
    try {
      await AccountClient.putFavorites(token, snapshot);
      if (_accountToken != token || _disposed) return;
      accountSyncError = null;
    } on AccountException catch (error) {
      if (_accountToken != token || _disposed) return;
      accountSyncError = error.message;
    } catch (error) {
      if (_accountToken != token || _disposed) return;
      accountSyncError = "Couldn't save favorites to your account.";
    }
    _notify();
  }

  /// The fetched systems followed by the hidden ones. A hidden system that
  /// later appears in the fetched list is only shown once.
  List<Map<String, dynamic>> get allSystems {
    final listed = [
      for (final system in apiData ?? []) Map<String, dynamic>.from(system)
    ];
    final listedIds = listed.map((system) => system['id']).toSet();
    return [
      ...listed,
      for (final hidden in hiddenSystems)
        if (!listedIds.contains(hidden['id']))
          {
            'id': hidden['id'],
            'name': hiddenSystemName(hidden),
            'hidden': true,
          },
    ];
  }

  static String hiddenSystemName(Map<String, dynamic> system) {
    final name = (system['name'] as String? ?? '').trim();
    return name.isEmpty ? system['id'] : name;
  }

  bool isListedSystem(String id) =>
      apiData?.any((system) => system['id'] == id) ?? false;

  bool hasHiddenSystem(String id) =>
      hiddenSystems.any((system) => system['id'] == id);

  void addHiddenSystem(String id, {String name = ''}) {
    hiddenSystems.add({'id': id, 'name': name.trim()});
    saveHiddenSystems();
    notifyListeners();
  }

  void updateHiddenSystem(String oldId, String id, String name) {
    final index = hiddenSystems.indexWhere((system) => system['id'] == oldId);
    if (index < 0) return;
    hiddenSystems[index] = {'id': id, 'name': name.trim()};
    saveHiddenSystems();
    notifyListeners();
  }

  void removeHiddenSystem(String id) {
    hiddenSystems.removeWhere((system) => system['id'] == id);
    saveHiddenSystems();
    notifyListeners();
  }

  /// Adds imported hidden systems after the current ones, skipping IDs that
  /// are already there, or replaces them all. Returns how many were added.
  int importHiddenSystems(List<Map<String, dynamic>> incoming,
      {required bool replace}) {
    if (replace) hiddenSystems = [];
    var added = 0;
    for (final system in incoming) {
      if (!hasHiddenSystem(system['id'])) {
        hiddenSystems.add(system);
        added++;
      }
    }
    saveHiddenSystems();
    notifyListeners();
    return added;
  }

  /// Adds imported favorites after the current ones in the order given,
  /// skipping ones already saved, or replaces them all. Returns how many were
  /// added.
  int importFavorites(List<Map<String, dynamic>> incoming,
      {required bool replace}) {
    if (replace) favorites = [];
    var added = 0;
    for (final favorite in incoming) {
      if (!isFavorite(favorite['systemId'], favorite['talkgroups'])) {
        favorites.add(favorite);
        added++;
      }
    }
    saveFavorites();
    _saveFavoritesToAccount();
    notifyListeners();
    return added;
  }

  Future<void> saveHiddenSystems() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('hiddenSystems', jsonEncode(hiddenSystems));
    } catch (error) {
      print('Error saving hidden systems: $error');
    }
  }

  Future<void> loadHiddenSystems() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString('hiddenSystems');
      if (stored != null) {
        hiddenSystems = List<Map<String, dynamic>>.from(jsonDecode(stored));
        notifyListeners();
      }
    } catch (error) {
      print('Error loading hidden systems: $error');
    }
  }

  Future<void> fetchSystems() async {
    systemsFailed = false;
    notifyListeners();

    try {
      final response = await http
          .get(Uri.parse('https://clearcutradio.app/api/v1/systems'))
          .timeout(apiTimeout);

      if (response.statusCode == 200) {
        apiData = json.decode(response.body);
      } else {
        throw Exception('Failed to load data');
      }
    } catch (error) {
      print('Error fetching API data: $error');
      systemsFailed = true;
    }
    notifyListeners();
  }

  Future<List<dynamic>> fetchTalkgroups(String systemId) async {
    try {
      final response = await http
          .get(
            Uri.parse(
                'https://clearcutradio.app/api/v1/talkgroups?system=$systemId'),
          )
          .timeout(apiTimeout);

      if (response.statusCode == 200) {
        return json.decode(response.body);
      } else {
        throw Exception('Failed to load talkgroups');
      }
    } catch (error) {
      print('Error fetching talkgroups: $error');
      rethrow;
    }
  }

  void setCurrent(dynamic item) {
    current = item;
    notifyListeners();
  }

  // Talkgroups are compared by ID: the same talkgroup is a different Map object
  // each time it's fetched or loaded from storage, and its other fields change.
  bool _isSameFavorite(
    Map<String, dynamic> favorite,
    String systemId,
    List<dynamic> talkgroups,
  ) {
    Set<dynamic> ids(List<dynamic> list) => list.map((tg) => tg['id']).toSet();
    return favorite['systemId'] == systemId &&
        const SetEquality()
            .equals(ids(favorite['talkgroups']), ids(talkgroups));
  }

  bool isFavorite(String systemId, List<dynamic> talkgroups) {
    return favorites
        .any((favorite) => _isSameFavorite(favorite, systemId, talkgroups));
  }

  /// Gives a favorite a custom name, or clears it so the talkgroup names show.
  void renameFavorite(Map<String, dynamic> favorite, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      favorite.remove('name');
    } else {
      favorite['name'] =
          trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed;
    }
    saveFavorites();
    _saveFavoritesToAccount();
    notifyListeners();
  }

  /// Changes a favorite's custom name and talkgroup list. Returns false if
  /// the resulting group matches another favorite.
  bool updateFavorite(
    Map<String, dynamic> favorite, {
    required String name,
    required List<dynamic> talkgroups,
  }) {
    if (talkgroups.isEmpty) return false;
    final systemId = favorite['systemId'] as String;
    final duplicates = favorites.any((other) =>
        !identical(other, favorite) &&
        _isSameFavorite(other, systemId, talkgroups));
    if (duplicates) return false;
    final cleaned = [
      for (final tg in talkgroups)
        {
          'id': tg['id'],
          'name': tg['name'] is String &&
                  (tg['name'] as String).trim().isNotEmpty
              ? (tg['name'] as String).trim()
              : 'Talkgroup ${tg['id']}',
        }
    ];
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      favorite.remove('name');
    } else {
      favorite['name'] =
          trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed;
    }
    favorite['talkgroups'] = cleaned;
    saveFavorites();
    _saveFavoritesToAccount();
    notifyListeners();
    return true;
  }

  void addFavorite(String systemId, List<dynamic> talkgroups) {
    if (!isFavorite(systemId, talkgroups)) {
      favorites.add({'systemId': systemId, 'talkgroups': talkgroups});
      saveFavorites();
      _saveFavoritesToAccount();
      notifyListeners();
    } else {
      print('This favorite already exists.');
    }
  }

  void removeFavorite(String systemId, List<dynamic> talkgroups) {
    favorites.removeWhere(
        (favorite) => _isSameFavorite(favorite, systemId, talkgroups));
    saveFavorites();
    _saveFavoritesToAccount();
    notifyListeners();
  }

  /// Moves a favorite, with indexes as given by ReorderableListView: [newIndex]
  /// is counted before the item is taken out of the list.
  void moveFavorite(int oldIndex, int newIndex) {
    final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
    favorites.insert(target, favorites.removeAt(oldIndex));
    saveFavorites();
    _saveFavoritesToAccount();
    notifyListeners();
  }

  static List<Map<String, dynamic>> _decodeStoredFavorites(String text) {
    return [
      for (final item in jsonDecode(text) as List)
        Map<String, dynamic>.from(item as Map)
    ];
  }

  Future<void> _saveLocalFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('favorites', jsonEncode(_favoritesLocal));
  }

  Future<void> _saveAccountFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_accountFavoritesKey, jsonEncode(_favoritesAccount));
  }

  /// Saves the active favorites: the account cache while signed in, otherwise
  /// the phone's local favorites.
  Future<void> saveFavorites() async {
    try {
      if (accountSignedIn) {
        await _saveAccountFavorites();
      } else {
        await _saveLocalFavorites();
      }
    } catch (error) {
      print('Error saving favorites: $error');
    }
  }

  Future<void> loadFavorites() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final favoritesJson = prefs.getString('favorites');
      if (favoritesJson != null) {
        final stored = _decodeStoredFavorites(favoritesJson);

        // Earlier versions could save the same favorite more than once.
        _favoritesLocal = [];
        for (final favorite in stored) {
          if (!_favoritesLocal.any((item) => _isSameFavorite(
              item, favorite['systemId'], favorite['talkgroups']))) {
            _favoritesLocal.add(favorite);
          }
        }
        if (_favoritesLocal.length != stored.length) {
          await _saveLocalFavorites();
        }

        notifyListeners();
      }
    } catch (error) {
      print('Error loading favorites: $error');
    }
  }
}
