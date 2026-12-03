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
#     ops/host/fail2ban/monitoring.local
#
# Salidas principales:
#     /etc/fail2ban/jail.d/monitoring.local, copia de lo sustituido en /var/backups/host-apply/<fecha>/
#     y mensajes OK/FAIL. Código de salida 0/1.
#
# Relación con otros componentes:
#     Se invoca desde Makefile (host-apply). make audit-host-hardening comprueba en cada despliegue que lo
#     instalado coincide con el repositorio.
#
# Relación con la gobernanza:
#     ADR-0016 (host hardening: versionado, idempotente, aplicado por make).
#
# Observaciones:
#     Idempotente: si el fichero instalado ya es igual al del repo, no cambia nada.
#     Solo añade ficheros propios; nunca edita los de la distribución. Deshacer = borrar esos ficheros.
#     No muestra IPs: las listas de baneados no se imprimen.
# ------------------------------------------------------------

REPO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
HOST_DIR="${REPO_DIR}/ops/host"
BACKUP_DIR="/var/backups/host-apply/$(date -u +%Y%m%d-%H%M%S)"

ok() {
  echo "[OK] $*"
}
fail() {
  echo "[FAIL] $*"
  exit 1
}

[ "$(id -u)" -eq 0 ] || fail "requiere root: ejecutar con make host-apply (usa sudo)"

# ==========================================
# fail2ban: jaulas sshd y recidive
# ==========================================

apply_fail2ban() {
  local src="${HOST_DIR}/fail2ban/monitoring.local"
  local dst="/etc/fail2ban/jail.d/monitoring.local"
  local prev=""

  command -v fail2ban-client >/dev/null || fail "fail2ban no está instalado"

  if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
    ok "fail2ban: ${dst} ya coincide con el repositorio"
  else
    if [ -f "$dst" ]; then
      mkdir -p "$BACKUP_DIR"
      cp -p "$dst" "$BACKUP_DIR/"
      prev="${BACKUP_DIR}/$(basename "$dst")"
      ok "fail2ban: copia de la versión anterior en ${prev}"
    fi
    install -m 0644 -o root -g root "$src" "$dst"

    # Se valida la configuración completa antes de recargar; si no es válida, se deja como estaba
    if ! fail2ban-client -t >/dev/null 2>&1; then
      fail2ban-client -t 2>&1 | tail -n 5 || true
      if [ -n "$prev" ]; then cp -p "$prev" "$dst"; else rm -f "$dst"; fi
      fail "fail2ban: configuración no válida; se restaura la anterior sin recargar"
    fi
    # reload conserva los baneos en curso y no corta las sesiones SSH abiertas
    fail2ban-client reload >/dev/null
    ok "fail2ban: ${dst} instalado y fail2ban recargado"
  fi

  local jail
  for jail in sshd recidive; do
    fail2ban-client status "$jail" >/dev/null 2>&1 || fail "fail2ban: la jaula ${jail} no está activa"
  done
  ok "fail2ban: sshd (bantime $(fail2ban-client get sshd bantime) s, findtime $(fail2ban-client get sshd findtime) s, maxretry $(fail2ban-client get sshd maxretry))"
  ok "fail2ban: recidive (bantime $(fail2ban-client get recidive bantime) s, findtime $(fail2ban-client get recidive findtime) s, maxretry $(fail2ban-client get recidive maxretry))"
}

echo "=== HOST APPLY (ADR-0016) ==="
apply_fail2ban
echo "[OK] host-apply completado"
