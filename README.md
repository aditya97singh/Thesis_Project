# chaos-multi-region

Chaos experiment for an active-passive payment service across two cloud providers:
**Site A (primary) on GKE in europe-west3 (Frankfurt)**, **Site B (standby) on EKS in eu-north-1
(Stockholm)**, and a control VM in europe-west2 (London). The same scripts first run locally
(kind + k3d on a Mac) for development.

The system under test is **app** (`app/`), a small FastAPI service that re-implements the part
of Apache Fineract's savings-deposit path the experiment measures: a deposit posted with an
`Idempotency-Key`, the key stored in the same database transaction as the payment, and the
balance updated in that transaction. Running the same experiment on Fineract itself is future work.

| Piece | Local (development) | Cloud (measured runs) |
|---|---|---|
| Site A, primary | kind | GKE Standard, zonal, 1 × e2-standard-4 |
| Site B, standby | k3d (k3s) | EKS, eu-north-1, 1 × m7i-flex.large, public subnets, no NAT |
| Database | CloudNativePG, PostgreSQL 17; Site B is a replica cluster | same |
| Replication link | NodePort on the Docker network, +20 ms fixed delay | GCP load balancer open only to the EKS node IP, TLS with client certs, real latency |
| Client path to Site B | NodePort | the EKS node's public IP + NodePort (the AWS load balancer is bypassed, see 2.4) |
| Router, k6, controller, Prometheus, Grafana | locally (in containers) | control VM (e2-medium, static IP) |
| Faults | Chaos Mesh on Site A | same |
| Cloud resources | – | OpenTofu (`infra/`), or the scripts in `clusters/` |

Every script takes its settings from `env/$SITE_ENV.env` (`SITE_ENV=local` by default).

## Repository

```
app/        the payment service (app.py, Dockerfile)
env/        local.env.example, cloud.env.example
infra/      OpenTofu: control VM, GKE site-a, EKS site-b (cloud or Floci emulators)
clusters/   local-up.sh, control-vm-setup.sh, eks-storageclass.yaml;
            gke-up.sh, eks-up.sh + eks.yaml, control-vm.sh (how the measured testbed was built)
db/         CloudNativePG clusters and Services
k8s/        payment Deployment and Services
router/     haproxy.cfg template
chaos/      fault templates
load/       seed.sh, payments.js (k6)
checks/     reconcile.sh
scripts/    numbered setup steps, failover-controller, reset, run, batch, teardown
analysis/   collect.py -> results/summary.csv; prom_export.py -> prom.json per run;
            stats.py -> results/analysis/ (tests, tables, figures)
monitoring/ Prometheus config, SLO rules and alerts, Grafana dashboard
ai/         diagnose.py (optional Bedrock step; not run, future work)
```

## Part 1: local (Mac, OrbStack)

Tools: Docker (OrbStack), kubectl, kind, k3d, helm, k6, jq, curl. Give OrbStack about 6 GB.

```bash
cp env/local.env.example env/local.env
clusters/local-up.sh          # kind + k3d on one IPv4 network ("sites"); saves the node IPs
scripts/05-image.sh           # builds app:dev and loads it into both clusters
scripts/10-operators.sh       # CloudNativePG on both, Chaos Mesh on Site A
scripts/20-primary.sh         # pg-a + Services
scripts/30-replica.sh         # pg-b streaming from pg-a       -> expect "streaming | async"
scripts/40-app.sh             # app on both; Site B at 0
scripts/50-router.sh          # HAProxy on localhost:8080
scripts/60-monitoring.sh      # optional: Prometheus + Grafana (see "Monitoring")
load/seed.sh                  # 50 accounts -> load/accounts.json

curl -s -X POST localhost:8080/payments -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: test-1' -d '{"account_id":1,"amount":"10.00","receipt":"test-1"}'
# again with the same key -> "replayed", same payment_id
```

Then one dry run per fault (about 13 minutes each):

```bash
for f in outage brownout lossy partition; do scripts/run.sh $f async 0; done
cat results/*/reconcile.json
python3 analysis/collect.py && column -s, -t < results/summary.csv
```

Done when: every run folder has `k6.csv`, `console.log`, `events.log`, `fault.log` and
`reconcile.json`; the outage run reaches `SITE_B_SERVING`; the brownout run doesn't.
Delete the local results before the cloud runs (`rm -rf results/*`).

### Optional: check the infrastructure code against Floci
### Tested locally to save cloud infra setup time and cost management 

Tests the OpenTofu configuration in `infra/` against local emulators of AWS and GCP.
No cloud account, no cost. Needs OpenTofu (`brew install opentofu`).

```bash
grep -q container.localhost /etc/hosts || echo "127.0.0.1 container.localhost" | sudo tee -a /etc/hosts
cd infra
docker compose -f floci/compose.yaml up -d
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
tofu init
tofu workspace new floci            # keeps emulator state apart from the cloud
tofu apply -var-file=floci.tfvars   # creates every resource in the emulators
tofu plan  -var-file=floci.tfvars   # only the GKE node count differs (mock mode starts no nodes)
./destroy.sh floci.tfvars
docker compose -f floci/compose.yaml down
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
```

The emulators check the shape of the infrastructure (resources, references, endpoints), not
its runtime behaviour: the EBS driver's permissions problem, for example, only showed up in
the real cloud.

## Monitoring: Prometheus and Grafana

The run scripts and `collect.py` give the thesis numbers from k6, the controller log and the
reconciliation checks. Monitoring adds the view an SRE team would have, and cross-checks it:

| Piece | What it adds |
|---|---|
| the app's `/metrics` | The service's own view: requests and latency by path, payments by result, database connections in use and waiting, pool timeouts |
| CloudNativePG exporter (port 9187) | Database metrics, plus `cnpg_bank_replica_staleness_seconds` (standby staleness) and `cnpg_bank_syncrep_waiting` (in-doubt commits) |
| Central Prometheus (outside both sites) | Scrapes both sites through the same addresses as the router; receives k6's metrics; evaluates the SLO and the alerts (`monitoring/rules.yml`) |
| Grafana | Dashboard "Chaos experiment" with FAULT_START, FAULT_END, DETECTED and SITE_B_SERVING marked on every graph |
| `analysis/prom_export.py` | Saves `prom.json` per run (run.sh calls it): when each alert fired, service-side p95 and errors, pool saturation, staleness, in-doubt commits. `collect.py` adds these columns |

The SLO is the same everywhere: error ratio at most 1% and p95 latency at most 200 ms
(`collect.py` per fixed 10 s window, Prometheus over a sliding 30 s window). The alerts:

| Alert | Fires when | For |
|---|---|---|
| `PaymentsSLOBreachClient` | Clients (k6) see the SLO broken | 30 s |
| `PaymentsSLOBreachServer` | The service's own metrics break the SLO | 30 s |
| `PrimarySiteDown` | Prometheus can't scrape Site A's app | 10 s |
| `DBPoolSaturated` | Every database connection is in use | 10 s |
| `ReplicationStalled` | Site B is over 10 s behind, or not receiving WAL | 30 s |

**SQ6 (optional): would an SLO alert have caught what the health check missed?** For each run,
compare `mttd_s` (health check) with `alert_PaymentsSLOBreachClient_s` and
`alert_PaymentsSLOBreachServer_s`. In a brownout the health check never fires; the client
alert does, and the service alert can't, because the delay is on the network.

**Start it** after `scripts/50-router.sh` (locally) or the same step on the control VM:
```bash
scripts/60-monitoring.sh          # prints the scrape targets; Site B's app shows down until failover
```
Locally, open http://localhost:3000 (the dashboard is the home page). In the cloud, Grafana
listens only on the VM: open a tunnel from local then the same address:
```bash
gcloud compute ssh control --zone europe-west2-b -- -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090
```
From then on every `run.sh` sends k6's metrics to Prometheus, marks its events in Grafana
and writes `prom.json`. Without monitoring running, runs work exactly as before.

**Adding it to a running local setup** (no rebuild of the clusters):
```bash
scripts/05-image.sh                                  # the app now exposes /metrics
kubectl --context "$CTX_A" -n bank rollout restart deploy/payment
scripts/60-monitoring.sh
```
Site B picks up the new image at its next start (failover).

**Keep the data**: Prometheus keeps 30 days in the Docker volume `prom-data`. Before deleting
the control VM, save screenshots and, if you want the raw data:
`docker run --rm -v prom-data:/d -v "$PWD":/o alpine tar czf /o/prom-data.tgz -C /d .`

## Part 2: cloud

### 2.1 Accounts (once)
- GCP: project with the trial credit; enable the Kubernetes Engine and Compute Engine APIs.
  Budget alert at €90 / $100 with credits excluded. Check the quotas: CPUs (europe-west3: 4,
  europe-west2: 2, all regions: 6) and in-use IP addresses in europe-west3: 4 (1 GKE node +
  3 load balancers). The trial's limit there is 4, so this fits exactly.
- AWS: budget alert at $50. Create an IAM user or SSO profile for the CLI. This account's
  organisation policy allows only eu-north-1, and its free plan only free-tier-eligible
  instance types (hence m7i-flex.large).
- Container image: a public registry. For GHCR, create a token with `write:packages`, and
  after the first push make the package public (GitHub → Packages → your image → settings).
- Cost estimation incase same experiment is run by some other organisation or team.  

### 2.2 Cloud resources: two options

**Option A: OpenTofu (recommended).** From local, with `gcloud auth application-default login`
and `aws configure` done (and no Floci test keys left in the shell):
```bash
cd infra
tofu workspace select default
cp cloud.tfvars.example cloud.tfvars   # your project ID and your public IP range (admin_cidr)
tofu apply -var-file=cloud.tfvars      # control VM, GKE site-a, EKS site-b (about 25 min)
cd ..
gcloud compute scp --recurse . control:~/chaos-multi-region --zone europe-west2-b
gcloud compute ssh control --zone europe-west2-b
```
If SSH times out, your public IP has probably changed: update `admin_cidr` and apply again.
On the VM:
```bash
cd chaos-multi-region && clusters/control-vm-setup.sh
exit   # log back in for the docker group
gcloud auth login && aws configure
cp env/cloud.env.example env/cloud.env   # set IMAGE, GCP_PROJECT, GRAFANA_PASSWORD
export SITE_ENV=cloud && source scripts/lib.sh
gcloud container clusters get-credentials site-a --zone "$GKE_ZONE"
kubectl config rename-context "gke_${GCP_PROJECT}_${GKE_ZONE}_site-a" "$CTX_A"
aws eks update-kubeconfig --name site-b --region "$AWS_REGION" --alias "$CTX_B"
kubectl --context "$CTX_B" apply -f clusters/eks-storageclass.yaml
kubectl --context "$CTX_A" create namespace $NS; kubectl --context "$CTX_B" create namespace $NS
scripts/01-addresses.sh       # control VM IP + EKS node IP
```
Then continue with 2.3.

**Option B: scripts (how the testbed for the 40 measured runs was built).** From local:
```bash
clusters/control-vm.sh YOUR_PROJECT_ID europe-west2-b
gcloud compute scp --recurse . control:~/chaos-multi-region --zone europe-west2-b
gcloud compute ssh control --zone europe-west2-b
```
On the VM:
```bash
cd chaos-multi-region && clusters/control-vm-setup.sh
exit   # log back in for the docker group
gcloud auth login && aws configure
cp env/cloud.env.example env/cloud.env   # set IMAGE, GCP_PROJECT, GRAFANA_PASSWORD
export SITE_ENV=cloud                    # every command below runs on the VM with this set
clusters/gke-up.sh            # Site A (run both at once in two terminals)
clusters/eks-up.sh            # Site B (15-20 min)
scripts/01-addresses.sh       # control VM IP + EKS node IP
```

### 2.3 Same steps as locally
```bash
echo "$GHCR_TOKEN" | docker login ghcr.io -u YOUR_GITHUB_USER --password-stdin
scripts/05-image.sh           # builds linux/amd64 and pushes $IMAGE (skip if already pushed)
scripts/10-operators.sh
scripts/20-primary.sh         # waits for the GCP load balancer address
scripts/30-replica.sh         # client_addr should be the EKS node IP
scripts/40-app.sh             # waits for both load balancers
scripts/50-router.sh
scripts/60-monitoring.sh      # Prometheus + Grafana on the control VM (set GRAFANA_PASSWORD first)
load/seed.sh                  # 50 accounts; on every new database, or all payments return 404
```

### 2.4 Bypass the AWS load balancer for Site B
With one node in one availability zone, the AWS Network Load Balancer drops about two in three
requests (cross-zone balancing is off). Point the router and Prometheus at the node directly:
```bash
source scripts/lib.sh
NODE_IP=$(kubectl --context "$CTX_B" get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="ExternalIP")].address}')
setenv B_HOST "$NODE_IP"
setenv B_PORT "$($B get svc payment-external -o jsonpath='{.spec.ports[0].nodePort}')"
setenv B_METRICS "$NODE_IP:$($B get svc pg-metrics -o jsonpath='{.spec.ports[0].nodePort}')"
scripts/50-router.sh
fill monitoring/prometheus.yml > monitoring/run/prometheus.yml
curl -s -X POST "$PROM_LOCAL/-/reload"      # not 60-monitoring.sh: it resets B_METRICS
```
The node's security group must allow NodePorts from the control VM (OpenTofu adds this rule;
with Option B add it in the EC2 console).

### 2.5 Calibrate, dry runs, batches
Commands with `$A_HOST` etc. need the settings in your shell first: `source scripts/lib.sh`.

1. **Latency baseline**: `for i in $(seq 10); do curl -s -o /dev/null -w '%{time_total}\n' http://$A_HOST:$A_PORT/health; done`
   (every run also records this in `rtt.txt`).
2. **Faults take effect**: `scripts/fault.sh apply partition` prints the fault's status
   (look for injected records); within a minute `pg_stat_replication` on Site A should have
   no streaming row. `scripts/fault.sh delete partition` removes it. Do the same for `lossy`
   and `brownout` (the brownout should show up in the latency of the curl loop above).
3. **Brownout**: `scripts/run.sh brownout async 0`. The controller log must never reach
   `DETECTED`. If it does, lower `BROWNOUT_LATENCY` in `env/cloud.env` (e.g. 200ms) and
   repeat. Report the final value.
4. **One dry run per fault** (as in Part 1).
5. **Batches** (inside `tmux` so they survive a dropped SSH session):
   ```bash
   REPS=5 scripts/batch.sh async   # 20 runs, about 4 hours
   REPS=5 scripts/batch.sh sync    # 20 runs, about 4 hours
   ```
   Rerun anything in `results/failed.txt` with `scripts/run.sh FAULT MODE REP`.
6. Analysis:
   ```bash
   python3 analysis/collect.py       # -> results/summary.csv
   python3 analysis/stats.py         # -> results/analysis/ (needs python3-scipy, matplotlib, numpy)
   ```

### 2.6 Teardown (same day you finish)
Copy the results off the VM first:
```bash
# on local:
gcloud compute scp --recurse control:~/chaos-multi-region/results ./results-cloud --zone europe-west2-b
```
Then delete what Kubernetes created in the clouds (load balancers, disks), on the VM:
```bash
for C in "$CTX_A" "$CTX_B"; do
  kubectl --context "$C" -n "$NS" delete svc --field-selector spec.type=LoadBalancer --wait=true
  kubectl --context "$C" -n "$NS" delete clusters.postgresql.cnpg.io --all --wait=true
  kubectl --context "$C" -n "$NS" delete pvc --all --wait=true
done
```
**Option A (OpenTofu)**, on local: `cd infra && tofu destroy -var-file=cloud.tfvars`
(also deletes the VM).

**Option B (scripts)**: `scripts/teardown-cloud.sh` on the VM, then on local:
```bash
gcloud compute instances delete control --zone europe-west2-b
gcloud compute addresses delete control-ip --region europe-west2
```
Check both consoles for leftover load balancers, disks and IPs, then revoke the credentials:
`gcloud auth application-default revoke`, `gcloud auth revoke --all`, and delete the AWS
access key in IAM.

## How the faults work

| Fault | Mechanism | Hits |
|---|---|---|
| Total outage | Chaos Mesh partition of every Site A pod from clients and Site B, then fence the database (`cnpg.io/fencedInstances`) and scale the app to 0 | All of Site A |
| Brownout | Delay on the payment pods' replies to clients (`BROWNOUT_LATENCY`, 300 ms) | Payment pods → control VM (cloud) or router (local) |
| Lossy link | 30% packet loss on replication traffic (plus 20 ms delay locally) | pg-a → EKS node IP |
| Partition | Replication link cut both ways; clients still reach both sites | pg-a ↔ EKS node IP |

Targeting works because every external Service uses `externalTrafficPolicy: Local` on Site A,
so pods see the real source address. Each run: reset, 2 min steady load at 10 payments/s,
3 min fault, 5 min recovery, then `reconcile.sh`. An outage stays in place until the next reset.

## What each run produces

| File | Contents |
|---|---|
| `fault.log` | FAULT_START / FAULT_END timestamps |
| `events.log` | controller: START, DETECTED, PROMOTE_REQUESTED, DB_B_PRIMARY, SITE_B_SERVING |
| `k6.csv`, `console.log` | every request; an `ACK` line per acknowledged payment |
| `reconcile.json` | lost, duplicates, unbalanced_accounts, stored_not_acked, only_on_other_site, in_doubt_on_other_site |
| `rtt.txt`, `env.txt`, `reset.log` | environment record |
| `prom.json` | monitoring view, when Prometheus runs: alert times, service-side SLIs, staleness, pool |

## Common problems

| Problem | Likely cause | Fix |
|---|---|---|
| `pg-b` never Ready (cloud) | LB source range doesn't include the EKS node IP, or secrets not copied | `scripts/01-addresses.sh`, then `scripts/20-primary.sh` again; re-run `30-replica.sh` |
| PVCs stay Pending on EKS | EBS CSI driver or default StorageClass missing | `aws eks list-addons --cluster-name site-b`; apply `clusters/eks-storageclass.yaml` |
| EBS CSI add-on stuck `CREATING`, controller logs "no EC2 IMDS role found" | The driver can't use the node's IAM role | Give it its own role (Pod Identity, as in `infra/aws.tf`) |
| Every payment returns 404 | `load/accounts.json` from an older database | `load/seed.sh` |
| `ErrImagePull` | Image private, or built for arm64 | Make the package public; build with `scripts/05-image.sh` (amd64) |
| Faults have no effect | Source IP not preserved, or wrong targets | Check `externalTrafficPolicy: Local`; compare `client_addr` in `pg_stat_replication` with `REPL_PEERS` |
| Sync mode never shows `sync` or `quorum` | The standby name in `reset.sh` doesn't match `application_name` in `pg_stat_replication` (CloudNativePG uses the cluster name, `pg-b`) | Put the name `pg_stat_replication` shows into `reset.sh` |
| Payments hang in sync mode during a partition | Expected: commits wait for Site B | It's a result |
| Brownout triggers failover | Latency too high for the 2 s timeout | Lower `BROWNOUT_LATENCY` |
| About two in three requests fail after failover | AWS load balancer without cross-zone balancing | Bypass it (2.4) |
| SSH to the control VM times out | Your public IP changed | Update `admin_cidr` in `infra/cloud.tfvars`, `tofu apply` |
| `tofu` errors "security token invalid" | Floci's test keys still set in the shell | `unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY` |

## Status

Run end to end, locally and in the cloud: 40 measured runs on 4 December 2026 (asynchronous
02:32–06:20 UTC, synchronous 15:31–19:20 UTC) on the testbed built with `clusters/`. The
OpenTofu configuration was then tested against Floci and applied to GKE and EKS, and one
confirmation run (asynchronous outage, 6 December) on that testbed matched the batch results.
