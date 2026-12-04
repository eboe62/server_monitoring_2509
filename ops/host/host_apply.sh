#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------
# Propósito:
#     Aplicar en el host la configuración versionada que Docker Compose no puede declarar (ADR-0016 regla 5).
#
# Rol dentro de la arquitectura:
#     Único camino para cambiar la seguridad del host. Se ejecuta a mano, con sudo, cuando cambia ops/host/;
#     no forma parte de make deploy porque pide contraseña.
#
# Entradas principales:
#     ops/host/fail2ban/monitoring.local, ops/host/ssh/10-monitoring.conf, ops/host/sysctl/99-monitoring.conf,
#     ops/host/sudoers/monitoring-audit, ops/host/nftables/monitoring-egress.nft y
#     ops/host/systemd/monitoring-egress.service. En UFW, solo SSH (22/tcp) queda abierto (ADR-0014).
#
# Salidas principales:
#     Ficheros en /etc (fail2ban, sshd, sysctl, sudoers, nftables y su servicio de systemd), /swapfile + su
#     línea en /etc/fstab, reglas de UFW,
#     copia de lo sustituido en /var/backups/host-apply/<fecha>/ y mensajes OK/FAIL. Código de salida 0/1.
#
# Relación con otros componentes:
#     Se invoca desde Makefile (host-apply). make audit-host-hardening comprueba en cada despliegue que lo
#     instalado coincide con el repositorio.
#
# Relación con la gobernanza:
#     ADR-0016 (host hardening: versionado, idempotente, aplicado por make), ADR-0014 (solo SSH abierto),
#     ADR-0023 (registro de las conexiones salientes de los contenedores).
#
# Observaciones:
#     Idempotente: lo que ya coincide con el repo no se toca.
#     Valida cada fichero antes de activarlo y, si no es válido, deja la versión anterior.
#     Solo añade ficheros propios; la única edición de un fichero de la distribución es la línea del swap en
#     /etc/fstab (con copia previa). No muestra IPs.
# ------------------------------------------------------------

REPO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
HOST_DIR="${REPO_DIR}/ops/host"
BACKUP_DIR="/var/backups/host-apply/$(date -u +%Y%m%d-%H%M%S)"

SWAP_FILE="/swapfile"
SWAP_SIZE="1G"

ok() {
  echo "[OK] $*"
}
fail() {
  echo "[FAIL] $*"
  exit 1
}

[ "$(id -u)" -eq 0 ] || fail "requiere root: ejecutar con make host-apply (usa sudo)"

backup() {
  mkdir -p "$BACKUP_DIR"
  cp -p "$1" "$BACKUP_DIR/"
  ok "copia de ${1} en ${BACKUP_DIR}/"
}

# Instala src en dst si difiere. Valida con el comando $4 (con la ruta instalada) y, si no es válido,
# restaura la versión anterior y termina. Devuelve 0 si instaló, 1 si ya coincidía.
install_checked() {
  local src="$1" dst="$2" mode="$3" validate="$4" prev=""

  if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
    ok "${dst} ya coincide con el repositorio"
    return 1
  fi
  if [ -f "$dst" ]; then
    backup "$dst"
    prev="${BACKUP_DIR}/$(basename "$dst")"
  fi
  install -m "$mode" -o root -g root "$src" "$dst"
  if ! $validate >/dev/null 2>&1; then
    $validate 2>&1 | tail -n 5 || true
    if [ -n "$prev" ]; then cp -p "$prev" "$dst"; else rm -f "$dst"; fi
    fail "${dst} no es válido: se deja como estaba"
  fi
  ok "${dst} instalado"
  return 0
}

# ==========================================
# fail2ban: jaulas sshd y recidive
# ==========================================

apply_fail2ban() {
  command -v fail2ban-client >/dev/null || fail "fail2ban no está instalado"

  # reload conserva los baneos en curso y no corta las sesiones SSH abiertas
  if install_checked "${HOST_DIR}/fail2ban/monitoring.local" /etc/fail2ban/jail.d/monitoring.local 0644 \
      "fail2ban-client -t"; then
    fail2ban-client reload >/dev/null
    ok "fail2ban recargado"
  fi

  local jail
  for jail in sshd recidive; do
    fail2ban-client status "$jail" >/dev/null 2>&1 || fail "fail2ban: la jaula ${jail} no está activa"
  done
  ok "fail2ban: sshd (bantime $(fail2ban-client get sshd bantime) s, findtime $(fail2ban-client get sshd findtime) s, maxretry $(fail2ban-client get sshd maxretry))"
  ok "fail2ban: recidive (bantime $(fail2ban-client get recidive bantime) s, findtime $(fail2ban-client get recidive findtime) s, maxretry $(fail2ban-client get recidive maxretry))"
}

# ==========================================
# SSH: sin entrada como root
# ==========================================

apply_ssh() {
  # sshd -t valida toda la configuración (incluido sshd_config.d); reload no corta las sesiones abiertas
  mkdir -p /run/sshd
  if install_checked "${HOST_DIR}/ssh/10-monitoring.conf" /etc/ssh/sshd_config.d/10-monitoring.conf 0644 \
      "sshd -t"; then
    if systemctl is-active --quiet ssh; then
      systemctl reload ssh
      ok "sshd recargado"
    fi
  fi
  sshd -T 2>/dev/null | grep -x 'permitrootlogin no' >/dev/null || fail "sshd: PermitRootLogin no está en 'no'"
  ok "sshd: PermitRootLogin no"
}

# ==========================================
# UFW: solo SSH abierto al público (ADR-0014); lo demás, por túnel SSH
# ==========================================

apply_ufw() {
  command -v ufw >/dev/null || fail "UFW no está instalado"
  ufw status | grep '^Status: active' >/dev/null || fail "UFW no está activo"

  # Primero se asegura SSH, para no cortar nunca el acceso. "OpenSSH" es el perfil de UFW para 22/tcp;
  # según el formato, ufw status escribe "ALLOW" o "ALLOW IN".
  ssh_open() {
    ufw status | grep -E '^(22/tcp|OpenSSH)( \([^)]*\))? +(ALLOW|LIMIT)( IN)? ' >/dev/null
  }
  if ! ssh_open; then
    ufw allow 22/tcp >/dev/null
    ok "UFW: abierto 22/tcp"
  fi

  # Reglas de entrada que no son SSH, de la última a la primera (los números cambian al borrar)
  local extra n to
  extra=$(ufw status numbered | grep -v ' OUT ' |
    sed -nE 's/^\[ *([0-9]+)\] +([^ ]+).* (ALLOW|LIMIT)( IN)? .*/\1 \2/p' | sort -rn)
  while read -r n to; do
    [ -n "$n" ] || continue
    case "$to" in 22/tcp | OpenSSH) continue ;; esac
    ufw --force delete "$n" >/dev/null
    ok "UFW: cerrada la regla ${to} (n.º ${n})"
  done <<< "$extra"

  ssh_open || fail "UFW: 22/tcp no quedó abierto"
  ok "UFW: abierto solo 22/tcp (IPv4 e IPv6)"
}

# ==========================================
# Swap de 1 GiB y swappiness 10
# ==========================================

apply_swap() {
  if swapon --show=NAME --noheadings | grep -x "$SWAP_FILE" >/dev/null; then
    ok "swap: ${SWAP_FILE} ya activo"
  else
    if [ ! -f "$SWAP_FILE" ]; then
      fallocate -l "$SWAP_SIZE" "$SWAP_FILE"
      chmod 600 "$SWAP_FILE"
      mkswap "$SWAP_FILE" >/dev/null
      ok "swap: creado ${SWAP_FILE} (${SWAP_SIZE})"
    fi
    swapon "$SWAP_FILE"
    ok "swap: ${SWAP_FILE} activado"
  fi

  if ! grep -qE "^${SWAP_FILE}[[:space:]]" /etc/fstab; then
    backup /etc/fstab
    printf '# swap del proyecto de monitorización (make host-apply)\n%s none swap sw 0 0\n' "$SWAP_FILE" >> /etc/fstab
    ok "swap: añadido a /etc/fstab (se activa en cada arranque)"
  fi

  install_checked "${HOST_DIR}/sysctl/99-monitoring.conf" /etc/sysctl.d/99-monitoring.conf 0644 \
    "sysctl -p /etc/sysctl.d/99-monitoring.conf" || true
  sysctl -q -p /etc/sysctl.d/99-monitoring.conf
  [ "$(cat /proc/sys/vm/swappiness)" = "10" ] || fail "swap: vm.swappiness no es 10"
  ok "swap: $(swapon --show=SIZE --noheadings "$SWAP_FILE" | tr -d ' ') activos, swappiness 10"
}

# ==========================================
# sudo sin contraseña solo para las consultas de la auditoría
# ==========================================

apply_sudoers() {
  local src="${HOST_DIR}/sudoers/monitoring-audit"
  # Se valida el fichero antes de copiarlo: un sudoers roto inutiliza sudo
  visudo -cf "$src" >/dev/null || fail "sudoers: ${src} no es válido"
  install_checked "$src" /etc/sudoers.d/monitoring-audit 0440 "visudo -c" || true
}

# ==========================================
# Registro de las conexiones salientes de los contenedores (ADR-0023)
# ==========================================

apply_egress() {
  local changed=0
  command -v nft >/dev/null || fail "nftables no está instalado"
  mkdir -p /etc/monitoring

  # nft -c comprueba la sintaxis sin cargar nada
  if install_checked "${HOST_DIR}/nftables/monitoring-egress.nft" /etc/monitoring/egress.nft 0644 \
      "nft -c -f /etc/monitoring/egress.nft"; then
    changed=1
  fi
  if install_checked "${HOST_DIR}/systemd/monitoring-egress.service" /etc/systemd/system/monitoring-egress.service 0644 \
      "test -s /etc/systemd/system/monitoring-egress.service"; then
    systemctl daemon-reload
    changed=1
  fi

  systemctl enable --quiet monitoring-egress
  if [ "$changed" -eq 1 ] || ! systemctl is-active --quiet monitoring-egress; then
    systemctl restart monitoring-egress
    ok "egress: servicio monitoring-egress (re)cargado"
  fi
  systemctl is-active --quiet monitoring-egress || fail "egress: el servicio monitoring-egress no está activo"
  nft list table inet monitoring_egress >/dev/null 2>&1 || fail "egress: falta la tabla inet monitoring_egress"
  ok "egress: registro de conexiones salientes activo (solo registra, no bloquea)"
}

echo "=== HOST APPLY (ADR-0016) ==="
apply_fail2ban
apply_ssh
apply_ufw
apply_swap
apply_sudoers
apply_egress
echo "[OK] host-apply completado"
