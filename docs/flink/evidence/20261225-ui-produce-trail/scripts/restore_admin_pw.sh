#!/usr/bin/env bash
set -euo pipefail
OLD=$(cat /tmp/admin_pw_hash.bak)
docker exec cmt-pg18 psql -U postgres -d traffic -c "update carmonit.sys_user set password='$OLD' where user_name='admin'" >/dev/null
echo "restored admin hash: $OLD"
