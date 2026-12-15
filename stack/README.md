# Stack de Docker Swarm

Toda la plataforma en un stack por ambiente, cada uno en su VM ([`../terraform`](../terraform/README.md)).
Desde internet solo se llega a nginx (80 y 443); lo demás se habla por la red interna del stack, por
nombre de servicio.

| Servicio | Imagen | Qué hace |
|---|---|---|
| `nginx` | `nginx:1.30-alpine` | Reverse proxy, HTTPS y access log en JSON con el correlation id |
| `certbot` | `certbot/certbot` | Pide el certificado de Let's Encrypt y lo renueva |
| `ui` | `snippet-searcher-ui:<env>` | La UI (React), servida por su propio nginx |
| `snippets` | `snippet-searcher-snippets-service:<env>` | Snippets, tests y estado de lint |
| `printscript` | `snippet-searcher-printscript-service:<env>` | Validar, lintear, formatear y correr tests |
| `permissions` | `snippet-searcher-permissions-service:<env>` | Dueños, shares y búsqueda de usuarios |
| `asset-service` | `austral-ingsis/snippet-asset-service` | El código de los snippets (de la cátedra). No se expone |
| `snippets-db`, `printscript-db`, `permissions-db` | `postgres:16-alpine` | Una base por servicio |
| `redis` | `redis:7-alpine` | Los eventos (Redis Streams), con append-only file |
| `azurite` | `azure-storage/azurite` | El blob storage del asset-service |

`<env>` es `dev` o `prod`: el tag que publica la CI de cada repo.

## Rutas

Las de la sección [Reverse proxy](../README.md#reverse-proxy) del README de infra; acá están en
[`nginx/https.conf.template`](nginx/https.conf.template). nginx saca el prefijo antes de reenviar:
`/api` para snippets y printscript, `/api/permissions` para permissions.

## Primer deploy

### 1. La VM

Creala con [`../terraform`](../terraform/README.md): queda con Docker y Swarm iniciado. Apuntá el
dominio de DuckDNS (o el `dns_label` de Azure) a su IP pública. Sin eso, Let's Encrypt no da el
certificado.

### 2. Acceso a las imágenes

Las de los repos privados son privadas. En la VM, con un token personal con scope `read:packages`:

```bash
docker login ghcr.io -u <usuario-de-github>
```

### 3. Los secrets

Se crean una vez, en el manager de cada ambiente, y nunca se commitean. El valor entra por stdin, así
no queda en el historial del shell:

```bash
openssl rand -base64 24 | tr -d '\n' | docker secret create snippets_db_password -
```

```bash
openssl rand -base64 24 | tr -d '\n' | docker secret create printscript_db_password -
```

```bash
openssl rand -base64 24 | tr -d '\n' | docker secret create permissions_db_password -
```

```bash
read -rs NR_KEY && printf '%s' "$NR_KEY" | docker secret create newrelic_license_key - && unset NR_KEY
```

El Client Secret de la aplicación Machine to Machine de permissions (Auth0 Management API,
permiso `read:users`) también se carga sin dejarlo en el historial:

```bash
read -rs AUTH0_SECRET && printf '%s' "$AUTH0_SECRET" | docker secret create auth0_management_client_secret - && unset AUTH0_SECRET
```

Postgres toma la contraseña del archivo del secret (`POSTGRES_PASSWORD_FILE`). Los servicios Java la
reciben como variable: [`secrets-env.sh`](secrets-env.sh) exporta cada secret montado en
`/run/secrets` con el nombre de su `target` (`DB_PASSWORD`, `NEW_RELIC_LICENSE_KEY`) y después
arranca el comando de la imagen. Así los valores no aparecen en `docker service inspect`.

**Las contraseñas de Postgres valen solo la primera vez.** Postgres las usa al crear la base, cuando
el volumen está vacío. Cambiar el secret después no cambia la contraseña de una base que ya existe.

### 4. La configuración del ambiente

Nada de esto es secreto:

```bash
cp env/example.env env/dev.env
```

`DOMAIN`, `CERTBOT_EMAIL` (avisos de Let's Encrypt), `AUTH_ISSUER_URI` y `AUTH_AUDIENCE` (el tenant y
la API de Auth0), `AUTH0_MANAGEMENT_URL` (el tenant con `https://` y sin `/` final) y
`AUTH0_MANAGEMENT_CLIENT_ID` (la aplicación M2M de permissions). El Client Secret va solo en Swarm.
`AUTH0_CONNECTIONS` son las conexiones de Auth0 de los usuarios del ambiente, separadas por coma:
dev y prod comparten el tenant, y la búsqueda de usuarios de permissions lista solo los del ambiente
(ver [`../auth0`](../auth0/README.md)).
`AUTH0_SPA_CLIENT_ID` es la aplicación SPA del ambiente, con la que se loguea la UI.

La UI es la misma imagen en todos los ambientes: al arrancar escribe su `/config.js` con el tenant
(sacado de `AUTH_ISSUER_URI`), `AUTH0_SPA_CLIENT_ID` y `AUTH_AUDIENCE`, la misma API que validan los
servicios. Cambiar uno de esos valores es un redeploy, no un build.
`env/*.env` está ignorado por git; en la CI, las mismas variables salen del
environment de GitHub.

### 5. Deploy

Desde tu máquina, con un context de Docker que apunte al manager por SSH:

```bash
docker context create snippet-searcher-dev --docker host=ssh://azureuser@<ip>
```

```bash
DOCKER_CONTEXT=snippet-searcher-dev ./deploy.sh dev
```

[`deploy.sh`](deploy.sh) carga `env/dev.env`, comprueba que existan los secrets, nombra los configs
y corre `docker stack deploy`. Correrlo de nuevo actualiza lo que cambió.

Al desplegar, certbot acepta los términos de Let's Encrypt en nombre del equipo (`--agree-tos`).

### 6. El certificado

nginx arranca solo con HTTP. certbot pide el certificado, nginx lo detecta en menos de un minuto y
se recarga con HTTPS, sin reiniciar. Para seguirlo:

```bash
docker service logs -f snippet-searcher_certbot
```

Si falla (el DNS todavía no apunta a la VM o el puerto 80 está cerrado), reintenta cada 30 minutos.
Para probar sin gastar los límites de Let's Encrypt, poné `CERTBOT_STAGING=1`: el certificado no es
de confianza para el navegador, pero prueba todo el circuito. Para pasar al real, sacá la variable,
bajá los dos servicios que usan el volumen, borralo y desplegá de nuevo:

```bash
docker service rm snippet-searcher_certbot snippet-searcher_nginx
```

```bash
docker volume rm snippet-searcher_letsencrypt
```

## Operación

Estado de cada servicio (réplicas `1/1`):

```bash
docker stack services snippet-searcher
```

Por qué no arranca uno:

```bash
docker service ps snippet-searcher_snippets --no-trunc
```

Sus logs:

```bash
docker service logs -f snippet-searcher_snippets
```

Desplegar manualmente una versión de un solo servicio (el [CD centralizado](cd/README.md)
recoge los tags `:dev` y fija sus digests):

```bash
docker service update --with-registry-auth --image ghcr.io/los-implementadores/snippet-searcher-printscript-service:dev-<sha> snippet-searcher_printscript
```

Volver a la versión anterior de un servicio:

```bash
docker service rollback snippet-searcher_printscript
```

Probar que Swarm lo levanta solo (lo revisaron en la evaluación de otro grupo): `docker kill` de su
container, y `docker service ps` muestra la task nueva.

### Cómo despliega Swarm

- **Servicios** (`app-deploy`): la task nueva arranca y tiene que pasar el healthcheck antes de que
  se baje la vieja. Si no pasa, el update vuelve atrás solo (`failure_action: rollback`).
- **Bases, Redis, Azurite y certbot** (`data-deploy`): primero se baja la vieja, porque dos tasks no
  pueden escribir el mismo volumen. Van fijas al manager, donde está su volumen.
- **Memoria:** cada servicio Java tiene un límite de 768 MB y usa el 60 % para el heap. En una VM de
  4 GB está justo: si uno muere por memoria, `docker service ps` lo muestra como `OOMKilled`.

## Lo que falta

- **snippets: una sola réplica** hasta que su outbox deje de duplicar eventos con varias
  (snippets-service#15).
- **Activar CD dev.** Instalar el wrapper y provisionar SSH y el environment según
  [`cd/README.md`](cd/README.md), luego verificar el workflow de punta a punta. No incluye prod.
- **Backups** de las bases.
- **Agente de infraestructura de New Relic**, para CPU, memoria y disco del host.
