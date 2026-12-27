import 'package:clearcut_mobile/main.dart';
import 'package:clearcut_mobile/services/account.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Account status and sign-in controls, shown in Settings and above the
/// favorites list.
class AccountSection extends StatelessWidget {
  /// Wrap in a card when shown above the favorites list.
  final bool card;

  const AccountSection({super.key, this.card = false});

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<MyAppState>();
    final theme = Theme.of(context);
    final signedIn = appState.accountSignedIn;
    final conflict = appState.accountConflict;
    final username = appState.accountUsername;
    final error = appState.accountSyncError;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: Icon(signedIn
              ? Icons.account_circle
              : Icons.account_circle_outlined),
          title: Text(signedIn ? '@${username ?? 'Account'}' : 'Account'),
          subtitle: Text(
            conflict != null
                ? 'Favorites on this phone and your account are different.'
                : signedIn
                    ? 'Favorites sync with your Clearcut Web account.'
                    : 'Sign in to sync favorites with Clearcut Web. Favorites '
                        'stay on this phone without an account.',
          ),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(error,
                      style: TextStyle(color: theme.colorScheme.error)),
                ),
                TextButton(
                  onPressed: () =>
                      context.read<MyAppState>().retryAccountSync(),
                  child: Text('Retry'),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: signedIn
                ? [
                    if (conflict != null)
                      FilledButton(
                        key: Key('account-resolve'),
                        onPressed: () =>
                            showResolveFavoritesDialog(context, appState),
                        child: Text('Resolve favorites'),
                      ),
                    if (card && conflict != null)
                      TextButton(
                        key: Key('account-ignore'),
                        onPressed: () => context
                            .read<MyAppState>()
                            .ignoreFavoritesConflictCard(),
                        child: Text('Ignore'),
                      ),
                    if (!card)
                      TextButton(
                        key: Key('account-sign-out'),
                        onPressed: () => _signOut(context),
                        child: Text('Sign out'),
                      ),
                  ]
                : [
                    FilledButton(
                      key: Key('account-sign-in'),
                      onPressed: () => openSignInFlow(context),
                      child: Text('Sign in'),
                    ),
                    OutlinedButton(
                      key: Key('account-create'),
                      onPressed: () => openSignInFlow(context, create: true),
                      child: Text('Create account'),
                    ),
                  ],
          ),
        ),
      ],
    );

    if (!card) return content;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Card(child: content),
    );
  }

  static Future<void> _signOut(BuildContext context) async {
    final appState = context.read<MyAppState>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    var keepAccountFavorites = false;
    if (appState.accountFavoritesDifferFromLocal) {
      final username = appState.accountUsername ?? 'your account';
      final localCount = appState.localFavorites.length;
      final accountCount = appState.favorites.length;
      final choice = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Sign out?'),
          content: Text(
            'This phone has ${_count(localCount)} from before you signed in '
            'and @$username has ${_count(accountCount)}. Choose which to keep '
            'on this phone after signing out.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('Cancel'),
            ),
            TextButton(
              key: Key('signout-revert'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text('Use phone favorites'),
            ),
            FilledButton(
              key: Key('signout-keep'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text('Keep account favorites'),
            ),
          ],
        ),
      );
      if (choice == null) return;
      keepAccountFavorites = choice;
    }
    await appState.signOut(keepAccountFavorites: keepAccountFavorites);
    messenger?.showSnackBar(SnackBar(content: Text('Signed out.')));
  }
}

/// Opens the sign-in or create-account form, then the favorites conflict
/// prompt if the account and phone copies differ.
Future<void> openSignInFlow(BuildContext context, {bool create = false}) async {
  final appState = context.read<MyAppState>();
  final conflicted = await showDialog<bool>(
    context: context,
    builder: (_) => _AccountAuthDialog(create: create),
  );
  if (conflicted == null || !context.mounted) return;
  if (conflicted) {
    await showResolveFavoritesDialog(context, appState);
  } else {
    final username = appState.accountUsername;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(
            username == null ? 'Signed in.' : 'Signed in as $username.')));
  }
}

/// Lets the user choose which favorites to keep when the phone and account
/// copies differ.
Future<void> showResolveFavoritesDialog(
    BuildContext context, MyAppState appState) async {
  final conflict = appState.accountConflict;
  if (conflict == null) return;
  final localCount = appState.favorites.length;
  final accountCount = conflict.accountFavorites.length;
  final username = appState.accountUsername ?? 'your account';
  final choice = await showDialog<AccountFavoritesChoice>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('Favorites are different'),
      content: Text(
        'This phone has ${_count(localCount)} and @$username has '
        '${_count(accountCount)}. Choose which to keep.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text('Cancel'),
        ),
        TextButton(
          key: Key('resolve-account'),
          onPressed: () => Navigator.of(dialogContext)
              .pop(AccountFavoritesChoice.useAccount),
          child: Text('Use account'),
        ),
        TextButton(
          key: Key('resolve-phone'),
          onPressed: () => Navigator.of(dialogContext)
              .pop(AccountFavoritesChoice.useLocal),
          child: Text('Use this phone'),
        ),
        FilledButton(
          key: Key('resolve-merge'),
          onPressed: () => Navigator.of(dialogContext)
              .pop(AccountFavoritesChoice.merge),
          child: Text('Merge both'),
        ),
      ],
    ),
  );
  if (choice == null) return;
  await appState.resolveAccountConflict(choice);
  if (!context.mounted) return;
  final message = appState.accountSyncError ??
      switch (choice) {
        AccountFavoritesChoice.useAccount =>
          'Favorites replaced with your account favorites.',
        AccountFavoritesChoice.useLocal =>
          'Your phone favorites saved to your account.',
        AccountFavoritesChoice.merge =>
          'Favorites merged and saved to your account.',
      };
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(message)));
}

String _count(int n) => '$n ${n == 1 ? 'favorite' : 'favorites'}';

class _AccountAuthDialog extends StatefulWidget {
  final bool create;
  const _AccountAuthDialog({required this.create});

  @override
  State<_AccountAuthDialog> createState() => _AccountAuthDialogState();
}

class _AccountAuthDialogState extends State<_AccountAuthDialog> {
  late bool _create;
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  static final _usernamePattern = RegExp(r'^[A-Za-z0-9_.-]{3,32}$');

  @override
  void initState() {
    super.initState();
    _create = widget.create;
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _username.text.trim();
    final password = _password.text;
    String? problem;
    if (!_usernamePattern.hasMatch(username)) {
      problem = 'Usernames are 3-32 characters: letters, numbers, dots, '
          'dashes and underscores.';
    } else if (password.length < 8) {
      problem = 'Passwords must be at least 8 characters.';
    } else if (password.length > 200) {
      problem = 'That password is too long.';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final conflicted = await context
          .read<MyAppState>()
          .signIn(username, password, create: _create);
      if (!mounted) return;
      Navigator.of(context).pop(conflicted);
    } on AccountException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _create
            ? "Couldn't create the account."
            : "Couldn't sign in.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _create ? 'Create account' : 'Sign in';
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: Key('account-username'),
              controller: _username,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(labelText: 'Username'),
            ),
            SizedBox(height: 8),
            TextField(
              key: Key('account-password'),
              controller: _password,
              enabled: !_busy,
              obscureText: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _busy ? null : _submit(),
              decoration: InputDecoration(labelText: 'Password'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!,
                    style: TextStyle(color: theme.colorScheme.error)),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _create = !_create;
                          _error = null;
                        }),
                child: Text(
                    _create ? 'Sign in instead' : 'Create account instead'),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text('Cancel'),
        ),
        FilledButton(
          key: Key('account-submit'),
          onPressed: _busy ? null : _submit,
          child: _busy
              ? SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(title),
        ),
      ],
    );
  }
}
