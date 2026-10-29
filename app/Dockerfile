FROM python:3.13.18-slim-trixie
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
RUN useradd --create-home --uid 10001 app
USER app
EXPOSE 8000
ENV APP_VERSION=0.1.0
ENV PYTHONUNBUFFERED=1
COPY main.py .
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]