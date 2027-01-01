output "db_instance_endpoint" {
  description = "Connection endpoint for the RDS PostgreSQL instance (host:port)."
  value       = aws_db_instance.main.endpoint
  sensitive   = true
}

output "db_instance_identifier" {
  description = "Identifier (name) of the RDS instance."
  value       = aws_db_instance.main.identifier
}

output "db_instance_arn" {
  description = "ARN of the RDS instance."
  value       = aws_db_instance.main.arn
}

output "db_security_group_id" {
  description = "ID of the security group attached to the RDS instance."
  value       = aws_security_group.rds.id
}

output "db_subnet_group_name" {
  description = "Name of the DB subnet group."
  value       = aws_db_subnet_group.main.name
}
