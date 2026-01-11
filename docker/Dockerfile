# TLS Supervisor Docker Image
# Provides a consistent environment for running the supervisor

FROM ubuntu:22.04

LABEL maintainer="TLS Supervisor"
LABEL description="WordPress Supervision and Backup Tool"
LABEL version="1.0"

# Prevent interactive prompts during installation
ENV DEBIAN_FRONTEND=noninteractive

# Install required packages
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    openssh-client \
    rsync \
    curl \
    jq \
    bc \
    gzip \
    tar \
    python3 \
    python3-pip \
    ansible \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Create app directory
WORKDIR /app

# Copy application files
COPY scripts/ /app/scripts/
COPY config/ /app/config/
COPY ansible/ /app/ansible/
COPY tls-supervisor.sh /app/

# Make scripts executable
RUN chmod +x /app/tls-supervisor.sh \
    && chmod +x /app/scripts/*.sh \
    && chmod +x /app/scripts/lib/*.sh 2>/dev/null || true

# Create directories for runtime data
RUN mkdir -p /app/backups /app/logs /root/.ssh

# Set up SSH config for known hosts
RUN echo "StrictHostKeyChecking accept-new" >> /etc/ssh/ssh_config

# Environment variables
ENV CONFIG_FILE=/app/config/supervisor.conf
ENV LOG_FILE=/app/logs/supervisor.log

# Create volume mount points
VOLUME ["/app/backups", "/app/config", "/root/.ssh"]

# Default command
ENTRYPOINT ["/app/tls-supervisor.sh"]
CMD ["help"]
