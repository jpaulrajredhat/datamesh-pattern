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
