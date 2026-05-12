# Failure Monitoring POC - Gemini Edition

A proof-of-concept system for monitoring application failures with **Google Gemini-powered** log analysis, running on Kind (Kubernetes in Docker).

## Overview

This is a streamlined version of the failure monitoring system that uses **Google Gemini 2.5 Flash** for intelligent log analysis. This approach provides:

- **Cloud AI Integration** - Uses Google Gemini API for accurate analysis
- **Fast deployment** - No need to download large AI models locally
- **High accuracy** - Gemini 2.5 Flash provides excellent analysis
- **Simple architecture** - No local LLM or RAG dependencies
- **Lower resource usage** - Requires less RAM and CPU

## Architecture

```
┌─────────────────────────────────────────┐
│           Dashboard                     │
│  (React + Node.js - Port 30002)        │
│  ┌───────────┐ ┌──────────┐           │
│  │Monitoring │ │ AI Chat  │           │
│  └───────────┘ └──────────┘           │
└────┬──────────────────┬────────────────┘
     │                  │
     │                  └──────────┐
     │                             │
┌────▼────────┐              ┌────▼─────┐
│  Java App   │              │ Gemini   │
│(Spring Boot)│              │   API    │
└────┬────────┘              └──────────┘
     │
┌────▼────────┐
│ PostgreSQL  │
└────┬────────┘
     │
┌────▼────────┐
│   Health    │
│  Checker    │
│ (CronJob)   │
└─────────────┘
```

## Components

1. **Java Application** - Spring Boot app with controllable failure injection
2. **Health Checker** - Python-based CronJob that uses Gemini for log analysis
3. **Dashboard** - React-based web UI with Gemini-powered chat
4. **PostgreSQL** - Database for storing health check results
5. **Gemini API** - Google's Gemini 2.5 Flash for intelligent log analysis and chat

## Prerequisites

- Kind (Kubernetes in Docker) installed
- kubectl configured
- Docker installed
- **Gemini API Key** - Get one from https://makersuite.google.com/app/apikey
- At least 4GB RAM available

## Quick Start

### 1. Set Your Gemini API Key

```bash
export GEMINI_API_KEY='your-gemini-api-key-here'
```

**Important:** Keep your API key secure. Never commit it to version control.

### 2. Deploy the POC

```bash
./deploy.sh
```

This script will:
- Create a Kind cluster named `failure-monitor`
- Build all Docker images
- Load images into Kind cluster
- Create Kubernetes namespace: `openai-monitor`
- Deploy PostgreSQL, Java app, health checker, and dashboard
- Configure Gemini API key from environment variable

**Deployment time:** ~3-5 minutes

### 3. Access the Dashboard

After deployment completes, open in your browser:

```
http://localhost:30002
```

## Features

### Failure Types

The Java application supports 10 realistic failure scenarios:

1. **HTTP 409 Conflict** - Duplicate resource creation
2. **HTTP 404 Not Found** - Entity lookup failure
3. **BusinessException** - Task object not found
4. **JWT Expired** - Okta authentication failure
5. **Invalid UUID** - Type mismatch from legacy systems
6. **DB Constraint Violation** - Database unique constraint violations
7. **Malformed JSON Request** - JSON parsing failures
8. **Transaction Failure** - JPA validation errors
9. **Downstream Timeout** - Service integration timeouts
10. **Optimistic Lock** - Concurrent update conflicts

### Dashboard Features

#### Monitoring Tab
- **Real-time Status** - Current application health status
- **Failure Controls** - Trigger/clear failures with button clicks
- **AI-Analyzed Errors** - Concise summaries powered by Gemini
- **Health History** - Recent health check results
- **Auto-refresh** - Updates every 10 seconds

#### AI Chat Tab
- **Interactive Chat** - Talk with Gemini about errors
- **Context-Aware** - Automatically includes recent error logs
- **Expert Analysis** - DevOps-focused troubleshooting advice
- **Conversation History** - Maintains chat context

### Health Checker

- Runs every 5 minutes (configurable)
- Fetches application logs from Kubernetes
- Uses Gemini 2.5 Flash to analyze failures
- Stores results in PostgreSQL
- Format: `ISSUE: [description] | FIX: [suggestion]`

## Usage Examples

### Trigger a Failure

1. Open the dashboard at http://localhost:30002
2. Click "Trigger" button next to any failure type
3. Wait for the next health check (up to 5 minutes)
4. View the AI-analyzed error summary

### Manual Health Check

Run a health check immediately:

```bash
kubectl create job --from=cronjob/health-checker manual-check -n openai-monitor
```

View the job logs:

```bash
kubectl logs -l job-name=manual-check -n openai-monitor
```

### Chat with AI

1. Navigate to the **AI Chat** tab
2. Ask questions like:
   - "What's causing the current error?"
   - "How do I fix the JWT authentication failure?"
   - "What are best practices for handling timeouts?"
3. The AI will provide expert DevOps advice

### View Logs

**Dashboard:**
```bash
kubectl logs -f deployment/dashboard -n openai-monitor
```

**Java App:**
```bash
kubectl logs -f deployment/failure-app -n openai-monitor
```

**Health Checker:**
```bash
kubectl get jobs -n openai-monitor
kubectl logs job/manual-check -n openai-monitor
```

## API Endpoints

### Dashboard Backend (Port 3001)

#### Monitoring
- `GET /api/status` - Get current app status
- `GET /api/health-checks` - Get health check history
- `GET /api/health-checks/latest` - Get latest health check
- `POST /api/trigger-failure/:type` - Trigger failure
- `POST /api/clear-failure/:type` - Clear failure
- `POST /api/clear-all-failures` - Clear all failures

#### AI Chat
- `POST /api/chat` - Chat with Gemini
  ```json
  {
    "message": "What's causing the error?",
    "history": [{"role": "user", "content": "..."}]
  }
  ```

- `POST /api/analyze-logs` - Analyze specific logs
  ```json
  {
    "logs": "Error logs here..."
  }
  ```

### Java Application (Port 8080)

- `GET /api/health` - Health check endpoint
- `POST /api/failure/trigger/{type}` - Trigger a failure
- `POST /api/failure/clear/{type}` - Clear a failure
- `POST /api/failure/clear-all` - Clear all failures
- `GET /api/failure/status` - Get current failure states

## Configuration

### Change Health Check Frequency

Edit `k8s-manifests/06-health-checker.yaml`:

```yaml
spec:
  schedule: "*/5 * * * *"  # Change to desired cron expression
```

Apply changes:

```bash
kubectl apply -f k8s-manifests/06-health-checker.yaml
```

### Update Gemini API Key

```bash
kubectl create secret generic gemini-secret \
  --from-literal=gemini-api-key="your-new-key" \
  --namespace=openai-monitor \
  --dry-run=client -o yaml | kubectl apply -f -

# Restart pods to pick up new key
kubectl rollout restart deployment/dashboard -n openai-monitor
```

### Change Gemini Model

Edit `dashboard/backend/server.js` and `health-checker/health_checker.py`:

```javascript
// In server.js - change the API URL
const GEMINI_API_URL = 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent';
```

Rebuild and redeploy:

```bash
./deploy.sh
```

## Troubleshooting

### Gemini API Key Not Working

Check if the key is set correctly:

```bash
kubectl get secret gemini-secret -n openai-monitor -o jsonpath='{.data.gemini-api-key}' | base64 -d
```

View dashboard logs for API errors:

```bash
kubectl logs -f deployment/dashboard -n openai-monitor
```

### Dashboard Not Accessible

The dashboard is available at http://localhost:30002 via Kind's port mapping.

If not working, check the service:

```bash
kubectl get svc dashboard-service -n openai-monitor
```

### Health Checker Failing

Check CronJob status:

```bash
kubectl get cronjobs -n openai-monitor
kubectl get jobs -n openai-monitor
```

View job logs:

```bash
kubectl logs -l job-name=<job-name> -n openai-monitor
```

### Pods Not Starting

Check pod status:

```bash
kubectl get pods -n openai-monitor
```

View pod details:

```bash
kubectl describe pod <pod-name> -n openai-monitor
```

## Cost Considerations

### Gemini API Pricing

**Gemini 2.5 Flash** offers generous free tier limits. For this POC:
- Health check (every 5 minutes): ~500 tokens per check
- Chat message: ~300-1000 tokens per message
- **Estimated cost:** Free for moderate usage within free tier

**Tips:**
- Adjust health check frequency if needed
- Use shorter log excerpts
- Monitor usage at https://ai.dev/rate-limit

## Cleanup

To remove all resources:

```bash
./cleanup.sh
```

Or delete the Kind cluster entirely:

```bash
kind delete cluster --name failure-monitor
```

## Project Structure

```
gemini-implementation/
├── dashboard/
│   ├── backend/
│   │   ├── server.js          # Gemini-powered backend
│   │   └── package.json
│   ├── frontend/              # React application
│   └── Dockerfile
├── health-checker/
│   ├── health_checker.py      # Gemini-powered health checker
│   ├── requirements.txt
│   └── Dockerfile
├── java-app/                  # Spring Boot application
├── k8s-manifests/             # Kubernetes YAML files
│   ├── 00-namespace.yaml
│   ├── 01-secrets.yaml        # Gemini API key
│   ├── 02-postgres.yaml
│   ├── 03-app-secrets.yaml
│   ├── 04-app-config.yaml
│   ├── 05-java-app.yaml
│   ├── 06-health-checker.yaml
│   └── 07-dashboard.yaml
├── deploy.sh                  # Deployment script (Kind)
├── cleanup.sh                 # Cleanup script
├── .env.example               # Environment variable template
└── README.md
```

## Security Notes

This is a POC for local development. For production:

- **Store API keys securely** - Use sealed secrets or external secret managers
- Use Secrets for database credentials
- Enable authentication on all services
- Use HTTPS/TLS
- Implement proper RBAC
- Use network policies
- Scan images for vulnerabilities
- Monitor API usage and set limits

## License

This is a proof-of-concept project for demonstration purposes.

## Support

For issues or questions:
- Check Kubernetes pod logs
- Verify Gemini API key is set correctly
- Ensure Kind cluster is running
- Check Gemini API status and quotas
