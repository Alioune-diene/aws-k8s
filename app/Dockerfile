FROM python:3.13.18-slim-trixie
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
RUN useradd --create-home --uid 10001 app
USER app
EXPOSE 8000
# Version baked in at build time (make image passes --build-arg APP_VERSION=<Chart appVersion>),
# so the image always reports the tag it was pushed under. "dev" = built by hand.
ARG APP_VERSION=dev
ENV APP_VERSION=${APP_VERSION}
ENV PYTHONUNBUFFERED=1
COPY main.py .
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]