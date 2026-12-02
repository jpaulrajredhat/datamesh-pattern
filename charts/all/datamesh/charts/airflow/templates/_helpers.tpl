{{- define "airflow.env" -}}
- name: USER
  value: "airflow"
- name: LOGNAME
  value: "airflow"
- name: DB_PASSWORD
  valueFrom:
    secretKeyRef: {name: datamesh-airflow, key: password}
- name: AIRFLOW__DATABASE__SQL_ALCHEMY_CONN
  value: "postgresql+psycopg2://airflow:$(DB_PASSWORD)@airflow-postgres:5432/airflow"
- {name: AIRFLOW__CORE__EXECUTOR, value: LocalExecutor}
- {name: AIRFLOW__CORE__LOAD_EXAMPLES, value: "False"}
- {name: AIRFLOW__CORE__DAGS_FOLDER, value: /opt/airflow/dags}
- {name: AIRFLOW__LOGGING__BASE_LOG_FOLDER, value: /opt/airflow/logs}
- name: AIRFLOW__CORE__FERNET_KEY
  valueFrom:
    secretKeyRef: {name: datamesh-airflow, key: fernet}
- name: AIRFLOW__WEBSERVER__SECRET_KEY
  valueFrom:
    secretKeyRef: {name: datamesh-airflow, key: web_secret}
- name: AIRFLOW__OPENLINEAGE__TRANSPORT
  value: {{ dict "type" "http" "url" .Values.lineage.url "endpoint" "api/v1/lineage" | toJson | quote }}
- name: AIRFLOW__OPENLINEAGE__NAMESPACE
  value: {{ .Values.lineage.namespace | quote }}
{{- end }}
{{- define "airflow.mounts" -}}
- {name: dags, mountPath: /opt/airflow/dags}
- {name: logs, mountPath: /opt/airflow/logs}
- {name: smoke, mountPath: /opt/airflow/dags/lineage_smoke.py, subPath: lineage_smoke.py, readOnly: true}
{{- end }}

{{- define "airflow.dagSyncContainer" -}}
{{- $mode := .mode -}}
{{- $root := .root -}}
{{- with .root }}
image: {{ .Values.dagSync.image | quote }}
command: [/bin/sh, -ec]
args:
- |
  umask 002
  mkdir -p /opt/airflow/dags/minio-sync /tmp/aws-home
  aws configure set default.s3.addressing_style path
  sync_dags() {
    aws --endpoint-url "$S3_URL" s3 sync "$DAG_SOURCE" /opt/airflow/dags/minio-sync --no-progress {{ if .Values.dagSync.delete }}--delete{{ end }}
  }
  if [ "$SYNC_MODE" = initial ]; then
    sync_dags
  else
    while true; do
      if sync_dags; then echo "DAG sync succeeded"; else echo "DAG sync failed; retrying" >&2; fi
      sleep "$SYNC_INTERVAL"
    done
  fi
env:
- {name: SYNC_MODE, value: {{ $mode | quote }}}
- {name: HOME, value: /tmp/aws-home}
- {name: AWS_DEFAULT_REGION, value: us-east-1}
- {name: AWS_EC2_METADATA_DISABLED, value: "true"}
- {name: AWS_RETRY_MODE, value: standard}
- {name: AWS_MAX_ATTEMPTS, value: "3"}
- name: DAG_SOURCE
  value: {{ printf "s3://%s/%s" .Values.dagSync.bucket .Values.dagSync.prefix | quote }}
- name: SYNC_INTERVAL
  value: {{ .Values.dagSync.intervalSeconds | quote }}
{{- range $key := list "AWS_ACCESS_KEY_ID" "AWS_SECRET_ACCESS_KEY" "S3_URL" }}
- name: {{ $key }}
  valueFrom:
    secretKeyRef: {name: {{ $root.Values.dagSync.secretName | quote }}, key: {{ $key }}}
{{- end }}
volumeMounts:
- {name: dags, mountPath: /opt/airflow/dags}
securityContext:
  allowPrivilegeEscalation: false
  runAsNonRoot: true
  capabilities: {drop: [ALL]}
resources:
  requests: {cpu: 50m, memory: 128Mi}
  limits: {cpu: 500m, memory: 512Mi}
{{- end }}
{{- end }}
