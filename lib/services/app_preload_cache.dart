import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';

/// Shared in-memory preload cache populated during SplashScreen
/// so HomeScreen renders products, categories & live location on frame 1.
class AppPreloadCache {
  static List<QueryDocumentSnapshot> products = const [];
  static List<QueryDocumentSnapshot> categories = const [];
  static String? address;
  static double? lat;
  static double? lng;
  static bool catalogLoaded = false;

  static Future<void> preloadCatalog() async {
    try {
      final results = await Future.wait([
        FirebaseFirestore.instance
            .collection('products')
            .where('isApproved', isEqualTo: true)
            .get(),
        FirebaseFirestore.instance.collection('categories').get(),
      ]).timeout(const Duration(seconds: 4));

      products = results[0].docs;
      categories = results[1].docs;
      catalogLoaded = true;
    } catch (_) {}
  }

  static Future<String?> resolveLocation({
    bool promptServiceIfOff = false,
  }) async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled && promptServiceIfOff) {
        await Geolocator.openLocationSettings();
        await Future.delayed(const Duration(milliseconds: 500));
        serviceEnabled = await Geolocator.isLocationServiceEnabled();
      }
      if (!serviceEnabled) return address;

      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        return address;
      }

      Position? pos = await Geolocator.getLastKnownPosition();
      pos ??= await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 4),
        ),
      );

      lat = pos.latitude;
      lng = pos.longitude;

      try {
        final placemarks = await placemarkFromCoordinates(pos.latitude, pos.longitude)
            .timeout(const Duration(seconds: 3));
        if (placemarks.isNotEmpty) {
          final p = placemarks.first;
          final parts = <String>[
            if ((p.subLocality ?? '').trim().isNotEmpty) p.subLocality!.trim(),
            if ((p.locality ?? '').trim().isNotEmpty) p.locality!.trim(),
          ];
          if (parts.isNotEmpty) {
            address = parts.join(', ');
          } else if ((p.administrativeArea ?? '').trim().isNotEmpty) {
            address = p.administrativeArea!.trim();
          }
        }
      } catch (_) {
        address ??= '${pos.latitude.toStringAsFixed(3)}, ${pos.longitude.toStringAsFixed(3)}';
      }
      return address;
    } catch (_) {
      return address;
    }
  }
}
