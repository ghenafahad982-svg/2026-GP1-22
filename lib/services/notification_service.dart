import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../firebase_options.dart';

Future<void> dismissRaqeebIncident(String incidentId) async {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) {
    throw Exception('not_signed_in');
  }
  final token = await user.getIdToken();
  if (token == null || token.isEmpty) {
    throw Exception('missing_token');
  }
  final uri = Uri.parse(
    'https://raqeebserver.onrender.com/incidents/'
    '${Uri.encodeComponent(incidentId)}/action',
  );
  final response = await http
      .post(
        uri,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: jsonEncode({'action': 'dismiss'}),
      )
      .timeout(const Duration(seconds: 30));
  if (response.statusCode != 200) {
    throw Exception('dismiss_failed_${response.statusCode}');
  }
  final result = jsonDecode(response.body);
  if (result is! Map<String, dynamic> || result['success'] != true) {
    throw Exception('invalid_dismiss_response');
  }
}

Future<void> _dismissNotification(NotificationResponse response) async {
  final incidentId = response.payload;
  if (incidentId == null || incidentId.isEmpty) return;
  try {
    await dismissRaqeebIncident(incidentId);
    final id = response.id;
    if (id != null) {
      await FlutterLocalNotificationsPlugin().cancel(id: id);
    }
    debugPrint('Incident dismissed successfully: $incidentId');
  } catch (error) {
    // Keep the notification on failure so the officer can retry.
    debugPrint('Incident dismissal failed: $error');
  }
}

@pragma('vm:entry-point')
void raqeebNotificationActionBackground(NotificationResponse response) async {
  if (response.actionId != 'dismiss_incident') return;
  try {
    WidgetsFlutterBinding.ensureInitialized();
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
    await _dismissNotification(response);
  } catch (error) {
    debugPrint('Background action failed: $error');
  }
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  final ValueNotifier<int> openAlerts = ValueNotifier<int>(0);
  bool _pendingOpen = false;
  bool _initialized = false;

  bool takeOpenAlerts() {
    final pending = _pendingOpen;
    _pendingOpen = false;
    return pending;
  }

  void _handleResponse(NotificationResponse response) {
    if (response.actionId == 'dismiss_incident') {
      _dismissNotification(response);
      return;
    }
    if (response.payload?.isNotEmpty != true) return;
    _pendingOpen = true;
    openAlerts.value++;
  }

  Future<void> handleLaunch() async {
    final details = await _notifications.getNotificationAppLaunchDetails();
    final response = details?.notificationResponse;
    if (details?.didNotificationLaunchApp == true && response != null) {
      _handleResponse(response);
    }
  }

  Future<void> initialize() async {
    if (_initialized) return;
    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    final iosSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
      notificationCategories: [
        for (final ar in [false, true])
          DarwinNotificationCategory(
            ar ? 'raqeeb_incident_ar' : 'raqeeb_incident',
            actions: [
              DarwinNotificationAction.plain(
                'view_incident',
                ar ? 'عرض التنبيهات' : 'View',
                options: {DarwinNotificationActionOption.foreground},
              ),
              DarwinNotificationAction.plain(
                'dismiss_incident',
                ar ? 'استبعاد' : 'Dismiss',
              ),
            ],
          ),
      ],
    );
    await _notifications.initialize(
      settings: InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
      ),
      onDidReceiveNotificationResponse: _handleResponse,
      onDidReceiveBackgroundNotificationResponse:
          raqeebNotificationActionBackground,
    );
    _initialized = true;
  }

  Future<void> showIncidentNotification({
    required String incidentId,
    required String title,
    required String body,
  }) async {
    await initialize();

    // Refresh the preference cache: FCM may run in a background isolate.
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final ar = prefs.getString('languageCode') != 'en';
    debugPrint('Notification language: ${ar ? 'ar' : 'en'}');

    final lower = body.toLowerCase();
    final isKnife = lower.contains('knife') || body.contains('سكين');
    final isFirearm =
        lower.contains('pistol') ||
        lower.contains('firearm') ||
        lower.contains('gun') ||
        body.contains('سلاح ناري');
    final String localizedBody;
    if (isKnife) {
      localizedBody = ar ? 'تم اكتشاف سكين' : 'Knife detected';
    } else if (isFirearm) {
      localizedBody = ar ? 'تم اكتشاف سلاح ناري' : 'Firearm detected';
    } else {
      localizedBody = ar ? 'تم اكتشاف تهديد' : 'Threat detected';
    }

    final androidDetails = AndroidNotificationDetails(
      'raqeeb_alerts_v1',
      'Raqeeb Threat Alerts',
      channelDescription: 'Notifications for detected threat incidents',
      visibility: NotificationVisibility.public,
      category: AndroidNotificationCategory.alarm,
      playSound: true,
      enableVibration: true,
      ongoing: true,
      autoCancel: false,
      importance: Importance.max,
      priority: Priority.high,
      actions: [
        AndroidNotificationAction(
          'view_incident',
          ar ? 'عرض التنبيهات' : 'View',
          showsUserInterface: true,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          'dismiss_incident',
          ar ? 'استبعاد' : 'Dismiss',
          cancelNotification: false,
        ),
      ],
    );
    final details = NotificationDetails(
      android: androidDetails,
      iOS: DarwinNotificationDetails(
        categoryIdentifier: ar ? 'raqeeb_incident_ar' : 'raqeeb_incident',
      ),
    );
    await _notifications.show(
      id: incidentId.hashCode & 0x7fffffff,
      title: ar ? 'تنبيه رقيب' : 'Raqeeb Alert',
      body: localizedBody,
      notificationDetails: details,
      payload: incidentId,
    );
  }
}
