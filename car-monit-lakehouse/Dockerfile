# 湖仓基座服务镜像：单镜像双入口（ingest / serve），由启动参数区分部署单元。
FROM python:3.12-slim AS builder

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /build
COPY pyproject.toml ./
COPY src ./src
RUN python -m venv /opt/venv \
 && /opt/venv/bin/pip install --upgrade pip \
 && /opt/venv/bin/pip install ".[kafka,postgres,s3]"

FROM python:3.12-slim

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    LAKEHOUSE_LOG_FORMAT=json

COPY --from=builder /opt/venv /opt/venv

# 非 root 运行；状态目录与死信目录由挂载提供
RUN groupadd --gid 10001 lakehouse \
 && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin lakehouse \
 && mkdir -p /var/lib/lakehouse && chown -R 10001:10001 /var/lib/lakehouse

USER 10001
WORKDIR /var/lib/lakehouse

EXPOSE 8080

# 用 python 探活，镜像里不装 curl
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD python -c "import urllib.request,os,sys; \
port=os.environ.get('LAKEHOUSE_API_PORT','8080'); \
sys.exit(0 if urllib.request.urlopen(f'http://127.0.0.1:{port}/healthz', timeout=3).status==200 else 1)"

ENTRYPOINT ["python", "-m", "lakehouse.cli"]
CMD ["serve"]
