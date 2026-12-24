# サーバー初回セットアップ手順

Ubuntu を自宅サーバーとしてセットアップし、Windows から SSH 接続したうえで Daily Green を Docker Compose で起動する手順です。

## 構成図

![Daily Green のネットワーク構成](./network.drawio.png)

## 前提

- サーバー: Ubuntu Server（sudo 権限を持つ初期ユーザーでログイン済み）
- クライアント: Windows 10/11（標準の OpenSSH Client を使用）
- サーバーの LAN IP: `<SERVER_IP>`（例: `192.168.1.50`）
- SSH 接続ユーザー: `<UBUNTU_USER>`
- 管理者メールアドレス: `<ADMIN_EMAIL>`（例: `admin@example.com`）
- 公開ドメイン名: `<DOMAIN>`（例: `dailygreen.example.com`）
- `<DOMAIN>` の DNS zone を管理する Cloudflare アカウント
- リポジトリ URL: `<REPOSITORY_URL>`
- Git の clone 先: `/home/<UBUNTU_USER>/dailygreen`

`<...>` は環境に合わせて置き換えてください。公開 Web 通信は Cloudflare Tunnel、管理接続は Tailscale SSH を使用し、ルーターの inbound port forwarding は使用しません。後述の「公開時の注意」も必ず確認してください。

## 1. Ubuntu の初期更新と SSH サーバーのインストール

Ubuntu のコンソールまたは既存のローカルログインから実行します。

```bash
sudo apt update
sudo apt upgrade -y
sudo apt install -y openssh-server ufw ca-certificates curl git
sudo systemctl enable --now ssh
sudo systemctl status ssh --no-pager
```

`Active: active (running)` が表示されることを確認します。

## 2. 初回 SSH 接続用に UFW の 22 番ポートを許可

まず LAN からの初回接続用に 22 番を許可します。UFW を有効化する前に SSH を許可しないと、リモート操作中に接続できなくなるため注意してください。

```bash
sudo ufw allow 22/tcp
sudo ufw enable
sudo ufw status verbose
```

Windows から接続できることを確認するまでは、22 番の許可を削除しません。

## 3. Windows で SSH 公開鍵を作成

PowerShell で実行します。既存の鍵を上書きしないよう、まず一覧を確認してください。

```powershell
Get-ChildItem "$env:USERPROFILE\.ssh"
```

鍵がなければ、Ed25519 鍵を作成します。パスフレーズは必ず設定してください。

```powershell
New-Item -ItemType Directory -Force "$env:USERPROFILE\.ssh"
ssh-keygen -t ed25519 -f "$env:USERPROFILE\.ssh\id_ed25519_dailygreen" -C "<WINDOWS_USER>@dailygreen-server"
```

公開鍵だけをサーバーへコピーします。秘密鍵（`.pub` ではないファイル）は共有・コピーしません。

```powershell
Get-Content "$env:USERPROFILE\.ssh\id_ed25519_dailygreen.pub" | Set-Clipboard
```

## 4. Ubuntu に公開鍵を登録して初回 SSH 接続

初回だけ、Windows から 22 番ポートで接続します。

```powershell
ssh <UBUNTU_USER>@<SERVER_IP>
```

Ubuntu 側で、クリップボードの公開鍵を貼り付けます。

```bash
mkdir -p ~/.ssh
chmod 700 ~/.ssh
nano ~/.ssh/authorized_keys
# Windows からコピーした公開鍵を1行で貼り付けて保存
chmod 600 ~/.ssh/authorized_keys
```

Windows 側で公開鍵認証を指定して接続できることを確認します。

```powershell
ssh -i "$env:USERPROFILE\.ssh\id_ed25519_dailygreen" <UBUNTU_USER>@<SERVER_IP>
```

## 5. Tailscale SSH へ切り替え

公開 SSH を閉じる前に、Ubuntu と作業用 Windows PC を同じ tailnet へ参加させます。Ubuntu 側へ Tailscale をインストールし、表示される URL から認証します。

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
sudo tailscale set --ssh
tailscale status
tailscale ip -4
```

Tailscale admin console の access controls で、作業者からこのサーバーへの network access と SSH access の両方を必要最小限で許可します。Windows 側にも Tailscale をインストールして同じ tailnet へ参加させ、MagicDNS 名または Tailscale IP で接続を確認します。

```powershell
ssh <UBUNTU_USER>@<TAILSCALE_HOSTNAME>
```

Tailscale SSH で新規接続できたことを確認してから、Windows の SSH config の `dailygreen-server` を更新します。

```text
Host dailygreen-server
    HostName <TAILSCALE_HOSTNAME>
    User <UBUNTU_USER>
```

別の PowerShell ウィンドウで `ssh dailygreen-server` が成功した後も、その Tailscale SSH セッションを閉じずに維持します。Ubuntu 側で Tailscale interface からの inbound 通信を許可してから、インターネットまたは LAN 向けの SSH 許可を削除します。

```bash
sudo ufw allow in on tailscale0
sudo ufw delete allow 22/tcp
sudo ufw status verbose
```

`sudo ufw status verbose` に `Anywhere on tailscale0 ALLOW IN` が表示されることを確認します。元のセッションを開いたまま、さらに別の PowerShell ウィンドウからもう一度接続します。

```powershell
ssh dailygreen-server
```

22番ルール削除後の新規接続が成功してから、確認に使用した古いセッションを閉じます。接続できない場合は古いセッションを維持したまま `sudo ufw allow 22/tcp` で一時的に復旧し、`tailscale status`、Tailscale SSH、tailnet の access policy、UFW の `tailscale0` ルールを確認してください。この構成は [Tailscale の UFW 手順](https://tailscale.com/docs/how-to/secure-ubuntu-server-with-ufw) に従います。

以後の管理接続は Tailscale SSH を使用します。tailnet の access policy 変更前や Tailscale SSH の無効化前には、サーバーのローカルコンソールなど別の復旧経路を確保してください。

## 6. Docker のインストールと初回起動確認

Docker の公式 Ubuntu リポジトリを使用します。

```bash
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo tee /etc/apt/keyrings/docker.asc > /dev/null
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo ${VERSION_CODENAME}) stable" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
```

ログインユーザーを Docker グループへ追加し、サービスを起動します。

```bash
sudo usermod -aG docker "$USER"
sudo systemctl enable --now docker
```

グループ変更を反映するため、一度 SSH を切断して再接続します。その後、初回起動を確認します。

```bash
docker run --rm hello-world
docker compose version
```

`docker` グループは root 相当の操作が可能です。信頼できるユーザーだけを追加してください。

## 7. Git のインストールとリポジトリの clone

すでに手順1で Git をインストールしている場合は、バージョン確認だけで構いません。

```bash
git --version
cd ~
git clone <REPOSITORY_URL> ~/dailygreen
cd ~/dailygreen
```

デプロイ対象のブランチまたはタグを明示的に確認します。

```bash
git status
git branch --show-current
git log -1 --oneline
```

## 8. Windows 側の `.env` を Ubuntu へコピー

Windows 側では、リポジトリ内の各 `.env.example` と同じディレクトリに `.env` が作成済みで、必要な値が設定済みであることを前提とします。`<WINDOWS_REPOSITORY_DIR>` は、Windows 上でリポジトリを clone しているディレクトリに置き換えてください。

### VAPID key pair の生成

Windows 側で `web-app` ディレクトリへ移動し、Web Push に使用する VAPID key pair を1組生成します。

```powershell
cd "<WINDOWS_REPOSITORY_DIR>\web-app"
pnpm exec web-push generate-vapid-keys
```

出力された公開鍵と秘密鍵を `web-app/.env` に追加し、`VAPID_SUBJECT` には前提で定義した管理者メールアドレスを `mailto:` 形式で設定します。Subscription を維持する間は同じ key pair を継続利用し、`VAPID_PRIVATE_KEY` を Git へ登録したりログへ出力したりしないでください。

```dotenv
VAPID_PUBLIC_KEY=<生成された公開鍵>
VAPID_PRIVATE_KEY=<生成された秘密鍵>
VAPID_SUBJECT=mailto:<ADMIN_EMAIL>
```

### `INTERNAL_JOB_TOKEN` の生成

Windows 側で十分にランダムな token を生成します。

```powershell
openssl rand -base64 32
```

生成された値を `web-app/.env` と `notification-scheduler/.env` の両方へ追加します。両ファイルには必ず同じ値を設定し、Git へ登録したりログへ出力したりしないでください。

```dotenv
INTERNAL_JOB_TOKEN=<生成された値>
```

Windows 側の `.env` には、少なくとも次の値が設定されていることを確認します。

- `BETTER_AUTH_SECRET`、`BETTER_AUTH_URL`、`GOOGLE_CLIENT_ID`、`GOOGLE_CLIENT_SECRET`、`VITE_GOOGLE_CLIENT_ID`、`VAPID_*`、`INTERNAL_JOB_TOKEN`、`APP_VERSION`（`VITE_GOOGLE_CLIENT_ID` は `GOOGLE_CLIENT_ID` と同じ公開値）
- `POSTGRES_USER`、`POSTGRES_PASSWORD`、`POSTGRES_DB`（下記の `--env-file` で Compose の変数として読み込ませる値）

`notification-scheduler/.env` には、`web-app/.env` と同じ `INTERNAL_JOB_TOKEN` を設定します。

`BETTER_AUTH_SECRET` と `INTERNAL_JOB_TOKEN` は32文字以上のランダム値にします。`POSTGRES_PASSWORD` など Compose のデフォルト値も、本番では必ず変更してください。`.env` の権限と Git の追跡状態を確認します。

サーバー用の `compose.server.yml` はリポジトリルートの `.env` またはシェル環境変数を通常の変数置換元として使用します。今回は `.env` を `web-app/.env` に置くため、Compose 実行時に `-f compose.server.yml --env-file web-app/.env` を指定します。`VITE_GOOGLE_CLIENT_ID` は公開値として `web` のDockerビルド引数に渡され、ブラウザ用bundleへ埋め込まれます。値の変更を反映するには `web` の再ビルドが必要です。`web-app/.env` の `DATABASE_URL` は Compose 内の `web` サービス設定で上書きされ、コンテナ間接続の `db:5432` が使用されます。

Windows 側で、コピー対象の秘密ファイルが存在し、Gitへ登録されていないことを確認します。

```powershell
Test-Path "<WINDOWS_REPOSITORY_DIR>\web-app\.env"
Test-Path "<WINDOWS_REPOSITORY_DIR>\notification-scheduler\.env"
git -C "<WINDOWS_REPOSITORY_DIR>" status --short --ignored
```

Tailscale SSH への切り替え後、PowerShell からサーバー上の対応するディレクトリへコピーします。

```powershell
scp `
  "<WINDOWS_REPOSITORY_DIR>\web-app\.env" `
  "dailygreen-server:/home/<UBUNTU_USER>/dailygreen/web-app/.env"
scp `
  "<WINDOWS_REPOSITORY_DIR>\notification-scheduler\.env" `
  "dailygreen-server:/home/<UBUNTU_USER>/dailygreen/notification-scheduler/.env"
```

秘密ファイルの転送後、Ubuntu 側で所有者・権限・配置を確認します。

```bash
cd ~/dailygreen
chmod 600 web-app/.env notification-scheduler/.env
git status --short --ignored
stat -c '%a %U:%G %n' web-app/.env notification-scheduler/.env
```

## 9. Cloudflare Tunnel とコンテナネットワークを設定

### Tunnel の作成

Cloudflare dashboard の **Networking > Tunnels** で remotely-managed tunnel を作成し、connector は Docker を選択します。表示された install command の `--token` に続く値を `<TUNNEL_TOKEN>` として控えます。この token は tunnel connector の資格情報なので、リポジトリ、アプリの `.env`、shell history、ログへ保存しないでください。

Ubuntu 側で、`cloudflared` だけが読む環境変数ファイルをリポジトリ外へ作成します。

```bash
sudo install -d -o root -g docker -m 750 /etc/dailygreen
sudo nano /etc/dailygreen/cloudflared.env
```

次の内容を保存します。

```dotenv
TUNNEL_TOKEN=<TUNNEL_TOKEN>
```

```bash
sudo chown root:docker /etc/dailygreen/cloudflared.env
sudo chmod 640 /etc/dailygreen/cloudflared.env
```

サーバーまたは上流 firewall で outbound を制限している場合は、Cloudflare Tunnel 用に TCP/UDP 7844 を許可します。inbound port の許可は追加しません。

Tunnel の **Routes > Add route > Published application** で次を設定します。

- Hostname: `<DOMAIN>`
- Service URL: `http://reverse-proxy:80`

この設定により `<DOMAIN>` の DNS record は tunnel の `<UUID>.cfargotunnel.com` へ関連付けられ、ブラウザ向け証明書は Cloudflare edge が管理します。Certbot、Let’s Encrypt の origin 証明書、Cloudflare DNS API token は使用しません。

### Cloudflare で HTTP から HTTPS へのredirectを有効化

この設定はサーバーやリポジトリではなく、Cloudflareアカウントを管理するユーザーがCloudflare dashboard上で行います。

1. 対象のdomainを選択し、**SSL/TLS > Overview** で暗号化modeが `Off` ではないことを確認します。
2. **SSL/TLS > Edge Certificates** を開き、edge certificateが有効であることを確認してから、**Always Use HTTPS** を有効にします。

これによりvisitorのHTTP requestはoriginへ到達する前にCloudflare edgeでHTTPSへredirectされます。Nginx側にはHTTPからHTTPSへのredirectを追加しません。`Always Use HTTPS` はzone内の全hostnameに適用されるため、一部のhostnameだけを対象にする必要がある場合は、同等のCloudflare Redirect Ruleを対象hostnameへ設定します。詳細は[Cloudflare公式のAlways Use HTTPS手順](https://developers.cloudflare.com/ssl/edge-certificates/additional-options/always-use-https/)を参照してください。

### Nginx を HTTP origin に変更

本番用の `nginx/conf.d/production.conf` を次の内容にします。Nginx は Docker network 内の `cloudflared` から HTTP で受け、ブラウザとの通信が HTTPS であったことを Web アプリへ伝えます。本番のWebコンテナは `runner` targetを使用し、Composeで `PORT=3000` を設定します。

```nginx
# Docker の組み込み DNS で web service のアドレス変更を追従する
resolver 127.0.0.11 valid=10s ipv6=off;

upstream web_backend {
    zone web_backend 64k;
    server web:3000 resolve;
}

server {
    listen 80;
    server_name _;

    location ^~ /internal/jobs/ {
        return 404;
    }

    location / {
        proxy_pass http://web_backend;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $http_cf_connecting_ip;
        proxy_set_header X-Forwarded-For $http_cf_connecting_ip;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
```

443番の `server` block、HTTP から HTTPS への redirect、`ssl_certificate`、`ssl_certificate_key` は削除します。`reverse-proxy` 自体はホストへ port を公開しないため、この HTTP listener へインターネットから直接接続することはできません。

### Compose の service と network を変更

Compose は次の3ファイルに分けます。

- `compose.yml`: `db`、`web`、`notification-scheduler`、`reverse-proxy` の共通 service 設定
- `compose.local.yml`: 共通 service を `extends` し、Webは `dev` target・5173番、Nginxは `nginx/conf.d/development.conf` を使用
- `compose.server.yml`: 共通 service を `extends` し、migration完了後にWebの `runner` target・3000番を起動。Nginxは `nginx/conf.d/production.conf`、サーバー専用の `cloudflared` serviceを使用

`compose.server.yml` の `cloudflared` service は次のようにします。

```yaml
  cloudflared:
    image: cloudflare/cloudflared:latest
    command: tunnel --no-autoupdate run
    env_file:
      - ${CLOUDFLARED_ENV_FILE:-/etc/dailygreen/cloudflared.env}
    depends_on:
      - reverse-proxy
    restart: unless-stopped
    networks:
      - edge-network
```

既定の `/etc/dailygreen/cloudflared.env` は必須です。ファイルがなければComposeの構成検証時に失敗します。`CLOUDFLARED_ENV_FILE` による差し替えは、tokenを使わないCI smoke test専用です。

共通 service の `networks` は次の対応にします。

| Service | Networks |
| --- | --- |
| `cloudflared` | `edge-network` |
| `reverse-proxy` | `edge-network`, `app-network` |
| `web` | `app-network`, `db-network` |
| `notification-scheduler` | `app-network` |
| `migrate` | `db-network` |
| `db` | `db-network` |

`reverse-proxy` から `ports` と `./nginx/cert:/etc/nginx/cert` volume を削除します。Web の `127.0.0.1:5173:5173` とDBの `127.0.0.1:5432:5432` は `compose.local.yml` だけに定義し、サーバー構成ではホストへportを公開しません。

Compose の `networks` 定義は次のようにします。`extends` は service が参照するトップレベルの network と volume を自動で取り込まないため、この定義と volume 宣言は `compose.local.yml` と `compose.server.yml` の両方に明示します。`cloudflared` は Cloudflare へ outbound 接続し、`web` は OAuth や Push Service へ outbound 接続するため、`edge-network` と `app-network` に `internal: true` は設定しません。DB 専用 network だけを internal にします。

```yaml
networks:
  edge-network:
    driver: bridge
  app-network:
    driver: bridge
  db-network:
    driver: bridge
    internal: true
```

`docker` group は root 相当の権限を持つため、信頼できるユーザーだけを所属させてください。`docker compose config` は `env_file` の秘密値を展開して表示するため、この構成では実行せず、quiet mode で構文だけを検証します。

リポジトリルートで実行します。

```bash
cd ~/dailygreen
docker compose -f compose.server.yml --env-file web-app/.env config -q
docker compose -f compose.server.yml --env-file web-app/.env up -d --build
docker compose -f compose.server.yml --env-file web-app/.env ps -a
```

この1コマンドで `db` healthy → `migrate` 正常終了 → `web` 起動の順に進みます。`migrate` が失敗した場合、`web` とそれに依存するserviceは起動しません。状態とログを確認します。

```bash
docker compose -f compose.server.yml --env-file web-app/.env ps -a
docker compose -f compose.server.yml --env-file web-app/.env logs --tail=100 db migrate web notification-scheduler
docker compose -f compose.server.yml --env-file web-app/.env exec -T web sh -c 'test -z "$TUNNEL_TOKEN"'
docker compose -f compose.server.yml --env-file web-app/.env exec -T notification-scheduler sh -c 'test -z "$TUNNEL_TOKEN"'
```

最後の2コマンドが終了 code 0 になることを確認し、tunnel token が `web` と scheduler へ渡されていないことを検証します。

## 10. 動作確認

サーバー上で、公開ポートとコンテナの状態を確認します。

```bash
docker compose -f compose.server.yml --env-file web-app/.env ps
docker compose -f compose.server.yml --env-file web-app/.env logs --tail=100 cloudflared reverse-proxy
sudo ss -tlnp | grep -E ':(80|443|3000|5432)'
curl -I http://<DOMAIN>/
curl -I https://<DOMAIN>/
```

`ss` の結果で80、443、3000、5432番がホストの全interfaceへ公開されていないことを確認します。HTTPへの`curl`が301または308を返し、`Location` headerが`https://<DOMAIN>/`を指すことも確認します。Windows のブラウザから `https://<DOMAIN>/` を開き、Cloudflare edge の証明書で警告なしにアプリが表示されることを確認します。

次も確認します。

- `ssh dailygreen-server` で Tailscale SSH 接続できる
- LAN IP の `<SERVER_IP>:22` へ直接 SSH 接続できない
- `docker compose -f compose.server.yml --env-file web-app/.env ps` で `db` が healthy、`cloudflared`、`reverse-proxy`、`web`、scheduler が稼働している
- `https://<DOMAIN>/internal/jobs/push-dispatch` が外部から 404 になる
- ルーターに80/443番の port forwarding がない
- アプリのログイン、主要画面、DB を使う操作が正常に動作する

ログ確認:

```bash
docker compose -f compose.server.yml --env-file web-app/.env logs -f --tail=200 cloudflared reverse-proxy web notification-scheduler
```

DB を保守する場合は、Tailscale SSHでサーバーへ接続し、DBコンテナ内の `psql` を使用します。サーバー構成ではDBの5432番をホスト、LAN、tailnetのいずれにも公開しません。

```bash
cd ~/dailygreen
docker compose -f compose.server.yml --env-file web-app/.env exec db \
  sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
```

## 11. OS の自動更新・自動再起動と、再起動後の自動起動

OS のセキュリティ更新を手作業なしで入れ、更新で再起動が必要になってもサービスが自動で戻るようにします。方針は次のとおりです。

- 自動で入れるのは Ubuntu のセキュリティ更新だけです（`unattended-upgrades` の Ubuntu 標準の対象）。通常の更新（`-updates`）は手動で `sudo apt upgrade` します。
- Docker の公式リポジトリ（`docker-ce`、`containerd.io` など）は自動更新の対象にしません。Docker の更新ではデーモンが再起動して全コンテナが一度止まるため、後述の「Docker の手動更新」で更新し、その場で動作確認します。
- 更新は毎日 03:00（JST）に取り込み、再起動が必要になった場合は 04:00 に自動で再起動します。再起動中の数分間はサイトに接続できません。
- 再起動後は `docker.service` と `containerd.service` が自動で起動し、`compose.server.yml` の `restart: unless-stopped` により `migrate` 以外の全コンテナが戻ります。`migrate` は再起動時には実行されず、デプロイ時だけ実行されます。

### 変更前の設定のバックアップ

この章の設定を入れる前に、変更するファイル・timer の時刻・タイムゾーンを控えます。切り戻すときはこの控えに戻します。Ubuntu Server では `unattended-upgrades` と `20auto-upgrades` が最初から入っていることが多いため、切り戻しでファイルを消すだけでは元の状態に戻りません。バックアップは初回の設定前に一度だけ取ります（設定後に取ると、この章の設定が控えに入ります）。

```bash
backup_dir="/var/backups/dailygreen-auto-upgrades/$(date +%Y%m%d-%H%M%S)"
sudo mkdir -p "$backup_dir"
for path in \
  /etc/apt/apt.conf.d/20auto-upgrades \
  /etc/apt/apt.conf.d/52dailygreen-unattended-upgrades \
  /etc/systemd/system/apt-daily.timer.d \
  /etc/systemd/system/apt-daily-upgrade.timer.d; do
  if [ -e "$path" ]; then sudo cp -a --parents "$path" "$backup_dir"; fi
done
timedatectl show --property=Timezone --value | sudo tee "$backup_dir/timezone" > /dev/null
dpkg-query -W -f='${db:Status-Status}\n' unattended-upgrades 2>/dev/null | sudo tee "$backup_dir/unattended-upgrades-status" > /dev/null
systemctl show --property=TimersCalendar --property=RandomizedDelayUSec apt-daily.timer apt-daily-upgrade.timer \
  | sed 's/ ; next_elapse=[^}]*//' | sudo tee "$backup_dir/timers.txt" > /dev/null
sudo find "$backup_dir" -mindepth 1 | sort
echo "$backup_dir"
```

最後に表示されたディレクトリ名は、切り戻しで使うので控えておきます。`find` の結果には、変更前から存在したファイルだけが `etc/...` として並びます。

### タイムゾーンの確認

`Automatic-Reboot-Time` はサーバーのローカル時刻で解釈されます。`Time zone` が `Asia/Tokyo` でなければ変更します。

```bash
timedatectl
sudo timedatectl set-timezone Asia/Tokyo
```

### 自動更新と自動再起動の設定

`unattended-upgrades` をインストールし、毎日のパッケージ一覧の更新と自動更新を有効にします。

```bash
sudo apt install -y unattended-upgrades
sudo tee /etc/apt/apt.conf.d/20auto-upgrades > /dev/null <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
```

自動再起動の設定は、パッケージが管理する `/etc/apt/apt.conf.d/50unattended-upgrades` を編集せず、後から読み込まれる別ファイルに書きます。

```bash
sudo tee /etc/apt/apt.conf.d/52dailygreen-unattended-upgrades > /dev/null <<'EOF'
// dailygreen: 自動更新で再起動が必要になったら、ログイン中のユーザーがいても 04:00 に再起動する。
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-WithUsers "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:00";
EOF
```

更新の取り込みは既定では毎日 06:00〜07:00 に動くため、03:00 に取り込み、必要ならその夜の 04:00 に再起動されるよう timer の時刻を変えます。`apt-daily.timer` がパッケージ一覧を更新し、`apt-daily-upgrade.timer` が更新を取り込むので、一覧の更新を 02:30 に、取り込みを 03:00 にします。パッケージが管理する timer ファイルは編集せず、systemd の drop-in で上書きします。時刻にはタイムゾーンを明記し、サーバーのタイムゾーン設定に左右されないようにします（自動再起動の 04:00 はサーバーのローカル時刻なので、前述のタイムゾーン確認も必要です）。

```bash
sudo mkdir -p /etc/systemd/system/apt-daily.timer.d /etc/systemd/system/apt-daily-upgrade.timer.d
sudo tee /etc/systemd/system/apt-daily.timer.d/dailygreen.conf > /dev/null <<'EOF'
# dailygreen: パッケージ一覧を毎日 02:30〜02:40（JST）に更新する。
[Timer]
OnCalendar=
OnCalendar=*-*-* 02:30 Asia/Tokyo
RandomizedDelaySec=10m
EOF
sudo tee /etc/systemd/system/apt-daily-upgrade.timer.d/dailygreen.conf > /dev/null <<'EOF'
# dailygreen: 更新を毎日 03:00（JST）に取り込み、再起動が必要なら 04:00 に再起動する。
[Timer]
OnCalendar=
OnCalendar=*-*-* 03:00 Asia/Tokyo
RandomizedDelaySec=0
EOF
sudo systemctl daemon-reload
sudo systemctl restart apt-daily.timer apt-daily-upgrade.timer
```

空の `OnCalendar=` は既定の時刻を消すための行です。消さないと既定の時刻と両方で動きます。サーバーの電源が切れていて 03:00 を過ぎた場合は、次の起動後に取り込みが実行されます。

設定値を確認します。

```bash
apt-config dump | grep -E '^(APT::Periodic::(Update-Package-Lists|Unattended-Upgrade)|Unattended-Upgrade::(Automatic-Reboot|Allowed-Origins))'
sudo unattended-upgrade --dry-run --debug 2>&1 | grep -E 'Allowed origins|o=Docker'
systemctl list-timers apt-daily.timer apt-daily-upgrade.timer
```

- `apt-config dump` で `Update-Package-Lists "1"`、`Unattended-Upgrade "1"`、`Automatic-Reboot "true"`、`Automatic-Reboot-Time "04:00"` が表示されること
- `--dry-run` の `Allowed origins are:` が Ubuntu の `<codename>`、`<codename>-security` と ESM だけで、Docker のリポジトリが `Marking not allowed ... o=Docker` と表示されること
- `list-timers` の `NEXT` が、`apt-daily.timer` は 02:30〜02:40、`apt-daily-upgrade.timer` は 03:00（どちらも JST）になっていること

03:00 の取り込みで `/var/run/reboot-required` が見つかると、同じ夜の 04:00 に再起動が予約されます。予約された再起動は `/run/systemd/shutdown/scheduled` に記録され、実行の記録はログで確認できます。

```bash
ls /var/run/reboot-required
cat /run/systemd/shutdown/scheduled
sudo grep -E 'Found /var/run/reboot-required|Packages that will be upgraded' /var/log/unattended-upgrades/unattended-upgrades.log
```

### Docker の自動起動の確認

どちらも `enabled` と表示されることを確認します。`disabled` の場合は有効にします。

```bash
systemctl is-enabled docker containerd
sudo systemctl enable docker containerd
```

各コンテナの restart ポリシーを確認します。`migrate` だけが `no`、ほかはすべて `unless-stopped` になっていれば、再起動後に Docker がコンテナを戻します。restart ポリシーを変えたコミットをデプロイすると、`up -d` で対象のコンテナが作り直されます（DB のデータは volume に残ります）。

```bash
cd ~/dailygreen
docker inspect --format '{{.Name}} {{.HostConfig.RestartPolicy.Name}}' \
  $(docker compose -f compose.server.yml --env-file web-app/.env ps -aq)
```

`unless-stopped` のコンテナを `docker compose stop` などで手動停止すると、サーバーを再起動しても止まったままです。戻すときは `docker compose -f compose.server.yml --env-file web-app/.env up -d` を実行します。

### 再起動後の確認

設定後に一度手動で再起動し、ログインや手作業なしでサービスが戻ることを確認します。

```bash
sudo reboot
```

再接続後に実行します。

```bash
cd ~/dailygreen
docker compose -f compose.server.yml --env-file web-app/.env ps -a
curl -sS -o /dev/null -w '%{http_code}\n' https://<DOMAIN>/health/ready
```

`migrate` 以外の全サービスが稼働し、`db` が `healthy` で、`/health/ready` が `200` を返すことを確認します。再起動時は Compose の `depends_on` の順序が効かないため、`web` が `db` より先に起動して少しの間 `/health/ready` が `503` を返すことがあります。DB の起動後は `web` が自力で回復するので、1分ほど待ってから確認してください。ブラウザで `https://<DOMAIN>/` が表示されることも確認します。

### Docker の手動更新

Docker は自動更新しないため、定期的に手動で更新します。更新中はデーモンの再起動で全コンテナが一度止まり、restart ポリシーで戻ります。

```bash
sudo apt update
sudo apt install --only-upgrade -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
cd ~/dailygreen
docker compose -f compose.server.yml --env-file web-app/.env ps -a
curl -sS -o /dev/null -w '%{http_code}\n' https://<DOMAIN>/health/ready
```

### 自動更新設定の切り戻し

この章の自動更新・自動再起動の設定を外し、「変更前の設定のバックアップ」で控えた状態に戻します。`compose.server.yml` の restart ポリシーはリポジトリの変更なので、戻す場合はそのコミットを revert してデプロイします。

まず、控えのディレクトリを指定し、更新が実行中でないことを確認します。2つとも `inactive` になるまで待ってから次へ進みます。

```bash
backup_dir=/var/backups/dailygreen-auto-upgrades/<バックアップ時に表示されたディレクトリ名>
sudo find "$backup_dir" -mindepth 1 | sort
systemctl is-active apt-daily.service apt-daily-upgrade.service
```

この章で置いたファイルを消し、変更前から存在したファイルを控えから戻します。変更前になかったファイルは消えたままになります。

```bash
sudo rm -f \
  /etc/apt/apt.conf.d/20auto-upgrades \
  /etc/apt/apt.conf.d/52dailygreen-unattended-upgrades \
  /etc/systemd/system/apt-daily.timer.d/dailygreen.conf \
  /etc/systemd/system/apt-daily-upgrade.timer.d/dailygreen.conf
if [ -d "$backup_dir/etc" ]; then sudo cp -a "$backup_dir/etc/." /etc/; fi
for dir in /etc/systemd/system/apt-daily.timer.d /etc/systemd/system/apt-daily-upgrade.timer.d; do
  if [ -d "$dir" ]; then sudo rmdir --ignore-fail-on-non-empty "$dir"; fi
done
sudo systemctl daemon-reload
sudo systemctl restart apt-daily.timer apt-daily-upgrade.timer
```

設定を外しても、すでに予約された再起動は残ります。予約があれば取り消します。`/var/run/reboot-required` がある場合は再起動が必要な更新が入っているので、都合のよい時間に手動で再起動します。

```bash
cat /run/systemd/shutdown/scheduled
sudo shutdown -c
test ! -e /run/systemd/shutdown/scheduled && echo "再起動の予約はありません"
ls /var/run/reboot-required
```

タイムゾーンを変えていた場合は元に戻します。`unattended-upgrades` が変更前に入っていなかった場合（`unattended-upgrades-status` が `installed` でない場合）は、必要に応じて削除します。

```bash
cat "$backup_dir/timezone" "$backup_dir/unattended-upgrades-status"
sudo timedatectl set-timezone "$(cat "$backup_dir/timezone")"
sudo apt remove unattended-upgrades
```

切り戻せたことを確認します。

```bash
systemctl show --property=TimersCalendar --property=RandomizedDelayUSec apt-daily.timer apt-daily-upgrade.timer \
  | sed 's/ ; next_elapse=[^}]*//' | diff "$backup_dir/timers.txt" - && echo "timer は変更前と同じです"
systemctl cat apt-daily.timer apt-daily-upgrade.timer | grep -n dailygreen || echo "dailygreen の timer 設定は残っていません"
apt-config dump | grep -E '^(APT::Periodic::(Update-Package-Lists|Unattended-Upgrade)|Unattended-Upgrade::Automatic-Reboot)'
test ! -e /run/systemd/shutdown/scheduled && echo "再起動の予約はありません"
timedatectl
```

- `diff` の結果が空で、timer の時刻が変更前と同じであること
- `systemctl cat` に `dailygreen` の行が出ないこと
- `apt-config dump` の値が変更前と同じで、`Automatic-Reboot "true"` が出ないこと（変更前に設定していた場合を除く）
- 再起動の予約がなく、タイムゾーンが変更前と同じであること

## アプリの更新

初回セットアップ後は、サーバー上で次を実行します。GitHub CLI (`gh`) のインストールと、このリポジトリのActions実行結果を読み取れる認証 (`gh auth login`) が必要です。`flock` はUbuntuの `util-linux` に含まれます。

```bash
cd ~/dailygreen
bash scripts/deploy-server.sh
```

スクリプトは `origin/main` の先頭SHAを確認し、そのSHAに対するpushイベントの `ci.yml` の最新実行が完了・成功している場合だけ、そのコミットをfetchしてdetached HEADへ切り替えます。確認後にmainが更新されても、デプロイ対象のSHAは変えません。CIが未実行・実行中・失敗の場合や、GitHubへの問い合わせに失敗した場合は更新しません。

続いて `compose.server.yml` と `web-app/.env` を指定して、構成検証 (`config --quiet`) と `up -d --build`、状態表示 (`ps -a`) を実行します。DBのhealthy確認とmigration成功後にWebを起動する順序はComposeの定義に従います。完了後は「10. 動作確認」の項目でアプリの応答を確認してください。自動ロールバックは行いません。

追跡対象ファイルの変更や未追跡ファイルがある場合は停止します。Git ignoredの `.env` は維持します。同じcloneでの同時実行はロックで防ぎます。既存のサーバーへこのスクリプトを導入する際は、先にスクリプトを含むコミットを取得してください。`main` でもpush時のCIが実行されるworkflowが必要です。

## 障害時の切り戻し

Tailscale SSH で接続できなくなった場合は、サーバーのローカルコンソールから `tailscale status`、`sudo systemctl status tailscaled`、tailnet の access policy を確認します。復旧のため一時的に通常の SSH を再度許可する場合は、ルーターで port forwarding せず、信頼できる LAN 内からだけ接続して作業完了後に `sudo ufw delete allow 22/tcp` で閉じます。

Compose の状態確認:

```bash
docker compose -f compose.server.yml --env-file web-app/.env ps -a
docker compose -f compose.server.yml --env-file web-app/.env logs --tail=200
```

## 公開時の注意

- UFW でインターネットからの inbound 接続を許可せず、SSH は Tailscale SSH だけを使用します。
- サーバー用Composeでは、DB（5432）、Web（3000）、Nginx（80）のいずれもホストへpublishしません。
- ルーターで22/80/443/5432番を port forwarding しません。公開通信は `cloudflared` が開始する outbound tunnel だけを使用します。
- tunnel token が漏えいした場合は Cloudflare dashboard で token を rotateし、`/etc/dailygreen/cloudflared.env` を更新して `cloudflared` service を再作成します。
- `docker compose -f compose.server.yml down -v` は PostgreSQL のデータボリュームを削除するため、本番では実行しません。
