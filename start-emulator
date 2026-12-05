#!/usr/bin/env bash
pkill -HUP -f 'firebase emulators:start' || true
lsof -ti :8080 | xargs kill  2>/dev/null || true

# This configures the android usb device / emulator to forward ports 8080 and 9099 to the host machine

# Start Mailpit so notification emails are caught locally (SMTP 1025, UI 8025).
# Skipped when Mailpit is not installed or its SMTP port is already taken.
if command -v mailpit >/dev/null 2>&1 && ! lsof -ti :1025 >/dev/null 2>&1; then
  mkdir -p ./tmp
  mailpit --smtp 127.0.0.1:1025 --listen 127.0.0.1:8025 >/dev/null 2>&1 &
  echo $! > ./tmp/mailpit.pid
  echo "Mailpit started: http://localhost:8025"
fi

firebase emulators:start --import=./tmp/ --export-on-exit