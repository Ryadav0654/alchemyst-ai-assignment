variable "project_id" {
  description = "GCP project ID"
  type        = string
}

variable "region" {
  description = "GCP region for all resources"
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "GCP zone for compute instances"
  type        = string
  default     = "us-central1-a"
}

variable "vpc_name" {
  description = "Name of the VPC network"
  type        = string
  default     = "iii-inference-vpc"
}

variable "subnet_cidr" {
  description = "CIDR range for the private subnet"
  type        = string
  default     = "10.0.1.0/24"
}

variable "api_gateway_machine_type" {
  description = "Machine type for the API gateway VM"
  type        = string
  default     = "e2-medium"
}

variable "inference_machine_type" {
  description = "Machine type for the inference worker VM"
  type        = string
  default     = "e2-standard-2"
}

variable "ssh_user" {
  description = "SSH username for VM access"
  type        = string
  default     = "deploy"
}

variable "ssh_public_key_path" {
  description = "Path to the SSH public key for VM access"
  type        = string
  default     = "~/.ssh/id_rsa.pub"
}

variable "allowed_ssh_cidrs" {
  description = "CIDR ranges allowed to SSH into the API gateway"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}
