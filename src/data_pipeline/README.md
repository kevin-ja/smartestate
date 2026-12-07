
# 1. Ingesta

Es T1, el data pipeline del entrenamiento: convierte los CSV de origen en el feature store offline
(`smartestate.feature_store_offline.spots_fs_offline`). Corre en Databricks; los datos viven en S3.
Diseño completo en `docs/entrenamiento.md` §4.

**Sin tablas intermedias** (`docs/entrenamiento.md` §4.2): `bronze`, `silver` y `gold` son nombres de DataFrames en
memoria dentro de una sola task, no tablas. Unity Catalog solo tiene el schema `feature_store_offline`
(`infra/uc/`). Lo único que se escribe es la cuarentena y el feature store offline.

| Etapa | Módulo | Entra | Sale (en memoria) |
|---|---|---|---|
| 0 · Ingesta | `ingestion.py` | `raw/` | `bronze` + cuarentena |
| 2 · Limpieza | `cleaning.py` | `bronze` | `silver` |
| 3 · Preprocesamiento | `preprocessing.py` | `silver` | `gold` |
| 4 · Feature engineering | `feature_engineering.py` | `gold` | features |

`pipeline.py` encadena las etapas; `storage.py` hace las dos escrituras al final, después de todas las
validaciones: si algo aborta, no se escribe nada.

`contract/` guarda el contrato de datos:

| Archivo | Contenido |
|---|---|
| `schema.py` | Header esperado de cada CSV, nombre final, tipo y formato de cada columna, y schema de `bronze`, `silver` y `gold` |
| `rules.py` | Reglas de validación: clave, cuarentena, umbrales de aviso, dominios de `gold` |
| `null_baseline.json` | D8: tasa de nulos esperada por `sector × columna`, calculada sobre `data/` |

**Correr T1 como job** (Asset Bundle en `bundles/data/`, job `smartestate_train`):

```bash
# El workspace y el login de smartestate-dev los deja make training-create (pasos 08 y 12)
bash scripts/bundle.sh data validate
bash scripts/bundle.sh data deploy -t dev
bash scripts/bundle.sh data run data_pipeline -t dev --params ingest_date=2026-09-26
```

- El job corre `unit_tests` → `data_pipeline` (T1) → `modeling` (T2) → `validate_fs` → `materialization` (T3).
- Corre como el SP `smartestate-jobs`, en un job cluster con la policy `smartestate-jobs`
  (1 nodo `r5d.xlarge`, con el instance profile de DynamoDB).
- En producción lo despliega y lanza el workflow Training desde `main` (`docs/entrenamiento.md` §5.4).
- `ingest_date` toma por defecto la fecha del run; `--params` la fija para reprocesar.
- `scripts/bundle.sh` toma la URL del workspace y el SP de los jobs de `terraform output`, y el bucket de
  `AWS_ACCOUNT_ID` en `.env`, solo para ese proceso. Fija el perfil `smartestate-dev`: sin él, el CLI usaría el
  `default_profile`, que es el SP de IaC (admin de cuenta).

**Correr la ingesta desde un notebook** (desarrollo, en la Git folder; no escribe nada):

```python
from src.data_pipeline import ingestion
from src.data_pipeline.contract.schema import RAW_ATTRIBUTES_COLUMNS, RAW_SPOTS_COLUMNS
folder = "s3://smartestate-lake-<cuenta>/raw/ingest_date=2026-09-26"
ingested = ingestion.transform(ingestion.extract(spark, f"{folder}/data.csv", RAW_SPOTS_COLUMNS),
                               ingestion.extract(spark, f"{folder}/data_at.csv", RAW_ATTRIBUTES_COLUMNS))
```

---

## Etapa 0 · Ingesta

Lee los dos CSV, los tipa, los une, los valida y los deja en `bronze` (en memoria). **No corrige valores**: eso es limpieza.

```
Extract → Schema → Parsing → Join + proyección → Validación → Storage
```

### 1. Extract ✅

No hay carga previa a Databricks: el cluster lee directo de S3 (External Location `raw`).

```python
spark.read.csv(f"{raw_root}/ingest_date={ingest_date}/data.csv", ...)
```

- Cada carga manual crea una carpeta `raw/ingest_date=YYYY-MM-DD/` con `data.csv` y `data_at.csv`.
- **Qué carpeta se lee entra por parámetro:** `--ingest-date 2026-09-26`. Es explícito y permite
  reprocesar una carga vieja.

### 2. Schema ✅

Se escribe en `contract/schema.py`, en dos partes:

1. **Columnas esperadas del CSV**: nombre original, en orden. Si el header cambia, se aborta.
2. **Schema destino** (`StructType`): nombre final, tipo y nulabilidad.

Sobreviven **25 columnas, `spot_id` incluido**: 18 de `data.csv` y 7 de `data_at.csv`
(lista en `EDA.md` · Apéndice). Las 7 descartadas solo se revisan en el header.

| CSV | Nombre final | Tipo |
|---|---|---|
| `Spot ID` / `spot_id` | `spot_id` | long, **no nulo** |
| `Spot Sector ID` | `sector_id` | int |
| `Spot Type ID` | `type_id` | int |
| `Spot Modality` | `modality` | string |
| `Spot Latitude` / `Spot Longitude` | `latitude` / `longitude` | double |
| `Spot Municipality` / `Spot State` | `municipality` / `state` | string |
| `Spot Title` / `Spot Description` | `title` / `description` | string |
| `Spot Area In Sqm` | `area_sqm` | double |
| `Spot Price Sqm Mxn Rent` / `Sale` | `rent_price_sqm` / `sale_price_sqm` | double |
| `Spot Price Total Mxn Rent` / `Sale` | `rent_price_total` / `sale_price_total` | double |
| `Spot Maintenance Cost Mxn ($)` | `maintenance_cost` | double |
| `User ID` | `user_id` | long |
| `Spot Created Date` | `created_date` | date |
| `security_type` | `security_type` | string (el JSON se parsea en `gold`) |
| `floor_material` | `floor_material` | string |
| `charging_ports` · `number_of_elevators` · `parking_spaces` · `building_status` · `natural_light` | igual | int |

### 3. Parsing ✅

Todo se lee como `string` (con `multiLine`: 210 descripciones traen saltos de línea) y se convierte
al tipo del schema. **Un parser por tipo de formato, no código por columna**: el contrato dice de qué
tipo es cada columna.

| Formato | Columnas | Regla | Ejemplo |
|---|---|---|---|
| **number** | ids, área, precios, mantenimiento, atributos enteros | quitar `,` y castear al tipo del schema | `"1,531,035"` → `1531035` |
| **coordinate** | `latitude`, `longitude` | número + hemisferio; `S`/`W`/`O` → negativo | `"99.2° W"` → `-99.2` |
| **date** | `created_date` | formato `MMMM d, yyyy` | `"January 5, 2024"` → `2024-01-05` |
| **text** | el resto | tal cual | — |
| **vacío** | todas | `""` → `null` | — |

- **Solo funciones nativas de Spark** (`regexp_replace`, `try_cast`, `try_to_timestamp`), sin UDFs:
  más rápido, y las `try_*` se comportan igual con ANSI encendido o apagado.
- **Si un valor no parsea, se aborta** (contrato de `EDA.md`). Fallo = valor original no vacío que
  queda `null`. El error dice columna, cuántos y 3 ejemplos.
- **No se limpia nada**: ni `trim`, ni normalización, ni rangos o categorías. Eso es `silver`/`gold`.
- `spot_id` trae coma en **los dos** CSV (`"20,215"`): el join va después del parseo.

Verificado sobre `data/`: las 2.500 filas parsean con estas reglas.

### 4. Join + proyección ✅

- Une `data.csv` × `data_at.csv` por `spot_id`. **Solo aquí**: el resto del pipeline ve una tabla.
- Deja las 25 columnas del schema, ya renombradas.
- **Aviso** si cruza menos del 99% de los `spot_id` (hoy: 100%, 1:1).

### 5. Validación ✅

Schema y Parsing revisan **formato** ("es un número"). Esto revisa **valor** ("es un número correcto").
Va después del join: D8 mide por sector, y los atributos no tienen sector hasta unirse.

Recibe una tabla y devuelve tres cosas: filas buenas, filas en cuarentena y avisos.

| Acción | Regla | Por qué |
|---|---|---|
| **Abortar** | `spot_id` repetido | El lote está mal; un duplicado se multiplica en el join |
| **Cuarentena** · `out_of_bbox` | coordenada fuera de México | Fila mala aislada; la corrida sigue |
| **Cuarentena** · `unknown_sector` | `sector_id` ∉ {9, 11, 13, 15} | Un código nuevo es decisión de negocio |
| **Aviso** | nulos por `sector × columna` > línea base + 15 pp (D8) | Señal del origen; no bloquea en v1 |

- Las reglas se declaran en `contract/` (nombre, condición, acción); `ingestion.py` solo las aplica.
  Regla nueva = una línea en el contrato.
- Los avisos van al log de la corrida.

### 6. Storage ✅

| Salida | Contenido |
|---|---|
| `bronze` (DataFrame en memoria) | Filas buenas; sigue a limpieza |
| **`runs/<run_id>/quarantine.parquet`** | Filas en cuarentena + columna `reason`. Solo para auditar |

`raw/` nunca se toca. La cuarentena se escribe con `overwrite`: un *repair run* del mismo `run_id` es
idempotente. Ningún pipeline la lee.

---

# 2. Limpieza

* Corrige valores de `bronze` y aplica reglas de negocio.
*  **No borra filas**: marca.

```
Load → Sector → Candidates → State → Outliers → Validation
```

| # | Paso | Columna | Acción | Por qué |
|---|---|---|---|---|
| 0 | **Load** | todas | Recibe `bronze`; si el schema no es el contrato de bronze, **aborta** | No limpiar algo que no se conoce |
| 1 | **Sector** | `sector_id` | `13 → 12` (Retail); guarda `sector_id_original` | D1: supuesto no confirmado, reversible |
| 2 | **Candidates** | `type_id` | `is_candidate = False` si es `Complex` | D2: fuera del caso de uso |
| 3 | **State** | `state` | Solo llena vacíos con el catálogo INEGI (ver abajo). Marca `state_mismatch` | Monitoreo de calidad y deriva; no entra al modelo |
| 4 | **Outliers** | `rent_price_sqm`, `sale_price_sqm` | IQR sobre log, k=1.5, por sector × intención → `is_price_outlier` | Un outlier distorsiona `f(r)` |
| 4 | **Outliers** | `area_sqm` | Mismo criterio, por sector → `is_area_outlier` | Insumo del vector tabular |
| 5 | **Validation** | — | **Aborta** si filas silver ≠ bronze o sector ∉ {9, 11, 12, 15}. **Aviso** si queda `state` nulo | La limpieza no pierde ni inventa filas |

Todo outlier también pone `is_candidate = False`. Los límites se calculan **solo con candidatos** y
se aplican a todas las filas: los Complex (edificios completos) estiran el rango hasta que no se marca
nada (Office: 2–918.617 m² con todo, 11–4.207 m² solo candidatos). Un grupo con menos de 20
candidatos no se marca (D11).

**Resumen en el log.** Cada corrida termina con una línea:
`silver: N rows · candidates · price_outliers · area_outliers · state_mismatch · warnings`.
Verifica el job sin notebook y sirve de monitoreo de calidad.

### State con INEGI

Catálogo: `ref/inegi/municipalities.csv` (API INEGI, 32 estados, 2.478 municipios). Misma ruta en el
repo (copia local, no se versiona) y en el bucket, que es de donde lo lee el job (D9).

1. **Nombre único en el catálogo** → estado directo.
2. **Nombre ambiguo** (18 municipios, p. ej. Benito Juárez) → estado del centroide más cercano entre
   los `(municipio, estado)` observados con estado válido. Lineal: 2–3 candidatos por fila.
3. **Sin resolver** → `null` + aviso (hoy 3 filas).
4. **Alias:** `Solidaridad → Playa del Carmen` (renombrado; el catálogo ya no lo trae).

**`state` declarado nunca se sobrescribe.** En los 7 casos donde municipio y estado no cuadran, la
coordenada coincide con el estado: el error está en el municipio. Se marcan `state_mismatch = True`.

### Qué no hace

No imputa nulos estructurales, no filtra sin descripción (D3), no parsea `security_type` ni
normaliza `floor_material` o texto (Etapa 3).

---

# 3. Preprocesamiento

* Convierte `silver` en una **tabla de negocio legible, sin nada que dependa de un modelo**.
* **No borra filas:** `gold` tiene las mismas filas que `silver`.
* No escala ni genera embeddings: eso lo hace el pipeline de ML (Etapa 4).

```
Load → Text → Security → Floor → Domains → Validation
```

| # | Paso | Columna | Acción | Por qué |
|---|---|---|---|---|
| 0 | **Load** | todas | Recibe `silver`. Si el schema no coincide con `SILVER_SCHEMA`, **aborta** | No procesar algo que no se conoce |
| 1 | **Text** | `title`, `description` | Quita espacios sobrantes, pasa los saltos de línea a espacio y normaliza Unicode. **No** pasa a minúsculas ni quita acentos o stopwords. Un texto vacío queda como `null`. Crea `text = title + ". " + description` (sin descripción, `text = title`) y `has_description` | SBERT necesita texto natural. `has_description` permite medir aparte los inmuebles sin descripción (D3) |
| 2 | **Security** | `security_type` | Pasa el JSON en texto a una lista de enteros, ordenada y sin repetidos. Acepta los dos formatos que llegan: `[1, 2]` y `["1", "2"]`. Si un valor no se puede leer, **aborta** | Nunca se convierte a `null` en silencio |
| 3 | **Floor** | `floor_material` | La misma limpieza que el paso 1 (espacios, saltos de línea, Unicode; vacío → `null`). **Sin catálogo** | Es texto libre (84 variantes); lo interpreta SBERT en la Etapa 4 (D18) |
| 4 | **Domains** | `building_status`, `natural_light` | Un valor fuera de dominio pasa a `null` y deja un **aviso** con el conteo. Dominios: `building_status` ∈ {1, 2, 3}; `natural_light` entre 1 y 100 (porcentaje, `metadatos.pdf`). Los nulos de origen no avisan | Un valor imposible distorsiona el escalado y la similitud de todo el sector. La fila no se borra |
| 5 | **Validation** | — | **Aborta** si `gold` no cumple `GOLD_SCHEMA` o si el número de filas ≠ el de `silver` | Esta etapa no pierde ni inventa filas |

### Contrato (`contract/`)

| Archivo | Qué se agrega |
|---|---|
| `schema.py` | `GOLD_SCHEMA` |
| `rules.py` | `GOLD_DOMAINS`: columna → condición SQL de valor válido (paso 4). Una regla nueva es una línea, no código |

### Decisiones cerradas

| # | Decisión |
|---|---|
| 1 | El pipeline de ML también corre en **Databricks**. La inferencia corre en AWS (EC2) |
| 2 | `gold` vive solo en memoria; la única tabla es `spots_fs_offline` (Delta, en `feature_store_offline`) |
| 3 | **Sin particiones.** `Rent & Sale` sigue como una sola fila y se filtra con `in` al consultar. Si algún día hace falta, se agrega *liquid clustering* |
| 4 | Los no candidatos **entran** a `gold` con `is_candidate`; el pipeline de ML los filtra |
| 5 | La intención se llama `intent` donde se use |
| 6 | Las URLs y los teléfonos de `description` no se tratan en v1 |
| 7 | `floor_material` no se clasifica en `gold`: se limpia y el pipeline de ML lo agrega al texto de SBERT (D18) |

**Resumen en el log.** Igual que en `silver`, cada corrida termina con una línea:
`gold: N rows · with_description · building_status_nulled · natural_light_nulled · warnings`.

### Qué no hace

No hace escalado, embeddings, vectores por sector ni `cluster_id`. Tampoco imputa nulos estructurales ni vuelve a revisar outliers.
