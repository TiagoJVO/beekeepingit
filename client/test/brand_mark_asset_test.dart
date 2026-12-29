import 'dart:io';

import 'package:beekeepingit_client/theming/brand_tokens.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// The app draws the brand's own pictures (#686, #1079): each bundled copy is
/// byte-identical to the file in `docs/brand/logos/`, never a redrawing.
void main() {
  final pubspec = File('pubspec.yaml');

  for (final asset in [kBrandMarkAsset, kProductLogoAsset]) {
    final name = asset.split('/').last;

    test('$asset is the brand file, byte for byte', () {
      expect(
        File(asset).readAsBytesSync(),
        orderedEquals(File('../docs/brand/logos/$name').readAsBytesSync()),
        reason: 'cp docs/brand/logos/$name client/$asset',
      );
    });

    test('pubspec.yaml bundles $asset, so it is there offline', () {
      // A live list entry: a commented-out one ships no asset.
      expect(
        pubspec.readAsStringSync(),
        matches(
          RegExp('^\\s*- ${RegExp.escape(asset)}\\s*\$', multiLine: true),
        ),
      );
    });
  }

  test('the start-up screen has the ground of the sign-in screen', () {
    final plum = BrandTokens.plum700
        .toARGB32()
        .toRadixString(16)
        .substring(2)
        .toUpperCase();
    expect(
      File('web/index.html').readAsStringSync(),
      contains('background:#$plum;'),
    );
  });

  String hex(Color color) =>
      '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  String colour(String file, String pattern) =>
      RegExp(pattern).firstMatch(File(file).readAsStringSync())![1]!;

  // #692: the splash screen and the icon ground must be the same amber as
  // every honey control the app draws.
  test('the splash ground and the icon generator use honey', () {
    expect(
      {
        'manifest background_color': colour(
          'web/manifest.json',
          r'"background_color": "(#[0-9A-Fa-f]{6})"',
        ),
        'icon generator': colour(
          'tool/icons/generate-app-icons.mjs',
          r'const BRAND_AMBER = "(#[0-9A-Fa-f]{6})"',
        ),
      }.values,
      everyElement(hex(BrandTokens.honey)),
    );
  });

  // #1088: the browser and status bar match the header.
  test('the browser chrome is the plum of the header', () {
    expect(
      {
        'manifest theme_color': colour(
          'web/manifest.json',
          r'"theme_color": "(#[0-9A-Fa-f]{6})"',
        ),
        'index.html theme-color': colour(
          'web/index.html',
          r'<meta name="theme-color" content="(#[0-9A-Fa-f]{6})"',
        ),
      }.values,
      everyElement(hex(BrandTokens.plum700)),
    );
    // Flutter writes the colour of the screen into the meta with this id.
    expect(
      File('web/index.html').readAsStringSync(),
      matches(RegExp('<meta name="theme-color"[^>]* id="flutterweb-theme"')),
    );
  });
}
