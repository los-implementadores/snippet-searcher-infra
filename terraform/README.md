# Terraform: las VMs

Crea en Azure una VM por ambiente (`dev` y `prod`), lista para recibir el stack de Docker Swarm.
Nada más: el stack, nginx y los secrets van después, a mano o desde la CI.

## Qué crea cada ambiente

Todo en su propio resource group, `snippet-searcher-<ambiente>`. Borrar el resource group borra el
ambiente entero.

| Recurso | Para qué |
|---|---|
| Red virtual y subnet `swarm` | Red privada del ambiente. La VM tiene la IP fija `10.x.1.10` |
| Network security group | Desde internet entran solo el 22 (SSH), el 80 y el 443. Servicios, bases, Redis y el asset-service quedan adentro del Swarm |
| IP pública estática | No cambia al apagar la VM, así que el DNS sigue apuntando bien. Con `dns_label`, Azure da además `<label>.<región>.cloudapp.azure.com` |
| VM Ubuntu 24.04 (`Standard_B2s` por defecto: 2 vCPU y 4 GB) | Con disco SSD de 64 GB y diagnóstico de arranque (consola serie en el portal) |
| Apagado automático (opcional) | Por defecto, `dev` se apaga a las 2 AM (hora argentina) para no gastar créditos. Con `auto_start_time = "0800"`, Logic Apps la enciende todos los días a las 08:00 |

En el primer arranque, cloud-init ([`cloud-init.yaml.tftpl`](modules/swarm-node/cloud-init.yaml.tftpl)):

- actualiza los paquetes;
- deja SSH solo con claves y sin root;
- instala Docker Engine desde el repo oficial, con rotación de logs de containers (10 MB × 5);
- crea 2 GB de swap, como margen para las JVMs y las bases en 4 GB de RAM;
- inicia Swarm con la VM como manager y le pone la etiqueta `environment=<ambiente>`;
- si se pasa `deploy_ssh_public_key`, crea el usuario `deploy`, en el grupo `docker`, para el job de
  deploy de la CI.

## Requisitos

- [Terraform](https://developer.hashicorp.com/terraform/install) 1.6 o más nuevo (OpenTofu también
  sirve).
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli), con la cuenta de la suscripción
  de Azure for Students:

```bash
az login
```

```bash
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
```

## Uso

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # completar las claves públicas
terraform init
terraform plan
terraform apply
```

Al terminar, `terraform output nodes` muestra la IP, el DNS y el comando de SSH de cada ambiente.
Para empezar solo con `dev`, sacá `prod` de `environments` en `terraform.tfvars`.

cloud-init tarda unos minutos después del `apply`. Para saber cuándo termina, entrá por SSH:

```bash
cloud-init status --wait
```

Y comprobá que Swarm esté arriba:

```bash
docker node ls
```

## Después del apply (a mano, porque llevan secretos)

Ningún secreto pasa por Terraform: quedarían en el state y en los datos de la VM.

1. **DNS.** Apuntá el dominio de DuckDNS a la IP pública, o usá el nombre de `dns_label`.
2. **Imágenes.** En cada VM, `docker login ghcr.io` con un token personal con scope `read:packages`.
3. **Secrets de Swarm.** Contraseñas de Postgres, license key de New Relic y lo que haga falta de
   Auth0, con `docker secret create`.
4. **Stack y nginx.** Pendiente en este repo.
5. **Deploy desde la CI.** La clave privada del usuario `deploy` y la IP van como secrets de GitHub.

## Cuidado con

- **cloud-init corre solo la primera vez.** Cambiarlo no toca las VMs que ya existen
  (`ignore_changes`): si no, Terraform reemplazaría la VM y su disco, con las bases adentro. Para
  aplicarlo a una VM existente, corré los comandos a mano o recreala a propósito con
  `terraform apply -replace=...`.
- **`terraform destroy` borra los discos**, y con ellos las bases de datos. No hay backups todavía.
- **El state es local** (`terraform.tfstate`, ignorado por git). Solo quien hizo el `apply` puede
  cambiar la infraestructura. Para compartirlo, ver abajo.
- **El SSH queda abierto a internet**, porque los runners de GitHub no tienen IP fija. Sin
  contraseñas no se puede forzar, pero el log se llena de intentos. Si el deploy no entra por SSH,
  restringilo con `ssh_source_prefixes`.
- **Costos.** Una `Standard_B2s` prendida todo el mes, con su disco y su IP, consume una parte
  importante de los créditos de Azure for Students. Revisalo en la
  [calculadora de precios](https://azure.microsoft.com/pricing/calculator/) y apagá lo que no uses.
- **Región y tamaño.** Azure for Students puede no permitir algunas regiones o tamaños. Si el `apply`
  falla por eso, cambiá `location` o `vm_size`.

## Estado compartido

Para que el equipo comparta el state, creá una vez una storage account (el nombre tiene que ser único
en todo Azure):

```bash
az group create -n snippet-searcher-tfstate -l eastus2
```

```bash
az storage account create -n <nombre> -g snippet-searcher-tfstate --sku Standard_LRS --min-tls-version TLS1_2
```

```bash
az storage container create -n tfstate --account-name <nombre> --auth-mode login
```

Después descomentá el bloque `backend "azurerm"` de [`versions.tf`](versions.tf) y corré
`terraform init -migrate-state`.

## Lo que no hace

- **Workers.** Cada ambiente es un Swarm de un solo nodo. Para sumar un worker, creá otra VM en la
  misma subnet y unila con `docker swarm join-token worker`. Los puertos de Swarm ya están abiertos
  dentro de la red.
- **Disco aparte para los datos.** Los volúmenes viven en el disco del sistema.
- **Agente de infraestructura de New Relic** (CPU, memoria y disco del host, y la alerta de "dejó de
  reportar"). Necesita la license key, así que va en el stack o se instala a mano.

### Encendido diario

`auto_start_time` es opcional por ambiente, en formato HHMM y hora argentina. Dev usa `0800`; prod queda deshabilitado. El apagado de dev sigue a las 02:00. Una Logic App de consumo corre fuera de la VM, con identidad administrada y un rol que solo permite leer y encender esa VM. No necesita claves ni una VM prendida para ejecutar el horario.

El workflow `snippet-searcher-dev-start` y el trigger `daily-start-argentina` aparecen en el mismo resource group de dev. El primer horario es la próxima ocurrencia de las 08:00; para validar sin esperar, ejecutar el trigger desde Azure. El timer de CD de la VM retoma automáticamente dos minutos después de arrancar.
