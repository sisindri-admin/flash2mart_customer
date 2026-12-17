import 'package:flutter/material.dart';
import '../services/network_monitor_service.dart';

/// Global wrapper placed inside `MaterialApp.builder` that:
/// 1. Blocks stale offline Firestore cache behind a clean No-Internet screen
///    with a RETRY button and auto-dismiss when connection returns.
/// 2. Shows a subtle floating bottom pill when internet speed is slow.
class NetworkStatusOverlay extends StatefulWidget {
  final Widget child;

  const NetworkStatusOverlay({super.key, required this.child});

  @override
  State<NetworkStatusOverlay> createState() => _NetworkStatusOverlayState();
}

class _NetworkStatusOverlayState extends State<NetworkStatusOverlay>
    with WidgetsBindingObserver {
  bool _isRetrying = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NetworkMonitorService.startMonitoring();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      NetworkMonitorService.checkNow();
    }
  }

  Future<void> _onRetry() async {
    if (_isRetrying) return;
    setState(() => _isRetrying = true);
    await NetworkMonitorService.checkNow();
    if (mounted) {
      setState(() => _isRetrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<NetworkState>(
      valueListenable: NetworkMonitorService.state,
      builder: (context, netState, _) {
        return Stack(
          children: [
            widget.child,

            // Floating bottom popup when internet is slow (non-blocking)
            AnimatedPositioned(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              left: 16,
              right: 16,
              bottom: netState == NetworkState.slow ? 22 : -90,
              child: SafeArea(
                top: false,
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFB45309),
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 12,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          Icons.signal_wifi_statusbar_connected_no_internet_4_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Your internet is slow — కొంచెం ఆగండి...',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Full-screen blocker when device has no internet
            if (netState == NetworkState.offline)
              Positioned.fill(
                child: Material(
                  color: Colors.white,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 96,
                            height: 96,
                            decoration: const BoxDecoration(
                              color: Color(0xFFFEF2F2),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.wifi_off_rounded,
                              size: 46,
                              color: Color(0xFFDC2626),
                            ),
                          ),
                          const SizedBox(height: 22),
                          const Text(
                            'No Internet Connection',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            'దయచేసి మీ మొబైల్ డేటా లేదా Wi-Fi ని ఆన్ చేయండి.\nOnline రాగానే యాప్ ఆటోమేటిక్‌గా ఓపెన్ అవుతుంది.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.45,
                              color: Color(0xFF475569),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 26),
                          SizedBox(
                            width: 190,
                            height: 46,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF00875A),
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: _isRetrying ? null : _onRetry,
                              icon: _isRetrying
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.refresh_rounded, size: 19),
                              label: Text(
                                _isRetrying ? 'CHECKING...' : 'RETRY',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
