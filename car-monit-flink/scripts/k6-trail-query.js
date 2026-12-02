import http from 'k6/http';
import { check } from 'k6';

const duration = __ENV.DURATION || '2m';
const defaultRate = Number(__ENV.RATE || 10);
const scenarios = {};
function addScenario(name, urlKey, methodKey, bodyKey, rateKey) {
  if (!__ENV[urlKey]) return;
  scenarios[name] = {
    executor: 'constant-arrival-rate',
    exec: name,
    rate: Number(__ENV[rateKey] || defaultRate),
    timeUnit: '1s',
    duration,
    preAllocatedVUs: 10,
    maxVUs: 100
  };
}
addScenario('snapshotflow', 'SNAPSHOTFLOW_URL', 'SNAPSHOTFLOW_METHOD', 'SNAPSHOTFLOW_BODY', 'SNAPSHOTFLOW_RATE');
addScenario('feeRecords', 'FEERECORDS_URL', 'FEERECORDS_METHOD', 'FEERECORDS_BODY', 'FEERECORDS_RATE');
addScenario('carTrack', 'CAR_TRACK_URL', 'CAR_TRACK_METHOD', 'CAR_TRACK_BODY', 'CAR_TRACK_RATE');
if (__ENV.REQUIRE_ALL_QUERY_APIS === 'true') {
  const missing = ['SNAPSHOTFLOW_URL', 'FEERECORDS_URL', 'CAR_TRACK_URL'].filter(key => !__ENV[key]);
  if (missing.length) throw new Error('Required API endpoint(s) missing: ' + missing.join(', '));
}
if (Object.keys(scenarios).length === 0 && __ENV.API_QUERY_URL) {
  scenarios.generic = {
    executor: 'constant-arrival-rate', exec: 'generic',
    rate: defaultRate, timeUnit: '1s', duration,
    preAllocatedVUs: 10, maxVUs: 100
  };
}
export const options = {
  scenarios,
  thresholds: { http_req_failed: ['rate<0.01'], checks: ['rate>0.99'], http_req_duration: ['p(95)<1500'] }
};

function request(name, url, method, body) {
  if (!url) throw new Error(name + ' URL is not configured');
  const headers = { 'Accept': 'application/json' };
  if (__ENV.AUTHORIZATION) headers.Authorization = __ENV.AUTHORIZATION;
  if (method === 'POST') headers['Content-Type'] = 'application/json';
  const params = { headers, tags: { name } };
  const response = method === 'POST'
    ? http.post(url, body || '{}', params)
    : http.get(url, params);
  check(response, { [name + ' returns 2xx']: r => r.status >= 200 && r.status < 300 });
}
export function snapshotflow() {
  request('snapshotflow', __ENV.SNAPSHOTFLOW_URL, (__ENV.SNAPSHOTFLOW_METHOD || 'GET').toUpperCase(), __ENV.SNAPSHOTFLOW_BODY);
}
export function feeRecords() {
  request('feeRecords', __ENV.FEERECORDS_URL, (__ENV.FEERECORDS_METHOD || 'GET').toUpperCase(), __ENV.FEERECORDS_BODY);
}
export function carTrack() {
  request('carTrack', __ENV.CAR_TRACK_URL, (__ENV.CAR_TRACK_METHOD || 'GET').toUpperCase(), __ENV.CAR_TRACK_BODY);
}
export function generic() {
  request('generic', __ENV.API_QUERY_URL, (__ENV.API_QUERY_METHOD || 'GET').toUpperCase(), __ENV.API_QUERY_BODY);
}
