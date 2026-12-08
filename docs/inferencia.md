# Sistema de Inferencia

API en FastAPI dentro de un contenedor Docker en una EC2 (AWS): recibe el `spot_id` del inmueble que el usuario
clickeó y devuelve el top N de inmuebles parecidos, solo sus `spot_id`. **No entrena ni procesa datos**: sirve la
corrida que indica `runs/production.json` (S3 (AWS)). Debe responder en menos de 1 segundo por clic.

## 1. Componentes

| Componente | Qué es |
|---|---|
| **Almacén de artefactos (corrida en producción)** | El mismo almacén `runs/` (S3 (AWS)) que llena el entrenamiento. La inferencia solo usa la carpeta de la corrida que sirve (`runs/<run_id>/`) y el archivo que indica cuál es (`runs/production.json`) |
| **Feature store online** | La tabla de DynamoDB (AWS) de esa corrida (`spots_fs_online_<run_id>`), con las features de todos los inmuebles |
| **Motor de inferencia** | Un contenedor Docker con la API en una EC2 (AWS), siempre encendida, con su red propia (VPC (AWS)), su IP fija (Elastic IP (AWS)) y el security group (AWS) que decide quién puede llamarla |
| **Almacén de imágenes** | Las imágenes Docker de la API en ECR (AWS), una por commit |
| **Logs** | Una línea por request en CloudWatch Logs (AWS), que también usa el monitoreo. Se guardan en el almacenamiento propio de CloudWatch, no en el lake (S3) |

### 1.1. Recursos de AWS y Databricks asignados a cada componente

La inferencia corre solo en AWS. Databricks aparece **al principio, una vez por corrida**: el job de entrenamiento
`smartestate_train` (Databricks) escribe los artefactos y crea la tabla de DynamoDB (AWS). Después, la API no usa nada
de Databricks y el workspace (Databricks) puede estar destruido.

| Componente | Recursos de AWS | Recursos de Databricks |
|---|---|---|
| **Almacén de artefactos (corrida en producción)** | 1. S3 `smartestate-lake-<cuenta>/runs/<run_id>/` (`geo_index.joblib`, `reranker_params.json`)<br>2. S3 `smartestate-lake-<cuenta>/runs/production.json` | — Los artefactos los escribe T2 del job `smartestate_train` (por la External Location `smartestate-runs`). `production.json` lo escribe el CD (GitHub), no Databricks |
| **Feature store online** | 1. DynamoDB `spots_fs_online_<run_id>` (cobro por request; no es de Terraform) | — La crea y llena T3 del job `smartestate_train`, con `publish_table` de Databricks Feature Engineering |
| **Motor de inferencia** | 1. EC2 `smartestate-inference` `t3.small` (Amazon Linux 2023, disco gp3 de 20 GB cifrado), administrada por SSM, sin SSH<br>2. IAM: rol e instance profile `smartestate-inference` (lee `runs/`, `GetItem`/`BatchGetItem` en `spots_fs_online_*`, baja la imagen de ECR, escribe logs)<br>3. VPC propia `10.20.0.0/24` con una subnet pública, sin NAT ni balanceador<br>4. Elastic IP<br>5. Gateway endpoints de S3 y DynamoDB (el tráfico no sale a internet)<br>6. Security group: puerto 8000 solo para las IP de `.env` y los rangos de Route 53 del latido | — |
| **Almacén de imágenes** | 1. ECR `smartestate-inference` (escaneo al subir; guarda las últimas 5) | — |
| **Logs** | 1. CloudWatch Logs `/smartestate/inference`: almacenamiento propio de CloudWatch, administrado por AWS (no es un bucket de S3); se lee con la consola o Logs Insights y AWS borra cada línea a los 14 días | — |

## 2. Función de cada componente

| Componente | Función |
|---|---|
| **Almacén de artefactos (corrida en producción)** | Entrega a la API (EC2 (AWS)) los dos artefactos que carga al arrancar: el GeoIndex (índice geográfico de los candidatos) y los parámetros del re-ranker. `runs/production.json` (S3 (AWS)) dice qué corrida es; cambiarlo es la forma de pasar otra corrida a producción. |
| **Feature store online** | Entrega en cada clic las features del inmueble clickeado y de sus candidatos (DynamoDB (AWS)). Es de la misma corrida que el GeoIndex, así que nunca se mezclan versiones. |
| **Motor de inferencia** | Corre la cascada en cada clic: filtra por zona, tipo y modalidad, ordena por parecido y precio, y diversifica el top N. Si el contenedor se cae, Docker lo levanta solo en la EC2 (AWS). Su red le da una dirección fija (Elastic IP (AWS)), deja entrar solo a quien debe (security group (AWS)) y conecta la EC2 con S3 y DynamoDB por dentro de AWS (gateway endpoints (AWS)). |
| **Almacén de imágenes** | Guarda cada imagen construida (ECR (AWS)), etiquetada con su commit, para desplegarla o volver a una anterior. |
| **Logs** | Guardan en CloudWatch Logs (AWS) qué recomendó cada request (`run_id`, clic, `n`, `spot_ids`), su código HTTP y su latencia. Pasados 14 días los clics crudos se pierden; lo que se conserva es el reporte semanal que la Lambda del monitoreo escribe en `runs/<run_id>/metrics/` (S3 (AWS)). |


## 3. Relación entre los componentes

1. Antes, el job de entrenamiento (Databricks) deja los artefactos en el **almacén de artefactos** (S3 (AWS)) y crea su tabla en el **feature store online** (DynamoDB (AWS)).
2. Al desplegar, el CD (GitHub Actions (GitHub), por SSM (AWS)) arranca el **motor** (EC2 (AWS)) con un `run_id` y una imagen del **almacén de imágenes** (ECR (AWS)), y solo si queda sano escribe ese `run_id` en `runs/production.json` (S3 (AWS)).
3. Al arrancar, el motor carga del **almacén de artefactos** (S3 (AWS)) el GeoIndex y los parámetros, por dentro de AWS (gateway endpoint (AWS)).
4. En cada clic, el request llega al **motor** por su Elastic IP, si el security group (AWS) lo permite; el motor lee el **feature store online** (DynamoDB (AWS)) de la misma corrida, por dentro de AWS (gateway endpoint (AWS)), y escribe una línea en los **logs** (CloudWatch Logs (AWS)).
5. El motor llega a S3, DynamoDB, ECR y CloudWatch Logs (AWS) con el instance profile `smartestate-inference` (AWS), sin llaves en la imagen. No usa nada de Databricks.

```mermaid
%%{init: {"themeVariables": {"fontSize": "20px", "signalColor": "#000000", "signalTextColor": "#000000", "sequenceNumberColor": "#ffffff"}, "sequence": {"useMaxWidth": false, "messageFontSize": 20, "noteFontSize": 20, "actorFontSize": 20}}}%%
sequenceDiagram
    autonumber
    participant AI as Almacén de imágenes<br/>(ECR)
    participant ME as Motor de inferencia<br/>(EC2 + Docker)
    participant AA as Almacén de artefactos<br/>(S3 runs/)
    participant FSOn as Feature store online<br/>(DynamoDB)
    participant LG as Logs<br/>(CloudWatch Logs)

    rect rgb(235,245,255)
    Note over AI,ME: Despliegue
    ME->>AI: baja la imagen del commit
    AI-->>ME: imagen
    end

    rect rgb(235,255,235)
    Note over ME,AA: Arranque, con el run_id de production.json
    ME->>AA: lee geo_index.joblib y reranker_params.json
    AA-->>ME: GeoIndex y parámetros
    Note over ME: /health pasa de 503 a 200
    end

    rect rgb(245,240,255)
    Note over ME,LG: Cada clic
    ME->>FSOn: lee el clickeado (GetItem)
    FSOn-->>ME: sus 8 columnas
    alt no existe
        Note over ME: responde 404
    else existe
        ME->>ME: filtros 1 y 2 con el GeoIndex
        ME->>FSOn: lee los candidatos (BatchGetItem)
        FSOn-->>ME: sus 7 columnas
        ME->>ME: filtros 3A similitud, 3B precio y 3C diversidad
        Note over ME: responde run_id y spot_ids
    end
    ME->>LG: una línea JSON del request
    end
```

## 4. Pipeline de Inferencia

### 4.1. Lógica de filtrado

Cada clic responde a una pregunta: ¿qué otros inmuebles le mostramos a quien miró este? Los filtros 1 y 2
descartan lo que no sirve. Los filtros 3A, 3B y 3C no descartan: ordenan lo que quedó. El problema de negocio
está en `README.md` §1.

```
inventario → Filtro 1 (zona) → Filtro 2 (sector y modalidad) → hasta 300 candidatos
           → Filtro 3A (similitud) → Filtro 3B (precio) → Filtro 3C (diversidad) → top N
```

**Filtro 1 · Zona**
- **Qué:** deja solo los inmuebles cercanos al clic.
- **Por qué:** un inmueble a 80 km no es una recomendación, es ruido.
- **Cómo:** busca a 5 km. Si junta menos de 50, abre a 10 km y luego a 15 km, sin pasar de ahí. Se queda con
  los 300 más cercanos. Si a 15 km hay menos de 50, sigue con los que haya, aunque sean 3.

**Filtro 2 · Sector y modalidad**
- **Qué:** deja solo los del mismo sector (industrial, oficina, retail o terreno) que compartan al menos una
  modalidad (renta o venta).
- **Por qué:** quien busca naves no quiere oficinas, y un lead de renta no vale nada frente a un inmueble solo
  en venta.
- **Cómo:** compara `sector_id` y `modality_mask`. Un inmueble en renta y venta compite con uno solo en renta.

Los filtros 1 y 2 corren juntos, en memoria, en una sola búsqueda del GeoIndex (un BallTree con distancia
haversine). Solo entran al GeoIndex los candidatos: nunca un `Complex` (un edificio que agrupa inmuebles) ni
los outliers de precio o área. Si nada pasa, la respuesta va vacía: no se rellena con inmuebles lejanos o de
otro sector.

**Filtro 3A · Similitud**
- **Qué:** mide qué tan parecido es cada candidato al clic (`sim`, de 0 a 1).
- **Por qué:** todos los candidatos son válidos. Ahora la pregunta es cuál se parece más.
- **Cómo:** coseno entre los datos físicos (`tab_vector`) y entre los textos (`nlp_vector`), pesados 0.6 y
  0.4. Si a uno de los dos le falta una señal, se usa la otra. Terreno no tiene datos físicos: usa solo el texto.

**Filtro 3B · Precio**
- **Qué:** entre parecidos, baja a los más caros y sube un poco a los más baratos.
- **Por qué:** a igual parecido, el más barato le sirve más al usuario. Pero el precio no debe voltear el
  orden entre uno relevante y uno que no lo es.
- **Cómo:** `r` = precio por m² del candidato ÷ precio por m² del clic, en la modalidad que comparten. `r`
  se convierte en un factor `f(r)` entre 0.7 y 1.1, plano desde `r` = 0.5 hacia abajo y desde `r` = 2 hacia
  arriba (un -60% no es ganga, es que no es comparable). Sin precio comparable, `f(r)` = 1. Puntaje: `sim × f(r)`.

**Filtro 3C · Diversidad**
- **Qué:** evita que el top N sean clones.
- **Por qué:** diez inmuebles casi iguales no le dan opciones al usuario.
- **Cómo:** arma el top N de uno en uno. Cada vez que entra un inmueble de un grupo (`cluster_id`, del
  K-means del entrenamiento), el puntaje del resto de ese grupo se multiplica por 0.85.

Los valores (radios, mínimos, topes, pesos, `f(r)` y 0.85) son iniciales, por calibrar. Los de 3A a 3C viven en
`src/training/config/reranker_params.yml`. Los del filtro 1, en `src/inference/recommender.py`.

### 4.2. Cómo está construido el pipeline

La palabra "pipeline" se usa en **dos niveles distintos**:

**1. El servicio: la cascada por clic (es código)**

`src/inference/` define qué pasa en cada clic. Corre dentro de la imagen Docker (`src/inference/Dockerfile`, en ECR
(AWS)) con dos procesos de `uvicorn`, uno por vCPU de la EC2 (AWS).

| Archivo | Qué hace |
|---|---|
| `api.py` | La API: endpoints, arranque y una línea de log por request (CloudWatch Logs (AWS)) |
| `artifacts.py` | Lee de S3 (AWS) el GeoIndex y los parámetros al arrancar |
| `online_store.py` | Lee DynamoDB (AWS) en tandas de 100, con reintentos |
| `recommender.py` | La cascada: filtros, re-ranker y diversidad, con sus valores (radio, mínimos y topes) |

**2. Los artefactos de la corrida (vienen del entrenamiento en Databricks)**

| Pieza | Tipo | Dónde vive |
|---|---|---|
| Cascada y sus valores | Código | `src/inference/recommender.py` (repo; viaja en la imagen de ECR (AWS)) |
| GeoIndex | Artefacto `geo_index.joblib` | `runs/<run_id>/` (S3 (AWS)) |
| Pesos del re-ranker (`w_tab`, `w_nlp`, `f_bounds`, `δ`) | Artefacto `reranker_params.json` | `runs/<run_id>/` (S3 (AWS)) |
| Features de cada inmueble y su `cluster_id` | Tabla | `spots_fs_online_<run_id>` (DynamoDB (AWS)) |

**Puntos clave**

- La inferencia no habla con MLflow ni con nada de Databricks: el workspace puede estar destruido.
- El K-means no corre aquí. Su resultado, el `cluster_id`, ya viene en DynamoDB (AWS).
- La clase `GeoIndex` (`src/common/geo_index.py`) está en la imagen: joblib la necesita para abrir el archivo.

### 4.3. Arranque

1. Lee de S3 (AWS) `geo_index.joblib` y `reranker_params.json` de la corrida indicada (`RUN_ID`).
2. Prepara la lectura de `spots_fs_online_<run_id>` (DynamoDB (AWS)), con el instance profile de la EC2 (AWS), sin llaves en la imagen.
3. Recién entonces `/health` responde 200. Antes, la API responde 503.

### 4.4. Cada clic

`GET /recommendations/{spot_id}?n=10` (`n` de 1 a 50), por la Elastic IP (AWS) y el puerto 8000:

1. **Lectura del clickeado** (1 lectura a DynamoDB (AWS)): trae de una vez las 8 columnas que usa la cascada (ubicación, tipo, modalidad, vectores y precios). Si no existe, responde 404.
2. **Filtros 1 y 2** (en memoria, sin leer la base): el GeoIndex deja los inmuebles cercanos, del mismo sector y con modalidad compartida. Máximo 300, sin el propio clic (§4.1).
3. **Lectura de candidatos** (DynamoDB (AWS), en tandas de 100 en paralelo): trae solo las 7 columnas que usa la cascada.
4. **Filtro 3A · Similitud:** qué tan parecidos son, por sus datos físicos y por su texto (*coseno*: más alto, más parecido).
5. **Filtro 3B · Precio:** entre parecidos, baja a los más caros y sube un poco a los más baratos, dentro de un tope.
6. **Filtro 3C · Diversidad:** arma el top N de uno en uno, castigando repetir grupo (`cluster_id`) para que no salgan clones.
7. **Respuesta:** `{"run_id": ..., "spot_ids": [...]}`. Puede traer menos de N, o ninguno.
8. **Log:** una línea JSON en `/smartestate/inference` (CloudWatch Logs (AWS)).

Endpoints operativos: `/health` (¿ya cargó?) y `/version` (qué `run_id` y parámetros tiene cargados).

## 5. MLOps – Sistema de inferencia

### 5.1. Orquestación y ejecución

- **Cómo se inicia:** el workflow `Inference` (GitHub). En cada push a `main` que toque la API, construye y despliega. A mano, despliega otro `run_id` con la imagen actual.
- **Manual o automática:** la API está siempre encendida mientras exista la EC2 (AWS). Levantar y apagar la infraestructura es manual (`make inference-create`, `make inference-destroy`).
- **Secuencia y dependencias:** tests unitarios → imagen → tests de integración contra el contenedor → push a ECR (AWS) → Ansible por SSM (AWS) reemplaza el contenedor → revisa `/health` y que `/version` tenga el `run_id` esperado → actualiza `runs/production.json` (S3 (AWS)). Si un paso falla, no sigue y `runs/production.json` no cambia. Si falla la revisión, el contenedor anterior ya se quitó: hay que volver a desplegar.

### 5.2. Versionamiento y reproducibilidad (poder repetir una respuesta y obtener lo mismo)

- **Código:** cada imagen (ECR (AWS)) se etiqueta con el commit que la construyó. `runs/production.json` (S3 (AWS)) guarda el `run_id` y esa etiqueta.
- **Corrida:** GeoIndex, parámetros (S3 (AWS)) y features (DynamoDB (AWS)) salen del mismo `run_id`, así que una respuesta depende solo de la corrida y del clic.
- **Infraestructura:** todo en Terraform (`module.inference_service`). Un cambio pasa por plan, aprobación y apply en el workflow `Infra` (GitHub).

### 5.3. Trazabilidad de cada respuesta

- **Por request:** una línea JSON en `/smartestate/inference` (CloudWatch Logs (AWS)) con `run_id`, el `spot_id` clickeado, `n`, los `spot_ids` devueltos en orden, el código HTTP y la latencia.
- **En la respuesta:** el `run_id` viaja en el cuerpo, y `/version` dice qué corrida y parámetros están cargados.
- **Uso:** de esas líneas salen las métricas y alarmas de la API y la medición semanal del modelo (`docs/monitorizacion.md`).

### 5.4. CI/CD (revisiones y despliegue automáticos)

- **Validaciones automáticas:** en cada PR, el workflow `Inference` (GitHub) corre los tests unitarios de la API y del monitoreo.
- **Pruebas:** la cascada (filtros, fórmulas y casos sin datos), la lectura de DynamoDB, los códigos 200, 404, 422 y 503, y una prueba de integración contra el contenedor real, S3 (AWS) y DynamoDB (AWS).
- **Construcción y publicación:** la imagen se construye para `linux/amd64` y se sube a ECR (AWS) con la etiqueta del commit.
- **Despliegue:** Ansible por SSM (AWS), sin abrir el puerto 22. GitHub entra a AWS por OIDC, sin llaves: el rol `smartestate-github-deploy` (AWS) solo desde `main` y `smartestate-github-terraform` (AWS) solo desde los environments `terraform-plan` y `production` (GitHub). Los roles del CI/CD (`module.cicd`) los aplica una persona, para que un workflow no amplíe sus propios permisos.

#### 5.4.1. Casos que cubre el CI/CD

| Caso | Se dispara con | Qué hace | Resultado |
|---|---|---|---|
| PR que toca la API | Pull request | Tests unitarios de la API y del monitoreo | Revisión del cambio. Nada se despliega |
| Cambio de código | Push a `main` | Tests → imagen → integración → ECR → Ansible | Imagen nueva con la misma corrida |
| Promover el champion | `make inference-deploy RUN_ID=…` | Mismo flujo con la imagen actual y otro `run_id` | La API sirve esa corrida |
| Rollback | `make inference-deploy RUN_ID=<anterior>` | Igual que promover | Vuelve la corrida anterior |
| La imagen ya no está en ECR (tras `inference-destroy`) | Workflow a mano | La construye desde `main` | Despliega igual |
| Cambio en la infra de la inferencia | Push a `main` (workflow `Infra`) | Plan → espera tu aprobación → apply | Infra actualizada |
| Un paso falla | Cualquiera | No sigue y GitHub avisa por correo | `runs/production.json` no cambia |
| EC2 apagada | Push o a mano | Se detiene al buscar la instancia | Falla claro: `make inference-create` |

### 5.5. Gestión de artefactos y modelos

- **Qué corrida se sirve:** la de `runs/production.json` (S3 (AWS)). El entrenamiento solo mueve el champion (`runs/champion.json`, S3 (AWS)); el pase a producción es manual (`make inference-deploy RUN_ID=…`, que lanza el workflow `Inference` con ese `run_id`).
- **Rollback:** lanzar el workflow `Inference` (GitHub) con el `run_id` anterior. No se reconstruye nada: su tabla (DynamoDB (AWS)) y sus artefactos (S3 (AWS)) siguen existiendo, porque la limpieza del entrenamiento nunca borra la corrida en producción.
- **Imágenes:** ECR (AWS) guarda las últimas 5.
- **Pendientes:** si la EC2 (AWS) se cae, una alarma avisa pero no hay recuperación automática. El acceso sigue limitado a las IP de `.env`. Los parámetros de la cascada siguen en sus valores iniciales.

## 6. Setup

Levanta el sistema desde cero con un comando. La lógica vive en `setup/inference/` y los datos en `.env`.

**Antes:**

- El entrenamiento creado (`make training-create`) y al menos una corrida (`make training-run`). El workspace puede
  estar apagado: la inferencia no lo usa.
- En `.env`, `INFERENCE_ALLOWED_CIDRS` con tu IP (p. ej. `203.0.113.10/32`): la API solo acepta esas IP y el setup la
  consulta desde tu máquina.

| Comando | Qué hace |
|---|---|
| `make inference-check` | Revisa qué está listo y qué falta. Solo lee |
| `make inference-create` | Crea lo que falte, en 6 pasos: CI/CD, GitHub, EC2 y despliegue de la corrida en producción (o del champion, la primera vez). **Desde el paso 04 cobra** |
| `make inference-deploy RUN_ID=…` | Pasa una corrida a producción (promover o rollback) |
| `make inference-destroy` | Destruye lo que cobra: EC2, IP, red, ECR y logs. Antes, `make monitoring-destroy` si el monitoreo está arriba |

**Paso a paso:** `make inference-check` → `make inference-create` → llamar a la API → al terminar,
`make inference-destroy`.

```bash
ip=$(terraform -chdir=infra output -raw inference_public_ip)
curl "http://$ip:8000/recommendations/20215?n=5"
# {"run_id":"13668511934521","spot_ids":[23011,20355,15841,19380,17422]}
```
