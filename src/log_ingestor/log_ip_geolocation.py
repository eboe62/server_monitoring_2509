#!/usr/bin/env python3
# log_ip_geolocation.py
import time
from monitoring.common.config import log_info, connect_db, close_db, get_ip_info, init_config

# Mismo turno que update_attacking_no() (02_functions.sql): evita deadlocks con la ingesta
LOCK_QUERY = "SELECT pg_advisory_xact_lock(hashtext('monitoring.attacking_logs'));"

# Las filas nuevas de una IP ya conocida llegan sin país. Se completan con la geolocalización
# más reciente de esa misma IP, sin preguntar a ipinfo.io: así solo se consulta una vez por IP
# (antes, cada vuelta de una IP atacante repetía la consulta: unas 10 veces más consultas que
# IPs nuevas). "Unknown" cuenta como conocida: ipinfo.io ya respondió para esa IP.
REUSE_QUERY = """
    WITH pendientes AS (
        SELECT DISTINCT attacking_ip
        FROM attacking_logs
        WHERE attacking_country IS NULL OR attacking_country = ''
    ), conocidas AS (
        SELECT DISTINCT ON (a.attacking_ip)
               a.attacking_ip, a.attacking_country, a.attacking_town, a.attacking_long, a.attacking_lat
        FROM attacking_logs a
        JOIN pendientes p ON p.attacking_ip = a.attacking_ip
        WHERE a.attacking_country IS NOT NULL AND a.attacking_country <> ''
        ORDER BY a.attacking_ip, a."timestamp" DESC
    )
    UPDATE attacking_logs t
    SET attacking_country = c.attacking_country,
        attacking_town = c.attacking_town,
        attacking_long = c.attacking_long,
        attacking_lat = c.attacking_lat
    FROM conocidas c
    WHERE t.attacking_ip = c.attacking_ip
      AND (t.attacking_country IS NULL OR t.attacking_country = '');
"""

def reuse_known_geolocation():
    """Completa las filas sin país de IPs que ya se geolocalizaron antes."""
    conn, cursor = None, None
    try:
        conn = connect_db()
        if not conn:
            log_info(f"[ERROR] No se pudo establecer conexión a la base de datos.")
            return
        cursor = conn.cursor()
        cursor.execute(LOCK_QUERY)
        cursor.execute(REUSE_QUERY)
        filas = cursor.rowcount
        conn.commit()
        log_info(f"[INFO] {filas} filas completadas con la geolocalización ya conocida de su IP.")
        cursor.close()
    except Exception as e:
        log_info(f"[ERROR] Error al reutilizar la geolocalización conocida: {e}")
    finally:
        close_db(cursor, conn)

def extract_ips_from_bbdd():
    """Lee BBDD y extrae IPs sin datos de geolocalización."""
    log_info(f"[OK] Extrayendo IPs de tabla attacking_logs ...")
    conn, cursor = None, None
    ips = []
    try:
        conn = connect_db()
        if not conn:
            log_info(f"[ERROR] No se pudo establecer conexión a la base de datos.")
            return ips

        cursor = conn.cursor()

        # Extraer de BBDD las IPs sin datos de geolocalización
        cursor.execute("""
            SELECT DISTINCT attacking_ip
            FROM attacking_logs
            WHERE attacking_country IS NULL OR attacking_country = '';
        """)
        ips = [row[0] for row in cursor.fetchall()]
        log_info(f"[INFO] Se encontraron {len(ips)} IPs sin geolocalización.")

        cursor.close()
        log_info(f"[OK] ... finalizada extracción de IPs de BBDD")
    except Exception as e:
        log_info(f"[ERROR] Error al extraer IPs: {e}")
    finally:
        close_db(cursor, conn)
    return ips

# Función para actualizar la base de datos
def update_database():
    """Actualiza IPs de attacking_logs con información geográfica."""
    log_info(f"[OK] Iniciando geolocalización de IPs...")
    reuse_known_geolocation()
    ips = extract_ips_from_bbdd()
    if not ips:
        log_info("[INFO] No hay IPs pendientes de geolocalizar.")
        return

    conn, cursor = None, None
    try:
        conn = connect_db()
        if not conn:
            log_info(f"[ERROR] No se pudo establecer conexión a la base de datos.")
            return

        cursor = conn.cursor()

        for ip in ips:
#            log_info(f"[🌍]: Obteniendo datos para {ip}...")
            ip_info = get_ip_info(ip)
            if not ip_info:
                continue
            cursor.execute(LOCK_QUERY)
            cursor.execute("""
                UPDATE attacking_logs
                SET attacking_country = %s,
                    attacking_town = %s,
                    attacking_long = %s,
                    attacking_lat = %s
                WHERE attacking_ip = %s;
            """, (ip_info["country"], ip_info["city"], ip_info["long"], ip_info["lat"], ip))
            conn.commit()
#            log_info(f"[OK] {ip} actualizado correctamente.")
            time.sleep(1)  # evita rate-limiting

        cursor.close()
    except Exception as e:
        log_info(f"[ERROR] Error durante la geolocalización: {e}")
    finally:
        close_db(cursor, conn)
        log_info(f"[OK] ... finalizada geolocalización")

if __name__ == "__main__":
    # Inicializar configuración sensible en tiempo de ejecución (carga .env y secrets)
    # Relay-only: este proceso no necesita credenciales SMTP
    init_config()
    update_database()
