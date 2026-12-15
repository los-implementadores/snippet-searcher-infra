# Observabilidad: alertas y dashboards de New Relic

Las alertas de prod y los dashboards de los dos ambientes se definen en Terraform, en esta
carpeta. Cada dashboard es un JSON como los que exporta New Relic (`newrelic-dashboard-*.json`):
para cambiarlo, editá el JSON (o exportalo desde la UI encima del archivo) y aplicá.

## Qué crea

| Recurso | Qué hace |
|---|---|
| Policy `Snippet Searcher · prod` | Agrupa las alertas. Abre un incidente por condición y servicio |
| Servicio caído | Un servicio deja de reportar durante 5 minutos: se cayó, se reinicia en loop o la VM está apagada. Usa los health checks de Swarm, que llegan como transacciones cada 15 s aunque no haya usuarios |
| Errores 5xx | Más de 3 respuestas 5xx en 5 minutos. Incluye un readiness que contesta 503 porque se cayó su base |
| Logs de error | Algún log en ERROR: un evento que fue a dead letter, un servicio que no llega a otro |
| Requests lentos | El p95 pasa de 2 s en 5 minutos, sin contar los health checks |
| Workflow y destino de email | Cada incidente de la policy, cuando se abre y cuando se cierra, llega por mail a `alert_emails` |
| Dashboards `Snippet Searcher · prod` y `· dev` | Requests, latencia, errores y logs de cada servicio, sin los health checks. Los logs recientes traen el `trace.id`, para abrir el trace completo |

Los health checks son los endpoints de actuator, y el agente los nombra `OperationHandler`, no por
su ruta: por eso las queries filtran con `name NOT LIKE '%OperationHandler%'`.

Las alertas son solo para prod: dev se apaga todas las noches, y la de servicio caído sonaría todos
los días.

## Requisitos

- [Terraform](https://developer.hashicorp.com/terraform/install) 1.6 o más nuevo, o la imagen
  `hashicorp/terraform`.
- Una **User API key** de New Relic (`NRAK-...`). Se crea en el menú de tu usuario, en *API keys* →
  *Create a key*, con tipo *User*. No es la license key del agente.
- El **id de la cuenta**: el número que aparece en el selector de cuenta (*Account: 1234567*).

## Uso

```bash
cd observability
cp terraform.tfvars.example terraform.tfvars   # los mails del equipo
```

La key se lee sin que quede en el historial ni en ningún archivo:

```bash
read -rs NEW_RELIC_API_KEY && export NEW_RELIC_API_KEY
```

```bash
export NEW_RELIC_ACCOUNT_ID=<id de la cuenta>
```

Si la cuenta es de la región EU, agregá `export NEW_RELIC_REGION=EU`. Después:

```bash
terraform init
terraform plan
terraform apply
```

## Cuidado con

- **El state es local** (`terraform.tfstate`, ignorado por git), igual que el de
  [`../terraform`](../terraform/README.md). Solo quien hizo el `apply` puede cambiar las alertas, y
  el próximo `apply` pisa lo que se haya cambiado a mano en la UI.
- **Lo que se creó a mano no se toca.** Si alguien armó o importó a mano una policy, una condición
  o un dashboard igual, va a quedar duplicado: borralo en la UI.
- **Una condición sin datos no avisa nunca.** Si cambia el nombre de una app (`NEW_RELIC_APP_NAME`
  en el stack) o un atributo, la condición se queda sin datos y no salta. Después de un cambio, mirá
  en *Alerts* el preview de cada condición.
