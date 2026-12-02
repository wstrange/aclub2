import 'dart:async';
import 'dart:io';

import 'package:aclub_functions/src/email_sender.dart';
import 'package:aclub_functions/src/notification_dispatcher.dart';
import 'package:mailer/mailer.dart' as mailer;
import 'package:shared_models/shared_models.dart';
import 'package:test/test.dart';

UserProfile _profile({
  String? email = 'member@example.com',
  bool emailEnabled = true,
  bool pushEnabled = true,
  bool inAppEnabled = true,
  List<String> fcmTokens = const [],
}) =>
    UserProfile(
      id: 'user-1',
      firstName: 'Ada',
      lastName: 'Lovelace',
      email: email,
      emergencyContactName: 'Charles Babbage',
      emergencyContactPhone: '555-0100',
      fcmTokens: fcmTokens,
      notificationPreferences: NotificationPreferences(
        pushEnabled: pushEnabled,
        emailEnabled: emailEnabled,
        inAppEnabled: inAppEnabled,
      ),
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  group('EmailConfig', () {
    test('defaults to local Mailpit inside the emulator', () {
      final config = EmailConfig.fromEnvironment({'FUNCTIONS_EMULATOR': 'true'});

      expect(config.enabled, isTrue);
      expect(config.host, 'localhost');
      expect(config.port, 1025);
      expect(config.ssl, isFalse);
      expect(config.allowInsecure, isTrue);
      expect(config.username, isNull);
      expect(config.password, isNull);
      expect(config.fromAddress, 'notifications@aclub.local');
      expect(config.fromName, 'AClub');
      expect(config.appBaseUrl, 'http://localhost:5002');
    });

    test('treats any emulator marker as local', () {
      expect(EmailConfig.fromEnvironment({'FIRESTORE_EMULATOR_HOST': 'localhost:8080'}).enabled, isTrue);
      expect(EmailConfig.fromEnvironment({'FIREBASE_AUTH_EMULATOR_HOST': 'localhost:9099'}).enabled, isTrue);
      expect(EmailConfig.fromEnvironment({'FIREBASE_EMULATOR_HUB': 'localhost:4400'}).enabled, isTrue);
    });

    test('is disabled outside the emulator until SMTP_HOST is set', () {
      final config = EmailConfig.fromEnvironment({});

      expect(config.enabled, isFalse);
      expect(config.appBaseUrl, 'https://aclub2.web.app');
    });

    test('reads explicit SMTP settings', () {
      final config = EmailConfig.fromEnvironment({
        'SMTP_HOST': 'smtp.example.com',
        'SMTP_PORT': '2525',
        'SMTP_SSL': 'true',
        'SMTP_ALLOW_INSECURE': 'false',
        'SMTP_USERNAME': 'mailer',
        'SMTP_PASSWORD': 'hunter2',
        'EMAIL_FROM': 'events@example.com',
        'EMAIL_FROM_NAME': 'Example Club',
        'APP_BASE_URL': 'https://club.example.com/',
      });

      expect(config.enabled, isTrue);
      expect(config.host, 'smtp.example.com');
      expect(config.port, 2525);
      expect(config.ssl, isTrue);
      expect(config.allowInsecure, isFalse);
      expect(config.username, 'mailer');
      expect(config.password, 'hunter2');
      expect(config.fromAddress, 'events@example.com');
      expect(config.fromName, 'Example Club');
      expect(config.appBaseUrl, 'https://club.example.com/');
    });

    test('falls back to defaults for invalid port and blank values', () {
      final config = EmailConfig.fromEnvironment({
        'FUNCTIONS_EMULATOR': 'true',
        'SMTP_PORT': 'not-a-port',
        'EMAIL_FROM': '   ',
        'SMTP_USERNAME': '',
      });

      expect(config.port, 1025);
      expect(config.fromAddress, 'notifications@aclub.local');
      expect(config.username, isNull);
    });
  });

  group('composeNotificationEmail', () {
    test('renders the message and an absolute link', () {
      final email = composeNotificationEmail(
        title: 'Registration Approved: Glacier Trip',
        message: 'You have been approved for "Glacier Trip".',
        link: '/events/evt-123',
        appBaseUrl: 'http://localhost:5002',
      );

      expect(email.subject, 'Registration Approved: Glacier Trip');
      expect(email.textBody, contains('You have been approved for "Glacier Trip".'));
      expect(email.textBody, contains('http://localhost:5002/events/evt-123'));
      expect(email.htmlBody, contains('href="http://localhost:5002/events/evt-123"'));
    });

    test('does not double up slashes between base and link', () {
      final email = composeNotificationEmail(
        title: 'T',
        message: 'M',
        link: 'events/evt-1',
        appBaseUrl: 'https://aclub2.web.app/',
      );

      expect(email.textBody, contains('https://aclub2.web.app/events/evt-1'));
    });

    test('leaves absolute links untouched', () {
      final email = composeNotificationEmail(
        title: 'T',
        message: 'M',
        link: 'https://example.com/events/1',
        appBaseUrl: 'https://aclub2.web.app',
      );

      expect(email.textBody, contains('https://example.com/events/1'));
    });

    test('omits the link section when there is no link', () {
      final email = composeNotificationEmail(title: 'T', message: 'M', link: null, appBaseUrl: 'https://aclub2.web.app');

      expect(email.textBody, 'M');
      expect(email.htmlBody, isNot(contains('View in AClub')));
    });

    test('escapes HTML in the title, message and link', () {
      final email = composeNotificationEmail(
        title: '<b>Trip</b>',
        message: '5 > 3 & "quoted"',
        link: '/events/a?b=1&c=2',
        appBaseUrl: 'https://aclub2.web.app',
      );

      expect(email.htmlBody, contains('&lt;b&gt;Trip&lt;/b&gt;'));
      expect(email.htmlBody, contains('5 &gt; 3 &amp; &quot;quoted&quot;'));
      expect(email.htmlBody, contains('a?b=1&amp;c=2'));
    });
  });

  group('notification channels', () {
    test('lists every channel the profile can receive on', () {
      final profile = _profile(fcmTokens: const ['token-1']);

      expect(notificationChannelsFor(profile), equals(['inApp', 'push', 'email']));
    });

    test('omits push when there are no device tokens', () {
      final profile = _profile();

      expect(notificationChannelsFor(profile), equals(['inApp', 'email']));
    });

    test('omits email when the preference is off', () {
      final profile = _profile(emailEnabled: false, fcmTokens: const ['token-1']);

      expect(notificationChannelsFor(profile), equals(['inApp', 'push']));
    });

    test('omits email when there is no address', () {
      final profile = _profile(email: null);

      expect(notificationChannelsFor(profile), equals(['inApp']));
      expect(wantsEmailNotifications(profile), isFalse);
    });

    test('treats a whitespace-only address as missing', () {
      final profile = _profile(email: '   ');

      expect(wantsEmailNotifications(profile), isFalse);
    });
  });

  group('isTransientEmailError', () {
    test('treats network and temporary SMTP errors as transient', () {
      expect(isTransientEmailError(const SocketException('Connection refused')), isTrue);
      expect(isTransientEmailError(TimeoutException('Timed out')), isTrue);
      expect(isTransientEmailError(mailer.SmtpNoGreetingException('No greeting')), isTrue);
      expect(isTransientEmailError(mailer.SmtpClientCommunicationException('421 4.7.0 Try again later')), isTrue);
      expect(isTransientEmailError(mailer.SmtpClientCommunicationException('450 Greylisted')), isTrue);
    });

    test('treats auth, TLS policy, validation, and 5xx errors as permanent', () {
      expect(isTransientEmailError(mailer.SmtpClientAuthenticationException('Bad credentials')), isFalse);
      expect(isTransientEmailError(mailer.SmtpUnsecureException('STARTTLS required')), isFalse);
      expect(isTransientEmailError(mailer.SmtpMessageValidationException('Invalid', const [])), isFalse);
      expect(isTransientEmailError(mailer.SmtpClientCommunicationException('550 5.1.1 User unknown')), isFalse);
      expect(isTransientEmailError(mailer.SmtpClientCommunicationException('535-5.7.8 Auth failed')), isFalse);
      expect(isTransientEmailError(ArgumentError('bad arg')), isFalse);
    });
  });

  group('RetryingEmailSender', () {
    const sampleEmail = EmailMessage(
      to: 'member@example.com',
      subject: 'Subject',
      textBody: 'Body',
    );

    test('retries transient failures with exponential backoff and succeeds', () async {
      final delays = <Duration>[];
      var calls = 0;
      final inner = _FakeClosableEmailSender((_) async {
        calls++;
        if (calls < 3) {
          throw const SocketException('Temporary reset');
        }
      });

      final sender = RetryingEmailSender(
        inner,
        maxAttempts: 3,
        initialDelay: const Duration(milliseconds: 100),
        maxDelay: const Duration(milliseconds: 250),
        sleep: (delay) async => delays.add(delay),
      );

      await sender.send(sampleEmail);

      expect(calls, 3);
      expect(delays, equals([const Duration(milliseconds: 100), const Duration(milliseconds: 200)]));
    });

    test('clamps backoff delay to maxDelay', () async {
      final delays = <Duration>[];
      var calls = 0;
      final inner = _FakeClosableEmailSender((_) async {
        calls++;
        throw TimeoutException('Timed out');
      });

      final sender = RetryingEmailSender(
        inner,
        maxAttempts: 4,
        initialDelay: const Duration(milliseconds: 200),
        maxDelay: const Duration(milliseconds: 300),
        sleep: (delay) async => delays.add(delay),
      );

      await expectLater(sender.send(sampleEmail), throwsA(isA<TimeoutException>()));
      expect(calls, 4);
      expect(
        delays,
        equals([
          const Duration(milliseconds: 200),
          const Duration(milliseconds: 300),
          const Duration(milliseconds: 300),
        ]),
      );
    });

    test('does not retry permanent failures', () async {
      final delays = <Duration>[];
      var calls = 0;
      final inner = _FakeClosableEmailSender((_) async {
        calls++;
        throw mailer.SmtpClientCommunicationException('550 5.1.1 No such user');
      });

      final sender = RetryingEmailSender(
        inner,
        maxAttempts: 3,
        sleep: (delay) async => delays.add(delay),
      );

      await expectLater(sender.send(sampleEmail), throwsA(isA<mailer.SmtpClientCommunicationException>()));
      expect(calls, 1);
      expect(delays, isEmpty);
    });

    test('forwards close to inner ClosableEmailSender', () async {
      final inner = _FakeClosableEmailSender((_) async {});
      final sender = RetryingEmailSender(inner);

      await sender.close();

      expect(inner.closed, isTrue);
    });
  });
}

class _FakeClosableEmailSender implements ClosableEmailSender {
  _FakeClosableEmailSender(this._onSend);

  final Future<void> Function(EmailMessage message) _onSend;
  bool closed = false;

  @override
  Future<void> send(EmailMessage message) => _onSend(message);

  @override
  Future<void> close() async {
    closed = true;
  }
}
