"""Production fencing source for Gold materialization."""

from __future__ import annotations

from collections.abc import Callable


def postgres_epoch_source(
    dsn: str,
    *,
    lock_name: str = "metrics-materializer",
    connect_timeout: int = 3,
) -> Callable[[], int | None]:
    """Read the active leader epoch from the scheduler control database.

    An absent or expired lease returns None so GoldPipeline rejects the write.
    Database/driver errors propagate; callers must fail closed.
    """

    if not dsn.strip():
        raise ValueError("control database DSN 不能为空")
    if not lock_name.strip():
        raise ValueError("lock_name 不能为空")

    def read_current_epoch() -> int | None:
        import psycopg

        with psycopg.connect(dsn, connect_timeout=connect_timeout) as connection:
            with connection.cursor() as cursor:
                cursor.execute(
                    "SELECT epoch FROM ctl.leader_epoch "
                    "WHERE lock_name = %s AND lease_until > now()",
                    (lock_name,),
                )
                row = cursor.fetchone()
        return int(row[0]) if row else None

    return read_current_epoch
