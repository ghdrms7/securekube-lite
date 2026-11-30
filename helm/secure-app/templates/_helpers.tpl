{{/* 리소스 이름: 릴리스 이름을 그대로 쓴다 (63자 제한) */}}
{{- define "secure-app.name" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* 셀렉터 라벨: Deployment 와 Service 가 같은 파드를 가리키게 한다 */}}
{{- define "secure-app.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* 공통 라벨 */}}
{{- define "secure-app.labels" -}}
{{ include "secure-app.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}
