import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/shared/app_back_button.dart';

class _Page extends StatelessWidget {
  const _Page(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: const AppBackButton(), leadingWidth: appBackButtonWidth),
    body: Center(
      child: TextButton(
        onPressed: () => Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => _Page(label == 'home' ? 'open' : 'deeper'),
          ),
        ),
        child: Text(label),
      ),
    ),
  );
}

void main() {
  testWidgets('the page right above Home shows a home icon, a deeper page an arrow', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [AppRouteTracker.instance],
        home: const _Page('home'),
      ),
    );
    // The home page itself keeps its arrow (nothing is below it).
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);

    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.home_outlined), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back), findsNothing);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(find.byIcon(Icons.home_outlined), findsNothing);
  });

  testWidgets('without the tracker every back button stays an arrow', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _Page('home')));
    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(find.byIcon(Icons.home_outlined), findsNothing);
  });

  testWidgets('arrowOnly keeps the arrow on a page right above Home', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [AppRouteTracker.instance],
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => Scaffold(
                  appBar: AppBar(
                    leading: const AppBackButton(arrowOnly: true),
                    leadingWidth: appBackButtonWidth,
                    actions: const [AppHomeButton()],
                  ),
                ),
              ),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(find.byIcon(Icons.home_outlined), findsOneWidget);
  });
}
