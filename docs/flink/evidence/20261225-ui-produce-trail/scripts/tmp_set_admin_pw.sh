#!/usr/bin/env bash
# Temporarily set admin password for test session; old hash saved to /tmp/admin_pw_hash.bak
set -euo pipefail
PW=${1:-Admin@12345}
docker exec cmt-pg18 psql -U postgres -d traffic -tAc "select password from carmonit.sys_user where user_name='admin'" > /tmp/admin_pw_hash.bak
echo "saved old hash: $(cat /tmp/admin_pw_hash.bak)"
NEW=$(python3 -c 'import bcrypt,sys;print(bcrypt.hashpw(sys.argv[1].encode(), bcrypt.gensalt(10, b"2a")).decode())' "$PW")
docker exec cmt-pg18 psql -U postgres -d traffic -c "update carmonit.sys_user set password='$NEW' where user_name='admin'" >/dev/null
echo "admin password temporarily set to $PW"
