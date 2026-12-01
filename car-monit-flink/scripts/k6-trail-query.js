import http from 'k6/http';
import { check, sleep } from 'k6';
export const options = {
  scenarios: { recent_trail_query: { executor: 'constant-arrival-rate', rate: Number(__ENV.RATE || 20), timeUnit: '1s', duration: __ENV.DURATION || '5m', preAllocatedVUs: 20, maxVUs: 100 } },
  thresholds: { http_req_failed: ['rate<0.01'], http_req_duration: ['p(95)<1500'] }
};
export default function () {
  if (!__ENV.API_QUERY_URL) throw new Error('Set API_QUERY_URL to a real, authenticated API request URL; endpoint and parameter shape are environment-specific.');
  const res = http.get(__ENV.API_QUERY_URL, { headers: __ENV.AUTHORIZATION ? { Authorization: __ENV.AUTHORIZATION } : {} });
  check(res, { 'status is 2xx': r => r.status >= 200 && r.status < 300 });
  sleep(0.2);
}