# syntax=docker/dockerfile:1
# Dockerfile — DotForge containerised deployment
#
# Two-stage build:
#   1. builder — installs gems with full toolchain
#   2. runtime — minimal image, no build tools
#
# Build:
#   docker build -t dotforge .
#
# Run:
#   docker run -d \
#     -p 4567:4567 \
#     -v ~/.dotfiles:/home/dotforge/dotfiles \
#     -v dotforge-data:/home/dotforge/.dotforge \
#     dotforge
#
# The dotforge data dir (~/.dotforge) holds:
#   dotforge.db   — SQLite database
#   dotforge.yml  — configuration
#   dotforge.pid  — daemon PID (not needed in containers)
#   dotforge.log  — daemon log

ARG RUBY_VERSION=3.3
ARG DEBIAN_VERSION=bookworm

# ── Stage 1: Builder ─────────────────────────────────────────────────────────
FROM ruby:${RUBY_VERSION}-slim-${DEBIAN_VERSION} AS builder

RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      build-essential \
      git \
      libsqlite3-dev \
      pkg-config && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /build

# Copy Gemfiles first for layer caching
COPY Gemfile Gemfile.lock* ./
COPY dotforge/Gemfile dotforge/Gemfile.lock* ./dotforge/

# Install all gems to /usr/local/bundle
RUN bundle config set --local without 'development test' && \
    bundle config set --local deployment true && \
    bundle install --jobs $(nproc) && \
    bundle clean --force

# Copy rest of app
COPY . .

# ── Stage 2: Runtime ─────────────────────────────────────────────────────────
FROM ruby:${RUBY_VERSION}-slim-${DEBIAN_VERSION} AS runtime

# Runtime-only deps
RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      git \
      libsqlite3-0 \
      curl \
      tini && \
    rm -rf /var/lib/apt/lists/*

# Non-root user
RUN groupadd --gid 1001 dotforge && \
    useradd  --uid 1001 --gid dotforge --shell /bin/bash \
             --create-home dotforge

WORKDIR /app

# Copy gems from builder
COPY --from=builder /usr/local/bundle /usr/local/bundle

# Copy application
COPY --from=builder --chown=dotforge:dotforge /build .

# Ensure CLI is executable
RUN chmod +x /app/dotforge/bin/dotforge /app/bin/runner.rb 2>/dev/null || true

# Create data volume mount point
RUN mkdir -p /home/dotforge/.dotforge /home/dotforge/dotfiles && \
    chown -R dotforge:dotforge /home/dotforge

USER dotforge

# ── Environment ───────────────────────────────────────────────────────────────
ENV DOTFORGE_PORT=4567 \
    DOTFORGE_HOST=0.0.0.0 \
    DOTFORGE_DB=/home/dotforge/.dotforge/dotforge.db \
    DOTFORGE_CONFIG=/home/dotforge/.dotforge/dotforge.yml \
    RUBY_YJIT_ENABLE=1 \
    MALLOC_ARENA_MAX=2

EXPOSE 4567

# Volumes for persistent data and dotfiles
VOLUME ["/home/dotforge/.dotforge", "/home/dotforge/dotfiles"]

# tini as init — handles signals cleanly, reaps zombies
ENTRYPOINT ["/usr/bin/tini", "--"]

# Run directly in foreground (no daemon fork in containers)
CMD ["bundle", "exec", "ruby", "/app/dotforge/dotforge.rb"]

# ── Health check ─────────────────────────────────────────────────────────────
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD curl -sf http://localhost:4567/api/health || exit 1
