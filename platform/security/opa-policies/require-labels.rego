package kubernetes.admission

import future.keywords.if
import future.keywords.in

# Require Datadog unified service tagging labels on all Deployments
deny[msg] if {
  input.request.kind.kind == "Deployment"
  required_labels := {
    "tags.datadoghq.com/env",
    "tags.datadoghq.com/service",
    "tags.datadoghq.com/version",
    "app.kubernetes.io/name",
  }
  missing := required_labels - {label | input.request.object.metadata.labels[label]}
  count(missing) > 0
  msg := sprintf("Deployment '%s' is missing required labels: %v", [
    input.request.object.metadata.name,
    missing,
  ])
}

# Require namespace label 'project'
deny[msg] if {
  input.request.kind.kind == "Namespace"
  not input.request.object.metadata.labels["project"]
  msg := sprintf("Namespace '%s' must have a 'project' label", [input.request.object.metadata.name])
}
