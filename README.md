# Clearcut Mobile

Clearcut Mobile is an Android and iOS app for listening to radio systems on [Clearcut](https://clearcutradio.app). It provides live calls, transcripts, favorites with optional account sync, and optional push notifications for the calls you care about.

A lightweight browser companion with the same core features, local or account favorites, Web Push notifications, and import/export lives in [companion](companion/README.md). Feature requests and bugs are tracked in [GitHub issues](https://github.com/aidan-lemay/ClearCut_Mobile/issues).

## Documentation map

Use this map to choose the section that matches your task.

| Reader intent | Section | Use it for |
|---|---|---|
| Learn by doing | [Tutorials](#tutorials) | Build and run the Android app locally |
| Complete a task | [How-to guides](#how-to-guides) | Use the app, configure notifications, and release a build |
| Look up a fact | [Reference](#reference) | Check privacy guarantees, permissions, and project layout |
| Understand the design | [Explanation](#explanation) | Learn how the Clearcut API shapes the app |
| Related docs | [relay](relay/README.md), [companion](companion/README.md) | Run the notification relay or the web companion |

## Tutorials

Follow this tutorial to build the Android app and run its tests.

### Building and developing locally

Follow these steps to build the Android app, the only platform that is released. They were last checked on Linux with Flutter 3.47.9, JDK 17, and Android SDK 36. On Windows or macOS, the Flutter and project commands are the same.

#### 1. Install the tools

Install these tools before you build the app.

- **[Flutter](https://docs.flutter.dev/get-started/install), stable channel.** The project needs a current version. Flutter refuses to build with older Gradle settings, and older Flutter versions may not accept the newer ones used here.
- **JDK 17.** Newer is not better here. The Gradle version this project uses cannot run on the newest JDKs, even if one is your system default.
- **Android SDK**, from [Android Studio](https://developer.android.com/studio) or the [command line tools](https://developer.android.com/studio#command-line-tools-only). Install `platform-tools`, `platforms;android-36`, and `build-tools;36.0.0`. Gradle downloads anything else it needs, such as the NDK and CMake, during the first build.

On Arch Linux, install JDK 17 and `adb` with:

```bash
sudo pacman -S jdk17-openjdk android-tools
```

#### 2. Point Flutter at them

Adjust the paths for your machine. Then accept the SDK licenses and check that the Android toolchain shows no errors:

```bash
flutter config --jdk-dir /usr/lib/jvm/java-17-openjdk
flutter config --android-sdk "$HOME/Android/Sdk"
flutter doctor --android-licenses
flutter doctor
```

`flutter doctor` also reports on desktop and browser tools. This project does not need those tools.

#### 3. Get the code

1. Clone the repository:

   ```bash
   git clone https://github.com/aidan-lemay/ClearCut_Mobile.git
   ```

2. Change to the repository directory:

   ```bash
   cd ClearCut_Mobile
   ```

3. Install the Dart packages:

   ```bash
   flutter pub get
   ```

4. Optional: switch to the newest work:

   ```bash
   git switch development
   ```

   The newest work is on the `development` branch. Stay on `main` only if you want what is on `main`.

#### 4. Run it on your phone

1. On the phone, turn on **Developer options**.
2. On the phone, turn on **USB debugging**.
3. Connect the phone over USB.
4. Confirm the phone is listed:

   ```bash
   flutter devices
   ```

   If the phone is not listed, accept the prompt on the phone.

5. Start the app:

   ```bash
   flutter run
   ```

While the app runs, press `r` to hot reload, `R` to hot restart, and `q` to quit.

The app talks to the live Clearcut API at `clearcutradio.app`, so there is no server to run locally. The **Transcribe Call** button starts real work on that server. Use it sparingly while testing.

#### 5. Check your changes

1. Analyze the code:

   ```bash
   flutter analyze
   ```

2. Run the app tests:

   ```bash
   flutter test
   ```

The tests use a fake API, so they do not need a network connection or a device. Audio playback and real push notifications are not covered. Check those on a phone.

3. Change to the relay directory:

   ```bash
   cd relay
   ```

4. Run the notification relay tests:

   ```bash
   dart test
   ```

#### 6. Build an APK

Build the release APK:

```bash
flutter build apk --release
```

Manual radio aliases and account sync use the companion site, by default `https://clearcut.k5doc.tech`. If the companion moves, override it at build time with `--dart-define=ALIAS_BASE_URL=https://your-companion.example`. For accounts only, use `--dart-define=COMPANION_BASE_URL=https://your-companion.example`.

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`. To install it on a connected phone, run:

```bash
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

Android only installs an update signed with the same key as the installed app. Otherwise, the install fails with `INSTALL_FAILED_UPDATE_INCOMPATIBLE`. Builds shared with other people MUST use the release key:

1. Put the keystore somewhere outside the repository, such as `~/keys/clearcut-release.jks`.
2. Create `android/key.properties`:

   ```properties
   storeFile=/home/you/keys/clearcut-release.jks
   storePassword=...
   keyAlias=clearcut
   keyPassword=...
   ```

Release builds then use that key. Without `key.properties`, they are signed with your machine's debug key. That is fine for testing but differs from machine to machine. Both files are kept out of git. Keep a backup of the keystore and its password. If the keystore is lost, existing installs cannot be updated. Everyone must uninstall and reinstall, and they lose settings unless they export them first.

#### Dev builds next to the Play version

A dev build has its own package name, `com.aidanlemay.clearcut_mobile.dev`, and shows as **Clearcut Dev**. It installs alongside the Play version instead of replacing it:

```bash
flutter build apk --release -P dev=true
```

A dev build has its own settings, favorites, and transcript-correction install ID, separate from the Play version. Its version name ends in `-dev`. It writes to the same `app-release.apk` as a normal build, so rename it or build it last.

Push works in a dev build only after Firebase knows the dev package. In the Firebase console, add an Android app for `com.aidanlemay.clearcut_mobile.dev` to the same project. Download `google-services.json` again; it then lists both apps. Replace `android/app/google-services.json`. Until then, the build warns and leaves push out. The relay needs no change, but the dev build registers as a separate device, so its alert rules are separate.

#### 7. Turn on push notifications (optional)

Notifications come from the relay in [`relay/`](relay/README.md) and need a Firebase project. Builds work without one, but their notification settings say push is not available. To include push, put the project's `google-services.json` at `android/app/google-services.json` and rebuild. [The relay's README](relay/README.md#1-set-up-firebase) covers making the Firebase project and running the relay. `google-services.json` is kept out of git.

## How-to guides

Use these guides to complete specific tasks in the app and release process.

### Using the app

Use the app to listen to systems, save favorites, and move your setup between phones.

#### Installing

Install the app from [Google Play](https://play.google.com/store/apps/details?id=com.aidanlemay.clearcut_mobile), or from an APK file.

1. Copy the APK to your phone.
2. Open the APK file.
3. If Android asks, allow your browser or file manager to install unknown apps.
4. Play Protect may warn that the app is from an unknown developer. Choose to install anyway.

Updates install over the top and keep your data when they use the same signing key as the installed copy. If an update will not install, see [Moving to a new phone or reinstalling](#moving-to-a-new-phone-or-reinstalling).

#### Listening

Use these controls to find systems, play calls, and manage favorites.

- **Systems** lists the radio systems on Clearcut. Pick one to see its talkgroups.
- **Talkgroups** shows each talkgroup's ID and hides talkgroups with no calls. Searching by name, description, or ID includes talkgroups with no calls. **Show only transcribed talkgroups** hides those without transcripts and remembers its last setting. Tap a talkgroup to listen to it, or tick several and select **Listen to Selected**.
- **Stream** shows calls as they happen, newest first, and loads older calls as you scroll. Tap play on a call to hear it. **Auto-play new calls** plays each call as it arrives. **Search Calls** searches the transcripts and looks back through older calls if needed. Calls without a transcript have **Transcribe Call**, which asks Clearcut to transcribe that call.
- **Advanced Search** finds historical calls. Tap a result to open that call in its stream, highlighted; Back returns to the results.
- **Long press a call** for more actions:
  - **Open in Timeline** highlights and scrolls to the call in the current stream, or opens it in its stream from Advanced Search.
  - **Copy Call ID** copies the call's ID.
  - **Copy Audio Link** copies a link to the call's audio for a message or browser.
  - **Download Audio** saves the call's audio to a file you choose, such as in Downloads.
  - **Correct Transcript** lets you fix a transcript's mistakes or write one for a call without a transcript. Corrections go to Clearcut Mobile's server to make transcripts more accurate. They include a random ID for this app install and your IP address, which stop spam. No account or access key is needed. If you are offline, the app keeps the correction and sends it later.
- **Favorites** saves a talkgroup or group of talkgroups from the Stream page with **Add to Favorites**. Open them from the heart icon at the top of any page. Long-press a favorite or tap its pencil to edit its custom name and talkgroup list; leave the name blank to show the talkgroup names again. Drag the handles to reorder them, or delete them with the bin icon. Without an account, favorites stay on the phone.
- **Settings > Start Page** picks where the app opens. Choose the Systems list, your Favorites, one system's talkgroups, or straight into listening to a favorite or chosen talkgroups. Back from the start page goes to Systems. Opening the app from a notification still goes to that notification's call.

#### Hidden systems

Add a hidden system by its ID when it is not in the public list.

Open **Settings > Hidden Systems** and enter the system's ID. The system then appears on the Systems page with a crossed-out eye and works like any other system. If the app cannot find talkgroups for that ID, it asks before adding it, since that usually means a typo. Rename or remove hidden systems in Settings.

#### Accounts and syncing favorites

Sign in under **Settings > Account** to sync favorites with your Clearcut Web account. Use the same username and password as the web companion, or create an account there. The Favorites page shows account and sign-out controls under **Settings > Account**; the Favorites page only shows a prompt when the phone and account favorites differ.

When you sign in or open the app with a saved session, the app compares phone and account favorites. If both are not empty and differ, choose **Use account**, **Use this phone**, or **Merge both**. Once resolved, later launches and resumes adopt account changes such as favorite names from the web without asking against the old pre-login phone list again. While signed in, changes and imported favorites sync to the account.

When you sign out and the phone and account favorites differ, choose **Keep account favorites** to copy them to the phone, **Use phone favorites** to return to the phone favorites from before you signed in, or **Cancel** to stay signed in. If they match, sign-out does not ask.

Without an account, favorites stay on the phone only. Export and import work the same way with or without an account.

#### Backups

Use **Settings > Backup** to save and load files you choose, such as in Downloads or a cloud drive.

- **Export Favorites / Import Favorites:** Your favorites, in order.
- **Export Settings / Import Settings:** Hidden systems, your start page, and your notification server and access key. Importing a settings file with a key connects that phone to the relay. **The file contains your access key, so keep it private:** anyone with it can use the relay as you. Alert rules are not included; they have their own export.
- **Export Alert Rules / Import Alert Rules:** Just your alert rules, for sharing with someone else or copying to another phone. The file has no access key, so it is safe to share. Importing it does not change your notification server or anything else.

When you import into an app that already has favorites or settings, choose whether to replace them or add the new ones after them. The app does not duplicate items you already have. Adding settings keeps your current start page if you chose one. It also keeps a phone that is already connected to a relay as it is.

Settings files from earlier versions of the app have alert rules and no access key. They still import, including their rules.

#### Moving to a new phone or reinstalling

Android's automatic backup and phone-to-phone transfer are off for this app. They would copy your access key and a device ID that must be unique to each phone. To move your setup:

1. On the old phone, select **Export Favorites**, **Export Settings**, and **Export Alert Rules**.
2. On the new phone, install the app.
3. On the new phone, select **Import Favorites**, **Import Settings**, and **Import Alert Rules**. Importing settings connects the new phone for notifications with the access key in the file.
4. On the old phone, select **Unsubscribe** in **Settings > Notifications** if you still have it.

Do the same before you uninstall the app, for example to install a build signed with a different key.

### Notifications

Notifications come from a relay server that someone runs for a group of users. You need an access key from the relay operator.

The relay watches Clearcut for you, so your phone keeps no connection of its own. Notifications cost almost no battery. To run a relay, see the [relay's README](relay/README.md).

#### Setting up

Enter these values in **Settings > Notifications**.

- **Server address:** The address the relay operator gave you, such as `relay.example.com`. Addresses use HTTPS unless they start with `http://`. Plain `http://` sends your key unencrypted, so use it only on your own network.
- **Port:** Usually leave this blank.
- **Access key:** Starts with `ccr_`. Keep it private, since anyone with it can use the relay as you.

Select **Connect**, allow notifications when your phone asks, then select **Send Test Notification**.

#### Alert rules

Select **Add Rule**, then choose what the rule watches and where it applies.

- **What to be notified about:**
  - **Keywords:** Transcripts containing one of your keywords. Keywords are separated by commas and match whole words, ignoring case. For example, `fire` matches "Fire!" but not "firearm". End a keyword with `*` to match word starts, like `fire*`. Phrases like `shots fired` work too. Turn on **Use regular expressions** to treat each line as a case-insensitive regex matched anywhere in the transcript.
  - **Transcripts:** Every transcribed call.
  - **Every call:** Every call as it comes in, updated with its transcript if it gets one.
- **From radios (optional):** Restrict a rule to calls from specific radios. Enter IDs or aliases separated by commas, such as `AMR17, 2271217`. Known manual aliases resolve to their ID; other text matches the call's OTA alias. Leave it blank for any radio. A call with multiple radios matches when any one of them matches.
- **System and talkgroups:** Search the list, or use **From favorite** to add a favorite's talkgroups. Transcripts exist only for talkgroups marked with a green tick, so the keyword and transcript options never fire for the others. The editor warns about this.

Switch a rule off to stop it without deleting it.

#### Sounds and Do Not Disturb for each rule

On Android, each rule gets its own notification category, named after the rule.

Find the categories under **Alert rules** in **Android Settings > Apps > Clearcut Mobile > Notifications**. Give each category its own sound, vibration, or importance. You can also let it override Do Not Disturb. For example, make an "every transcript" rule vibrate only, and let a `fire` keyword rule ring through Do Not Disturb. iOS uses the system notification sound.

When one call matches several rules, the notification uses the matched rule whose category is most urgent. It chooses the highest importance, then one that overrides Do Not Disturb. If a call's transcript matches a more urgent rule than the call did, the notification alerts again with that rule's sound instead of updating silently. Deleting a rule removes its category. Test notifications use the **Other alerts** category.

Tapping a notification opens that talkgroup with the call outlined. Nothing plays until you choose to play it.

#### Pausing and unsubscribing

Use these controls to pause alerts or remove this phone from the relay.

- **Pause Notifications** stops alerts for 1, 4, or 8 hours, or until you select **Resume**.
- **Unsubscribe** removes this phone from the relay. Your rules stay in case you connect again.

#### If notifications don't arrive

Check these items in order when notifications fail.

- Check that **Send Test Notification** works. If it does, check the rules: check the talkgroups, and check that keyword rules use talkgroups with transcripts.
- If Settings says **The relay isn't up to date**, select **Retry**. The relay may be unreachable from where you are.
- If Settings says **The relay can't send notifications yet**, the relay has no sender configured for this platform: Firebase for Android or APNs for iOS. Tell its operator.
- Check that notifications for Clearcut Mobile, and the rule's own category, are allowed in Android's settings.
- Some phones restrict background apps heavily. If notifications show up only when you open the app, set Clearcut Mobile's battery usage to **Unrestricted** in Android's app settings.
- **"That address doesn't look like a Clearcut relay"** usually means something between you and the relay answered instead. It could be a login page or bot protection. Tell the relay's operator.

### Releasing a build

Use these steps for builds you share with other people.

1. **Bump the version** in `pubspec.yaml`, such as `version: 2.8.0+2`. The number after `+` is the build number Android compares, so raise it for every release.
2. **Include push support:** Make sure `android/app/google-services.json` is present. Builds without it cannot receive notifications.
3. **Sign with the release key:** Make sure `android/key.properties` points at it. See [step 6](#6-build-an-apk).
4. **Build the APK:**

   ```bash
   flutter build apk --release
   ```

5. **Check the signature:**

   ```bash
   apksigner verify --print-certs build/app/outputs/flutter-apk/app-release.apk
   ```

   `apksigner` is in your Android SDK's `build-tools` folder. The certificate MUST be yours, not `CN=Android Debug`.

6. Share `build/app/outputs/flutter-apk/app-release.apk`.

The first release signed with the release key cannot install over builds signed with a debug key. Everyone needs to move over once, as in [Moving to a new phone or reinstalling](#moving-to-a-new-phone-or-reinstalling). Later releases install over the top.

## Reference

Use these reference sections for privacy guarantees and project layout.

### Privacy and security

Clearcut Mobile has no analytics or tracking and limits what leaves your phone. Accounts are optional.

- **Optional account, no analytics.** The app talks to Clearcut directly for systems, calls, and audio. It talks to the companion only for the manual alias table or if you sign in to sync favorites. It talks to a relay only if you set up notifications or submit a transcript correction.
- **Favorites on your account** live on the companion at the address you sign in to. The phone stores the session token. See [PRIVACY.md](PRIVACY.md) for details about accounts.
- **Transcript corrections** go to `relay.k5doc.tech` with the call they are for, a random install ID the app makes, and your IP address. The relay uses the IP address to limit spam. The install ID is not linked to your notification access key or device ID.
- **What the relay keeps:** Your phone's push token, your alert rules, whether you are paused, and when you last got a notification. Nothing else about you or your phone. Its operator can see these and which key your phone uses.
- **What Google sees:** Android notifications travel through Firebase Cloud Messaging, so Google handles their content: the talkgroup name and transcript text.
- **What Apple sees:** iOS notifications travel directly through Apple Push Notification service, so Apple handles their content: the talkgroup name and transcript text.
- **Your access key** is stored in the app's private storage and sent only to the relay you entered. It is also in settings backups you export, so keep those files private. Favorites and alert rule backups do not include it.
- **The full privacy policy** is in [PRIVACY.md](PRIVACY.md), and in the app under **Info > Privacy Policy**.
- **Files you import** are checked before use. System IDs in them are limited to plain characters, since they end up in web addresses.

### Project layout

Use this table to find the main source files.

| Path | What's there |
|---|---|
| `lib/main.dart` | App entry point, shared state, favorites, hidden systems and account sync state, API notes |
| `lib/pages/` | One file per screen, plus shared sections such as the account controls |
| `lib/services/account.dart` | Companion account sign-in and favorites sync |
| `lib/services/backup.dart` | Settings and favorites backup file format |
| `lib/services/notifications.dart` | Alert rules, relay client, and the phone's notification settings |
| `lib/services/alert_notifications.dart`, `firebase_push.dart`, `apns_push.dart` | Showing pushes as notifications, and receiving them from Firebase on Android or APNs on iOS |
| `packages/clearcut_core/` | Live call stream and call data helpers, shared by the app and the relay |
| `relay/` | The notification relay server, with its own [README](relay/README.md) |
| `test/widget_test.dart` | All tests, and the fake API they use |

## Explanation

Use this section to understand how the Clearcut API shapes the app.

### How the API behaves

These API details shape how the app works.

- **Live stream:** The server drops a stream after about two minutes without data, so reconnecting is normal. Calls sent during a dropped connection are lost, so the app re-fetches after each reconnect.
- **Older calls:** `before_ts` returns calls from before that time, usually about an hour's worth per request. An empty response means there is no older history.
- **Search:** The API has no search, so the app filters on the phone and pages back through history. A search fetches up to 12 pages before asking to continue.
