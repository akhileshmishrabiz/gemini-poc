const express = require('express');
const cors = require('cors');
const path = require('path');
const { Pool } = require('pg');
const axios = require('axios');

const app = express();
const PORT = process.env.PORT || 3001;

// Gemini Configuration
const GEMINI_API_KEY = process.env.GEMINI_API_KEY;
const GEMINI_API_URL = 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent';

if (!GEMINI_API_KEY) {
  console.warn('WARNING: GEMINI_API_KEY not set. Chat functionality will not work.');
}

// Database configuration
const pool = new Pool({
  host: process.env.DB_HOST || 'localhost',
  database: process.env.DB_NAME || 'failuredb',
  user: process.env.DB_USER || 'postgres',
  password: process.env.DB_PASSWORD || 'postgres',
  port: 5432,
});

// Java app URL
const JAVA_APP_URL = process.env.JAVA_APP_URL || 'http://localhost:8080';

// Middleware
app.use(cors());
app.use(express.json());
app.use(express.static(path.join(__dirname, 'public')));

// Health endpoint
app.get('/api/health', (req, res) => {
  res.json({ status: 'ok', timestamp: new Date() });
});

// Get current application status
app.get('/api/status', async (req, res) => {
  try {
    const result = await pool.query(
      'SELECT * FROM app_status WHERE id = 1'
    );

    if (result.rows.length === 0) {
      return res.json({
        current_status: 'unknown',
        last_check_time: null,
        failure_count: 0
      });
    }

    res.json(result.rows[0]);
  } catch (error) {
    console.error('Error fetching status:', error);
    res.status(500).json({ error: 'Failed to fetch status' });
  }
});

// Get health check history
app.get('/api/health-checks', async (req, res) => {
  try {
    const limit = parseInt(req.query.limit) || 20;
    const result = await pool.query(
      'SELECT * FROM health_checks ORDER BY timestamp DESC LIMIT $1',
      [limit]
    );

    res.json(result.rows);
  } catch (error) {
    console.error('Error fetching health checks:', error);
    res.status(500).json({ error: 'Failed to fetch health checks' });
  }
});

// Get latest health check
app.get('/api/health-checks/latest', async (req, res) => {
  try {
    const result = await pool.query(
      'SELECT * FROM health_checks ORDER BY timestamp DESC LIMIT 1'
    );

    if (result.rows.length === 0) {
      return res.json(null);
    }

    res.json(result.rows[0]);
  } catch (error) {
    console.error('Error fetching latest health check:', error);
    res.status(500).json({ error: 'Failed to fetch latest health check' });
  }
});

// Trigger failure on Java app
app.post('/api/trigger-failure/:type', async (req, res) => {
  const { type } = req.params;

  try {
    const response = await axios.post(
      `${JAVA_APP_URL}/api/failure/trigger/${type}`
    );

    res.json(response.data);
  } catch (error) {
    console.error('Error triggering failure:', error.message);
    res.status(500).json({
      error: 'Failed to trigger failure',
      details: error.message
    });
  }
});

// Clear failure on Java app
app.post('/api/clear-failure/:type', async (req, res) => {
  const { type } = req.params;

  try {
    const response = await axios.post(
      `${JAVA_APP_URL}/api/failure/clear/${type}`
    );

    res.json(response.data);
  } catch (error) {
    console.error('Error clearing failure:', error.message);
    res.status(500).json({
      error: 'Failed to clear failure',
      details: error.message
    });
  }
});

// Clear all failures
app.post('/api/clear-all-failures', async (req, res) => {
  try {
    const response = await axios.post(
      `${JAVA_APP_URL}/api/failure/clear-all`
    );

    res.json(response.data);
  } catch (error) {
    console.error('Error clearing all failures:', error.message);
    res.status(500).json({
      error: 'Failed to clear all failures',
      details: error.message
    });
  }
});

// Get failure status from Java app
app.get('/api/failure-status', async (req, res) => {
  try {
    const response = await axios.get(
      `${JAVA_APP_URL}/api/failure/status`
    );

    res.json(response.data);
  } catch (error) {
    console.error('Error fetching failure status:', error.message);
    res.status(500).json({
      error: 'Failed to fetch failure status',
      details: error.message
    });
  }
});

// Get application logs from database
app.get('/api/logs', async (req, res) => {
  try {
    const limit = parseInt(req.query.limit) || 50;
    const result = await pool.query(
      'SELECT * FROM health_checks WHERE status = $1 ORDER BY timestamp DESC LIMIT $2',
      ['unhealthy', limit]
    );

    // Combine error logs
    const logs = result.rows.map(row => ({
      timestamp: row.timestamp,
      logs: row.raw_logs || row.error_summary || 'No logs available'
    }));

    res.json(logs);
  } catch (error) {
    console.error('Error fetching logs:', error);
    res.status(500).json({ error: 'Failed to fetch logs' });
  }
});

// Chat with Gemini - Analyze logs and provide recommendations
app.post('/api/chat', async (req, res) => {
  const { message } = req.body;

  if (!message) {
    return res.status(400).json({ error: 'Message is required' });
  }

  if (!GEMINI_API_KEY) {
    return res.status(500).json({
      error: 'Gemini API key not configured',
      details: 'Please set GEMINI_API_KEY environment variable'
    });
  }

  try {
    // Get recent error logs from database
    const logsResult = await pool.query(
      'SELECT * FROM health_checks WHERE status = $1 ORDER BY timestamp DESC LIMIT 5',
      ['unhealthy']
    );

    let context = '';
    if (logsResult.rows.length > 0) {
      context = 'Recent application error logs:\n\n';
      logsResult.rows.forEach((row, index) => {
        context += `Error ${index + 1} (${row.timestamp}):\n`;
        context += `${row.raw_logs || row.error_summary}\n\n`;
      });
    }

    // Build system instruction with context
    const systemInstruction = `You are an expert DevOps engineer helping troubleshoot a Spring Boot application on Kubernetes.

When analyzing errors, always provide:
1. **Root Cause** - What specifically went wrong (be precise, not generic)
2. **Possible Causes** - List 2-3 likely reasons this happened
3. **How to Fix** - Specific actionable steps to resolve
4. **Prevention** - How to avoid this in the future

Available failure types in this system:
- HTTP 409 Conflict (duplicate resources)
- HTTP 404 Not Found (missing entities)
- BusinessException (task not found)
- JWT Expired (auth failure)
- Invalid UUID (type mismatch)
- DB Constraint Violation
- Malformed JSON Request
- Transaction Failure
- Downstream Timeout
- Optimistic Lock (concurrent updates)

Be specific and actionable. Don't just describe the error - explain WHY it happened and HOW to fix it.
Use bullet points and keep responses focused.

${context ? 'Current application errors:\n' + context : ''}`;

    console.log('Calling Gemini API...');

    const response = await axios.post(
      `${GEMINI_API_URL}?key=${GEMINI_API_KEY}`,
      {
        contents: [
          {
            role: 'user',
            parts: [{ text: message }]
          }
        ],
        systemInstruction: {
          parts: [{ text: systemInstruction }]
        },
        generationConfig: {
          temperature: 0.7,
          maxOutputTokens: 1000
        }
      },
      {
        headers: {
          'Content-Type': 'application/json'
        },
        timeout: 30000
      }
    );

    const aiResponse = response.data.candidates[0].content.parts[0].text;

    res.json({
      response: aiResponse,
      model: 'gemini-2.5-flash',
      context_used: logsResult.rows.length > 0
    });

  } catch (error) {
    console.error('Error calling Gemini:', error.message);
    if (error.response) {
      console.error('Gemini API Error:', error.response.data);
    }
    res.status(500).json({
      error: 'Failed to get AI response',
      details: error.message
    });
  }
});

// Analyze specific logs with Gemini
app.post('/api/analyze-logs', async (req, res) => {
  const { logs } = req.body;

  if (!logs) {
    return res.status(400).json({ error: 'Logs are required' });
  }

  if (!GEMINI_API_KEY) {
    return res.status(500).json({
      error: 'Gemini API key not configured',
      details: 'Please set GEMINI_API_KEY environment variable'
    });
  }

  try {
    const prompt = `Analyze these application logs and provide:
1. Root cause identification
2. Failure type (which of the 10 failure modes)
3. Immediate fix steps
4. Prevention recommendations

Logs:
${logs}`;

    const response = await axios.post(
      `${GEMINI_API_URL}?key=${GEMINI_API_KEY}`,
      {
        contents: [
          {
            role: 'user',
            parts: [{ text: prompt }]
          }
        ],
        systemInstruction: {
          parts: [{ text: 'You are an expert at analyzing Spring Boot application logs. Provide clear, actionable diagnostics.' }]
        },
        generationConfig: {
          temperature: 0.5,
          maxOutputTokens: 1500
        }
      },
      {
        headers: {
          'Content-Type': 'application/json'
        },
        timeout: 30000
      }
    );

    const analysis = response.data.candidates[0].content.parts[0].text;

    res.json({
      analysis: analysis,
      model: 'gemini-2.5-flash'
    });

  } catch (error) {
    console.error('Error analyzing logs:', error.message);
    res.status(500).json({
      error: 'Failed to analyze logs',
      details: error.message
    });
  }
});

// Serve React app for all other routes
app.get('*', (req, res) => {
  res.sendFile(path.join(__dirname, 'public', 'index.html'));
});

// Start server
app.listen(PORT, () => {
  console.log(`Dashboard backend running on port ${PORT}`);
  console.log(`Gemini integration: ${GEMINI_API_KEY ? 'ENABLED' : 'DISABLED (set GEMINI_API_KEY)'}`);
});
