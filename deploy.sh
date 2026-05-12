#!/bin/bash

set -e

# Ensure we're in the right directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "================================================"
echo "  Gemini-Powered Failure Monitoring Deployment  "
echo "  (Kind Kubernetes Cluster)                     "
echo "================================================"
echo ""

# Colors for output
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Cluster name
CLUSTER_NAME="failure-monitor"

# Check if Gemini API key is set
if [ -z "$GEMINI_API_KEY" ]; then
    echo -e "${YELLOW}WARNING: GEMINI_API_KEY environment variable is not set.${NC}"
    echo "Please set it before deploying:"
    echo "  export GEMINI_API_KEY='your-api-key-here'"
    echo ""
    read -p "Do you want to continue anyway? (y/n) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        exit 1
    fi
fi

# Check if Kind cluster exists, if not create it
echo -e "${GREEN}Step 0: Checking Kind cluster...${NC}"
if ! kind get clusters 2>/dev/null | grep -q "^${CLUSTER_NAME}$"; then
    echo "Creating Kind cluster '${CLUSTER_NAME}'..."
    kind create cluster --name ${CLUSTER_NAME} --config - <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
- role: control-plane
  extraPortMappings:
  - containerPort: 30002
    hostPort: 30002
    protocol: TCP
EOF
else
    echo "Kind cluster '${CLUSTER_NAME}' already exists."
fi

# Set kubectl context to use the Kind cluster
kubectl cluster-info --context kind-${CLUSTER_NAME}

echo ""
echo -e "${GREEN}Step 1: Building Docker images...${NC}"
echo ""

# Build Java app
echo "Building Java application..."
docker build -t failure-app:latest ./java-app

# Build dashboard
echo "Building dashboard (with Gemini)..."
cd dashboard
# Build frontend
cd frontend
npm install
npm run build
cd ..
# Build Docker image
docker build -f Dockerfile -t dashboard-gemini:latest .
cd ..

# Build health checker
echo "Building health checker (with Gemini)..."
cd health-checker
docker build -t health-checker:latest .
cd ..

echo ""
echo -e "${GREEN}Step 2: Loading images into Kind cluster...${NC}"
kind load docker-image failure-app:latest --name ${CLUSTER_NAME}
kind load docker-image dashboard-gemini:latest --name ${CLUSTER_NAME}
kind load docker-image health-checker:latest --name ${CLUSTER_NAME}

echo ""
echo -e "${GREEN}Step 3: Creating Kubernetes namespace...${NC}"
kubectl apply -f k8s-manifests/00-namespace.yaml

echo ""
echo -e "${GREEN}Step 4: Creating secrets...${NC}"
# Update Gemini secret if environment variable is set
if [ ! -z "$GEMINI_API_KEY" ]; then
    echo "Using GEMINI_API_KEY from environment..."
    kubectl create secret generic gemini-secret \
        --from-literal=gemini-api-key="$GEMINI_API_KEY" \
        --namespace=openai-monitor \
        --dry-run=client -o yaml | kubectl apply -f -
else
    echo "Using placeholder API key (update k8s-manifests/01-secrets.yaml with your key)"
    kubectl apply -f k8s-manifests/01-secrets.yaml
fi

kubectl apply -f k8s-manifests/03-app-secrets.yaml

echo ""
echo -e "${GREEN}Step 5: Deploying PostgreSQL...${NC}"
kubectl apply -f k8s-manifests/02-postgres.yaml
echo "Waiting for PostgreSQL to be ready..."
kubectl wait --for=condition=ready pod -l app=postgres -n openai-monitor --timeout=120s

echo ""
echo -e "${GREEN}Step 6: Creating ConfigMaps...${NC}"
kubectl apply -f k8s-manifests/04-app-config.yaml

echo ""
echo -e "${GREEN}Step 7: Deploying Java application...${NC}"
kubectl apply -f k8s-manifests/05-java-app.yaml
echo "Waiting for Java app to be ready..."
kubectl wait --for=condition=ready pod -l app=failure-app -n openai-monitor --timeout=120s

echo ""
echo -e "${GREEN}Step 8: Deploying health checker...${NC}"
kubectl apply -f k8s-manifests/06-health-checker.yaml

echo ""
echo -e "${GREEN}Step 9: Deploying dashboard...${NC}"
kubectl apply -f k8s-manifests/07-dashboard.yaml
echo "Waiting for dashboard to be ready..."
kubectl wait --for=condition=ready pod -l app=dashboard -n openai-monitor --timeout=120s

echo ""
echo -e "${GREEN}================================================${NC}"
echo -e "${GREEN}  Deployment Complete!${NC}"
echo -e "${GREEN}================================================${NC}"
echo ""
echo "All services are running. To access the dashboard:"
echo ""
echo "  Open in browser: http://localhost:30002"
echo ""
echo "To view logs:"
echo "  kubectl logs -f deployment/dashboard -n openai-monitor"
echo "  kubectl logs -f deployment/failure-app -n openai-monitor"
echo ""
echo "To manually trigger a health check:"
echo "  kubectl create job --from=cronjob/health-checker manual-check -n openai-monitor"
echo ""
echo "To delete the cluster when done:"
echo "  kind delete cluster --name ${CLUSTER_NAME}"
echo ""
echo -e "${YELLOW}Note: Make sure your Gemini API key is set correctly in the secret!${NC}"
echo ""
