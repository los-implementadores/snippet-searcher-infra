# Snippet Searcher — infra

Infraestructura de Snippet Searcher (Ingeniería de Sistemas, Universidad Austral, 2026). Documenta
la arquitectura, y en [`terraform/`](terraform/README.md) crea las VMs de Azure de cada ambiente. Más
adelante acá van el stack de Docker Swarm, la config de nginx y el deploy.

## Repos

| Repo | Qué es |
|---|---|
| [snippet-searcher-snippets-service](https://github.com/los-implementadores/snippet-searcher-snippets-service) | Snippets, tests y compliance |
| [snippet-searcher-service-template](https://github.com/los-implementadores/snippet-searcher-service-template) | Template para crear cada servicio (`permissions`, `printscript`, `mediator`) |
| [PrintScript](https://github.com/los-implementadores/PrintScript) | El lenguaje, como librería |
| [asset-service](https://github.com/austral-ingsis/asset-service) | De la cátedra: se usa su imagen |
| [printscript-ui](https://github.com/austral-ingsis/printscript-ui) | De la cátedra: la UI es un fork |

## Arquitectura

> **Estado: propuesta.** Hoy el snippets-service valida y lintea por HTTP y consulta los permisos por
> HTTP. Los streams y el mediator todavía no existen.

```mermaid
flowchart TB
  user(["Usuario · browser"])
  auth0["Auth0 (externo)<br/>login · JWKS · Management API"]

  subgraph swarm["Docker Swarm · dev y prod · snippet-searcher-infra"]
    proxy["nginx<br/>reverse proxy · HTTPS"]
    ui["UI<br/>React · fork de printscript-ui"]

    subgraph permissionsSvc["permissions-service"]
      permissions["compartir · buscar usuarios"]
      permissionsDb[("Postgres")]
    end

    subgraph snippetsSvc["snippets-service"]
      snippets["snippets · tests · compliance"]
      blobStorage{{"«interface» Blob Storage<br/>put · get · delete"}}
      languageService{{"«interface» Language Service<br/>validate"}}
      snippetsDb[("Postgres")]
    end

    subgraph assetSvc["asset-service (cátedra)"]
      asset["guarda y lee archivos"]
      azurite[("Azurite · blob storage")]
    end

    subgraph bus["Redis Streams"]
      permissionsStreams[/"permissions.in · permissions.out"/]
      snippetsStreams[/"snippets.in · snippets.out"/]
      printscriptStreams[/"printscript.in · printscript.out"/]
      mediator["event mediator · Message Broker<br/>lee todos los .out · escribe en los .in<br/>único que conoce las rutas"]
    end

    subgraph languages["Language services · uno por lenguaje"]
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
  proxy -->|"/api/users/**"| permissions
  proxy -->|"/api/snippets/**"| snippets
  proxy -->|"/api/rules/**"| printscript

  permissions -->|"buscar usuarios · token M2M"| auth0

  snippets -->|"código fuente"| blobStorage
  snippets -->|"validar al guardar"| languageService
  blobStorage -->|"implementada por · HTTP"| asset
  languageService -->|"implementada por · HTTP"| printscript
  languageService -->|"implementada por"| otherLanguage

  snippets --- snippetsDb
  permissions --- permissionsDb
  printscript --- printscriptDb
  asset --- azurite

  permissions <-.-> permissionsStreams
  snippets <-.-> snippetsStreams
  printscript <-.-> printscriptStreams
  permissionsStreams <-.-> mediator
  snippetsStreams <-.-> mediator
  printscriptStreams <-.-> mediator

  classDef port fill:#fff4d6,stroke:#b8860b
  classDef future stroke-dasharray: 5 5,color:#777
  classDef router fill:#e3f2e1,stroke:#2e7d32
  class languageService,blobStorage port
  class otherLanguage future
  class mediator router
```

Flechas llenas: HTTP. Punteadas: Redis Streams. Hexágonos amarillos: interfaces que define el
snippets-service. Verde: el event mediator. Borde punteado: a futuro.

No están dibujadas, para no ensuciar: todos los servicios validan el JWT con las claves públicas de
Auth0 y mandan logs, métricas y traces a New Relic.

### Servicios

| Servicio | Es dueño de |
|---|---|
| snippets | Snippets, tests, estado de lint y una copia local de con quién se compartió cada snippet |
| permissions | Con quién se compartió cada snippet, quién es el dueño y la búsqueda de usuarios para compartir |
| printscript | Validar, lintear, formatear y correr tests de PrintScript, y las reglas de cada usuario |
| mediator | Las rutas entre servicios. Nada más: no tiene base de datos |
| asset-service | El código fuente, en el blob storage |

### Sync o async

Todo lo que pasa entre servicios es asincrónico, por el mediator. Sincrónico queda solo lo que el
usuario está esperando en el mismo request, y siempre detrás de una interfaz:

| Interacción | Cómo | Por qué |
|---|---|---|
| Validar al crear o editar (US #1–4) | HTTP, detrás de **Language Service** | El snippet inválido no se guarda y el usuario tiene que ver regla, línea y columna en esa respuesta |
| Guardar o leer el código | HTTP, detrás de **Blob Storage** | Es el almacenamiento de snippets, como su base de datos |
| Lintear al guardar, correr tests (US #16) | Evento | El estado arranca en `PENDING`; si printscript está caído, guardar igual funciona |
| Re-lint y re-format al cambiar reglas (US #12, #15) | Evento | No hay que esperar y tiene que ser tolerante a fallos |
| Versión nueva del parser | Evento | Revalidar todo en segundo plano |
| ¿Quién puede leer un snippet? | Evento | snippets guarda su copia; ningún GET depende de que permissions esté arriba |

## Event mediator

Es el patrón **Message Broker** de *Enterprise Integration Patterns* (también llamado hub-and-spoke);
en arquitecturas por eventos se lo llama **topología mediator**. Le decimos *event mediator* para no
confundirlo con Redis: Redis es el canal, y el mediator es el servicio que decide las rutas.

Cada servicio publica en **su** `<servicio>.out` lo que le pasó, con su propio vocabulario, y consume
de **su** `<servicio>.in`. No sabe que existen los demás. El mediator lee todos los `.out` y escribe
en el `.in` que corresponda, traduciendo el mensaje:

| Lee de | Evento | Escribe en | Como |
|---|---|---|---|
| `snippets.out` | `snippet-saved` | `{lenguaje}.in` | `lint` y `run-tests` |
| `snippets.out` | `snippet-saved` | `permissions.in` | `owner-registered` |
| `snippets.out` | `snippet-deleted` | `permissions.in` | `resource-deleted` |
| `snippets.out` | `snippet-needs-lint` / `-format` | `{lenguaje}.in` | `lint` / `format` |
| `permissions.out` | `access-granted` | `snippets.in` | `share-added` |
| `printscript.out` | `lint-finished` / `format-finished` / `tests-finished` | `snippets.in` | Resultados |
| `printscript.out` | `rules-changed` | `snippets.in` | `relint-owner` / `reformat-owner` |
| `printscript.out` | `parser-released` | `snippets.in` | `revalidate-language` |

`{lenguaje}.in` sale del campo `language` del evento: snippets tampoco sabe que existe printscript.
Sumar un lenguaje, o una reacción nueva (una métrica, una notificación), es agregar una ruta en el
mediator sin tocar ningún servicio.

### Reglas para implementarlo

- **Sin estado.** Las rutas van en su configuración. Se pueden levantar varias réplicas: con un
  consumer group por `.out`, cada mensaje lo procesa una sola.
- **Ack después de escribir.** Lee, escribe en el `.in` destino y recién ahí hace el ack. Si se cae,
  los eventos quedan esperando en los `.out` y no se pierde nada.
- **Consumers idempotentes.** Si el mediator se cae entre escribir y el ack, reenvía el mensaje.
  Cada evento lleva un id para poder descartar repetidos.
- **Ack manual también en los servicios.** La librería de la cátedra usa `receiveAutoAck`: si un
  consumer se cae a mitad de un mensaje, lo pierde. Con ack manual y `XAUTOCLAIM` se retoman los
  pendientes; después de N intentos van a un stream de errores y se saltean (US #12, #15).
- **`correlationId` en cada evento**, para seguir un flujo entre servicios en New Relic.

Lo que se paga: todos dependen del mediator, que puede volverse un cuello de botella o un punto
débil de confiabilidad; consistencia eventual (compartís un snippet y el otro lo ve un momento
después); y flujos más difíciles de seguir sin el `correlationId`.

### Fuentes

- [Enterprise Integration Patterns — Message Broker](https://www.enterpriseintegrationpatterns.com/MessageBroker.html)
- [Enterprise Integration Patterns — Hub and Spoke](https://www.enterpriseintegrationpatterns.com/ramblings/03_hubandspoke.html)
- [Event-driven architecture style — Azure Architecture Center](https://learn.microsoft.com/en-us/azure/architecture/guide/architecture-styles/event-driven)
