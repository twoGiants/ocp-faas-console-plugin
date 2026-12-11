#!/usr/bin/env bash
# SRVOCF-1169: run a PromQL query against the central thanos-querier
# (what the OCP console's Observe -> Metrics view queries).
# Usage: ./query-prom.sh 'up{namespace="openshift-keda"}'
set -euo pipefail

QUERY="$1"
QUERIER=$(oc get pod -n openshift-monitoring -l app.kubernetes.io/name=thanos-query -o jsonpath='{.items[0].metadata.name}')

oc exec -n openshift-monitoring "$QUERIER" -c thanos-query -- sh -c \
  "curl -s --get -H 'Authorization: Bearer \$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)' \
   --data-urlencode 'query=$QUERY' http://localhost:9090/api/v1/query" \
  | python3 -c "
import json, sys
d = json.load(sys.stdin)
if d['status'] != 'success':
    print(d); sys.exit(1)
for r in d['data']['result']:
    labels = ','.join(f'{k}={v}' for k, v in sorted(r['metric'].items()))
    print(f\"{r['value'][1]:>14}  {labels}\")
print(f\"({len(d['data']['result'])} series)\")
"
