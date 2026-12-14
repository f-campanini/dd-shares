FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app.py .
EXPOSE 8080
# ddtrace-run auto-instruments Flask, requests, logging, etc.
CMD ["ddtrace-run", "gunicorn", "-b", "0.0.0.0:8080", "-w", "2", "app:app"]
