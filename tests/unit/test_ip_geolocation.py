"""log_ip_geolocation: solo consulta ipinfo.io por IPs que nunca se geolocalizaron. Sin BBDD ni red."""
import pathlib
import re

from log_ingestor import log_ip_geolocation as geo

FUNCTIONS = pathlib.Path("ops/services/postgres/init/02_functions.sql")


def test_reutiliza_antes_de_buscar_pendientes(monkeypatch):
    calls = []
    monkeypatch.setattr(geo, "reuse_known_geolocation", lambda: calls.append("reuse"))
    monkeypatch.setattr(geo, "extract_ips_from_bbdd", lambda: calls.append("extract") or [])
    monkeypatch.setattr(geo, "get_ip_info", lambda ip: calls.append("ipinfo"))
    geo.update_database()
    assert calls == ["reuse", "extract"]


def test_reutiliza_solo_filas_sin_pais_y_de_la_misma_ip():
    q = " ".join(geo.REUSE_QUERY.split())
    assert "WHERE t.attacking_ip = c.attacking_ip" in q
    assert "AND (t.attacking_country IS NULL OR t.attacking_country = '')" in q
    assert "a.attacking_country IS NOT NULL AND a.attacking_country <> ''" in q
    assert 'ORDER BY a.attacking_ip, a."timestamp" DESC' in q


def test_mismo_turno_que_la_ingesta():
    lock = re.search(r"pg_advisory_xact_lock\(hashtext\('([^']+)'\)\)", FUNCTIONS.read_text(encoding="utf-8"))
    assert lock and f"hashtext('{lock.group(1)}')" in geo.LOCK_QUERY
