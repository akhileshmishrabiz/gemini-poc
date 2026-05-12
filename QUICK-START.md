# Quick Start Guide

## Prerequisites
- Kind (Kubernetes in Docker) installed
- Docker installed and running
- Gemini API key

## 30-Second Setup

```bash
# 1. Set API key
export GEMINI_API_KEY='your-gemini-api-key-here'

# 2. Deploy everything (creates Kind cluster automatically)
./deploy.sh

# 3. Access dashboard
open http://localhost:30002
```

## What Gets Deployed

- PostgreSQL database
- Java Spring Boot app (with failure injection)
- Gemini-powered health checker
- React dashboard with AI chat
- All in namespace: `openai-monitor`

## Test It

1. **Trigger a failure** - Click "Trigger" on any failure type in the dashboard
2. **Run health check** - `kubectl create job --from=cronjob/health-checker manual-check -n openai-monitor`
3. **View AI analysis** - Check dashboard for Gemini-generated summary
4. **Chat with AI** - Go to AI Chat tab and ask questions

## View Logs

```bash
# Dashboard
kubectl logs -f deployment/dashboard -n openai-monitor

# Java app
kubectl logs -f deployment/failure-app -n openai-monitor

# Health checker
kubectl get jobs -n openai-monitor
kubectl logs job/<job-name> -n openai-monitor
```

## Cleanup

```bash
# Delete namespace only
./cleanup.sh

# Or delete entire Kind cluster
kind delete cluster --name failure-monitor
```

## Troubleshooting

**Problem:** Can't access dashboard
**Solution:** Check http://localhost:30002 - Kind maps port automatically

**Problem:** Gemini API errors
**Solution:** Check API key with `kubectl get secret gemini-secret -n openai-monitor -o jsonpath='{.data.gemini-api-key}' | base64 -d`

**Problem:** Pods not starting
**Solution:** `kubectl get pods -n openai-monitor` and `kubectl describe pod <name> -n openai-monitor`

**Problem:** Rate limit errors (429)
**Solution:** Wait a minute and try again, or check quotas at https://ai.dev/rate-limit

## Next Steps

- Try different failure types
- Chat with AI about errors
- Customize health check frequency
- Explore the code

For detailed documentation, see [README.md](./README.md)
