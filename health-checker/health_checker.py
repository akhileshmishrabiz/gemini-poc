import os
import sys
import json
import requests
import psycopg2
from datetime import datetime
from kubernetes import client, config

# Configuration from environment variables
JAVA_APP_URL = os.getenv('JAVA_APP_URL', 'http://failure-app-service:8080')
GEMINI_API_KEY = os.getenv('GEMINI_API_KEY')
GEMINI_API_URL = 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent'
DB_HOST = os.getenv('DB_HOST', 'postgres-service')
DB_NAME = os.getenv('DB_NAME', 'failuredb')
DB_USER = os.getenv('DB_USER', 'postgres')
DB_PASSWORD = os.getenv('DB_PASSWORD', 'postgres')
NAMESPACE = os.getenv('NAMESPACE', 'default')

def get_db_connection():
    """Create database connection"""
    try:
        conn = psycopg2.connect(
            host=DB_HOST,
            database=DB_NAME,
            user=DB_USER,
            password=DB_PASSWORD
        )
        return conn
    except Exception as e:
        print(f"Database connection error: {e}")
        return None

def check_app_health():
    """Check the health of the Java application"""
    try:
        response = requests.get(f"{JAVA_APP_URL}/api/health", timeout=10)
        return {
            'status': 'healthy' if response.status_code == 200 else 'unhealthy',
            'status_code': response.status_code,
            'response': response.json() if response.headers.get('content-type') == 'application/json' else response.text
        }
    except requests.exceptions.Timeout:
        return {
            'status': 'unhealthy',
            'status_code': 0,
            'error': 'Request timeout - application not responding'
        }
    except requests.exceptions.ConnectionError:
        return {
            'status': 'unhealthy',
            'status_code': 0,
            'error': 'Connection error - cannot reach application'
        }
    except Exception as e:
        return {
            'status': 'unhealthy',
            'status_code': 0,
            'error': f'Unexpected error: {str(e)}'
        }

def get_app_logs():
    """Fetch logs from the Java application pod"""
    try:
        config.load_incluster_config()
        v1 = client.CoreV1Api()

        # Find the pod with label app=failure-app
        pods = v1.list_namespaced_pod(
            namespace=NAMESPACE,
            label_selector='app=failure-app'
        )

        if not pods.items:
            return "No pods found with label app=failure-app"

        pod_name = pods.items[0].metadata.name

        # Get logs (last 80 lines)
        logs = v1.read_namespaced_pod_log(
            name=pod_name,
            namespace=NAMESPACE,
            tail_lines=80
        )

        return logs
    except Exception as e:
        return f"Error fetching logs: {str(e)}"

def analyze_with_gemini(logs, error_info):
    """Use Gemini to analyze logs and provide diagnosis with fix suggestion"""
    if not GEMINI_API_KEY:
        return "Gemini API key not configured"

    try:
        # Build system instruction
        systemInstruction = """You are an expert DevOps engineer analyzing Spring Boot application failures.

Analyze the logs and provide a response in this EXACT format (4-6 lines with good detail):

**[ERROR_TYPE]** - [Clear description of what went wrong and its impact]
Possible causes:
• [First likely cause with brief explanation]
• [Second likely cause with brief explanation]
• [Third likely cause if applicable]
Fix: [Specific actionable steps to resolve the issue, include commands or config changes if relevant]

Example response:
**JWT Authentication Failure** - The request was denied due to missing or invalid authentication credentials. The provided JWT token could not be validated by the authentication service, blocking access to protected resources.
Possible causes:
• Expired JWT token - The token's expiration time has passed and needs renewal
• Invalid signature - The token was signed with a different secret key than expected
• Clock skew between services - Time difference between auth server and application exceeds allowed tolerance
Fix: Refresh the authentication token by re-authenticating with the identity provider, or verify the JWT secret configuration matches across all services. Check system clocks are synchronized using NTP.

Be specific about the root cause based on the actual log content. Don't be generic."""

        # Build user prompt - include both error response and actual error from logs
        error_response = error_info.get('response', error_info.get('error', 'Unknown'))
        if isinstance(error_response, dict):
            error_response = json.dumps(error_response)

        # Extract only ERROR lines from logs to focus on actual errors
        log_lines = logs.split('\n')
        error_lines = [line for line in log_lines if 'ERROR' in line or 'Exception' in line or 'stackTrace' in line]
        filtered_logs = '\n'.join(error_lines[-30:]) if error_lines else logs[-2000:]

        user_prompt = f"""Analyze this application error:

HTTP Status Code: {error_info.get('status_code', 'N/A')}
Error Response: {error_response}

Application Error Logs:
{filtered_logs}

Based on the status code, error response, and stack traces in the logs, identify the specific error type and provide possible causes with a fix."""

        # Call Gemini API
        response = requests.post(
            f"{GEMINI_API_URL}?key={GEMINI_API_KEY}",
            headers={
                'Content-Type': 'application/json'
            },
            json={
                'contents': [
                    {
                        'role': 'user',
                        'parts': [{'text': user_prompt}]
                    }
                ],
                'systemInstruction': {
                    'parts': [{'text': systemInstruction}]
                },
                'generationConfig': {
                    'temperature': 0.5,
                    'maxOutputTokens': 500
                }
            },
            timeout=30
        )

        if response.status_code == 200:
            result = response.json()
            return result['candidates'][0]['content']['parts'][0]['text'].strip()
        else:
            return f"Gemini API error (status: {response.status_code}): {response.text}"
    except Exception as e:
        return f"AI analysis error: {str(e)}"

def save_to_database(status, error_summary, raw_logs):
    """Save health check results to database"""
    conn = get_db_connection()
    if not conn:
        print("Cannot save to database - connection failed")
        return False

    try:
        cursor = conn.cursor()

        # Insert health check record
        cursor.execute(
            """
            INSERT INTO health_checks (timestamp, status, error_summary, raw_logs)
            VALUES (%s, %s, %s, %s)
            """,
            (datetime.now(), status, error_summary, raw_logs)
        )

        # Update app status
        cursor.execute(
            """
            INSERT INTO app_status (id, current_status, last_check_time, failure_count)
            VALUES (1, %s, %s,
                    CASE WHEN %s = 'unhealthy' THEN 1 ELSE 0 END)
            ON CONFLICT (id) DO UPDATE SET
                current_status = EXCLUDED.current_status,
                last_check_time = EXCLUDED.last_check_time,
                failure_count = CASE
                    WHEN EXCLUDED.current_status = 'unhealthy'
                    THEN app_status.failure_count + 1
                    ELSE app_status.failure_count
                END
            """,
            (status, datetime.now(), status)
        )

        conn.commit()
        cursor.close()
        conn.close()
        return True
    except Exception as e:
        print(f"Database save error: {e}")
        if conn:
            conn.close()
        return False

def main():
    """Main health check workflow"""
    print(f"[{datetime.now()}] Starting health check...")

    # Check application health
    health_result = check_app_health()
    print(f"Health check result: {health_result['status']}")

    error_summary = None
    raw_logs = None

    if health_result['status'] == 'unhealthy':
        print("Application is unhealthy, fetching logs...")

        # Get application logs
        raw_logs = get_app_logs()
        print(f"Fetched {len(raw_logs)} characters of logs")

        # Analyze with Gemini
        print("Analyzing with Gemini...")
        error_summary = analyze_with_gemini(raw_logs, health_result)
        print(f"Gemini Analysis: {error_summary}")
    else:
        error_summary = "Application is healthy"
        raw_logs = "No errors"

    # Save to database
    print("Saving to database...")
    if save_to_database(health_result['status'], error_summary, raw_logs):
        print("Successfully saved to database")
    else:
        print("Failed to save to database")

    print(f"[{datetime.now()}] Health check completed\n")

if __name__ == "__main__":
    main()
