#!/bin/bash

###############################################################################
#
#  GCP GKE DEPLOYMENT SCRIPT
#  =========================
#
#  Deploys the Gemini Monitor system to Google Kubernetes Engine:
#    - Dashboard (React + Node.js)
#    - PostgreSQL (Database)
#    - Health Checker (Python CronJob)
#
#  PREREQUISITES:
#    1. gcloud CLI installed and authenticated (run: gcloud auth login)
#    2. Existing GKE cluster with kubectl access
#    3. Docker installed and running
#    4. Node.js 18+ installed (for building React frontend)
#
#  USAGE:
#    ./deploy-gcp.sh          # Interactive deployment
#    ./deploy-gcp.sh --help   # Show help
#
###############################################################################

set -e

# ------------------------------------------------------------------------------
# CONFIGURATION
# ------------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)

# Default values
DEFAULT_NAMESPACE="gemini-monitor"
DEFAULT_AR_REPO="gemini-monitor-images"
DEFAULT_AR_LOCATION="us-central1"
DEFAULT_DB_PASSWORD="postgres"

# ------------------------------------------------------------------------------
# COLORS AND FORMATTING
# ------------------------------------------------------------------------------

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ------------------------------------------------------------------------------
# HELPER FUNCTIONS
# ------------------------------------------------------------------------------

header() {
    echo ""
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}  $1${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
}

step() {
    echo -e "${CYAN}▶${NC} $1"
}

success() {
    echo -e "${GREEN}✓${NC} $1"
}

warn() {
    echo -e "${YELLOW}⚠${NC} $1"
}

error() {
    echo -e "${RED}✗${NC} $1"
}

info() {
    echo -e "${CYAN}ℹ${NC} $1"
}

show_help() {
    echo ""
    echo "GCP GKE Deployment Script"
    echo ""
    echo "Usage: ./deploy-gcp.sh [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  --help      Show this help message"
    echo ""
    echo "This script will:"
    echo "  1. Create an Artifact Registry repository for Docker images"
    echo "  2. Build and push Dashboard and Health Checker images"
    echo "  3. Create Kubernetes namespace and secrets"
    echo "  4. Deploy PostgreSQL with persistent storage"
    echo "  5. Deploy Health Checker as a CronJob (runs every 5 minutes)"
    echo "  6. Deploy Dashboard with LoadBalancer service"
    echo ""
    echo "Prerequisites:"
    echo "  - gcloud CLI authenticated (gcloud auth login)"
    echo "  - Existing GKE cluster"
    echo "  - Docker running"
    echo "  - Node.js 18+ (for building frontend)"
    echo ""
    exit 0
}

# ------------------------------------------------------------------------------
# STEP 1: SHOW HELP IF REQUESTED
# ------------------------------------------------------------------------------

if [[ "$1" == "--help" || "$1" == "-h" ]]; then
    show_help
fi

# ------------------------------------------------------------------------------
# STEP 2: VALIDATE PREREQUISITES
# ------------------------------------------------------------------------------

validate_prerequisites() {
    header "Checking Prerequisites"

    local missing=0

    # Check gcloud
    step "Checking gcloud CLI..."
    if command -v gcloud &> /dev/null; then
        success "gcloud CLI installed"
    else
        error "gcloud CLI not found. Install from: https://cloud.google.com/sdk/docs/install"
        missing=1
    fi

    # Check kubectl
    step "Checking kubectl..."
    if command -v kubectl &> /dev/null; then
        success "kubectl installed"
    else
        error "kubectl not found. Install with: gcloud components install kubectl"
        missing=1
    fi

    # Check Docker
    step "Checking Docker..."
    if command -v docker &> /dev/null; then
        if docker info &> /dev/null; then
            success "Docker installed and running"
        else
            error "Docker is installed but not running. Please start Docker."
            missing=1
        fi
    else
        error "Docker not found. Install from: https://docs.docker.com/get-docker/"
        missing=1
    fi

    # Check Node.js
    step "Checking Node.js..."
    if command -v node &> /dev/null; then
        NODE_VERSION=$(node -v | cut -d'v' -f2 | cut -d'.' -f1)
        if [[ $NODE_VERSION -ge 18 ]]; then
            success "Node.js $(node -v) installed"
        else
            error "Node.js 18+ required. Current version: $(node -v)"
            missing=1
        fi
    else
        error "Node.js not found. Install from: https://nodejs.org/"
        missing=1
    fi

    # Check npm
    step "Checking npm..."
    if command -v npm &> /dev/null; then
        success "npm $(npm -v) installed"
    else
        error "npm not found"
        missing=1
    fi

    # Check gcloud authentication
    step "Checking gcloud authentication..."
    GCLOUD_ACCOUNT=$(gcloud auth list --filter=status:ACTIVE --format="value(account)" 2>/dev/null | head -1)
    if [[ -n "$GCLOUD_ACCOUNT" ]]; then
        success "Authenticated as: $GCLOUD_ACCOUNT"
    else
        error "Not authenticated. Run: gcloud auth login"
        missing=1
    fi

    if [[ $missing -eq 1 ]]; then
        echo ""
        error "Missing prerequisites. Please install required tools and try again."
        exit 1
    fi

    echo ""
    success "All prerequisites satisfied"
}

# ------------------------------------------------------------------------------
# STEP 3: COLLECT USER INPUT
# ------------------------------------------------------------------------------

collect_input() {
    header "Configuration"

    echo "Please provide the following values. Press Enter for defaults shown in brackets."
    echo ""

    # 1. GCP Project ID
    echo -e "${BOLD}1. GCP Project ID${NC}"
    echo "   The GCP project where your GKE cluster is running."
    CURRENT_PROJECT=$(gcloud config get-value project 2>/dev/null)
    if [[ -n "$CURRENT_PROJECT" ]]; then
        read -p "   Project ID [$CURRENT_PROJECT]: " GCP_PROJECT
        GCP_PROJECT=${GCP_PROJECT:-$CURRENT_PROJECT}
    else
        read -p "   Project ID: " GCP_PROJECT
    fi
    if [[ -z "$GCP_PROJECT" ]]; then
        error "Project ID is required"
        exit 1
    fi
    echo ""

    # 2. GKE Cluster Name
    echo -e "${BOLD}2. GKE Cluster Name${NC}"
    echo "   The name of your existing GKE cluster."
    read -p "   Cluster name: " GKE_CLUSTER
    if [[ -z "$GKE_CLUSTER" ]]; then
        error "Cluster name is required"
        exit 1
    fi
    echo ""

    # 3. GKE Cluster Location
    echo -e "${BOLD}3. GKE Cluster Location${NC}"
    echo "   Zone (us-central1-a) or region (us-central1) of your cluster."
    read -p "   Location: " GKE_LOCATION
    if [[ -z "$GKE_LOCATION" ]]; then
        error "Cluster location is required"
        exit 1
    fi
    echo ""

    # 4. Application Endpoint URL
    echo -e "${BOLD}4. Application Endpoint URL${NC}"
    echo "   URL of the application to monitor (health checker will call this)."
    echo "   Examples:"
    echo "     - Internal K8s service: http://my-app-service:8080"
    echo "     - External URL: https://api.example.com"
    read -p "   App endpoint: " APP_ENDPOINT
    if [[ -z "$APP_ENDPOINT" ]]; then
        error "App endpoint is required"
        exit 1
    fi
    echo ""

    # 5. Gemini API Key
    echo -e "${BOLD}5. Gemini API Key${NC}"
    echo "   Your Google Gemini API key for AI-powered log analysis."
    echo "   Get one at: https://aistudio.google.com/app/apikey"
    read -sp "   API Key (input hidden): " GEMINI_API_KEY
    echo ""
    if [[ -z "$GEMINI_API_KEY" ]]; then
        error "Gemini API key is required"
        exit 1
    fi
    echo ""

    # 6. PostgreSQL Password
    echo -e "${BOLD}6. PostgreSQL Password${NC}"
    echo "   Password for the PostgreSQL database."
    read -sp "   Password [$DEFAULT_DB_PASSWORD]: " DB_PASSWORD
    echo ""
    DB_PASSWORD=${DB_PASSWORD:-$DEFAULT_DB_PASSWORD}
    echo ""

    # 7. Kubernetes Namespace
    echo -e "${BOLD}7. Kubernetes Namespace${NC}"
    echo "   Namespace for deploying all resources."
    read -p "   Namespace [$DEFAULT_NAMESPACE]: " K8S_NAMESPACE
    K8S_NAMESPACE=${K8S_NAMESPACE:-$DEFAULT_NAMESPACE}
    echo ""

    # 8. Artifact Registry Repository Name
    echo -e "${BOLD}8. Artifact Registry Repository${NC}"
    echo "   Name for the Docker image repository in Artifact Registry."
    read -p "   Repository name [$DEFAULT_AR_REPO]: " AR_REPO
    AR_REPO=${AR_REPO:-$DEFAULT_AR_REPO}
    echo ""

    # 9. Artifact Registry Location
    echo -e "${BOLD}9. Artifact Registry Location${NC}"
    echo "   Location for Artifact Registry (e.g., us-central1, us, europe-west1)."
    read -p "   Location [$DEFAULT_AR_LOCATION]: " AR_LOCATION
    AR_LOCATION=${AR_LOCATION:-$DEFAULT_AR_LOCATION}
    echo ""

    # Compute derived values
    AR_HOSTNAME="${AR_LOCATION}-docker.pkg.dev"
    AR_PATH="${AR_HOSTNAME}/${GCP_PROJECT}/${AR_REPO}"
}

# ------------------------------------------------------------------------------
# STEP 4: CONFIRM CONFIGURATION
# ------------------------------------------------------------------------------

confirm_config() {
    header "Review Configuration"

    echo "Please verify the following settings:"
    echo ""
    echo "  GCP Project:          $GCP_PROJECT"
    echo "  GKE Cluster:          $GKE_CLUSTER"
    echo "  GKE Location:         $GKE_LOCATION"
    echo "  App Endpoint:         $APP_ENDPOINT"
    echo "  Gemini API Key:       ****${GEMINI_API_KEY: -4}"
    echo "  PostgreSQL Password:  ****"
    echo "  K8s Namespace:        $K8S_NAMESPACE"
    echo "  Artifact Registry:    $AR_PATH"
    echo ""

    read -p "Proceed with deployment? (y/N): " CONFIRM
    if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
        warn "Deployment cancelled"
        exit 0
    fi
}

# ------------------------------------------------------------------------------
# STEP 5: CONFIGURE GCP PROJECT
# ------------------------------------------------------------------------------

setup_gcp() {
    header "Setting Up GCP"

    step "Setting active project to: $GCP_PROJECT"
    gcloud config set project "$GCP_PROJECT" --quiet
    success "Project configured"

    step "Fetching GKE cluster credentials..."
    if [[ "$GKE_LOCATION" == *-*-* ]]; then
        # Zonal cluster (e.g., us-central1-a)
        gcloud container clusters get-credentials "$GKE_CLUSTER" \
            --zone "$GKE_LOCATION" \
            --project "$GCP_PROJECT" --quiet
    else
        # Regional cluster (e.g., us-central1)
        gcloud container clusters get-credentials "$GKE_CLUSTER" \
            --region "$GKE_LOCATION" \
            --project "$GCP_PROJECT" --quiet
    fi
    success "Cluster credentials configured"

    step "Verifying kubectl connectivity..."
    if kubectl cluster-info &> /dev/null; then
        success "Connected to cluster: $GKE_CLUSTER"
    else
        error "Cannot connect to cluster. Check your permissions."
        exit 1
    fi
}

# ------------------------------------------------------------------------------
# STEP 6: CREATE ARTIFACT REGISTRY
# ------------------------------------------------------------------------------

setup_artifact_registry() {
    header "Setting Up Artifact Registry"

    step "Enabling Artifact Registry API..."
    gcloud services enable artifactregistry.googleapis.com \
        --project "$GCP_PROJECT" --quiet
    success "API enabled"

    step "Checking if repository exists..."
    if gcloud artifacts repositories describe "$AR_REPO" \
        --location="$AR_LOCATION" \
        --project="$GCP_PROJECT" &> /dev/null; then
        info "Repository '$AR_REPO' already exists"
    else
        step "Creating repository: $AR_REPO"
        gcloud artifacts repositories create "$AR_REPO" \
            --repository-format=docker \
            --location="$AR_LOCATION" \
            --description="Gemini Monitor container images" \
            --project="$GCP_PROJECT"
        success "Repository created"
    fi

    step "Configuring Docker authentication..."
    gcloud auth configure-docker "$AR_HOSTNAME" --quiet
    success "Docker configured for Artifact Registry"
}

# ------------------------------------------------------------------------------
# STEP 7: BUILD AND PUSH IMAGES
# ------------------------------------------------------------------------------

build_images() {
    header "Building Docker Images"

    # Build Dashboard Image
    step "Building Dashboard image..."

    # Check if frontend build exists
    if [[ ! -d "$SCRIPT_DIR/dashboard/frontend/build" ]]; then
        step "Building React frontend..."
        cd "$SCRIPT_DIR/dashboard/frontend"
        npm install --silent --no-progress 2>/dev/null
        npm run build --silent 2>/dev/null
        cd "$SCRIPT_DIR"
        success "Frontend built"
    else
        info "Using existing frontend build"
    fi

    DASHBOARD_IMAGE="${AR_PATH}/dashboard:${TIMESTAMP}"
    DASHBOARD_IMAGE_LATEST="${AR_PATH}/dashboard:latest"

    docker build -t "$DASHBOARD_IMAGE" -t "$DASHBOARD_IMAGE_LATEST" \
        "$SCRIPT_DIR/dashboard/" --quiet
    success "Dashboard image built"

    step "Pushing Dashboard image..."
    docker push "$DASHBOARD_IMAGE" --quiet
    docker push "$DASHBOARD_IMAGE_LATEST" --quiet
    success "Dashboard image pushed: $DASHBOARD_IMAGE_LATEST"

    # Build Health Checker Image
    step "Building Health Checker image..."

    HEALTH_CHECKER_IMAGE="${AR_PATH}/health-checker:${TIMESTAMP}"
    HEALTH_CHECKER_IMAGE_LATEST="${AR_PATH}/health-checker:latest"

    docker build -t "$HEALTH_CHECKER_IMAGE" -t "$HEALTH_CHECKER_IMAGE_LATEST" \
        "$SCRIPT_DIR/health-checker/" --quiet
    success "Health Checker image built"

    step "Pushing Health Checker image..."
    docker push "$HEALTH_CHECKER_IMAGE" --quiet
    docker push "$HEALTH_CHECKER_IMAGE_LATEST" --quiet
    success "Health Checker image pushed: $HEALTH_CHECKER_IMAGE_LATEST"

    info "PostgreSQL will use official image: postgres:14-alpine"
}

# ------------------------------------------------------------------------------
# STEP 8: CREATE KUBERNETES NAMESPACE
# ------------------------------------------------------------------------------

create_namespace() {
    header "Creating Kubernetes Namespace"

    step "Creating namespace: $K8S_NAMESPACE"
    kubectl create namespace "$K8S_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
    success "Namespace ready"
}

# ------------------------------------------------------------------------------
# STEP 9: CREATE SECRETS
# ------------------------------------------------------------------------------

create_secrets() {
    header "Creating Kubernetes Secrets"

    step "Creating gemini-secret (API key)..."
    kubectl create secret generic gemini-secret \
        --namespace="$K8S_NAMESPACE" \
        --from-literal=gemini-api-key="$GEMINI_API_KEY" \
        --dry-run=client -o yaml | kubectl apply -f -
    success "gemini-secret created"

    step "Creating db-credentials (PostgreSQL)..."
    kubectl create secret generic db-credentials \
        --namespace="$K8S_NAMESPACE" \
        --from-literal=db-user="postgres" \
        --from-literal=db-password="$DB_PASSWORD" \
        --dry-run=client -o yaml | kubectl apply -f -
    success "db-credentials created"
}

# ------------------------------------------------------------------------------
# STEP 10: DEPLOY POSTGRESQL
# ------------------------------------------------------------------------------

deploy_postgres() {
    header "Deploying PostgreSQL"

    step "Creating PostgreSQL init script ConfigMap..."
    cat <<'INITEOF' | kubectl apply -n "$K8S_NAMESPACE" -f -
apiVersion: v1
kind: ConfigMap
metadata:
  name: postgres-init-script
data:
  init.sql: |
    -- Create health_checks table for storing health check results
    CREATE TABLE IF NOT EXISTS health_checks (
        id SERIAL PRIMARY KEY,
        timestamp TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
        status VARCHAR(50) NOT NULL,
        error_summary TEXT,
        raw_logs TEXT
    );

    -- Create app_status table for current application state
    CREATE TABLE IF NOT EXISTS app_status (
        id INTEGER PRIMARY KEY DEFAULT 1,
        current_status VARCHAR(50) DEFAULT 'unknown',
        last_check_time TIMESTAMP,
        failure_count INTEGER DEFAULT 0,
        CONSTRAINT single_row CHECK (id = 1)
    );

    -- Initialize app_status with default row
    INSERT INTO app_status (id, current_status, failure_count)
    VALUES (1, 'unknown', 0)
    ON CONFLICT (id) DO NOTHING;

    -- Create index for faster timestamp queries
    CREATE INDEX IF NOT EXISTS idx_health_checks_timestamp
    ON health_checks(timestamp DESC);
INITEOF
    success "ConfigMap created"

    step "Creating PersistentVolumeClaim..."
    cat <<EOF | kubectl apply -n "$K8S_NAMESPACE" -f -
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: postgres-pvc
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 5Gi
EOF
    success "PVC created"

    step "Deploying PostgreSQL..."
    cat <<EOF | kubectl apply -n "$K8S_NAMESPACE" -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: postgres
  labels:
    app: postgres
spec:
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
      - name: postgres
        image: postgres:14-alpine
        ports:
        - containerPort: 5432
        env:
        - name: POSTGRES_DB
          value: "failuredb"
        - name: POSTGRES_USER
          valueFrom:
            secretKeyRef:
              name: db-credentials
              key: db-user
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: db-credentials
              key: db-password
        - name: PGDATA
          value: "/var/lib/postgresql/data/pgdata"
        volumeMounts:
        - name: postgres-storage
          mountPath: /var/lib/postgresql/data
        - name: init-script
          mountPath: /docker-entrypoint-initdb.d
        resources:
          requests:
            memory: "256Mi"
            cpu: "250m"
          limits:
            memory: "512Mi"
            cpu: "500m"
        readinessProbe:
          exec:
            command: ["pg_isready", "-U", "postgres"]
          initialDelaySeconds: 5
          periodSeconds: 10
        livenessProbe:
          exec:
            command: ["pg_isready", "-U", "postgres"]
          initialDelaySeconds: 30
          periodSeconds: 10
      volumes:
      - name: postgres-storage
        persistentVolumeClaim:
          claimName: postgres-pvc
      - name: init-script
        configMap:
          name: postgres-init-script
---
apiVersion: v1
kind: Service
metadata:
  name: postgres-service
spec:
  selector:
    app: postgres
  ports:
  - port: 5432
    targetPort: 5432
  type: ClusterIP
EOF
    success "PostgreSQL deployment created"

    step "Waiting for PostgreSQL to be ready..."
    kubectl rollout status deployment/postgres -n "$K8S_NAMESPACE" --timeout=180s
    success "PostgreSQL is running"
}

# ------------------------------------------------------------------------------
# STEP 11: DEPLOY HEALTH CHECKER
# ------------------------------------------------------------------------------

deploy_health_checker() {
    header "Deploying Health Checker"

    step "Creating RBAC resources..."
    cat <<EOF | kubectl apply -n "$K8S_NAMESPACE" -f -
apiVersion: v1
kind: ServiceAccount
metadata:
  name: health-checker-sa
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: health-checker-role
rules:
- apiGroups: [""]
  resources: ["pods", "pods/log"]
  verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: health-checker-rolebinding
subjects:
- kind: ServiceAccount
  name: health-checker-sa
  namespace: $K8S_NAMESPACE
roleRef:
  kind: Role
  name: health-checker-role
  apiGroup: rbac.authorization.k8s.io
EOF
    success "RBAC configured"

    step "Creating Health Checker CronJob..."
    cat <<EOF | kubectl apply -n "$K8S_NAMESPACE" -f -
apiVersion: batch/v1
kind: CronJob
metadata:
  name: health-checker
spec:
  # Run every 5 minutes
  schedule: "*/5 * * * *"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: health-checker-sa
          restartPolicy: OnFailure
          containers:
          - name: health-checker
            image: ${AR_PATH}/health-checker:latest
            imagePullPolicy: Always
            env:
            - name: JAVA_APP_URL
              value: "$APP_ENDPOINT"
            - name: GEMINI_API_KEY
              valueFrom:
                secretKeyRef:
                  name: gemini-secret
                  key: gemini-api-key
            - name: DB_HOST
              value: "postgres-service"
            - name: DB_NAME
              value: "failuredb"
            - name: DB_USER
              valueFrom:
                secretKeyRef:
                  name: db-credentials
                  key: db-user
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: db-credentials
                  key: db-password
            - name: NAMESPACE
              value: "$K8S_NAMESPACE"
            resources:
              requests:
                memory: "128Mi"
                cpu: "100m"
              limits:
                memory: "256Mi"
                cpu: "250m"
EOF
    success "Health Checker CronJob created"
}

# ------------------------------------------------------------------------------
# STEP 12: DEPLOY DASHBOARD
# ------------------------------------------------------------------------------

deploy_dashboard() {
    header "Deploying Dashboard"

    step "Creating Dashboard Deployment and Service..."
    cat <<EOF | kubectl apply -n "$K8S_NAMESPACE" -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: dashboard
  labels:
    app: dashboard
spec:
  replicas: 1
  selector:
    matchLabels:
      app: dashboard
  template:
    metadata:
      labels:
        app: dashboard
    spec:
      containers:
      - name: dashboard
        image: ${AR_PATH}/dashboard:latest
        imagePullPolicy: Always
        ports:
        - containerPort: 3001
        env:
        - name: JAVA_APP_URL
          value: "$APP_ENDPOINT"
        - name: DB_HOST
          value: "postgres-service"
        - name: DB_NAME
          value: "failuredb"
        - name: DB_USER
          valueFrom:
            secretKeyRef:
              name: db-credentials
              key: db-user
        - name: DB_PASSWORD
          valueFrom:
            secretKeyRef:
              name: db-credentials
              key: db-password
        - name: GEMINI_API_KEY
          valueFrom:
            secretKeyRef:
              name: gemini-secret
              key: gemini-api-key
        resources:
          requests:
            memory: "256Mi"
            cpu: "250m"
          limits:
            memory: "512Mi"
            cpu: "500m"
        readinessProbe:
          httpGet:
            path: /api/health
            port: 3001
          initialDelaySeconds: 10
          periodSeconds: 10
        livenessProbe:
          httpGet:
            path: /api/health
            port: 3001
          initialDelaySeconds: 30
          periodSeconds: 15
---
apiVersion: v1
kind: Service
metadata:
  name: dashboard-service
spec:
  selector:
    app: dashboard
  ports:
  - port: 80
    targetPort: 3001
  type: LoadBalancer
EOF
    success "Dashboard deployment created"

    step "Waiting for Dashboard to be ready..."
    kubectl rollout status deployment/dashboard -n "$K8S_NAMESPACE" --timeout=180s
    success "Dashboard is running"
}

# ------------------------------------------------------------------------------
# STEP 13: DISPLAY RESULTS
# ------------------------------------------------------------------------------

show_results() {
    header "Deployment Complete"

    echo -e "${BOLD}Resources Deployed:${NC}"
    echo ""

    kubectl get deployments -n "$K8S_NAMESPACE"
    echo ""

    kubectl get services -n "$K8S_NAMESPACE"
    echo ""

    kubectl get cronjobs -n "$K8S_NAMESPACE"
    echo ""

    kubectl get pods -n "$K8S_NAMESPACE"
    echo ""

    header "Accessing the Dashboard"

    info "Waiting for LoadBalancer IP assignment (may take 1-3 minutes)..."

    EXTERNAL_IP=""
    for i in {1..30}; do
        EXTERNAL_IP=$(kubectl get service dashboard-service -n "$K8S_NAMESPACE" \
            -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
        if [[ -z "$EXTERNAL_IP" ]]; then
            EXTERNAL_IP=$(kubectl get service dashboard-service -n "$K8S_NAMESPACE" \
                -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)
        fi
        if [[ -n "$EXTERNAL_IP" ]]; then
            break
        fi
        echo -n "."
        sleep 10
    done
    echo ""

    if [[ -n "$EXTERNAL_IP" ]]; then
        echo ""
        echo -e "${GREEN}${BOLD}Dashboard URL: http://${EXTERNAL_IP}${NC}"
        echo ""
    else
        warn "LoadBalancer IP still pending. Check with:"
        echo "    kubectl get service dashboard-service -n $K8S_NAMESPACE"
        echo ""
    fi

    header "Useful Commands"

    echo "# View pod logs"
    echo "kubectl logs -f deployment/dashboard -n $K8S_NAMESPACE"
    echo "kubectl logs -f deployment/postgres -n $K8S_NAMESPACE"
    echo ""

    echo "# Trigger health check manually"
    echo "kubectl create job health-check-manual-\$(date +%s) --from=cronjob/health-checker -n $K8S_NAMESPACE"
    echo ""

    echo "# View health check job logs"
    echo "kubectl logs job/\$(kubectl get jobs -n $K8S_NAMESPACE --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}') -n $K8S_NAMESPACE"
    echo ""

    echo "# Update Gemini API key"
    echo "kubectl create secret generic gemini-secret --from-literal=gemini-api-key=NEW_KEY -n $K8S_NAMESPACE --dry-run=client -o yaml | kubectl apply -f -"
    echo "kubectl rollout restart deployment/dashboard -n $K8S_NAMESPACE"
    echo ""

    echo "# Delete everything"
    echo "kubectl delete namespace $K8S_NAMESPACE"
    echo ""

    echo "# Delete Artifact Registry images"
    echo "gcloud artifacts docker images delete ${AR_PATH}/dashboard --delete-tags --quiet"
    echo "gcloud artifacts docker images delete ${AR_PATH}/health-checker --delete-tags --quiet"
    echo ""

    success "Deployment finished successfully!"
}

# ------------------------------------------------------------------------------
# MAIN EXECUTION
# ------------------------------------------------------------------------------

main() {
    echo ""
    echo -e "${BOLD}╔═══════════════════════════════════════════════════════════╗${NC}"
    echo -e "${BOLD}║       GCP GKE Deployment - Gemini Monitor System          ║${NC}"
    echo -e "${BOLD}╚═══════════════════════════════════════════════════════════╝${NC}"
    echo ""
    echo "This script will deploy:"
    echo "  • Dashboard      - Web UI with Gemini AI chat"
    echo "  • PostgreSQL     - Database for health check history"
    echo "  • Health Checker - CronJob monitoring your application"
    echo ""

    validate_prerequisites
    collect_input
    confirm_config
    setup_gcp
    setup_artifact_registry
    build_images
    create_namespace
    create_secrets
    deploy_postgres
    deploy_health_checker
    deploy_dashboard
    show_results
}

main "$@"
