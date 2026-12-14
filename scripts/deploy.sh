#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# App — First-Time Production Deploy Script
# ─────────────────────────────────────────────────────────────────────────────
#
# Run this ONCE on the server to set up the entire stack from scratch.
# For subsequent app updates, use: ./scripts/update-app-in-server.sh
#
# Prerequisites on the server:
#   - Docker Engine + Docker Compose plugin  (apt install docker.io docker-compose-plugin)
#   - Git repository cloned to this directory
#   - .env.prod filled in  (cp .env.prod.example .env.prod && nano .env.prod)
#   - Cloudflare named tunnel "safa-muda" created and .cloudflared/config.yml
#     filled with its UUID (see /home/filgusto/.opencode/plan)
#   - DNS: www.safamuda.com.br and s3.safamuda.com.br as CNAMEs to
#     <tunnel-id>.cfargotunnel.com (nameservers moved to Cloudflare)
#
# NOTE: no ports 80/443 are opened on the host — the Cloudflare tunnel is an
# outbound connection.
#
# Usage (from repo root on the server):
#   ./scripts/deploy.sh [--branch main]
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

# ── Config ────────────────────────────────────────────────────────────────────
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BRANCH="${BRANCH:-main}"
COMPOSE_APP="$REPO_DIR/docker-compose.prod.yml"
ENV_FILE="$REPO_DIR/.env.prod"

# ── Helpers ───────────────────────────────────────────────────────────────────
log()  { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
fail() { log "ERROR: $*"; exit 1; }
step() { echo; echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"; log "▶ $*"; }

# Read a single variable from .env.prod (safe — no eval)
get_env() { grep "^${1}=" "$ENV_FILE" | head -1 | cut -d= -f2-; }

# ── Parse args ────────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case $1 in
        --branch) BRANCH="$2"; shift 2 ;;
        *) fail "Unknown argument: $1" ;;
    esac
done

# ── Pre-flight checks ─────────────────────────────────────────────────────────
step "Pre-flight checks"
cd "$REPO_DIR"

command -v docker &>/dev/null      || fail "Docker is not installed. Run: apt install docker.io docker-compose-plugin"
docker compose version &>/dev/null || fail "Docker Compose plugin is not installed. Run: apt install docker-compose-plugin"
[[ -f "$ENV_FILE" ]]               || fail ".env.prod not found. Run: cp .env.prod.example .env.prod  then fill in all values."
[[ -f "$COMPOSE_APP" ]]            || fail "$COMPOSE_APP not found."
[[ -f "$REPO_DIR/.cloudflared/config.yml" ]] || fail ".cloudflared/config.yml not found. Create the tunnel and fill in its UUID."

# Validate required vars exist and have no placeholder values
for var in NEXT_PUBLIC_SERVER_URL AUTH_SECRET POSTGRES_PASSWORD S3_PUBLIC_DOMAIN \
           GARAGE_RPC_SECRET GARAGE_ADMIN_TOKEN GARAGE_APP_KEY_ID GARAGE_APP_SECRET_KEY \
           SMTP_HOST SMTP_FROM CONTATO_EMAIL TURNSTILE_SITE_KEY TURNSTILE_SECRET_KEY; do
    val="$(get_env "$var")"
    [[ -n "$val" ]]               || fail "$var is not set in .env.prod"
    [[ "$val" != *"CHANGE_ME"* ]] || fail "$var still has a placeholder value — set a real value in .env.prod"
done

log "All pre-flight checks passed."

# ── Load env vars into shell ──────────────────────────────────────────────────
# Docker Compose reads variable substitution (${VAR}) from the shell environment.
# Sourcing here is more reliable than --env-file across all Docker Compose versions.
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

log "Target domain: https://www.safamuda.com.br"

# ── Step 1: Pull latest code ──────────────────────────────────────────────────
step "Pulling latest code from origin/$BRANCH"
git fetch origin
git checkout "$BRANCH"
git pull origin "$BRANCH"
log "Now at commit: $(git rev-parse --short HEAD) — $(git log -1 --pretty=%s)"

# ── Step 2: Cloudflare tunnel ────────────────────────────────────────────────
# The tunnel is registered in the Cloudflare dashboard and its UUID lives in
# .cloudflared/config.yml (checked in pre-flight). cloudflared connects on its
# own once the compose project starts; www.safamuda.com.br and s3.safamuda.com.br
# are routed through it. No ports 80/443 are opened on the host.
log "Cloudflare tunnel: www.safamuda.com.br -> nginx:80 -> web:3000; s3.safamuda.com.br -> garage:3900."

# ── Step 2: Build application images ─────────────────────────────────────────
step "Building application images (migrator + runner)"
docker compose -f "$COMPOSE_APP" build --pull migrate web
log "Images built successfully."

# ── Step 3: Start infrastructure services ────────────────────────────────────
step "Starting PostgreSQL and Garage"
docker compose -f "$COMPOSE_APP" up -d postgres garage

log "Waiting for PostgreSQL to be healthy …"
ELAPSED=0
until docker compose -f "$COMPOSE_APP" exec -T postgres \
        pg_isready -h 127.0.0.1 -U safa_muda -d safa_muda &>/dev/null; do
    if [[ $ELAPSED -ge 60 ]]; then
        fail "PostgreSQL did not become healthy within 60s. Check: docker compose -f docker-compose.prod.yml logs postgres"
    fi
    sleep 3; ELAPSED=$((ELAPSED + 3))
done
log "PostgreSQL is healthy."

# ── Step 4: Run database migrations ──────────────────────────────────────────
step "Running database migrations"
# --rm removes the container after exit.
# Non-zero exit here aborts the script (set -e) — web service is NOT started.
docker compose -f "$COMPOSE_APP" run --rm migrate
log "Migrations complete."

# ── Step 5: Bring up all services ────────────────────────────────────────────
step "Bringing up all application services"
docker compose -f "$COMPOSE_APP" up -d --remove-orphans
log "All services started."

# ── Step 6: Wait for web service health ──────────────────────────────────────
step "Waiting for web service to become healthy (up to 3 min)"
MAX_WAIT=180
ELAPSED=0
until docker compose -f "$COMPOSE_APP" exec -T web \
        wget -qO- http://127.0.0.1:3000/api/health &>/dev/null; do
    if [[ $ELAPSED -ge $MAX_WAIT ]]; then
        log "Web service did not become healthy within ${MAX_WAIT}s."
        log "Check logs: docker compose -f docker-compose.prod.yml logs --tail=50 web"
        exit 1
    fi
    sleep 5; ELAPSED=$((ELAPSED + 5))
done
log "Web service is healthy."

# ── Step 7: Prune dangling images ────────────────────────────────────────────
step "Pruning unused Docker images"
docker image prune -f

# ── Done ─────────────────────────────────────────────────────────────────────
echo
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
log "Deploy complete! Site is live at: https://www.safamuda.com.br"
echo
docker compose -f "$COMPOSE_APP" ps
