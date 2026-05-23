output "api_gateway_public_ip" {
  description = "Public IP of the API gateway VM"
  value       = google_compute_instance.api_gateway.network_interface[0].access_config[0].nat_ip
}

output "api_gateway_internal_ip" {
  description = "Internal IP of the API gateway VM"
  value       = google_compute_instance.api_gateway.network_interface[0].network_ip
}

output "inference_worker_internal_ip" {
  description = "Internal (private) IP of the inference worker VM"
  value       = google_compute_instance.inference_worker.network_interface[0].network_ip
}

output "api_endpoint" {
  description = "Full URL for the inference API endpoint"
  value       = "http://${google_compute_instance.api_gateway.network_interface[0].access_config[0].nat_ip}/v1/chat/completions"
}

output "health_check_url" {
  description = "Health check endpoint URL"
  value       = "http://${google_compute_instance.api_gateway.network_interface[0].access_config[0].nat_ip}/health"
}

output "curl_command" {
  description = "Example curl command to test the API"
  value       = <<-EOT
    curl -X POST http://${google_compute_instance.api_gateway.network_interface[0].access_config[0].nat_ip}/v1/chat/completions \
      -H 'Content-Type: application/json' \
      -d '{"messages": [{"role": "user", "content": "What is 2+2?"}]}'
  EOT
}

output "ssh_api_gateway" {
  description = "SSH command to connect to the API gateway"
  value       = "ssh ${var.ssh_user}@${google_compute_instance.api_gateway.network_interface[0].access_config[0].nat_ip}"
}

output "ssh_inference_worker" {
  description = "SSH to inference worker via API gateway as bastion"
  value       = "ssh -J ${var.ssh_user}@${google_compute_instance.api_gateway.network_interface[0].access_config[0].nat_ip} ${var.ssh_user}@${google_compute_instance.inference_worker.network_interface[0].network_ip}"
}

output "vpc_name" {
  description = "Name of the VPC"
  value       = google_compute_network.vpc.name
}

output "subnet_cidr" {
  description = "CIDR range of the private subnet"
  value       = google_compute_subnetwork.private.ip_cidr_range
}
