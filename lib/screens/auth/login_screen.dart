import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../main.dart';
import '../../services/chamados_service.dart';
import '../../services/offline_storage_service.dart';
import '../../utils/url_helper.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _rememberEmail = true;

  late AnimationController _fadeController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeIn,
    );
    _fadeController.forward();
    _carregarUltimoEmail();
  }

  Future<void> _carregarUltimoEmail() async {
    final pref = await OfflineStorageService.instance.obterPreferenciaLogin();
    if (!mounted) return;
    setState(() {
      _rememberEmail = pref.lembrar;
      if (_emailController.text.trim().isEmpty && pref.email != null) {
        _emailController.text = pref.email!;
      }
    });
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  Future<void> _abrirModalEsqueciSenha() async {
    final emailCtrl = TextEditingController(text: _emailController.text.trim());
    final formKey = GlobalKey<FormState>();
    bool enviando = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: const Row(
            children: [
              Icon(Icons.lock_reset_rounded, color: Color(0xFF0A369D)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Redefinir Senha por E-mail',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Informe o seu e-mail cadastrado. Você receberá um link seguro para criar uma nova senha.',
                  style: TextStyle(fontSize: 13, color: Color(0xFF475569)),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(
                    labelText: 'E-mail cadastrado',
                    prefixIcon: const Icon(Icons.email_outlined),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    isDense: true,
                  ),
                  validator: (v) {
                    final val = (v ?? '').trim();
                    if (val.isEmpty) return 'Informe seu e-mail';
                    if (!RegExp(r'^[\w\-\.]+@([\w\-]+\.)+[\w\-]{2,4}$').hasMatch(val)) {
                      return 'E-mail inválido';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: enviando ? null : () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              onPressed: enviando
                  ? null
                  : () async {
                      if (!formKey.currentState!.validate()) return;
                      setModalState(() => enviando = true);
                      try {
                        if (Supabase.instance.client.auth.currentSession != null) {
                          await Supabase.instance.client.auth.signOut();
                        }
                        final base = UrlHelper.baseUrl;
                        final redirectUrl = base.isNotEmpty ? '$base/?recovery=1' : null;
                        await Supabase.instance.client.auth.resetPasswordForEmail(
                          emailCtrl.text.trim(),
                          redirectTo: redirectUrl,
                        );
                      } catch (_) {
                        // Resposta genérica para evitar enumeração de e-mails (API-01)
                      } finally {
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Se o e-mail estiver cadastrado, enviaremos um link para redefinir sua senha.',
                              ),
                              backgroundColor: Color(0xFF0A369D),
                            ),
                          );
                        }
                      }
                    },
              icon: enviando
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.send_rounded, size: 16),
              label: Text(enviando ? 'Enviando...' : 'Enviar Link'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0A369D),
                foregroundColor: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
    emailCtrl.dispose();
  }

  Future<void> _handleAuth() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
    });

    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();

    try {
      // Sign In Flow exclusivo (novas contas devem ser provisionadas pelo Gerente)
      final authRes = await Supabase.instance.client.auth.signInWithPassword(
        email: email,
        password: password,
      );

      if (authRes.user != null) {
        String? role;
        bool contaDesativada = false;
        bool consultaServidorOk = false;

        try {
          final userRow = await Supabase.instance.client
              .from('usuarios')
              .select('role, perfil, ativo')
              .eq('id', authRes.user!.id)
              .maybeSingle();
          consultaServidorOk = true;
          if (userRow != null) {
            if (userRow['ativo'] == false) {
              contaDesativada = true;
            } else {
              role = (userRow['role'] ?? userRow['perfil'])?.toString();
            }
          }
        } catch (e, stackTrace) {
          if (kDebugMode) {
            debugPrint('[Login] Falha ao consultar perfil na tabela usuarios: $e\n$stackTrace');
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Falha na comunicação. Não foi possível verificar o perfil no servidor.'),
                backgroundColor: Colors.orange,
              ),
            );
          }
        }

        if (!consultaServidorOk || contaDesativada || role == null || role.isEmpty) {
          await Supabase.instance.client.auth.signOut();
          if (mounted) {
            final msg = contaDesativada
                ? 'Esta conta foi desativada pelo Gerente.'
                : !consultaServidorOk
                    ? 'Falha na comunicação. Não foi possível verificar o perfil no servidor.'
                    : 'Conta sem perfil ativo liberado. Solicite acesso ao Gerente.';
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(msg),
                backgroundColor: Colors.redAccent,
              ),
            );
          }
          return;
        }

        final normalizedRole = role.toLowerCase().trim();
        AppAuthState.currentUserRole = normalizedRole;

        if (normalizedRole == 'gerente_tecnico') {
          // Perfil híbrido: respeita a aba em que o usuário está (Gerente ou Técnico)
          AppAuthState.selectedRole = (AppAuthState.selectedRole == 'Gerente') ? 'Gerente' : 'Técnico';
        } else if (normalizedRole == 'gerente') {
          AppAuthState.selectedRole = 'Gerente';
        } else {
          AppAuthState.selectedRole = 'Técnico';
        }

        await OfflineStorageService.instance.salvarPreferenciaLogin(
          email: email,
          lembrar: _rememberEmail,
        );
        TextInput.finishAutofillContext();
        await OfflineStorageService.instance.salvarPerfilSelecionado(AppAuthState.selectedRole);
        ChamadosService.instance.inicializarESincronizar();
      }
    } on AuthException catch (e) {
      final msgOriginal = e.message;
      final isErroRede = msgOriginal.contains('Failed to fetch') || msgOriginal.contains('SocketException');
      final mensagemExibida = isErroRede
          ? 'Sem conexão com o servidor Supabase. Verifique sua internet ou se o projeto no Supabase está ativo.'
          : msgOriginal;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(mensagemExibida),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        );
      }
    } catch (e) {
      final errStr = e.toString();
      final isErroRede = errStr.contains('Failed to fetch') || errStr.contains('SocketException');
      final mensagemExibida = isErroRede
          ? 'Sem conexão com o servidor Supabase. Verifique sua internet ou se o projeto no Supabase está ativo.'
          : 'Ocorreu um erro inesperado: $e';
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(mensagemExibida),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;

    return Scaffold(
      body: Stack(
        children: [
          // Premium Background Gradient
          Container(
            width: double.infinity,
            height: double.infinity,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF0C1D4A), // Rich Deep Navy
                  Color(0xFF050E26), // Dark Midnight Blue
                  Color(0xFF02040A), // Near Black
                ],
                stops: [0.0, 0.6, 1.0],
              ),
            ),
          ),
          
          // Subtle Glowing Orb background effect
          Positioned(
            top: -size.height * 0.15,
            right: -size.width * 0.2,
            child: Container(
              width: size.width * 0.8,
              height: size.width * 0.8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0A369D).withOpacity(0.18),
                    blurRadius: 100,
                    spreadRadius: 40,
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            bottom: -size.height * 0.1,
            left: -size.width * 0.2,
            child: Container(
              width: size.width * 0.7,
              height: size.width * 0.7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF4A90E2).withOpacity(0.12),
                    blurRadius: 120,
                    spreadRadius: 40,
                  ),
                ],
              ),
            ),
          ),

          // Central Scrollable Form Content
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24.0),
                child: FadeTransition(
                  opacity: _fadeAnimation,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // Logo Header with Modern Glow
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF4A90E2).withOpacity(0.35),
                              blurRadius: 24,
                              spreadRadius: 2,
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.asset(
                            'assets/images/logo_pmach.png',
                            height: 72,
                            width: 72,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      
                      // Title Text
                      const Text(
                        'ATS Serviços',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Equipamentos e Peças Ltda',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF93C5FD),
                          letterSpacing: 0.3,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Insira suas credenciais para acessar o portal',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          color: Color(0xFFBDBDBD),
                        ),
                      ),
                      const SizedBox(height: 36),

                      // Glassmorphic Login Card
                      Container(
                        padding: const EdgeInsets.all(24.0),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.06),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: Colors.white.withOpacity(0.1),
                            width: 1.0,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.3),
                              blurRadius: 15,
                              offset: const Offset(0, 10),
                            ),
                          ],
                        ),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Role Selector Segmented Control
                              Container(
                                decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.04),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.white.withOpacity(0.1)),
                                ),
                                padding: const EdgeInsets.all(4),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: () {
                                          setState(() {
                                            AppAuthState.selectedRole = 'Técnico';
                                          });
                                          OfflineStorageService.instance.salvarPerfilSelecionado('Técnico');
                                        },
                                        child: AnimatedContainer(
                                          duration: const Duration(milliseconds: 250),
                                          padding: const EdgeInsets.symmetric(vertical: 12),
                                          decoration: BoxDecoration(
                                            color: AppAuthState.selectedRole == 'Técnico'
                                                ? const Color(0xFF0A369D)
                                                : Colors.transparent,
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                          child: Center(
                                            child: Text(
                                              'Técnico',
                                              style: TextStyle(
                                                color: AppAuthState.selectedRole == 'Técnico'
                                                    ? Colors.white
                                                    : Colors.grey.shade400,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 14,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: () {
                                          setState(() {
                                            AppAuthState.selectedRole = 'Gerente';
                                          });
                                          OfflineStorageService.instance.salvarPerfilSelecionado('Gerente');
                                        },
                                        child: AnimatedContainer(
                                          duration: const Duration(milliseconds: 250),
                                          padding: const EdgeInsets.symmetric(vertical: 12),
                                          decoration: BoxDecoration(
                                            color: AppAuthState.selectedRole == 'Gerente'
                                                ? const Color(0xFF0A369D)
                                                : Colors.transparent,
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                          child: Center(
                                            child: Text(
                                              'Gerente',
                                              style: TextStyle(
                                                color: AppAuthState.selectedRole == 'Gerente'
                                                    ? Colors.white
                                                    : Colors.grey.shade400,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 14,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 24),

                              // Email Input
                              AutofillGroup(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    TextFormField(
                                      controller: _emailController,
                                      keyboardType: TextInputType.emailAddress,
                                      autofillHints: const [AutofillHints.email, AutofillHints.username],
                                      textInputAction: TextInputAction.next,
                                      style: const TextStyle(color: Colors.white, fontSize: 15),
                                      decoration: InputDecoration(
                                        labelText: 'E-mail',
                                        labelStyle: TextStyle(color: Colors.grey.shade400, fontSize: 14),
                                        prefixIcon: Icon(Icons.email_outlined, color: Colors.grey.shade400),
                                        filled: true,
                                        fillColor: Colors.white.withOpacity(0.04),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(12),
                                          borderSide: BorderSide(color: Colors.white.withOpacity(0.1)),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(12),
                                          borderSide: BorderSide(color: Colors.white.withOpacity(0.15)),
                                        ),
                                        focusedBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(12),
                                          borderSide: const BorderSide(color: Color(0xFF4A90E2), width: 1.5),
                                        ),
                                        errorStyle: const TextStyle(color: Colors.redAccent),
                                      ),
                                      validator: (value) {
                                        if (value == null || value.trim().isEmpty) {
                                          return 'Por favor, insira seu e-mail';
                                        }
                                        if (!RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$').hasMatch(value.trim())) {
                                          return 'Insira um e-mail válido';
                                        }
                                        return null;
                                      },
                                    ),
                                    const SizedBox(height: 20),

                                    // Password Input
                                    TextFormField(
                                      controller: _passwordController,
                                      obscureText: _obscurePassword,
                                      autofillHints: const [AutofillHints.password],
                                      textInputAction: TextInputAction.done,
                                      onFieldSubmitted: (_) {
                                        if (!_isLoading) _handleAuth();
                                      },
                                      style: const TextStyle(color: Colors.white, fontSize: 15),
                                      decoration: InputDecoration(
                                        labelText: 'Senha',
                                        labelStyle: TextStyle(color: Colors.grey.shade400, fontSize: 14),
                                        prefixIcon: Icon(Icons.lock_outline, color: Colors.grey.shade400),
                                        suffixIcon: IconButton(
                                          icon: Icon(
                                            _obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                            color: Colors.grey.shade400,
                                          ),
                                          onPressed: () {
                                            setState(() {
                                              _obscurePassword = !_obscurePassword;
                                            });
                                          },
                                        ),
                                        filled: true,
                                        fillColor: Colors.white.withOpacity(0.04),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(12),
                                          borderSide: BorderSide(color: Colors.white.withOpacity(0.1)),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(12),
                                          borderSide: BorderSide(color: Colors.white.withOpacity(0.15)),
                                        ),
                                        focusedBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(12),
                                          borderSide: const BorderSide(color: Color(0xFF4A90E2), width: 1.5),
                                        ),
                                        errorStyle: const TextStyle(color: Colors.redAccent),
                                      ),
                                      validator: (value) {
                                        if (value == null || value.trim().isEmpty) {
                                          return 'Por favor, insira sua senha';
                                        }
                                        if (value.length < 6) {
                                          return 'A senha deve conter ao menos 6 caracteres';
                                        }
                                        return null;
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),

                              // Remember email + Forgot password link
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  InkWell(
                                    onTap: () async {
                                      final novo = !_rememberEmail;
                                      setState(() => _rememberEmail = novo);
                                      await OfflineStorageService.instance.salvarPreferenciaLogin(
                                        email: _emailController.text.trim(),
                                        lembrar: novo,
                                      );
                                    },
                                    borderRadius: BorderRadius.circular(6),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: Checkbox(
                                            value: _rememberEmail,
                                            onChanged: (val) async {
                                              final novo = val ?? true;
                                              setState(() => _rememberEmail = novo);
                                              await OfflineStorageService.instance.salvarPreferenciaLogin(
                                                email: _emailController.text.trim(),
                                                lembrar: novo,
                                              );
                                            },
                                            activeColor: const Color(0xFF0A369D),
                                            side: BorderSide(color: Colors.grey.shade400),
                                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          'Lembrar e-mail',
                                          style: TextStyle(
                                            color: Colors.grey.shade300,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: _abrirModalEsqueciSenha,
                                    style: TextButton.styleFrom(
                                      padding: EdgeInsets.zero,
                                      minimumSize: Size.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    child: const Text(
                                      'Esqueceu a senha?',
                                      style: TextStyle(
                                        color: Color(0xFF4A90E2),
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 28),

                              // Auth Action Button
                              ElevatedButton(
                                onPressed: _isLoading ? null : _handleAuth,
                                style: ElevatedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 16),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  backgroundColor: const Color(0xFF0A369D),
                                  disabledBackgroundColor: const Color(0xFF0A369D).withOpacity(0.5),
                                  foregroundColor: Colors.white,
                                  elevation: 4,
                                  shadowColor: const Color(0xFF0A369D).withOpacity(0.5),
                                ),
                                child: _isLoading
                                    ? const SizedBox(
                                        height: 20,
                                        width: 20,
                                        child: CircularProgressIndicator(
                                          color: Colors.white,
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Text(
                                        'Entrar',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 28),

                      // Security notice (signups managed exclusively by Manager)
                      Text(
                        'Acesso restrito à equipe Pmach.\nNovas contas são cadastradas pelo Gerente.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey.shade400, fontSize: 13, height: 1.4),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
