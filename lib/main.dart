import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'state/demo_store.dart';
import 'ui/design.dart';
import 'ui/onboarding.dart';
import 'ui/shell.dart';

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({
    super.key,
    this.demo = const bool.fromEnvironment('DEMO_MODE'),
    this.createStore,
  });
  final bool demo;
  final DemoStore Function()? createStore;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'LMS알림',
    locale: const Locale('ko'),
    supportedLocales: const [Locale('ko'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    debugShowCheckedModeBanner: false,
    theme: appTheme(),
    home: AppEntry(demo: demo, createStore: createStore),
  );
}

enum _EntryStage { loading, welcome, token, app }

class AppEntry extends StatefulWidget {
  const AppEntry({super.key, required this.demo, this.createStore});
  final bool demo;
  final DemoStore Function()? createStore;
  @override
  State<AppEntry> createState() => _AppEntryState();
}

class _AppEntryState extends State<AppEntry> {
  _EntryStage stage = _EntryStage.loading;
  late DemoStore store;
  @override
  void initState() {
    super.initState();
    store =
        widget.createStore?.call() ??
        (widget.demo ? DemoStore() : DemoStore.live());
    if (widget.demo) {
      stage = _EntryStage.welcome;
    } else {
      restore();
    }
  }

  Future<void> restore() async {
    final connected = await store.restore();
    if (!mounted) return;
    setState(() => stage = connected ? _EntryStage.app : _EntryStage.welcome);
    if (connected) await store.synchronize();
  }

  @override
  void dispose() {
    store.dispose();
    super.dispose();
  }

  Future<void> logout() async {
    if (store.syncing || store.connecting) return;
    try {
      await store.logout();
    } on Exception {
      if (mounted) toast(context, '로그아웃 정보를 삭제하지 못했습니다. 다시 시도해주세요.');
      return;
    }
    if (!mounted) return;
    setState(() {
      stage = _EntryStage.welcome;
      final oldStore = store;
      store =
          widget.createStore?.call() ??
          (widget.demo ? DemoStore() : DemoStore.live());
      WidgetsBinding.instance.addPostFrameCallback((_) => oldStore.dispose());
    });
  }

  @override
  Widget build(BuildContext context) => switch (stage) {
    _EntryStage.loading => const Scaffold(
      body: Center(child: CircularProgressIndicator()),
    ),
    _EntryStage.welcome => WelcomeScreen(
      demo: widget.demo,
      onContinue: () => setState(() => stage = _EntryStage.token),
    ),
    _EntryStage.token => TokenScreen(
      onConnect: widget.demo ? null : store.connect,
      onContinue: () => setState(() => stage = _EntryStage.app),
      onBack: () => setState(() => stage = _EntryStage.welcome),
    ),
    _EntryStage.app => AppShell(store: store, onLogout: logout),
  };
}
