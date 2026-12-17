import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';

/// Shared in-memory preload cache populated during SplashScreen
/// so HomeScreen & Explore screens render products, categories,
/// banners & full delivery address on frame 1 with zero delay.
class AppPreloadCache {
  static List<QueryDocumentSnapshot> products = const [];
  static List<QueryDocumentSnapshot> categories = const [];
  static List<QueryDocumentSnapshot> banners = const [];
  static List<QueryDocumentSnapshot> offers = const [];
  static Map<String, dynamic>? customerProfile;

  static String? address;
  static bool addressIsSaved = false;
  static double? lat;
  static double? lng;
  static bool catalogLoaded = false;

  /// Loads saved customer profile & exact Door No / Area address from Firestore.
  static Future<String?> preloadCustomerProfile() async {
    try {
      final User? user = FirebaseAuth.instance.currentUser;
      if (user == null) return null;

      final doc = await FirebaseFirestore.instance
          .collection('customers')
          .doc(user.uid)
          .get()
          .timeout(const Duration(seconds: 5));

      if (!doc.exists || doc.data() == null) return null;
      final data = doc.data()!;
      customerProfile = data;

      final savedAddr = (data['address'] ?? '').toString().trim();
      final savedLat = data['latitude'] ?? data['customerLat'];
      final savedLng = data['longitude'] ?? data['customerLng'];
      if (savedLat is num) lat = savedLat.toDouble();
      if (savedLng is num) lng = savedLng.toDouble();

      if (savedAddr.isNotEmpty &&
          savedAddr != 'Fetch Live Location...' &&
          savedAddr != 'Location Detected' &&
          savedAddr != 'GPS Off - Select Manually') {
        address = savedAddr;
        addressIsSaved = true;
        return savedAddr;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Loads products, categories, banners & offers in parallel.
  /// Exits immediately as soon as Firestore responds (hard cap: [timeout]).
  static Future<void> preloadCatalog({
    Duration timeout = const Duration(seconds: 9),
  }) async {
    Future<List<QueryDocumentSnapshot>> safeGet(
      Future<QuerySnapshot> query,
    ) async {
      try {
        final snap = await query.timeout(timeout);
        return snap.docs;
      } catch (_) {
        return const [];
      }
    }

    try {
      final results = await Future.wait([
        safeGet(
          FirebaseFirestore.instance
              .collection('products')
              .where('isApproved', isEqualTo: true)
              .get(),
        ),
        safeGet(FirebaseFirestore.instance.collection('categories').get()),
        safeGet(FirebaseFirestore.instance.collection('banners').get()),
        safeGet(FirebaseFirestore.instance.collection('offers').get()),
      ]);

      if (results[0].isNotEmpty) products = results[0];
      if (results[1].isNotEmpty) categories = results[1];
      if (results[2].isNotEmpty) banners = results[2];
      if (results[3].isNotEmpty) offers = results[3];
      catalogLoaded = products.isNotEmpty || categories.isNotEmpty;
    } catch (_) {}
  }

  /// Resolves full GPS address (Door No/Street, Area/SubLocality, City, Pincode).
  /// Preserves saved Firestore address when already present.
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
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return address;
      }

      Position? pos = await Geolocator.getLastKnownPosition();
      pos ??= await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 5),
        ),
      );

      lat = pos.latitude;
      lng = pos.longitude;

      // If user already has a saved full Door No + Area address, keep it intact
      if (addressIsSaved && (address ?? '').trim().isNotEmpty) {
        return address;
      }

      try {
        final placemarks =
            await placemarkFromCoordinates(pos.latitude, pos.longitude)
                .timeout(const Duration(seconds: 4));
        if (placemarks.isNotEmpty) {
          final p = placemarks.first;
          final parts = <String>[];
          final street = (p.street ?? '').trim();
          final subLocality = (p.subLocality ?? '').trim();
          final locality = (p.locality ?? '').trim();
          final postalCode = (p.postalCode ?? '').trim();

          if (street.isNotEmpty) parts.add(street);
          if (subLocality.isNotEmpty && subLocality != street) {
            parts.add(subLocality);
          }
          if (locality.isNotEmpty) parts.add(locality);
          if (postalCode.isNotEmpty) parts.add(postalCode);

          if (parts.isNotEmpty) {
            address = parts.join(', ');
          } else if ((p.administrativeArea ?? '').trim().isNotEmpty) {
            address = p.administrativeArea!.trim();
          }
        }
      } catch (_) {
        address ??=
            '${pos.latitude.toStringAsFixed(4)}, ${pos.longitude.toStringAsFixed(4)}';
      }
      return address;
    } catch (_) {
      return address;
    }
  }

  /// Pre-decodes the first [maxImages] product thumbnails into Flutter's
  /// ImageCache so HomeScreen opens with crisp visible photos on frame 1.
  static Future<void> prewarmProductImages(
    BuildContext context, {
    int maxImages = 8,
  }) async {
    if (products.isEmpty) return;
    final List<Future<void>> tasks = [];
    int count = 0;

    for (final doc in products) {
      if (count >= maxImages) break;
      final data = doc.data() as Map<String, dynamic>?;
      if (data == null) continue;

      String raw = (data['imageUrl'] ?? data['imageBase64'] ?? data['image'] ?? '')
          .toString()
          .trim();
      if (raw.isEmpty && data['images'] is List && (data['images'] as List).isNotEmpty) {
        raw = data['images'][0].toString().trim();
      }
      if (raw.isEmpty) continue;

      ImageProvider? provider;
      if (raw.startsWith('http://') || raw.startsWith('https://')) {
        provider = NetworkImage(raw);
      } else {
        try {
          final clean = raw.contains(',') ? raw.split(',').last : raw;
          final bytes = base64Decode(clean.trim());
          provider = MemoryImage(bytes);
        } catch (_) {}
      }

      if (provider != null) {
        count++;
        tasks.add(
          precacheImage(provider, context).catchError((_) {}),
        );
      }
    }

    if (tasks.isEmpty) return;
    try {
      await Future.wait(tasks).timeout(const Duration(milliseconds: 1600));
    } catch (_) {}
  }
}
