# Sistema de Entrenamiento

Job `smartestate_train` (Databricks): **unit_tests** (tests del código) → **T1 data_pipeline** (de los CSV al feature
store offline) → **T2 modeling** (K-means por sector, GeoIndex y `cluster_id`) → **validate_fs** (puerta de datos) →
**T3 materialization** (publica en DynamoDB (AWS)). Si la corrida supera al modelo en uso, se promueve sola como
**champion**. El pase a producción lo hace una persona.

## 1. Componentes

| Componente | Qué es |
|---|---|
| **Fuente de datos** | Los dos CSV de inmuebles (`data.csv` y `data_at.csv`), por lote (`raw/`, S3 (AWS)), el catálogo INEGI y el benchmark (`ref/`, S3 (AWS)) y el modelo SBERT preentrenado (`models/`, S3 (AWS)) |
| **Motor de entrenamiento** | Un job (Databricks) con cinco pasos sobre un cluster (Databricks; sus EC2 (AWS)) de un solo nodo que nace y muere con el job |
| **Feature store offline** | La tabla Delta `spots_fs_offline` en Unity Catalog (Databricks; sus archivos, en S3 (AWS)): una fila por inmueble, con sus features y su `cluster_id` |
| **Feature store online** | Una tabla de DynamoDB (AWS) por corrida (`spots_fs_online_<run_id>`), copia del offline; la lee la inferencia |
| **MLflow** | MLflow (Databricks): registra cada corrida (datos, parámetros, métricas, commit). Vive en el workspace (Databricks) y se pierde al destruirlo |
| **Almacén de artefactos** | La carpeta de cada corrida (`runs/<run_id>/`, S3 (AWS)) y los punteros `runs/champion.json` y `runs/production.json` (S3 (AWS)) |

### 1.1. Recursos de AWS y Databricks asignados a cada componente

| Componente | Recursos de AWS | Recursos de Databricks |
|---|---|---|
| **Fuente de datos** | 1. S3 `smartestate-lake-<cuenta>/raw/` (versionado; pasa a Glacier IR a los 90 días; sus versiones viejas no caducan)<br>2. S3 `smartestate-lake-<cuenta>/ref/` (catálogo INEGI, benchmark) y `models/` (modelo SBERT)<br>3. IAM: rol `smartestate-data-pipeline` (lee `raw/`, `ref/` y `models/`) | 1. Storage Credential `smartestate-lake` (registra el rol `smartestate-data-pipeline` (AWS) en Unity Catalog)<br>2. External Locations `smartestate-raw`, `smartestate-ref` y `smartestate-models`, de solo lectura |
| **Motor de entrenamiento** | 1. EC2 del cluster, que Databricks lanza en esta cuenta: 1 nodo `r5d.xlarge` on-demand<br>2. Red del workspace, administrada por Databricks (VPC con NAT Gateway); se destruye con el workspace<br>3. S3 `smartestate-dbx-root-<cuenta>` (bucket raíz del workspace)<br>4. IAM: rol `smartestate-databricks-crossaccount` (deja a Databricks lanzar las EC2) | 1. Workspace clásico `smartestate`; se destruye al cerrar cada sesión<br>2. Metastore de Unity Catalog `smartestate-us-east-1`<br>3. Job `smartestate_train` (Asset Bundle `bundles/data/`, no Terraform)<br>4. Cluster policy `smartestate-jobs`: fija el nodo, el runtime `18.x-scala2.13` y el instance profile de DynamoDB<br>5. Service principal `smartestate-jobs`, en el grupo `smartestate-pipeline`: corre el job (*run_as*)<br>6. Service principal `smartestate-cicd`, en el grupo `smartestate-engineers`: despliega el bundle desde GitHub (OIDC) |
| **Feature store offline** | 1. S3 `smartestate-lake-<cuenta>/feature_store_offline/` (versiones viejas caducan a 30 días)<br>2. IAM: rol `smartestate-data-pipeline` (escribe ahí) | 1. Catálogo `smartestate` y schema `feature_store_offline` (grants a los grupos `smartestate-engineers` y `smartestate-pipeline`)<br>2. External Location `smartestate-feature_store_offline`<br>3. Tabla Delta `spots_fs_offline` y sus copias `spots_fs_offline_<run_id>` (las crea el job, no Terraform) |
| **Feature store online** | 1. DynamoDB `spots_fs_online_<run_id>` (la crea T3, cobro por request; no es de Terraform)<br>2. IAM: rol e instance profile `smartestate-dynamodb-publish` (solo DynamoDB, sin acceso al lake) | 1. Instance profile `smartestate-dynamodb-publish` (AWS) registrado en el workspace y habilitado a los dos grupos<br>2. Cliente de Databricks Feature Engineering (`publish_table`), que crea y llena la tabla |
| **MLflow** | — | 1. MLflow administrado del workspace, experimento `/Shared/smartestate-train` (lo crea el bundle). Se pierde al destruir el workspace |
| **Almacén de artefactos** | 1. S3 `smartestate-lake-<cuenta>/runs/` (versiones viejas caducan a 30 días)<br>2. IAM: rol `smartestate-data-pipeline` (lee y escribe ahí) | 1. External Location `smartestate-runs`, de lectura y escritura |

## 2. Función de cada componente

| Componente | Función |
|---|---|
| **Fuente de datos** | Guarda cada lote tal como llega, en su carpeta (`raw/ingest_date=<fecha>/`, S3 (AWS)). Es el punto de partida de todo entrenamiento. |
| **Motor de entrenamiento** | Ejecuta el entrenamiento bajo demanda: crea el cluster (Databricks), corre los pasos en orden y lo apaga.<br>1. **`unit_tests`**: corre los tests en el cluster (Databricks); si el código está roto, no se paga lo demás.<br>2. **T1 `data_pipeline`**: valida, limpia y transforma los CSV, y escribe el feature store offline (Databricks).<br>3. **T2 `modeling`**: entrena los K-means, arma el GeoIndex y agrega el `cluster_id`.<br>4. **`validate_fs`**: revisa la tabla ya escrita (Databricks); si falla, no se publica nada.<br>5. **T3 `materialization`**: publica en DynamoDB (AWS), promueve si corresponde y borra corridas viejas. |
| **Feature store offline** | Es la fuente de verdad del entrenamiento: una sola tabla (Databricks) con todos los inmuebles, que T1 reescribe completa y T2 completa con el `cluster_id`. |
| **Feature store online** | Entrega a la inferencia, en milisegundos, las features de cualquier inmueble. Una tabla (DynamoDB (AWS)) por corrida, para que features y modelos sean siempre de la misma corrida. |
| **MLflow** | Deja registro de cada corrida (MLflow (Databricks)) para compararlas: datos leídos, hiperparámetros, métricas, tiempos y commit del código. |
| **Almacén de artefactos** | Guarda en S3 (AWS) lo que la inferencia necesita (GeoIndex y parámetros) y lo que audita cada corrida. Los punteros (S3 (AWS)) dicen qué corrida es el champion y cuál está en producción. |

## 3. Relación entre los componentes

1. El motor (Databricks) lee un lote de la **fuente de datos** (S3 (AWS)) y escribe el **feature store offline** (Databricks) (T1).
2. T2 lee el feature store offline (Databricks), guarda sus artefactos en el **almacén** (S3 (AWS)) y vuelve a escribir la tabla (Databricks) con el `cluster_id`.
3. T3 copia la tabla al **feature store online** (DynamoDB (AWS)) y, si la corrida gana, mueve `runs/champion.json` (S3 (AWS)).
4. Cada paso anota en **MLflow** (Databricks). La inferencia nunca lee MLflow: solo el almacén (S3 (AWS)) y el feature store online (DynamoDB (AWS)).
5. El motor llega a S3 (AWS) por Unity Catalog (Databricks: Storage Credential y External Locations, con el rol `smartestate-data-pipeline` (AWS)) y a DynamoDB (AWS) por el instance profile del cluster (AWS, registrado en Databricks).

+

```mermaid
%%{init: {"themeVariables": {"fontSize": "20px", "signalColor": "#000000", "signalTextColor": "#000000", "sequenceNumberColor": "#ffffff"}, "sequence": {"messageFontSize": 20, "noteFontSize": 20, "actorFontSize": 20}}}%%
sequenceDiagram
    autonumber
    participant FD as Fuente de datos<br/>(S3 raw/, ref/, models/)
    participant ME as Motor de entrenamiento<br/>(Job Databricks)
    participant FSO as Feature store offline<br/>(Delta spots_fs_offline)
    participant ML as MLflow<br/>(Databricks)
    participant AA as Almacén de artefactos<br/>(S3 runs/)
    participant FSOn as Feature store online<br/>(DynamoDB spots_fs_online_run_id)

    Note over ME: El job crea el cluster, corre los pasos en orden y lo apaga

    rect rgb(235,245,255)
    Note over ME: unit_tests
    ME->>ME: corre los tests del codigo
    end

    rect rgb(235,255,235)
    Note over ME,FSO: T1 data_pipeline
    ME->>FD: lee un lote (data.csv, data_at.csv, ref/inegi/, models/)
    FD-->>ME: CSV, catalogo INEGI, SBERT
    ME->>ME: valida, limpia y transforma
    ME->>AA: guarda la cuarentena (runs/run_id/quarantine.parquet)
    ME->>FSO: escribe spots_fs_offline (una fila por inmueble)
    ME->>ML: registra T1 (datos, parametros, metricas, commit)
    end

    rect rgb(255,250,235)
    Note over ME,AA: T2 modeling
    ME->>FSO: lee features
    FSO-->>ME: features por inmueble
    ME->>ME: entrena K-means por sector, arma GeoIndex, calcula cluster_id
    ME->>AA: lee runs/champion.json y los K-means y PCA del champion
    AA-->>ME: champion actual
    ME->>ME: compara corrida vs champion en uso (silhouette)
    ME->>FD: lee ref/benchmark/
    FD-->>ME: benchmark
    ME->>ME: calcula Recall@10 y NDCG@10
    ME->>AA: guarda artefactos de la corrida y metrics.json con quien gana (runs/run_id/)
    ME->>FSO: reescribe spots_fs_offline con cluster_id
    ME->>ML: registra T2
    end

    rect rgb(255,240,240)
    Note over ME,FSO: validate_fs (puerta de datos)
    ME->>FSO: revisa la tabla ya escrita
    FSO-->>ME: OK / falla
    alt falla
        Note over ME: no se publica nada
    else OK
        Note over ME: sigue T3
    end
    end

    rect rgb(245,240,255)
    Note over ME,FSOn: T3 materialization
    ME->>FSO: clona spots_fs_offline_run_id (copia congelada)
    ME->>FSOn: publish_table crea/llena spots_fs_online_run_id
    ME->>FSOn: prueba de humo: lee un candidato
    FSOn-->>ME: fila publicada
    ME->>ME: la compara con su fila del offline
    ME->>AA: lee metrics.json de la corrida (decidido en T2)
    AA-->>ME: gana / no gana
    opt la corrida supera al champion
        ME->>AA: mueve runs/champion.json a la corrida
    end
    ME->>AA: borra carpetas de corridas viejas
    ME->>FSOn: borra tablas de corridas viejas
    ME->>FSO: borra copias congeladas viejas
    ME->>ML: registra T3
    end

    Note over ME: apaga el cluster

    Note over AA: El pase a produccion (runs/production.json) lo hace una persona
    Note over FSOn: La inferencia solo lee Feature store online y Almacen de artefactos, nunca MLflow
```



## 4. Pipeline de Entrenamiento

### 4.1. Cómo está construido el pipeline

La palabra "pipeline" se usa en **dos niveles distintos**:

**1. Job de Databricks: la orquestación (es código)**

Define **qué pasos corren y en qué orden**. Está en `bundles/data/resources/data_pipeline_job.yml` (un *Asset Bundle*
(Databricks): la definición del job como archivo) y encadena cinco scripts, cada uno en su propia task del mismo
cluster (Databricks):

1. `src/training/data/jobs/run_tests.py`
2. `src/training/data/jobs/run_data_pipeline.py` (T1)
3. `src/training/model/jobs/run_modeling.py` (T2)
4. `src/training/model/jobs/run_validate_fs.py`
5. `src/training/model/jobs/run_materialization.py` (T3)

Cada task corre solo si la anterior terminó bien. Todas reciben el mismo `run_id`: el `job.run_id` (Databricks).

**2. Pipelines de `pyspark.ml`: la preparación de las features (son artefactos)**

Dentro de T1, el vector tabular de cada sector se arma con un `Pipeline` de `pyspark.ml`:

> `log1p` → Imputer (media) → StandardScaler → + one-hot / multi-hot

Este pipeline **aprende** de los candidatos (media y desviación de cada columna) y se guarda en MLflow (Databricks),
uno por sector. La inferencia no lo usa: lee las features ya calculadas.

**Qué es código y qué es artefacto**

| Pieza | Tipo | Dónde vive |
|---|---|---|
| Orquestación (job) | Código | `bundles/data/` (repo; se despliega en Databricks) |
| Ingesta, limpieza, preprocesamiento y FE | Código | `src/training/data/` (repo) |
| Modelado, validación y materialización | Código | `src/training/model/` (repo) |
| Parámetros del re-ranker y retención | Configuración | `src/training/config/reranker_params.yml`, `src/training/config/retention.yml` (repo) |
| Preparador del vector tabular (por sector) | Artefacto `PipelineModel` | MLflow (Databricks) |
| K-means y PCA (por sector) | Artefactos `kmeans.joblib`, `pca.joblib` | `runs/<run_id>/` (S3 (AWS)) |
| GeoIndex | Artefacto `geo_index.joblib` | `runs/<run_id>/` (S3 (AWS)) |
| Parámetros del re-ranker | Artefacto `reranker_params.json` (copia de `src/training/config/`) | `runs/<run_id>/` (S3 (AWS)) |

**Puntos clave**

- La inferencia solo carga `geo_index.joblib` y `reranker_params.json` (S3 (AWS)). El K-means no se carga: su resultado, el `cluster_id`, ya viene en DynamoDB (AWS).
- La clase `GeoIndex` vive en `src/common/geo_index.py`. Si se mueve o se renombra, hay que volver a entrenar: joblib guarda esa ruta.
- Los parámetros del re-ranker se cambian solo en `src/training/config/` y exigen una corrida nueva.

### 4.2. T1 · data_pipeline

Todo ocurre en memoria del cluster (Databricks); solo se escribe al final, después de todas las validaciones. Si algo
aborta, no se escribe nada.

1. **Ingesta** (leer los datos): lee los dos CSV del lote (`raw/`, S3 (AWS)) con su esquema declarado, los une por `spot_id` y aparta las filas malas (fuera de México o con sector desconocido) a la cuarentena. Si falta una columna o un tipo no cuadra, se detiene.
2. **Limpieza:** recodifica el sector 13 a 12 (Retail), completa el estado con el catálogo INEGI (`ref/`, S3 (AWS)) y marca como no candidatos los `Complex` y los precios o áreas atípicos (*outliers*: valores muy lejos del resto). No borra filas.
3. **Preprocesamiento:** normaliza los textos, convierte `security_type` en lista y anula valores fuera de rango.
4. **Feature engineering** (convertir cada inmueble en números comparables):
   - `tab_vector`: los datos físicos del inmueble, escalados dentro de su sector (*escalar*: que ninguna columna pese más solo por tener números grandes);
   - `nlp_vector`: título y descripción convertidos en un vector de 768 números con SBERT (un modelo de lenguaje que pone textos parecidos cerca; se lee de `models/`, S3 (AWS));
   - `modality_mask`: renta, venta o ambas, como 1, 2 o 3.
5. **Guardado:** la cuarentena en `runs/<run_id>/quarantine.parquet` (S3 (AWS)) y la tabla `spots_fs_offline` (Databricks), reescrita completa con `cluster_id` vacío.
6. **Registro en MLflow** (Databricks): los CSV leídos con su huella digital (*MD5*: un código que cambia si el archivo cambia), conteos, tiempos y los preparadores de cada sector.

### 4.3. T2 · modeling

1. **Lectura:** carga los candidatos del feature store offline (Databricks).
2. **Entrenamiento** (el modelo aprende): por cada sector reduce el texto con un PCA (*PCA*: resume 768 números en menos, conservando lo importante) y entrena un K-means (agrupa los inmuebles parecidos) para cada combinación de varianza del PCA y cantidad de grupos (*k*, de 4 a 12). Gana la de mejor *silhouette* (puntaje de qué tan separados y compactos quedan los grupos).
3. **GeoIndex:** arma el índice geográfico con los candidatos, para que la inferencia filtre por zona sin leer la base.
4. **Evaluación:** mide al champion actual (`runs/champion.json`, S3 (AWS)) sobre estos mismos candidatos y decide si esta corrida lo supera.
5. **Benchmark:** corre la cascada sobre los inmuebles del benchmark (`ref/benchmark/`, S3 (AWS)) y guarda su Recall@10 y NDCG@10. Solo se registra; no decide nada.
6. **Guardado:** los artefactos en `runs/<run_id>/` (S3 (AWS)), el registro en MLflow (Databricks) y, al final, el `cluster_id` en el feature store offline (Databricks).

### 4.4. validate_fs

Revisa la tabla ya escrita (`spots_fs_offline`, Databricks) con los datos reales de la corrida: columnas y tipos,
`spot_id` único y sin vacíos, y que todo candidato tenga lo que la inferencia necesita. Si falla, T3 no corre.

### 4.5. T3 · materialization

1. **Copia congelada:** clona la tabla como `spots_fs_offline_<run_id>` (Databricks), para auditar y volver atrás con los datos exactos.
2. **Publicación:** copia la tabla a DynamoDB (AWS) como `spots_fs_online_<run_id>`, con `publish_table` de Databricks Feature Engineering (Databricks).
3. **Prueba de humo** (*smoke test*: una lectura de prueba): lee un candidato de la tabla nueva (DynamoDB (AWS)), por la misma llave que usa la inferencia, y lo compara con su fila del offline (Databricks).
4. **Promoción:** si T2 dijo que esta corrida gana, `runs/champion.json` (S3 (AWS)) pasa a apuntarla.
5. **Limpieza:** borra las corridas más viejas en S3 (AWS), DynamoDB (AWS) y las copias congeladas (Databricks). Nunca borra la corrida actual, el champion ni la que está en producción.

## 5. MLOps – Sistema de entrenamiento

### 5.1. Orquestación y ejecución

- **Cómo se inicia:** desde GitHub Actions (GitHub), con el workflow `Training`. Una persona lo lanza; no pide aprobación.
- **Manual o automática:** siempre manual. No hay entrenamientos programados: el workspace (Databricks) se destruye al cerrar cada sesión.
- **Secuencia y dependencias:** el workflow (GitHub) corre los tests en Docker, despliega el bundle con el código de `main` y lanza el job (Databricks). Cada task espera a la anterior. Si una falla, las siguientes no corren, llega un correo y se puede relanzar desde la que falló (*repair run*, Databricks), con el mismo `run_id`.

### 5.2. Versionamiento y reproducibilidad (poder repetir un entrenamiento y obtener lo mismo)

- **Código:** vive en git (GitHub). Cada corrida anota en MLflow (Databricks) el *commit* desde el que se desplegó. El deploy se rechaza si hay cambios sin commit.
- **Datasets:** cada lote vive en su carpeta (`raw/ingest_date=<fecha>/`, S3 (AWS)). El bucket (S3 (AWS)) es versionado y en `raw/` las versiones viejas no caducan: un CSV reemplazado sigue recuperable por su huella.
- **Features y artefactos:** cada corrida deja una copia congelada del feature store (`spots_fs_offline_<run_id>`, Databricks) y sus artefactos en `runs/<run_id>/` (S3 (AWS)).
- **Entorno:** el runtime (Databricks) está fijo (`18.x-scala2.13`) y MLflow (Databricks) guarda las versiones de Spark, Python y cada paquete.
- **Prueba:** tres corridas sobre los mismos datos dieron el mismo `cluster_id` y los mismos vectores, bit a bit.

### 5.3. Experiment Tracking (bitácora de entrenamientos)

- **Registro:** todo queda en MLflow (Databricks), en el experimento `/Shared/smartestate-train`, un run por corrida. Como MLflow se pierde al destruir el workspace (Databricks), las métricas también quedan en `runs/<run_id>/metrics.json` (S3 (AWS)).
- **Hiperparámetros** (ajustes que se eligen antes de entrenar): rango de k, varianzas del PCA, semilla (*seed*: fija el azar para que el resultado se repita) y `n_init`; además, los parámetros del re-ranker.
- **Métricas:** silhouette por sector y ponderado, el del champion, Recall@10 y NDCG@10 del benchmark, conteos y tiempos por etapa.
- **Identificación:** cada corrida tiene su `run_id`, el mismo en MLflow (Databricks), en `runs/<run_id>/` (S3 (AWS)) y en DynamoDB (AWS).

### 5.4. CI/CD (revisiones y despliegue automáticos)

- **Validaciones automáticas:** en cada PR y push a `main` que toque el entrenamiento, el workflow `Training` (GitHub) corre los tests en Docker, con Spark. No entrena: es gratis.
- **Pruebas del pipeline:** cubren el contrato de datos, el feature engineering, el K-means, el GeoIndex, la evaluación contra el champion, la puerta de datos y la limpieza.
- **Despliegue del entrenamiento:** al lanzarlo a mano, el workflow (GitHub) despliega el bundle desde `main` como el service principal `smartestate-cicd` (Databricks; entra por OIDC, sin secretos) y corre el job (Databricks). Terraform deja en GitHub la URL del workspace (Databricks) y los IDs que necesita.

#### 5.4.1. Casos que cubre el CI/CD

| Caso | Se dispara con | Qué hace | Resultado |
|---|---|---|---|
| PR que toca el entrenamiento | Pull request | Tests en Docker, con Spark | Revisión del cambio. No toca Databricks: gratis |
| Merge a `main` | Push a `main` | Los mismos tests | Igual: no entrena |
| Entrenar | `make training-run` o el workflow a mano | Tests → deploy del bundle desde `main` → job `smartestate_train` | Corrida nueva; pasa a champion si gana |
| Workspace apagado | `make training-run` | Se detiene antes del deploy | Falla claro y sin costo: `make training-create` |
| Un test falla | Cualquiera | No sigue | Nada se despliega ni entrena |
| Cambio en docs, inferencia o infra | Push | Nada (filtro por carpetas) | — |

### 5.5. Gestión de artefactos y modelos

- **Almacenamiento:** cada corrida en `runs/<run_id>/` (S3 (AWS)) y su tabla en DynamoDB (AWS). MLflow (Databricks) solo guarda la ruta, porque se pierde con el workspace.
- **Serialización** (guardar el modelo en un archivo para usarlo después): K-means, PCA y GeoIndex en joblib; parámetros y métricas en JSON.
- **Retención:** se conservan las últimas 5 corridas (`src/training/config/retention.yml`), además del champion y la de producción, en S3 (AWS), DynamoDB (AWS) y las copias congeladas (Databricks).
- **Criterios para promover:** automático. La corrida pasa a champion (`runs/champion.json`, S3 (AWS)) si su silhouette ponderado supera al del champion por más de 0,01, medidos sobre los mismos candidatos. El pase a producción (`runs/production.json`, S3 (AWS)) es manual (`make inference-deploy RUN_ID=…`) y lo hace una persona; volver atrás es desplegar otro `run_id`.
- **Pendiente:** la evaluación solo mide el K-means, no el re-ranker, y los artefactos no tienen checksum.

## 6. Setup

Levanta el sistema desde cero con un comando. La lógica vive en `setup/training/` y los datos en `.env` (sin
secretos: los inicios de sesión son en el navegador).

**Antes, una sola vez:**

- Databricks: una cuenta donde seas *account admin*.
- AWS: IAM Identity Center con tu usuario. El paso 02 genera las políticas y dice qué crear en la consola.
- GitHub: el repo (o tu fork), con `gh` y permisos de admin.
- `cp .env.example .env` y completarlo.

| Comando | Qué hace |
|---|---|
| `make training-check` | Revisa qué está listo y qué falta. Solo lee |
| `make training-create` | Crea lo que falte, en 14 pasos: sesiones, estado de Terraform, workspace, Unity Catalog, datos y bundle. **Desde el paso 08 cobra** |
| `make training-run` | Lanza el workflow `Training`. `INGEST_DATE=AAAA-MM-DD` opcional |
| `make training-destroy` | Destruye lo que cobra: workspace, NAT y VPCs. Nunca el lake, los datos ni el metastore |

**Paso a paso:** `make training-check` → `make training-create` (abre el navegador para AWS, Databricks y el usuario
diario) → `make training-run` → al terminar, `make training-destroy`. Repetir cualquier comando es seguro: hace solo lo
que falta. Cada ejecución deja su registro en `setup/logs/`.
