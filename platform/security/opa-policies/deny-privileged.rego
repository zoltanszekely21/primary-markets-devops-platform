package kubernetes.admission

import future.keywords.if
import future.keywords.in

# Deny privileged containers
deny[msg] if {
  input.request.kind.kind == "Pod"
  container := input.request.object.spec.containers[_]
  container.securityContext.privileged == true
  msg := sprintf("Container '%s' must not run as privileged", [container.name])
}

# Require non-root user
deny[msg] if {
  input.request.kind.kind == "Pod"
  container := input.request.object.spec.containers[_]
  not container.securityContext.runAsNonRoot
  msg := sprintf("Container '%s' must set runAsNonRoot: true", [container.name])
}

# Deny allowPrivilegeEscalation
deny[msg] if {
  input.request.kind.kind == "Pod"
  container := input.request.object.spec.containers[_]
  container.securityContext.allowPrivilegeEscalation == true
  msg := sprintf("Container '%s' must not allow privilege escalation", [container.name])
}

# Require readOnlyRootFilesystem
deny[msg] if {
  input.request.kind.kind == "Pod"
  container := input.request.object.spec.containers[_]
  not container.securityContext.readOnlyRootFilesystem
  msg := sprintf("Container '%s' must use a read-only root filesystem", [container.name])
}

# Deny host namespaces
deny[msg] if {
  input.request.kind.kind == "Pod"
  input.request.object.spec.hostNetwork == true
  msg := "Pod must not use hostNetwork"
}

deny[msg] if {
  input.request.kind.kind == "Pod"
  input.request.object.spec.hostPID == true
  msg := "Pod must not use hostPID"
}
