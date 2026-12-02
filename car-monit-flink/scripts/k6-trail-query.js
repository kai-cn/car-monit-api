// @description k6 压测脚本：流水查询接口基准场景。
//              与 Java 压测器互补——k6 适合在 CI/独立压测机运行并输出趋势指标。
// @author deepseek-v4.1-flash
// @date 2026-12-02
// @usage
//   k6 run -e BASE_URL=http://127.0.0.1:9902 -e PLATE=赣 scripts/k6-trail-query.js
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Rate } from 'k6/metrics';

const BASE_URL = __ENV.BASE_URL || 'http://127.0.0.1:9902';
const PLATE = __ENV.PLATE || '赣';
const TOKEN = __ENV.TOKEN || '';

const latency = new Trend('query_latency', true);
const failures = new Rate('query_failures');

export const options = {
  scenarios: {
    snapshot_flow: {
      executor: 'ramping-vus',
      startVUs: 1,
      stages: [
        { duration: '30s', target: 20 },
        { duration: '2m', target: 20 },
        { duration: '30s', target: 0 },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<2000', 'p(99)<5000'],
  },
};

function headers() {
  const h = { Accept: 'application/json' };
  if (TOKEN) {
    h.Authorization = `Bearer ${TOKEN}`;
  }
  return h;
}

export default function () {
  const now = new Date();
  const begin = new Date(now.getTime() - 30 * 24 * 3600 * 1000);
  const fmt = (d) => d.toISOString().slice(0, 19).replace('T', ' ');

  const url = `${BASE_URL}/base/snapshotflow/list?pageNum=1&pageSize=20`
    + `&beginTime=${encodeURIComponent(fmt(begin))}`
    + `&endTime=${encodeURIComponent(fmt(now))}`
    + `&platenumber=${encodeURIComponent(PLATE)}`;

  const res = http.get(url, { headers: headers(), timeout: '10s' });
  latency.add(res.timings.duration);
  const ok = check(res, {
    'status is 200': (r) => r.status === 200,
    'body not empty': (r) => r.body && r.body.length > 0,
  });
  failures.add(!ok);
  sleep(0.2);
}
