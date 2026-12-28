#!/usr/bin/env bash
#
# zbx-grafana-install.sh
# Instala Zabbix e/ou Grafana na versão estável mais recente.
# Distribuições: Debian, Ubuntu, RHEL/Rocky/AlmaLinux/Oracle/CentOS Stream.
# Bancos do Zabbix: MySQL (MariaDB) ou PostgreSQL.
#
# Uso interativo:   sudo ./zbx-grafana-install.sh
# Uso automatizado: sudo ./zbx-grafana-install.sh -c both -d postgres -y
#
set -Eeuo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive

LOG=/var/log/zbx-grafana-install.log
CRED=/root/zbx-grafana-credentials.txt
COMPONENT=""      # zabbix | grafana | both
DB=""             # mysql | postgres
TRACK="latest"    # latest | lts
PLUGIN=""         # yes | no
ASSUME_YES=0
ZBX_VERSION="${ZBX_VERSION:-}"   # permite forçar, ex.: ZBX_VERSION=7.0

c_info=$'\e[1;34m'; c_ok=$'\e[1;32m'; c_err=$'\e[1;31m'; c_off=$'\e[0m'
info() { echo "${c_info}[*]${c_off} $*"; }
ok()   { echo "${c_ok}[ok]${c_off} $*"; }
die()  { echo "${c_err}[erro]${c_off} $*" >&2; exit 1; }
trap 'die "Falha na linha $LINENO. Veja o log: $LOG"' ERR

usage() {
  cat <<EOF
Uso: $0 [opções]
  -c, --component zabbix|grafana|both   O que instalar
  -d, --db mysql|postgres               Banco do Zabbix
      --lts                             Zabbix: usar a última versão LTS (padrão: a mais recente estável)
      --plugin                          Grafana: instalar o plugin do Zabbix
      --no-plugin                       Grafana: não instalar o plugin
  -y, --yes                             Não pedir confirmação
  -h, --help                            Esta ajuda
Variável opcional: ZBX_VERSION=7.0 força uma versão do Zabbix.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -c|--component) COMPONENT="${2:-}"; shift 2 ;;
    -d|--db)        DB="${2:-}"; shift 2 ;;
    --lts)          TRACK="lts"; shift ;;
    --plugin)       PLUGIN="yes"; shift ;;
    --no-plugin)    PLUGIN="no"; shift ;;
    -y|--yes)       ASSUME_YES=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *) usage; die "Opção desconhecida: $1" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "Execute como root (sudo ou su)."
mkdir -p "$(dirname "$LOG")"; : >>"$LOG"
exec > >(tee -a "$LOG") 2>&1

# ---------------------------------------------------------------- distro
detect_distro() {
  [ -r /etc/os-release ] || die "/etc/os-release não encontrado."
  . /etc/os-release
  OS_ID="${ID:-}"; OS_VER="${VERSION_ID:-}"; OS_NAME="${PRETTY_NAME:-$OS_ID}"
  local like=" ${ID_LIKE:-} $OS_ID "
  case "$OS_ID" in
    debian) FAMILY=deb; ZPATH=debian; ZVER="${OS_VER%%.*}" ;;
    ubuntu) FAMILY=deb; ZPATH=ubuntu; ZVER="$OS_VER" ;;
    rhel|rocky|almalinux|centos|ol) FAMILY=rpm; ZPATH=rhel; ZVER="${OS_VER%%.*}" ;;
    *)
      if   [[ "$like" == *" debian "* || "$like" == *" ubuntu "* ]]; then FAMILY=deb; ZPATH=debian; ZVER="${OS_VER%%.*}"
      elif [[ "$like" == *" rhel "*   || "$like" == *" fedora "* ]];  then FAMILY=rpm; ZPATH=rhel;   ZVER="${OS_VER%%.*}"
      else die "Distribuição não suportada: $OS_NAME"; fi ;;
  esac
  [ "$FAMILY" = rpm ] && PKG=$(command -v dnf || command -v yum)
  ARCH=$(uname -m)
  info "Sistema detectado: $OS_NAME (família $FAMILY)"
}

pkg_update()  { if [ "$FAMILY" = deb ]; then apt-get update -qq; else "$PKG" makecache -q; fi; }
pkg_install() { if [ "$FAMILY" = deb ]; then apt-get install -y -qq "$@"; else "$PKG" install -y -q "$@"; fi; }

# ---------------------------------------------------------------- pré-requisitos
ensure_prereqs() {
  info "Verificando pré-requisitos..."
  local missing=() cmd
  # comando -> pacote (nomes iguais em deb e rpm, exceto onde indicado)
  for cmd in curl wget openssl gpg awk zcat tar sed grep hostname; do
    command -v "$cmd" >/dev/null 2>&1 && continue
    case "$cmd" in
      gpg)      [ "$FAMILY" = deb ] && missing+=(gnupg) || missing+=(gnupg2) ;;
      awk)      missing+=(gawk) ;;
      zcat)     missing+=(gzip) ;;
      hostname) missing+=(hostname) ;;
      *)        missing+=("$cmd") ;;
    esac
  done
  if [ "$FAMILY" = deb ]; then
    dpkg -s ca-certificates >/dev/null 2>&1 || missing+=(ca-certificates)
    dpkg -s apt-transport-https >/dev/null 2>&1 || missing+=(apt-transport-https)
  else
    rpm -q ca-certificates >/dev/null 2>&1 || missing+=(ca-certificates)
  fi
  if [ "${#missing[@]}" -gt 0 ]; then
    info "Instalando: ${missing[*]}"
    pkg_update
    pkg_install "${missing[@]}"
  fi
  ok "Pré-requisitos presentes."
}
# ---------------------------------------------------------------- menu
ask_menu() {
  if [ -z "$COMPONENT" ]; then
    echo; echo "O que deseja instalar?"
    echo "  1) Somente Zabbix"; echo "  2) Somente Grafana"; echo "  3) Zabbix e Grafana"
    local n; read -rp "Opção [3]: " n
    case "${n:-3}" in 1) COMPONENT=zabbix;; 2) COMPONENT=grafana;; 3) COMPONENT=both;; *) die "Opção inválida.";; esac
  fi
  case "$COMPONENT" in zabbix|grafana|both) ;; *) die "Componente inválido: $COMPONENT";; esac

  if [ "$COMPONENT" != grafana ] && [ -z "$DB" ]; then
    echo; echo "Banco de dados do Zabbix:"
    echo "  1) MySQL (MariaDB)"; echo "  2) PostgreSQL"
    local n; read -rp "Opção [1]: " n
    case "${n:-1}" in 1) DB=mysql;; 2) DB=postgres;; *) die "Opção inválida.";; esac
  fi
  [ "$COMPONENT" = grafana ] || case "$DB" in mysql|postgres) ;; *) die "Banco inválido: $DB";; esac

  if [ "$COMPONENT" = both ] && [ -z "$PLUGIN" ]; then
    if [ "$ASSUME_YES" -eq 1 ]; then PLUGIN=yes
    else local a; read -rp "Instalar o plugin do Zabbix no Grafana? [S/n]: " a
      case "${a:-S}" in [sS]*) PLUGIN=yes;; *) PLUGIN=no;; esac; fi
  fi
}

# ---------------------------------------------------------------- credenciais
load_or_gen() { # nome
  local v; v=$(grep -s "^$1=" "$CRED" | cut -d= -f2- || true)
  [ -n "$v" ] || { v=$(openssl rand -hex 12); echo "$1=$v" >>"$CRED"; chmod 600 "$CRED"; }
  echo "$v"
}

# ---------------------------------------------------------------- Zabbix: versão
zbx_listing() { # versão -> URL do diretório com o pacote release
  if [ "$FAMILY" = deb ]; then echo "https://repo.zabbix.com/zabbix/$1/release/$ZPATH/pool/main/z/zabbix-release/"
  else echo "https://repo.zabbix.com/zabbix/$1/release/rhel/$ZVER/noarch/"; fi
}
zbx_has_stable_release() { # versão: existe pacote release final (revisão >= 1, não 0.x) para esta distro
  local list pat
  list=$(curl -fsSL "$(zbx_listing "$1")" 2>/dev/null) || return 1
  if [ "$FAMILY" = deb ]; then pat="zabbix-release_$1-[1-9][0-9]*(\+|%2B)$ZPATH$ZVER""_all\.deb"
  else pat="zabbix-release-$1-[1-9][0-9]*\.el$ZVER\.noarch\.rpm"; fi
  grep -Eq "$pat" <<<"$list"
}
zbx_pick_version() {
  if [ -n "$ZBX_VERSION" ]; then zbx_has_stable_release "$ZBX_VERSION" || die "Zabbix $ZBX_VERSION não tem pacote para $OS_NAME."; return; fi
  local v
  for v in $(curl -fsSL https://repo.zabbix.com/zabbix/ | grep -oE 'href="[0-9]+\.[0-9]+/"' | grep -oE '[0-9]+\.[0-9]+' | sort -Vr -u); do
    [ "$TRACK" = lts ] && [ "${v#*.}" != 0 ] && continue
    if zbx_has_stable_release "$v"; then ZBX_VERSION="$v"; return; fi
  done
  die "Nenhuma versão estável do Zabbix encontrada para $OS_NAME."
}

# ---------------------------------------------------------------- Zabbix: instalação
install_zabbix() {
  zbx_pick_version
  info "Zabbix: versão selecionada $ZBX_VERSION ($TRACK), banco $DB"
  local tmp; tmp=$(mktemp -d)
  if [ "$FAMILY" = deb ]; then
    pkg_update; pkg_install wget ca-certificates openssl
    wget -q -P "$tmp" "https://repo.zabbix.com/zabbix/$ZBX_VERSION/release/$ZPATH/pool/main/z/zabbix-release/zabbix-release_latest_$ZBX_VERSION+$ZPATH$ZVER""_all.deb"
    dpkg -i "$tmp"/zabbix-release_*.deb
    pkg_update
  else
    pkg_install ca-certificates openssl
    rpm -Uvh --force "https://repo.zabbix.com/zabbix/$ZBX_VERSION/release/rhel/$ZVER/noarch/zabbix-release-latest-$ZBX_VERSION.el$ZVER.noarch.rpm"
    # evita que o EPEL sobreponha os pacotes do Zabbix
    [ -f /etc/yum.repos.d/epel.repo ] && ! grep -q 'excludepkgs=zabbix' /etc/yum.repos.d/epel.repo \
      && sed -i '/^\[epel\]/a excludepkgs=zabbix*' /etc/yum.repos.d/epel.repo
    "$PKG" clean all -q
  fi
  rm -rf "$tmp"

  local DBPASS; DBPASS=$(load_or_gen ZABBIX_DB_PASSWORD)
  local dbsuf web
  if [ "$DB" = mysql ]; then dbsuf=mysql; else dbsuf=pgsql; fi

  # banco
  if [ "$DB" = mysql ]; then
    pkg_install mariadb-server; systemctl enable --now mariadb
  else
    if [ "$FAMILY" = deb ]; then pkg_install postgresql
    else pkg_install postgresql-server; [ -d /var/lib/pgsql/data/base ] || postgresql-setup --initdb
      sed -i -E 's/^(host\s+all\s+all\s+(127\.0\.0\.1\/32|::1\/128)\s+)(ident|peer)/\1scram-sha-256/' /var/lib/pgsql/data/pg_hba.conf
    fi
    systemctl enable --now postgresql; systemctl restart postgresql
  fi

  # pacotes Zabbix
  if [ "$FAMILY" = deb ]; then
    pkg_install "zabbix-server-$dbsuf" zabbix-frontend-php zabbix-apache-conf zabbix-sql-scripts zabbix-agent2
    web=www-data; WEBSVC=apache2
  else
    pkg_install "zabbix-server-$dbsuf" "zabbix-web-$dbsuf" zabbix-apache-conf zabbix-sql-scripts zabbix-selinux-policy zabbix-agent2 httpd
    web=apache; WEBSVC=httpd
  fi

  # esquema
  if [ "$DB" = mysql ]; then
    mysql -uroot <<SQL
CREATE DATABASE IF NOT EXISTS zabbix CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;
CREATE USER IF NOT EXISTS 'zabbix'@'localhost' IDENTIFIED BY '${DBPASS}';
ALTER USER 'zabbix'@'localhost' IDENTIFIED BY '${DBPASS}';
GRANT ALL PRIVILEGES ON zabbix.* TO 'zabbix'@'localhost';
SET GLOBAL log_bin_trust_function_creators = 1;
SQL
    if [ "$(mysql -uroot -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='zabbix'")" = 0 ]; then
      info "Importando esquema (pode levar alguns minutos)..."
      zcat /usr/share/zabbix/sql-scripts/mysql/server.sql.gz | mysql --default-character-set=utf8mb4 -uzabbix -p"$DBPASS" zabbix
    fi
    mysql -uroot -e "SET GLOBAL log_bin_trust_function_creators = 0;"
    DBTYPE=MYSQL; DBHOST=localhost; DBPORT=0
  else
    local PSQL="runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q"
    $PSQL -tAc "SELECT 1 FROM pg_roles WHERE rolname='zabbix'" | grep -q 1 \
      && $PSQL -c "ALTER ROLE zabbix WITH LOGIN PASSWORD '${DBPASS}'" \
      || $PSQL -c "CREATE ROLE zabbix WITH LOGIN PASSWORD '${DBPASS}'"
    $PSQL -tAc "SELECT 1 FROM pg_database WHERE datname='zabbix'" | grep -q 1 \
      || runuser -u postgres -- createdb -O zabbix -E UTF8 -T template0 zabbix
    if [ "$(PGPASSWORD=$DBPASS psql -h 127.0.0.1 -U zabbix -d zabbix -tAc "SELECT count(*) FROM information_schema.tables WHERE table_schema='public'")" = 0 ]; then
      info "Importando esquema (pode levar alguns minutos)..."
      zcat /usr/share/zabbix/sql-scripts/postgresql/server.sql.gz | PGPASSWORD=$DBPASS psql -h 127.0.0.1 -U zabbix -d zabbix -v ON_ERROR_STOP=1 -q
    fi
    DBTYPE=POSTGRESQL; DBHOST=127.0.0.1; DBPORT=5432
  fi

  # configuração do server
  local conf=/etc/zabbix/zabbix_server.conf
  sed -i -E "s|^#?\s*DBPassword=.*|DBPassword=${DBPASS}|" "$conf"
  sed -i -E "s|^#?\s*DBHost=.*|DBHost=${DBHOST}|" "$conf"
  grep -q '^DBHost=' "$conf" || echo "DBHost=${DBHOST}" >>"$conf"

  # frontend pré-configurado (dispensa o assistente web)
  mkdir -p /etc/zabbix/web
  cat >/etc/zabbix/web/zabbix.conf.php <<PHP
<?php
\$DB['TYPE']        = '${DBTYPE}';
\$DB['SERVER']      = '${DBHOST}';
\$DB['PORT']        = '${DBPORT}';
\$DB['DATABASE']    = 'zabbix';
\$DB['USER']        = 'zabbix';
\$DB['PASSWORD']    = '${DBPASS}';
\$DB['SCHEMA']      = '';
\$DB['ENCRYPTION']  = false;
\$DB['KEY_FILE']    = '';
\$DB['CERT_FILE']   = '';
\$DB['CA_FILE']     = '';
\$DB['VERIFY_HOST'] = false;
\$DB['CIPHER_LIST'] = '';
\$DB['VAULT']       = '';
\$DB['VAULT_URL']   = '';
\$DB['VAULT_DB_PATH']   = '';
\$DB['VAULT_TOKEN']     = '';
\$DB['VAULT_CERT_FILE'] = '';
\$DB['VAULT_KEY_FILE']  = '';
\$DB['DOUBLE_IEEE754']  = true;
\$ZBX_SERVER      = 'localhost';
\$ZBX_SERVER_PORT = '10051';
\$ZBX_SERVER_NAME = '';
\$IMAGE_FORMAT_DEFAULT = IMAGE_FORMAT_PNG;
PHP
  chown "$web":"$web" /etc/zabbix/web/zabbix.conf.php; chmod 640 /etc/zabbix/web/zabbix.conf.php

  if [ "$FAMILY" = rpm ] && command -v setsebool >/dev/null; then
    setsebool -P httpd_can_network_connect on || true
    setsebool -P httpd_can_network_connect_db on || true
    setsebool -P zabbix_can_network on || true
  fi

  systemctl enable "$WEBSVC" zabbix-server zabbix-agent2
  systemctl restart "$WEBSVC" zabbix-server zabbix-agent2
  open_ports 80/tcp 10051/tcp
  ZBX_INSTALLED=1
  ok "Zabbix $ZBX_VERSION instalado."
}

# ---------------------------------------------------------------- Grafana
install_grafana() {
  info "Grafana: instalando a versão estável mais recente (OSS)"
  if [ "$FAMILY" = deb ]; then
    pkg_install wget gpg ca-certificates apt-transport-https
    mkdir -p /etc/apt/keyrings
    wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/grafana.gpg
    echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" >/etc/apt/sources.list.d/grafana.list
    pkg_update
  else
    cat >/etc/yum.repos.d/grafana.repo <<'REPO'
[grafana]
name=grafana
baseurl=https://rpm.grafana.com
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=https://rpm.grafana.com/gpg.key
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
REPO
  fi
  pkg_install grafana
  if [ "${PLUGIN:-no}" = yes ]; then
    info "Instalando o plugin alexanderzobnin-zabbix-app"
    grafana cli plugins install alexanderzobnin-zabbix-app || true
    # habilita o plugin sem passos manuais
    mkdir -p /etc/grafana/provisioning/plugins
    cat >/etc/grafana/provisioning/plugins/zabbix.yaml <<'YML'
apiVersion: 1
apps:
  - type: alexanderzobnin-zabbix-app
    disabled: false
YML
  fi
  systemctl daemon-reload
  systemctl enable grafana-server
  systemctl restart grafana-server
  open_ports 3000/tcp
  GRAF_INSTALLED=1
  ok "Grafana instalado."
}

# ---------------------------------------------------------------- firewall
open_ports() {
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q 'Status: active'; then
    for p in "$@"; do ufw allow "$p" >/dev/null; done
  elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    for p in "$@"; do firewall-cmd --permanent --add-port="$p" >/dev/null; done; firewall-cmd --reload >/dev/null
  fi
}

# ---------------------------------------------------------------- verificação / resumo
wait_http() { # url nome
  local i; for i in $(seq 1 30); do
    curl -fsL -o /dev/null "$1" 2>/dev/null && { ok "$2 respondendo em $1"; return 0; }; sleep 5
  done; echo "${c_err}[aviso]${c_off} $2 não respondeu em $1"; return 0
}
summary() {
  local ip; ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  echo; echo "================ RESUMO ================"
  if [ "${ZBX_INSTALLED:-0}" = 1 ]; then
    wait_http "http://127.0.0.1/zabbix/" "Zabbix"
    echo "Zabbix $ZBX_VERSION  ->  http://${ip}/zabbix   (login: Admin / zabbix, troque a senha)"
    echo "  Banco: $DB, usuário zabbix, senha em $CRED"
  fi
  if [ "${GRAF_INSTALLED:-0}" = 1 ]; then
    wait_http "http://127.0.0.1:3000/api/health" "Grafana"
    echo "Grafana $(grafana-server -v 2>&1 | grep -o "Version [0-9.]*")  ->  http://${ip}:3000   (login: admin / admin)"
    [ "${PLUGIN:-no}" = yes ] && echo "  Fonte de dados: URL http://localhost/zabbix/api_jsonrpc.php"
  fi
  echo "Log: $LOG"
}

# ---------------------------------------------------------------- main
detect_distro
ensure_prereqs
ask_menu
echo; info "Plano: componente=$COMPONENT${DB:+, banco=$DB}, Zabbix=$TRACK"
if [ "$ASSUME_YES" -ne 1 ]; then read -rp "Continuar? [S/n]: " a; case "${a:-S}" in [sS]*) ;; *) exit 0;; esac; fi
touch "$CRED"; chmod 600 "$CRED"
if [ "$COMPONENT" != grafana ]; then install_zabbix; fi
if [ "$COMPONENT" != zabbix ]; then install_grafana; fi
summary
