#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

log() {
  printf '[server-smoke] %s\n' "$*"
}

fail() {
  printf '[server-smoke] ERROR: %s\n' "$*" >&2
  exit 1
}

for env_file in web-app/.env notification-scheduler/.env; do
  [[ -f "$env_file" ]] || fail "$env_file がありません"
done

compose=(docker compose --project-name dailygreen-server-smoke -f compose.server.yml --env-file web-app/.env)

log "cloudflaredのenv fileがない場合に構成検証が失敗することを確認します"
if CLOUDFLARED_ENV_FILE="$ROOT_DIR/.github/missing-cloudflared.env" "${compose[@]}" config --quiet >/dev/null 2>&1; then
  fail "cloudflaredのenv fileがなくても構成検証に成功しました"
fi
export CLOUDFLARED_ENV_FILE=/dev/null

cleanup() {
  "${compose[@]}" down --volumes --remove-orphans >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "server Composeにhost port publishがなく、常駐serviceにrestart policyがあることを確認します"
"${compose[@]}" config --format json | node -e '
  let input = "";
  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (chunk) => (input += chunk));
  process.stdin.on("end", () => {
    const services = JSON.parse(input).services;
    const published = Object.entries(services)
      .filter(([, service]) => (service.ports ?? []).length > 0)
      .map(([name]) => name);
    if (published.length > 0) {
      console.error(`host portをpublishしているservice: ${published.join(", ")}`);
      process.exit(1);
    }
    // サーバー再起動後にDockerがcontainerを戻せるよう、常駐serviceにはrestart policyが必要。
    // migrateは一度だけ実行するjobなので再起動しない。
    const wrongRestart = Object.entries(services)
      .filter(([name, service]) =>
        name === "migrate" ? service.restart !== "no" : service.restart !== "unless-stopped",
      )
      .map(([name, service]) => `${name}=${service.restart ?? "(未設定)"}`);
    if (wrongRestart.length > 0) {
      console.error(`restart policyが想定と異なるservice: ${wrongRestart.join(", ")}`);
      process.exit(1);
    }
  });
'

log "db / migrate / web / reverse-proxyをbuild・起動します"
"${compose[@]}" up -d --build db migrate web reverse-proxy

log "migrationが正常終了したことを確認します"
migrate_id="$("${compose[@]}" ps -a -q migrate)"
[[ -n "$migrate_id" ]] || fail "migrate containerが作成されていません"
[[ "$(docker inspect --format '{{.State.Status}}:{{.State.ExitCode}}' "$migrate_id")" == "exited:0" ]] || fail "migrationが正常終了していません"

log "webがrunner targetの非rootユーザーで起動したことを確認します"
web_id="$("${compose[@]}" ps -q web)"
[[ -n "$web_id" ]] || fail "web containerが起動していません"
[[ "$(docker inspect --format '{{.Config.User}}' "$web_id")" == "dailygreen" ]] || fail "web containerがrunner targetではありません"

log "公開Google Client IDがブラウザ配信用assetsへ埋め込まれていることを確認します"
if ! "${compose[@]}" exec -T web sh -c '
  test -n "$VITE_GOOGLE_CLIENT_ID" &&
  grep -R -F -q -- "$VITE_GOOGLE_CLIENT_ID" /app/.output/public
'; then
  fail "VITE_GOOGLE_CLIENT_IDがブラウザ配信用assetsに見つかりません"
fi

log "Nginxからwebへのproxyを確認します"
nginx_ok=0
for _ in $(seq 1 30); do
  if "${compose[@]}" exec -T web node -e \
    "fetch('http://reverse-proxy/health/live').then(async (response) => { const body = await response.json(); if (!response.ok || body.status !== 'ok') process.exit(1); }).catch(() => process.exit(1))" \
    >/dev/null 2>&1; then
    nginx_ok=1
    break
  fi
  sleep 2
done
[[ "$nginx_ok" -eq 1 ]] || fail "Nginx経由でwebのhealth endpointへ接続できません"

log "schedulerを起動し、webへのdispatch成功を確認します"
"${compose[@]}" up -d --build --no-deps notification-scheduler
scheduler_ok=0
for _ in $(seq 1 30); do
  if "${compose[@]}" logs --since 60s notification-scheduler 2>&1 | grep -q 'push_scheduler_dispatch_succeeded'; then
    scheduler_ok=1
    break
  fi
  sleep 2
done
if [[ "$scheduler_ok" -ne 1 ]]; then
  "${compose[@]}" logs --since 2m notification-scheduler web >&2 || true
  fail "schedulerからwebへのdispatch成功を確認できません"
fi

# サーバー再起動時はDockerがrestart policyでcontainerを戻すため、Composeのdepends_onによる
# 起動順は効かない。DBより先にwebが起動しても、DBの起動後に自力でreadyへ戻ることを確認する。
health_status() {
  "${compose[@]}" exec -T web node -e \
    "fetch('http://localhost:3000/health/' + process.argv[1]).then((response) => console.log(response.status)).catch(() => console.log('error'))" \
    "$1" 2>/dev/null || true
}

log "DBより先にwebが起動しても、DBの起動後にreadyへ戻ることを確認します"
db_id="$("${compose[@]}" ps -q db)"
[[ -n "$db_id" ]] || fail "db containerが起動していません"
docker stop "$web_id" "$db_id" >/dev/null
# docker startはComposeのdepends_onを通らないため、再起動時と同じくDBより先にwebを起動できる。
docker start "$web_id" >/dev/null
not_ready_ok=0
for _ in $(seq 1 30); do
  if [[ "$(health_status live)" == "200" && "$(health_status ready)" == "503" ]]; then
    not_ready_ok=1
    break
  fi
  sleep 2
done
[[ "$not_ready_ok" -eq 1 ]] || fail "DB停止中のwebがliveに200、readyに503を返しません"
docker start "$db_id" >/dev/null
ready_ok=0
for _ in $(seq 1 60); do
  if [[ "$(health_status ready)" == "200" ]]; then
    ready_ok=1
    break
  fi
  sleep 2
done
if [[ "$ready_ok" -ne 1 ]]; then
  "${compose[@]}" logs --since 3m db web >&2 || true
  fail "DBの起動後もwebがreadyへ戻りません"
fi

log "起動したcontainerにhost port bindingがないことを確認します"
for service in db web notification-scheduler reverse-proxy; do
  container_id="$("${compose[@]}" ps -q "$service")"
  [[ -n "$container_id" ]] || fail "$service containerが起動していません"
  port_bindings="$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$container_id")"
  [[ "$port_bindings" == "null" || "$port_bindings" == "{}" ]] || fail "$service がhost portをpublishしています: $port_bindings"
done

log "OK: server runtime smoke testに成功しました"
