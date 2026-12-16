import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import '../services/app_preload_cache.dart';
import 'home_screen.dart';
import 'login_screen.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;
  String _locationLabel = 'Detecting your location...';
  bool _locationReady = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeIn),
    );
    _controller.forward();
    _bootApp();
  }

  Future<void> _bootApp() async {
    final minDelay = Future.delayed(const Duration(milliseconds: 1600));

    // Check if device GPS is OFF and prompt user cleanly if needed
    bool serviceOn = false;
    try {
      serviceOn = await Geolocator.isLocationServiceEnabled();
      if (!serviceOn && mounted) {
        final turnOn = await showDialog<bool>(
          context: context,
          barrierDismissible: true,
          builder: (dCtx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: const Row(
              children: [
                Icon(Icons.rocket_launch_rounded, color: Color(0xFF00875A), size: 22),
                SizedBox(width: 8),
                Expanded(
                  child: Text('Turn On Location', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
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
                child: const Text('SKIP', style: TextStyle(color: Color(0xFF64748B), fontWeight: FontWeight.w700)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00875A),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => Navigator.pop(dCtx, true),
                child: const Text('TURN ON GPS', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        );
        if (turnOn == true) {
          await Geolocator.openLocationSettings();
        }
      }
    } catch (_) {}

    // Run catalog preload + location permission/address fetch in parallel
    final catalogFuture = AppPreloadCache.preloadCatalog();
    final locationFuture = AppPreloadCache.resolveLocation().then((addr) {
      if (!mounted) return;
      setState(() {
        if (addr != null && addr.trim().isNotEmpty) {
          _locationLabel = addr;
          _locationReady = true;
        } else {
          _locationLabel = 'Nellore, AP';
          _locationReady = true;
        }
      });
    });

    await Future.wait([
      minDelay,
      catalogFuture,
      locationFuture,
    ]).timeout(const Duration(seconds: 4), onTimeout: () => const []);

    // Small pause if location just updated so user sees their resolved address briefly
    await Future.delayed(const Duration(milliseconds: 350));

    if (!mounted) return;
    final user = FirebaseAuth.instance.currentUser;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (context) => user != null ? const HomeScreen() : const LoginScreen(),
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
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Rocket / Navigation Location Pill right above the Mart Logo
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    margin: const EdgeInsets.only(bottom: 18),
                    decoration: BoxDecoration(
                      color: _locationReady ? const Color(0xFFECFDF5) : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _locationReady ? const Color(0xFFA7F3D0) : const Color(0xFFE2E8F0),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.near_me_rounded,
                          size: 16,
                          color: _locationReady ? const Color(0xFF00875A) : const Color(0xFF64748B),
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 230),
                          child: Text(
                            _locationLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: _locationReady ? const Color(0xFF047857) : const Color(0xFF475569),
                            ),
                          ),
                        ),
                      ],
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
          const Positioned(
            bottom: 42,
            left: 0,
            right: 0,
            child: Column(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    color: Color(0xFF00875A),
                    strokeWidth: 2.5,
                  ),
                ),
                SizedBox(height: 10),
                Text(
                  '⚡ Preparing fresh catalog & 15-min delivery...',
                  style: TextStyle(color: Color(0xFF64748B), fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
