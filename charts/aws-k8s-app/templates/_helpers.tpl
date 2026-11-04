{{/*
Common labels, put on every object: standard app.kubernetes.io/* keys that kubectl, Helm and
Prometheus/Grafana understand. The version is here, so it changes on every upgrade.
*/}}
{{- define "aws-k8s-app.labels" -}}
{{ include "aws-k8s-app.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels: the link between the Service, the Deployment and its pods. Only stable keys:
a Deployment's selector can never change after creation, so no version here.
*/}}
{{- define "aws-k8s-app.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}
