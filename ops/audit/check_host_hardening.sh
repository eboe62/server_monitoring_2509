#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------
# Propósito:
#     Verificar que el host cumple la política de host hardening antes de dar por bueno un despliegue.
#
# Rol dentro de la arquitectura:
#     Es el control final de make deploy: un host sin endurecer hace fallar los tests del Makefile en cascada.
#
# Entradas principales:
#     Crontabs del host, contenedores listados por ops/runtime_containers.sh (docker inspect), estado y reglas
#     de fail2ban y UFW, swap, registro de salidas (monitoring-egress) y ficheros de ops/host/ instalados por
#     make host-apply.
#
# Salidas principales:
#     Mensajes de consola con FAIL/WARN/INFO/OK y código de salida 0/1.
#
# Relación con otros componentes:
#     Se invoca desde Makefile (audit-host-hardening, último paso de deploy).
#
# Relación con la gobernanza:
#     Valida ADR-0016 (P1 portabilidad: nada del proyecto en el cron del host; P2 límites de recursos,
#     fail2ban y UFW) y ADR-0012.
#
# Observaciones:
#     Solo lectura. No necesita root: el crontab de root y las reglas de UFW se leen con sudo -n, permitido
#     sin contraseña solo para esas dos órdenes (ops/host/sudoers/monitoring-audit); si falta, WARN.
# ------------------------------------------------------------

# ==========================================
# Host Hardening Audit (ADR-0016)
# FAIL = el host no cumple la política
# WARN = comprobación no concluyente
# ==========================================

EXIT_CODE=0
REPO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

info() {
  echo "[INFO] $*"
}
ok() {
  echo "[OK] $*"
}
warn() {
  echo "[WARN] $*"
}
fail() {
  echo "[FAIL] $*"
  EXIT_CODE=1
}

# Entradas del proyecto: rutas del repo, docker compose, make o módulos Python del proyecto
PROJECT_PATTERN="${REPO_DIR}|monitoring|docker compose|docker-compose|make |python3 -m "

check_cron_source() {
  local label="$1"
  local content="$2"
  local hits

  hits=$(echo "$content" | grep -vE '^[[:space:]]*(#|$)' | grep -E "$PROJECT_PATTERN" || true)
  if [ -n "$hits" ]; then
    fail "${label} contiene tareas del proyecto (ADR-0016 P1):"
    echo "$hits" | sed 's/^/       /'
  else
    ok "${label} sin tareas del proyecto"
  fi
}

# ==========================================
# [1] Cron del host (P1)
# ==========================================

echo "[1] Cron del host"

check_cron_source "crontab de $(id -un)" "$(crontab -l 2>/dev/null || true)"

# sudo -n: sin contraseña solo para esta consulta (ops/host/sudoers/monitoring-audit, make host-apply)
if [ "$(id -u)" -eq 0 ]; then
  : # ya comprobado arriba
elif root_cron=$(sudo -n crontab -l -u root 2>&1); then
  check_cron_source "crontab de root" "$root_cron"
elif echo "$root_cron" | grep -q '^no crontab for root'; then
  ok "crontab de root vacío"
else
  warn "crontab de root no comprobado (falta /etc/sudoers.d/monitoring-audit: make host-apply)"
fi

for f in /etc/crontab /etc/cron.d/*; do
  [ -f "$f" ] || continue
  check_cron_source "$f" "$(cat "$f" 2>/dev/null || true)"
done

# ==========================================
# [2] Límites de recursos de los contenedores del proyecto (P2)
# ==========================================

echo "[2] Límites de CPU y memoria"

if ! running=$(docker ps --format '{{.Names}}' 2>/dev/null); then
  fail "docker no disponible: no se pueden comprobar los límites"
  running=""
fi

for c in $(bash "${REPO_DIR}/ops/runtime_containers.sh" list); do
  if ! echo "$running" | grep -q "^${c}$"; then
    info "${c} no está en ejecución; se omite"
    continue
  fi

  mem=$(docker inspect --format '{{.HostConfig.Memory}}' "$c")
  cpus=$(docker inspect --format '{{.HostConfig.NanoCpus}}' "$c")

  if [ "$mem" -eq 0 ] || [ "$cpus" -eq 0 ]; then
    fail "${c} sin límites (Memory=${mem}, NanoCpus=${cpus}); declararlos en deploy.resources.limits"
  else
    ok "${c} con límites (Memory=$((mem / 1024 / 1024))M, CPUs=$(awk "BEGIN { printf \"%.2f\", ${cpus} / 1000000000 }"))"
  fi
done

# ==========================================
# [3] fail2ban y UFW (P2)
# ==========================================

echo "[3] fail2ban y UFW"

if systemctl is-active --quiet fail2ban 2>/dev/null; then
  ok "fail2ban activo"
else
  fail "fail2ban no activo"
fi

if grep -qE '^ENABLED=yes' /etc/ufw/ufw.conf 2>/dev/null && systemctl is-active --quiet ufw 2>/dev/null; then
  ok "UFW activo"
else
  fail "UFW no activo (/etc/ufw/ufw.conf ENABLED=yes y servicio ufw)"
fi

# Solo SSH abierto al público (ADR-0014). Se muestra solo el puerto, nunca el origen (IPs).
if [ "$(id -u)" -eq 0 ]; then
  ufw_rules=$(ufw status 2>/dev/null || true)
else
  ufw_rules=$(sudo -n ufw status 2>/dev/null || true)
fi
if echo "$ufw_rules" | grep -q '^Status: active'; then
  extra=$(echo "$ufw_rules" | grep -v ' OUT ' | sed -nE 's/^([^ ]+).* (ALLOW|LIMIT)( IN)? .*/\1/p' |
    grep -vxE '22/tcp|OpenSSH' | sort -u | tr '\n' ' ' || true)
  if [ -n "$extra" ]; then
    fail "UFW abre más que SSH: ${extra}(ADR-0014; make host-apply los cierra)"
  else
    ok "UFW abre solo 22/tcp"
  fi
else
  warn "reglas de UFW no comprobadas (falta /etc/sudoers.d/monitoring-audit: make host-apply)"
fi

# ==========================================
# [4] Configuración versionada del host (regla 5) y swap
# ==========================================
# Lo instalado por make host-apply debe coincidir con el repositorio. Los ficheros son legibles sin root.

echo "[4] Configuración versionada del host (make host-apply)"

while IFS='|' read -r src dst; do
  if [ ! -f "$dst" ]; then
    fail "${dst} no instalado: ejecutar make host-apply"
  elif cmp -s "${REPO_DIR}/${src}" "$dst"; then
    ok "${dst} coincide con ${src}"
  else
    fail "${dst} difiere de ${src}: ejecutar make host-apply"
  fi
done <<'EOF'
ops/host/fail2ban/monitoring.local|/etc/fail2ban/jail.d/monitoring.local
ops/host/ssh/10-monitoring.conf|/etc/ssh/sshd_config.d/10-monitoring.conf
ops/host/sysctl/99-monitoring.conf|/etc/sysctl.d/99-monitoring.conf
ops/host/nftables/monitoring-egress.nft|/etc/monitoring/egress.nft
ops/host/systemd/monitoring-egress.service|/etc/systemd/system/monitoring-egress.service
EOF

# Registro de conexiones salientes de los contenedores (ADR-0023)
if systemctl is-active --quiet monitoring-egress 2>/dev/null; then
  ok "registro de salidas de contenedores activo (monitoring-egress)"
else
  fail "servicio monitoring-egress no activo: ejecutar make host-apply"
fi

if grep -q '^/swapfile[[:space:]]' /proc/swaps 2>/dev/null; then
  ok "swap /swapfile activo"
else
  fail "swap /swapfile no activo: ejecutar make host-apply"
fi
if [ "$(cat /proc/sys/vm/swappiness 2>/dev/null)" = "10" ]; then
  ok "vm.swappiness = 10"
else
  fail "vm.swappiness = $(cat /proc/sys/vm/swappiness 2>/dev/null) (esperado 10): ejecutar make host-apply"
fi

if [ "$EXIT_CODE" -eq 0 ]; then
  echo "[OK] host hardening conforme (ADR-0016)"
else
  echo "[FAIL] host hardening no conforme (ADR-0016)"
fi

exit "$EXIT_CODE"
