# DevOps Architectural Writeup

This document outlines the strategic engineering decisions required to evolve the current proof-of-concept (PoC) deployment into a highly resilient, globally scalable enterprise platform.

---

## 1. Production Hardening

Before launching this infrastructure to real-world users, several critical security and operational hardening measures must be implemented to elevate the architecture to enterprise standards.

### **Transit Security: Moving from HTTP to HTTPS**
Currently, the API Gateway accepts raw HTTP traffic. In a production environment, all data in transit must be encrypted.
*   **Implementation:** We will integrate **Google Cloud Certificate Manager** to provision and manage SSL/TLS certificates automatically. A **Global External Application Load Balancer** will be placed in front of the API Gateway VMs to handle TLS termination. The load balancer will securely forward traffic to the backend Nginx instances, ensuring end-to-end encryption.

### **Zero-Trust Access: Removing Port 22 SSH**
Exposing port 22 (SSH), even when restricted by IP, introduces an unnecessary attack vector and management overhead.
*   **Implementation:** We will completely remove inbound SSH firewall rules. Instance access will be managed exclusively via **Identity-Aware Proxy (IAP) TCP Forwarding**. This provides secure, auditable, and context-aware shell access tied directly to Google Workspace/Cloud Identity, without requiring open inbound ports, bastion hosts, or managing raw SSH keys.

### **Credential Management: Secret Manager**
Storing environment variables in `.env` files or hardcoding them in deployment scripts violates the principle of secure credential storage.
*   **Implementation:** All sensitive configurations, API tokens, and database credentials will be migrated to **Google Secret Manager**. The Compute Engine instances will utilize their attached Service Accounts to fetch these secrets dynamically at runtime, injecting them securely into the Docker containers via entrypoint scripts or GCP-native SDKs.

### **Observability: Centralized Log Aggregation**
Relying on localized Docker `json-file` logs makes troubleshooting distributed systems impossible.
*   **Implementation:** We will implement a centralized observability stack. The Docker daemon will be configured to use the `gcplogs` logging driver, natively streaming all container logs directly to **Google Cloud Logging**. Additionally, we will deploy the Ops Agent on the VMs to capture host metrics and export custom application metrics directly to **Google Cloud Monitoring (formerly Stackdriver)** for comprehensive alerting and dashboards.

---

## 2. Scaling 100x Larger Models

Migrating from a Small Language Model (SLM) like `gemma-3-270m` to a massive Large Language Model (LLM) (e.g., 70B+ parameters) fundamentally alters the compute, storage, and architectural requirements. 

### **Vertical Scaling: GPU-Backed Compute**
CPU inference is entirely unfeasible for massive LLMs due to memory bandwidth bottlenecks and compute limitations.
*   **Implementation:** The inference worker nodes must be vertically scaled to GPU-accelerated instances, such as the GCP **`a2` series (NVIDIA A100)** or **`g2` series (NVIDIA L4)**. The Terraform configurations will be updated to provision these specialized instances equipped with deep learning OS images, maximizing floating-point operations per second (FLOPS).

### **Storage Architecture: High-Throughput Weight Distribution**
A 70B parameter model requires 140GB+ of storage just for the weights. Downloading this on-the-fly at container startup via HuggingFace is slow and risks network timeouts.
*   **Implementation:** Model weights will be pre-downloaded and stored centrally in a **Google Cloud Storage (GCS)** bucket. We will utilize **Cloud Storage FUSE** to mount the bucket directly to the instances, or, for even lower latency and shared state, utilize **GCP Filestore** (NFS) attached to all inference workers, completely eliminating cold-start download times.

### **Optimized Execution: Specialized Serving Frameworks**
Raw Python scripts utilizing HuggingFace `transformers` lack the throughput optimizations required for high-concurrency production workloads.
*   **Implementation:** We will replace the custom Python inference loop with a specialized model serving framework. **vLLM** (leveraging PagedAttention) or **Triton Inference Server** will be deployed. These frameworks handle continuous batching, efficient KV cache management, and tensor parallelism across multiple GPUs, maximizing throughput and minimizing latency.

### **Decoupling: Asynchronous Message Queues**
Massive models have significantly longer generation times (Time To First Token and total generation time). Maintaining open synchronous HTTP connections through the API Gateway to the worker for the entire duration will lead to connection timeouts and Gateway resource exhaustion.
*   **Implementation:** We will introduce an asynchronous message queue, such as **Google Cloud Pub/Sub** or **Cloud Memorystore (Redis)**, between the API Gateway and the inference workers. The Gateway will instantly acknowledge the request, enqueue the prompt, and return a `job_id`. The inference workers will pull jobs from the queue at their own pace, and clients will use WebSockets or Server-Sent Events (SSE) to receive the streamed generation output asynchronously.
