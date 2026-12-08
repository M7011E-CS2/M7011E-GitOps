{{/* Selector labels. Kubernetes does not allow changing a StatefulSet's selector,
     so these must stay exactly as the original manifest had them. */}}
{{- define "rabbitmq.selectorLabels" -}}
app: {{ .Release.Name }}
{{- end -}}

{{/* Labels on the objects themselves (not on the pod template, so adding or
     changing them never restarts the broker). */}}
{{- define "rabbitmq.labels" -}}
{{ include "rabbitmq.selectorLabels" . }}
app.kubernetes.io/name: rabbitmq
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: mappick
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}
