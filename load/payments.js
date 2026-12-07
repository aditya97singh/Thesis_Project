// k6 load for chaos-multi-region: 10 payments per second, each retried up to 3 times
// with the same Idempotency-Key. Every acknowledged payment is logged as "ACK <ref> <account>".
import http from 'k6/http';
import { sleep } from 'k6';

const BASE = __ENV.BASE || 'http://localhost:8080';
const RUN = __ENV.RUN_ID;
const accounts = JSON.parse(open('./accounts.json'));

export const options = {
  scenarios: {
    pay: {
      executor: 'constant-arrival-rate', rate: Number(__ENV.RATE || 10), timeUnit: '1s',
      duration: __ENV.DURATION || '10m', preAllocatedVUs: 50, maxVUs: 300,
    },
  },
};

export default function () {
  const ref = `${RUN}-${__VU}-${__ITER}`;
  const acct = accounts[Math.floor(Math.random() * accounts.length)];
  const body = JSON.stringify({ account_id: acct, amount: '10.00', receipt: ref });
  const params = { timeout: '5s', headers: { 'Content-Type': 'application/json', 'Idempotency-Key': ref } };
  for (let attempt = 1; attempt <= 3; attempt++) {
    const res = http.post(`${BASE}/payments`, body, params);
    if (res.status === 200 || res.status === 201) { console.log(`ACK ${ref} ${acct}`); return; }
    sleep(1);
  }
}
