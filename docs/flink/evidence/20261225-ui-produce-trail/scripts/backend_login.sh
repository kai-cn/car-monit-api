#!/usr/bin/env bash
# usage: backend_login.sh <password>
set -uo pipefail
BASE=${BASE:-http://127.0.0.1:9989}
PWD_=${1:-admin123}
CAP=$(curl -s "$BASE/captchaImage")
UUID=$(printf '%s' "$CAP" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("uuid",""))')
CODE=$(docker exec redis-single redis-cli --raw GET "captcha_codes:$UUID" | tr -d '\r\n"')
echo "captchaEnabled=$(printf '%s' "$CAP" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("captchaEnabled"))') uuid=$UUID code=$CODE"
LOGIN=$(curl -s -X POST "$BASE/login" -H 'Content-Type: application/json' -d "{\"username\":\"admin\",\"password\":\"$PWD_\",\"code\":\"$CODE\",\"uuid\":\"$UUID\"}")
echo "$LOGIN" | head -c 500
echo
