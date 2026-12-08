# SmartEstate

Sistema de recomendación de inmuebles comerciales: cuando un usuario mira un inmueble, le sugiere otros parecidos.

## 1. Problema de negocio

### 1.1. Definición y contexto del problema de negocio

El negocio es un portal B2B de inmuebles comerciales: oficinas, locales y naves industriales, en renta o venta.
Cobra por éxito (*success fee*): solo gana cuando una renta o una venta se cierra.

Por eso no basta con que el usuario mire anuncios: tiene que encontrar el inmueble que de verdad le sirve y
contactar al anunciante. Si al ver un inmueble le mostramos opciones que no le sirven (una oficina cuando
busca una nave, una venta cuando busca rentar, algo a 80 km), pierde tiempo, no contacta a nadie y el negocio
no cobra.

**El problema:** cuando un usuario mira un inmueble, mostrarle otros que de verdad podría rentar o comprar en
su lugar.

### 1.2. Indicadores y KPIs a impactar

| KPI | Qué mide | Cómo lo mueve la solución |
|---|---|---|
| **Lead Quality Score (LQS)** | Si el inmueble recomendado es lo que el usuario necesita | Solo recomienda inmuebles del mismo sector, con la misma modalidad (renta o venta) y cercanos |
| **Lead Conversion Rate (LCR)** | Qué parte de los usuarios pasa de ver un anuncio a contactar al anunciante | Ordena primero los más parecidos y a buen precio, y evita mostrar diez casi iguales |

El objetivo no son más clics, sino más contactos con intención de cerrar. Los dos KPIs se miden fuera del
sistema, con los contactos y cierres del negocio.

### 1.3. Traducción en un problema técnico

**Problema técnico:** cada vez que el usuario hace clic en un inmueble, una API recibe su identificador
(`spot_id`) y devuelve, en menos de 1 segundo, los N inmuebles más parecidos.

La respuesta sale de una cascada de filtros, como lo haría un buen asesor inmobiliario:

```
clic en un inmueble
  → Filtro 1 · Zona: solo los cercanos (5 km; si hay pocos, hasta 15 km)
  → Filtro 2 · Sector y modalidad: solo los del mismo sector, en renta o venta según corresponda
  → Filtros 3A, 3B y 3C: ordenan lo que queda
       3A · Similitud: qué tan parecidos son, por sus características y su descripción
       3B · Precio: a igual parecido, primero el más barato
       3C · Diversidad: que el top N no sean clones
  → top N de inmuebles recomendados
```

La solución está construida e implementada en la nube (AWS y Databricks) como tres sistemas:

| Sistema | Qué hace | Documento |
|---|---|---|
| **Entrenamiento** | Limpia los datos, calcula las características de cada inmueble, agrupa los parecidos y publica lo que usa la API. Una persona aprueba el pase a producción | `docs/entrenamiento.md` |
| **Inferencia** | La API que responde cada clic con el top N | `docs/inferencia.md` |
| **Monitorización** | Vigila que la API responda bien y a tiempo, mide cada semana la calidad de las recomendaciones y avisa por correo si algo falla | `docs/monitorizacion.md` |

Cómo levantar cada sistema: `docs/setup.md`. Detalle de la cascada: `docs/inferencia.md` §4.1.
