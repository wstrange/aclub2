# Email Delivery Reliability & Queueing Approaches

## Current State

Notification emails are sent inline from Cloud Functions via [`SmtpEmailSender`](../functions/lib/src/email_sender.dart) wrapped in `RetryingEmailSender`:

- **Transient-error retries:** `RetryingEmailSender` retries up to 3 attempts with exponential backoff (`500ms` → `1s` → `2s`, capped at `4s`) for transient failures (`SocketException`, `TimeoutException`, `HandshakeException`, `TlsException`, `SmtpNoGreetingException`, and non-`5xx` `SmtpClientCommunicationException` responses such as `421`/`450`).
- **Fail-fast on permanent errors:** Authentication failures, TLS policy mismatches, message validation errors, and SMTP `5xx` rejections fail immediately without retrying.
- **Persistent connection for section broadcasts:** `notifySectionMembersOfEvent` reuses a single `PersistentConnection` across all recipients in a batch and closes it when finished.
- **Non-fatal handler behavior:** Exhausted failures are logged per recipient and swallowed so an SMTP outage does not fail in-app or push notifications.

Because delivery still happens inside the request lifetime of the notification handler, an extended relay outage or Cloud Run instance termination can still drop an email. Below are the longer-term architectural options when durable queueing is needed.

---

## Future Approaches

### 1. Firestore-Backed Outbox Queue + Scheduled Worker

Use a `mail_queue/{docId}` collection in Firestore as a transactional outbox.

- **Enqueue:** Notification handlers write queued email documents (`to`, `subject`, `textBody`, `htmlBody`, `status: 'pending'`, `attempts: 0`, `nextAttemptAt`, `idempotencyKey`, `createdAt`) instead of calling SMTP directly. In-app notification writes and `mail_queue` writes can share a Firestore batch.
- **Worker:**
  - Trigger immediate sends on `mail_queue` document creation via Eventarc.
  - Run a Cloud Scheduler sweep (e.g., every 1–5 minutes) querying `status == 'pending' && nextAttemptAt <= now` to process retries.
  - Claim documents inside a Firestore transaction (`status: 'processing'` with a lease timestamp) to prevent duplicate sends across concurrent workers.
- **Dead-lettering & cleanup:** Move or mark documents as `failed` after `maxAttempts` for alerting/inspection, and configure a Firestore TTL policy on `sentAt` for `status == 'sent'` documents.
- **Fit for AClub:** Reuses existing Firestore + Cloud Run infrastructure, works in the local emulator, and naturally supports future `NotificationFrequency` digest batching.

### 2. Google Cloud Tasks Delivery Queue

Enqueue one Cloud Task per email (or batch) targeting an internal Cloud Run HTTP endpoint (e.g., `/tasks/send-email`).

- **Built-in retry & rate control:** Cloud Tasks manages exponential backoff, maximum retry duration, and per-queue dispatch rates (`maxDispatchesPerSecond`), protecting the SMTP relay from spikes during large section announcements.
- **Idempotency:** Deterministic task names (e.g., derived from `eventId`, `userId`, and notification `type`) prevent duplicate Eventarc deliveries from queueing duplicate emails.
- **Trade-offs:** Avoids custom lease/polling logic in Firestore, but requires Cloud Tasks provisioning in GCP and a local fallback when running in the Firebase Emulator (`./em`).

### 3. Transactional Email Provider HTTP API

Implement an HTTP-based `EmailSender` (e.g., Resend, Postmark, SendGrid, Mailgun, or AWS SES) for production while keeping `SmtpEmailSender` for local Mailpit testing.

- **Benefits:**
  - Replaces multi-step SMTP handshakes on Cloud Run with a single HTTPS `POST` (or batch endpoint for section broadcasts).
  - Supports `Idempotency-Key` headers and delegates downstream SMTP retries, bounce/complaint tracking, and DKIM/SPF/DMARC deliverability to the provider.
- **Trade-offs:** Introduces a vendor API dependency, though the `EmailSender` interface keeps the transport swappable.

---

## Recommended Evolution

Combine **Approach 1 (Firestore Outbox)** or **Approach 2 (Cloud Tasks)** for durable queueing inside AClub with **Approach 3 (Transactional HTTP API)** for production transport.
