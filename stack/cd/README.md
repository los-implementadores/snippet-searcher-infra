# Continuous deployment por ambiente

El workflow `.github/workflows/deploy-dev.yml` despliega infra `dev` a la VM dev y `main` a prod.
Cada job usa exclusivamente el environment de GitHub correspondiente, con su propia clave SSH,
host verificado y destino. Las imágenes siguen la misma regla: ramas dev → tags :dev; main → :prod.
Los PRs solo ejecutan validaciones y nunca acceden a las VMs.

## Instalación por VM

Desde el checkout revisado y con la configuración pública del ambiente:

```bash
sudo bash stack/cd/install.sh /home/azureuser/snippet-searcher-stack/env/dev.env dev
# En la VM de prod:
sudo bash stack/cd/install.sh /home/azureuser/snippet-searcher-stack/env/prod.env prod
```

El instalador fija el ambiente en `/etc/snippet-searcher/environment`, root:root 0600. Reinstalar
con un ambiente distinto falla. El wrapper rechaza despliegues de otro ambiente, copia solo el
archivo `/etc/snippet-searcher/<ambiente>.env` y resuelve únicamente los tags de ese ambiente.
Las instalaciones anteriores sin ese marcador siguen siendo dev hasta reinstalar.

Crea un usuario deploy sin grupo Docker ni sudo genérico. Instala el wrapper root-owned y una
regla sudo específica; la clave del runner solo va en authorized_keys con `restrict`. La clave
privada de prod es distinta de la de dev. El host se verifica por Azure antes de configurar CI;
CI usa StrictHostKeyChecking=yes y nunca acepta claves desconocidas.

En cada environment de GitHub del repo infra:

| Tipo | Nombre | Dev | Prod |
|---|---|---|---|
| Variable | DEPLOY_HOST | 64.236.128.10 | 64.236.213.203 |
| Variable | DEPLOY_USER | deploy | deploy |
| Variable | DEPLOY_PATH | /home/deploy/snippet-searcher-stack | /home/deploy/snippet-searcher-stack |
| Secret | DEPLOY_SSH_PRIVATE_KEY | Clave exclusiva dev | Clave exclusiva prod |
| Secret | DEPLOY_KNOWN_HOSTS | Host dev verificado | Host prod verificado |

Las contraseñas, el secret de Auth0, la license key de New Relic y el login de GHCR quedan en su
VM. No se transfieren al runner ni se commitean. Las tres bases tienen contraseñas distintas por
ambiente y volúmenes separados. El login de GHCR (token clásico con solo `read:packages`) y la
aplicación M2M de Auth0 de permissions son propios de cada ambiente: rotar o revocar uno no toca
al otro. Los dos ambientes comparten el tenant de Auth0 (mismos usuarios) y la license key de New
Relic; las aplicaciones de New Relic se distinguen por nombre (`*-dev`, `*-prod`).

## Ejecución y verificación

El workflow sube solo siete archivos versionados del stack a `/home/deploy/release-<sha>`. El
wrapper valida rutas, propietarios, tamaños, archivos regulares y enlaces antes de copiarlos a
staging root-owned. Carga la configuración local, baja las cuatro imágenes usando el login de
GHCR de root, fija sus digests y despliega. Espera por los doce servicios, sus healthchecks y los
digests solicitados; pausas o rollbacks fallan el job. Exige 45 segundos estables y guarda el SHA,
ambiente y digests en `/var/lib/snippet-searcher-cd/last-success.json`.

Un timer de systemd reutiliza el stack del último deploy exitoso y recoge imágenes nuevas cinco
minutos después de terminar cada ejecución. Corre también dos minutos después de arrancar la VM.
GitHub y el timer esperan el mismo bloqueo; los timeouts de job y servicio limitan la espera.
No fuerza reinicios si los digests y configuración no cambiaron. No es una release atómica de
cuatro repos: las imágenes pueden publicarse y recogerse en momentos diferentes.

```bash
sudo systemctl list-timers snippet-searcher-refresh.timer
sudo journalctl -u snippet-searcher-refresh.service
sudo systemctl start snippet-searcher-refresh.service
```

Dev se apaga a las 02:00 y Azure la enciende a las 08:00 Argentina. El timer retoma al arrancar.
Prod queda encendida. Un push durante un apagado reporta un error; se puede reejecutar el run desde
Actions. Los pushes a la rama de infra correspondiente actualizan la definición del stack.
Cambios del wrapper requieren reinstalación administrativa; el workflow no se instala a sí mismo.

Quien cambia el stack o usa la clave de deploy tiene autoridad para desplegar código con Docker
root. El wrapper limita comandos y archivos; no convierte Compose malicioso en seguro. Proteger
ramas, environments y claves. Conservar el release indicado en last-success.json: lo usa el timer.
No borrar volúmenes ni secrets al diagnosticar un fallo.

```bash
python3 -m unittest discover -s stack/cd/tests -v
bash -n stack/cd/install.sh stack/cd/run.sh stack/deploy.sh
shellcheck stack/cd/install.sh stack/cd/run.sh
```
