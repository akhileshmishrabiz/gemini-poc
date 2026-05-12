# GCP GKE Deployment Guide

This guide covers deploying the Gemini Monitor system to Google Kubernetes Engine (GKE).

## Table of Contents

1. [Overview](#overview)
2. [Prerequisites](#prerequisites)
3. [Quick Start](#quick-start)
4. [Manual Deployment](#manual-deployment)
5. [Post-Deployment](#post-deployment)
6. [Troubleshooting](#troubleshooting)
7. [Cleanup](#cleanup)

---

## Overview

### What Gets Deployed

| Component | Description | Image |
|-----------|-------------|-------|
| **Dashboard** | React + Node.js web UI with Gemini AI chat | Custom (Artifact Registry) |
| **PostgreSQL** | Database for health check history | `postgres:14-alpine` |
| **Health Checker** | CronJob that monitors your app every 5 minutes | Custom (Artifact Registry) |

### Architecture

```
                                    ┌─────────────────┐
                                    │   Your App      │
                                    │  (External or   │
                                    │   K8s Service)  │
                                    └────────▲────────┘
                                             │ HTTP health check
┌──────────────────────────────────────────────────────────────────┐
│  GKE Cluster                               │                      │
│  ┌─────────────────┐    ┌─────────────────┴───┐                  │
│  │    Dashboard    │    │   Health Checker    │                  │
│  │   (LoadBalancer)│    │     (CronJob)       │                  │
│  │    Port 80      │    │   Every 5 minutes   │                  │
│  └────────┬────────┘    └──────────┬──────────┘                  │
│           │                        │                              │
│           │    ┌───────────────────┘                              │
│           │    │                                                  │
│           ▼    ▼                                                  │
│  ┌─────────────────┐                                             │
│  │   PostgreSQL    │                                             │
│  │   (ClusterIP)   │                                             │
│  │   Port 5432     │                                             │
│  └─────────────────┘                                             │
│                                                                   │
│  Namespace: gemini-monitor                                        │
└───────────────────────────────────────────────────────────────────┘
```

---

## Prerequisites

### Required Tools

| Tool | Version | Installation |
|------|---------|--------------|
| gcloud CLI | Latest | https://cloud.google.com/sdk/docs/install |
| kubectl | 1.24+ | `gcloud components install kubectl` |
| Docker | 20.10+ | https://docs.docker.com/get-docker/ |
| Node.js | 18+ | https://nodejs.org/ |

### GCP Requirements

- GCP account with billing enabled
- Existing GKE cluster
- IAM permissions:
  - `roles/container.developer` (GKE access)
  - `roles/artifactregistry.admin` (create/push images)

### Required Information

Before running the deployment, gather:

| Item | Description | Example |
|------|-------------|---------|
| GCP Project ID | Your GCP project | `my-project-123` |
| GKE Cluster Name | Existing cluster name | `production-cluster` |
| GKE Location | Zone or region | `us-central1-a` |
| App Endpoint | URL to monitor | `http://my-app:8080` |
| Gemini API Key | From Google AI Studio | `AIza...` |

### Get Gemini API Key

1. Go to https://aistudio.google.com/app/apikey
2. Click **Create API Key**
3. Copy and save securely

---

## Quick Start

### Step 1: Authenticate with GCP

```bash
gcloud auth login
```

### Step 2: Run the Deployment Script

```bash
chmod +x deploy-gcp.sh
./deploy-gcp.sh
```

The script will prompt for all required values and handle the deployment automatically.

### Step 3: Access Dashboard

After deployment completes, the script displays the Dashboard URL. If pending:

```bash
kubectl get service dashboard-service -n gemini-monitor
```

---

## Manual Deployment

If you prefer to deploy manually or need to customize the deployment:

### Step 1: Set Variables

```bash
# Required - Set these values
export GCP_PROJECT="your-project-id"
export GKE_CLUSTER="your-cluster-name"
export GKE_LOCATION="us-central1-a"
export APP_ENDPOINT="http://your-app:8080"
export GEMINI_API_KEY="your-api-key"
export DB_PASSWORD="your-db-password"

# Optional - Defaults shown
export K8S_NAMESPACE="gemini-monitor"
export AR_REPO="gemini-monitor-images"
export AR_LOCATION="us-central1"
```

### Step 2: Configure GCP

```bash
# Set project
gcloud config set project $GCP_PROJECT

# Get cluster credentials
gcloud container clusters get-credentials $GKE_CLUSTER \
    --zone $GKE_LOCATION \
    --project $GCP_PROJECT

# Verify connection
kubectl cluster-info
```

### Step 3: Create Artifact Registry

```bash
# Enable API
gcloud services enable artifactregistry.googleapis.com

# Create repository
gcloud artifacts repositories create $AR_REPO \
    --repository-format=docker \
    --location=$AR_LOCATION \
    --description="Gemini Monitor images"

# Configure Docker auth
gcloud auth configure-docker ${AR_LOCATION}-docker.pkg.dev
```

### Step 4: Build and Push Images

```bash
AR_PATH="${AR_LOCATION}-docker.pkg.dev/${GCP_PROJECT}/${AR_REPO}"

# Build frontend
cd dashboard/frontend
npm install
npm run build
cd ../..

# Build and push Dashboard
docker build -t ${AR_PATH}/dashboard:latest ./dashboard/
docker push ${AR_PATH}/dashboard:latest

# Build and push Health Checker
docker build -t ${AR_PATH}/health-checker:latest ./health-checker/
docker push ${AR_PATH}/health-checker:latest
```

### Step 5: Create Namespace

```bash
kubectl create namespace $K8S_NAMESPACE
```

### Step 6: Create Secrets

```bash
# Gemini API key
kubectl create secret generic gemini-secret \
    --namespace=$K8S_NAMESPACE \
    --from-literal=gemini-api-key="$GEMINI_API_KEY"

# Database credentials
kubectl create secret generic db-credentials \
    --namespace=$K8S_NAMESPACE \
    --from-literal=db-user="postgres" \
    --from-literal=db-password="$DB_PASSWORD"
```

### Step 7: Deploy PostgreSQL

```bash
# Apply PostgreSQL manifests (ConfigMap, PVC, Deployment, Service)
kubectl apply -f - <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: postgres-init-script
  namespace: $K8S_NAMESPACE
data:
  init.sql: |
    CREATE TABLE IF NOT EXISTS health_checks (
        id SERIAL PRIMARY KEY,
        timestamp TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
        status VARCHAR(50) NOT NULL,
        error_summary TEXT,
        raw_logs TEXT
    );
    CREATE TABLE IF NOT EXISTS app_status (
        id INTEGER PRIMARY KEY DEFAULT 1,
        current_status VARCHAR(50) DEFAULT 'unknown',
        last_check_time TIMESTAMP,
        failure_count INTEGER DEFAULT 0
    );
    INSERT INTO app_status (id, current_status, failure_count)
    VALUES (1, 'unknown', 0) ON CONFLICT (id) DO NOTHING;
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: postgres-pvc
  namespace: $K8S_NAMESPACE
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 5Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: postgres
  namespace: $K8S_NAMESPACE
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
          value: failuredb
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
          value: /var/lib/postgresql/data/pgdata
        volumeMounts:
        - name: storage
          mountPath: /var/lib/postgresql/data
        - name: init
          mountPath: /docker-entrypoint-initdb.d
      volumes:
      - name: storage
        persistentVolumeClaim:
          claimName: postgres-pvc
      - name: init
        configMap:
          name: postgres-init-script
---
apiVersion: v1
kind: Service
metadata:
  name: postgres-service
  namespace: $K8S_NAMESPACE
spec:
  selector:
    app: postgres
  ports:
  - port: 5432
EOF

# Wait for PostgreSQL
kubectl rollout status deployment/postgres -n $K8S_NAMESPACE
```

### Step 8: Deploy Health Checker

```bash
kubectl apply -f - <<EOF
apiVersion: v1
kind: ServiceAccount
metadata:
  name: health-checker-sa
  namespace: $K8S_NAMESPACE
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: health-checker-role
  namespace: $K8S_NAMESPACE
rules:
- apiGroups: [""]
  resources: ["pods", "pods/log"]
  verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: health-checker-rolebinding
  namespace: $K8S_NAMESPACE
subjects:
- kind: ServiceAccount
  name: health-checker-sa
roleRef:
  kind: Role
  name: health-checker-role
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: health-checker
  namespace: $K8S_NAMESPACE
spec:
  schedule: "*/5 * * * *"
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: health-checker-sa
          restartPolicy: OnFailure
          containers:
          - name: health-checker
            image: ${AR_PATH}/health-checker:latest
            env:
            - name: JAVA_APP_URL
              value: "$APP_ENDPOINT"
            - name: GEMINI_API_KEY
              valueFrom:
                secretKeyRef:
                  name: gemini-secret
                  key: gemini-api-key
            - name: DB_HOST
              value: postgres-service
            - name: DB_NAME
              value: failuredb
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
              value: $K8S_NAMESPACE
EOF
```

### Step 9: Deploy Dashboard

```bash
kubectl apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: dashboard
  namespace: $K8S_NAMESPACE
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
        ports:
        - containerPort: 3001
        env:
        - name: JAVA_APP_URL
          value: "$APP_ENDPOINT"
        - name: DB_HOST
          value: postgres-service
        - name: DB_NAME
          value: failuredb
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
---
apiVersion: v1
kind: Service
metadata:
  name: dashboard-service
  namespace: $K8S_NAMESPACE
spec:
  type: LoadBalancer
  selector:
    app: dashboard
  ports:
  - port: 80
    targetPort: 3001
EOF

# Wait for Dashboard
kubectl rollout status deployment/dashboard -n $K8S_NAMESPACE
```

---

## Post-Deployment

### Verify Deployment

```bash
# Check all pods are running
kubectl get pods -n gemini-monitor

# Check services
kubectl get services -n gemini-monitor

# Check CronJob
kubectl get cronjobs -n gemini-monitor
```

### Get Dashboard URL

```bash
kubectl get service dashboard-service -n gemini-monitor \
    -o jsonpath='{.status.loadBalancer.ingress[0].ip}'
```

### Trigger Health Check Manually

```bash
kubectl create job health-check-manual-$(date +%s) \
    --from=cronjob/health-checker \
    -n gemini-monitor
```

### View Logs

```bash
# Dashboard logs
kubectl logs -f deployment/dashboard -n gemini-monitor

# PostgreSQL logs
kubectl logs -f deployment/postgres -n gemini-monitor

# Latest health check job logs
kubectl logs job/$(kubectl get jobs -n gemini-monitor \
    --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{.items[-1].metadata.name}') \
    -n gemini-monitor
```

### Update Secrets

```bash
# Update Gemini API key
kubectl create secret generic gemini-secret \
    --namespace=gemini-monitor \
    --from-literal=gemini-api-key="NEW_API_KEY" \
    --dry-run=client -o yaml | kubectl apply -f -

# Restart deployments to pick up new secrets
kubectl rollout restart deployment/dashboard -n gemini-monitor
```

---

## Troubleshooting

### Dashboard Not Loading

1. **Check pod status:**
   ```bash
   kubectl get pods -n gemini-monitor
   kubectl describe pod -l app=dashboard -n gemini-monitor
   ```

2. **Check logs:**
   ```bash
   kubectl logs -l app=dashboard -n gemini-monitor
   ```

3. **Check service:**
   ```bash
   kubectl get service dashboard-service -n gemini-monitor -o wide
   ```

### Health Checker Not Running

1. **Check CronJob:**
   ```bash
   kubectl describe cronjob health-checker -n gemini-monitor
   ```

2. **Check recent jobs:**
   ```bash
   kubectl get jobs -n gemini-monitor
   ```

3. **Check job logs:**
   ```bash
   kubectl logs job/<job-name> -n gemini-monitor
   ```

### Database Connection Issues

1. **Check PostgreSQL pod:**
   ```bash
   kubectl get pods -l app=postgres -n gemini-monitor
   kubectl exec -it deployment/postgres -n gemini-monitor -- pg_isready
   ```

2. **Check tables exist:**
   ```bash
   kubectl exec -it deployment/postgres -n gemini-monitor -- \
       psql -U postgres -d failuredb -c '\dt'
   ```

### Image Pull Errors

1. **Verify images exist:**
   ```bash
   gcloud artifacts docker images list \
       ${AR_LOCATION}-docker.pkg.dev/${GCP_PROJECT}/${AR_REPO}
   ```

2. **Check GKE node permissions:**
   - Ensure nodes have `storage.objectViewer` scope
   - Or configure Workload Identity

---

## Cleanup

### Delete All Resources

```bash
# Delete namespace (removes all resources)
kubectl delete namespace gemini-monitor
```

### Delete Artifact Registry Images

```bash
# Delete dashboard image
gcloud artifacts docker images delete \
    ${AR_LOCATION}-docker.pkg.dev/${GCP_PROJECT}/${AR_REPO}/dashboard \
    --delete-tags --quiet

# Delete health-checker image
gcloud artifacts docker images delete \
    ${AR_LOCATION}-docker.pkg.dev/${GCP_PROJECT}/${AR_REPO}/health-checker \
    --delete-tags --quiet
```

### Delete Artifact Registry Repository

```bash
gcloud artifacts repositories delete ${AR_REPO} \
    --location=${AR_LOCATION} --quiet
```

---

## Configuration Reference

### Environment Variables

| Variable | Used By | Description |
|----------|---------|-------------|
| `JAVA_APP_URL` | Dashboard, Health Checker | Application endpoint to monitor |
| `GEMINI_API_KEY` | Dashboard, Health Checker | Gemini API key |
| `DB_HOST` | All | PostgreSQL host |
| `DB_NAME` | All | Database name |
| `DB_USER` | All | Database user |
| `DB_PASSWORD` | All | Database password |
| `NAMESPACE` | Health Checker | K8s namespace for log fetching |

### Resource Limits

| Service | Memory (Request/Limit) | CPU (Request/Limit) |
|---------|------------------------|---------------------|
| PostgreSQL | 256Mi / 512Mi | 250m / 500m |
| Dashboard | 256Mi / 512Mi | 250m / 500m |
| Health Checker | 128Mi / 256Mi | 100m / 250m |

### Secrets Reference

| Secret Name | Key | Description |
|-------------|-----|-------------|
| `gemini-secret` | `gemini-api-key` | Gemini API key |
| `db-credentials` | `db-user` | PostgreSQL username |
| `db-credentials` | `db-password` | PostgreSQL password |

---

## Security Notes

1. **Secrets** - All sensitive data stored as Kubernetes Secrets (base64 encoded, not encrypted at rest by default)
2. **RBAC** - Health checker has minimal permissions (read pods/logs only)
3. **Network** - PostgreSQL only accessible within cluster (ClusterIP)
4. **Images** - Stored in private Artifact Registry

### Production Recommendations

- Use Cloud SQL instead of containerized PostgreSQL
- Enable GKE Workload Identity for service accounts
- Configure Cloud Armor for Dashboard LoadBalancer
- Enable Secret Manager for sensitive data
- Set up monitoring with Cloud Monitoring
