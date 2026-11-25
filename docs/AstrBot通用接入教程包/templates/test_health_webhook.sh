#!/usr/bin/env bash
set -euo pipefail

GATEWAY_URL="${1:-https://chat.your-domain.com}"
TOKEN="${2:-REPLACE_WITH_YOUR_RANDOM_ACCESS_TOKEN}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

curl -sS -X POST "${GATEWAY_URL%/}/api/v1/health/webhook" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json; charset=utf-8" \
  --data-binary "@${SCRIPT_DIR}/xiaomi_band_webhook_payload.json"
echo ""
