#!/bin/bash

echo "Cleaning up Gemini-powered Failure Monitoring POC..."
echo ""

# Delete namespace (this will delete all resources in it)
kubectl delete namespace openai-monitor

echo ""
echo "Cleanup complete!"
echo ""
echo "Note: The Kind cluster 'failure-monitor' is still running."
echo "To delete the entire cluster, run:"
echo "  kind delete cluster --name failure-monitor"
echo ""
echo "To remove Docker images, run:"
echo "  docker rmi failure-app:latest dashboard-gemini:latest health-checker:latest"
echo ""
