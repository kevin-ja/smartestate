# Tests

**En una línea:** arma 8 spots de prueba, los pasa por el feature engineering con un SBERT falso y revisa que salga exactamente lo que dice el contrato. Lo mismo para el modelado (T2), la puerta de datos y la limpieza de T3, la API de inferencia y el monitoreo.

## Para qué

Para encontrar errores del código en segundos y gratis, antes de pagar un cluster en Databricks.

## Cómo

1. Docker arma una máquina igual a la del cluster (Python, Java, Spark).
2. Se crean 8 spots inventados: oficinas, industriales y locales, con y sin descripción.
3. Se procesan con un SBERT falso: rápido y sin bajar el modelo real.
4. Se compara el resultado con lo esperado. Si algo no cuadra, el test falla.

## Qué revisa

`test_training_pipeline.py` tiene una sección por paso del entrenamiento. `test_inference.py` revisa el servicio, sin AWS. `test_monitoring.py` revisa Recall@10, NDCG@10 y la Lambda semanal (`docs/monitorizacion.md`).

**T1 · datos → feature store**

| Test | Pregunta que responde |
|---|---|
| `schema_and_validation` | ¿Las columnas y sus tipos son los del contrato? |
| `tab_vector_dims` | ¿Cada sector tiene un vector del largo correcto? |
| `scaler_fits_on_candidates_only` | ¿La escala se calcula sin los outliers? |
| `null_is_zero_after_scaling` | ¿Un dato vacío queda en 0? |
| `binaries` | ¿La seguridad de una oficina pasa a sí/no? |
| `modality_mask` | ¿Renta, venta y ambos quedan como 1, 2 y 3? |
| `nlp_vector` | ¿Sin descripción no hay vector; con descripción, sí? |
| `cluster_id_is_null` | ¿El grupo queda vacío para que lo llene el modelado? |
| `validate_aborts_on_repeated_id` | ¿Se detiene si un spot aparece dos veces? |
| `fs_offline_ddl` | ¿La tabla se crea con su llave y tipos correctos? |
| `encode_with_progress_keeps_order` | ¿Codificar SBERT por bloques conserva el orden de los textos? |
| `stage_records_time_and_keeps_the_error` | ¿Una etapa que falla queda medida y el error sigue subiendo? |
| `sample_resources_logs_machine_state` | ¿El monitoreo registra CPU y memoria durante la etapa? |
| `spark_probes_measure_each_factor` | ¿Corren todas las sondas de diagnóstico? |
| `spark_probes_never_fail_the_run` | ¿Una sonda que falla deja terminar T1? |

**T2 · modelado, `validate_fs` y T3 · DynamoDB**

- **T2, en una línea:** ubica 5 spots inventados alrededor de un clic y revisa que solo salgan los cercanos,
  del mismo tipo y con la misma modalidad; además, que los grupos del K-means salgan bien y siempre iguales.
- **T3, en una línea:** le da una lista de corridas viejas y revisa que se borren las correctas y queden las
  N más nuevas (los tests usan N = 3; en producción es `keep_runs: 5`, `src/training/config/retention.yml`).
- **Lo que no se prueba aquí:** publicar en DynamoDB y leer de vuelta. Eso necesita AWS real y se revisa
  en cada corrida, dentro del código.

| Test | Pregunta que responde |
|---|---|
| `geo_index_radius_sector_and_modality` | ¿Solo salen los cercanos, del mismo tipo y con modalidad compartida? |
| `geo_index_rent_and_sale_click_matches_both` | ¿Un spot de renta y venta encuentra a los dos tipos? |
| `geo_index_roundtrip` | ¿El índice guardado y vuelto a abrir responde igual? |
| `kmeans_k_by_silhouette_and_deterministic` | ¿Elige bien la cantidad de grupos y siempre da lo mismo? |
| `spot_without_text_goes_to_its_tab_neighbours` | ¿Un spot sin texto cae con los que se le parecen en datos? |
| `spot_without_text_does_not_train_the_model` | ¿Los spots sin texto quedan fuera del entrenamiento? |
| `spread_counts_rows_with_and_without_text` | ¿Se cuenta bien cuántos con y sin texto hay por grupo? |
| `land_clusters_on_text_alone` | ¿Land se agrupa solo con texto? |
| `text_pca_rows_have_length_one` | ¿El PCA reduce el texto y deja cada fila de largo 1? |
| `search_picks_a_variance_from_the_grid_and_is_deterministic` | ¿La búsqueda varianza × k elige dentro de la grilla y siempre da lo mismo? |
| `candidate_without_any_vector_aborts` | ¿Se detiene si un candidato no tiene ningún vector? |
| `sector_with_too_few_rows_aborts` | ¿Se detiene si un sector tiene muy pocas filas? |
| `champion_scored_on_the_same_data_reproduces_its_silhouette` | ¿Medir un modelo ya entrenado sobre sus datos da su mismo silhouette? |
| `champion_without_a_model_for_a_sector_cannot_compete` | ¿Un champion sin modelo para un sector queda fuera de la comparación? |
| `weighted_silhouette_weights_by_candidates` | ¿El promedio pesa cada sector por sus candidatos? |
| `new_run_wins_only_beyond_the_margin` | ¿Solo gana si supera al champion por más de 0,01? |
| `report_*` | ¿`metrics.json` compara las dos corridas con los mismos pesos? |
| `champion_run_id_reads_the_pointer` | ¿Se lee bien `champion.json` y se rechaza uno roto? |
| `cluster_id_only_for_candidates` | ¿Solo los candidatos reciben grupo? |
| `cleanup_orders_by_date_not_by_run_id` | ¿Se borran las corridas más viejas por fecha, no por número? |
| `cleanup_applies_the_prefix_and_ignores_other_tables` | ¿La limpieza solo toca las tablas de corridas? |
| `cleanup_ignores_folders_that_are_not_runs` | ¿La limpieza respeta carpetas que no son corridas? |
| `cleanup_keeps_the_latest_champion_besides_the_last_three` | ¿Se conservan las 3 últimas más el último champion? |
| `cleanup_with_a_recent_champion_keeps_only_three` | ¿Un champion reciente no agrega una corrida de más? |
| `run_folders_are_dated_by_their_newest_file_at_any_depth` | ¿La fecha de una corrida sale de sus archivos? |
| `run_folder_without_a_date_aborts` | ¿Se detiene si no puede fechar una corrida? |
| `online_key_is_what_publish_table_writes` | ¿La llave de lectura es la que escribe `publish_table`? |
| `smoke_check_*` | ¿El smoke test acepta un ítem correcto y detecta cada problema? |
| `validate_fs_*` | ¿La puerta de datos deja pasar una tabla buena y frena cada problema? |

**Inferencia · API y cascada** (`test_inference.py`)

| Test | Pregunta que responde |
|---|---|
| `radius_*`, `candidates_*` | ¿El radio se abre hasta el tope y deja a los más cercanos, sin el clic? |
| `similarity_*`, `price_*`, `diversity_*` | ¿Cada parte del re-ranker sigue su fórmula, también con datos faltantes? |
| `recommend_*` | ¿La cascada completa ordena, corta en N y responde sin candidatos? |
| `get_clicked_*`, `get_candidates_*` | ¿Lee bien el formato de DynamoDB, parte en tandas y reintenta? |
| `recommendations_*`, `health_*`, `nothing_answers_*` | ¿La API responde 200, 404, 422 y 503 cuando corresponde? |

**Inferencia · integración** (`test_inference_integration.py`): corre en el CD contra un contenedor real, S3 y DynamoDB. Si no hay contenedor, se salta.

- **Lo que no se prueba aquí:** la latencia.
- **Dónde corre:** `./ss/bin/python -m pytest tests/test_inference.py`. En Docker y Databricks no está FastAPI, así que los tests de la API se saltan.

## Cuándo y cómo correrlo

Antes de cada deploy, desde la raíz del repo: `make test-docker` (entrenamiento, con Spark) y `make test` (inferencia).

En CI: el workflow Training corre `test_training_pipeline.py` en Docker; el workflow Inference corre
`test_inference.py`, `test_monitoring.py` y, contra el contenedor, `test_inference_integration.py`. En Databricks
corren otra vez, como primer paso del job (`unit_tests`).
