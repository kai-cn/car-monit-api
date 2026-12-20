"""复现：生产环境下 cmd_gold 必抛 NameError（os 未导入）。

不改仓库代码，只 monkeypatch 掉 _cfg / build_catalog 两个外部依赖，
让执行流走到 cli.py:657 的 os.getenv。
"""
import argparse
import sys
import traceback

sys.path.insert(0, "/workspace/car-monit-api/car-monit-lakehouse/src")

from lakehouse import cli  # noqa: E402


class FakeCfg:
    is_prod = True


cli._cfg = lambda args: FakeCfg()           # 绕过配置校验
cli.build_catalog = lambda cfg: object()    # 绕过 catalog（不会用到，NameError 先发生）

args = argparse.Namespace(date="2026-12-19", theme="", epoch=1)
try:
    cli.cmd_gold(args)
except NameError as exc:
    print("REPRODUCED NameError:", exc)
    traceback.print_exc(limit=2)
    sys.exit(0)
except Exception as exc:  # 任何其它异常都说明没复现
    print("NOT REPRODUCED:", type(exc).__name__, exc)
    sys.exit(1)
print("NOT REPRODUCED: cmd_gold returned normally")
sys.exit(1)
