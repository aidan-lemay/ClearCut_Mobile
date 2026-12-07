import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';

const feedbackEmail = 'clearcutfeedback@aidanlemay.com';

/// The same policy as on the Play listing.
final privacyPolicyUri = Uri.parse(
    'https://github.com/aidan-lemay/ClearCut_Mobile/blob/main/PRIVACY.md');

final Uri feedbackEmailUri = Uri(
  scheme: 'mailto',
  path: feedbackEmail,
  query: 'subject=Clearcut%20Mobile%20Feedback%20Request',
);

class InfoPage extends StatelessWidget {
  /// Opens [url], falling back to copying [fallbackText] to the clipboard.
  ///
  /// This tries the launch directly rather than checking canLaunchUrl first,
  /// which needs a matching manifest entry to work on Android 11 and later.
  Future<void> _open(
    BuildContext context,
    Uri url, {
    required String fallbackText,
    required String fallbackMessage,
  }) async {
    var opened = false;
    try {
      opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    } on PlatformException catch (error) {
      print('Error opening $url: $error');
    }
    if (opened) return;

    await Clipboard.setData(ClipboardData(text: fallbackText));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(fallbackMessage)),
    );
  }

  @override
  Widget build(BuildContext context) {
    var github = Uri.parse("https://github.com/aidan-lemay/ClearCut_Mobile");
    var mysite = Uri.parse("https://aidanlemay.com");
    const linkFallback = "Couldn't open link, copied to clipboard instead!";

    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              "Welcome to Clearcut Mobile!",
              style: TextStyle(fontSize: 32),
              textAlign: TextAlign.center,
            ),
            Padding(
              padding: const EdgeInsets.all(10.0),
              child: Text(
                "Created by Aidan LeMay",
                style: TextStyle(fontSize: 16),
              ),
            ),
            const _VersionText(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "What's new",
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Advanced Search finds historical calls for a system and '
                    'its talkgroups between two dates and times, with an '
                    'optional keyword. It pages back through the whole range.',
                    style: TextStyle(fontSize: 14),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Long-press a call for actions, like copying its audio '
                    'link, downloading the audio, or correcting the '
                    'transcript.',
                    style: TextStyle(fontSize: 14),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Pressing the Android back button on the main screen now '
                    'asks before closing the app.',
                    style: TextStyle(fontSize: 14),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10.0),
              child: ElevatedButton(
                onPressed: () => _open(
                  context,
                  github,
                  fallbackText: github.toString(),
                  fallbackMessage: linkFallback,
                ),
                child: Text('Check Out This Project on GitHub!'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10.0),
              child: ElevatedButton(
                onPressed: () => _open(
                  context,
                  mysite,
                  fallbackText: mysite.toString(),
                  fallbackMessage: linkFallback,
                ),
                child: Text('Check Out My Website!'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10.0),
              child: ElevatedButton(
                onPressed: () => _open(
                  context,
                  feedbackEmailUri,
                  fallbackText: feedbackEmail,
                  fallbackMessage:
                      "Couldn't open email app, copied address to clipboard instead!",
                ),
                child: Text('Have Feedback? Email Me!'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10.0),
              child: TextButton(
                onPressed: () => _open(
                  context,
                  privacyPolicyUri,
                  fallbackText: privacyPolicyUri.toString(),
                  fallbackMessage: linkFallback,
                ),
                child: Text('Privacy Policy'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The version Android (or the platform) reports for this build.
class _VersionText extends StatefulWidget {
  const _VersionText();

  @override
  State<_VersionText> createState() => _VersionTextState();
}

class _VersionTextState extends State<_VersionText> {
  late final Future<PackageInfo> _info = PackageInfo.fromPlatform();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PackageInfo>(
      future: _info,
      builder: (context, snapshot) {
        final info = snapshot.data;
        if (info == null) return const SizedBox.shrink();
        final build = info.buildNumber.isEmpty ? '' : '+${info.buildNumber}';
        return Padding(
          padding: const EdgeInsets.all(10.0),
          child: Text(
            'Version ${info.version}$build',
            style: const TextStyle(fontSize: 14, color: Colors.grey),
          ),
        );
      },
    );
  }
}
