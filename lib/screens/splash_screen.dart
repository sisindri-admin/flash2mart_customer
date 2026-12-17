import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import '../services/app_preload_cache.dart';
import '../services/network_monitor_service.dart';
import 'home_screen.dart';
import 'login_screen.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;

  String _fullAddress = 'Finding your delivery address...';
  bool _locationReady = false;
  String _statusText = 'Finding your delivery address...';
  double _progress = 0.2;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic),
    );
    _controller.forward();
    _bootApp();
  }

  void _updateStep(double value, String label) {
    if (!mounted) return;
    setState(() {
      if (value > _progress) _progress = value;
      _statusText = label;
    });
  }

  Future<void> _waitForInternet() async {
    final current = await NetworkMonitorService.checkNow();
    if (current != NetworkState.offline) return;

    final completer = Completer<void>();
    void listener() {
      if (NetworkMonitorService.state.value != NetworkState.offline &&
          !completer.isCompleted) {
        completer.complete();
      }
    }

    NetworkMonitorService.state.addListener(listener);
    await completer.future;
    NetworkMonitorService.state.removeListener(listener);
  }

  Future<void> _bootApp() async {
    // Gate splash until real internet is reachable (prevents stale offline cache)
    await _waitForInternet();
    if (!mounted) return;

    final minDelay = Future.delayed(const Duration(milliseconds: 1800));

    // Check if device GPS is OFF and prompt cleanly
    try {
      final serviceOn = await Geolocator.isLocationServiceEnabled();
      if (!serviceOn && mounted) {
        final turnOn = await showDialog<bool>(
          context: context,
          barrierDismissible: true,
          builder: (dCtx) => AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            title: const Row(
              children: [
                Icon(
                  Icons.rocket_launch_rounded,
                  color: Color(0xFF00875A),
                  size: 22,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Turn On Location',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                  ),
                ),
              ],
            ),
            content: const Text(
              'Enable mobile GPS location for accurate 15-minute delivery to your doorstep.',
              style: TextStyle(fontSize: 13.5, color: Color(0xFF475569)),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dCtx, false),
                child: const Text(
                  'SKIP',
                  style: TextStyle(
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00875A),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => Navigator.pop(dCtx, true),
                child: const Text(
                  'TURN ON GPS',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
        );
        if (turnOn == true) {
          await Geolocator.openLocationSettings();
        }
      }
    } catch (_) {}

    _updateStep(0.32, 'Finding your delivery address...');

    // 1. Always fetch fresh live GPS full address (Door No, Street, Area, City, Pincode)
    final gpsAddrFuture = AppPreloadCache.resolveLocation().then((addr) {
      if (!mounted) return;
      setState(() {
        if (addr != null && addr.trim().isNotEmpty) {
          _fullAddress = addr;
          _locationReady = true;
        } else if (!_locationReady) {
          _fullAddress = 'Nellore, Andhra Pradesh';
          _locationReady = true;
        }
      });
    });

    // 2. Full catalog preload (products, categories, banners, offers)
    final catalogFuture = AppPreloadCache.preloadCatalog(
      timeout: const Duration(seconds: 9),
    ).then((_) {
      _updateStep(0.75, 'Preparing product photos...');
    });

    // Smart wait: exits immediately when ready (fast net ~2-3s), max cap 9s
    await Future.wait([
      minDelay,
      gpsAddrFuture,
      catalogFuture,
    ]).timeout(const Duration(seconds: 9), onTimeout: () => const []);

    // 3. Pre-warm top product images into memory cache so HomeScreen is crisp on frame 1
    if (mounted && AppPreloadCache.products.isNotEmpty) {
      await AppPreloadCache.prewarmProductImages(context, maxImages: 8);
    }

    _updateStep(1.0, 'Almost ready!');
    await Future.delayed(const Duration(milliseconds: 450));

    if (!mounted) return;
    final user = FirebaseAuth.instance.currentUser;
    final Widget targetScreen =
        user != null ? const HomeScreen() : const LoginScreen();

    // Smooth PageRouteBuilder enabling Hero flight of the Deliver To address pill
    Navigator.pushReplacement(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 850),
        reverseTransitionDuration: const Duration(milliseconds: 400),
        pageBuilder: (context, animation, secondaryAnimation) => targetScreen,
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeInOutCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: child,
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          Center(
            child: FadeTransition(
              opacity: _fadeAnimation,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Hero-tagged "Deliver to" full address pill flying to HomeScreen header
                    Hero(
                      tag: 'deliver_to_address_hero',
                      flightShuttleBuilder: (
                        flightContext,
                        animation,
                        flightDirection,
                        fromHeroContext,
                        toHeroContext,
                      ) {
                        final curved = CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeInOutCubic,
                        );
                        return AnimatedBuilder(
                          animation: curved,
                          builder: (context, _) {
                            final double t = curved.value;
                            final double radius = 16.0 - (8.0 * t);
                            final double shadowAlpha = 0.24 * (1.0 - (t * 0.65));
                            final double scale = 1.0 + (0.04 * (1.0 - (2 * t - 1).abs()));
                            return Transform.scale(
                              scale: scale,
                              child: Material(
                                type: MaterialType.transparency,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF00875A),
                                    borderRadius: BorderRadius.circular(radius),
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(0xFF00875A)
                                            .withValues(alpha: shadowAlpha),
                                        blurRadius: 16,
                                        offset: const Offset(0, 6),
                                      ),
                                    ],
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.near_me_rounded,
                                        color: Colors.white,
                                        size: 16,
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          'Deliver to: $_fullAddress',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        );
                      },
                      child: Material(
                        type: MaterialType.transparency,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 350),
                          constraints: const BoxConstraints(maxWidth: 320),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          margin: const EdgeInsets.only(bottom: 22),
                          decoration: BoxDecoration(
                            color: _locationReady
                                ? const Color(0xFFECFDF5)
                                : const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: _locationReady
                                  ? const Color(0xFFA7F3D0)
                                  : const Color(0xFFE2E8F0),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF00875A)
                                    .withValues(alpha: _locationReady ? 0.08 : 0.02),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Icon(
                                  Icons.near_me_rounded,
                                  size: 18,
                                  color: _locationReady
                                      ? const Color(0xFF00875A)
                                      : const Color(0xFF64748B),
                                ),
                              ),
                              const SizedBox(width: 9),
                              Flexible(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Deliver to',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.3,
                                        color: _locationReady
                                            ? const Color(0xFF059669)
                                            : const Color(0xFF64748B),
                                      ),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      _fullAddress,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        height: 1.25,
                                        fontWeight: FontWeight.w700,
                                        color: _locationReady
                                            ? const Color(0xFF065F46)
                                            : const Color(0xFF334155),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // Flash2Mart App Icon
                    ClipRRect(
                      borderRadius: BorderRadius.circular(28),
                      child: Image.asset(
                        'assets/icon/app_icon.png',
                        width: 136,
                        height: 136,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) {
                          return const Icon(
                            Icons.electric_bolt_rounded,
                            size: 96,
                            color: Color(0xFF00875A),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Live micro progress bar & step text
          Positioned(
            bottom: 42,
            left: 48,
            right: 48,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0.0, end: _progress),
                    duration: const Duration(milliseconds: 350),
                    curve: Curves.easeOutCubic,
                    builder: (context, val, _) {
                      return LinearProgressIndicator(
                        value: val,
                        minHeight: 4,
                        backgroundColor: const Color(0xFFE2E8F0),
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          Color(0xFF00875A),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: Text(
                    _statusText,
                    key: ValueKey(_statusText),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFF64748B),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
