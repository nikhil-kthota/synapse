#!/usr/bin/env bash
# One-shot setup for Synapse on a fresh Ubuntu 22.04/24.04 VM (x86_64 or ARM64, e.g. Oracle Cloud Ampere A1).
# Run from the repo root on the VM:   bash deploy/setup-vm.sh
# Re-running is safe: it keeps the existing .env.prod and just rebuilds/restarts the stack.
set -euo pipefail
cd "$(dirname "$0")/.."

# 1. Docker
if ! command -v docker >/dev/null; then
  echo '[1/4] Installing Docker...'
  curl -fsSL https://get.docker.com | sudo sh
  sudo usermod -aG docker "$USER"
fi
DOCKER="docker"; docker info >/dev/null 2>&1 || DOCKER="sudo docker"

# 2. Open ports 80/443 in the VM firewall (Oracle's Ubuntu images block everything but SSH by default).
echo '[2/4] Opening ports 80 and 443 in the VM firewall...'
for port in 80 443; do
  if ! sudo iptables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null; then
    sudo iptables -I INPUT 5 -p tcp -m state --state NEW --dport "$port" -j ACCEPT
  fi
done
if command -v netfilter-persistent >/dev/null; then sudo netfilter-persistent save >/dev/null; fi

# 3. Secrets and public address
if [ ! -f .env.prod ]; then
  echo '[3/4] Creating .env.prod with fresh secrets...'
  IP=$(curl -fsS https://api.ipify.org)
  # sslip.io maps 1-2-3-4.sslip.io -> 1.2.3.4, so we get a hostname (and free HTTPS) without buying a domain.
  DOMAIN="${DOMAIN:-${IP//./-}.sslip.io}"
  cat > .env.prod <<EOF
# Production secrets for Synapse. Never commit this file.
DOMAIN=$DOMAIN
PUBLIC_URL=https://$DOMAIN
POSTGRES_DB=synapse
POSTGRES_USER=synapse
POSTGRES_PASSWORD=$(openssl rand -hex 24)
SYNAPSE_JWT_SECRET=$(openssl rand -base64 48 | tr -d '\n')
# The VM has no GPU, so a smaller model keeps AI docs usable. qwen2.5-coder:7b also fits in 24 GB RAM but is ~2x slower.
OLLAMA_MODEL=${OLLAMA_MODEL:-qwen2.5-coder:3b}
EOF
  chmod 600 .env.prod
fi

# 4. Build and start
echo '[4/4] Building and starting the stack (first build takes 10-20 minutes)...'
$DOCKER compose -f docker-compose.prod.yml --env-file .env.prod up -d --build

URL=$(grep '^PUBLIC_URL=' .env.prod | cut -d= -f2)
echo
echo "Synapse is starting at: $URL/synapse/"
echo "The AI model downloads in the background: $DOCKER compose -f docker-compose.prod.yml logs -f ollama-pull"
