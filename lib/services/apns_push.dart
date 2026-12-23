import 'dart:async';

import 'package:clearcut_mobile/services/notifications.dart';
import 'package:flutter/services.dart';

/// Native APNs registration and notification events.
class ApnsPushService extends PushService {
  static const _channel = MethodChannel('clearcut/apns');

  final _messages = StreamController<Map<String, String>>.broadcast();
  final _taps = StreamController<Map<String, String>>();
  final _tokenRefresh = StreamController<String>.broadcast();

  bool _available = false;
  String _token = '';
  String _environment = 'production';

  @override
  bool get available => _available;

  @override
  Future<void> init() async {
    _channel.setMethodCallHandler(_handle);
    try {
      await _channel.invokeMethod<void>('ready');
      _environment =
          await _channel.invokeMethod<String>('environment') ?? 'production';
      _token = await _channel.invokeMethod<String>('getToken') ?? '';
      _available = true;
    } catch (error) {
      print('Push is unavailable in this build: $error');
    }
  }

  Future<void> _handle(MethodCall call) async {
    switch (call.method) {
      case 'token':
        _token = '${call.arguments}';
        if (_token.isNotEmpty) _tokenRefresh.add(_token);
      case 'message':
        _messages.add(Map<String, String>.from(call.arguments as Map));
      case 'tap':
        _taps.add(Map<String, String>.from(call.arguments as Map));
      case 'tokenError':
        print('APNs token registration failed: ${call.arguments}');
    }
  }

  @override
  Future<String?> getToken() async {
    if (!_available) return null;
    for (var attempt = 0; attempt < 20; attempt++) {
      final token = await _channel.invokeMethod<String>('getToken');
      if (token != null && token.isNotEmpty) {
        _token = token;
        return token;
      }
      if (attempt == 0) {
        await _channel.invokeMethod<void>('register');
      }
      await Future.delayed(const Duration(milliseconds: 250));
    }
    return null;
  }

  @override
  Stream<String> get onTokenRefresh => _tokenRefresh.stream;

  @override
  Stream<Map<String, String>> get onMessage => _messages.stream;

  @override
  Stream<Map<String, String>> get onTap => _taps.stream;

  @override
  Future<bool> requestPermission() async {
    try {
      final granted =
          await _channel.invokeMethod<bool>('requestPermission') ?? false;
      if (granted) await _channel.invokeMethod<void>('register');
      return granted;
    } catch (error) {
      print('Couldn\'t request notification permission: $error');
      return false;
    }
  }

  @override
  String get platform => 'ios';

  @override
  String get environment => _environment;
}
