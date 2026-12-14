#!/bin/sh
# Mosquitto 启动入口：用环境变量生成密码文件，再交给 mosquitto 主进程。
#
# 为什么不在仓库里放 passwd 文件
# -----------------------------
# mosquitto_passwd 生成的是 hash，但它仍然是一份「可用凭据」——拿到就能连。
# 凭据不进仓库是硬约定，因此改为每次启动时按环境变量重建。
#
# 为什么写到 /mosquitto/data 而不是 /mosquitto/config
# ------------------------------------------------
# config 目录是只读挂载（:ro），写不进去；data 是持久卷，重启后仍在。
set -eu

: "${MQTT_USER:?MQTT_USER 未设置}"
: "${MQTT_PASSWORD:?MQTT_PASSWORD 未设置}"

PASSWD_FILE=/mosquitto/data/passwd

# -c 会覆盖旧文件。容器重启时重建密码文件是期望行为：
# 改 .env 里的密码后 docker compose restart 即可生效，不必手动清理。
mosquitto_passwd -b -c "$PASSWD_FILE" "$MQTT_USER" "$MQTT_PASSWORD"

# 容器内 mosquitto 以 mosquitto 用户运行，密码文件必须可读
chown mosquitto:mosquitto "$PASSWD_FILE" 2>/dev/null || true
chmod 600 "$PASSWD_FILE" 2>/dev/null || true

echo "[entrypoint] 密码文件已生成: user=$MQTT_USER file=$PASSWD_FILE"

exec /usr/sbin/mosquitto -c /mosquitto/config/mosquitto.conf
