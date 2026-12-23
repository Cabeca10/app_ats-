import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'screens/auth/login_screen.dart';
import 'screens/tecnico/tecnico_dashboard.dart';
import 'screens/gerente/gerente_dashboard.dart';
import 'screens/cliente/orcamento_client_screen.dart';
import 'services/auth_security_service.dart';
import 'services/offline_storage_service.dart';
import 'services/orientation_service.dart';
import 'services/pwa_helper.dart';
import 'services/chamados_service.dart';
import 'services/tecnicos_service.dart';
export 'utils/url_helper.dart' show kAppBaseUrl;

// ============================================================================
// CONFIGURAÇÃO DO SUPABASE (REGRA DE APPSEC INEGOCIÁVEL - GOV-02)
// É terminantemente PROIBIDO incluir chaves administrativas privilegiadas ou
// fallbacks de produção hardcoded no frontend. Exige injeção via --dart-define.
// ============================================================================
const String kSupabaseUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: '',
);
const String kSupabaseAnonKey = String.fromEnvironment(
  'SUPABASE_ANON_KEY',
  defaultValue: '',
);

class AppAuthState {
  static String selectedRole = 'Técnico'; // 'Técnico' or 'Gerente'
  static String? currentUserRole; // 'gerente', 'tecnico', 'gerente_tecnico'
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Permite rotação livre em retrato (vertical) e paisagem (horizontal)
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  // 1. Fail-fast se variáveis obrigatórias não foram injetadas via --dart-define
  if (kSupabaseUrl.trim().isEmpty || kSupabaseAnonKey.trim().isEmpty) {
    runApp(const _MissingConfigApp());
    return;
  }

  // 2. Inicializa o Hive com timeout seguro para não travar no IndexedDB
  try {
    await OfflineStorageService.instance.init().timeout(const Duration(seconds: 4));
  } catch (_) {}

  // 3. Inicializa o Supabase com estrita anon_key/publishable_key pública e timeout
  try {
    await Supabase.initialize(
      url: kSupabaseUrl.trim(),
      // ignore: deprecated_member_use
      anonKey: kSupabaseAnonKey.trim(),
    ).timeout(const Duration(seconds: 8));
  } catch (e) {
    if (kDebugMode) {
      debugPrint('Aviso na inicialização do Supabase: $e');
    }
  }

  runApp(const MyApp());
}

/// Detecta se a URL inicial corresponde a retorno de redefinição de senha (PKCE ?code= ou ?recovery=1)
bool _isRecoveryUrl(Uri uri) {
  if (uri.queryParameters.containsKey('recovery') ||
      uri.queryParameters.containsKey('code')) {
    return true;
  }
  if (uri.hasFragment && uri.fragment.contains('type=recovery')) {
    return true;
  }
  return false;
}

/// Extrai o token público de orçamento a partir da rota ou da URL do navegador (Web)
String? _extrairTokenPublico(Uri uri) {
  // 1. Verifica parâmetro de query ?token=...
  if (uri.queryParameters.containsKey('token') &&
      uri.queryParameters['token']!.isNotEmpty) {
    return uri.queryParameters['token'];
  }

  // 2. Verifica segmentos de caminho: /orcamento/:token ou /aprovar/:token
  if (uri.pathSegments.isNotEmpty) {
    final first = uri.pathSegments.first.toLowerCase();
    if ((first == 'orcamento' || first == 'aprovar') &&
        uri.pathSegments.length > 1) {
      final possibleToken = uri.pathSegments[1].trim();
      if (possibleToken.isNotEmpty) return possibleToken;
    }
  }

  // 3. Suporte ao padrão de hash routing do Flutter Web: /#/orcamento?token=... ou /#/aprovar/...
  if (uri.hasFragment && uri.fragment.isNotEmpty) {
    try {
      final fragmentPath =
          uri.fragment.startsWith('/') ? uri.fragment : '/${uri.fragment}';
      final fragmentUri = Uri.parse(fragmentPath);
      return _extrairTokenPublico(fragmentUri);
    } catch (_) {}
  }

  return null;
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Detecta se a URL inicial do navegador na Web já possui o token público
    final webInitialToken = _extrairTokenPublico(Uri.base);

    return MaterialApp(
      title: 'ATS Serviços - Equipamentos e Peças Ltda',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0A369D),
          primary: const Color(0xFF0A369D),
          secondary: const Color(0xFF4A90E2),
        ),
        useMaterial3: true,
        fontFamily: 'Roboto',
        scrollbarTheme: ScrollbarThemeData(
          thumbVisibility: WidgetStateProperty.all(true),
          trackVisibility: WidgetStateProperty.all(true),
          interactive: true,
          thickness: WidgetStateProperty.all(8),
          radius: const Radius.circular(6),
        ),
      ),
      builder: (context, child) {
        if (child == null) return const SizedBox.shrink();
        return ValueListenableBuilder<bool>(
          valueListenable: OrientationService.instance.forcedLandscapeNotifier,
          builder: (context, forceLandscape, _) {
            final mq = MediaQuery.of(context);
            final isPhysicalPortrait = mq.size.height > mq.size.width;
            if (!forceLandscape || !isPhysicalPortrait) {
              return child;
            }
            // Rotaciona 90° em sentido horário quando o WebAPK/SO mantém a janela em retrato
            return RotatedBox(
              quarterTurns: 1,
              child: MediaQuery(
                data: mq.copyWith(
                  size: Size(mq.size.height, mq.size.width),
                  padding: EdgeInsets.fromLTRB(
                    mq.padding.top,
                    mq.padding.right,
                    mq.padding.bottom,
                    mq.padding.left,
                  ),
                  viewPadding: EdgeInsets.fromLTRB(
                    mq.viewPadding.top,
                    mq.viewPadding.right,
                    mq.viewPadding.bottom,
                    mq.viewPadding.left,
                  ),
                  viewInsets: EdgeInsets.fromLTRB(
                    mq.viewInsets.top,
                    mq.viewInsets.right,
                    mq.viewInsets.bottom,
                    mq.viewInsets.left,
                  ),
                ),
                child: SizedBox(
                  width: mq.size.height,
                  height: mq.size.width,
                  child: child,
                ),
              ),
            );
          },
        );
      },
      // Se na inicialização web houver token, abre DIRETO o orçamento sem passar pelo AuthWrapper
      home:
          webInitialToken != null
              ? OrcamentoClientScreen(token: webInitialToken)
              : null,
      onGenerateRoute: (settings) {
        final uri = Uri.parse(settings.name ?? '/');
        final publicToken =
            _extrairTokenPublico(uri) ?? _extrairTokenPublico(Uri.base);

        if (publicToken != null) {
          return MaterialPageRoute(
            builder: (_) => OrcamentoClientScreen(token: publicToken),
            settings: settings,
          );
        }

        return MaterialPageRoute(
          builder: (_) => const AuthWrapper(),
          settings: settings,
        );
      },
    );
  }
}

class _MissingConfigApp extends StatelessWidget {
  const _MissingConfigApp();

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Color(0xFF0A192F),
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Configuração obrigatória ausente.\nExecute com --dart-define=SUPABASE_URL=... e --dart-define=SUPABASE_ANON_KEY=...',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, fontSize: 15),
            ),
          ),
        ),
      ),
    );
  }
}

class AuthWrapper extends StatefulWidget {
  const AuthWrapper({super.key});

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> {
  static const Duration _inactivityTimeout = Duration(minutes: 30);
  late final StreamSubscription<AuthState> _authSubscription;
  Timer? _inactivityTimer;
  bool _initialCheckDone = false;
  bool _isPasswordRecovery = false;
  String? _resolvingUserId;
  Future<void>? _resolvingFuture;
  Session? _session;

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    if (_session == null) return;
    _inactivityTimer = Timer(_inactivityTimeout, () {
      if (mounted && _session != null) {
        AuthSecurityService.executarRemoteWipe();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    AuthSecurityService.registrarResetRoleCallback(() {
      AppAuthState.currentUserRole = null;
    });
    _session = Supabase.instance.client.auth.currentSession;
    final bool openedFromRecoveryLink = _isRecoveryUrl(Uri.base);
    if (openedFromRecoveryLink && _session != null) {
      _isPasswordRecovery = true;
      clearAuthParamsFromAddressBar();
    }
    if (_session?.user != null) {
      _inicializarSessao(_session!.user);
      _resetInactivityTimer();
      // Garantia de fallback para nunca travar no spinner inicial
      Future.delayed(const Duration(seconds: 10), () {
        if (mounted && !_initialCheckDone) {
          setState(() => _initialCheckDone = true);
        }
      });
    } else {
      _initialCheckDone = true;
    }
    _authSubscription = Supabase.instance.client.auth.onAuthStateChange.listen((
      data,
    ) {
      if (mounted) {
        setState(() {
          _session = data.session;
          if (data.event == AuthChangeEvent.signedOut) {
            _isPasswordRecovery = false;
            _initialCheckDone = true;
          }
        });
      }
      if (data.event == AuthChangeEvent.signedOut) {
        _inactivityTimer?.cancel();
        _resolvingUserId = null;
        _resolvingFuture = null;
        AppAuthState.currentUserRole = null;
        ChamadosService.instance.chamadosNotifier.value = [];
        TecnicosService.instance.tecnicosNotifier.value = [];
        OfflineStorageService.instance.limparCacheAoSair();
      } else if (data.event == AuthChangeEvent.passwordRecovery) {
        clearAuthParamsFromAddressBar();
        if (mounted) {
          setState(() {
            _isPasswordRecovery = true;
            _initialCheckDone = true;
          });
        }
        _resetInactivityTimer();
      } else if (data.session?.user != null) {
        _resetInactivityTimer();
        _inicializarSessao(data.session!.user);
      }
    });
  }

  Future<void> _inicializarSessao(User user) async {
    try {
      await _resolverPerfilAutomatico(user);
      ChamadosService.instance.inicializarESincronizar();
    } finally {
      if (mounted && !_initialCheckDone) {
        setState(() {
          _initialCheckDone = true;
        });
      }
    }
  }

  Future<void> _resolverPerfilAutomatico(User user) {
    if (_resolvingFuture != null && _resolvingUserId == user.id) {
      return _resolvingFuture!;
    }
    _resolvingUserId = user.id;
    final future = _executarResolucaoPerfil(user).whenComplete(() {
      if (_resolvingUserId == user.id) {
        _resolvingFuture = null;
      }
    });
    _resolvingFuture = future;
    return future;
  }

  Future<void> _executarResolucaoPerfil(User user) async {
    String? role;
    bool contaDesativada = false;
    bool consultaServidorOk = false;
    Object? lastError;
    try {
      final row = await Supabase.instance.client
          .from('usuarios')
          .select('role, perfil, ativo')
          .eq('id', user.id)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));
      consultaServidorOk = true;
      if (row != null) {
        if (row['ativo'] == false) {
          contaDesativada = true;
        } else {
          role = (row['role'] ?? row['perfil'])?.toString();
        }
      } else {
        contaDesativada = true;
      }
    } catch (e) {
      lastError = e;
    }

    if (!consultaServidorOk || contaDesativada || role == null || role.isEmpty) {
      await AuthSecurityService.executarSignOutPorFalhaDePerfil(lastError);
      if (mounted) {
        setState(() {
          _session = Supabase.instance.client.auth.currentSession;
          _initialCheckDone = true;
        });
      }
      return;
    }

    try {
      await OfflineStorageService.instance
          .ativarUsuario(user.id)
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
    TecnicosService.instance.inicializarESincronizar();

    final normalizedRole = role.toLowerCase().trim();
    final String novoRole;
    if (normalizedRole == 'gerente_tecnico') {
      // Perfil híbrido: mantém a aba selecionada pelo usuário (persistida no Hive do usuário)
      final rolePersistida =
          OfflineStorageService.instance.obterPerfilSelecionado();
      final efetiva = rolePersistida ?? AppAuthState.selectedRole;
      novoRole = (efetiva == 'Gerente') ? 'Gerente' : 'Técnico';
    } else if (normalizedRole == 'gerente') {
      novoRole = 'Gerente';
    } else {
      novoRole = 'Técnico';
    }

    try {
      await OfflineStorageService.instance
          .salvarPerfilSelecionado(novoRole)
          .timeout(const Duration(seconds: 2));
    } catch (_) {}

    if (mounted) {
      setState(() {
        AppAuthState.currentUserRole = normalizedRole;
        AppAuthState.selectedRole = novoRole;
        _initialCheckDone = true;
      });
    } else {
      AppAuthState.currentUserRole = normalizedRole;
      AppAuthState.selectedRole = novoRole;
    }
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    _authSubscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_initialCheckDone) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFF0A369D)),
        ),
      );
    }

    if (_session != null) {
      if (_isPasswordRecovery) {
        return _PasswordRecoveryScreen(
          onCompleted: () {
            if (mounted) {
              setState(() => _isPasswordRecovery = false);
            }
            final u = Supabase.instance.client.auth.currentUser;
            if (u != null) {
              _resolverPerfilAutomatico(u);
              ChamadosService.instance.inicializarESincronizar();
            }
          },
        );
      }

      // Fail-Closed (WEB-08): nunca renderiza dashboards sem papel confirmado pelo servidor
      if (AppAuthState.currentUserRole == null) {
        return const Scaffold(
          body: Center(
            child: CircularProgressIndicator(color: Color(0xFF0A369D)),
          ),
        );
      }

      final Widget dashboard = AppAuthState.selectedRole == 'Gerente'
          ? GerenteDashboard(
              onLogout: () {
                setState(() {});
              },
            )
          : TecnicoDashboard(
              onLogout: () {
                setState(() {});
              },
            );
      return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _resetInactivityTimer(),
        onPointerSignal: (_) => _resetInactivityTimer(),
        child: dashboard,
      );
    } else {
      return const LoginScreen();
    }
  }
}

class _PasswordRecoveryScreen extends StatefulWidget {
  final VoidCallback onCompleted;
  const _PasswordRecoveryScreen({required this.onCompleted});

  @override
  State<_PasswordRecoveryScreen> createState() => _PasswordRecoveryScreenState();
}

class _PasswordRecoveryScreenState extends State<_PasswordRecoveryScreen> {
  final _formKey = GlobalKey<FormState>();
  final _novaSenhaCtrl = TextEditingController();
  final _confirmarCtrl = TextEditingController();
  bool _obscure1 = true;
  bool _obscure2 = true;
  bool _salvando = false;

  @override
  void dispose() {
    _novaSenhaCtrl.dispose();
    _confirmarCtrl.dispose();
    super.dispose();
  }

  Future<void> _salvarNovaSenha() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _salvando = true);
    try {
      await Supabase.instance.client.auth.updateUser(
        UserAttributes(password: _novaSenhaCtrl.text.trim()),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Senha atualizada com sucesso!'),
          backgroundColor: Color(0xFF10B981),
        ),
      );
      widget.onCompleted();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[PasswordRecovery] Erro ao atualizar senha: $e');
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Não foi possível atualizar a senha. Tente novamente.'),
          backgroundColor: Colors.redAccent,
        ),
      );
    } finally {
      if (mounted) setState(() => _salvando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A192F),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Icon(Icons.lock_reset_rounded, size: 44, color: Color(0xFF0A369D)),
                      const SizedBox(height: 12),
                      const Text(
                        'Definir Nova Senha',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Escolha uma senha pessoal com pelo menos 10 caracteres.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
                      ),
                      const SizedBox(height: 20),
                      TextFormField(
                        controller: _novaSenhaCtrl,
                        obscureText: _obscure1,
                        decoration: InputDecoration(
                          labelText: 'Nova Senha (mín. 10 caracteres)',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            icon: Icon(_obscure1 ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                            onPressed: () => setState(() => _obscure1 = !_obscure1),
                          ),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        validator: (v) {
                          if (v == null || v.trim().length < 10) {
                            return 'A senha deve ter pelo menos 10 caracteres';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _confirmarCtrl,
                        obscureText: _obscure2,
                        decoration: InputDecoration(
                          labelText: 'Confirmar Nova Senha',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            icon: Icon(_obscure2 ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                            onPressed: () => setState(() => _obscure2 = !_obscure2),
                          ),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        validator: (v) {
                          if ((v ?? '').trim() != _novaSenhaCtrl.text.trim()) {
                            return 'As senhas não coincidem';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 20),
                      ElevatedButton(
                        onPressed: _salvando ? null : _salvarNovaSenha,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0A369D),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        child: Text(_salvando ? 'Salvando...' : 'Salvar Nova Senha'),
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
}
