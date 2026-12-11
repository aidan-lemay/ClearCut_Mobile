import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The accent color used throughout the app. The dark theme is built from it.
enum AppThemeColor {
  green('Green', Colors.greenAccent),
  teal('Teal', Colors.tealAccent),
  blue('Blue', Colors.blueAccent),
  indigo('Indigo', Colors.indigoAccent),
  purple('Purple', Colors.purpleAccent),
  orange('Orange', Colors.orangeAccent),
  red('Red', Colors.redAccent);

  const AppThemeColor(this.label, this.seed);

  final String label;
  final Color seed;

  static const _prefsKey = 'themeColor';

  static Future<AppThemeColor> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_prefsKey);
      return values.asNameMap()[stored] ?? green;
    } catch (error) {
      print('Error loading theme color: $error');
      return green;
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, name);
    } catch (error) {
      print('Error saving theme color: $error');
    }
  }
}

ThemeData appTheme(AppThemeColor color) {
  return ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: color.seed,
      brightness: Brightness.dark,
    ),
    textTheme: ThemeData.dark().textTheme,
  );
}
