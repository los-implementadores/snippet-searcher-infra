# Auth0: prod separado de dev

Dev y prod comparten el tenant de Auth0, pero prod tiene su propia API, su aplicación y sus usuarios.
Antes compartían las tres cosas: un token de dev servía en las APIs de prod, y loguearse en dev
abría prod sin pedir nada.

Esta carpeta crea en el tenant las piezas de prod. Las de dev se armaron a mano y no las maneja este
Terraform.

## Qué crea

| Recurso | Para qué |
|---|---|
| API `https://snippet-searcher-prod/api` | El `AUTH_AUDIENCE` de prod. Un token de la API de dev (`https://snippet-searcher/api`) no pasa |
| Aplicación SPA `Snippet Searcher (prod)` | El login de la UI de prod (`AUTH0_SPA_CLIENT_ID`), con callback, logout y web origin en la URL de prod |
| Conexión `snippet-searcher-prod`, habilitada solo para esa SPA | Los usuarios de prod, con email y contraseña. Un usuario de dev no puede entrar a prod, y Auth0 no reusa la sesión de dev en una aplicación que no tiene su conexión |
| El flag *Enable Application Connections*, apagado | Debería evitar que Auth0 habilite todas las conexiones en cada aplicación nueva, la de dev incluida. Con la SPA de prod no alcanzó: ver abajo |

Un `check` confirma después de cada `apply` que la conexión de dev (`Username-Password-Authentication`)
no quedó habilitada para la SPA de prod. Si falla, es un warning: el `apply` termina igual.

El M2M de permissions de prod ya era propio de prod y no cambia, ni su secret.

## Requisitos

- **Un token de la Management API** del tenant: *Applications → APIs → Auth0 Management API → API
  Explorer → Create & Authorize Test Application*. Dura 24 horas.
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.6 o más nuevo, o la imagen
  `hashicorp/terraform`.

## Uso

El token se lee sin que quede en el historial ni en ningún archivo:

```bash
read -rs AUTH0_API_TOKEN && export AUTH0_API_TOKEN
```

```bash
export AUTH0_DOMAIN=dev-ghsq0rwsh5af3mz2.us.auth0.com
```

```bash
terraform init
terraform apply
```

`terraform output -raw prod_env` imprime las líneas que cambian en el ambiente de prod.

## Después del apply

1. **Las conexiones de dev, fuera de la SPA de prod.** Al crearla, Auth0 le habilitó las conexiones
   que ya existían, aunque el flag estaba apagado, y el `check` avisó. En *Applications → Snippet
   Searcher (prod) → Connections*, dejá prendida solo `snippet-searcher-prod`. Con la de dev
   prendida, la sesión de dev abre prod sin pedir login.
2. **Prod.** Cambiá en `stack/env/prod.env` (local, ignorado por git) y en
   `/etc/snippet-searcher/prod.env` en la VM de prod las líneas de `terraform output -raw prod_env`:
   `AUTH_AUDIENCE`, `AUTH0_SPA_CLIENT_ID` y `AUTH0_CONNECTIONS`.
3. **Dev.** Agregá a `stack/env/dev.env` y a `/etc/snippet-searcher/dev.env` en la VM de dev las
   conexiones de los usuarios de dev, para que su búsqueda no liste a los de prod:

   ```bash
   AUTH0_CONNECTIONS=Username-Password-Authentication,google-oauth2
   ```

4. **El deploy.** Cada VM relee su `/etc/snippet-searcher/<ambiente>.env` y vuelve a desplegar cada 5
   minutos. Para no esperar:

   ```bash
   sudo systemctl start snippet-searcher-refresh.service
   ```

## Cuidado con

- **Los usuarios de prod arrancan de cero.** Se registran en la conexión nueva, con un `sub` nuevo.
  Lo que se haya creado en prod con un usuario de dev queda a nombre de un id que ya no puede entrar.
- **El state es local** (`terraform.tfstate`, ignorado por git), igual que el de
  [`../terraform`](../terraform/README.md) y el de [`../observability`](../observability/README.md).
