import 'dart:async';
import 'dart:io';

import 'package:mailer/mailer.dart' as mailer;
import 'package:mailer/smtp_server.dart' as smtp;

import 'environment.dart';

/// A single transactional email queued for delivery.
class EmailMessage {
  const EmailMessage({required this.to, required this.subject, required this.textBody, this.htmlBody});

  /// Recipient address.
  final String to;

  final String subject;

  /// Plain-text body. Always present so clients without HTML support still
  /// render something useful.
  final String textBody;

  /// Optional HTML body.
  final String? htmlBody;
}

/// Sends [EmailMessage]s.
///
/// The dispatcher depends on this abstraction so tests can capture messages
/// without opening an SMTP connection.
abstract class EmailSender {
  Future<void> send(EmailMessage message);
}

/// An [EmailSender] that holds resources (such as a persistent SMTP
/// connection) and should be closed when a batch finishes.
abstract class ClosableEmailSender implements EmailSender {
  Future<void> close();
}

/// SMTP configuration read from the process environment.
///
/// | Variable | Default | Purpose |
/// |---|---|---|
/// | `SMTP_HOST` | `localhost` (emulator) | Relay host. Outside the emulator, email stays disabled unless this is set. |
/// | `SMTP_PORT` | `1025` | Relay port. Mailpit listens on 1025 by default. |
/// | `SMTP_SSL` | `false` | Connect with implicit TLS. |
/// | `SMTP_ALLOW_INSECURE` | inverse of `SMTP_SSL` | Allow a plaintext connection when the server does not offer STARTTLS. |
/// | `SMTP_USERNAME` / `SMTP_PASSWORD` | unset | Optional SMTP auth. |
/// | `EMAIL_FROM` | `notifications@aclub.local` | Envelope/header sender address. |
/// | `EMAIL_FROM_NAME` | `AClub` | Sender display name. |
/// | `APP_BASE_URL` | `http://localhost:5002` (emulator) / `https://aclub2.web.app` | Prefix used to turn in-app links into absolute URLs. |
class EmailConfig {
  const EmailConfig({
    required this.enabled,
    required this.host,
    required this.port,
    required this.ssl,
    required this.allowInsecure,
    required this.fromAddress,
    required this.fromName,
    required this.appBaseUrl,
    this.username,
    this.password,
  });

  /// Reads configuration from [environment] (the process environment by
  /// default).
  factory EmailConfig.fromEnvironment([Map<String, String>? environment]) {
    final env = environment ?? processEnvironment;
    final isEmulator = isFirebaseEmulatorEnvironment(env);

    final configuredHost = _nonEmpty(env['SMTP_HOST']);
    final ssl = _parseBool(env['SMTP_SSL']) ?? false;

    // Locally we default to Mailpit so notifications are delivered without any
    // setup. In production email is opt-in: a missing SMTP_HOST means "no
    // email", and the dispatcher logs instead of failing.
    final enabled = configuredHost != null || isEmulator;

    return EmailConfig(
      enabled: enabled,
      host: configuredHost ?? 'localhost',
      port: int.tryParse(env['SMTP_PORT']?.trim() ?? '') ?? 1025,
      ssl: ssl,
      allowInsecure: _parseBool(env['SMTP_ALLOW_INSECURE']) ?? !ssl,
      username: _nonEmpty(env['SMTP_USERNAME']),
      password: _nonEmpty(env['SMTP_PASSWORD']),
      fromAddress: _nonEmpty(env['EMAIL_FROM']) ?? 'notifications@aclub.local',
      fromName: _nonEmpty(env['EMAIL_FROM_NAME']) ?? 'AClub',
      appBaseUrl:
          _nonEmpty(env['APP_BASE_URL']) ?? (isEmulator ? 'http://localhost:5002' : 'https://aclub2.web.app'),
    );
  }

  /// Whether email delivery is configured at all.
  final bool enabled;

  final String host;
  final int port;

  /// Whether to use implicit TLS (SMTPS).
  final bool ssl;

  /// Whether to accept a plaintext connection when STARTTLS is unavailable.
  /// Mailpit speaks plain SMTP, so this defaults to `true` unless SSL is on.
  final bool allowInsecure;

  final String? username;
  final String? password;

  final String fromAddress;
  final String fromName;

  /// Absolute base URL used to build links in email bodies.
  final String appBaseUrl;
}

final _smtpPermanentReplyPattern = RegExp(r'(?:^|\s)5\d{2}(?:\s|-|$)');

/// Returns `true` if [error] represents a transient transport or temporary
/// server failure that is worth retrying.
///
/// Permanent failures (authentication errors, TLS policy mismatches, invalid
/// message validation, or SMTP `5xx` rejections) return `false`.
bool isTransientEmailError(Object error) {
  if (error is mailer.SmtpClientAuthenticationException ||
      error is mailer.SmtpUnsecureException ||
      error is mailer.SmtpMessageValidationException) {
    return false;
  }
  if (error is mailer.SmtpNoGreetingException ||
      error is SocketException ||
      error is TimeoutException ||
      error is HandshakeException ||
      error is TlsException) {
    return true;
  }
  if (error is mailer.SmtpClientCommunicationException) {
    return !_smtpPermanentReplyPattern.hasMatch(error.message);
  }
  return false;
}

/// Wraps an [EmailSender] with bounded retries and exponential backoff for
/// transient failures.
class RetryingEmailSender implements ClosableEmailSender {
  RetryingEmailSender(
    this.inner, {
    this.maxAttempts = 3,
    this.initialDelay = const Duration(milliseconds: 500),
    this.maxDelay = const Duration(seconds: 4),
    Future<void> Function(Duration)? sleep,
    bool Function(Object error)? isRetryable,
    void Function(Object error, int attempt, Duration delay)? onRetry,
  })  : assert(maxAttempts >= 1),
        _sleep = sleep ?? Future<void>.delayed,
        _isRetryable = isRetryable ?? isTransientEmailError,
        _onRetry = onRetry;

  final EmailSender inner;
  final int maxAttempts;
  final Duration initialDelay;
  final Duration maxDelay;
  final Future<void> Function(Duration) _sleep;
  final bool Function(Object error) _isRetryable;
  final void Function(Object error, int attempt, Duration delay)? _onRetry;

  @override
  Future<void> send(EmailMessage email) async {
    for (var attempt = 1; ; attempt++) {
      try {
        await inner.send(email);
        return;
      } catch (error) {
        if (attempt >= maxAttempts || !_isRetryable(error)) {
          rethrow;
        }
        final delay = _backoffForAttempt(attempt);
        _onRetry?.call(error, attempt, delay);
        await _sleep(delay);
      }
    }
  }

  Duration _backoffForAttempt(int attempt) {
    final multiplier = 1 << (attempt - 1);
    final rawMs = initialDelay.inMilliseconds * multiplier;
    final clampedMs = rawMs > maxDelay.inMilliseconds ? maxDelay.inMilliseconds : rawMs;
    return Duration(milliseconds: clampedMs);
  }

  @override
  Future<void> close() async {
    final target = inner;
    if (target is ClosableEmailSender) {
      await target.close();
    }
  }
}

/// Sends email through an SMTP relay (Mailpit locally, a transactional
/// provider in production).
///
/// When [persistent] is `true`, reuses a single [mailer.PersistentConnection]
/// across multiple [send] calls until [close] is called.
class SmtpEmailSender implements ClosableEmailSender {
  SmtpEmailSender(this.config, {this.persistent = false});

  final EmailConfig config;
  final bool persistent;

  mailer.PersistentConnection? _connection;
  bool _closed = false;

  smtp.SmtpServer _buildServer() => smtp.SmtpServer(
        config.host,
        port: config.port,
        ssl: config.ssl,
        allowInsecure: config.allowInsecure,
        username: config.username,
        password: config.password,
      );

  mailer.Message _buildMessage(EmailMessage email) {
    final message = mailer.Message()
      ..from = mailer.Address(config.fromAddress, config.fromName)
      ..recipients.add(email.to)
      ..subject = email.subject
      ..text = email.textBody;

    final htmlBody = email.htmlBody;
    if (htmlBody != null) {
      message.html = htmlBody;
    }
    return message;
  }

  @override
  Future<void> send(EmailMessage email) async {
    final message = _buildMessage(email);
    if (persistent) {
      if (_closed) {
        throw StateError('Cannot send on a closed SmtpEmailSender.');
      }
      _connection ??= mailer.PersistentConnection(_buildServer(), timeout: const Duration(seconds: 15));
      await _connection!.send(message);
      return;
    }

    await mailer.send(message, _buildServer(), timeout: const Duration(seconds: 15));
  }

  @override
  Future<void> close() async {
    _closed = true;
    final connection = _connection;
    _connection = null;
    if (connection != null) {
      await connection.close();
    }
  }
}

/// The rendered parts of a notification email.
class NotificationEmail {
  const NotificationEmail({required this.subject, required this.textBody, required this.htmlBody});

  final String subject;
  final String textBody;
  final String htmlBody;
}

/// Renders a notification as an email.
///
/// [link] is an in-app route such as `/events/abc123`; it is made absolute with
/// [appBaseUrl] so recipients can tap it from their mail client.
NotificationEmail composeNotificationEmail({
  required String title,
  required String message,
  required String? link,
  required String appBaseUrl,
}) {
  final url = _absoluteUrl(link, appBaseUrl);

  final text = StringBuffer(message);
  if (url != null) {
    text
      ..writeln()
      ..writeln()
      ..writeln('View in AClub: $url');
  }

  final html = StringBuffer()
    ..writeln('<div style="font-family: -apple-system, Segoe UI, Roboto, Helvetica, Arial, sans-serif; line-height: 1.5;">')
    ..writeln('  <h2 style="margin: 0 0 12px;">${_escapeHtml(title)}</h2>')
    ..writeln('  <p style="margin: 0 0 16px;">${_escapeHtml(message)}</p>');
  if (url != null) {
    html
      ..writeln('  <p style="margin: 0;">')
      ..writeln('    <a href="${_escapeHtml(url)}">View in AClub</a>')
      ..writeln('  </p>');
  }
  html.writeln('</div>');

  return NotificationEmail(
    subject: title,
    textBody: text.toString().trimRight(),
    htmlBody: html.toString().trimRight(),
  );
}

String? _absoluteUrl(String? link, String appBaseUrl) {
  final trimmedLink = link?.trim();
  if (trimmedLink == null || trimmedLink.isEmpty) return null;
  if (trimmedLink.startsWith('http://') || trimmedLink.startsWith('https://')) {
    return trimmedLink;
  }

  final base = appBaseUrl.trim();
  if (base.isEmpty) return trimmedLink;

  final normalizedBase = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  final path = trimmedLink.startsWith('/') ? trimmedLink : '/$trimmedLink';
  return '$normalizedBase$path';
}

String _escapeHtml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

String? _nonEmpty(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

bool? _parseBool(String? value) {
  switch (value?.trim().toLowerCase()) {
    case null:
    case '':
      return null;
    case '1':
    case 'true':
    case 'yes':
    case 'on':
      return true;
    case '0':
    case 'false':
    case 'no':
    case 'off':
      return false;
    default:
      return null;
  }
}
