import 'dart:async';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'src/core/api_client.dart';
import 'src/core/app_controller.dart';
import 'src/core/models.dart';
import 'src/core/notification_service.dart';
import 'src/core/realtime_service.dart';
import 'src/core/voice_call_service.dart';

const _orange = Color(0xFFFF6A00);
const _surface = Color(0xFF121212);
const _surfaceHigh = Color(0xFF1B1B1B);
const _surfaceLifted = Color(0xFF222222);
const _line = Color(0xFF2A2A2A);
bool _canModerateUser(AppUser? actor, AppUser target) {
  if (actor == null || actor.id == target.id) return false;
  if (target.isPermanentSuperAdmin) return false;
  if (actor.isPermanentSuperAdmin) return true;
  if (!actor.canUseAdmin) return false;
  if (actor.isSuperAdmin) return !target.isPermanentSuperAdmin;
  return !target.canUseAdmin;
}

bool _canPromoteUser(AppUser? actor, AppUser target) {
  if (actor == null || target.email == null) return false;
  if (!actor.isSuperAdmin || target.canUseAdmin) return false;
  return !target.isPermanentSuperAdmin;
}

Future<void> main() async {
  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      debugPrint(details.exceptionAsString());
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      debugPrint('Uncaught platform error: $error');
      return true;
    };
    final prefs = await SharedPreferences.getInstance();
    final api = CoreChatApi(prefs);
    final controller = CoreChatController(
      api: api,
      notifications: NotificationService(),
      realtime: RealtimeService(api),
    );
    runApp(AppScope(controller: controller, child: const CoreChatApp()));
    unawaited(controller.bootstrap());
  }, (error, stack) => debugPrint('Uncaught zone error: $error'));
}

class AppScope extends InheritedNotifier<CoreChatController> {
  const AppScope({
    super.key,
    required CoreChatController controller,
    required super.child,
  }) : super(notifier: controller);
  static CoreChatController watch(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static CoreChatController read(BuildContext context) =>
      (context.getElementForInheritedWidgetOfExactType<AppScope>()!.widget
              as AppScope)
          .notifier!;
}

class CoreChatApp extends StatelessWidget {
  const CoreChatApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'CoreChat',
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: ColorScheme.fromSeed(
          seedColor: _orange,
          brightness: Brightness.dark,
          primary: _orange,
          surface: _surface,
        ),
        useMaterial3: true,
        fontFamily: 'Roboto',
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: false,
          surfaceTintColor: Colors.transparent,
        ),
        cardTheme: const CardThemeData(
          color: _surfaceHigh,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(8)),
            side: BorderSide(color: _line),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: _surfaceHigh,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: _line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: _orange, width: 1.4),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: _orange,
            foregroundColor: Colors.black,
            minimumSize: const Size(44, 46),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            side: const BorderSide(color: _line),
            minimumSize: const Size(44, 46),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: Colors.black,
          indicatorColor: _surfaceLifted,
          surfaceTintColor: Colors.transparent,
        ),
      ),
      builder: (context, child) =>
          VoiceCallRuntimeHost(child: child ?? const SizedBox.shrink()),
      home: const AppGate(),
    );
  }
}

class AppGate extends StatelessWidget {
  const AppGate({super.key});
  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    if (app.booting) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator(color: _orange)),
      );
    }
    return app.signedIn
        ? const RealtimeCallListener(child: HomeShell())
        : const AuthScreen();
  }
}

class RealtimeCallListener extends StatefulWidget {
  const RealtimeCallListener({super.key, required this.child});
  final Widget child;

  @override
  State<RealtimeCallListener> createState() => _RealtimeCallListenerState();
}

class _RealtimeCallListenerState extends State<RealtimeCallListener> {
  StreamSubscription<DirectCallSignal>? _sub;
  CoreChatController? _app;
  bool _showingCall = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.read(context);
    if (_app == app) return;
    _sub?.cancel();
    _app = app;
    _sub = app.realtime.directSignals.listen(_handleSignal);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;

  Future<void> _handleSignal(DirectCallSignal signal) async {
    if (!mounted || !signal.isIncoming) return;
    final app = AppScope.read(context);
    if (_showingCall || app.hasActiveVoiceCall) {
      unawaited(app.realtime.rejectCall(signal.peerCode));
      return;
    }
    _showingCall = true;
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) {
        unawaited(app.realtime.rejectCall(signal.peerCode));
        return;
      }
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _IncomingCallDialog(signal: signal),
      );
      if (!mounted) {
        unawaited(app.realtime.rejectCall(signal.peerCode));
        return;
      }
      if (accepted != true) {
        await app.realtime.rejectCall(signal.peerCode);
        return;
      }
      if (app.hasActiveVoiceCall) {
        await app.realtime.rejectCall(signal.peerCode);
        if (mounted) {
          showAppSnack(
            context,
            'Önce aktif aramayı kapatmalısın.',
            isError: true,
          );
        }
        return;
      }
      await app.answerIncomingVoiceCall(signal);
      await openActiveCallPage(context);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      _showingCall = false;
    }
  }
}

class VoiceCallRuntimeHost extends StatefulWidget {
  const VoiceCallRuntimeHost({super.key, required this.child});
  final Widget child;

  @override
  State<VoiceCallRuntimeHost> createState() => _VoiceCallRuntimeHostState();
}

class _VoiceCallRuntimeHostState extends State<VoiceCallRuntimeHost>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      final session = AppScope.read(context).voiceCall;
      if (session != null) unawaited(session.ensureMicrophoneActive());
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = AppScope.watch(context).voiceCall;
    return Stack(
      children: [
        widget.child,
        if (session != null)
          Positioned(
            left: 0,
            top: 0,
            child: IgnorePointer(
              child: _RemoteAudioSinks(renderers: session.remoteRenderers),
            ),
          ),
      ],
    );
  }
}

class _IncomingCallDialog extends StatelessWidget {
  const _IncomingCallDialog({required this.signal});
  final DirectCallSignal signal;

  @override
  Widget build(BuildContext context) {
    final title = signal.peerName ?? signal.peerCode;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Gelen arama'),
        content: Row(
          children: [
            const CircleAvatar(
              backgroundColor: _surfaceLifted,
              child: Icon(Icons.call, color: _orange),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(context, false),
            icon: const Icon(Icons.call_end),
            label: const Text('Reddet'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.call),
            label: const Text('Aç'),
          ),
        ],
      ),
    );
  }
}

const String _activeCallRouteName = 'corechat-active-call';

Future<void> openActiveCallPage(BuildContext context) {
  if (ModalRoute.of(context)?.settings.name == _activeCallRouteName) {
    return Future<void>.value();
  }
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      settings: const RouteSettings(name: _activeCallRouteName),
      builder: (_) => const CallSessionPage.active(),
    ),
  );
}

class AuthScreen extends StatelessWidget {
  const AuthScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final keyboard = MediaQuery.viewInsetsOf(context).bottom;
              final wide = constraints.maxWidth > 760;
              final compact =
                  !wide || keyboard > 0 || constraints.maxHeight < 720;
              final header = compact
                  ? const _CompactAuthBrand()
                  : const _AuthBrand();
              final form = Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: const [
                      TabBar(
                        indicatorColor: _orange,
                        tabs: [
                          Tab(icon: Icon(Icons.login), text: 'Giriş'),
                          Tab(
                            icon: Icon(Icons.person_add_alt_1),
                            text: 'Kayıt',
                          ),
                        ],
                      ),
                      SizedBox(height: 16),
                      Expanded(
                        child: TabBarView(
                          children: [LoginPanel(), RegisterPanel()],
                        ),
                      ),
                    ],
                  ),
                ),
              );
              if (wide) {
                final formHeight = (constraints.maxHeight - 48)
                    .clamp(520.0, 720.0)
                    .toDouble();
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 980),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Row(
                        children: [
                          Expanded(child: header),
                          const SizedBox(width: 22),
                          Expanded(
                            child: SizedBox(height: formHeight, child: form),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }
              final formHeight = (constraints.maxHeight -
                      keyboard -
                      (compact ? 112 : 304))
                  .clamp(380.0, 560.0)
                  .toDouble();
              return SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: EdgeInsets.fromLTRB(
                  16,
                  compact ? 8 : 16,
                  16,
                  keyboard + 16,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: (constraints.maxHeight - keyboard - 24)
                        .clamp(0.0, double.infinity)
                        .toDouble(),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      header,
                      SizedBox(height: compact ? 12 : 16),
                      SizedBox(height: formHeight, child: form),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _CompactAuthBrand extends StatelessWidget {
  const _CompactAuthBrand();
  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const _BrandMark(size: 48),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            'CoreChat',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ),
      ],
    );
  }
}

class _AuthBrand extends StatelessWidget {
  const _AuthBrand();
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _BrandMark(size: 72),
        const SizedBox(height: 22),
        Text(
          'CoreChat',
          style: Theme.of(context).textTheme.displaySmall?.copyWith(
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Siyah ve deep orange temalı, gerçek zamanlı mesajlaşma.',
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: Colors.white70),
        ),
        const SizedBox(height: 28),
        const Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _FeatureChip(icon: Icons.flash_on, text: 'Canlı mesaj'),
            _FeatureChip(icon: Icons.notifications_active, text: 'Bildirim'),
            _FeatureChip(icon: Icons.attach_file, text: 'Dosya'),
            _FeatureChip(icon: Icons.groups, text: 'Grup'),
          ],
        ),
      ],
    );
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark({this.size = 48});
  final double size;
  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * .22),
      child: Image.asset(
        'assets/icon.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: _orange,
            borderRadius: BorderRadius.circular(size * .22),
          ),
          child: Icon(
            Icons.forum_rounded,
            color: Colors.black,
            size: size * .58,
          ),
        ),
      ),
    );
  }
}

class _FeatureChip extends StatelessWidget {
  const _FeatureChip({required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) {
    return Chip(
      avatar: Icon(icon, size: 18, color: _orange),
      label: Text(text),
      backgroundColor: _surfaceHigh,
      side: const BorderSide(color: _line),
    );
  }
}

enum _AsyncButtonVariant { filled, tonal, outlined, text }

class _AsyncButton extends StatefulWidget {
  const _AsyncButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.variant = _AsyncButtonVariant.filled,
  });

  final String label;
  final IconData icon;
  final Future<void> Function()? onPressed;
  final _AsyncButtonVariant variant;

  @override
  State<_AsyncButton> createState() => _AsyncButtonState();
}

class _AsyncButtonState extends State<_AsyncButton> {
  bool _running = false;

  @override
  Widget build(BuildContext context) {
    final icon = _running
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(widget.icon);
    final label = Text(
      _running ? 'Yükleniyor' : widget.label,
      overflow: TextOverflow.ellipsis,
    );
    final action = _running || widget.onPressed == null ? null : _run;
    return switch (widget.variant) {
      _AsyncButtonVariant.filled => FilledButton.icon(
        onPressed: action,
        icon: icon,
        label: label,
      ),
      _AsyncButtonVariant.tonal => FilledButton.tonalIcon(
        onPressed: action,
        icon: icon,
        label: label,
      ),
      _AsyncButtonVariant.outlined => OutlinedButton.icon(
        onPressed: action,
        icon: icon,
        label: label,
      ),
      _AsyncButtonVariant.text => TextButton.icon(
        onPressed: action,
        icon: icon,
        label: label,
      ),
    };
  }

  Future<void> _run() async {
    setState(() => _running = true);
    try {
      await widget.onPressed?.call();
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }
}

class _AsyncIconButton extends StatefulWidget {
  const _AsyncIconButton({
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.color,
  });

  final IconData icon;
  final Future<void> Function()? onPressed;
  final String? tooltip;
  final Color? color;

  @override
  State<_AsyncIconButton> createState() => _AsyncIconButtonState();
}

class _AsyncIconButtonState extends State<_AsyncIconButton> {
  bool _running = false;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: widget.tooltip,
      onPressed: _running || widget.onPressed == null ? null : _run,
      icon: _running
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(widget.icon, color: widget.color),
    );
  }

  Future<void> _run() async {
    setState(() => _running = true);
    try {
      await widget.onPressed?.call();
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }
}

class LoginPanel extends StatefulWidget {
  const LoginPanel({super.key});
  @override
  State<LoginPanel> createState() => _LoginPanelState();
}

class _LoginPanelState extends State<LoginPanel> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _security = TextEditingController();
  final _botToken = TextEditingController();
  SecurityChallenge? _challenge;
  bool _loadingCode = true;
  bool _obscure = true;
  @override
  void initState() {
    super.initState();
    unawaited(_loadCode());
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _security.dispose();
    _botToken.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    return ListView(
      children: [
        _SecurityPanel(
          loading: _loadingCode,
          challenge: _challenge,
          controller: _security,
          botController: _botToken,
          onRefresh: _loadCode,
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(labelText: 'E-posta'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _password,
          obscureText: _obscure,
          decoration: InputDecoration(
            labelText: 'Şifre',
            suffixIcon: IconButton(
              tooltip: _obscure ? 'Göster' : 'Gizle',
              icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _AsyncButton(
          onPressed: app.busy ? null : _login,
          icon: Icons.login,
          label: 'Giriş yap',
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            _AsyncButton(
              onPressed: _forgotPassword,
              icon: Icons.lock_reset,
              label: 'Şifremi unuttum',
              variant: _AsyncButtonVariant.text,
            ),
            _AsyncButton(
              onPressed: _resetPassword,
              icon: Icons.password,
              label: 'Token ile yenile',
              variant: _AsyncButtonVariant.text,
            ),
            _AsyncButton(
              onPressed: _confirmEmail,
              icon: Icons.verified,
              label: 'E-posta onayla',
              variant: _AsyncButtonVariant.text,
            ),
            _AsyncButton(
              onPressed: _resendVerification,
              icon: Icons.mark_email_read,
              label: 'Doğrulama gönder',
              variant: _AsyncButtonVariant.text,
            ),
          ],
        ),
        if (app.error != null) _InlineError(app.error!),
      ],
    );
  }

  Future<void> _loadCode() async {
    setState(() => _loadingCode = true);
    try {
      final challenge = await AppScope.read(context).api.securityCode('login');
      if (!mounted) return;
      setState(() {
        _challenge = challenge.data;
        _security.clear();
      });
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _loadingCode = false);
    }
  }

  Future<void> _login() async {
    if (_email.text.trim().isEmpty || _password.text.isEmpty) {
      showAppSnack(context, 'E-posta ve şifre gerekli.', isError: true);
      return;
    }
    if ((_challenge?.needsBotToken ?? false) && _botToken.text.trim().isEmpty) {
      showAppSnack(context, 'Turnstile token gerekli.', isError: true);
      return;
    }
    if (!(_challenge?.needsBotToken ?? false) &&
        _security.text.trim().isEmpty) {
      showAppSnack(context, 'Güvenlik kodu gerekli.', isError: true);
      return;
    }
    try {
      await AppScope.read(context).login(
        email: _email.text.trim(),
        password: _password.text,
        securityCode: _security.text.trim(),
        botToken: _botToken.text.trim().isEmpty ? null : _botToken.text.trim(),
      );
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
      await _loadCode();
    }
  }

  Future<void> _forgotPassword() async {
    final email = await _emailDialog(context, title: 'Şifre yenileme');
    if (email == null || !mounted) return;
    await _authCodeAction(
      purpose: 'forgot-password',
      action: (code, bot) =>
          AppScope.read(context).api.forgotPassword(email, code, botToken: bot),
    );
  }

  Future<void> _resendVerification() async {
    final email = await _emailDialog(context, title: 'Doğrulama e-postası');
    if (email == null || !mounted) return;
    await _authCodeAction(
      purpose: 'resend-verification',
      action: (code, bot) => AppScope.read(
        context,
      ).api.resendVerification(email, code, botToken: bot),
    );
  }

  Future<void> _resetPassword() async {
    final token = TextEditingController();
    final password = TextEditingController();
    final confirm = TextEditingController();
    final values = await showDialog<(String, String, String)>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Şifre yenile'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: token,
              decoration: const InputDecoration(labelText: 'E-postadaki token'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: password,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Yeni şifre'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: confirm,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Yeni şifre tekrar'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, (
              token.text.trim(),
              password.text,
              confirm.text,
            )),
            child: const Text('Yenile'),
          ),
        ],
      ),
    );
    if (values == null || !mounted) return;
    await _authCodeAction(
      purpose: 'reset-password',
      action: (code, bot) => AppScope.read(context).api.resetPassword(
        token: values.$1,
        password: values.$2,
        confirmPassword: values.$3,
        securityCode: code,
        botToken: bot,
      ),
    );
  }

  Future<void> _confirmEmail() async {
    final token = await _textDialog(
      context,
      title: 'E-posta doğrula',
      label: 'Doğrulama tokenı',
    );
    if (token == null || !mounted) return;
    try {
      final result = await AppScope.read(
        context,
      ).api.confirmEmail(token.trim());
      if (mounted) showAppSnack(context, result.message);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _authCodeAction({
    required String purpose,
    required Future<ApiResult<void>> Function(String code, String? botToken)
    action,
  }) async {
    try {
      final challenge = await AppScope.read(context).api.securityCode(purpose);
      if (!mounted) return;
      final code = await _codeDialog(context, challenge.data);
      if (code == null || !mounted) return;
      final result = await action(code.$1, code.$2);
      if (mounted) showAppSnack(context, result.message);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }
}

class RegisterPanel extends StatefulWidget {
  const RegisterPanel({super.key});
  @override
  State<RegisterPanel> createState() => _RegisterPanelState();
}

class _RegisterPanelState extends State<RegisterPanel> {
  final _name = TextEditingController();
  final _nickname = TextEditingController();
  final _age = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _security = TextEditingController();
  final _botToken = TextEditingController();
  String _gender = 'Belirtmek istemiyorum';
  UploadFile? _photo;
  SecurityChallenge? _challenge;
  bool _loadingCode = true;
  bool _submitting = false;
  @override
  void initState() {
    super.initState();
    unawaited(_loadCode());
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _nickname,
      _age,
      _email,
      _password,
      _confirm,
      _security,
      _botToken,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        _SecurityPanel(
          loading: _loadingCode,
          challenge: _challenge,
          controller: _security,
          botController: _botToken,
          onRefresh: _loadCode,
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _name,
          decoration: const InputDecoration(labelText: 'Ad'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _nickname,
          decoration: const InputDecoration(labelText: 'Nick name'),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _age,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Yaş'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _gender,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Cinsiyet'),
                items: const [
                  DropdownMenuItem(value: 'Kadin', child: Text('Kadın')),
                  DropdownMenuItem(value: 'Erkek', child: Text('Erkek')),
                  DropdownMenuItem(
                    value: 'Belirtmek istemiyorum',
                    child: Text('Belirtmek istemiyorum'),
                  ),
                ],
                onChanged: (value) =>
                    setState(() => _gender = value ?? _gender),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(labelText: 'E-posta'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _password,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Şifre'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _confirm,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Şifre tekrar'),
        ),
        const SizedBox(height: 12),
        _AsyncButton(
          onPressed: _pickPhoto,
          icon: Icons.photo_camera,
          label: _photo == null ? 'Profil fotoğrafı seç' : _photo!.name,
          variant: _AsyncButtonVariant.outlined,
        ),
        const SizedBox(height: 16),
        _AsyncButton(
          onPressed: _submitting ? null : _register,
          icon: Icons.person_add_alt_1,
          label: 'Hesap oluştur',
        ),
      ],
    );
  }

  Future<void> _loadCode() async {
    setState(() => _loadingCode = true);
    try {
      final challenge = await AppScope.read(
        context,
      ).api.securityCode('register');
      if (!mounted) return;
      setState(() {
        _challenge = challenge.data;
        _security.clear();
      });
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _loadingCode = false);
    }
  }

  Future<void> _pickPhoto() async {
    final file = await pickUpload(type: FileType.image);
    if (file != null) setState(() => _photo = file);
  }

  Future<void> _register() async {
    final photo = _photo;
    final age = int.tryParse(_age.text.trim());
    if (_name.text.trim().isEmpty ||
        _email.text.trim().isEmpty ||
        _password.text.isEmpty ||
        _confirm.text.isEmpty) {
      showAppSnack(
        context,
        'Ad, e-posta ve şifre alanları gerekli.',
        isError: true,
      );
      return;
    }
    if (age == null || age < 13 || age > 120) {
      showAppSnack(context, 'Yaş 13 ile 120 arasında olmalı.', isError: true);
      return;
    }
    if (_password.text != _confirm.text) {
      showAppSnack(context, 'Şifreler aynı değil.', isError: true);
      return;
    }
    if ((_challenge?.needsBotToken ?? false) && _botToken.text.trim().isEmpty) {
      showAppSnack(context, 'Turnstile token gerekli.', isError: true);
      return;
    }
    if (!(_challenge?.needsBotToken ?? false) &&
        _security.text.trim().isEmpty) {
      showAppSnack(context, 'Güvenlik kodu gerekli.', isError: true);
      return;
    }
    if (photo == null) {
      showAppSnack(context, 'Profil fotoğrafı gerekli.', isError: true);
      return;
    }
    setState(() => _submitting = true);
    try {
      final result = await AppScope.read(context).api.register(
        name: _name.text.trim(),
        nickname: _nickname.text.trim().isEmpty ? null : _nickname.text.trim(),
        age: _age.text.trim(),
        gender: _gender,
        email: _email.text.trim(),
        password: _password.text,
        confirmPassword: _confirm.text,
        profilePhoto: photo,
        securityCode: _security.text.trim(),
        botToken: _botToken.text.trim().isEmpty ? null : _botToken.text.trim(),
      );
      if (mounted) showAppSnack(context, result.message);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
      await _loadCode();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class _SecurityPanel extends StatelessWidget {
  const _SecurityPanel({
    required this.loading,
    required this.challenge,
    required this.controller,
    required this.botController,
    required this.onRefresh,
  });
  final bool loading;
  final SecurityChallenge? challenge;
  final TextEditingController controller;
  final TextEditingController botController;
  final Future<void> Function() onRefresh;
  @override
  Widget build(BuildContext context) {
    final needsBot = challenge?.needsBotToken ?? false;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.verified_user, color: _orange),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  loading
                      ? 'Güvenlik kodu hazırlanıyor'
                      : 'Güvenlik doğrulaması',
                ),
              ),
              _AsyncIconButton(
                tooltip: 'Yenile',
                onPressed: loading ? null : onRefresh,
                icon: Icons.refresh,
              ),
            ],
          ),
          if (!loading && !needsBot) ...[
            Text(
              'Kod: ${challenge?.code ?? '-'}',
              style: const TextStyle(
                color: _orange,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: controller,
              decoration: const InputDecoration(labelText: 'Güvenlik kodu'),
            ),
          ],
          if (!loading && needsBot) ...[
            Text('Turnstile etkin. Site key: ${challenge?.siteKey ?? '-'}'),
            const SizedBox(height: 8),
            TextField(
              controller: botController,
              decoration: const InputDecoration(labelText: 'Turnstile token'),
            ),
          ],
        ],
      ),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    final pages = <_NavPage>[
      const _NavPage(
        icon: Icons.chat_bubble_outline,
        selected: Icons.chat_bubble,
        label: 'Sohbetler',
        child: DashboardPage(),
      ),
      const _NavPage(
        icon: Icons.search,
        selected: Icons.manage_search,
        label: 'Ara',
        child: SearchPage(),
      ),
      const _NavPage(
        icon: Icons.person_outline,
        selected: Icons.person,
        label: 'Profil',
        child: ProfilePage(),
      ),
      if (app.user?.canUseAdmin ?? false)
        const _NavPage(
          icon: Icons.admin_panel_settings_outlined,
          selected: Icons.admin_panel_settings,
          label: 'Admin',
          child: AdminPage(),
        ),
    ];
    _index = _index.clamp(0, pages.length - 1).toInt();
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 920;
        final body = IndexedStack(
          index: _index,
          children: pages.map((p) => p.child).toList(),
        );
        if (wide) {
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  NavigationRail(
                    backgroundColor: Colors.black,
                    selectedIndex: _index,
                    onDestinationSelected: (value) =>
                        setState(() => _index = value),
                    labelType: NavigationRailLabelType.all,
                    leading: const Padding(
                      padding: EdgeInsets.only(bottom: 18),
                      child: _BrandMark(size: 42),
                    ),
                    destinations: [
                      for (final page in pages)
                        NavigationRailDestination(
                          icon: Icon(page.icon),
                          selectedIcon: Icon(page.selected),
                          label: Text(page.label),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1, color: _line),
                  Expanded(
                    child: Column(
                      children: [
                        const _ActiveCallInlineBar(),
                        Expanded(child: body),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                const _ActiveCallInlineBar(),
                Expanded(child: body),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: (value) => setState(() => _index = value),
            destinations: [
              for (final page in pages)
                NavigationDestination(
                  icon: Icon(page.icon),
                  selectedIcon: Icon(page.selected),
                  label: page.label,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _NavPage {
  const _NavPage({
    required this.icon,
    required this.selected,
    required this.label,
    required this.child,
  });
  final IconData icon;
  final IconData selected;
  final String label;
  final Widget child;
}

class _ActiveCallInlineBar extends StatelessWidget {
  const _ActiveCallInlineBar();

  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    final session = app.voiceCall;
    if (session == null) return const SizedBox.shrink();
    final roomCall = app.voiceCallRoomId != null || session.roomId != null;
    return AnimatedBuilder(
      animation: session,
      builder: (context, _) => Material(
        color: _surfaceHigh,
        child: InkWell(
          onTap: () => unawaited(openActiveCallPage(context)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(roomCall ? Icons.groups_2 : Icons.call, color: _orange),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        app.voiceCallTitle ?? 'Aktif arama',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      Text(
                        session.status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: session.muted ? 'Mikrofonu aç' : 'Mikrofonu kapat',
                  onPressed: session.error == null
                      ? () => unawaited(session.toggleMute())
                      : null,
                  icon: Icon(session.muted ? Icons.mic_off : Icons.mic),
                ),
                IconButton.filledTonal(
                  tooltip: roomCall ? 'Odadan ayrıl' : 'Aramayı kapat',
                  onPressed: () => unawaited(app.endActiveVoiceCall()),
                  icon: const Icon(Icons.call_end),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});
  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    final dashboard = app.dashboard;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const _BrandMark(size: 28),
            const SizedBox(width: 10),
            const Text('CoreChat'),
            const SizedBox(width: 10),
            ValueListenableBuilder<bool>(
              valueListenable: app.realtime.connected,
              builder: (context, connected, _) => Tooltip(
                message: connected
                    ? 'Gerçek zamanlı bağlantı açık'
                    : 'Bağlantı yeniden kuruluyor',
                child: Icon(
                  connected ? Icons.circle : Icons.circle_outlined,
                  size: 12,
                  color: connected ? Colors.greenAccent : Colors.white38,
                ),
              ),
            ),
          ],
        ),
        actions: [
          _AsyncIconButton(
            tooltip: 'Yenile',
            onPressed: () => app.refreshDashboard(),
            icon: Icons.refresh,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _createGroup(context),
        icon: const Icon(Icons.group_add),
        label: const Text('Grup'),
      ),
      body: RefreshIndicator(
        onRefresh: () => app.refreshDashboard(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: [
            _MetricStrip(
              unread: dashboard.unreadTotal,
              contacts: dashboard.contacts.length,
              groups: dashboard.groups.length,
            ),
            if (app.error != null) _InlineError(app.error!),
            if (dashboard.invitations.isNotEmpty) ...[
              const _SectionTitle('Davetler'),
              for (final invite in dashboard.invitations)
                _InviteTile(invite: invite),
              const SizedBox(height: 12),
            ],
            ExpansionTile(
              initiallyExpanded: true,
              leading: const Icon(Icons.people, color: _orange),
              title: const Text('Kişiler'),
              subtitle: Text('${dashboard.contacts.length} konuşma'),
              children: [
                if (dashboard.contacts.isEmpty)
                  const _EmptyState(
                    icon: Icons.chat,
                    text:
                        'Henüz konuşma yok. Arama sekmesinden kişi bulabilirsin.',
                  ),
                for (final contact in dashboard.contacts)
                  _UserTile(
                    user: contact,
                    trailing: _UnreadBadge(count: contact.unread),
                    onTap: () => openDirect(context, contact),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              initiallyExpanded: true,
              leading: const Icon(Icons.groups, color: _orange),
              title: const Text('Gruplarım'),
              subtitle: Text('${dashboard.groups.length} grup'),
              children: [
                if (dashboard.groups.isEmpty)
                  const _EmptyState(
                    icon: Icons.groups,
                    text: 'Henüz grup yok. Yeni grup oluşturabilirsin.',
                  ),
                for (final group in dashboard.groups)
                  _GroupTile(
                    group: group,
                    onTap: () => openGroup(context, group),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createGroup(BuildContext context) async {
    final name = TextEditingController();
    UploadFile? photo;
    try {
      final created = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            title: const Text('Yeni grup'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Grup adı'),
                ),
                const SizedBox(height: 12),
                _AsyncButton(
                  onPressed: () async {
                    final picked = await pickUpload(type: FileType.image);
                    if (picked != null) setState(() => photo = picked);
                  },
                  icon: Icons.image,
                  label: photo?.name ?? 'Fotoğraf seç',
                  variant: _AsyncButtonVariant.outlined,
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Vazgeç'),
              ),
              _AsyncButton(
                onPressed: () async {
                  if (name.text.trim().isEmpty) {
                    showAppSnack(context, 'Grup adı gerekli.', isError: true);
                    return;
                  }
                  try {
                    final app = AppScope.read(context);
                    await app.api.createGroup(name.text.trim(), photo: photo);
                    await app.reconnectRealtimeChannels();
                    if (dialogContext.mounted)
                      Navigator.pop(dialogContext, true);
                  } catch (ex) {
                    if (context.mounted)
                      showAppSnack(context, messageOf(ex), isError: true);
                  }
                },
                icon: Icons.done,
                label: 'Oluştur',
              ),
            ],
          ),
        ),
      );
      if (created == true && context.mounted) {
        await AppScope.read(context).refreshDashboard();
      }
    } finally {
      name.dispose();
    }
  }
}

class _MetricStrip extends StatelessWidget {
  const _MetricStrip({
    required this.unread,
    required this.contacts,
    required this.groups,
  });
  final int unread;
  final int contacts;
  final int groups;
  @override
  Widget build(BuildContext context) {
    final metrics = [
      _Metric(
        icon: Icons.mark_chat_unread,
        label: 'Okunmamış',
        value: '$unread',
      ),
      _Metric(icon: Icons.people, label: 'Kişi', value: '$contacts'),
      _Metric(icon: Icons.groups, label: 'Grup', value: '$groups'),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 430) {
          return Column(
            children: [
              for (final metric in metrics) ...[
                metric,
                if (metric != metrics.last) const SizedBox(height: 10),
              ],
            ],
          );
        }
        return Row(
          children: [
            for (final metric in metrics) ...[
              Expanded(child: metric),
              if (metric != metrics.last) const SizedBox(width: 10),
            ],
          ],
        );
      },
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(icon, color: _orange),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 18,
                    ),
                  ),
                  Text(
                    label,
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _query = TextEditingController();
  Timer? _timer;
  List<AppUser> _results = const [];
  bool _loading = false;
  int _searchGeneration = 0;
  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Kullanıcı ara')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _query,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              labelText: 'Ad, nick veya CORE kodu',
            ),
            onChanged: _onChanged,
          ),
          const SizedBox(height: 14),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _results.isEmpty)
            const _EmptyState(
              icon: Icons.manage_search,
              text: 'Arama için en az 3 karakter yaz.',
            ),
          for (final user in _results)
            _UserTile(
              user: user,
              trailing: Wrap(
                spacing: 4,
                children: [
                  _AsyncIconButton(
                    tooltip: user.isFriend
                        ? 'Arkadaşlardan çıkar'
                        : 'Arkadaş ekle',
                    icon: user.isFriend
                        ? Icons.person_remove
                        : Icons.person_add,
                    onPressed: () => _toggleFriend(user),
                  ),
                  IconButton(
                    tooltip: 'Mesaj gönder',
                    icon: const Icon(Icons.chat),
                    onPressed: () => openDirect(context, user),
                  ),
                ],
              ),
              onTap: () => openDirect(context, user),
            ),
        ],
      ),
    );
  }

  void _onChanged(String value) {
    _timer?.cancel();
    final generation = ++_searchGeneration;
    _timer = Timer(const Duration(milliseconds: 320), () async {
      if (!mounted || generation != _searchGeneration) return;
      if (value.trim().length < 3) {
        setState(() => _results = const []);
        return;
      }
      setState(() => _loading = true);
      try {
        final results = await AppScope.read(
          context,
        ).api.searchUsers(value.trim());
        if (mounted && generation == _searchGeneration) {
          setState(() => _results = results);
        }
      } catch (ex) {
        if (mounted) showAppSnack(context, messageOf(ex), isError: true);
      } finally {
        if (mounted && generation == _searchGeneration) {
          setState(() => _loading = false);
        }
      }
    });
  }

  Future<void> _toggleFriend(AppUser user) async {
    try {
      if (user.isFriend) {
        await AppScope.read(context).api.removeFriend(user.coreCode);
      } else {
        await AppScope.read(context).api.addFriend(user.coreCode);
      }
      if (mounted) {
        _onChanged(_query.text);
        unawaited(AppScope.read(context).refreshDashboard(silent: true));
      }
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }
}

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});
  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final _nickname = TextEditingController();
  int? _nicknameUserId;
  @override
  void dispose() {
    _nickname.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    final user = app.user;
    if (user == null) return const SizedBox.shrink();
    if (_nicknameUserId != user.id) {
      _nicknameUserId = user.id;
      _nickname.text = user.nickname ?? '';
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Profil')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  AuthAvatar(user: user, radius: 34),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          user.shownName,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 4),
                        SelectableText(
                          user.coreCode,
                          style: const TextStyle(color: _orange),
                        ),
                        if (user.email != null)
                          Text(
                            user.email!,
                            style: const TextStyle(color: Colors.white60),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          const _SectionTitle('Hesap'),
          TextField(
            controller: _nickname,
            decoration: const InputDecoration(labelText: 'Nick name'),
          ),
          const SizedBox(height: 10),
          _AsyncButton(
            onPressed: _saveNickname,
            icon: Icons.save,
            label: 'Nick name kaydet',
          ),
          const SizedBox(height: 10),
          _AsyncButton(
            onPressed: _changePhoto,
            icon: Icons.photo_camera,
            label: 'Profil fotoğrafı değiştir',
            variant: _AsyncButtonVariant.outlined,
          ),
          const SizedBox(height: 10),
          _AsyncButton(
            onPressed: _changeRingtone,
            icon: Icons.music_note,
            label: 'Zil sesi yükle',
            variant: _AsyncButtonVariant.outlined,
          ),
          const SizedBox(height: 10),
          _AsyncButton(
            onPressed: () => _changePassword(context),
            icon: Icons.lock,
            label: 'Şifre değiştir',
            variant: _AsyncButtonVariant.outlined,
          ),
          const SizedBox(height: 20),
          _AsyncButton(
            onPressed: app.logout,
            icon: Icons.logout,
            label: 'Çıkış yap',
            variant: _AsyncButtonVariant.tonal,
          ),
        ],
      ),
    );
  }

  Future<void> _saveNickname() async {
    try {
      await AppScope.read(context).api.updateNickname(_nickname.text.trim());
      if (mounted) {
        await AppScope.read(context).refreshMe();
        showAppSnack(context, 'Nick name güncellendi.');
      }
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _changePhoto() async {
    final file = await pickUpload(type: FileType.image);
    if (file == null || !mounted) return;
    try {
      await AppScope.read(context).api.updateProfilePhoto(file);
      if (mounted) {
        await AppScope.read(context).refreshMe();
        showAppSnack(context, 'Profil fotoğrafı güncellendi.');
      }
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _changeRingtone() async {
    final file = await pickUpload(type: FileType.audio);
    if (file == null || !mounted) return;
    try {
      await AppScope.read(context).api.updateRingtone(file);
      if (mounted) showAppSnack(context, 'Zil sesi güncellendi.');
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }
}

class AdminPage extends StatefulWidget {
  const AdminPage({super.key});
  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  final _search = TextEditingController();
  AdminPanelData? _data;
  bool _loading = true;
  bool _actionBusy = false;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final actor = AppScope.watch(context).user;
    final data = _data;
    return Scaffold(
      appBar: AppBar(title: const Text('Yönetim')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                labelText: 'Kullanıcı ara',
                suffixIcon: _AsyncIconButton(
                  onPressed: _load,
                  icon: Icons.arrow_forward,
                ),
              ),
              onSubmitted: (_) => _load(),
            ),
            const SizedBox(height: 16),
            if (_loading) const LinearProgressIndicator(),
            ExpansionTile(
              initiallyExpanded: true,
              leading: const Icon(Icons.report, color: _orange),
              title: const Text('Açık bildirimler'),
              subtitle: Text('${data?.reports.length ?? 0} kayıt'),
              children: [
                if (data?.reports.isEmpty ?? true)
                  const _EmptyState(
                    icon: Icons.verified,
                    text: 'Açık bildirim yok.',
                  ),
                for (final report in data?.reports ?? const <UserReport>[])
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.report, color: _orange),
                      title: Text(
                        '${report.reportedUser.shownName} bildirildi',
                      ),
                      subtitle: Text(report.reason),
                      trailing: PopupMenuButton<String>(
                        enabled: !_actionBusy,
                        onSelected: (value) {
                          if (value == 'resolve') unawaited(_resolve(report));
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(
                            value: 'resolve',
                            child: Text('Çözüldü olarak işaretle'),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            ExpansionTile(
              initiallyExpanded: true,
              leading: const Icon(Icons.people_alt, color: _orange),
              title: const Text('Kullanıcılar'),
              subtitle: Text('${data?.users.length ?? 0} kullanıcı'),
              children: [
                if (data?.users.isEmpty ?? true)
                  const _EmptyState(
                    icon: Icons.people_outline,
                    text: 'Kullanıcı bulunamadı.',
                  ),
                for (final user in data?.users ?? const <AppUser>[])
                  _UserTile(
                    user: user,
                    subtitle:
                        '${user.email ?? user.coreCode} • ${user.adminRoleLabel}',
                    trailing: _adminMenu(actor, user),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _adminMenu(AppUser? actor, AppUser user) {
    final canModerate = _canModerateUser(actor, user);
    final canPromote = _canPromoteUser(actor, user);
    final entries = <PopupMenuEntry<String>>[
      if (canModerate)
        PopupMenuItem(
          value: user.isBanned ? 'unban' : 'ban',
          child: Text(user.isBanned ? 'Engeli kaldır' : 'Banla'),
        ),
      if (canModerate)
        const PopupMenuItem(value: 'delete', child: Text('Hesabı sil')),
      if (canPromote)
        const PopupMenuItem(value: 'promote', child: Text('Admin yap')),
      if (!canModerate && !canPromote)
        const PopupMenuItem<String>(enabled: false, child: Text('Yetki yok')),
    ];
    return PopupMenuButton<String>(
      enabled: !_actionBusy,
      onSelected: (value) => _adminAction(value, user),
      itemBuilder: (context) => entries,
    );
  }

  Future<void> _load() async {
    if (!mounted) return;
    final actor = AppScope.read(context).user;
    if (actor?.canUseAdmin != true) {
      setState(() {
        _data = const AdminPanelData();
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    try {
      final data = await AppScope.read(
        context,
      ).api.adminPanel(query: _search.text.trim());
      if (mounted) setState(() => _data = data);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resolve(UserReport report) async {
    final note = await _textDialog(
      context,
      title: 'Bildirim notu',
      label: 'Not',
    );
    if (note == null || !mounted) return;
    try {
      await AppScope.read(context).api.resolveReport(report.id, note);
      await _load();
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _adminAction(String action, AppUser user) async {
    if (!mounted || _actionBusy) return;
    final actor = AppScope.read(context).user;
    final moderationAction =
        action == 'ban' || action == 'unban' || action == 'delete';
    if (moderationAction && !_canModerateUser(actor, user)) {
      showAppSnack(context, 'Bu kullanıcı için yetkin yok.', isError: true);
      return;
    }
    if (action == 'promote' && !_canPromoteUser(actor, user)) {
      showAppSnack(context, 'Bu kullanıcı admin yapılamaz.', isError: true);
      return;
    }
    setState(() => _actionBusy = true);
    try {
      final api = AppScope.read(context).api;
      if (action == 'ban') {
        final reason = await _textDialog(
          context,
          title: 'Ban nedeni',
          label: 'Neden',
        );
        if (reason == null) return;
        await api.banUser(user.id, reason);
      } else if (action == 'unban') {
        await api.unbanUser(user.id);
      } else if (action == 'delete') {
        final ok = await confirm(context, 'Bu hesabı silmek istiyor musun?');
        if (ok != true) return;
        await api.deleteUser(user.id);
      } else if (action == 'promote' && user.email != null) {
        await api.promote(user.email!);
      }
      await _load();
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }
}

class DirectChatPage extends StatefulWidget {
  const DirectChatPage({super.key, required this.user});
  final AppUser user;
  @override
  State<DirectChatPage> createState() => _DirectChatPageState();
}

class _DirectChatPageState extends State<DirectChatPage> {
  DirectThread? _thread;
  List<ChatMessage> _messages = const [];
  StreamSubscription<RealtimeMessageChange>? _sub;
  late CoreChatController _app;
  bool _loading = true;
  bool _loadingMore = false;
  bool _sending = false;
  bool _menuBusy = false;
  @override
  void initState() {
    super.initState();
    _app = AppScope.read(context);
    _app.setActiveDirect(widget.user.coreCode);
    _sub = _app.realtimeChanges.listen((change) {
      if (change.matchesDirect(widget.user.coreCode))
        unawaited(_load(silent: true));
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _app.setActiveDirect(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    final thread = _thread;
    final chatUser = thread?.user ?? widget.user;
    final isBlocked = thread?.isBlocked ?? false;
    final isFriend =
        chatUser.isFriend ||
        app.dashboard.friends.any((user) => user.coreCode == chatUser.coreCode);
    final activeCall = app.voiceCall;
    final callingThisUser = activeCall?.directCode == chatUser.coreCode;
    final callBusyElsewhere = activeCall != null && !callingThisUser;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            AuthAvatar(user: chatUser, radius: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(chatUser.shownName, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        actions: [
          _AsyncIconButton(
            tooltip: callingThisUser
                ? 'Aramayı kapat'
                : callBusyElsewhere
                ? 'Aktif arama var'
                : 'Sesli ara',
            icon: callingThisUser ? Icons.call_end : Icons.call,
            color: callingThisUser ? Colors.redAccent : null,
            onPressed: callingThisUser
                ? app.endActiveVoiceCall
                : (isBlocked || callBusyElsewhere ? null : _startDirectCall),
          ),
          PopupMenuButton<String>(
            enabled: !_menuBusy,
            onSelected: _menu,
            itemBuilder: (context) => [
              if (isBlocked)
                const PopupMenuItem(
                  value: 'unblock',
                  child: Text('Engeli kaldır'),
                )
              else ...[
                PopupMenuItem(
                  value: isFriend ? 'removeFriend' : 'friend',
                  child: Text(
                    isFriend ? 'Arkadaşlıktan çıkar' : 'Arkadaş ekle',
                  ),
                ),
                const PopupMenuItem(value: 'block', child: Text('Engelle')),
              ],
              const PopupMenuItem(value: 'report', child: Text('Şikayet et')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          const _ActiveCallInlineBar(),
          if (_loading) const LinearProgressIndicator(),
          if (thread?.isBlocked ?? false)
            const MaterialBanner(
              content: Text(
                'Bu konuşmada engel var. Mesaj gönderimi kısıtlı olabilir.',
              ),
              actions: [SizedBox.shrink()],
            ),
          Expanded(
            child: MessageList(
              messages: _messages,
              onLoadMore: thread?.hasMore == true && !_loadingMore
                  ? _loadMore
                  : null,
              onDelete: _deleteMessage,
            ),
          ),
          Composer(sending: _sending, onSend: _send),
        ],
      ),
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!mounted) return;
    if (!silent) setState(() => _loading = true);
    try {
      final thread = await AppScope.read(
        context,
      ).api.directThread(widget.user.coreCode);
      if (!mounted) return;
      setState(() {
        _thread = thread;
        _messages = thread.messages;
      });
      final last = thread.messages
          .where((m) => m.senderId != AppScope.read(context).user?.id)
          .map((m) => m.id)
          .fold(0, (a, b) => a > b ? a : b);
      if (last > 0)
        unawaited(
          ignoreFuture(
            AppScope.read(
              context,
            ).api.markDirectRead(widget.user.coreCode, last),
            'Direct read receipt skipped',
          ),
        );
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted && !silent) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (!mounted) return;
    final before = _thread?.nextBeforeId;
    if (before == null) return;
    setState(() => _loadingMore = true);
    try {
      final older = await AppScope.read(
        context,
      ).api.directThread(widget.user.coreCode, beforeId: before);
      if (mounted) {
        setState(() {
          _thread = older;
          _messages = [...older.messages, ..._messages];
        });
      }
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _send(String text, UploadFile? file) async {
    if (!mounted) return;
    setState(() => _sending = true);
    try {
      final sent = await AppScope.read(context).api.sendMessage(
        receiverCode: widget.user.coreCode,
        content: text,
        attachment: file,
      );
      if (mounted) setState(() => _messages = [..._messages, sent]);
      unawaited(AppScope.read(context).refreshDashboard(silent: true));
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _deleteMessage(ChatMessage message) async {
    if (!mounted) return;
    try {
      await AppScope.read(context).api.deleteMessage(message.id);
      if (mounted)
        setState(
          () => _messages = _messages.where((m) => m.id != message.id).toList(),
        );
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _startDirectCall() async {
    if (!mounted) return;
    try {
      final chatUser = _thread?.user ?? widget.user;
      final app = AppScope.read(context);
      await app.startDirectVoiceCall(chatUser);
      if (!mounted) return;
      await openActiveCallPage(context);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _menu(String value) async {
    if (!mounted) return;
    final api = AppScope.read(context).api;
    setState(() => _menuBusy = true);
    try {
      if (value == 'friend') {
        await api.addFriend(widget.user.coreCode);
      } else if (value == 'removeFriend') {
        await api.removeFriend(widget.user.coreCode);
      } else if (value == 'block') {
        await api.block(widget.user.coreCode);
      } else if (value == 'unblock') {
        await api.unblock(widget.user.coreCode);
      } else if (value == 'report') {
        final reason = await _textDialog(
          context,
          title: 'Şikayet nedeni',
          label: 'Neden',
        );
        if (reason == null) return;
        final evidence = await pickUpload(type: FileType.image);
        if (evidence == null) return;
        await api.reportUser(
          code: widget.user.coreCode,
          reason: reason,
          evidence: evidence,
        );
      }
      if (mounted) {
        showAppSnack(context, 'İşlem tamamlandı.');
        unawaited(_load());
        unawaited(AppScope.read(context).refreshDashboard(silent: true));
      }
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _menuBusy = false);
    }
  }
}

class CallSessionPage extends StatefulWidget {
  const CallSessionPage._({
    required this.title,
    required this.icon,
    required _CallSessionKind kind,
    this.peer,
    this.incomingSignal,
    this.room,
  }) : _kind = kind;

  factory CallSessionPage.direct({required AppUser peer}) => CallSessionPage._(
    title: '${peer.shownName} ile arama',
    icon: Icons.call,
    kind: _CallSessionKind.direct,
    peer: peer,
  );

  factory CallSessionPage.incoming({required DirectCallSignal signal}) =>
      CallSessionPage._(
        title: '${signal.peerName ?? signal.peerCode} arıyor',
        icon: Icons.call,
        kind: _CallSessionKind.incoming,
        incomingSignal: signal,
      );

  factory CallSessionPage.group({required VoiceRoom room}) => CallSessionPage._(
    title: room.name,
    icon: Icons.mic,
    kind: _CallSessionKind.group,
    room: room,
  );

  const CallSessionPage.active()
    : title = 'Aktif arama',
      icon = Icons.call,
      _kind = _CallSessionKind.active,
      peer = null,
      incomingSignal = null,
      room = null;

  final String title;
  final IconData icon;
  final _CallSessionKind _kind;
  final AppUser? peer;
  final DirectCallSignal? incomingSignal;
  final VoiceRoom? room;

  @override
  State<CallSessionPage> createState() => _CallSessionPageState();
}

enum _CallSessionKind { active, direct, incoming, group }

class _CallSessionPageState extends State<CallSessionPage>
    with WidgetsBindingObserver {
  late final CoreChatController _app;
  late final VoiceCallSession _fallbackSession;
  VoiceCallSession get _session => _app.voiceCall ?? _fallbackSession;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _app = AppScope.read(context);
    _fallbackSession = VoiceCallSession(_app.realtime);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _fallbackSession.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      final session = _app.voiceCall;
      if (session != null) unawaited(session.ensureMicrophoneActive());
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    const canLeave = true;
    return PopScope(
      canPop: canLeave,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: canLeave,
          title: Text(app.voiceCallTitle ?? widget.title),
        ),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 430),
                child: AnimatedBuilder(
                  animation: _session,
                  builder: (context, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 112,
                        height: 112,
                        decoration: BoxDecoration(
                          color: _session.error == null && _session.started
                              ? _orange.withOpacity(0.18)
                              : _surfaceHigh,
                          shape: BoxShape.circle,
                          border: Border.all(color: _orange),
                        ),
                        child: Icon(widget.icon, color: _orange, size: 48),
                      ),
                      const SizedBox(height: 22),
                      Text(
                        _session.status,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    if (_session.error == null &&
                        (_session.status.contains('hazırlan') ||
                            _session.status.contains('katılıyor'))) ...[
                      const SizedBox(height: 18),
                      const LinearProgressIndicator(),
                    ],
                    if (_session.error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _session.error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.redAccent),
                      ),
                    ],
                    if (_session.participants.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      for (final participant in _session.participants)
                        _VoiceVolumeTile(
                          session: _session,
                          participant: participant,
                        ),
                    ],
                    const SizedBox(height: 24),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        _AsyncButton(
                          onPressed: _session.error == null
                              ? _session.toggleMute
                              : null,
                          icon: _session.muted ? Icons.mic_off : Icons.mic,
                          label: _session.muted
                              ? 'Mikrofon kapalı'
                              : 'Mikrofon',
                          variant: _AsyncButtonVariant.outlined,
                        ),
                        _AsyncButton(
                          onPressed: _finish,
                          icon: Icons.call_end,
                          label:
                              (_app.voiceCallRoomId != null ||
                                  _session.roomId != null)
                              ? 'Odadan ayrıl'
                              : 'Kapat',
                          variant: _AsyncButtonVariant.tonal,
                        ),
                      ],
                    ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _start() async {
    if (_app.hasActiveVoiceCall || widget._kind == _CallSessionKind.active) {
      return;
    }
    try {
      if (widget._kind == _CallSessionKind.direct && widget.peer != null) {
        await _app.startDirectVoiceCall(widget.peer!);
      } else if (widget._kind == _CallSessionKind.incoming &&
          widget.incomingSignal != null) {
        await _app.answerIncomingVoiceCall(widget.incomingSignal!);
      } else if (widget._kind == _CallSessionKind.group &&
          widget.room != null) {
        await _app.joinVoiceRoom(widget.room!);
      }
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _finish() async {
    if (_closing) return;
    if (mounted) setState(() => _closing = true);
    try {
      await _app.endActiveVoiceCall();
    } catch (ex) {
      debugPrint('Call disconnect skipped: $ex');
    } finally {
      if (mounted) Navigator.pop(context);
    }
  }
}

class _VoiceVolumeTile extends StatelessWidget {
  const _VoiceVolumeTile({required this.session, required this.participant});
  final VoiceCallSession session;
  final VoiceRoomParticipant participant;

  @override
  Widget build(BuildContext context) {
    final volume = session.volumeFor(participant.coreCode);
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        volume <= 0.01 ? Icons.volume_off : Icons.volume_up,
        color: _orange,
      ),
      title: Text(participant.name, overflow: TextOverflow.ellipsis),
      subtitle: Slider(
        value: volume,
        min: 0,
        max: 1,
        divisions: 10,
        label: '${(volume * 100).round()}%',
        onChanged: (value) =>
            unawaited(session.setParticipantVolume(participant.coreCode, value)),
      ),
    );
  }
}

class _RemoteAudioSinks extends StatelessWidget {
  const _RemoteAudioSinks({required this.renderers});
  final List<RTCVideoRenderer> renderers;

  @override
  Widget build(BuildContext context) {
    if (renderers.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      width: 1,
      height: 1,
      child: Stack(
        children: [
          for (final renderer in renderers)
            SizedBox(
              width: 1,
              height: 1,
              child: Opacity(
                opacity: 0.01,
                child: RTCVideoView(renderer),
              ),
            ),
        ],
      ),
    );
  }
}

class _VoiceRoomParticipantsPreview extends StatelessWidget {
  const _VoiceRoomParticipantsPreview({required this.roomId});
  final int roomId;

  @override
  Widget build(BuildContext context) {
    final participants = AppScope.watch(context).participantsForVoiceRoom(
      roomId,
    );
    if (participants.isEmpty) {
      return const Text(
        'Bilinen katılımcı yok',
        style: TextStyle(color: Colors.white54),
      );
    }
    return Text(
      participants.map((user) => user.name).join(', '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(color: Colors.white70),
    );
  }
}

class _VoiceRoomJoinButton extends StatelessWidget {
  const _VoiceRoomJoinButton({required this.room, required this.onJoin});
  final VoiceRoom room;
  final Future<void> Function() onJoin;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    final activeRoomId = app.voiceCall?.roomId ?? app.voiceCallRoomId;
    final inThisRoom = activeRoomId == room.id;
    final busyElsewhere = app.voiceCall != null && !inThisRoom;
    return _AsyncIconButton(
      tooltip: inThisRoom
          ? 'Odadan ayrıl'
          : busyElsewhere
          ? 'Aktif arama var'
          : 'Sesli odaya katıl',
      icon: inThisRoom ? Icons.call_end : Icons.call,
      color: inThisRoom ? Colors.redAccent : null,
      onPressed: inThisRoom
          ? app.endActiveVoiceCall
          : (busyElsewhere ? null : onJoin),
    );
  }
}

class GroupChatPage extends StatefulWidget {
  const GroupChatPage({super.key, required this.group});
  final ChatGroup group;
  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage> {
  GroupThread? _thread;
  List<ChatMessage> _messages = const [];
  StreamSubscription<RealtimeMessageChange>? _sub;
  late CoreChatController _app;
  bool _loading = true;
  bool _loadingMore = false;
  bool _sending = false;
  @override
  void initState() {
    super.initState();
    _app = AppScope.read(context);
    _app.setActiveGroup(widget.group.id);
    _sub = _app.realtimeChanges.listen((change) {
      if (change.matchesGroup(widget.group.id)) unawaited(_load(silent: true));
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _app.setActiveGroup(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final group = _thread?.group ?? widget.group;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            GroupAvatar(group: group, radius: 18),
            const SizedBox(width: 10),
            Expanded(child: Text(group.name, overflow: TextOverflow.ellipsis)),
          ],
        ),
        actions: [
          _AsyncIconButton(
            tooltip: 'Grup bilgisi',
            onPressed: _showGroupInfo,
            icon: Icons.info_outline,
          ),
        ],
      ),
      body: Column(
        children: [
          const _ActiveCallInlineBar(),
          if (_loading) const LinearProgressIndicator(),
          Expanded(
            child: MessageList(
              messages: _messages,
              onLoadMore: _thread?.hasMore == true && !_loadingMore
                  ? _loadMore
                  : null,
              onDelete: _deleteMessage,
            ),
          ),
          Composer(sending: _sending, onSend: _send),
        ],
      ),
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!mounted) return;
    if (!silent) setState(() => _loading = true);
    try {
      final thread = await AppScope.read(
        context,
      ).api.groupThread(widget.group.id);
      if (!mounted) return;
      setState(() {
        _thread = thread;
        _messages = thread.messages;
      });
      final me = AppScope.read(context).user?.id;
      final last = thread.messages
          .where((m) => m.senderId != me)
          .map((m) => m.id)
          .fold(0, (a, b) => a > b ? a : b);
      if (last > 0)
        unawaited(
          ignoreFuture(
            AppScope.read(context).api.markGroupRead(widget.group.id, last),
            'Group read receipt skipped',
          ),
        );
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted && !silent) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (!mounted) return;
    final before = _thread?.nextBeforeId;
    if (before == null) return;
    setState(() => _loadingMore = true);
    try {
      final older = await AppScope.read(
        context,
      ).api.groupThread(widget.group.id, beforeId: before);
      if (mounted) {
        setState(() {
          _thread = older;
          _messages = [...older.messages, ..._messages];
        });
      }
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _send(String text, UploadFile? file) async {
    if (!mounted) return;
    setState(() => _sending = true);
    try {
      final sent = await AppScope.read(context).api.sendMessage(
        groupId: widget.group.id,
        content: text,
        attachment: file,
      );
      if (mounted) setState(() => _messages = [..._messages, sent]);
      unawaited(AppScope.read(context).refreshDashboard(silent: true));
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _deleteMessage(ChatMessage message) async {
    if (!mounted) return;
    try {
      await AppScope.read(context).api.deleteMessage(message.id);
      if (mounted)
        setState(
          () => _messages = _messages.where((m) => m.id != message.id).toList(),
        );
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _showGroupInfo() async {
    final thread = _thread;
    if (thread == null) return;
    final me = AppScope.read(context).user?.id ?? 0;
    final owner = thread.group.isOwner(me);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            thread.group.name,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (owner)
                _AsyncButton(
                  onPressed: _invite,
                  icon: Icons.person_add,
                  label: 'Davet',
                ),
              if (owner)
                _AsyncButton(
                  onPressed: _createRoom,
                  icon: Icons.mic,
                  label: 'Sesli oda',
                  variant: _AsyncButtonVariant.outlined,
                ),
              if (!owner)
                _AsyncButton(
                  onPressed: _leave,
                  icon: Icons.exit_to_app,
                  label: 'Ayrıl',
                  variant: _AsyncButtonVariant.outlined,
                ),
              if (owner)
                _AsyncButton(
                  onPressed: _deleteGroup,
                  icon: Icons.delete,
                  label: 'Sil',
                  variant: _AsyncButtonVariant.tonal,
                ),
            ],
          ),
          const _SectionTitle('Üyeler'),
          for (final member in thread.members)
            _UserTile(
              user: member,
              subtitle: member.id == me ? 'Sen' : null,
              trailing: owner && member.id != me
                  ? _AsyncIconButton(
                      icon: Icons.person_remove,
                      onPressed: () => _removeMember(member.id),
                    )
                  : null,
              onTap: member.id == me ? null : () => openDirect(context, member),
            ),
          const _SectionTitle('Sesli odalar'),
          if (thread.voiceRooms.isEmpty)
            const Text('Oda yok.', style: TextStyle(color: Colors.white60)),
          for (final room in thread.voiceRooms)
            ListTile(
              leading: const Icon(Icons.mic, color: _orange),
              title: Text(room.name),
              subtitle: _VoiceRoomParticipantsPreview(roomId: room.id),
              trailing: Wrap(
                spacing: 4,
                children: [
                  _VoiceRoomJoinButton(
                    room: room,
                    onJoin: () => _joinRoom(room),
                  ),
                  if (owner)
                    _AsyncIconButton(
                      tooltip: 'Odayı sil',
                      icon: Icons.delete,
                      onPressed: () => _deleteRoom(room.id),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _invite() async {
    final code = await _textDialog(
      context,
      title: 'Gruba davet',
      label: 'CORE kodu',
    );
    if (code == null) return;
    try {
      await AppScope.read(
        context,
      ).api.inviteToGroup(widget.group.id, code.trim());
      if (mounted) showAppSnack(context, 'Davet gönderildi.');
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _createRoom() async {
    final name = await _textDialog(
      context,
      title: 'Sesli oda',
      label: 'Oda adı',
    );
    if (name == null) return;
    try {
      await AppScope.read(
        context,
      ).api.createVoiceRoom(widget.group.id, name.trim());
      await _load(silent: true);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _joinRoom(VoiceRoom room) async {
    try {
      if (mounted) Navigator.pop(context);
      if (!mounted) return;
      final app = AppScope.read(context);
      await app.joinVoiceRoom(room);
      if (!mounted) return;
      await openActiveCallPage(context);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _deleteRoom(int id) async {
    try {
      await AppScope.read(context).api.deleteVoiceRoom(widget.group.id, id);
      await _load(silent: true);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _removeMember(int id) async {
    try {
      await AppScope.read(context).api.removeMember(widget.group.id, id);
      await _load(silent: true);
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _leave() async {
    try {
      final app = AppScope.read(context);
      await app.api.leaveGroup(widget.group.id);
      await app.reconnectRealtimeChannels();
      if (mounted) Navigator.pop(context);
      if (mounted) Navigator.pop(context);
      unawaited(app.refreshDashboard());
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _deleteGroup() async {
    final ok = await confirm(context, 'Grup ve mesajları silinsin mi?');
    if (ok != true) return;
    try {
      await AppScope.read(context).api.deleteGroup(widget.group.id);
      if (mounted) Navigator.pop(context);
      if (mounted) Navigator.pop(context);
      unawaited(AppScope.read(context).refreshDashboard());
    } catch (ex) {
      if (mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }
}

class MessageList extends StatefulWidget {
  const MessageList({
    super.key,
    required this.messages,
    this.onLoadMore,
    this.onDelete,
  });
  final List<ChatMessage> messages;
  final Future<void> Function()? onLoadMore;
  final Future<void> Function(ChatMessage message)? onDelete;
  @override
  State<MessageList> createState() => _MessageListState();
}

class _MessageListState extends State<MessageList> {
  final _scroll = ScrollController();
  @override
  void didUpdateWidget(covariant MessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.messages.length > oldWidget.messages.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final messages = widget.messages;
    if (messages.isEmpty) {
      return const _EmptyState(icon: Icons.forum, text: 'Henüz mesaj yok.');
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.all(14),
      itemCount: messages.length + (widget.onLoadMore == null ? 0 : 1),
      itemBuilder: (context, index) {
        if (widget.onLoadMore != null && index == 0) {
          return Center(
            child: _AsyncButton(
              onPressed: widget.onLoadMore,
              icon: Icons.history,
              label: 'Daha eski',
              variant: _AsyncButtonVariant.text,
            ),
          );
        }
        final offset = widget.onLoadMore == null ? index : index - 1;
        final message = messages[offset];
        return MessageBubble(message: message, onDelete: widget.onDelete);
      },
    );
  }
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({super.key, required this.message, this.onDelete});
  final ChatMessage message;
  final Future<void> Function(ChatMessage message)? onDelete;
  @override
  Widget build(BuildContext context) {
    final app = AppScope.watch(context);
    final mine = message.senderId == app.user?.id;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: GestureDetector(
          onLongPress: mine && onDelete != null
              ? () async {
                  final ok = await confirm(context, 'Mesaj silinsin mi?');
                  if (ok == true) await onDelete!(message);
                }
              : null,
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 5),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: mine ? _orange : _surfaceHigh,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: mine ? _orange : _line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!mine && message.sender != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      message.sender!.shownName,
                      style: const TextStyle(
                        color: _orange,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                if ((message.content ?? '').isNotEmpty)
                  Text(
                    message.content!,
                    style: TextStyle(
                      color: mine ? Colors.black : Colors.white,
                      fontSize: 15,
                    ),
                  ),
                if (message.hasFile) ...[
                  const SizedBox(height: 8),
                  MessageAttachment(message: message),
                ],
                const SizedBox(height: 5),
                Text(
                  DateFormat('HH:mm').format(message.sentAt),
                  style: TextStyle(
                    color: mine ? Colors.black54 : Colors.white54,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MessageAttachment extends StatelessWidget {
  const MessageAttachment({super.key, required this.message});
  final ChatMessage message;
  @override
  Widget build(BuildContext context) {
    final api = AppScope.read(context).api;
    if (message.isImage && message.mediaUrl != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.network(
          message.mediaUrl!,
          headers: authHeaders(api),
          fit: BoxFit.cover,
          height: 220,
          errorBuilder: (_, __, ___) => _FileButton(message: message),
        ),
      );
    }
    return _FileButton(message: message);
  }
}

class _FileButton extends StatelessWidget {
  const _FileButton({required this.message});
  final ChatMessage message;
  @override
  Widget build(BuildContext context) {
    return _AsyncButton(
      onPressed: () => saveMessageFile(context, message),
      icon: Icons.download,
      label: message.fileLabel,
      variant: _AsyncButtonVariant.outlined,
    );
  }
}

class Composer extends StatefulWidget {
  const Composer({super.key, required this.sending, required this.onSend});
  final bool sending;
  final Future<void> Function(String text, UploadFile? file) onSend;
  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _text = TextEditingController();
  UploadFile? _file;
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        decoration: const BoxDecoration(
          color: Colors.black,
          border: Border(top: BorderSide(color: _line)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_file != null)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _surfaceHigh,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.attach_file, color: _orange),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_file!.name, overflow: TextOverflow.ellipsis),
                    ),
                    IconButton(
                      onPressed: () => setState(() => _file = null),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
            Row(
              children: [
                _AsyncIconButton(
                  tooltip: 'Dosya ekle',
                  onPressed: widget.sending ? null : _pickFile,
                  icon: Icons.attach_file,
                ),
                Expanded(
                  child: TextField(
                    controller: _text,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: 'Mesaj yaz',
                      border: InputBorder.none,
                    ),
                  ),
                ),
                IconButton.filled(
                  tooltip: 'Gönder',
                  onPressed: widget.sending ? null : _send,
                  icon: widget.sending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickFile() async {
    final file = await pickUpload();
    if (file != null) setState(() => _file = file);
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    final file = _file;
    if (text.isEmpty && file == null) return;
    await widget.onSend(text, file);
    if (mounted) {
      _text.clear();
      setState(() => _file = null);
    }
  }
}

class _InviteTile extends StatelessWidget {
  const _InviteTile({required this.invite});
  final GroupInvitation invite;
  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: GroupAvatar(group: invite.group),
        title: Text(invite.group.name),
        subtitle: Text(
          invite.expiresAtUtc == null
              ? 'Grup daveti'
              : 'Son: ${DateFormat('dd.MM HH:mm').format(invite.expiresAtUtc!)}',
        ),
        trailing: Wrap(
          spacing: 6,
          children: [
            _AsyncIconButton(
              icon: Icons.close,
              onPressed: () => _decline(context),
            ),
            _AsyncIconButton(
              icon: Icons.done,
              color: _orange,
              onPressed: () => _accept(context),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _accept(BuildContext context) async {
    try {
      final app = AppScope.read(context);
      await app.api.acceptInvite(invite.id);
      await app.reconnectRealtimeChannels();
      if (context.mounted) await app.refreshDashboard();
    } catch (ex) {
      if (context.mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }

  Future<void> _decline(BuildContext context) async {
    try {
      await AppScope.read(context).api.declineInvite(invite.id);
      if (context.mounted) await AppScope.read(context).refreshDashboard();
    } catch (ex) {
      if (context.mounted) showAppSnack(context, messageOf(ex), isError: true);
    }
  }
}

class _UserTile extends StatelessWidget {
  const _UserTile({
    required this.user,
    this.subtitle,
    this.trailing,
    this.onTap,
  });
  final AppUser user;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: AuthAvatar(user: user),
        title: Text(
          user.shownName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          subtitle ?? user.coreCode,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }
}

class _GroupTile extends StatelessWidget {
  const _GroupTile({required this.group, required this.onTap});
  final ChatGroup group;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: GroupAvatar(group: group),
        title: Text(group.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: const Text('Grup sohbeti'),
        trailing: _UnreadBadge(count: group.unread),
        onTap: onTap,
      ),
    );
  }
}

class AuthAvatar extends StatelessWidget {
  const AuthAvatar({super.key, required this.user, this.radius = 24});
  final AppUser user;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final url = user.photoUrl;
    final api = AppScope.read(context).api;
    return CircleAvatar(
      radius: radius,
      backgroundColor: _surfaceHigh,
      child: ClipOval(
        child: url == null
            ? Icon(Icons.person, color: _orange, size: radius)
            : Image.network(
                url,
                headers: authHeaders(api),
                width: radius * 2,
                height: radius * 2,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    Icon(Icons.person, color: _orange, size: radius),
              ),
      ),
    );
  }
}

class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, required this.group, this.radius = 24});
  final ChatGroup group;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final url = group.photoUrl;
    final api = AppScope.read(context).api;
    return CircleAvatar(
      radius: radius,
      backgroundColor: _surfaceHigh,
      child: ClipOval(
        child: url == null
            ? Icon(Icons.groups, color: _orange, size: radius)
            : Image.network(
                url,
                headers: authHeaders(api),
                width: radius * 2,
                height: radius * 2,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    Icon(Icons.groups, color: _orange, size: radius),
              ),
      ),
    );
  }
}

class _UnreadBadge extends StatelessWidget {
  const _UnreadBadge({required this.count});
  final int count;
  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: _orange,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        '$count',
        style: const TextStyle(
          color: Colors.black,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Text(
        text,
        style: Theme.of(
          context,
        ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(26),
      child: Column(
        children: [
          Icon(icon, color: Colors.white30, size: 48),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white60),
          ),
        ],
      ),
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(text, style: const TextStyle(color: Colors.redAccent)),
    );
  }
}

Future<UploadFile?> pickUpload({FileType type = FileType.any}) async {
  try {
    final result = await FilePicker.pickFiles(
      type: type,
      withData: true,
    );
    final file = result?.files.single;
    final bytes = file?.bytes;
    if (file == null || bytes == null) return null;
    return UploadFile(fieldName: 'file', name: file.name, bytes: bytes);
  } catch (error) {
    debugPrint('File pick skipped: $error');
    return null;
  }
}

Map<String, String> authHeaders(CoreChatApi api) {
  final token = api.accessToken;
  return token == null || token.isEmpty
      ? const {}
      : {'Authorization': 'Bearer $token'};
}

Future<void> saveMessageFile(BuildContext context, ChatMessage message) async {
  final url = message.downloadUrl ?? message.mediaUrl;
  if (url == null) return;
  try {
    final bytes = await AppScope.read(context).api.bytes(url);
    await FilePicker.saveFile(
      fileName: message.fileLabel,
      bytes: bytes,
    );
    if (context.mounted) showAppSnack(context, 'Dosya kaydedildi.');
  } catch (ex) {
    if (context.mounted) showAppSnack(context, messageOf(ex), isError: true);
  }
}

void openDirect(BuildContext context, AppUser user) {
  try {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => DirectChatPage(user: user)));
  } catch (ex) {
    showAppSnack(context, messageOf(ex), isError: true);
  }
}

void openGroup(BuildContext context, ChatGroup group) {
  try {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => GroupChatPage(group: group)));
  } catch (ex) {
    showAppSnack(context, messageOf(ex), isError: true);
  }
}

void showAppSnack(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    debugPrint(message);
    return;
  }
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      backgroundColor: isError ? Colors.red.shade700 : _surfaceHigh,
      behavior: SnackBarBehavior.floating,
    ),
  );
}

String messageOf(Object error) {
  if (error is ApiException) return error.message;
  return 'İşlem tamamlanamadı. Lütfen tekrar dene.';
}

Future<void> ignoreFuture(Future<Object?> future, String label) async {
  try {
    await future;
  } catch (error) {
    debugPrint('$label: $error');
  }
}

Future<bool?> confirm(BuildContext context, String message) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Onay'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Onayla'),
        ),
      ],
    ),
  );
}

Future<String?> _textDialog(
  BuildContext context, {
  required String title,
  required String label,
}) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        decoration: InputDecoration(labelText: label),
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text.trim()),
          child: const Text('Tamam'),
        ),
      ],
    ),
  );
}

Future<String?> _emailDialog(BuildContext context, {required String title}) {
  return _textDialog(context, title: title, label: 'E-posta');
}

Future<(String, String?)?> _codeDialog(
  BuildContext context,
  SecurityChallenge? challenge,
) {
  final code = TextEditingController();
  final bot = TextEditingController();
  return showDialog<(String, String?)>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Güvenlik doğrulaması'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (challenge?.needsBotToken ?? false)
            TextField(
              controller: bot,
              decoration: const InputDecoration(labelText: 'Turnstile token'),
            )
          else ...[
            Text(
              'Kod: ${challenge?.code ?? '-'}',
              style: const TextStyle(
                color: _orange,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: code,
              decoration: const InputDecoration(labelText: 'Güvenlik kodu'),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, (
            code.text.trim(),
            bot.text.trim().isEmpty ? null : bot.text.trim(),
          )),
          child: const Text('Devam'),
        ),
      ],
    ),
  );
}

Future<void> _changePassword(BuildContext context) async {
  final current = TextEditingController();
  final next = TextEditingController();
  final confirmText = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Şifre değiştir'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: current,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Mevcut şifre'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: next,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Yeni şifre'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: confirmText,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Yeni şifre tekrar'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Kaydet'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  try {
    await AppScope.read(
      context,
    ).api.changePassword(current.text, next.text, confirmText.text);
    if (context.mounted) showAppSnack(context, 'Şifre güncellendi.');
  } catch (ex) {
    if (context.mounted) showAppSnack(context, messageOf(ex), isError: true);
  }
}
