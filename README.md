# server_monitoring — monitorización de un servidor en DigitalOcean

![Python](https://img.shields.io/badge/Python-3.12-blue.svg)
![Docker](https://img.shields.io/badge/Docker-enabled-0db7ed.svg)
![Status](https://img.shields.io/badge/Status-Operational-success.svg)
![License](https://img.shields.io/badge/Environment-DigitalOcean_2509-orange.svg)

---

## 📖 Descripción general

**server_monitoring** es una plataforma modular de **monitorización y observabilidad 100% contenerizada (IaC = Infrastructure as Code)** para servidores Linux desplegada en un servidor **DigitalOcean**.

Incluye:
- Observabilidad (Grafana + Loki + Promtail)
- Ingesta y análisis de logs
- Monitorización de recursos
- Alertas por correo

---

## 📖 Modelo de ejecución

### Principio fundamental (IaC)

1. El host **no ejecuta lógica de aplicación**
2. El host **solo gestiona Docker**
3. El estado se define por:
   - repositorio
   - imágenes Docker
   - volúmenes declarados
4. Toda ejecución de código ocurre dentro de:
    - monitoring-python
    - monitoring-cron
5. No existen dependencias implícitas del sistema operativo.
6. No se permiten ejecuciones manuales fuera del modelo declarativo.

### Regla arquitectónica

✔ Correcto:
- Ningún archivo Python se ejecuta por ruta absoluta.
- Siempre se ejecuta mediante: python3 -m paquete.modulo

Comando válido:
docker exec -it monitoring-python python3 -m log_ingestor.alert_risk

❌ Prohibido:
python3 src/log_ingestor/alert_risk.py
/usr/bin/python3 ...

---

## 🧩 Componentes principales

Aplicación (Micro-Stacks Autónomos)
- postgres → base de datos
- smtp-relay → envío de alertas

Runtime Interno (Infra-Stacks)
- monitoring-python → ejecución lógica
- monitoring-cron → scheduling (Supercronic)
- observability → Grafana + Loki + Promtail

------------------------------------------------------------------------

## 🏗️ Infraestructura

| | |
|---|---|
| Servidor | Droplet de DigitalOcean (máquina virtual KVM), x86_64, 1 vCPU y 2 GB de RAM |
| Sistema operativo | Ubuntu 24.04 LTS |
| Disco | 48 GB SSD |
| Ruta del proyecto | `/opt/monitoring` |
| Repositorio | [server_monitoring_2509](https://github.com/eboe62/server_monitoring_2509), rama `master` en el servidor |

La IP del servidor no se escribe en el repositorio: vive en `~/.ssh/config` del equipo del administrador, con el alias `vps-server`.

---

## 📂 Estructura del proyecto

```
    server_monitoring/
    ├ Makefile                  # Tareas de build/despliegue
    ├ requirements.txt          # Dependencias Python
    ├ ai/                       # Gobernanza IA (repo governance_ia_2607, make ai-setup)
    ├ docs/                     # Documentación técnica y ADRs (repo governance_ia_docs_2609, make ai-setup)
    ├ ops/                      # Infraestructura como código / DevOps
    │ ├ deployment/             # Scripts de despliegue y vistas del host
    │ ├ audit/                  # Comprobaciones de la política (make audit)
    │ ├ host/                   # Configuración del host (make host-apply)
    │ ├ local/                  # Utilidades del equipo del administrador
    │ ├ stacks/                 # Gestión de contenedores
    │ │ ├ python                # Servicio python específico del stack
    │ │ │ └ compose.yml
    │ │ ├ cron                  # Definicion de cronjob y tareas independiente del core
    │ │ │ └ compose.yml
    │ │ └ observability         # Configuración de Loki, Promtail y Grafana
    │ │   └ compose.yml
    │ └ services/
    │   ├ postgres/             # Micro-stack autónomo Servicio BBDD PostgreSQL
    │   │ ├ .env.template
    │   │ └ compose.yml
    │   └ smtp_relay/           # Micro-stack autónomo Servicio Postfix SMTP-relay para alertas
    │     ├ .env.template
    │     └ compose.yml
    ├ scripts/                  # Utilidades de comprobación
    ├ src/                      # Código fuente Python ejecutable como módulos (-m)
    │ ├ log_ingestor/           # Scripts Python para ingesta y procesado de logs
    │ ├ monitoring/common/      # Utilidades comunes
    │ └ resource_monitor/       # Monitorización de recursos Docker
    └ tests/                    # Pruebas de funcionalidad
```
---

## 📂 Política de persistencia

El entorno utiliza exclusivamente volúmenes Docker locales para la persistencia de datos.
PostgreSQL se define como micro-stack autónomo, con sus propios volúmenes declarados en ops/services/postgres/compose.yml.

La persistencia de la base de datos queda desacoplada del resto de servicios y puede ser transferida de forma independiente mediante:
- dump lógico (pg_dump)
- restauración en nuevo servidor
- recreación declarativa del micro-stack

No se emplea Block Storage externo ni servicios gestionados de persistencia.

La estrategia de recuperación ante desastre se basa en:
- snapshots del droplet a nivel de proveedor
- recreación declarativa de contenedores
- restauración lógica de datos cuando aplique

Este modelo es intencional y aceptado como parte del alcance PRO.

---

## ⚙️ Configuración técnica

⏱️ **Cron / Supercronic Jobs**

Tareas programadas en `ops/stacks/cron/monitoring.cron` (horario UTC):

| Frecuencia | Tarea | Descripción |
|-------------|---------|-------------|
| Cada 10 min, en :x0 | `log_ingest_batch` | Ingesta de `auth.log` |
| Cada 10 min, en :x2 | `log_fail2ban_batch` | Ingesta de `fail2ban.log` |
| Cada 10 min, en :x4 | `log_kern_batch` | Ingesta de `kern.log` |
| Cada 10 min, en :x6 | `log_ip_geolocation` | País y ciudad de las IP nuevas |
| Diaria, 21:10 | `alert_risk` | Revisión del riesgo; correo si hay algo urgente o toca el tranquilo |
| Semanal, jueves 21:05 | `backup_postgres.py` | Copia de la base de datos; correo solo si falla |


Modelo de programación de tareas
- No se utiliza cron del host.
- Todas las tareas programadas se ejecutan dentro del contenedor monitoring-cron.
- Supercronic es el scheduler oficial del proyecto.
- El host no contiene entradas crontab relacionadas con la aplicación.

📦 **Dependencias de Python:** en `requirements.txt`. Se instalan en las imágenes, nunca en el host.

⚙️ **Variables y secretos:** en el paso 5 de «Instalación de un servidor nuevo».

### 🔎 Análisis de datos con DBeaver (ADR-0014)
Postgres se publica solo en `127.0.0.1:5432` del servidor (`POSTGRES_HOST_PORT`): desde Internet sigue cerrado y se entra por túnel SSH, con un usuario de solo lectura.

1. Contraseña, en PRO, elegida por el administrador (sin comillas simples ni `\`). `read -s` no la muestra ni la guarda en el historial:
   ```bash
   cd /opt/monitoring && read -rsp "Contraseña de monitoring_ro: " PW && printf '%s' "$PW" > ops/services/postgres/secrets/postgres_ro_password && unset PW && chmod 600 ops/services/postgres/secrets/postgres_ro_password && echo
   ```
2. `make deploy` crea el usuario `monitoring_ro` (o `make postgres-readonly-role`). Para cambiar la contraseña: repetir el paso 1 y `make postgres-readonly-role`.
3. DBeaver: pestaña SSH con el túnel al servidor (usuario y clave de siempre); conexión principal con host `localhost`, puerto `5432`, base de datos `monitoring_db`, usuario `monitoring_ro`.

`monitoring_ro` lee todas las tablas (`pg_read_all_data`), no puede escribir ni crear tablas (solo tablas temporales de su sesión) y admite 3 conexiones a la vez.

---

## 🧠 Componentes principales

### 🧩 `log_ingestor`
Procesa logs del sistema (auth.log, kern.log, Fail2Ban).
Detecta patrones sospechosos y guarda los eventos en PostgreSQL.
Scripts destacados:
- `log_ingest_batch.py` — Ingesta principal
- `log_ip_geolocation.py` — Añade localización geográfica
- `alert_risk.py` — Evalúa riesgo y dispara alertas por correo

### 🧩 `resource_monitor`
Consumo de CPU y memoria de cada contenedor frente a su límite (manual):
- `make docker-resources`: el host mide (`docker stats`/`inspect`) y `docker_resources.py` evalúa dentro de monitoring-cron; correo solo si se supera el 80 %
- `ops/deployment/docker_resources.sh`: vista cruda en el host, sin evaluación
- Correo diario: sección "Recursos" en `alert_risk` con memoria, pico, OOM y CPU frenada, leída del kernel (`/sys/fs/cgroup/system.slice:ro`, ADR-0031 §2) por `cgroup_resources.py`
- Memoria real (desde el 23/11/2026): `memory.current` menos la caché de disco (`file` de `memory.stat`), que el kernel recupera solo. La fila sale en rojo si la real pasa del 80 % del límite (antes era el pico, que incluye la caché: Postgres salía en rojo sin riesgo), con OOM o con reinicio sin deploy.
- "Reinicio sin deploy" (⚠️): un contenedor que arranca más de 5 min después del último deploy **o del último arranque del servidor**. Apagar y encender el droplet para un snapshot ya no avisa; un contenedor que se reinicia solo con el servidor en marcha, sí.
Scripts:
- `docker_resources.py` / `.sh`
- Los límites se declaran en cada `compose.yml` (ADR-0016); no hay script que los reajuste

### 🧩 `observability`
Stack **Promtail + Loki + Grafana** para centralizar logs.
- `promtail-config.yml`: lee solo `auth.log`, `ufw.log` y `fail2ban.log` con el grupo `adm` (`group_add: "4"`) y etiqueta cada línea solo con `reason` (SSH aceptado / autenticación fallida / usuario inválido / desconexión / negociación fallida, sudo, fail2ban ban, bloqueo UFW, salida de contenedor, Otros). IP, usuario y puerto se extraen al consultar, no son etiquetas.
- `loki-config.yml`: la carga el `command:` del compose; datos en el volumen `loki-data` montado en `/loki`; retención de 8 días con el compactor. Chunks: se cierran tras 30 min sin líneas o a las 2 h (desde el 22/11/2026; antes 1 min/30 min daba ficheros de ~12 KB).
- `grafana`: en `observability-net` y en `restricted-net` (solo para llegar a smtp-relay: `GF_SMTP_HOST=monitoring-smtp-relay:587`).
- `config/grafana/`: todo provisionado desde el repo; lo que se cambie en la interfaz no se guarda.
  - Panel **"Seguridad del host"** (carpeta Seguridad): totales por tipo, SSH por tipo, bloqueos UFW y baneos, top 5 IPs SSH, top 5 puertos UFW y accesos de administración.
  - **Resumen semanal**: jueves a las 21:00 UTC (desde el 26/11/2026; antes el viernes), un correo con 7 días por tipo, top 5 IPs y top 5 puertos. Se silencia fuera de la franja 21:00–21:05 (una sola revisión del grupo cae dentro: un correo).
  - **Ráfaga SSH**: más de 50 fallos o usuarios inválidos en 10 min (umbral sobre datos de PRO: mediana 5, p95 15, máximo 103). Desde el 26/11/2026 no manda correo: se ve en el panel "Ráfagas SSH" (línea roja = umbral) y en Alertas de Grafana. Antes llegaba a diario (79-94 intentos).
  - **Regla en error**: si la regla de ráfaga no se puede evaluar durante 15 min (Loki caído o consultas cortadas), llega "⚠️ Regla de Grafana en error" por correo (ruta propia, como mucho uno al día). Las 3 reglas del resumen no avisan: un fallo suyo se ve en el propio correo del jueves.
  - Rendimiento: Loki tarda ~25 s en 7 días, así que el datasource espera hasta 120 s y las alertas hasta 2 min (`GF_UNIFIED_ALERTING_EVALUATION_TIMEOUT`); el resumen se evalúa cada hora y la ráfaga cada 5 min; el panel abre con 24 h (7 días se elige arriba). Loki parte las consultas en trozos de 24 h y admite 2048 en cola.
  - Destinatario: `ALERT_EMAIL_TO` del `.env` de observability. `for: 5m` en las reglas evita que, en el primer arranque, una alerta salga por el contacto de ejemplo de Grafana.
  - Acceso, por túnel SSH (Grafana solo escucha en `127.0.0.1:3001`): `ssh -L 3001:127.0.0.1:3001 vps-server` y abrir `http://localhost:3001`.

### 🧩 `smtp_relay`
Contenedor Postfix que actúa como **relay seguro** hacia `smtp.postmarkapp.com`.
Permite envío de alertas desde cualquier componente del sistema.

---

## ▶️ Configuración del host
El proyecto sigue el principio de Infraestructura como Código y no utiliza cron del host para ejecutar lógica de aplicación.

Todas las tareas programadas relacionadas con la aplicación se ejecutan dentro del contenedor monitoring-cron mediante Supercronic.

El crontab del host (root y usuario) debe estar vacío (ADR-0012, ADR-0016).

Endurecimiento del host (ADR-0016):
- límites de CPU/memoria: declarados en cada `compose.yml`, no en scripts del host;
- configuración del host versionada en `ops/host/` e instalada por `make host-apply`:

  | Fichero | Instalado en | Qué hace |
  |---|---|---|
  | `fail2ban/monitoring.local` | `/etc/fail2ban/jail.d/` | Jaula `sshd` en modo `aggressive` (cuenta también las conexiones cerradas sin autenticar): baneo de 1 h tras 5 fallos en 10 min. Jaula `recidive`: 3 baneos en 24 h → 1 semana, todos los puertos |
  | `ssh/10-monitoring.conf` | `/etc/ssh/sshd_config.d/` | `PermitRootLogin no`: se entra con el usuario propio y sudo |
  | (en el script) | UFW | Solo `22/tcp` abierto al público (ADR-0014); cierra cualquier otra regla de entrada |
  | `sysctl/99-monitoring.conf` + (script) | `/etc/sysctl.d/`, `/swapfile`, `/etc/fstab` | Swap de 1 GiB con `vm.swappiness = 10`: colchón ante un pico simultáneo (los límites de los contenedores suman más que la RAM) |
  | `sudoers/monitoring-audit` | `/etc/sudoers.d/` | sudo sin contraseña solo para `crontab -l -u root` y `ufw status`, que usa la auditoría |
  | `nftables/monitoring-egress.nft` + `systemd/monitoring-egress.service` | `/etc/monitoring/egress.nft`, `/etc/systemd/system/` | Registra (no bloquea) cada conexión nueva de un contenedor hacia fuera del host, con el prefijo `[UFW EGRESS]` para que llegue a `ufw.log` y a la Línea B (motivo "Salida de contenedor", panel "Salidas de contenedores"). Tabla nftables propia, cargada en cada arranque por el servicio (ADR-0023) |

- `make host-apply` (en el servidor, pide la contraseña de sudo): valida cada fichero antes de activarlo (`fail2ban-client -t`, `sshd -t`, `visudo -cf`) y, si no es válido, deja el anterior; guarda lo sustituido en `/var/backups/host-apply/`; recarga sin cortar sesiones; es idempotente. Se ejecuta cuando cambia `ops/host/`, **antes** de `make deploy`. Mantén abierta la sesión SSH y prueba una nueva antes de cerrarla. Deshacer: borrar el fichero instalado y recargar el servicio (cada fichero lo indica en su cabecera);
- salidas de los contenedores (ADR-0023): hoy solo se registran. Grafana y Loki no llaman a Grafana Labs (estadísticas y búsqueda de actualizaciones desactivadas); las salidas esperadas son el relay hacia Postmark (2525) y la geolocalización de `monitoring-cron` hacia ipinfo.io (443). Deshacer el registro: `sudo systemctl disable --now monitoring-egress`;
- servicios propios futuros (API, web): escuchan solo en `127.0.0.1` y se usan por túnel SSH, como Grafana. Abrir 80/443 exige enmendar ADR-0014;
- si fail2ban banea tu propia IP, entra por la consola del droplet en el panel de DigitalOcean (no usa tu IP), **con tu usuario, no root**, y ejecuta `sudo fail2ban-client unban --all`;
- `make deploy` termina con `make audit-host-hardening`, que da FAIL si el crontab del host tiene tareas del proyecto, si algún contenedor no tiene límites, si fail2ban/UFW no están activos, si UFW abre algo más que SSH, si falta el swap o si lo instalado por `make host-apply` no coincide con el repositorio.
- `make deploy` recrea siempre todos los contenedores (`--force-recreate`): así arrancan con los ficheros de configuración del disco aunque el compose no cambie. Los datos están en volúmenes; Postgres y el relay se cortan unos segundos.

### Mantenimiento del sistema operativo
- **Automático:** `unattended-upgrades` aplica cada día (hacia las 06:30 UTC) solo los parches de seguridad de Ubuntu (`noble-security` y ESM). No instala las correcciones normales (`noble-updates`) ni reinicia el servidor.
- **Manual:** una vez al mes, la primera semana, y además cuando el aviso al entrar por SSH muestre actualizaciones de seguridad que lleven varios días sin aplicarse.
- **Procedimiento** (en el servidor, con un snapshot del droplet hecho antes):
  1. Elegir un hueco libre del cron: los trabajos corren a los :x0, :x2, :x4 y :x6 de cada decena de minutos, así que se empieza a los :x7. Nunca el jueves de 20:50 a 21:15 UTC (resumen semanal, backup y alert_risk).
  2. Comprobar que el servicio `nftables` de Ubuntu sigue desactivado. Si estuviera activo y se reiniciara al actualizar, su `/etc/nftables.conf` borraría todas las reglas (Docker, UFW, fail2ban y el registro de salidas):
     ```bash
     systemctl is-active --quiet nftables && echo "PARA: nftables activo" || echo "OK"
     ```
  3. Actualizar conservando la configuración local y sin reinicios automáticos de servicios (`needrestart` solo los lista):
     ```bash
     sudo apt-get update -q
     sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade
     ```
  4. Si queda `/var/run/reboot-required` o `sudo needrestart -b -r l` lista servicios, reiniciar con `sudo reboot` en otro hueco :x7. Los contenedores y el registro de salidas vuelven solos.
  5. Comprobar: `docker ps` (todos `healthy`), `systemctl is-active fail2ban ssh monitoring-egress` y `make audit-host-hardening`.
- **Es normal** que queden paquetes "deferred due to phasing" (Ubuntu los libera poco a poco; entran en una actualización posterior) y que `fwupd` quede retenido (actualiza firmware de máquinas físicas; no se usa en un droplet).
- **Ubuntu Pro (ESM Apps)** daría parches garantizados a paquetes de *universe* como `docker.io` y `fail2ban`, pero no se usa: exige una cuenta en Canonical y añade una conexión saliente del host. Se puede activar puntualmente (`sudo pro attach`) y quitar después (`sudo pro detach`) si apareciera una vulnerabilidad grave sin parche público.

---

## 🚀 Instalación de un servidor nuevo

Parte de un servidor vacío con Ubuntu 24.04 LTS, al que se entra como root con clave SSH. Sustituye `<usuario>` por el nombre del administrador. El orden importa: el cortafuegos y el endurecimiento van antes que los contenedores.

### 1. Usuario administrador y clave SSH (como root)

```bash
adduser <usuario>
usermod -aG sudo,adm <usuario>
install -d -m 700 -o <usuario> -g <usuario> /home/<usuario>/.ssh
install -m 600 -o <usuario> -g <usuario> /root/.ssh/authorized_keys /home/<usuario>/.ssh/authorized_keys
```

Abre otra sesión como `<usuario>` y comprueba `sudo -v` antes de cerrar la de root: el paso 4 cierra la entrada como root. **A partir de aquí todo se hace con el usuario propio.**

```bash
sudo sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication) '   # los dos deben decir "no"
sudo timedatectl set-timezone Etc/UTC                                            # el cron y los informes usan UTC
```

Si alguno dice `yes`, cámbialo antes de seguir. La imagen de DigitalOcean lo trae en `no` cuando el droplet se crea con clave SSH; otro proveedor puede no hacerlo.

### 2. Sistema, Docker y utilidades

```bash
sudo apt-get update && sudo apt-get -y upgrade     # si pregunta por sshd_config: conservar la versión local
sudo add-apt-repository -y universe
sudo apt-get install -y docker.io docker-compose-v2 docker-buildx git make ufw fail2ban nftables
sudo usermod -aG docker <usuario>
systemctl is-enabled unattended-upgrades           # debe decir "enabled"
systemctl is-enabled nftables                      # debe decir "disabled": su configuración borraría las demás reglas
sudo reboot
```

- Los paquetes son los de los repositorios de Ubuntu, no los de Docker Inc. ni Snap: se prefiere estabilidad a la última versión.
- Pertenecer al grupo `docker` equivale a ser root en el servidor. Solo debe estar el administrador.
- Con Docker Compose v2 la orden es `docker compose`. `docker-compose` (v1) no se usa.

### 3. Cortafuegos y repositorio

```bash
sudo ufw default deny incoming && sudo ufw default allow outgoing
sudo ufw allow 22/tcp && sudo ufw --force enable
sudo mkdir -p /opt/monitoring && sudo chown "$USER": /opt/monitoring
git clone -b master https://github.com/eboe62/server_monitoring_2509.git /opt/monitoring
```

El servidor sigue a `master` y no hace commits (ADR-0034).

### 4. Endurecimiento del host

```bash
cd /opt/monitoring && make host-apply
```

Instala fail2ban, cierra SSH a root, deja abierto solo el puerto 22, crea el swap y activa el registro de salidas (detalle en «Configuración del host»). **Mantén la sesión abierta y prueba una nueva antes de cerrarla.**

### 5. Variables y secretos

Ninguno de estos ficheros se versiona. Primero, las variables, a partir de las plantillas:

```bash
cd /opt/monitoring
for d in ops/services/postgres ops/services/smtp_relay ops/stacks/cron ops/stacks/observability; do
  [ -e "$d/.env" ] || install -m 600 "$d/.env.template" "$d/.env"
done
```

Edita cada `.env`. Cada plantilla explica sus variables; las que no se pueden dejar como vienen son:

| Fichero | Qué poner |
|---|---|
| `ops/services/postgres/.env` | `POSTGRES_HOST=monitoring-postgres`, `POSTGRES_PORT=5432`, `POSTGRES_NAME` y `POSTGRES_USER` (viene comentada) |
| `ops/services/smtp_relay/.env` | `SMTP_SERVER=smtp.postmarkapp.com`, `SMTP_PORT=2525`, y `EMAIL_FROM` y `EMAIL_DOMAIN` del dominio verificado en Postmark |
| `ops/stacks/cron/.env` | `EMAIL_FROM`, `EMAIL_TO`, `IPINFO_TOKEN` y `ADMIN_IPS`. `SMTP_PORT=587` no se cambia: es el puerto interno del relay |
| `ops/stacks/observability/.env` | Usuario y contraseña de Grafana, `GF_AUTH_ANONYMOUS_ENABLED=false`, `GF_LOG_LEVEL=warn`, `GF_SMTP_FROM_ADDRESS` y `ALERT_EMAIL_TO` |

Después, los secretos, cada uno en su fichero. La orden los pide sin mostrarlos ni guardarlos en el historial:

```bash
secreto() { install -d -m 700 "$(dirname "$1")"; read -rsp "$2: " V && (umask 077; printf '%s' "$V" > "$1"); unset V; echo; }
secreto ops/services/postgres/secrets/postgres_password "Contraseña de PostgreSQL" && \
secreto ops/services/smtp_relay/secrets/smtp_user "Usuario SMTP de Postmark" && \
secreto ops/services/smtp_relay/secrets/smtp_pass "Contraseña SMTP de Postmark"
```

```bash
# monitoring-cron lee la contraseña de PostgreSQL con el grupo 10001 (usuario de su imagen)
sudo chgrp 10001 ops/services/postgres/secrets/postgres_password && chmod 640 ops/services/postgres/secrets/postgres_password
```

Opcional: la contraseña del usuario de solo lectura (ver «Análisis de datos con DBeaver»).

### 6. Despliegue

```bash
cd /opt/monitoring && make deploy
```

Crea las redes, construye las imágenes, arranca todos los stacks y termina con las comprobaciones. En el primer arranque, PostgreSQL crea las tablas con los ficheros de `ops/services/postgres/init/`.

### 7. Datos anteriores y comprobación

- Para recuperar los datos de otro servidor: copia el `.backup` al volumen y sigue «Restauración de backups de PostgreSQL».
  ```bash
  docker exec -i monitoring-cron sh -c 'cat > /backups/<fichero>.backup' < <fichero>.backup
  make restore-backup FILE=<fichero>.backup
  ```
- Comprueba la instalación con «Verificación del servidor».

## 🔄 Actualizar un servidor que ya funciona

```bash
cd /opt/monitoring
git pull --ff-only
make host-apply     # solo si cambia ops/host/
```

```bash
make deploy         # solo si cambia algo que se ejecuta (código, Compose, cron o configuración)
```

Antes, un snapshot del droplet (ADR-0034). Después, «Verificación del servidor».

Para arrancar un solo stack: `make stack-up STACK=<postgres|smtp_relay|python|cron|observability>`.

---

## ▶️ Parar un stack

make stack-down STACK=xxx

---
## ▶️ Reiniciar

make stack-restart STACK=xxx

---

# 📊 VALORACIÓN DE ESTADO

## ▶️ Estado global

make status

Incluye:
- Docker instalado
- contenedores activos
- red
- disco
- volúmenes

---

## ▶️ Salud de contenedores

make debug-docker

Verifica:
- containers unhealthy
- restarting

---

## ▶️ Estado de un stack

make stack-status STACK=xxx

---

## Uso

El proyecto incorpora un **Makefile global** que permite construir, desplegar y gestionar los contenedores principales sin necesidad de recordar comandos largos de Docker.
Basta con anteponer la palabra `make` al comando correspondiente.

## ▶️ Logs globales

make logs

---

Muestra los logs más recientes del sistema.

```
▶️ Restauración de backups de PostgreSQL (ADR-0009)
make restore-backup                        # último backup -> monitoring_db_restored (verificado)
make restore-backup FILE=<nombre.backup>   # un backup concreto de /backups
make restore-backup-clean                  # borra monitoring_db_restored

💡 Los backups los hace monitoring-cron (pg_dump, semanal: jueves 21:05 UTC) en el volumen monitoring-backups (/backups),
con retención de 28 días. La restauración corre dentro de monitoring-cron con el mismo cliente
(ops/services/postgres/scripts/restore_backup.sh) y nunca modifica la base de datos de producción:
quedan las dos (original y _restored) para compararlas o copiar datos de una a otra. Sin correo.

▶️ Custodia local del último backup (en el equipo local, WSL; no en el servidor)
make backup-fetch                # descarga, verifica sha256 y conserva los 2 últimos en /mnt/d/DataBase/BackUps
# Variables: PRO_SSH=vps-server (alias de ~/.ssh/config de Windows), LOCAL_BACKUP_DIR, KEEP=2
# La rotación solo mira monitoring_db-*.backup de esa carpeta: lo que esté en subcarpetas no se toca.
# Cuándo: después del backup semanal (jueves 21:05 UTC); lo recuerda el resumen semanal de Grafana.

▶️ Sustituir producción por la copia restaurada (manual, a propósito, paso a paso)
# 0. Antes: make restore-backup terminado en [OK] y un snapshot reciente del droplet
# 1. Parar a quien escribe en la BBDD
docker stop monitoring-cron monitoring-python
# 2. La original se aparta como _old (no se borra todavía) y la restaurada toma su nombre
docker exec monitoring-postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres -c "ALTER DATABASE \"$POSTGRES_DB\" RENAME TO \"${POSTGRES_DB}_old\""'
docker exec monitoring-postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres -c "ALTER DATABASE \"${POSTGRES_DB}_restored\" RENAME TO \"$POSTGRES_DB\""'
# 3. Arrancar y comprobar
docker start monitoring-python monitoring-cron && make status
# 3b. Si el backup es anterior al 22/11/2026, renombrar sus log_type antiguos
make db-migrate-log-types
# 4. Solo cuando todo funcione, borrar la antigua
docker exec monitoring-postgres sh -c 'psql -U "$POSTGRES_USER" -d postgres -c "DROP DATABASE \"${POSTGRES_DB}_old\""'
```

▶️ Nombres de log_type (22/11/2026)
make db-migrate-log-types   # aplica funciones y renombra 08_connection_out -> 05_connection_close

💡 El número del log_type ordena por gravedad: hasta 05 nadie ha entrado (02_no_negotiate,
03_invalid_user, 04_attempts_exceeded, 05_connection_close, 05_unbanned); 06_login_accepted
es una entrada conseguida. 05_connection_close son desconexiones antes de autenticarse
("Connection closed/reset", "Disconnected"), antes llamadas 08_connection_out.
Una sola transacción e idempotente: se puede repetir. Los backups anteriores al 22/11/2026
traen el nombre antiguo; tras restaurarlos en producción, repetir este paso.

# ✅ Verificación del servidor

Se ejecuta en el servidor después de cada despliegue o reinicio, y siempre que haya dudas. No modifica nada.

```bash
cd /opt/monitoring
git status -sb; git log -1 --oneline          # árbol limpio y en master
make status                                   # contenedores, redes, disco y volúmenes
make audit                                    # repositorio, Compose, privilegios y seguridad
make audit-host-hardening                     # cortafuegos, fail2ban, swap y configuración del host
make test-aislamiento-red
docker logs --since 48h monitoring-cron 2>&1 | grep -E "Traceback|Error|ERROR|WARN|No module" | sort | uniq -c | sort -rn | head -20
docker exec monitoring-cron ls -la /backups   # copia del último jueves
```

Otras pruebas, que se lanzan a propósito:

| Comando | Precaución |
|---|---|
| `make test-resilience-completo` | Corta los servicios unos minutos; se recuperan solos |
| `make -k test-smtp-all` y después `make debug-toolbox-down` | Envía correo real y gasta cuota del proveedor |
| `make test-reproducibilidad`, `make test-SRE-completo` (SRE: Site Reliability Engineering, ingeniería de fiabilidad de sitios) | **Nunca en el servidor:** borran la base de datos y las copias |

La salida contiene IP y correos: no debe guardarse en ningún repositorio.

---

# 🔍 AUDITORÍA

## ▶️ Auditoría completa

make audit

Valida:
- estructura del repo
- docker-compose
- exposición de puertos
- uso de docker.sock
- cumplimiento ADR

---

# 🧪 DEBUGGING / OPERABILIDAD

## ▶️ Shell en contenedor

make debug-shell STACK=xxx

⚠️ Nota:
- Las imágenes son minimalistas → puede no haber bash, ps, ping

---


## 🔒 Modelo de Seguridad

- PostgreSQL no se expone públicamente.
- Comunicación interna exclusivamente por red Docker.
- Exposición mínima de puertos.
- Secrets nunca versionados.
- Firewall UFW activo con política deny por defecto.

---

## 🧩 Honeypot

Fuera de alcance por ahora (pendiente para después de la implementación). La tabla
`honeypot_logs` conserva sus datos antiguos; el código y la configuración del Honeypot de
CapRover se retiraron el 22/11/2026 (siguen en el historial de git).


---

## 📜 Documentación adicional

La documentación técnica completa se encuentra en el repositorio
governance_ia_docs_2609, que `make ai-setup` monta en `docs/` (ADR-0035):
    docs/decisiones/                      (ADR de todos los proyectos)
    docs/<Tipo>/monitoring/               (documentos de este proyecto)

| Documento | Responde a |
|---|---|
| `docs/Project_Definition/monitoring/00_PROJECT_VISION…` | Por qué existe el proyecto |
| `docs/Project_Definition/monitoring/30_REQUISITOS.md` | Qué debe cumplir y cómo se comprueba |
| `docs/Project_Definition/monitoring/31_ARQUITECTURA.md` | Cómo está construido |
| `docs/Project_Definition/monitoring/32_LECCIONES_APRENDIDAS.md` | Qué se ha aprendido |
| `docs/decisiones/` | Por qué se tomó cada decisión (ADR) |
| Este README | Cómo se instala y se opera |

---

## 💡 Recomendaciones

- No usar `:latest` en imágenes: versión fija y digest (grafana, loki, promtail, postgres).
- Snapshot del droplet antes de cada `make deploy`.
- Revisar el correo diario de `alert_risk.py` (21:10 UTC) y el resumen semanal de Grafana (jueves 21:00 UTC).

---

## 🤝 Contribuir

1.  Haz un fork del repositorio\
2.  Crea una rama (`feature/nueva-funcionalidad`)\
3.  Abre un Pull Request hacia `develop`, claro y bien documentado

------------------------------------------------------------------------

## 🛡 Licencia

Proyecto privado **DigitalOcean Monitoring Stack (IaC)**
Desarrollado por: **@eboe62**
📅 **Última actualización de este documento:** 2026-12-12
