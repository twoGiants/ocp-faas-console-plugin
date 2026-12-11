#!/usr/bin/env bash
# SRVOCF-1169: produce N messages (default 300) to the demo-topic consumed by
# the kafka-fn sample function, to generate consumer-group lag and trigger
# scale-up. Uses the same image as the Strimzi broker pods.
set -euo pipefail
N="${1:-300}"
oc run kafka-producer -n faas-kafka --rm -i --restart=Never \
  --image="registry.redhat.io/amq-streams/kafka-42-rhel9@sha256:f688be965783079c330d8c5a89b85ea6dfed6a92850f2a0c1338cb188c3cf4d8" -- \
  bash -c "for i in \$(seq 1 $N); do echo \"message \$i\"; done | /opt/kafka/bin/kafka-console-producer.sh --bootstrap-server demo-cluster-kafka-bootstrap.faas-kafka.svc:9092 --topic demo-topic"

echo "Produced $N messages. Watch scale-up with:"
echo "  oc get pods -n faas-demo -w"
echo "  ./query-prom.sh 'keda_scaler_metrics_value{scaledObject=\"kafka-fn-kafka\"}'"
