{{/* Selector labels. Kubernetes does not allow changing a Deployment's selector,
     so these must stay exactly as the original manifest had them. */}}
{{- define "keycloak.selectorLabels" -}}
app: {{ .Release.Name }}
{{- end -}}

{{/* Labels on the objects themselves (not on the pod template, so adding or
     changing them never restarts Keycloak). */}}
{{- define "keycloak.labels" -}}
{{ include "keycloak.selectorLabels" . }}
app.kubernetes.io/name: keycloak
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: mappick
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}
