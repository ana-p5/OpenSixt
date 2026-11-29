#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

DEBUG_MODE=false
for arg in "$@"; do
  case "$arg" in
    -d|--debug)
      DEBUG_MODE=true
      ;;
    -h|--help)
      echo "Usage: ./run.sh [--debug|-d]"
      echo "  -d, --debug   Log HTTP request headers, query/path params, bodies, and responses"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: ./run.sh [--debug|-d]" >&2
      exit 2
      ;;
  esac
done

if [[ "$DEBUG_MODE" == "true" ]]; then
  echo "Starting SIXT Sixth Sense on http://${HOST:-127.0.0.1}:${PORT:-8765} (debug mode) ..."
  exec python3 -m backend.server --debug
else
  echo "Starting SIXT Sixth Sense on http://${HOST:-127.0.0.1}:${PORT:-8765} ..."
  exec python3 -m backend.server
fi
