#!/usr/bin/env bash
# Master deployment: terraform → SSH → docker compose on both VMs
# Usage: ./scripts/deploy.sh [--plan-only | --destroy]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TERRAFORM_DIR="$PROJECT_DIR/terraform"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()  { echo -e "${BLUE}[INFO]${NC}  $*"; }
log_ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

check_prerequisites() {
    log_info "Checking prerequisites..."
    local missing=()
    command -v terraform &>/dev/null || missing+=("terraform")
    command -v gcloud &>/dev/null    || missing+=("gcloud")
    command -v ssh &>/dev/null       || missing+=("ssh")
    command -v jq &>/dev/null        || missing+=("jq")

    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing: ${missing[*]}"
        exit 1
    fi

    if ! gcloud auth list --filter="status:ACTIVE" --format="value(account)" | head -1 | grep -q '.'; then
        log_error "Not authenticated with GCP. Run: gcloud auth login"
        exit 1
    fi

    if [[ ! -f "$HOME/.ssh/id_rsa.pub" ]]; then
        log_warn "No SSH key found, generating..."
        ssh-keygen -t rsa -b 4096 -f "$HOME/.ssh/id_rsa" -N "" -q
    fi

    log_ok "All prerequisites met"
}

terraform_init() {
    log_info "Initializing Terraform..."
    cd "$TERRAFORM_DIR"
    terraform init -input=false
}

terraform_plan() {
    log_info "Planning infrastructure..."
    cd "$TERRAFORM_DIR"
    terraform plan -out=tfplan
}

terraform_apply() {
    log_info "Applying infrastructure..."
    cd "$TERRAFORM_DIR"
    terraform apply -auto-approve tfplan
}

terraform_destroy() {
    log_warn "Destroying all infrastructure..."
    cd "$TERRAFORM_DIR"
    terraform destroy -auto-approve
}

get_terraform_output() {
    cd "$TERRAFORM_DIR"
    terraform output -raw "$1" 2>/dev/null
}

wait_for_vm() {
    local host="$1"
    local max_retries=30
    local retry=0
    log_info "Waiting for VM at $host..."
    while ! ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 \
               -o BatchMode=yes "deploy@$host" "echo ready" &>/dev/null; do
        retry=$((retry + 1))
        if [[ $retry -ge $max_retries ]]; then
            log_error "VM at $host not ready after $max_retries attempts"
            exit 1
        fi
        echo -n "."
        sleep 10
    done
    echo ""
    log_ok "VM at $host is ready"
}

wait_for_docker() {
    local host="$1"
    local max_retries=20
    local retry=0
    log_info "Waiting for Docker on $host..."
    while ! ssh -o StrictHostKeyChecking=no "deploy@$host" "docker info" &>/dev/null; do
        retry=$((retry + 1))
        if [[ $retry -ge $max_retries ]]; then
            log_error "Docker not ready on $host"
            exit 1
        fi
        echo -n "."
        sleep 15
    done
    echo ""
    log_ok "Docker ready on $host"
}

deploy_to_vm() {
    local host="$1"
    local compose_file="$2"
    local env_content="$3"
    local vm_name="$4"

    log_info "Deploying to $vm_name ($host)..."

    ssh -o StrictHostKeyChecking=no "deploy@$host" \
        "mkdir -p ~/iii-inference/{docker,config,quickstart/workers}"

    scp -o StrictHostKeyChecking=no -r \
        "$PROJECT_DIR/docker/"* "deploy@$host:~/iii-inference/docker/"
    scp -o StrictHostKeyChecking=no -r \
        "$PROJECT_DIR/config/"* "deploy@$host:~/iii-inference/config/"
    scp -o StrictHostKeyChecking=no -r \
        "$PROJECT_DIR/quickstart/workers/" "deploy@$host:~/iii-inference/quickstart/workers/"

    ssh -o StrictHostKeyChecking=no "deploy@$host" \
        "cat > ~/iii-inference/.env << 'ENVEOF'
$env_content
ENVEOF"

    ssh -o StrictHostKeyChecking=no "deploy@$host" \
        "cd ~/iii-inference && \
         docker compose -f $compose_file build && \
         docker compose -f $compose_file up -d"

    log_ok "Services started on $vm_name"
}

main() {
    local action="${1:-deploy}"

    echo ""
    echo "  iii Distributed Inference — Deployment"
    echo ""

    case "$action" in
        --plan-only)
            check_prerequisites
            terraform_init
            terraform_plan
            log_ok "Dry run complete."
            exit 0
            ;;
        --destroy)
            terraform_init
            terraform_destroy
            exit 0
            ;;
    esac

    check_prerequisites
    terraform_init
    terraform_plan
    terraform_apply

    API_GATEWAY_PUBLIC_IP=$(get_terraform_output "api_gateway_public_ip")
    API_GATEWAY_INTERNAL_IP=$(get_terraform_output "api_gateway_internal_ip")
    INFERENCE_WORKER_IP=$(get_terraform_output "inference_worker_internal_ip")

    log_info "API Gateway Public:  $API_GATEWAY_PUBLIC_IP"
    log_info "API Gateway Internal: $API_GATEWAY_INTERNAL_IP"
    log_info "Inference Worker:     $INFERENCE_WORKER_IP"

    wait_for_vm "$API_GATEWAY_PUBLIC_IP"
    wait_for_docker "$API_GATEWAY_PUBLIC_IP"

    # extra time for private VM startup
    sleep 60

    # deploy api gateway
    deploy_to_vm \
        "$API_GATEWAY_PUBLIC_IP" \
        "docker/docker-compose.api-gateway.yml" \
        "III_URL=ws://iii-engine:49134
HTTP_PORT=3111
HTTP_HOST=0.0.0.0" \
        "api-gateway"

    # deploy inference worker via bastion
    log_info "Deploying inference worker via bastion..."

    ssh -o StrictHostKeyChecking=no "deploy@$API_GATEWAY_PUBLIC_IP" \
        "ssh -o StrictHostKeyChecking=no deploy@$INFERENCE_WORKER_IP \
         'mkdir -p ~/iii-inference/{docker,config,quickstart/workers}'"

    scp -o StrictHostKeyChecking=no -o "ProxyJump=deploy@$API_GATEWAY_PUBLIC_IP" \
        -r "$PROJECT_DIR/docker/"* \
        "deploy@$INFERENCE_WORKER_IP:~/iii-inference/docker/"

    scp -o StrictHostKeyChecking=no -o "ProxyJump=deploy@$API_GATEWAY_PUBLIC_IP" \
        -r "$PROJECT_DIR/quickstart/workers/inference-worker" \
        "deploy@$INFERENCE_WORKER_IP:~/iii-inference/quickstart/workers/"

    ssh -o StrictHostKeyChecking=no -o "ProxyJump=deploy@$API_GATEWAY_PUBLIC_IP" \
        "deploy@$INFERENCE_WORKER_IP" \
        "cat > ~/iii-inference/.env << ENVEOF
III_URL=ws://$API_GATEWAY_INTERNAL_IP:49134
ENVEOF
cd ~/iii-inference && \
docker compose -f docker/docker-compose.inference.yml build && \
docker compose -f docker/docker-compose.inference.yml up -d"

    log_ok "Inference worker deployed"

    # wait for model download + startup
    log_info "Waiting 120s for model download..."
    sleep 120

    log_info "Running end-to-end test..."
    bash "$SCRIPT_DIR/test-api.sh" "$API_GATEWAY_PUBLIC_IP"

    echo ""
    echo "  Deployment Complete!"
    echo "  API: http://$API_GATEWAY_PUBLIC_IP/v1/chat/completions"
    echo "  Health: http://$API_GATEWAY_PUBLIC_IP/health"
    echo "  SSH Gateway: ssh deploy@$API_GATEWAY_PUBLIC_IP"
    echo "  SSH Inference: ssh -J deploy@$API_GATEWAY_PUBLIC_IP deploy@$INFERENCE_WORKER_IP"
    echo ""
}

main "$@"
