#!/usr/bin/env bash
set -euo pipefail
oc -n datamesh wait --for=condition=Ready secretstore/openbao --timeout=300s
for s in datamesh-postgres datamesh-hive-db minio-credentials datamesh-trino; do
 oc -n datamesh wait --for=condition=Ready "externalsecret/$s" --timeout=300s
done
for d in postgres datamesh-hive-metastore-db datamesh-hive-metastore minio trino trino-worker opal-server opal-client; do
 oc -n datamesh rollout status "deployment/$d" --timeout=600s
done
oc -n datamesh get pvc,pods
oc -n datamesh exec deployment/trino -- trino --execute 'SHOW CATALOGS'
echo 'PASS: core rollout and Trino catalog listing'
