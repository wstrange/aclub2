import 'dart:io';

import 'package:firebase_admin_sdk/messaging.dart' as admin_messaging;
import 'package:firebase_functions/firebase_functions.dart';
import 'package:shared_models/shared_models.dart';
import 'package:firebase_functions/logger.dart' as logger;
import 'package:google_cloud_firestore/google_cloud_firestore.dart' show FieldValue;

import 'email_sender.dart';

/// FCM error codes that mean a token can never be used again and should be
/// removed from the recipient's profile.
const _invalidTokenCodes = {
  'messaging/invalid-registration-token',
  'messaging/registration-token-not-registered',
};

/// Whether [profile] has opted in to email notifications and has a usable
/// address on file.
bool wantsEmailNotifications(UserProfile profile) {
  final email = profile.email?.trim();
  return profile.notificationPreferences.emailEnabled && email != null && email.isNotEmpty;
}

/// The channels a notification will be delivered on for [profile].
///
/// Push is only listed when the profile actually has device tokens, and email
/// only when the profile has an address, so the stored `channels` list reflects
/// what was attempted rather than what is merely enabled.
List<String> notificationChannelsFor(UserProfile profile) => <String>[
      if (profile.notificationPreferences.inAppEnabled) 'inApp',
      if (profile.notificationPreferences.pushEnabled && profile.fcmTokens.isNotEmpty) 'push',
      if (wantsEmailNotifications(profile)) 'email',
    ];

/// Sends a notification to a single user via in-app, FCM push and email
/// channels, respecting the user's [NotificationPreferences].
///
/// [emailSender] is injected by tests; when omitted an [SmtpEmailSender] is
/// used if email is configured for the current environment.
Future<void> sendNotificationToUser({
  required Firebase firebase,
  required String userId,
  required String title,
  required String message,
  required String link,
  required String type,
  required String sectionId,
  required String eventId,
  EmailSender? emailSender,
}) async {
  final firestore = firebase.adminApp.firestore();

  final userDoc = await firestore.doc('users/$userId').get();
  if (!userDoc.exists) return;

  final UserProfile profile;
  try {
    profile = UserProfile.fromJson({...?userDoc.data(), 'id': userId});
  } on Object catch (error) {
    logger.info('Skipping malformed profile for $userId: $error');
    return;
  }

  final prefs = profile.notificationPreferences;
  final channels = notificationChannelsFor(profile);

  if (prefs.inAppEnabled) {
    final ref = firestore.collection('notifications').doc();
    final notification = NotificationModel(
      id: ref.id,
      recipientId: userId,
      title: title,
      message: message,
      link: link,
      channels: channels,
      isRead: false,
      relatedEventId: eventId,
      relatedSectionId: sectionId,
      createdAt: DateTime.now().toUtc(),
    );
    await ref.set(notification.toJson());
    logger.info('In-app notification written for user $userId (type=$type)');
  }

  if (prefs.pushEnabled && profile.fcmTokens.isNotEmpty) {
    final data = <String, String>{'type': type, 'sectionId': sectionId, 'eventId': eventId, 'link': link};

    if (Platform.environment['FUNCTIONS_EMULATOR'] == 'true') {
      logger.info(
        '[emulator] FCM push skipped (no FCM emulator). '
        'Would send to ${profile.fcmTokens.length} device token(s) for user $userId.',
      );
    } else {
      final messaging = firebase.adminApp.messaging();
      final response = await messaging.sendEachForMulticast(
        admin_messaging.MulticastMessage(
          tokens: profile.fcmTokens,
          notification: admin_messaging.Notification(title: title, body: message),
          data: data,
        ),
      );
      logger.info('FCM push sent to $userId: success=${response.successCount}, failure=${response.failureCount}.');

      // Prune tokens FCM reports as permanently invalid so dead devices do not
      // inflate every future multicast. `responses[i]` corresponds to
      // `profile.fcmTokens[i]`.
      final invalidTokens = <String>[];
      for (var i = 0; i < response.responses.length && i < profile.fcmTokens.length; i++) {
        final result = response.responses[i];
        if (!result.success && _invalidTokenCodes.contains(result.error?.code)) {
          invalidTokens.add(profile.fcmTokens[i]);
        }
      }
      if (invalidTokens.isNotEmpty) {
        await firestore.doc('users/$userId').update({'fcmTokens': FieldValue.arrayRemove(invalidTokens)});
        logger.info('Pruned ${invalidTokens.length} invalid FCM token(s) for $userId.');
      }
    }
  }

  final recipientEmail = profile.email?.trim();
  if (recipientEmail != null && wantsEmailNotifications(profile)) {
    await _sendEmailTo(
      emailSender: emailSender,
      to: recipientEmail,
      title: title,
      message: message,
      link: link,
      userId: userId,
      type: type,
    );
  }
}

EmailSender? _createDefaultEmailSender(EmailConfig config, {bool persistent = false}) {
  if (!config.enabled) return null;
  return RetryingEmailSender(
    SmtpEmailSender(config, persistent: persistent),
    onRetry: (error, attempt, delay) {
      logger.info('Email send attempt $attempt failed ($error); retrying in ${delay.inMilliseconds}ms.');
    },
  );
}

/// Sends one notification email, logging and swallowing transport failures so
/// a misconfigured or unreachable relay cannot fail the surrounding function.
Future<void> _sendEmailTo({
  required EmailSender? emailSender,
  EmailConfig? emailConfig,
  required String to,
  required String title,
  required String message,
  required String link,
  required String userId,
  required String type,
}) async {
  final config = emailConfig ?? EmailConfig.fromEnvironment();
  final sender = emailSender ?? _createDefaultEmailSender(config);

  if (sender == null) {
    logger.info('Email delivery is not configured; skipping email for user $userId (type=$type).');
    return;
  }

  final email = composeNotificationEmail(title: title, message: message, link: link, appBaseUrl: config.appBaseUrl);

  try {
    await sender.send(
      EmailMessage(to: to, subject: email.subject, textBody: email.textBody, htmlBody: email.htmlBody),
    );
    logger.info('Email notification sent to $to for user $userId (type=$type).');
  } catch (error, stackTrace) {
    logger.error('Failed to email $to for user $userId (type=$type): $error\n$stackTrace');
  }
}

/// Notifies all interested members of [sectionId] that a new event is available.
/// Respects [NotificationPreferences.notifyForNewEvents].
Future<void> notifySectionMembersOfEvent({
  required Firebase firebase,
  required String sectionId,
  required String eventId,
  required String title,
  required String message,
  required String type,
  EmailSender? emailSender,
}) async {
  final firestore = firebase.adminApp.firestore();
  final link = '/events/$eventId';
  final data = <String, String>{'type': type, 'sectionId': sectionId, 'eventId': eventId, 'link': link};

  try {
    // FCM Push via Topic (O(1) broadcast for all subscribed section members)
    final topic = sectionEventsTopic(sectionId);
    if (Platform.environment['FUNCTIONS_EMULATOR'] == 'true') {
      logger.info(
        '[emulator] FCM topic push: topic="$topic", title="$title", eventId=$eventId.',
      );
    } else {
      final messaging = firebase.adminApp.messaging();
      final topicMessage = admin_messaging.TopicMessage(
        topic: topic,
        notification: admin_messaging.Notification(title: title, body: message),
        data: data,
      );
      final messageId = await messaging.send(topicMessage);
      logger.info('FCM topic push sent to $topic: messageId=$messageId.');
    }

    final inAppRecipients = <String>[];
    final emailRecipients = <String, String>{};
    final membersQuery = await firestore.collection('sections/$sectionId/members').get();
    for (final member in membersQuery.docs) {
      final profileDoc = await firestore.doc('users/${member.id}').get();
      if (!profileDoc.exists) continue;

      final UserProfile profile;
      try {
        profile = UserProfile.fromJson({...?profileDoc.data(), 'id': member.id});
      } on Object catch (error) {
        logger.info('Skipping malformed profile for ${member.id}: $error');
        continue;
      }

      final prefs = profile.notificationPreferences;
      if (!prefs.notifyForNewEvents) continue;

      if (prefs.inAppEnabled) {
        inAppRecipients.add(member.id);
      }

      final email = profile.email?.trim();
      if (email != null && wantsEmailNotifications(profile)) {
        emailRecipients[member.id] = email;
      }
    }

    // In-app notifications
    for (final userId in inAppRecipients) {
      final ref = firestore.collection('notifications').doc();
      final notification = NotificationModel(
        id: ref.id,
        recipientId: userId,
        title: title,
        message: message,
        link: link,
        channels: [
          'inApp',
          if (emailRecipients.containsKey(userId)) 'email',
        ],
        isRead: false,
        relatedEventId: eventId,
        relatedSectionId: sectionId,
        createdAt: DateTime.now().toUtc(),
      );
      await ref.set(notification.toJson());
    }
    if (inAppRecipients.isNotEmpty) {
      logger.info('In-app notifications written for ${inAppRecipients.length} member(s).');
    }

    // Email notifications. Delivery failures are logged per recipient so one
    // bad address cannot stop the rest of the section. When using the default
    // SMTP sender, reuse one persistent connection across the batch.
    if (emailRecipients.isNotEmpty) {
      final config = EmailConfig.fromEnvironment();
      final createdSender = emailSender == null ? _createDefaultEmailSender(config, persistent: true) : null;
      final effectiveSender = emailSender ?? createdSender;
      try {
        for (final entry in emailRecipients.entries) {
          await _sendEmailTo(
            emailSender: effectiveSender,
            emailConfig: config,
            to: entry.value,
            title: title,
            message: message,
            link: link,
            userId: entry.key,
            type: type,
          );
        }
      } finally {
        if (createdSender is ClosableEmailSender) {
          await createdSender.close();
        }
      }
      logger.info('Email notifications attempted for ${emailRecipients.length} member(s).');
    }
  } catch (error, stackTrace) {
    logger.error('Failed to notify section members for event $eventId: $error\n$stackTrace');
  }
}

/// Notifies trip leaders and creator of an event that a member has withdrawn
/// their registration.
///
Future<void> notifyTripLeadersOfWithdrawal({
  required Firebase firebase,
  required String sectionId,
  required String eventId,
  required String eventTitle,
  required Map<String, dynamic> eventData,
  required String withdrawingUserId,
}) async {
  final firestore = firebase.adminApp.firestore();

  // Find withdrawing member's name
  String memberName = 'A member';
  final memberDoc = await firestore.doc('users/$withdrawingUserId').get();
  if (memberDoc.exists) {
    final data = memberDoc.data();
    final first = data?['firstName']?.toString() ?? '';
    final last = data?['lastName']?.toString() ?? '';
    final full = '$first $last'.trim();
    if (full.isNotEmpty) {
      memberName = full;
    }
  }

  // Collect unique leader IDs (tripLeaderIds + creatorId)
  final leaders = <String>{};
  final tripLeaderIds = eventData['tripLeaderIds'];
  if (tripLeaderIds is List) {
    for (final id in tripLeaderIds) {
      if (id != null && id.toString().isNotEmpty) {
        leaders.add(id.toString());
      }
    }
  }
  final creatorId = eventData['creatorId']?.toString();
  if (creatorId != null && creatorId.isNotEmpty) {
    leaders.add(creatorId);
  }

  // Don't notify the withdrawing member themselves if they are listed as a leader
  leaders.remove(withdrawingUserId);

  for (final leaderId in leaders) {
    await sendNotificationToUser(
      firebase: firebase,
      userId: leaderId,
      title: 'Withdrawal: $eventTitle',
      message: '$memberName has withdrawn from "$eventTitle".',
      link: '/events/$eventId',
      type: 'registration_withdrawn',
      sectionId: sectionId,
      eventId: eventId,
    );
  }
}

/// Notifies trip leaders and creator of an event that an applicant submitted a
/// pending registration request.
Future<void> notifyTripLeadersOfPendingRegistration({
  required Firebase firebase,
  required String sectionId,
  required String eventId,
  required String eventTitle,
  required Map<String, dynamic> eventData,
  required String applicantUserId,
}) async {
  final firestore = firebase.adminApp.firestore();

  // Find applicant name
  String applicantName = 'A member';
  final applicantDoc = await firestore.doc('users/$applicantUserId').get();
  if (applicantDoc.exists) {
    final data = applicantDoc.data();
    final first = data?['firstName']?.toString() ?? '';
    final last = data?['lastName']?.toString() ?? '';
    final full = '$first $last'.trim();
    if (full.isNotEmpty) {
      applicantName = full;
    }
  }

  // Collect unique leader IDs (tripLeaderIds + creatorId)
  final leaders = <String>{};
  final tripLeaderIds = eventData['tripLeaderIds'];
  if (tripLeaderIds is List) {
    for (final id in tripLeaderIds) {
      if (id != null && id.toString().isNotEmpty) {
        leaders.add(id.toString());
      }
    }
  }
  final creatorId = eventData['creatorId']?.toString();
  if (creatorId != null && creatorId.isNotEmpty) {
    leaders.add(creatorId);
  }

  // Don't notify the applicant themselves if they are listed as leader
  leaders.remove(applicantUserId);

  for (final leaderId in leaders) {
    await sendNotificationToUser(
      firebase: firebase,
      userId: leaderId,
      title: 'New Registration: $eventTitle',
      message: '$applicantName requested to join "$eventTitle".',
      link: '/events/$eventId',
      type: 'registration_pending',
      sectionId: sectionId,
      eventId: eventId,
    );
  }
}
