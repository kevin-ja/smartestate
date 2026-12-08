# Sistema de Monitorización

Vigila la inferencia desde AWS: el **sistema** (EC2 (AWS)), la **API** (latido, errores, latencia) y el **modelo**
(Recall@10 y NDCG@10 semanales contra el benchmark). Cada alarma avisa por correo (SNS (AWS)). **No cambia nada del
servicio de inferencia**: solo lee lo que ya produce. El KPI de negocio (quality lead score) se mide fuera.

## 1. Componentes

| Componente | Qué es |
|---|---|
| **Fuentes de señales** | El log JSON por request de la API (CloudWatch Logs (AWS)), las métricas nativas de la EC2 y de DynamoDB (AWS) y las del CloudWatch Agent (AWS) |
| **Latido** | Un health check de Route 53 (AWS) que llama a `/health` desde afuera |
| **Métricas y alarmas** | Filtros que convierten el log en métricas y 9 alarmas de CloudWatch (AWS) |
| **Cálculo semanal del modelo** | Una Lambda (AWS) que cada domingo dispara EventBridge (AWS) |
| **Referencia y reportes** | El benchmark de los especialistas (`ref/benchmark/`, S3 (AWS)), el puntaje de entrenamiento de cada corrida y el reporte semanal (`runs/<run_id>/`, S3 (AWS)) |
| **Avisos** | Un topic SNS (AWS) con suscripción por correo |
| **Dashboard** | Un dashboard de CloudWatch (AWS) con sistema, API y modelo |

### 1.1. Recursos de AWS y Databricks asignados a cada componente

El monitoreo corre solo en AWS y se levanta con `make monitoring-create` (`module.monitoring`), después de la
inferencia. Databricks aparece **solo al principio, una vez por corrida**: T2 del job `smartestate_train`
(Databricks) escribe `benchmark_scores.csv`, el puntaje con el que se compara producción.

| Componente | Recursos de AWS | Recursos de Databricks |
|---|---|---|
| **Fuentes de señales** | 1. CloudWatch Logs `/smartestate/inference` (lo crea `module.inference_service`)<br>2. Métricas nativas `AWS/EC2` (CPU, `StatusCheckFailed`) y `AWS/DynamoDB` (`ThrottledRequests`)<br>3. CloudWatch Agent en la EC2 (namespace `CWAgent`: memoria y disco), instalado por Ansible; su política la da `module.inference_service` | — |
| **Latido** | 1. Route 53 health check `smartestate-monitoring-health`: HTTP a `/health` en la Elastic IP, puerto 8000, cada 30 s, desde `us-east-1`, `us-west-1` y `eu-west-1`<br>2. Sus rangos de IP (y el `global`) en el security group de la inferencia | — |
| **Métricas y alarmas** | 1. Metric filters sobre el log: `requests`, `errors_5xx` y `latency_ms` (namespace `SmartEstate/API`)<br>2. 9 alarmas `smartestate-monitoring-*` de CloudWatch | — |
| **Cálculo semanal del modelo** | 1. Lambda `smartestate-monitoring-weekly-metrics` (Python 3.12, 256 MB, 5 min), empaquetada por Terraform con `src/monitoring/weekly_metrics.py` y `src/common/ranking_metrics.py`<br>2. EventBridge: regla `cron(0 6 ? * SUN *)` (domingos 06:00 UTC)<br>3. IAM: rol `smartestate-monitoring-weekly-metrics` (consulta el log, lee `ref/benchmark/` y `runs/`, escribe solo `runs/*/metrics/`, publica en `SmartEstate/Model`)<br>4. CloudWatch Logs `/aws/lambda/smartestate-monitoring-weekly-metrics` (14 días) | — |
| **Referencia y reportes** | 1. S3 `smartestate-lake-<cuenta>/ref/benchmark/benchmark.csv` (lo suben los especialistas a mano; no es de Terraform)<br>2. S3 `runs/<run_id>/benchmark_scores.csv`<br>3. S3 `runs/<run_id>/metrics/weekly_<fecha>.csv`<br>4. S3 `runs/production.json` (dice qué corrida comparar) | — `benchmark_scores.csv` lo escribe T2 del job `smartestate_train` (por la External Location `smartestate-runs`) |
| **Avisos** | 1. SNS `smartestate-monitoring-alerts`<br>2. Suscripción por correo a `alert_email` (`.env`); vacío, no se crea | — |
| **Dashboard** | 1. CloudWatch dashboard `smartestate-monitoring` | — |

## 2. Función de cada componente

| Componente | Función |
|---|---|
| **Fuentes de señales** | Entregan lo que se vigila. El log (CloudWatch Logs (AWS)) dice código HTTP, latencia y qué recomendó cada clic; las métricas nativas y el agente (AWS), cómo está la máquina. |
| **Latido** | Prueba desde afuera que la API responde (Route 53 (AWS)). Si la EC2 muere, el latido lo nota, porque no depende de ella. |
| **Métricas y alarmas** | Convierten el log en conteos y latencias (metric filters (AWS)) y comparan cada señal con su umbral (alarmas (AWS)). |
| **Cálculo semanal del modelo** | Mide cómo recomendó realmente el sistema esa semana: Recall@10 y NDCG@10 de los clics reales contra el benchmark, y cuánto cae el NDCG respecto al de entrenamiento (Lambda (AWS)). |
| **Referencia y reportes** | El benchmark (S3 (AWS)) dice qué es relevante; `benchmark_scores.csv` (S3 (AWS)), cuánto midió la corrida en entrenamiento; `weekly_<fecha>.csv` (S3 (AWS)) queda para Business Analytics. |
| **Avisos** | Mandan un correo (SNS (AWS)) cuando una alarma se dispara y, salvo en la de `ndcg`, también cuando se recupera. |
| **Dashboard** | Muestra en una pantalla (CloudWatch (AWS)) CPU, memoria y disco; latido y DynamoDB; requests, 5xx y latencia; y NDCG@10 y Recall@10 por semana. |

### 2.1. Alarmas

| Alarma | Se dispara si | Cuando no hay datos |
|---|---|---|
| `heartbeat` | `HealthCheckStatus` < 1 durante 2 min | Cuenta como caída |
| `status-check` | `StatusCheckFailed` ≥ 1 durante 2 min | — |
| `cpu` | CPU > 80 % durante 10 min | — |
| `memory` | Memoria > 85 % durante 10 min | — |
| `disk` | Disco raíz > 80 % durante 5 min | — |
| `5xx` | Errores 5xx > 1 % de los requests en 5 min | No alarma |
| `latency-p95` | Latencia p95 de `/recommendations` > 1 s durante 10 min (el SLO) | No alarma |
| `dynamodb-throttles` | Algún `ThrottledRequests` en cualquier tabla `spots_fs_online_*` en 5 min | No alarma |
| `ndcg` | NDCG semanal de producción < 0,9 × el de entrenamiento de la misma corrida | No alarma |

## 3. Relación entre los componentes

1. En cada request, la API (EC2 (AWS)) escribe una línea en las **fuentes de señales** (CloudWatch Logs (AWS)); la EC2, DynamoDB y el agente publican sus métricas (AWS).
2. Cada 30 s, el **latido** (Route 53 (AWS)) llama a `/health` y publica `HealthCheckStatus`.
3. Las **métricas y alarmas** (CloudWatch (AWS)) leen esas señales y, si una pasa su umbral, mandan el aviso a **avisos** (SNS (AWS)), que lo envía por correo.
4. Cada domingo, EventBridge (AWS) dispara el **cálculo semanal** (Lambda (AWS)): lee los clics de la semana del log, los cruza con la **referencia** (`ref/benchmark/`, S3 (AWS)), escribe el reporte en `runs/<run_id>/metrics/` (S3 (AWS)) y publica las métricas del modelo en CloudWatch (AWS), donde las vigila la alarma `ndcg`.
5. El **dashboard** (CloudWatch (AWS)) muestra todas las métricas. Nada de esto usa Databricks; solo lee el `benchmark_scores.csv` que dejó el entrenamiento (Databricks).

```mermaid
%%{init: {"themeVariables": {"signalColor": "#000000", "signalTextColor": "#000000", "sequenceNumberColor": "#ffffff"}}}%%
sequenceDiagram
    autonumber
    participant API as Inferencia<br/>(EC2 smartestate-inference)
    participant FS as Fuentes de señales<br/>(CloudWatch Logs, métricas EC2/DynamoDB, agente)
    participant LT as Latido<br/>(Route 53 health check)
    participant MA as Métricas y alarmas<br/>(metric filters + alarmas CloudWatch)
    participant CS as Cálculo semanal<br/>(EventBridge + Lambda weekly-metrics)
    participant RR as Referencia y reportes<br/>(S3 ref/benchmark/, runs/)
    participant AV as Avisos<br/>(SNS smartestate-monitoring-alerts)
    participant DB as Dashboard<br/>(CloudWatch smartestate-monitoring)

    Note over RR: Antes, T2 del job smartestate_train (Databricks) escribe runs/run_id/benchmark_scores.csv

    rect rgb(235,245,255)
    Note over API,FS: Continuo: sistema y API
    API->>FS: una línea JSON por request (status, latencia, run_id, spot_id, n, spot_ids)
    API->>FS: CPU y status check (EC2), memoria y disco (agente), throttles (DynamoDB)
    FS->>MA: metric filters: requests, errors_5xx, latency_ms
    end

    rect rgb(235,255,235)
    Note over API,LT: Cada 30 s: latido
    LT->>API: GET /health (Elastic IP, puerto 8000, desde 3 regiones)
    API-->>LT: 200 / sin respuesta
    LT->>MA: HealthCheckStatus
    end

    rect rgb(255,250,235)
    Note over MA,AV: Alarmas
    MA->>MA: compara cada señal con su umbral
    alt pasa el umbral
        MA->>AV: ALARM
        AV->>AV: correo a alert_email
    else vuelve a la normalidad (todas menos ndcg)
        MA->>AV: OK
    end
    end

    rect rgb(245,240,255)
    Note over FS,RR: Domingo 06:00 UTC: cálculo semanal del modelo
    CS->>RR: lee ref/benchmark/benchmark.csv
    RR-->>CS: benchmark
    CS->>FS: Logs Insights: clics 200 de la semana
    FS-->>CS: run_id, spot_id, n, spot_ids
    CS->>CS: Recall@10 y NDCG@10 por clic y cobertura, por run_id
    CS->>RR: lee runs/run_id/benchmark_scores.csv (si existe)
    RR-->>CS: puntaje de entrenamiento
    CS->>RR: escribe runs/run_id/metrics/weekly_fecha.csv
    CS->>RR: lee runs/production.json
    RR-->>CS: run_id en producción
    CS->>CS: production_ndcg_ratio = NDCG producción / NDCG entrenamiento
    CS->>MA: publica métricas en SmartEstate/Model
    opt ratio < 0,9
        MA->>AV: ALARM ndcg
    end
    end

    MA->>DB: sistema, API y modelo en una pantalla
    Note over CS: Nada de esto usa Databricks: el workspace puede estar destruido
```

## 4. Pipeline de Monitorización

### 4.1. Cómo está construido el pipeline

La palabra "pipeline" se usa en **dos niveles distintos**:

**1. Señales y alarmas continuas (es infraestructura)**

No hay código propio: lo definen el Terraform de `infra/modules/monitoring` (metric filters, latido, alarmas, SNS y
dashboard, en CloudWatch, Route 53 y SNS (AWS)) y la configuración del CloudWatch Agent en `deploy/ansible/deploy.yml`.

**2. El cálculo semanal del modelo (es código)**

| Archivo | Qué hace |
|---|---|
| `src/monitoring/weekly_metrics.py` | La Lambda (AWS): consulta el log, cruza con el benchmark, escribe el reporte y publica las métricas |
| `src/common/ranking_metrics.py` | Recall@10 y NDCG@10: la misma función que usa T2 del entrenamiento (Databricks) |
| `src/inference/api.py` | Escribe la línea JSON por request que leen los metric filters y la Lambda |

**Qué es código, qué es dato y qué es salida**

| Pieza | Tipo | Dónde vive |
|---|---|---|
| Umbrales, latido y dashboard | Infraestructura | `infra/modules/monitoring` (repo; aplicado en AWS) |
| Cálculo semanal | Código | `src/monitoring/` y `src/common/` (repo; empaquetado en la Lambda (AWS)) |
| Benchmark | Dato de entrada | `ref/benchmark/benchmark.csv` (S3 (AWS)) |
| Puntaje de entrenamiento | Salida de T2 | `runs/<run_id>/benchmark_scores.csv` (S3 (AWS)) |
| Reporte semanal | Salida | `runs/<run_id>/metrics/weekly_<fecha>.csv` (S3 (AWS)) |
| Métricas del modelo | Salida | Namespace `SmartEstate/Model` (CloudWatch (AWS)) |

**Puntos clave**

- Entrenamiento y producción miden con la **misma función**, así que sus números se pueden comparar.
- La clave de cruce con el benchmark es el `spot_id` clickeado: la cascada es determinista por `run_id` y `spot_id`.
- La alarma `ndcg` compara un ratio sin `run_id`, así que sigue valiendo cuando cambia la corrida en producción.

### 4.2. Señales continuas

1. **Log por request** (CloudWatch Logs (AWS)): `status`, `latency_ms`, `run_id`, `spot_id`, `n` y `spot_ids`.
2. **Metric filters** (AWS): cuentan requests y 5xx, y toman la latencia de `/recommendations` (namespace `SmartEstate/API`).
3. **Métricas de la máquina:** CPU y status check de la EC2, memoria y disco del agente, throttles de DynamoDB (AWS).
4. **Latido** (Route 53 (AWS)): `/health` cada 30 s desde 3 regiones; marca caída tras 3 fallos.
5. **Alarmas** (CloudWatch (AWS)): comparan contra los umbrales de 2.1 y avisan por SNS (AWS).

### 4.3. Cálculo semanal del modelo

1. **Benchmark:** lee `ref/benchmark/benchmark.csv` (S3 (AWS)).
2. **Clics de la semana:** consulta el log con Logs Insights (AWS): solo respuestas 200, agrupadas por `run_id`, `spot_id`, `n` y `spot_ids`.
3. **Puntaje:** por cada clic presente en el benchmark, Recall@10 y NDCG@10 sobre los 10 primeros `spot_ids`. Los clics fuera del benchmark se reportan como cobertura.
4. **Comparación:** lee `runs/<run_id>/benchmark_scores.csv` (S3 (AWS)), el promedio que midió el entrenamiento, si existe.
5. **Reporte:** escribe una fila por corrida en `runs/<run_id>/metrics/weekly_<fecha>.csv` (S3 (AWS)).
6. **Ratio:** para la corrida de `runs/production.json` (S3 (AWS)), `production_ndcg_ratio` = NDCG de producción / NDCG de entrenamiento.
7. **Publicación:** clics, cobertura, Recall@10 y NDCG@10 por `run_id`, y el ratio, en `SmartEstate/Model` (CloudWatch (AWS)). La alarma `ndcg` salta si el ratio baja de 0,9.

A mano se puede invocar la Lambda con `{"start": ISO, "end": ISO}` para medir cualquier ventana.

## 5. MLOps – Sistema de monitorización

### 5.1. Orquestación y ejecución

- **Cómo se inicia:** `make monitoring-create`, después de `make inference-create`: necesita la EC2, su IP y su log group. Se apaga antes que ella (`make monitoring-destroy`).
- **Manual o automática:** una vez levantado, todo es automático. Señales y alarmas, siempre (CloudWatch y Route 53 (AWS)); el cálculo del modelo, cada domingo a las 06:00 UTC (EventBridge (AWS)).
- **Secuencia y dependencias:** inferencia → monitoreo → confirmar el correo de SNS (AWS). La Lambda depende del benchmark en `ref/benchmark/` y, para el ratio, de `benchmark_scores.csv` de la corrida en producción.

### 5.2. Versionamiento y reproducibilidad (poder repetir una medición y obtener lo mismo)

- **Código e infraestructura:** todo en git y Terraform (`module.monitoring`). La Lambda se empaqueta en cada `apply` desde el repo.
- **Datos:** el benchmark vive en un bucket versionado (S3 (AWS)): cada entrega de los especialistas queda como una versión.
- **Medición:** es determinista. Volver a invocar la Lambda sobre la misma ventana da el mismo reporte.

### 5.3. Trazabilidad de cada medición

- **Por semana:** `weekly_<fecha>.csv` (S3 (AWS)) guarda ventana, clics, clics en el benchmark, cobertura, Recall@10 y NDCG@10 de producción y de entrenamiento, por `run_id`.
- **Por ejecución:** la Lambda deja un resumen JSON en `/aws/lambda/smartestate-monitoring-weekly-metrics` (CloudWatch Logs (AWS)).
- **Por alarma:** el historial de cada alarma queda en CloudWatch (AWS), y cada aviso llega por correo (SNS (AWS)).

### 5.4. CI/CD (revisiones y despliegue automáticos)

- **Validaciones automáticas:** los tests del monitoreo (`tests/test_monitoring.py`) corren en el workflow `Inference` (GitHub), en cada PR y push que toque `src/monitoring/` o `src/common/ranking_metrics.py`.
- **Pruebas:** la función de métricas con casos calculados a mano, el cruce con el benchmark, el reporte, el ratio y el caso de respuesta vacía.
- **Despliegue:** manual, con `make monitoring-create`. El workflow `Infra` (GitHub) no lo cubre: solo aplica `module.inference_service`.
- **Prueba de punta a punta:** `make monitoring-test`: tráfico sintético (`tests/performance/smoke.py`) y `tests/performance/verify_monitoring.py`.

### 5.5. Gestión de artefactos y modelos

- **Qué corrida se vigila:** la de `runs/production.json` (S3 (AWS)), para el ratio y la alarma `ndcg`. Las demás corridas que hayan recibido clics también se reportan.
- **Retención:** los reportes semanales viven en la carpeta de su corrida (`runs/<run_id>/metrics/`, S3 (AWS)) y se borran con ella cuando la limpieza del entrenamiento (Databricks) la elimina. Los logs duran 14 días (CloudWatch Logs (AWS)).
- **Pendientes:** el benchmark es sintético (generado con un LLM) hasta que los especialistas entreguen el suyo; los umbrales son iniciales, sin tráfico real; una alarma avisa, pero no hay recuperación automática de la EC2 (AWS).

## 6. Setup

Levanta el sistema desde cero con un comando. La lógica vive en `setup/monitoring/` y los datos en `.env`.

**Antes:**

- La inferencia arriba (`make inference-create`): el monitoreo vigila esa EC2.
- En `.env`, `ALERT_EMAIL`: el correo que recibe las alarmas.

| Comando | Qué hace |
|---|---|
| `make monitoring-check` | Revisa qué está listo y qué falta. Solo lee |
| `make monitoring-create` | Crea lo que falte, en 3 pasos: requisitos, `module.monitoring` y la confirmación del correo de SNS (espera a que hagas clic en *Confirm subscription*) |
| `make monitoring-test` | Opcional, ~9 min: tráfico sintético y `tests/performance/verify_monitoring.py` (log, Lambda semanal y producción vs entrenamiento) |
| `make monitoring-destroy` | Destruye el monitoreo. Siempre antes de `make inference-destroy` |

**Paso a paso:** `make monitoring-check` → `make monitoring-create` → confirmar el correo → `make monitoring-test` →
al terminar, `make monitoring-destroy` y después `make inference-destroy`.
