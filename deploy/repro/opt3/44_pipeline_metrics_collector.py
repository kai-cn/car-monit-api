#!/usr/bin/env python3
"""44_pipeline_metrics_collector.py — 可复用的全链路事件 / 轨迹 / 实时吞吐采集器。

针对 4 vCPU / 8 GiB cgroup 沙箱加固的设计原则：
1. 绝不因单次 psql 超时崩溃：PGOPTIONS 带 statement_timeout/lock_timeout，子进程带硬 timeout；
   失败样本只记 ok=false，速率按“上次成功样本到本次成功样本”的真实时间差计算，不产生假 0 速率尖峰。
2. 不频繁 fork Java 管理客户端（kafka-get-offsets.sh 每次起一个 JVM 并建 console-consumer-* 组）：
   Kafka 位点默认关闭（--kafka-offset-every=0），开启时建议 >= 12 次采样才查一次。
3. 纯 /proc 读取进程与容器主进程 RSS、CPU jiffies：一次缓存容器主 PID，采样零 docker 子进程开销；
   自动覆盖 Flink、模拟器 producer、CDC、SearchSync、OutboxRelay、API、Backend、Front 及 PG/Kafka/ES/Redis 容器。
4. ODS 吞吐默认取 pg_stat_user_tables.n_tup_ins（O(1) 统计计数器，不扫大表）；
   trail / anchor / patch 行数用带 2.5s statement_timeout 的精确 count(*)。
5. 支持 --producer-log：只读文件末尾 16KB 解析 `模拟中`/`模拟结束`，计算 producer 实时事件/s、累计 trips
   以及端到端在途事件积压估算 `backlog_events_est = sentAck - (ods_ins - base_ods_ins)`。

用法：
  CLI:  python3 44_pipeline_metrics_collector.py --duration-s 360 --interval-s 5 \
          --producer-log run.producer.log --flink-log flink.log --out-prefix out/metrics
  库:   sys.path.insert(0, '.../deploy/repro/opt3'); from importlib... import PipelineCollector（或直接 import）
"""
import argparse
import json
import os
import re
import signal
import statistics
import subprocess
import time

SCHEMA = 'pipeline-metrics/v1'
PG_ENV = dict(os.environ, PGPASSWORD='pg-test-2026',
              PGOPTIONS='-c statement_timeout=2500 -c lock_timeout=1500')

ODS_TABLES = [
    'ods_rt_szdn_snapshot_flow_addcode',
    'ods_rt_szdn_snapshot_flow_provcapture_addcode',
    'ods_rt_szdn_snapshot_flow_stationcapture_addcode',
    'ods_lwzxsfsj_fee_records_01',
    'ods_lwzxsfsj_fee_station_enter_01',
    'ods_lwzxsfsj_fee_station_exit_01',
    'ods_szdn_province_border_vehicle_weight_newstructure',
    'ods_cxzt_fwqclls',
]

PROC_RULES = [
    ('flink_trail_job', ['flink-trail-tools-1.0.0.jar', ' job ']),
    ('simulator_producer', ['flink-trail-simulator-1.0.0.jar', '--mode=produce']),
    ('cdc', ['flink-trail-cdc-1.0.0.jar', '--mode=cdc']),
    ('outbox_relay', ['flink-trail-cdc-1.0.0.jar', '--mode=outbox']),
    ('search_sync', ['SearchSyncJob']),
    ('api_9902', ['pro-business-api-1.0.jar']),
    ('backend_9989', ['ruoyi-admin.jar']),
    ('front_8080', ['vue-cli-service', 'serve']),
]

CONTAINERS = ['cmt-pg18', 'cmt-kafka', 'cmt-es', 'redis-single']


def _read(path, default=''):
    try:
        return open(path).read().strip()
    except Exception:
        return default


def _kv(path):
    out = {}
    for ln in _read(path, '').splitlines():
        p = ln.split()
        if len(p) == 2:
            try:
                out[p[0]] = int(p[1])
            except ValueError:
                pass
    return out


def proc_rss_cpu(pid, hz):
    try:
        rss_kb = 0
        for ln in open(f'/proc/{pid}/status'):
            if ln.startswith('VmRSS:'):
                rss_kb = int(ln.split()[1])
                break
        parts = open(f'/proc/{pid}/stat').read().rsplit(') ', 1)[1].split()
        cpu_s = (int(parts[11]) + int(parts[12])) / hz  # 第 14 列 utime、15 列 stime
        return round(rss_kb / 1024.0, 1), round(cpu_s, 3)
    except Exception:
        return None, None


def find_all_procs(hz):
    procs = []
    for d in os.listdir('/proc'):
        if not d.isdigit():
            continue
        try:
            cmd = open(f'/proc/{d}/cmdline', 'rb').read().replace(b'\0', b' ').decode('utf-8', 'ignore')
            if cmd.strip():
                procs.append((int(d), cmd))
        except Exception:
            pass
    out = {}
    for label, tokens in PROC_RULES:
        pids = [pid for pid, c in procs if all(t in c for t in tokens)]
        rss_sum, cpu_sum = 0.0, 0.0
        for pid in pids:
            r, cpu_s = proc_rss_cpu(pid, hz)
            if r is not None:
                rss_sum += r
            if cpu_s is not None:
                cpu_sum += cpu_s
        out[label] = {'pids': pids, 'rss_mb': round(rss_sum, 1) if pids else 0,
                      'cpu_s_cum': round(cpu_sum, 3) if pids else None, 'alive': bool(pids)}
    return out


def psql_json(sql, timeout_s=8):
    r = subprocess.run(['psql', '-X', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-At', '-c', sql],
                       env=dict(PG_ENV), capture_output=True, text=True, timeout=timeout_s)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip()[:200])
    return json.loads(r.stdout.strip())


class PipelineCollector:
    def __init__(self, interval_s=5.0, producer_log=None, flink_log=None, kafka_offset_every=0, topic='device-raw-data'):
        self.interval_s = float(interval_s)
        self.producer_log = producer_log
        self.flink_log = flink_log
        self.kafka_offset_every = int(kafka_offset_every)
        self.topic = topic
        self.hz = os.sysconf('SC_CLK_TCK')
        self.t0 = time.monotonic()
        self.samples = []
        self.container_pids = {}
        self.base = None
        self.last_ok = None
        self._refresh_container_pids()

    def _refresh_container_pids(self):
        try:
            r = subprocess.run(['docker', 'inspect', '-f', '{{.Name}}={{.State.Pid}}'] + CONTAINERS,
                               capture_output=True, text=True, timeout=10)
            for ln in r.stdout.splitlines():
                if '=' in ln:
                    k, v = ln.split('=', 1)
                    if v.strip().isdigit() and int(v) > 0:
                        self.container_pids[k.lstrip('/')] = int(v)
        except Exception:
            pass

    def _pg_snapshot(self):
        in_list = ','.join(f"'{t}'" for t in ODS_TABLES)
        sql = f"""
        SELECT json_build_object(
          'ods_ins', (SELECT COALESCE(sum(n_tup_ins),0) FROM pg_stat_user_tables WHERE schemaname='jl_data01' AND relname IN ({in_list})),
          'trail_cnt', (SELECT count(*) FROM jl_data01.zdata_trail_fitting),
          'anchor_cnt', (SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor),
          'patch_cnt', (SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch),
          'outbox_pend', (SELECT count(*) FROM jl_data01.search_sync_outbox WHERE status=0),
          'wal_bytes', (SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), '0/0')),
          'active_conns', (SELECT count(*) FROM pg_stat_activity WHERE state='active'),
          'waiting_conns', (SELECT count(*) FROM pg_stat_activity WHERE wait_event_type IS NOT NULL)
        )
        """
        return psql_json(sql, timeout_s=8)

    def _kafka_offsets(self):
        try:
            r = subprocess.run(['docker', 'exec', 'cmt-kafka', '/opt/kafka/bin/kafka-get-offsets.sh',
                                '--bootstrap-server', '127.0.0.1:9092', '--topic', self.topic],
                               capture_output=True, text=True, timeout=10)
            if r.returncode != 0:
                return None
            tot = 0
            for ln in r.stdout.splitlines():
                p = ln.strip().split(':')
                if len(p) == 3 and p[2].isdigit():
                    tot += int(p[2])
            return tot
        except Exception:
            return None

    def _producer_stats(self):
        if not self.producer_log or not os.path.exists(self.producer_log):
            return None
        try:
            sz = os.path.getsize(self.producer_log)
            with open(self.producer_log, 'rb') as f:
                f.seek(max(0, sz - 16384))
                tail = f.read().decode('utf-8', 'ignore')
            lines = [ln for ln in tail.splitlines() if '模拟中:' in ln or '模拟结束:' in ln]
            if not lines:
                return None
            ln = lines[-1]
            is_final = '模拟结束:' in ln
            def gi(pat):
                m = re.search(pat, ln)
                return int(m.group(1)) if m else None
            return {
                'is_final_line': is_final,
                'cum_trips': gi(r'模拟结束: trips=(\d+)') if is_final else gi(r'累计trips=(\d+)'),
                'cum_events': gi(r'逻辑事件=(\d+)'),
                'sent_ack': gi(r'sentAck=(\d+)'),
                'active_trips': gi(r'剩余在途行程=(\d+)') if is_final else gi(r'在途行程=(\d+)'),
            }
        except Exception:
            return None

    def sample(self, kafka_force=False):
        t_now = time.monotonic()
        s = {'schema_version': SCHEMA, 'ts_wall': time.strftime('%F %T'),
             't_s': round(t_now - self.t0, 2), 'ok': False}
        procs = find_all_procs(self.hz)
        cgroups_bytes = int(_read('/sys/fs/cgroup/memory.current', '0') or 0)
        mem_events = _kv('/sys/fs/cgroup/memory.events')
        cpu_stat = _kv('/sys/fs/cgroup/cpu.stat')
        mem_stat = _kv('/sys/fs/cgroup/memory.stat')
        psi_io = _read('/sys/fs/cgroup/io.pressure', '')
        m_io = re.search(r'some avg10=([\d.]+)', psi_io)
        s.update({
            'procs': procs,
            'cgroup_mem_gib': round(cgroups_bytes / 1024**3, 3),
            'mem_events_max': mem_events.get('max', 0),
            'mem_events_oom_kill': mem_events.get('oom_kill', 0),
            'cpu_throttled_usec': cpu_stat.get('throttled_usec', 0),
            'cpu_usage_usec': cpu_stat.get('usage_usec', 0),
            'mem_file_dirty_mb': round(mem_stat.get('file_dirty', 0) / 1024**2, 1),
            'pgscan_direct': mem_stat.get('pgscan_direct', 0),
            'psi_io_some_avg10': float(m_io.group(1)) if m_io else None,
            'loadavg_1m': float(_read('/proc/loadavg', '0 0 0').split()[0] or 0),
        })
        cont = {}
        for name, pid in self.container_pids.items():
            rss, cpu_s = proc_rss_cpu(pid, self.hz)
            cont[name] = {'rss_mb': rss, 'cpu_s_cum': cpu_s}
        s['containers_proc'] = cont
        s['producer_stats'] = self._producer_stats()

        try:
            pg = self._pg_snapshot()
            s['pg'] = pg
            s['ok'] = True
            if self.base is None:
                self.base = dict(pg)
            prev = self.last_ok
            dt = (t_now - prev['t_mono']) if prev else None
            if prev and dt and dt > 0.5:
                rates = {
                    'dt_s': round(dt, 2),
                    'ods_ins_per_s': round((pg['ods_ins'] - prev['pg']['ods_ins']) / dt),
                    'trail_net_per_s': round((pg['trail_cnt'] - prev['pg']['trail_cnt']) / dt, 1),
                    'anchor_per_s': round((pg['anchor_cnt'] - prev['pg']['anchor_cnt']) / dt, 1),
                    'patch_per_s': round((pg['patch_cnt'] - prev['pg']['patch_cnt']) / dt, 1),
                    'wal_mib_per_s': round((pg['wal_bytes'] - prev['pg']['wal_bytes']) / dt / 1024**2, 2),
                }
                ps_now, ps_prev = s.get('producer_stats'), prev.get('producer_stats')
                if ps_now and ps_prev and ps_now.get('sent_ack') is not None and ps_prev.get('sent_ack') is not None:
                    rates['producer_sent_events_per_s'] = round((ps_now['sent_ack'] - ps_prev['sent_ack']) / dt)
                # 进程/容器 CPU 核数消耗增量
                for label, info in procs.items():
                    if info.get('alive') and prev.get('procs', {}).get(label, {}).get('cpu_s_cum') is not None:
                        cpu_now = info['cpu_s_cum']
                        cpu_prev = prev['procs'][label]['cpu_s_cum']
                        if cpu_now is not None and cpu_prev is not None:
                            rates[f'{label}_cpu_cores'] = round((cpu_now - cpu_prev) / dt, 3)
                s['rates'] = rates
            else:
                s['rates'] = {}
            ps = s.get('producer_stats')
            if ps and ps.get('sent_ack') is not None:
                s['backlog_events_est'] = max(0, ps['sent_ack'] - (pg['ods_ins'] - self.base['ods_ins']))
            self.last_ok = {'t_mono': t_now, 'pg': pg, 'procs': procs, 'producer_stats': ps}
        except Exception as e:
            s['error'] = str(e)[:200]
            self._refresh_container_pids()

        if self.kafka_offset_every > 0 and (kafka_force or len(self.samples) % self.kafka_offset_every == 0):
            s['kafka_end_sum'] = self._kafka_offsets()
        self.samples.append(s)
        return s


def summarize(c):
    ok = [s for s in c.samples if s.get('ok')]
    def agg(vals):
        vals = [v for v in vals if v is not None]
        if not vals:
            return None
        sv = sorted(vals)
        return {'min': round(min(vals), 2), 'median': round(statistics.median(vals), 2),
                'p95': round(sv[int(len(sv) * 0.95)], 2), 'max': round(max(vals), 2)}
    rates = [s['rates'] for s in ok if s.get('rates')]
    out = {
        'schema_version': SCHEMA,
        'generated_at': time.strftime('%Y-%m-%d %H:%M:%S %z'),
        'duration_s': round(time.monotonic() - c.t0, 2),
        'samples_total': len(c.samples), 'samples_ok': len(ok), 'samples_error': len(c.samples) - len(ok),
        'baseline_pg': c.base,
        'final_pg': ok[-1]['pg'] if ok else None,
        'net_deltas': {
            'ods_ins': (ok[-1]['pg']['ods_ins'] - c.base['ods_ins']) if ok and c.base else None,
            'trail_net': (ok[-1]['pg']['trail_cnt'] - c.base['trail_cnt']) if ok and c.base else None,
            'anchors': (ok[-1]['pg']['anchor_cnt'] - c.base['anchor_cnt']) if ok and c.base else None,
            'patch': (ok[-1]['pg']['patch_cnt'] - c.base['patch_cnt']) if ok and c.base else None,
        },
        'interval_rates_stats': {
            k: agg([r.get(k) for r in rates]) for k in
            ('ods_ins_per_s', 'trail_net_per_s', 'anchor_per_s', 'patch_per_s', 'wal_mib_per_s', 'producer_sent_events_per_s')
        },
        'max_cgroup_mem_gib': max((s['cgroup_mem_gib'] for s in c.samples), default=None),
        'mem_events_max_delta': (ok[-1]['mem_events_max'] - ok[0]['mem_events_max']) if len(ok) >= 2 else 0,
        'mem_events_oom_kill_delta': (ok[-1]['mem_events_oom_kill'] - ok[0]['mem_events_oom_kill']) if len(ok) >= 2 else 0,
        'max_backlog_events_est': max((s.get('backlog_events_est') or 0) for s in c.samples) if c.samples else None,
        'psql_error_sample_t_s': [s['t_s'] for s in c.samples if not s.get('ok')],
    }
    if c.flink_log and os.path.exists(c.flink_log):
        try:
            sz = os.path.getsize(c.flink_log)
            with open(c.flink_log, 'rb') as f:
                f.seek(max(0, sz - 50 * 1024 * 1024))
                txt = f.read().decode('utf-8', 'ignore')
            out['flink_log_health'] = {
                'restart_transitions': txt.count('switched from state RUNNING to RESTARTING'),
                'tm_heartbeat_timeout_mentions': txt.count('The heartbeat of TaskManager'),
                'rm_heartbeat_timeout_mentions': txt.count('The heartbeat of ResourceManager'),
            }
        except Exception:
            pass
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--duration-s', type=float, default=300)
    ap.add_argument('--interval-s', type=float, default=5.0)
    ap.add_argument('--producer-log', default=None)
    ap.add_argument('--flink-log', default=None)
    ap.add_argument('--kafka-offset-every', type=int, default=0)
    ap.add_argument('--topic', default='device-raw-data')
    ap.add_argument('--out-prefix', required=True)
    ap.add_argument('--print-every', type=int, default=3)
    args = ap.parse_args()

    os.makedirs(os.path.dirname(os.path.abspath(args.out_prefix)), exist_ok=True)
    c = PipelineCollector(interval_s=args.interval_s, producer_log=args.producer_log,
                          flink_log=args.flink_log, kafka_offset_every=args.kafka_offset_every, topic=args.topic)
    stop_flag = {'stop': False}

    def on_sig(signum, frame):
        stop_flag['stop'] = True
    signal.signal(signal.SIGTERM, on_sig)
    signal.signal(signal.SIGINT, on_sig)

    jl_path = f'{args.out_prefix}.samples.jsonl'
    next_t = time.monotonic()
    deadline = next_t + args.duration_s
    with open(jl_path, 'w') as jf:
        idx = 0
        while True:
            s = c.sample(kafka_force=(idx == 0))
            jf.write(json.dumps(s, ensure_ascii=False) + '\n')
            jf.flush()
            idx += 1
            if idx % max(1, args.print_every) == 0 or not s.get('ok'):
                r = s.get('rates') or {}
                print(f"[collector t={s['t_s']:.1f}s ok={s['ok']}] ods/s={r.get('ods_ins_per_s')} anc/s={r.get('anchor_per_s')} "
                      f"trail/s={r.get('trail_net_per_s')} prod_ev/s={r.get('producer_sent_events_per_s')} "
                      f"backlog={s.get('backlog_events_est')} cgroupGiB={s['cgroup_mem_gib']}", flush=True)
            if stop_flag['stop'] or time.monotonic() >= deadline:
                break
            next_t += args.interval_s
            while time.monotonic() < next_t and not stop_flag['stop']:
                time.sleep(min(0.5, max(0.05, next_t - time.monotonic())))

    summary = summarize(c)
    json.dump(summary, open(f'{args.out_prefix}.summary.json', 'w'), ensure_ascii=False, indent=2)
    print('SUMMARY_WRITTEN: ' + json.dumps(summary, ensure_ascii=False)[:600], flush=True)


if __name__ == '__main__':
    main()
