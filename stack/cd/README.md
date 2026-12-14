# Continuous deployment de dev

El workflow [`deploy-dev.yml`](../../.github/workflows/deploy-dev.yml) vive solo en infra.
Corre con cambios de `stack/**` en `dev`. También se puede reejecutar un run existente desde Actions. Un timer de systemd
en la VM recoge los tags `:dev` de UI, snippets, printscript y permissions cinco minutos
después de terminar la ejecución anterior. También corre dos minutos después del arranque.
Reutiliza el stack de la última ejecución exitosa del workflow: no requiere que `dev` sea
la rama por defecto de GitHub ni que haya un workflow en `main`.
No requiere dispatches entre repos, PATs nuevos ni acceso del token de infra a sus packages.
El runner no recibe credenciales de GHCR: el wrapper usa el login existente de root en la VM.

Solo existe `dev` en este flujo. El wrapper rechaza `prod`; habilitar producción exige otro
environment, otra VM, un wrapper separado y un cambio revisado. `dev` de infra actualiza la
definición del stack dev; las imágenes siguen viniendo de `dev` de cada servicio.

## Instalación única (administrador, después de revisar el PR)

Esto **no lo ejecuta el workflow**. En la VM dev, desde un checkout revisado:

```bash
sudo bash stack/cd/install.sh /home/azureuser/snippet-searcher-stack/env/dev.env
```

Requiere Python 3, Bash, Docker CLI, `flock` de Python/Unix y sudo/visudo. Crea `deploy`
si falta, instala el wrapper root-owned en `/usr/local/sbin/snippet-searcher-deploy` y su
regla sudo específica. No agrega acceso al grupo Docker ni sudo genérico. Revisar además
que el usuario no tenga otras reglas sudo previas. Instala y habilita el timer de imágenes. Hasta el primer deploy exitoso del workflow, el timer espera sin cambiar Swarm.

La primera instalación copia la configuración existente a `/etc/snippet-searcher/dev.env`,
root:root 0600. Reinstalar conserva esa copia; las modificaciones posteriores de configuración
se hacen allí como administrador. No modifica el archivo original, los Docker secrets,
los volúmenes ni `/root/.docker/config.json`. No copiar esa credencial al usuario deploy.
Si el entorno incluye overrides `*_IMAGE`, quitarlos: los digests los fija el wrapper.

Agregar la clave pública del runner a `/home/deploy/.ssh/authorized_keys` mediante el
procedimiento administrativo habitual; usar `restrict` para deshabilitar forwarding, PTY,
agent forwarding y X11. El workflow necesita ejecutar SSH y transferir archivos con SCP/SFTP.
El usuario `deploy` mantiene shell para eso; no usar una clave personal del administrador.

En GitHub, environment **dev** de este repo:

| Tipo | Nombre | Valor / origen |
|---|---|---|
| Variable | `DEPLOY_HOST` | `64.236.128.10` |
| Variable | `DEPLOY_USER` | `deploy` |
| Variable | `DEPLOY_PATH` | `/home/deploy/snippet-searcher-stack` |
| Secret | `DEPLOY_SSH_PRIVATE_KEY` | La clave privada dedicada correspondiente |
| Secret | `DEPLOY_KNOWN_HOSTS` | Línea OpenSSH para ese host, verificada por un administrador |

Verificar la huella de la host key por un canal independiente (por ejemplo consola de Azure)
antes de guardar `DEPLOY_KNOWN_HOSTS`. CI usa `StrictHostKeyChecking=yes` y nunca hace
`ssh-keyscan` ni acepta claves desconocidas. Limitar el environment dev a la rama `dev`.
No se necesitan secrets de Auth0, New Relic, bases o GHCR en GitHub para este workflow.

`DEPLOY_PATH` identifica el destino admitido y se valida literalmente. Las transferencias
temporales van a su directorio padre: `/home/deploy/release-<infra-sha>`. No se ejecuta código
desde un directorio persistente escribible por deploy. El staging real está bajo
`/var/lib/snippet-searcher-cd`, propiedad de root.

## Qué hace cada ejecución

1. Corre tests locales y validación de shell; PRs nunca acceden al environment ni a la VM.
2. `git archive` empaqueta solo siete archivos versionados del stack. No envía `env/*.env`,
   secrets, estado de Terraform, el instalador ni archivos no versionados.
3. Sube por SSH con host key verificada a un directorio único y lo renombra a `release-<sha>`.
4. Ejecuta `sudo -n /usr/local/sbin/snippet-searcher-deploy /home/deploy/release-<sha> dev`.
5. El wrapper valida ambiente, ruta, propietario, tamaño y tipo de cada archivo; rechaza
   symlinks en todos los componentes y hardlinks. Copia por descriptores abiertos sin seguir
   enlaces a un staging root-owned y toma un bloqueo exclusivo para toda la operación.
6. Con el Docker de root, hace pull de las cuatro imágenes `:dev`, obtiene sus digests y
   despliega esos digests. Primero resuelve las cuatro: un pull fallido no inicia el deploy.
   El resto de las imágenes conserva las versiones del stack. La configuración pública y
   los secrets existentes siguen en la VM; Swarm recibe registry auth como en el deploy manual.
7. Espera hasta diez minutos por los doce servicios, sus réplicas y healthchecks. Pausas,
   rollbacks o un digest distinto fallan el job. Exige 45 segundos estables después de que
   todos estén sanos. Guarda SHA y digests exitosos en
   `/var/lib/snippet-searcher-cd/last-success.json`; limpia staging root y conserva el release para el timer.

Sin cambios de digest o configuración, `docker stack deploy` no fuerza reinicios. Las
publicaciones independientes pueden recogerse en polls distintos: no es una release atómica
de cuatro repos. Cuando la VM está apagada el timer tampoco corre; retoma tras arrancar. Push y manual
intentan conexión y reportan un error si la VM está apagada. El encendido automático de Azure
se configura fuera de este cambio. GitHub serializa ejecuciones y el wrapper agrega un
bloqueo local; si coincide con un poll, la siguiente ejecución espera el bloqueo y luego despliega. El timer ejecuta el mismo wrapper root-owned y conserva configuración y secrets.

**Autoridad del despliegue:** quien pueda usar la clave de deploy o modificar el stack en
`dev` tiene autoridad para desplegar servicios y código con Docker root (por ejemplo, un
Compose malicioso podría montar el filesystem del host). El wrapper reduce comandos y evita
leer archivos arbitrarios por enlaces; no convierte una definición Compose maliciosa en
segura. Proteger `dev`, el environment y la clave. No aceptar uploads de PRs no revisados.

## Comprobación y recuperación

Antes de mergear, provisionar lo anterior y coordinar con quien hace el despliegue inicial.
El merge habilita el workflow de push: no mergear mientras siga ese despliegue.
Después, revisar el run **Deploy dev** disparado por el merge; se puede usar **Re-run jobs**
para repetirlo. El botón **Run workflow** requiere que el workflow también exista en la rama
por defecto de GitHub. Sin cambios de imágenes o configuración, no debe haber reinicios. Publicar una nueva imagen `:dev` y comprobar el digest en el siguiente poll.
Ver el timer con `systemctl list-timers snippet-searcher-refresh.timer` y sus resultados con
`journalctl -u snippet-searcher-refresh.service`. Para probarlo sin esperar:
`sudo systemctl start snippet-searcher-refresh.service`.

Si falla, el job no declara éxito ni elimina volúmenes o secrets. Swarm conserva su política
de rollback para cada servicio; no hay rollback transaccional del stack completo. Desde la
cuenta administradora, revisar `sudo docker service ps <servicio> --no-trunc`, su healthcheck
y logs. Un rollback previo queda como error hasta que se despliegue una versión corregida.
El wrapper no imprime stdout/stderr de comandos Docker para evitar filtrar configuración.
Los releases exitosos quedan para el timer; conservar siempre el SHA indicado en last-success.json. Los uploads de ejecuciones fallidas quedan en `/home/deploy/release-*` o `upload-*`; limpiarlos
como administrador cuando ya no haya un workflow activo. Docker conserva imágenes anteriores;
su limpieza debe seguir la política operativa de la VM.

Pruebas sin VM ni credenciales:

```bash
python3 -m unittest discover -s stack/cd/tests -v
bash -n stack/cd/install.sh stack/cd/run.sh stack/deploy.sh
shellcheck stack/cd/install.sh stack/cd/run.sh
```

Cambios del propio wrapper requieren reinstalación administrativa desde el nuevo checkout;
el workflow nunca se actualiza a sí mismo con sudo ni instala una nueva regla sudoers.
