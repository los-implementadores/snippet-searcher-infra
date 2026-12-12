# Contrato de un servicio de lenguaje

Un **servicio de lenguaje** valida, lintea, formatea y corre los snippets de **un** lenguaje, y guarda las reglas de lint y de formato de cada usuario para ese lenguaje. Hoy hay uno, `printscript-service`. La consigna pide que la plataforma admita otros lenguajes más adelante: este documento es lo que tiene que cumplir cualquiera que se sume, en cualquier tecnología.

Describe lo que ya implementan printscript-service (v0.1.0) y el `main` de snippets-service. Cómo encaja en el resto de la plataforma está en el [README](../README.md#eventos). Lo que todavía es una propuesta está marcado así y juntado en la [última sección](#cambios-propuestos).

## Qué es de quién

| Es del servicio de lenguaje | No es suyo |
|---|---|
| Validar, lintear, formatear y correr código de su lenguaje | Los snippets y sus tests: son de snippets-service |
| Las reglas de lint y de formato de cada usuario, para su lenguaje | Las claves del bucket: las arma snippets, el servicio de lenguaje usa las que recibe |
| Las versiones del lenguaje que acepta (`1.0`, `1.1`) | Quién puede ver cada snippet: es de snippets y permissions |
| Avisar cuándo cambian las reglas de alguien o sale una versión nueva de su librería | Saber qué snippets hay que reprocesar: lo sabe snippets |

El servicio de lenguaje nunca lee la base de otro servicio y nunca llama a snippets. Recibe el trabajo por HTTP o por eventos, y responde por el mismo camino.

## Cómo se suma un lenguaje

1. **El servicio.** Cualquier tecnología que cumpla este contrato. El camino corto es reusar el código de printscript-service: toda su lógica pasa por el puerto `LanguageEngine` (validar, lintear, formatear, correr y reglas por defecto), así que alcanza con otra implementación de ese puerto y con `events.language` en el nombre del lenguaje.
2. **snippets-service:** una entrada en `languages.providers` (`url`, `extension` y `versions`) y el stream `<lenguaje>.out` sumado a `EVENTS_INBOUND_STREAMS`.
3. **Proxy:** su ruta en nginx (ver [Cambios propuestos](#cambios-propuestos)).
4. **UI:** el adapter arma las rutas con el lenguaje del snippet.
5. **Ambiente:** el mismo audience de Auth0 que los otros servicios, y su propio nombre de app en New Relic (el nombre del lenguaje).

---

## HTTP (sincrónico)

Para lo que el usuario está esperando en ese mismo request.

- **Auth:** todo pide `Authorization: Bearer <jwt>` de Auth0. Cuando llama snippets, reenvía el token del usuario.
- **Errores:** RFC 7807 (`application/problem+json`). `401` sin token.
- **Correlation id:** `X-Correlation-Id`: si viene se usa, si no se genera, y se devuelve en la respuesta.
- **`version`** es siempre la versión **del lenguaje** del snippet (`1.1`), no la de la librería.

| Endpoint | Lo llama | Para qué |
|---|---|---|
| `POST /validate` | snippets, antes de guardar | US 1 a 4: un snippet inválido no se guarda |
| `POST /format` | la UI (botón de formatear) | Formatear sin guardar |
| `POST /tests/run` | snippets | US 8 y 9: correr un test (snippets todavía no lo expone) |
| `GET` y `PUT` en `/rules/lint` y `/rules/format` | la UI | US 11 y 14: ver y cambiar las reglas propias |
| `WS /run` | snippets, como puente del navegador | US 10: ejecución interactiva |

### Violaciones

Las violaciones tienen siempre la misma forma: `{rule, message, line, column}`. `line` y `column` empiezan en 1, y son 0 si el lenguaje no sabe dónde está el error. Estas claves de `rule` son comunes a todos los lenguajes, y los clientes pueden compararlas:

| `rule` | Cuándo |
|---|---|
| `syntax-error` | Error léxico o de sintaxis, o una construcción que no existe en esa versión |
| `semantic-error` | Parsea pero no tiene sentido: tipos, variables sin declarar, asignar a una constante |
| `runtime-error` | Error al ejecutar. Nunca sale de `/validate`, que no ejecuta |
| `timeout` | La ejecución pasó el límite de tiempo |
| `output-limit` | La ejecución pasó el límite de líneas impresas |

Las violaciones de lint usan la clave de la regla de lint que se rompe, propia de cada lenguaje. Un lenguaje puede devolver varias violaciones; PrintScript se frena en la primera.

### `POST /validate`

```http
POST /validate
{"content": "let x: number = \"hola\";", "version": "1.1"}

200 OK
{"violations": [{"rule": "semantic-error", "message": "...", "line": 1, "column": 17}]}
```

- Un snippet inválido responde **`200`** con sus violaciones. Una lista vacía significa que es válido.
- `400` si falta `content` o `version`, o si la versión no existe.

### `POST /format`

```http
POST /format
{"content": "if (true) {\nprintln(1);\n}", "version": "1.1"}

200 OK
{"content": "if (true) {\n  println(1);\n}\n"}
```

- Usa las reglas de formato del usuario del token; si nunca guardó reglas, las del lenguaje por defecto.
- `422` con `{"violations": [...]}` si el snippet no compila. `400` si el request está mal armado, la versión no existe o las reglas guardadas no son válidas.

### `POST /tests/run`

```http
POST /tests/run
{"content": "...", "version": "1.1", "inputs": ["4"], "expectedOutputs": ["N?", "5"], "env": {}}

200 OK
{"result": "success", "outputs": ["N?", "5"]}
200 OK
{"result": "fail", "outputs": ["N?", "6"], "error": "Output 2: expected \"5\" but got \"6\""}
```

- `inputs`, `expectedOutputs` y `env` son opcionales. Los inputs se consumen en orden, y lo impreso se compara línea por línea y en orden.
- **Un test que falla responde `200`** con `"result": "fail"`. Falla si los outputs no coinciden, si faltan inputs, si hay un error de compilación o de ejecución, o si se pasa un límite. En esos casos, `error` empieza con la clave de la regla (`runtime-error: ...`).
- **Límites obligatorios:** tiempo máximo y cantidad máxima de líneas impresas por corrida, configurables (printscript: `EXECUTION_TIMEOUT` = 5 s y `EXECUTION_MAX_OUTPUTS` = 1000).
- **Aislamiento:** el snippet solo ve el `env` del request, nunca las variables del proceso. Si el lenguaje puede tocar archivos, red o procesos, se bloquean.

### `WS /run`

La ejecución interactiva (US 10): el snippet corre mientras el usuario escribe los inputs a medida
que los pide. Es un WebSocket; el handshake lleva `Authorization: Bearer <jwt>` como cualquier
request. El navegador no se conecta acá: abre `WS /snippets/{id}/run` en snippets (con el token en
el primer mensaje, porque el navegador no puede mandar headers en el handshake), y snippets chequea
el acceso, carga el código, abre este socket reenviando el token y hace de puente.

```
snippets -> {"type": "start", "content": "...", "version": "1.1", "env": {}}   primero y una sola vez
servicio -> {"type": "output", "line": "N?"}
servicio -> {"type": "input-requested", "prompt": "N?"}
snippets -> {"type": "input", "value": "4"}
servicio -> {"type": "output", "line": "8"}
servicio -> {"type": "finished", "result": "success"}   o "error" con {rule, message, line, column}
```

- Una conexión es una corrida. Después de `finished` el servicio cierra con `1000`.
- El prompt de `readInput` llega como `output`, como en `/tests/run`, y también en `input-requested`.
- **Límites:** los de `/tests/run`, salvo que el tiempo máximo no cuenta lo que se espera al usuario,
  que tiene un máximo por input (printscript: `EXECUTION_INPUT_TIMEOUT` = 2 min, regla
  `input-timeout`).
- **Si se cierra el socket, la corrida se corta:** un usuario que cierra la pestaña no deja un
  snippet esperando.
- Un mensaje fuera de protocolo cierra con `1007` y el motivo.

### Reglas: `GET` y `PUT` en `/rules/lint` y `/rules/format`

```http
GET /rules/format

200 OK
[{"id": "indentSize", "name": "indentSize", "isActive": true, "value": 4},
 {"id": "if-brace-same-line", "name": "if-brace-same-line", "isActive": false}]

PUT /rules/format
[{"id": "indentSize", "isActive": true, "value": 2}]
```

- `Rule = {id, name, isActive, value?}` es la forma que usa la UI. `value` viene solo en las reglas que tienen valor.
- Cada usuario (el `sub` del token) ve y edita solo las suyas. El `GET` trae **todas** las reglas del lenguaje, con los defaults en las que el usuario nunca guardó.
- El `PUT` reemplaza lo guardado. Las reglas que no vienen vuelven a su default. Si hay un error, no se guarda nada.
- Si cambia la configuración efectiva, se publica `lint-rules-changed` o `format-rules-changed` en la **misma transacción** que guarda. Un `PUT` sin cambios reales no publica nada, así no se reprocesan todos los snippets del usuario por nada.

---

## Eventos (asincrónico)

Para lo que nadie está esperando: analizar al guardar y reprocesar cuando cambian las reglas o la librería.

### Streams

| Stream | Rol del servicio de lenguaje |
|---|---|
| `snippets.out` | Lo lee con su consumer group, que se llama como el servicio. El grupo se crea desde `0-0`, así que al arrancar por primera vez procesa el historial |
| `<lenguaje>.out` | Lo publica. Lo lee snippets |
| `<lenguaje>.dead` | Lo publica: lo que no pudo procesar, con `error`, `sourceStream` y `sourceEntryId` |

No hay mediator: cada servicio lee los `.out` que le interesan.

### Sobre

Toda entrada tiene `id`, `type`, `correlationId` y `payload` (JSON). Opcional: `traceHeaders`, un objeto JSON con `traceparent`, `tracestate` y `newrelic`.

- **`id`:** único por mensaje. Un reenvío conserva el id.
- **`correlationId`:** se copia a todo lo que se publica mientras se procesa el mensaje. Si no viene, se usa el `id`.
- **`traceHeaders`:** se aceptan al consumir y se escriben al publicar, para que New Relic muestre un solo trace. Si no vienen, o no son un objeto JSON, se procesa igual.

### Lo que consume (de `snippets.out`)

Cada servicio de lenguaje lee **todo** `snippets.out`. Un evento cuyo `payload.language` no es el suyo, o de un tipo que no atiende (como `snippet-deleted`), se confirma y se ignora, sin dead letter.

| Tipo | Payload | Responde con |
|---|---|---|
| `snippet-saved` | `{snippetId, ownerId, language, version, contentKey, formattedKey, content, lintRevision, formatRevision}` | `lint-finished` con `lintRevision`, y `format-finished` con `formatRevision` |
| `snippet-needs-lint` | `{snippetId, ownerId, language, version, contentKey, content, revision}` | `lint-finished` con `revision` |
| `snippet-needs-format` | `{snippetId, ownerId, language, version, contentKey, formattedKey, content, revision}` | `format-finished` con `revision` |

Se lintea y se formatea con las reglas del `ownerId`.

### Lo que publica (en `<lenguaje>.out`)

| Tipo | Payload | Cuándo |
|---|---|---|
| `lint-finished` | `{snippetId, revision, violations: [{rule, message, line, column}]}` | Después de lintear. `violations` vacío: cumple las reglas |
| `format-finished` | `{snippetId, revision, formattedKey}` | Después de escribir el formateado en `formattedKey` |
| `lint-rules-changed` | `{ownerId, language}` | Un usuario cambió sus reglas de lint |
| `format-rules-changed` | `{ownerId, language}` | Un usuario cambió sus reglas de formato |
| `parser-released` | `{language, version}` | Arrancó con una versión de la librería que no había anunciado |

### Reglas

- **Revisión.** Cada resultado devuelve la revisión que responde. snippets descarta los viejos, así que el servicio de lenguaje no tiene que ordenar nada.
- **Claim check.** El código se lee del asset-service con `GET /v1/asset/{container}/{key}` usando `contentKey`, y el formateado se escribe con `PUT` en **exactamente** el `formattedKey` recibido. El servicio de lenguaje nunca arma una clave. Mientras dure la transición, un evento sin `contentKey` trae `content` inline, y un `snippet-needs-format` sin `formattedKey` se responde con `format-finished {snippetId, revision, content}`.
- **Snippet borrado.** Si el asset-service devuelve `404` al leer, el mensaje se confirma y se saltea: no hay nada que analizar ni a quién avisar.
- **Un snippet que no compila es un resultado,** no un error. Lint publica `lint-finished` con el error como violación (`syntax-error` o `semantic-error`). Format no publica nada y confirma el mensaje.
- **Errores que no se arreglan reintentando** (payload inválido, versión desconocida, reglas inválidas) van directo al dead letter.
- **Errores transitorios** (red, timeout, `5xx`) hacen fallar el handler. El mensaje queda pendiente, se reintenta después de un rato (30 s) y, después de varios intentos (5), va al dead letter.
- **Una sola vez por `id`.** El id se guarda (en `processed_message`) en la misma transacción que el trabajo del handler.
- **Al publicar,** outbox en la misma transacción que el cambio que lo causa. Se publica al menos una vez, y los consumidores deduplican por `id`.
- **`parser-released`:** `version` es la de la **librería** (`2.0.0`), no la del lenguaje. Se anuncia una sola vez por versión, aunque arranquen varias réplicas (insertar con `ON CONFLICT DO NOTHING` y publicar solo si se insertó la fila). snippets responde pidiendo lint y formato de todos los snippets del lenguaje.

---

## Operación

- **Timeouts** hacia el asset-service, propios y configurables.
- **Logs en JSON** en la imagen, con `correlationId` y `userId` en el MDC. Nunca tokens, secretos ni el contenido de los snippets.
- **New Relic:** agente en la imagen, apagado por defecto, y nombre de app igual al del lenguaje.
- **Health:** `/actuator/health/liveness` y `/actuator/health/readiness`, o los equivalentes en otra tecnología, para el healthcheck de Swarm.

---

## Cambios propuestos

Esto **no está implementado**. Es lo que falta para que sumar un segundo lenguaje no obligue a tocar el código de los otros servicios.

1. **Una ruta por lenguaje en el proxy.** Hoy `/rules/**` y `/format` existen una sola vez, y nginx manda `/api/rules/**` a printscript: con dos lenguajes, el proxy no sabría a quién mandarlo. La propuesta es que `/api/languages/<lenguaje>/**` vaya al servicio de ese lenguaje, sacando el prefijo. El servicio sigue recibiendo `/format` y `/rules/lint`, y el adapter de la UI arma la ruta con el lenguaje del snippet. Reemplaza a `/api/rules/**`.
2. **Correr tests a través de la interfaz de snippets.** El `LanguageClient` de snippets hoy solo tiene `validate`. Para la US 8 y la 9, hay que sumarle `runTest` (implementado con `POST /tests/run`) y que snippets lo exponga con el chequeo de acceso, en vez de llamar a una URL de printscript.
3. **Que el servicio publique sus metadatos.** Hoy las versiones `1.0` y `1.1` viven en printscript y, copiadas, en la configuración de snippets. Un `GET /language` → `{language, versions, extension}` permitiría que snippets las lea al arrancar y que sacar una versión nueva toque un solo repo.
4. **US 9 y 10: ejecución con streaming.** Falta definir el transporte que dio la cátedra (WebSocket o SSE) y los mensajes (`output`, `input-requested`, `input`, `finished`). Tiene que ser igual para todos los lenguajes.
5. **Cerrar la transición del claim check:** sacar `content` de los eventos y del `format-finished` (printscript#32).
