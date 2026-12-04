#!/usr/bin/env bash
set -Eeuo pipefail

: "\${DEPLOY_PATH:?}" "\${COMPOSE_FILE:?}" "\${DB_SERVICE:?}" "\${IMAGE:?}"
APP_SERVICE="\${APP_SERVICE:-sub2api}"
BACKUP_DIR="\${BACKUP_DIR:-$DEPLOY_PATH/backups}"
mkdir -p "$BACKUP_DIR"
cd "$DEPLOY_PATH"

case "$IMAGE" in
  ghcr.io/ludafenqi/sub2api:sha-[0-9a-f][0-9a-f]*) ;;
  *) echo "Only immutable sha-<commit> image tags may be deployed." >&2; exit 2 ;;
esac

compose=(docker compose -f "$COMPOSE_FILE")
db_cid=$("\${compose[@]}" ps -q "$DB_SERVICE")
app_cid=$("\${compose[@]}" ps -q "$APP_SERVICE")
[[ -n "$db_cid" && -n "$app_cid" ]] || { echo "Database/app service is not running; refusing deployment." >&2; exit 3; }

old_image=$(docker inspect "$app_cid" --format '{{.Config.Image}}')
backup_file="$BACKUP_DIR/sub2api-$(date -u +%Y%m%dT%H%M%SZ).sql.gz"
db_user=$(docker exec "$db_cid" sh -lc 'printf %s "\${POSTGRES_USER:-postgres}"')
db_name=$(docker exec "$db_cid" sh -lc 'printf %s "\${POSTGRES_DB:-$POSTGRES_USER}"')
echo "Backing up PostgreSQL to $backup_file"
docker exec "$db_cid" sh -lc 'pg_dump -U "$1" -d "$2"' sh "$db_user" "$db_name" | gzip -c > "$backup_file"
test -s "$backup_file"

override=$(mktemp "$DEPLOY_PATH/.sub2api-deploy.XXXXXX.yml")
cleanup(){ rm -f "$override"; }
trap cleanup EXIT
write_override() {
  cat > "$override" <<EOF
services:
  $APP_SERVICE:
    image: $1
EOF
}
rollback() {
  echo "Deployment failed; restoring previous app image $old_image" >&2
  write_override "$old_image"
  "\${compose[@]}" -f "$override" up -d --no-deps --force-recreate "$APP_SERVICE"
}
trap 'status=$?; if [[ $status -ne 0 ]]; then rollback || true; fi; exit $status' EXIT

write_override "$IMAGE"
docker pull "$IMAGE"
"\${compose[@]}" -f "$override" up -d --no-deps --force-recreate "$APP_SERVICE"

healthy=false
for i in $(seq 1 30); do
  cid=$("\${compose[@]}" -f "$override" ps -q "$APP_SERVICE")
  state=$(docker inspect "$cid" --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' 2>/dev/null || true)
  if [[ "$state" == healthy || "$state" == running ]]; then
    healthy=true
    break
  fi
  sleep 10
done
[[ "$healthy" == true ]] || { echo "New app failed health verification." >&2; exit 1; }
trap cleanup EXIT
echo "Deployment succeeded. Previous image: $old_image. DB backup: $backup_file"
