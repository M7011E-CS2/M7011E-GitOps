{{/* Selector labels, the same as the upstream rustfs chart used. Kubernetes does
     not allow changing a Deployment's selector, so these must never change. */}}
{{- define "rustfs.selectorLabels" -}}
app.kubernetes.io/name: rustfs
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Labels on the objects themselves (not on the pod template, so adding or
     changing them never restarts RustFS). */}}
{{- define "rustfs.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{ include "rustfs.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/part-of: mappick
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}
