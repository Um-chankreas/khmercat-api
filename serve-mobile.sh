#!/usr/bin/env bash
set -euo pipefail

# Starts the Laravel dev server reachable from your phone on the same
# Wi-Fi, with PHP's upload limits raised so real video uploads work.
#
# Usage: ./serve-mobile.sh [host] [port]
#   Host defaults to this Mac's current Wi-Fi IP (auto-detected), port 8000.
#   Also starts Reverb (live updates) and a queue worker (video processing
#   etc.); Ctrl+C stops all of them.
#
# Why this script exists instead of just running `php artisan serve`:
#
# 1. `php artisan serve` spawns the actual dev server as a fresh `php -S ...`
#    process and does NOT forward `-d` ini flags to it, and it also drops
#    most environment variables by default — only a small allowlist (see
#    Laravel's ServeCommand::$passthroughVariables) makes it through. On
#    Herd, HERD_PHP_<version>_INI_SCAN_DIR is on that allowlist, so that's
#    the one mechanism that actually reaches the spawned server process.
#
# 2. PHP's built-in server handles ONE request at a time by default. The
#    mobile app continuously streams/scrubs video (every autoplay tick in
#    the feed is a request), so while a video is mid-stream there is zero
#    capacity left to even receive an upload request — it just hangs until
#    the connection times out. `--no-reload` + PHP_CLI_SERVER_WORKERS in
#    .env spins up multiple worker processes so streaming and uploading
#    can actually happen at the same time. Laravel silently ignores
#    PHP_CLI_SERVER_WORKERS without --no-reload, so both are required.
#    The feed keeps ~6 long video requests open (current ± 1 video, each
#    streamed + cached) and an upload holds one more, so a handful of
#    workers isn't enough — default to 16 unless .env sets its own.

detect_ip() {
  local ip=""
  for iface in en0 en1 en2; do
    ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
    [ -n "$ip" ] && break
  done
  echo "$ip"
}

HOST="${1:-$(detect_ip)}"
PORT="${2:-8000}"
if [ -z "$HOST" ]; then
  echo "Could not detect a Wi-Fi IP. Pass one: ./serve-mobile.sh <ip> [port]" >&2
  exit 1
fi

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

# Media URLs (videos, images) are built from APP_URL, so it must be an
# address the phone can reach. `artisan serve` doesn't pass APP_URL from the
# environment through, so keep it in sync inside .env instead.
APP_URL_NEW="http://$HOST:$PORT"
if ! grep -qE "^APP_URL=$APP_URL_NEW\$" .env; then
  sed -i '' -E "s#^APP_URL=.*#APP_URL=$APP_URL_NEW#" .env
  echo "Updated APP_URL in .env -> $APP_URL_NEW"
fi
php artisan config:clear >/dev/null

PIDS=()
# `artisan serve` spawns `php -S`, which forks workers of its own. Killing only
# the parent orphans them and they keep the port busy, so stop the whole tree.
kill_tree() {
  local child
  for child in $(pgrep -P "$1" 2>/dev/null || true); do kill_tree "$child"; done
  kill "$1" 2>/dev/null || true
}
cleanup() {
  local pid
  for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill_tree "$pid"; done
  return 0
}
trap cleanup EXIT INT TERM
INI_DIR="$DIR/.dev/php-overrides"

PHP_VERSION="$(php -r 'echo PHP_MAJOR_VERSION . PHP_MINOR_VERSION;')"
VAR_NAME="HERD_PHP_${PHP_VERSION}_INI_SCAN_DIR"

# 3. Live updates (comments, notifications) go through Laravel Reverb on
#    port 8080. Without it the app shows "Reconnecting…" and falls back to
#    polling every few seconds. It listens on all interfaces so the phone
#    can reach it at the same IP as the API, and stops with this script.
REVERB_PORT_TO_USE="${REVERB_PORT:-8080}"
echo "Starting Reverb (live updates) on ws://$HOST:$REVERB_PORT_TO_USE"
php artisan reverb:start --host=0.0.0.0 --port="$REVERB_PORT_TO_USE" &
PIDS+=($!)

# 4. QUEUE_CONNECTION=database: uploaded videos are processed (compression,
#    thumbnails) by queued jobs, which never run without a worker.
echo "Starting queue worker"
php artisan queue:work --tries=1 --timeout=0 &
PIDS+=($!)

if [ -z "${PHP_CLI_SERVER_WORKERS:-}" ] && ! grep -qE '^[[:space:]]*PHP_CLI_SERVER_WORKERS=' "$DIR/.env" 2>/dev/null; then
  export PHP_CLI_SERVER_WORKERS=16
fi
WORKERS="${PHP_CLI_SERVER_WORKERS:-$(grep -E '^[[:space:]]*PHP_CLI_SERVER_WORKERS=' "$DIR/.env" | tail -1 | cut -d= -f2)}"
echo "PHP dev server workers: $WORKERS (need ~8+ to stream the feed while uploading)"

echo ""
echo "  Flutter dev baseUrl should be: http://$HOST:$PORT/api"
echo "  (or run the app with --dart-define=API_BASE_URL=http://$HOST:$PORT/api)"
echo ""
echo "Starting server on http://$HOST:$PORT (upload limits via $VAR_NAME, multi-worker via --no-reload)"
export "$VAR_NAME=$INI_DIR"
php artisan serve --host="$HOST" --port="$PORT" --no-reload &
PIDS+=($!)
wait
