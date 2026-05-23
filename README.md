# Distributed LLM Inference Architecture

An enterprise-grade, infrastructure-as-code deployment of a distributed LLM inference engine on Google Cloud Platform (GCP). This architecture utilizes a strict 3-tier "walled garden" approach, isolating remote procedure call (RPC) workers within a private subnet while exposing a secure, rate-limited API Gateway to the public internet.

---

## Architecture Overview

The system is deployed across a Virtual Private Cloud (VPC) segregated into public-facing and internal resources. The public-facing API Gateway reverse-proxies HTTP requests into internal WebSockets, routing inference tasks to isolated backend workers.

```text
                                  ┌───────────────────────┐
                                  │    Public Internet    │
                                  └───────────┬───────────┘
                                              │ Inbound HTTP (Port 80)
                                              ▼
┌───────────────────────────────── GCP VPC (10.0.0.0/16) ──────────────────────────────────┐
│                                                                                          │
│  ┌───────────────────────── Private Subnet (10.0.1.0/24) ─────────────────────────────┐  │
│  │                                                                                    │  │
│  │                             ┌───────────────────────────┐                          │  │
│  │                             │      API Gateway VM       │                          │  │
│  │                             │ (e2-medium, Public IP)    │                          │  │
│  │                             │                           │                          │  │
│  │                             │ 1. Nginx (Reverse Proxy)  │                          │  │
│  │                             │ 2. iii-Engine (WS Router) │                          │  │
│  │                             └─────────────┬─────────────┘                          │  │
│  │                                           │                                        │  │
│  │                             ┌─────────────▼─────────────┐                          │  │
│  │                             │ Cloud Router & Cloud NAT  │                          │  │
│  │                             │ (Outbound Internet Access)│                          │  │
│  │                             └─────────────┬─────────────┘                          │  │
│  │                                           │                                        │  │
│  │   ┌───────────────────────────────────────▼─────────────────────────────────────┐  │  │
│  │   │                             Inference Worker VMs                            │  │  │
│  │   │                         (e2-standard-2, No Public IP)                       │  │  │
│  │   │                                                                             │  │  │
│  │   │  ┌─────────────────────────┐               ┌─────────────────────────────┐  │  │  │
│  │   │  │   TypeScript Worker     │               │        Python Worker        │  │  │  │
│  │   │  │ (HTTP to RPC Bridging)  │◄── WS RPC ───►│ (LLM Inference / gemma-3)   │  │  │  │
│  │   │  └─────────────────────────┘               └─────────────────────────────┘  │  │  │
│  │   └─────────────────────────────────────────────────────────────────────────────┘  │  │
│  └────────────────────────────────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────────────────────────────────┘
```

---

##  Core Security Choices

This architecture strictly enforces a **"Walled Garden"** security posture, ensuring absolute network hygiene and zero-trust internal routing:

1. **Private Subnet Isolation**: The inference workers reside entirely without public IP addresses. They cannot be directly reached from the public internet under any circumstances.
2. **Outbound-Only Egress**: The VPC routes outbound traffic (for fetching Docker images and HuggingFace model weights) through a **Cloud NAT**, ensuring internal instances can pull updates without exposing themselves.
3. **Strict Firewall Rules**: 
   - **`allow-http-ssh`**: Allows inbound traffic *only* on port `80` (HTTP) and port `22` (SSH, ideally restricted to specific administrator IPs) explicitly targeted to the `api-gateway` network tag.
   - **`deny-external-to-inference`**: Explicitly drops all public inbound traffic targeting the `inference-worker` tag.
   - **`allow-internal`**: Accepts inbound connections *exclusively* from within the VPC subnet CIDR range, meaning only the API Gateway can communicate with the inference node.
4. **Least Privilege Service Accounts**: Resources are provisioned via Terraform utilizing a scoped GCP Service Account, avoiding default overly permissive compute service accounts.

---

## Step-by-Step Deployment Guide

### Prerequisites
- **gcloud CLI**: Installed and authenticated (`gcloud auth login`).
- **Terraform**: Installed (≥ v1.5.0).
- **SSH Key Pair**: Generated and available locally (default: `~/.ssh/id_rsa.pub`).

### Execution

**1. Initialize Terraform**
```bash
cd terraform
terraform init
```

**2. Review the Infrastructure Plan**
```bash
# Copy the variables template
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars to specify your project_id, region, or allowed SSH IPs

terraform plan
```

**3. Apply the Infrastructure**
```bash
terraform apply -auto-approve
```
*Note the output values: `api_gateway_public_ip` and `inference_worker_internal_ip`.*

**4. Deploy Application Workloads**
```bash
# Return to the root directory
cd ..

# Execute the master deployment script
./scripts/deploy.sh
```

### Post-Deployment Verification
To verify the services are running correctly on the instances:

**API Gateway:**
```bash
ssh -i ~/.ssh/id_rsa deploy@<API_GATEWAY_PUBLIC_IP>
docker compose -f ~/iii-inference/docker/docker-compose.api-gateway.yml ps
docker compose -f ~/iii-inference/docker/docker-compose.api-gateway.yml logs -f iii-engine
```

**Inference Worker:**
```bash
# Use the API Gateway as a bastion/jump host
ssh -J deploy@<API_GATEWAY_PUBLIC_IP> deploy@<INFERENCE_WORKER_INTERNAL_IP>
docker compose -f ~/iii-inference/docker/docker-compose.inference.yml ps
docker compose -f ~/iii-inference/docker/docker-compose.inference.yml logs -f inference-worker
```

---

## API Specification & Verification

Once deployed, the API Gateway exposes a RESTful interface over HTTP, which is seamlessly bridged to the internal RPC mesh.

### Inference Request
**Endpoint:** `POST /v1/chat/completions`

**cURL Command:**
```bash
curl -X POST http://<API_GATEWAY_PUBLIC_IP>/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "messages": [
      {"role": "system", "content": "You are a helpful assistant."},
      {"role": "user", "content": "Explain the concept of infrastructure as code in one sentence."}
    ]
  }'
```

**Response (200 OK):**
```json
{
  "result": "Infrastructure as Code (IaC) is the process of managing and provisioning computing infrastructure through machine-readable definition files, rather than physical hardware configuration or interactive configuration tools."
}
```

### Health Check
**Endpoint:** `GET /health`

**cURL Command:**
```bash
curl http://<API_GATEWAY_PUBLIC_IP>/health
```

**Response (200 OK):**
```json
{
  "status": "healthy",
  "service": "iii-inference-gateway"
}
```
