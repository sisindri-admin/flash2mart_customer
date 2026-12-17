import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';

/// Shared in-memory preload cache populated during SplashScreen
/// so HomeScreen & Explore screens render products, categories,
/// banners & fresh live GPS address on frame 1 with zero delay.
class AppPreloadCache {
  static List<QueryDocumentSnapshot> products = const [];
  static List<QueryDocumentSnapshot> categories = const [];
  static List<QueryDocumentSnapshot> banners = const [];
  static List<QueryDocumentSnapshot> offers = const [];

  static String? address;
  static double? lat;
  static double? lng;
  static bool catalogLoaded = false;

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

  /// Always fetches a fresh live GPS position and full address
  /// (Door No/Street, Area/SubLocality, City, Pincode) on every app open.
  /// Uses last known position only as a fallback if live GPS times out.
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
      if (!serviceEnabled) return null;

      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }

      Position? pos;
      try {
        pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 4),
          ),
        );
      } catch (_) {
        pos = await Geolocator.getLastKnownPosition();
      }

      if (pos == null) return null;

      lat = pos.latitude;
      lng = pos.longitude;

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
        address =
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
