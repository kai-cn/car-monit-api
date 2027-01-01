"""
@description 对象存储访问层：把 S3 协议操作抽象为可切换的客户端接口与工厂，业务代码只依赖接口，
             不绑定具体 SDK/对象存储厂商，后续可在 boto3 / minio-py / 自研客户端与 RustFS/MinIO/OBS/S3 之间切换。
@author Tencent Hunyuan Hy
@date 2027-01-01 22:20:00
@usage from lakehouse.storage import S3Settings, create_s3_client, S3Client
@dependencies 默认实现依赖可选包 boto3；minio 实现依赖可选包 minio（运行时按配置懒加载）
"""

from .s3 import (
    Boto3S3Client,
    MinioS3Client,
    S3Client,
    S3ListPage,
    S3ListItem,
    S3ObjectHead,
    S3Settings,
    available_s3_clients,
    create_s3_client,
    extract_bucket_from_uri,
    register_s3_client,
)

__all__ = [
    "Boto3S3Client",
    "MinioS3Client",
    "S3Client",
    "S3ListPage",
    "S3ListItem",
    "S3ObjectHead",
    "S3Settings",
    "available_s3_clients",
    "create_s3_client",
    "extract_bucket_from_uri",
    "register_s3_client",
]
