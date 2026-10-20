import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_live/app/routes/app_urls.dart';

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('uses secure production sockets on iOS', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

    expect(AppUrls.socketOrigin, 'wss://ws.gdlive.in:443');
    expect(AppUrls.wsCalls, 'wss://ws.gdlive.in:443/calls');
  });

  test('uses secure production sockets on Android', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;

    expect(AppUrls.socketOrigin, 'wss://ws.gdlive.in:443');
    expect(AppUrls.wsRooms, 'wss://ws.gdlive.in:443/rooms');
  });
}
