#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# Safa Muda — clona a produção para o ambiente de desenvolvimento
# ─────────────────────────────────────────────────────────────────────────────
# Roda na MÁQUINA DE DESENVOLVIMENTO (não no servidor). Faz, nesta ordem:
#
#   1. Sobe a infraestrutura do dev (postgres, garage, mailpit).
#   2. Puxa um pg_dump novo da produção, por SSH (a produção só é LIDA).
#   3. Recria o banco do dev e restaura o dump.
#   4. ANONIMIZA os dados pessoais (ver abaixo).
#   5. Aplica as migrations do código local (o dev pode estar à frente).
#   6. Define uma senha única de dev para todas as contas.
#   7. Copia as fotos do bucket de produção para o Garage do dev.
#   8. Sobe o web.
#
# O QUE É ANONIMIZADO (o dump tem dados protegidos pela LGPD):
#   - e-mail  → uXXXXXXXXXX@safamuda.local (verificado)
#   - nome    → "Pessoa XXXXXX"
#   - foto de perfil, bio, região, links, textos livres do perfil → apagados
#   - sessões, códigos de verificação, contadores de taxa, notificações → apagados
#   - tokens e contas do Google → apagados (ninguém entra com Google no dev)
#   - hash de senha → substituído pela senha de dev ($DEV_PASSWORD)
# NÃO é anonimizado: o conteúdo que as pessoas escreveram (projetos, diário,
# propostas de edição) e as fotos desses registros. Trate a sua máquina de dev
# como se fosse a produção quanto a isso: não compartilhe o volume do Docker.
#
# Configuração do acesso SSH: scripts/clone-prod.env (não versionado; modelo em
# scripts/clone-prod.env.example) ou variáveis de ambiente.
#
# Uso (da raiz do repositório):
#   ./scripts/clone-prod-to-dev.sh [--yes] [--no-media] [--no-web]
#
#   --yes        não pede confirmação (CUIDADO: apaga o banco e as fotos do dev)
#   --no-media   só o banco; mantém as fotos que o dev já tem
#   --no-web     não sobe o web no fim
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail
umask 077   # dump e fotos temporários legíveis só pelo dono

# ── Config ───────────────────────────────────────────────────────────────────
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="${CLONE_PROD_CONFIG:-$REPO_DIR/scripts/clone-prod.env}"
COMPOSE_FILE="$REPO_DIR/docker-compose.yml"
RCLONE_IMAGE="rclone/rclone:1.75"
BUCKET="safa-muda-media"

# Variáveis já definidas no ambiente têm precedência sobre o arquivo.
if [[ -f "$CONFIG_FILE" ]]; then
    while IFS='=' read -r chave valor; do
        [[ "$chave" =~ ^[A-Z_]+$ ]] || continue
        valor="${valor%\"}"; valor="${valor#\"}"
        if [[ -z "${!chave+x}" ]]; then export "$chave=$valor"; fi
    done < <(grep -E '^[A-Z_]+=' "$CONFIG_FILE")
fi

PROD_SSH_HOST="${PROD_SSH_HOST:-}"        # usuario@host
PROD_SSH_PORT="${PROD_SSH_PORT:-22}"
PROD_SSH_JUMP="${PROD_SSH_JUMP:-}"        # usuario@bastion:porta (opcional)
PROD_REPO_DIR="${PROD_REPO_DIR:-}"        # caminho do repositório no servidor
DEV_PASSWORD="${DEV_PASSWORD:-devsafamuda}"

ASSUME_YES=0; WITH_MEDIA=1; WITH_WEB=1
while [[ $# -gt 0 ]]; do
    case $1 in
        --yes)      ASSUME_YES=1 ;;
        --no-media) WITH_MEDIA=0 ;;
        --no-web)   WITH_WEB=0 ;;
        -h|--help)  sed -n '2,38p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) echo "Argumento desconhecido: $1" >&2; exit 1 ;;
    esac
    shift
done

# ── Helpers ───────────────────────────────────────────────────────────────────
log()  { echo "[$(date '+%H:%M:%S')] $*"; }
fail() { log "ERRO: $*" >&2; exit 1; }
step() { echo; log "▶ $*"; }

# LC_ALL=C: evita o aviso de locale que o ssh repassa ao servidor.
SSH=(env LC_ALL=C ssh -o BatchMode=yes -o ServerAliveInterval=30 -p "$PROD_SSH_PORT")
[[ -n "$PROD_SSH_JUMP" ]] && SSH+=(-J "$PROD_SSH_JUMP")
SSH+=("$PROD_SSH_HOST")

dev() { docker compose -f "$COMPOSE_FILE" "$@"; }
psql_dev() { dev exec -T postgres psql -U safa_muda -d "${PSQL_DB:-safa_muda}" -v ON_ERROR_STOP=1 -q "$@"; }

# Comando remoto: o repositório de produção e o .env.prod (exigido pelo compose).
prod_compose() {
    "${SSH[@]}" "cd $(printf '%q' "$PROD_REPO_DIR") && docker compose -f docker-compose.prod.yml --env-file .env.prod $*"
}

# ── Pre-flight ────────────────────────────────────────────────────────────────
step "Pre-flight"
cd "$REPO_DIR"
command -v docker >/dev/null || fail "Docker não está instalado."
docker compose version >/dev/null 2>&1 || fail "Plugin Docker Compose não está instalado."
[[ -f "$REPO_DIR/.env" ]] || fail ".env não encontrado (cp .env.example .env)."
[[ -n "$PROD_SSH_HOST" && -n "$PROD_REPO_DIR" ]] \
    || fail "defina PROD_SSH_HOST e PROD_REPO_DIR (veja scripts/clone-prod.env.example)."

# Tem de ser o ambiente de dev: recusa se o .env parecer de produção.
grep -qiE '^(NEXT_PUBLIC_SERVER_URL|S3_PUBLIC_DOMAIN|TRAEFIK_DOMAIN)=' "$REPO_DIR/.env" \
    && fail ".env define variáveis de produção (NEXT_PUBLIC_SERVER_URL/S3_PUBLIC_DOMAIN/TRAEFIK_DOMAIN). Abortando por segurança."

"${SSH[@]}" true || fail "não consegui conectar por SSH em $PROD_SSH_HOST."
prod_compose ps --status running -q postgres | grep -q . \
    || fail "o postgres da produção não está rodando."
log "Produção acessível."

if [[ $ASSUME_YES -ne 1 ]]; then
    echo
    echo "Isto vai APAGAR o banco$([[ $WITH_MEDIA -eq 1 ]] && echo ' e as fotos') do ambiente de DEV"
    echo "e substituí-los por uma cópia anonimizada da produção."
    read -r -p "Continuar? [s/N] " resp
    [[ "$resp" =~ ^[sSyY]$ ]] || fail "cancelado."
fi

TMP_DIR="$(mktemp -d -p "${CLONE_TMPDIR:-${TMPDIR:-/tmp}}" safa-muda-clone.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
DUMP="$TMP_DIR/prod.dump"

# ── 1. Infra do dev ───────────────────────────────────────────────────────────
step "Subindo postgres, garage e mailpit do dev"
dev stop web >/dev/null 2>&1 || true
dev up -d --wait postgres garage mailpit
dev run --rm garage-init >/dev/null
log "Infra do dev pronta."

# ── 2. Dump da produção ───────────────────────────────────────────────────────
step "Dump da produção (somente leitura)"
prod_compose exec -T postgres pg_dump -U safa_muda -d safa_muda --no-password -Fc > "$DUMP"
[[ "$(wc -c < "$DUMP")" -ge 1024 ]] || fail "dump vazio ou suspeito."
log "Dump recebido — $(du -sh "$DUMP" | cut -f1)"

# ── 3. Restore ────────────────────────────────────────────────────────────────
step "Recriando o banco do dev e restaurando"
PSQL_DB=postgres psql_dev -c "DROP DATABASE IF EXISTS safa_muda WITH (FORCE)"
PSQL_DB=postgres psql_dev -c "CREATE DATABASE safa_muda"
# --no-owner/--no-acl: o dono do dev é o mesmo, mas evita ruído de GRANTs.
if ! dev exec -T postgres pg_restore -U safa_muda -d safa_muda --no-owner --no-acl < "$DUMP" 2> "$TMP_DIR/restore.err"; then
    log "AVISO: pg_restore terminou com erros (veja abaixo). Costumam ser inofensivos (extensões, ACLs)."
    tail -n 15 "$TMP_DIR/restore.err" >&2
fi
rm -f "$DUMP"   # o dump tem dados pessoais: não deixa em disco mais que o necessário

# ── 4. Anonimização ───────────────────────────────────────────────────────────
step "Anonimizando dados pessoais"
psql_dev -1 <<'SQL'
DELETE FROM session;
DELETE FROM verification;
DELETE FROM rate_limit;
DELETE FROM limite_de_taxa;
DELETE FROM notification;

-- Contas do Google (e quaisquer não-credencial): somem. Quem só entrava com
-- Google ganha uma conta de senha logo abaixo (passo 6).
DELETE FROM account WHERE provider_id <> 'credential';
UPDATE account SET
  access_token = NULL, refresh_token = NULL, id_token = NULL, scope = NULL,
  access_token_expires_at = NULL, refresh_token_expires_at = NULL,
  password = NULL;   -- preenchido com a senha de dev no passo 6

UPDATE "user" SET
  email = 'u' || substr(md5(id), 1, 10) || '@safamuda.local',
  email_verified = true,
  name = 'Pessoa ' || substr(md5(id), 1, 6),
  image = NULL,
  bio = NULL,
  regiao = NULL,
  link_instagram = NULL,
  link_site = NULL,
  link_lattes = NULL,
  perfil_de_uso_outro = NULL,
  credito_nome_outro = NULL;

-- "outro" sem o texto livre seria um estado inconsistente.
UPDATE "user" SET perfil_de_uso = NULL WHERE perfil_de_uso = 'outro';
UPDATE "user" SET credito_nome = 'completo' WHERE credito_nome = 'outro';
SQL
log "Anonimização concluída."

# ── 5. Migrations ─────────────────────────────────────────────────────────────
step "Aplicando as migrations do código local"
dev build migrate web
dev run --rm migrate

# ── 6. Senha de dev ───────────────────────────────────────────────────────────
step "Definindo a senha de dev para todas as contas"
HASH="$(dev run --rm --no-deps -T -e DEV_PW="$DEV_PASSWORD" web node --input-type=module \
    -e 'import { hashPassword } from "better-auth/crypto"; process.stdout.write(await hashPassword(process.env.DEV_PW));' \
    | tail -n 1)"
[[ "$HASH" == *:* && ${#HASH} -gt 40 ]] || fail "não consegui gerar o hash da senha de dev."
psql_dev -1 -v hash="$HASH" <<'SQL'
-- Quem não tem conta de senha (entrava só com Google) ganha uma.
INSERT INTO account (id, account_id, provider_id, user_id, password)
SELECT 'dev-' || md5(u.id), u.id, 'credential', u.id, :'hash'
FROM "user" u
WHERE NOT EXISTS (SELECT 1 FROM account a WHERE a.user_id = u.id AND a.provider_id = 'credential');
UPDATE account SET password = :'hash' WHERE provider_id = 'credential';
SQL
log "Todas as contas aceitam a senha: $DEV_PASSWORD"

# ── 7. Fotos ──────────────────────────────────────────────────────────────────
if [[ $WITH_MEDIA -eq 1 ]]; then
    step "Copiando as fotos (bucket $BUCKET)"
    MEDIA_DIR="$TMP_DIR/media"; mkdir -p "$MEDIA_DIR"

    # No servidor: rclone em contêiner descartável copia o bucket para um
    # diretório temporário, que vai para cá como tar e é apagado em seguida.
    # Nada do que já existe na produção é alterado.
    "${SSH[@]}" bash -s -- "$PROD_REPO_DIR" <<'REMOTE' | tar -xf - -C "$MEDIA_DIR"
set -euo pipefail
cd "$1"
set -a; source .env.prod; set +a
TMP="$(mktemp -d -p "$HOME" .clone-media.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp --network safa-muda-net \
    -v "$TMP:/dest" \
    -e RCLONE_CONFIG_GARAGE_TYPE=s3 \
    -e RCLONE_CONFIG_GARAGE_PROVIDER=Other \
    -e RCLONE_CONFIG_GARAGE_ENDPOINT=http://garage:3900 \
    -e RCLONE_CONFIG_GARAGE_REGION=us-east-1 \
    -e RCLONE_CONFIG_GARAGE_FORCE_PATH_STYLE=true \
    -e RCLONE_CONFIG_GARAGE_ACCESS_KEY_ID="$GARAGE_APP_KEY_ID" \
    -e RCLONE_CONFIG_GARAGE_SECRET_ACCESS_KEY="$GARAGE_APP_SECRET_KEY" \
    rclone/rclone:1.75 copy --quiet garage:safa-muda-media /dest >&2
tar -C "$TMP" -cf - .
REMOTE
    log "Fotos recebidas — $(du -sh "$MEDIA_DIR" | cut -f1), $(find "$MEDIA_DIR" -type f | wc -l) arquivos."

    # Chaves do Garage do dev: as do .env, ou os padrões fixos do compose.
    env_val() { grep -E "^$1=" "$REPO_DIR/.env" | tail -n1 | cut -d= -f2- | tr -d "\"'" || true; }
    KEY_ID="$(env_val GARAGE_APP_KEY_ID)";     KEY_ID="${KEY_ID:-GKa81787c793d1dd5c5789d4e2}"
    KEY_SECRET="$(env_val GARAGE_APP_SECRET_KEY)"; KEY_SECRET="${KEY_SECRET:-d18cbe885d00f2ad6d9ee975aa3d607c70b7308947e514181f302c9be3b39cc8}"
    NET="$(docker inspect "$(dev ps -q garage)" --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}')"

    docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp --network "$NET" \
        -v "$MEDIA_DIR:/src:ro" \
        -e RCLONE_CONFIG_GARAGE_TYPE=s3 \
        -e RCLONE_CONFIG_GARAGE_PROVIDER=Other \
        -e RCLONE_CONFIG_GARAGE_ENDPOINT=http://garage:3900 \
        -e RCLONE_CONFIG_GARAGE_REGION=us-east-1 \
        -e RCLONE_CONFIG_GARAGE_FORCE_PATH_STYLE=true \
        -e RCLONE_CONFIG_GARAGE_ACCESS_KEY_ID="$KEY_ID" \
        -e RCLONE_CONFIG_GARAGE_SECRET_ACCESS_KEY="$KEY_SECRET" \
        "$RCLONE_IMAGE" sync --quiet /src "garage:$BUCKET"
    log "Fotos no Garage do dev."
fi

# ── 8. Web ────────────────────────────────────────────────────────────────────
if [[ $WITH_WEB -eq 1 ]]; then
    step "Subindo o web"
    dev up -d web
fi

# ── Resumo ────────────────────────────────────────────────────────────────────
step "Resumo"
psql_dev -At -c "SELECT 'usuários: ' || count(*) FROM \"user\"
  UNION ALL SELECT 'espécies: ' || count(*) FROM species
  UNION ALL SELECT 'projetos: ' || count(*) FROM project
  UNION ALL SELECT 'mídias: ' || count(*) FROM media"
echo
echo "Contas com papel de moderação/admin (e-mails já anonimizados):"
psql_dev -c "SELECT role, email, name FROM \"user\" WHERE role <> 'user' ORDER BY role, created_at"
echo "Senha de dev de todas as contas: $DEV_PASSWORD"
echo "Aplicação: http://localhost:$(grep -E '^WEB_PORT=' "$REPO_DIR/.env" | cut -d= -f2 | tr -d '\"' || true)"
log "Pronto."
