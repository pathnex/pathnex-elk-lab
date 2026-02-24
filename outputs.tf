output "kibana_url" {
  description = "Kibana URL on the monitor host"
  value       = "http://${aws_instance.monitor.public_ip}:5601"
}

output "elasticsearch_url" {
  description = "Elasticsearch HTTP URL (restricted to ssh_ingress_cidr)"
  value       = "http://${aws_instance.monitor.public_ip}:9200"
}

output "monitor_public_ip" {
  value = aws_instance.monitor.public_ip
}

output "monitor_private_ip" {
  value = aws_instance.monitor.private_ip
}


output "target1_private_ip" {
  description = "Private IP of target-1 host"
  value       = aws_instance.target.private_ip
}

output "target2_private_ip" {
  value = var.create_target2 ? aws_instance.target2[0].private_ip : null
}

output "ssh_monitor_command" {
  value = "ssh ubuntu@${aws_instance.monitor.public_ip}"
}

output "ssh_target1_via_monitor_command" {
  value = "ssh -J ubuntu@${aws_instance.monitor.public_ip} ubuntu@${aws_instance.target.private_ip}"
}

output "ssh_target2_via_monitor_command" {
  value = var.create_target2 ? "ssh -J ubuntu@${aws_instance.monitor.public_ip} ubuntu@${aws_instance.target2[0].private_ip}" : ""
}

output "destroy_hint" {
  value = "Cleanup: terraform destroy (use same -var values used for apply)."
}