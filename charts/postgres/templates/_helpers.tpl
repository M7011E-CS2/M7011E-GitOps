{{/* Selector labels. Kubernetes does not allow changing a StatefulSet's selector,
     so these must stay exactly as the original manifest had them. */}}
{{- define "postgres.selectorLabels" -}}
app: {{ .Release.Name }}
{{- end -}}

{{/* Labels on the objects themselves (not on the pod template, so adding or
     changing them never restarts Postgres). */}}
{{- define "postgres.labels" -}}
{{ include "postgres.selectorLabels" . }}
app.kubernetes.io/name: postgres
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: mappick
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* Env var that carries a database's password into the init script,
     e.g. user_service -> USER_SERVICE_DB_PASSWORD. */}}
{{- define "postgres.passwordEnv" -}}
{{- printf "%s_DB_PASSWORD" (upper .) -}}
{{- end -}}
