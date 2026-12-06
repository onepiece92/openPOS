#!/usr/bin/env bash
# Debug build of Open POS for the iOS Simulator WITH optional Cloud backup.
# Needs only the PUBLIC anon/publishable Supabase key, in the environment:
#   SUPABASE_ANON_KEY=...   required (never the service_role or secret key)
#   SUPABASE_URL=...        optional (default: the project in config.dart)
# The key is passed straight to the build; it is not printed or stored.
# Then install: xcrun simctl install <device> build/ios/iphonesimulator/Runner.app
set -euo pipefail
set +x

if [ -z "${SUPABASE_ANON_KEY:-}" ]; then
  echo "SUPABASE_ANON_KEY is not set. Use the public anon or publishable key" >&2
  echo "(Supabase dashboard > Project Settings > API, or" >&2
  echo " 'supabase projects api-keys --remote=<ref>'). Never the service_role or secret key." >&2
  exit 1
fi

defines=(--dart-define=OPENPOS_CLOUD=true "--dart-define=SUPABASE_ANON_KEY=${SUPABASE_ANON_KEY}")
if [ -n "${SUPABASE_URL:-}" ]; then
  defines+=("--dart-define=SUPABASE_URL=${SUPABASE_URL}")
fi

cd "$(dirname "$0")/.."
flutter build ios --simulator --debug "${defines[@]}"
