# spark-standalone-openshift

Helm chart for a standalone Apache Spark master/worker cluster plus a separate client deployment on OpenShift.

## Install

```bash
helm install spark-cluster ./spark-standalone-chart -n spark-apps --create-namespace
```

## Upgrade

```bash
helm upgrade spark-cluster ./spark-standalone-chart -n spark-apps
```

## Uninstall

```bash
helm uninstall spark-cluster -n spark-apps
```

## Submit from the client pod

```bash
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- /bin/sh
/opt/spark/bin/spark-submit \
  --master "$SPARK_MASTER_URL" \
  --class org.apache.spark.examples.SparkPi \
  local:///opt/spark/examples/jars/spark-examples_2.12-3.5.1.jar 100
```

## Notes

- This chart is for a **standalone Spark cluster**. It is separate from the Spark Operator pattern you already have running.
- For OpenShift, default security contexts avoid fsGroup and keep container settings compatible with restricted SCC in most environments.
- If your Spark image requires a fixed UID, grant `anyuid` only to the service account used by this chart.


oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- \
/opt/spark/bin/spark-submit \
--master spark://spark-cluster-spark-standalone-openshift-master:7077 \
--class org.apache.spark.examples.SparkPi \
local:///opt/spark/examples/jars/spark-examples_2.12-3.5.1.jar 10

oc logs deploy/spark-cluster-spark-standalone-openshift-master -n spark-apps
oc logs deploy/spark-cluster-spark-standalone-openshift-worker -n spark-apps



 Verify both files are mounted
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- ls -l /opt/spark/jobs
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- ls -l /opt/spark/scripts

run the job
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- "$SPARK_JOB_RUNNER"

Because remote oc exec won’t expand local shell variables, the safest version is:
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- /opt/spark/scripts/run-single-family-job.sh

or 

oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- /bin/sh -c '$SPARK_JOB_RUNNER'

oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- env | grep -E 'SPARK|MINIO|ICEBERG'


oc get pods -n spark-apps
oc logs deploy/spark-cluster-spark-standalone-openshift-master -n spark-apps
oc logs deploy/spark-cluster-spark-standalone-openshift-worker -n spark-apps
oc logs deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps

2. Verify job + script are mounted
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- ls /opt/spark/jobs

oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- ls /opt/spark/scripts

3. Run the job (one command)
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- \
/opt/spark/scripts/run-single-family-job.sh


oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- /bin/sh -c '
mkdir -p /tmp/spark/.ivy2/cache /tmp/spark/.ivy2/jars /tmp/spark/local &&
export HOME=/tmp/spark &&
export IVY_HOME=/tmp/spark/.ivy2 &&
/opt/spark/bin/spark-submit \
  --master "$SPARK_MASTER_URL" \
  --conf spark.jars.ivy=/tmp/spark/.ivy2 \
  --packages org.apache.hadoop:hadoop-aws:3.3.4,com.amazonaws:aws-java-sdk-bundle:1.12.262,com.crealytics:spark-excel_2.12:3.5.1_0.20.4,org.apache.iceberg:iceberg-spark-runtime-3.5_2.12:1.5.2 \
  "$SPARK_JOB_FILE"
'

4. Verify the script really changed
oc exec -it deploy/spark-cluster-spark-standalone-openshift-client -n spark-apps -- cat /opt/spark/scripts/run-single-family-job.sh