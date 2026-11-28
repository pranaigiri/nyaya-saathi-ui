import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nyaya_saathi/core/localization/app_localizations.dart';
import 'package:nyaya_saathi/data/repositories/application_repository.dart';
import 'package:nyaya_saathi/models/legal_aid_application.dart';
import 'package:nyaya_saathi/providers/application_provider.dart';
import 'package:nyaya_saathi/providers/auth_provider.dart';
import 'package:nyaya_saathi/providers/draft_provider.dart';
import 'package:nyaya_saathi/providers/language_provider.dart';
import 'package:nyaya_saathi/providers/theme_provider.dart';
import 'package:nyaya_saathi/screens/citizen/citizen_dashboard_shell.dart';
import 'package:nyaya_saathi/screens/citizen/tabs/chat_tab.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeApplicationRepository extends ApplicationRepository {
  @override
  Future<List<LegalAidApplication>> getMyApplications({String? applicantId}) async =>
      [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-anon-key',
    );
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Help & FAQs tab and navigation', () {
    test('tab_chat translation is Help & FAQs across en, hi, and ne', () async {
      final en = AppLocalizations(const Locale('en'));
      await en.load();
      expect(en.translate('tab_chat'), 'Help & FAQs');

      final hi = AppLocalizations(const Locale('hi'));
      await hi.load();
      expect(hi.translate('tab_chat'), 'सहायता एवं FAQs');

      final ne = AppLocalizations(const Locale('ne'));
      await ne.load();
      expect(ne.translate('tab_chat'), 'सहयोग तथा FAQs');
    });

    testWidgets('BottomNavigationBar fourth tab uses Help & FAQs label and help icon',
        (tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider(
              create: (_) => LanguageProvider()..completeFirstLaunch('en'),
            ),
            ChangeNotifierProvider(create: (_) => AuthProvider()),
            ChangeNotifierProvider(create: (_) => DraftProvider()),
            ChangeNotifierProvider(
              create: (_) => ApplicationProvider(_FakeApplicationRepository()),
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: [Locale('en'), Locale('hi'), Locale('ne')],
            locale: Locale('en'),
            home: CitizenDashboardShell(),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      final navBar = tester.widget<BottomNavigationBar>(
        find.byType(BottomNavigationBar),
      );
      expect(navBar.items.length, 4);
      expect(navBar.items[3].label, 'Help & FAQs');
      expect(
        (navBar.items[3].icon as Icon).icon,
        Icons.help_outline_rounded,
      );
      expect(
        (navBar.items[3].activeIcon as Icon).icon,
        Icons.help_rounded,
      );

      // Drain Supabase RealtimeClient's 50s disconnect timer on dispose.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 60));
    });

    testWidgets('SLSA phone and email rows launch tel: and mailto: URIs',
        (tester) async {
      final launchedUris = <Uri>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatTab(
              uriLauncher: (uri) async {
                launchedUris.add(uri);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('15100'));
      await tester.pumpAndSettle();
      expect(launchedUris, contains(Uri.parse('tel:15100')));

      await tester.tap(find.text('03592-205377'));
      await tester.pumpAndSettle();
      expect(launchedUris, contains(Uri.parse('tel:03592-205377')));

      await tester.tap(find.text('sikkim_slsa@live.com'));
      await tester.pumpAndSettle();
      expect(
        launchedUris,
        contains(Uri.parse('mailto:sikkim_slsa@live.com')),
      );
    });
  });
}
