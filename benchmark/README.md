# Benchmark sintético (ground truth)

Genera `benchmark.csv` con las tres columnas que define `monitor.md`: `spot_id` (inmueble clickeado),
`recommended_spot_id` y `relevance` (1 a 3). Un modelo de OpenAI actúa como especialista siguiendo
`criterios.txt`, condensado en `prompt.txt`.

| Archivo | Qué es |
|---|---|
| `criterios.txt` | Guía de los especialistas (Eliminación por Aspectos) |
| `prompt.txt` | Esa guía como instrucciones al modelo, con la escala 0-3 y el formato de salida |
| `make_benchmark.py` | Arma el pool por inmueble, llama al modelo, escribe el CSV |
| `progress.jsonl` | Avance por inmueble (pool, picks, tokens). Permite reanudar. No debe ir a git |
| `benchmark.csv` | Salida. Se sube a mano a `ref/benchmark/benchmark.csv` del lake |

## Cómo se arma el pool

Por cada inmueble: mismo sector, modalidad compartida (renta o venta), sin `Complex` (el sistema nunca los
recomienda; `--include-complex` los permite), área dentro de ±20 %, radio de 1 km que se amplía a 3, 10 y
50 hasta juntar 10, y se quedan los 30 más cercanos. El pool no copia los filtros de la cascada a propósito:
es el perímetro y las reglas duras de `criterios.txt`. La regla de área se aplica en el script y no en el
prompt: en la primera muestra `gpt-4o-mini` la ignoró en el 66 % de los picks. Un inmueble sin comparables
de área no se envía al modelo y queda fuera del benchmark (unos 280 de 2.500).

## Correr

```bash
./ss/bin/pip install -r benchmark/requirements.txt
export OPENAI_API_KEY=...
./ss/bin/python benchmark/make_benchmark.py --dry-run          # muestra un request, no llama
./ss/bin/python benchmark/make_benchmark.py --sample 300       # muestra para revisar calidad
./ss/bin/python benchmark/make_benchmark.py                    # los 2.500
```

`--model` cambia el modelo (por defecto `gpt-4o-mini`), `--workers` la concurrencia. Si se corta, se vuelve
a correr y sigue por los pendientes.
