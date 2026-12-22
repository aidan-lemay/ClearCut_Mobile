# Google Play listing images

Use these assets for the Clearcut Mobile Play Store listing.

## Listing assets

Upload these files under **Grow users > Store presence > Main store listing** in Play Console.

| File | Play Console field | Size |
| --- | --- | --- |
| `icon-512.png` | App icon | 512 × 512, 32-bit PNG |
| `feature-graphic.png` | Feature graphic | 1024 × 500, 24-bit PNG |
| `01-stream.png` … `08-correct-transcript.png` | Phone screenshots, in this order | 1080 × 1920, 24-bit PNG |

## Screenshot order

Use the screenshots in this order.

1. **Stream:** Live calls with transcripts.
2. **Call actions:** Long press to copy, download, or correct.
3. **Talkgroups:** Choose several talkgroups to listen to together.
4. **Systems:** Every radio system on Clearcut.
5. **Alert rule:** Notifications for keywords on a talkgroup.
6. **Favorites.**
7. **Start page:** Choose where the app opens.
8. **Correct transcript.**

The systems, talkgroups, and transcripts shown are made up, so no real radio traffic appears in the listing.

## Making them again

Regenerate all assets from the app with one command after you change the app.

Run this from the repository root:

```bash
flutter test tool/store_assets/store_assets_test.dart
```

The command runs the real app pages with made-up data and writes every image here. The icon comes from `android/app/src/main/res/mipmap-xxxhdpi/cc_icon.png`. To change the data or screens, edit [`tool/store_assets/store_assets_test.dart`](../tool/store_assets/store_assets_test.dart).

## Release notes

Write release notes in `release-notes-<version>.txt` with the Play Console's `<en-US>` and `</en-US>` tags on separate lines. Keep the text inside the tags under 500 characters.
