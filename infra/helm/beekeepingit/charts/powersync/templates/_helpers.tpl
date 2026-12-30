{{- define "powersync.fullname" -}}
{{- printf "%s-powersync" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* What the service and its compaction job both read: config path and every PS_* variable. */}}
{{- define "powersync.env" -}}
# The image looks for /app/powersync.yaml by default — it doesn't
# infer a config path from the mounted volume, this env var is the
# documented way to point it elsewhere (confirmed against
# powersync-ja/self-host-demo's reference docker-compose service).
- name: POWERSYNC_CONFIG_PATH
  value: /config/service.yaml
- name: PS_PORT
  value: {{ .Values.port | quote }}
- name: PS_DATA_SOURCE_URI
  valueFrom:
    secretKeyRef:
      name: powersync-credentials
      key: replication-uri
- name: PS_STORAGE_SOURCE_URI
  valueFrom:
    secretKeyRef:
      name: powersync-credentials
      key: storage-uri
- name: PS_JWKS_URL
  value: {{ .Values.auth.jwksUrl | quote }}
{{- end }}
