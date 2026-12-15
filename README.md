# Snippet Searcher — infra

Infraestructura y documentación de plataforma de Snippet Searcher (Ingeniería de Sistemas,
Universidad Austral, 2026). Acá están:

- la arquitectura y quién reacciona a cada evento (este README);
- las decisiones que abarcan a toda la plataforma, en [`docs/adr/`](docs/adr/);
- el [contrato de un servicio de lenguaje](docs/contrato-servicio-de-lenguaje.md), lo que tiene que
  cumplir printscript-service y cualquier lenguaje que se sume;
- en [`terraform/`](terraform/README.md), las VMs de Azure de cada ambiente;
- en [`stack/`](stack/README.md), el stack de Docker Swarm que corre en cada una: nginx con HTTPS,
  los servicios, las bases y Redis.

El [CD de dev](stack/cd/README.md) recoge las imágenes publicadas y actualiza el stack desde GitHub Actions.

## Repos

| Repo | Qué es |
|---|---|
| [snippet-searcher-snippets-service](https://github.com/los-implementadores/snippet-searcher-snippets-service) | Snippets, tests y compliance |
| [snippet-searcher-printscript-service](https://github.com/los-implementadores/snippet-searcher-printscript-service) | Servicio de lenguaje de PrintScript |
| [snippet-searcher-permissions-service](https://github.com/los-implementadores/snippet-searcher-permissions-service) | Dueños, compartir y búsqueda de usuarios |
| [snippet-searcher-ui](https://github.com/los-implementadores/snippet-searcher-ui) | La UI: fork de [printscript-ui](https://github.com/austral-ingsis/printscript-ui), de la cátedra |
| [snippet-searcher-service-template](https://github.com/los-implementadores/snippet-searcher-service-template) | Template para crear cada servicio Spring: Java 21, Spring Boot 4.1, mensajería y ArchUnit, igual que printscript-service |
| [PrintScript](https://github.com/los-implementadores/PrintScript) | El lenguaje, como librería |
| [asset-service](https://github.com/austral-ingsis/asset-service) | De la cátedra: el bucket. Se usa su imagen, `ghcr.io/austral-ingsis/snippet-asset-service` |

## Arquitectura

```mermaid
flowchart TB
  user(["Usuario · browser"])
  auth0["Auth0 (externo)<br/>login · JWKS · Management API"]

  subgraph swarm["Docker Swarm · una VM por ambiente (dev y prod)"]
    proxy["nginx<br/>reverse proxy · HTTPS"]
    ui["UI<br/>React · fork de printscript-ui"]

    subgraph permissionsSvc["permissions-service"]
      permissions["dueños · compartir · buscar usuarios"]
      permissionsDb[("Postgres")]
    end

    subgraph snippetsSvc["snippets-service"]
      snippets["snippets · tests · compliance<br/>copia local de los permisos"]
      blobStorage{{"«interface» Blob Storage<br/>put · get · delete"}}
      languageService{{"«interface» Language Service<br/>validate"}}
      snippetsDb[("Postgres")]
    end

    subgraph assetSvc["asset-service (cátedra)"]
      asset["guarda y lee archivos"]
      azurite[("Azurite · blob storage")]
    end

    subgraph bus["Redis Streams · un stream por productor"]
      snippetsOut[/"snippets.out"/]
      printscriptOut[/"printscript.out"/]
      permissionsOut[/"permissions.out"/]
    end

    subgraph languages["Servicios de lenguaje · uno por lenguaje"]
      subgraph printscriptSvc["printscript-service"]
        printscript["validar · lint · format · tests<br/>reglas de cada usuario"]
        printscriptDb[("Postgres")]
      end
      otherLanguage["otro lenguaje<br/>(a futuro)"]
    end
  end

  user -->|HTTPS| proxy
  user -->|"login: Authorization Code + PKCE"| auth0

  proxy -->|"/"| ui
  proxy -->|"/api/snippets/** · /api/languages"| snippets
  proxy -->|"/api/permissions/**"| permissions
  proxy -->|"/api/rules/**"| printscript

  permissions -->|"buscar usuarios · token M2M"| auth0

  snippets -->|"código fuente"| blobStorage
  snippets -->|"validar al guardar"| languageService
  blobStorage -->|"implementada por · HTTP"| asset
  languageService -->|"implementada por · HTTP"| printscript
  languageService -->|"implementada por"| otherLanguage
  printscript -->|"lee el código · escribe el formateado"| asset

  snippets --- snippetsDb
  permissions --- permissionsDb
  printscript --- printscriptDb
  asset --- azurite

  snippets -.->|publica| snippetsOut
  snippetsOut -.->|"grupo printscript"| printscript
  snippetsOut -.->|"grupo permissions"| permissions
  printscript -.->|publica| printscriptOut
  printscriptOut -.->|"grupo snippets"| snippets
  permissions -.->|publica| permissionsOut
  permissionsOut -.->|"grupo snippets"| snippets

  classDef port fill:#fff4d6,stroke:#b8860b
  classDef future stroke-dasharray: 5 5,color:#777
  classDef stream fill:#e3f2e1,stroke:#2e7d32
  class languageService,blobStorage port
  class otherLanguage future
  class snippetsOut,printscriptOut,permissionsOut stream
```

Flechas llenas: HTTP. Punteadas: Redis Streams; cada servicio publica en su stream y los demás lo
leen con su propio consumer group. Hexágonos amarillos: interfaces que define el snippets-service.
Verde: los streams. Borde punteado: a futuro.

No están dibujados, para no ensuciar: los streams `<servicio>.dead`, que todos los servicios
validan el JWT con las claves públicas de Auth0 y que todos mandan logs, métricas y traces a New
Relic.

### Servicios

| Servicio | Es dueño de |
|---|---|
| snippets | Los snippets y sus tests, el resultado de lint y de formato, las claves del bucket y una copia local de con quién se compartió cada snippet |
| permissions | Quién es el dueño de cada snippet, con quién se compartió y la búsqueda de usuarios para compartir |
| printscript | Validar, lintear, formatear y correr tests de PrintScript, y las reglas de cada usuario |
| asset-service | El código fuente y los formateados, en el blob storage |

Ningún servicio lee la base de otro.

### Sync o async

Sincrónico solo lo que el usuario está esperando en el mismo request. Todo lo demás va por eventos.

| Interacción | Cómo | Por qué |
|---|---|---|
| Validar al crear o editar (US 1–4) | HTTP, detrás de **Language Service** | El snippet inválido no se guarda y el usuario tiene que ver regla, línea y columna en esa respuesta |
| Guardar o leer el código | HTTP, detrás de **Blob Storage** | Es el almacenamiento de los snippets, como su base de datos |
| Compartir un snippet | HTTP a permissions | El usuario espera la confirmación |
| Lintear y formatear al guardar | Evento: `snippet-saved` | El estado arranca en `PENDING`; si printscript está caído, guardar igual funciona |
| Re-lint y re-format al cambiar reglas (US 12 y 15) | Evento: `lint-rules-changed` y `format-rules-changed` | No hay que esperar y tiene que tolerar fallas |
| Versión nueva de PrintScript | Evento: `parser-released` | Se relintea y reformatea todo en segundo plano |
| Registrar al dueño en permissions | Evento: `snippet-saved` y `snippet-deleted` | Crear un snippet no depende de que permissions esté arriba. Si se comparte enseguida, permissions espera unos segundos a que llegue el dueño (*read-your-writes*) |
| ¿Quién puede leer un snippet? | Evento: `access-granted` | snippets guarda su copia; ningún GET depende de que permissions esté arriba |
| Correr los tests al modificar (US 16) | Evento. Sin implementar: [snippets#20](https://github.com/los-implementadores/snippet-searcher-snippets-service/issues/20) | El `PUT` no espera los tests |
| Correr un test o el snippet viendo el output (US 8, 9 y 10) | HTTP y WebSocket, a través de snippets. Sin implementar: [snippets#21](https://github.com/los-implementadores/snippet-searcher-snippets-service/issues/21) y [#22](https://github.com/los-implementadores/snippet-searcher-snippets-service/issues/22) | El usuario está mirando el resultado |

## Eventos

Coreografía por Redis Streams, **sin mediator**. Cada servicio publica en su `<servicio>.out` lo que
le pasó y lee los `.out` que le interesan con un consumer group con su nombre. Redis reparte: cada
grupo recibe todos los mensajes del stream, y dentro de un grupo cada mensaje va a una sola réplica.
La decisión, con los trade-offs y cuándo volver a un mediator, está en el
[ADR-001](docs/adr/001-eventos-sin-mediator.md), discutido en
[#1](https://github.com/los-implementadores/snippet-searcher-infra/issues/1).

| Stream | Lo publica | Lo leen (consumer group) |
|---|---|---|
| `snippets.out` | snippets | `printscript`, `permissions` |
| `printscript.out` | printscript | `snippets` |
| `permissions.out` | permissions | `snippets` |
| `<servicio>.dead` | Cada servicio, con lo que no pudo procesar | Nadie: se revisa a mano |

### Quién reacciona a qué

No hay una tabla central de rutas en ningún servicio: esta es la única vista completa, así que se
actualiza en el mismo PR que agrega o cambia un evento. Los payloads de los eventos de lenguaje
están en el [contrato](docs/contrato-servicio-de-lenguaje.md#eventos-asincrónico).

| Evento | Lo publica | Reacciona | Qué hace |
|---|---|---|---|
| `snippet-saved` | snippets | printscript, si el `language` es suyo | Lintea y formatea; responde `lint-finished` y `format-finished` |
| `snippet-saved` | snippets | permissions | Registra al dueño (`snippetId`, `ownerId`) |
| `snippet-deleted` `{snippetId, ownerId}` | snippets | permissions | Marca el snippet como borrado |
| `snippet-needs-lint`, `snippet-needs-format` | snippets | printscript, si el `language` es suyo | Lintea o formatea de nuevo |
| `lint-finished`, `format-finished` | printscript | snippets | Guarda el resultado si es de la última revisión |
| `lint-rules-changed`, `format-rules-changed` | printscript | snippets | Pide `snippet-needs-lint` o `-format` para cada snippet de ese usuario en ese lenguaje |
| `parser-released` | printscript | snippets | Pide lint y formato de todos los snippets del lenguaje |
| `access-granted` `{snippetId, userId}` | permissions | snippets | Guarda su copia de con quién se compartió |

Un tipo que un servicio no maneja se confirma y se ignora.

### Reglas que cumplen todos

- **Sobre:** cada entrada tiene `id`, `type`, `correlationId`, `payload` (JSON) y, opcional,
  `traceHeaders` con los headers de New Relic.
- **Outbox transaccional.** El evento se guarda en la misma transacción que el cambio que lo causa,
  y un relay lo copia al stream. Se publica al menos una vez.
- **Ack manual,** después de procesar. Lo que falla se reintenta y, después de varios intentos, va
  a `<servicio>.dead`. Un payload inválido va directo.
- **Idempotencia.** El `id` se guarda en `processed_message` en la misma transacción que el
  handler: una entrega repetida se saltea.
- **Revisiones.** Los pedidos de lint y formato llevan una revisión, y el resultado la devuelve.
  snippets descarta los resultados viejos, así que nadie tiene que ordenar nada.
- **Claim check.** El código no viaja en los eventos: van `contentKey` y `formattedKey`, las claves
  del blob, que arma snippets. Mientras dure la transición, también va `content`
  ([printscript#32](https://github.com/los-implementadores/snippet-searcher-printscript-service/issues/32)).
- **Payloads:** se pueden agregar campos opcionales. Sacar o renombrar uno se hace en dos pasos,
  conviviendo con el viejo hasta que todos los consumidores usan el nuevo.

## Reverse proxy

nginx es la única entrada desde internet (config en [`stack/nginx/`](stack/nginx/)). Saca el prefijo
antes de pasar el request:

| Ruta | Va a | El servicio recibe |
|---|---|---|
| `/` (todo lo que no es `/api`) | UI | igual |
| `/api/snippets/{id}/run` (WebSocket, US 10) | snippets | sin `/api`, con `Upgrade` y timeouts de 10 min |
| `/api/snippets/**`, `/api/languages` | snippets | sin `/api`: `/snippets/**`, `/languages` |
| `/api/rules/**`, `/api/format` | printscript | sin `/api`: `/rules/**`, `/format` |
| `/api/permissions/**` | permissions | sin `/api/permissions`: `/users`, `/shares` |
| cualquier otro `/api/**` | nginx | `404` en `application/problem+json` |

`/validate`, `/tests/run` y el WebSocket `/run` de printscript no tienen ruta: los llama snippets adentro del Swarm (ver
el [contrato](docs/contrato-servicio-de-lenguaje.md)). Tampoco el asset-service ni los `/actuator`,
que no tienen autenticación. Con un segundo lenguaje, `/api/rules/**` y `/api/format` pasan a
`/api/languages/<lenguaje>/**` (ver
[Cambios propuestos](docs/contrato-servicio-de-lenguaje.md#cambios-propuestos)).

## Autenticación

- La UI hace el login con Auth0 (Authorization Code + PKCE) y manda `Authorization: Bearer <jwt>`.
- Cada servicio valida el JWT por su cuenta (firma, `iss`, `aud` y `exp`), con el mismo audience.
  El id del usuario es el claim `sub`.
- permissions busca usuarios en la Management API de Auth0 con su propio token M2M (Client
  Credentials). El token del usuario nunca se reenvía a Auth0.
- Dev y prod comparten el tenant de Auth0, pero prod tiene su API, su aplicación y sus usuarios: un
  token o un login de dev no sirven en prod. Las piezas de prod están en Terraform, en
  [`auth0/`](auth0/README.md).

## Observabilidad

Con New Relic, como pide la cátedra.

- Cada imagen trae el agente Java, apagado hasta que se setean `NEW_RELIC_AGENT_ENABLED=true` y
  `NEW_RELIC_LICENSE_KEY`. El stack los prende, con el servicio y el ambiente como nombre de la app
  (`printscript-dev`, `printscript-prod`), para que dev y prod no se mezclen.
- El trace es uno solo de punta a punta: viaja en los headers HTTP y, por Redis Streams, en
  `traceHeaders`.
- Cada request lleva `X-Correlation-Id` (si no viene, lo genera nginx, que lo deja en su access log
  en JSON) y cada evento su `correlationId`.
  Los dos van al MDC de los logs. printscript y el template ya lo hacen; snippets todavía no lee el
  header ([snippets#17](https://github.com/los-implementadores/snippet-searcher-snippets-service/issues/17)).
- El agente reenvía los logs a New Relic con el MDC como atributos (`context.correlationId`,
  `context.userId`). Del asset-service solo llegan sus 4xx y 5xx: el resto de sus requests, health
  check incluido, tapaban todo lo demás.
- Las alertas de prod y los dashboards están en Terraform, en
  [`observability/`](observability/README.md). Las alertas son servicio caído, errores 5xx, logs de
  error y requests lentos, todas por mail al equipo.
- Nunca se loguean tokens, secretos, emails ni el contenido de los snippets.

## Deploy

[`terraform/`](terraform/README.md) crea una VM por ambiente (`dev` y `prod`) en Azure, con Docker y
un Swarm de un nodo. [`stack/`](stack/README.md) corre en cada una toda la plataforma con
`./deploy.sh <env>`: nginx con HTTPS de Let's Encrypt, los servicios, una Postgres por servicio,
Redis y el asset-service. Los secrets (registry, New Relic, contraseñas de las bases) se cargan a
mano en la VM: no pasan por Terraform ni por el repo.

El [CD por ambiente](stack/cd/README.md) despliega infra `dev` a dev y `main` a prod y recoge
los tags `:dev` de los cuatro repos cada cinco minutos. Requiere instalación administrativa
del wrapper y configuración del environment antes de habilitarlo. Faltan los backups.

## Estado

Al 12 de diciembre de 2026.

| Parte | Hecho | Falta |
|---|---|---|
| snippets | CRUD de snippets y tests, validación, eventos sin mediator, claim check, `parser-released` y trace de New Relic | US 9, 10 y 16, y los arreglos de concurrencia y transacciones ([issues](https://github.com/los-implementadores/snippet-searcher-snippets-service/issues)) |
| printscript | v0.1.0: validar, format, tests, reglas, lint y format asincrónicos, `*-rules-changed`, `parser-released` y trace | Cerrar el claim check ([#32](https://github.com/los-implementadores/snippet-searcher-printscript-service/issues/32)) |
| permissions | Creado desde el template | Dominio, eventos, compartir y búsqueda de usuarios (en curso) |
| UI | El fork | Conectarla a nuestras APIs |
| infra | Las VMs con Terraform y el stack de Swarm, con nginx y HTTPS | Crear las VMs y desplegar en dev, deploy desde la CI y backups |
| New Relic | El agente y el trace en el código; el stack lo prende | Verlo andar en dev, dashboards y alertas |
