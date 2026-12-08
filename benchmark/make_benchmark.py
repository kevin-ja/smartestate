"""Builds benchmark.csv (the ground truth) by asking an OpenAI model to act as a real-estate specialist.

For every spot in data/data.csv the script assembles a neutral pool of candidates (same sector, shared
modality, nearest by distance), sends the pool with prompt.txt to the model and keeps the graded picks.
Progress is appended to a JSONL file so an interrupted run resumes where it stopped.

Usage:
    OPENAI_API_KEY=... ./ss/bin/python benchmark/make_benchmark.py --sample 300
    OPENAI_API_KEY=... ./ss/bin/python benchmark/make_benchmark.py            # all 2,500
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from typing import Any

import numpy as np
import pandas as pd
from openai import OpenAI

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent

SECTOR_NAMES = {9: "Industrial", 11: "Office", 13: "Retail", 15: "Land"}
COMPLEX_TYPE_ID = 2  # never a candidate in the system (docs/inferencia.md §4.1)
AREA_TOLERANCE = (0.8, 1.2)  # ±20 % (criterios.txt, Fase de Eliminación por Reglas Duras)
RADII_KM = (1.0, 3.0, 10.0, 50.0)
MIN_POOL = 10
MAX_POOL = 30
DESCRIPTION_CHARS = 400
GRADES = {1, 2, 3}

RESPONSE_SCHEMA = {
    "name": "benchmark_recommendations",
    "strict": True,
    "schema": {
        "type": "object",
        "additionalProperties": False,
        "properties": {
            "recommendations": {
                "type": "array",
                "items": {
                    "type": "object",
                    "additionalProperties": False,
                    "properties": {
                        "spot_id": {"type": "integer"},
                        "relevance": {"type": "integer"},
                        "reason": {"type": "string"},
                    },
                    "required": ["spot_id", "relevance", "reason"],
                },
            }
        },
        "required": ["recommendations"],
    },
}


# ---------------------------------------------------------------- data


def parse_coordinate(value: Any) -> float:
    """'19.58000000° N' -> 19.58; '99.20000000° W' -> -99.20. Plain numbers pass through."""
    if value is None or (isinstance(value, float) and math.isnan(value)):
        return math.nan
    text = str(value).strip().replace("°", "").replace(",", "")
    sign = -1.0 if text[-1:].upper() in ("S", "W") else 1.0
    number = text.rstrip("NSEWnsew ").strip()
    try:
        return sign * float(number)
    except ValueError:
        return math.nan


def load_spots(data_path: Path, attributes_path: Path) -> pd.DataFrame:
    raw = pd.read_csv(data_path, thousands=",")
    spots = pd.DataFrame(
        {
            "spot_id": raw["Spot ID"].astype(int),
            "sector_id": raw["Spot Sector ID"].astype(int),
            "type_id": raw["Spot Type ID"].astype(int),
            "modality": raw["Spot Modality"],
            "latitude": raw["Spot Latitude"],
            "longitude": raw["Spot Longitude"],
            "area_sqm": raw["Spot Area In Sqm"],
            "rent_total_mxn": raw["Spot Price Total Mxn Rent"],
            "rent_sqm_mxn": raw["Spot Price Sqm Mxn Rent"],
            "sale_total_mxn": raw["Spot Price Total Mxn Sale"],
            "sale_sqm_mxn": raw["Spot Price Sqm Mxn Sale"],
            "created_date": raw["Spot Created Date"],
            "settlement": raw["Spot Settlement"],
            "municipality": raw["Spot Municipality"],
            "title": raw["Spot Title"],
            "description": raw["Spot Description"],
        }
    )
    for column in ("latitude", "longitude"):
        spots[column] = spots[column].map(parse_coordinate)
    for column in ("area_sqm", "rent_total_mxn", "rent_sqm_mxn", "sale_total_mxn", "sale_sqm_mxn"):
        spots[column] = pd.to_numeric(spots[column].astype(str).str.replace(",", ""), errors="coerce")
    spots["rents"] = spots["modality"].isin(["Rent", "Rent & Sale"])
    spots["sells"] = spots["modality"].isin(["Sale", "Rent & Sale"])
    spots = spots.dropna(subset=["latitude", "longitude"]).drop_duplicates("spot_id")

    attributes = pd.read_csv(attributes_path, thousands=",").rename(
        columns={
            "floor_level_number": "floor_level",
            "number_of_elevators": "elevators",
            "vertical_height": "vertical_height_m",
        }
    )
    attributes["spot_id"] = pd.to_numeric(attributes["spot_id"].astype(str).str.replace(",", ""), errors="coerce")
    attributes = attributes.dropna(subset=["spot_id"]).astype({"spot_id": int}).drop_duplicates("spot_id")
    spots = spots.merge(attributes, on="spot_id", how="left")
    return spots.set_index("spot_id", drop=False)


def haversine_km(lat: float, lon: float, lats: np.ndarray, lons: np.ndarray) -> np.ndarray:
    lat1, lon1 = math.radians(lat), math.radians(lon)
    lat2, lon2 = np.radians(lats), np.radians(lons)
    a = np.sin((lat2 - lat1) / 2) ** 2 + math.cos(lat1) * np.cos(lat2) * np.sin((lon2 - lon1) / 2) ** 2
    return 6371.0 * 2 * np.arcsin(np.sqrt(a))


def candidate_pool(spots: pd.DataFrame, reference: pd.Series, include_complex: bool) -> pd.DataFrame:
    """Same sector, shared modality, area within tolerance, widening radius until MIN_POOL, nearest MAX_POOL."""
    same = spots[(spots["sector_id"] == reference["sector_id"]) & (spots["spot_id"] != reference["spot_id"])]
    shared = (same["rents"] & reference["rents"]) | (same["sells"] & reference["sells"])
    pool = same[shared]
    if not include_complex:
        pool = pool[pool["type_id"] != COMPLEX_TYPE_ID]
    reference_area = reference["area_sqm"]
    if reference_area and not math.isnan(reference_area):
        # Hard rule from criterios.txt, enforced here: the model ignored it when left in the prompt.
        ratio = pool["area_sqm"] / reference_area
        pool = pool[ratio.between(AREA_TOLERANCE[0], AREA_TOLERANCE[1])]
    if pool.empty:
        return pool
    pool = pool.assign(
        distance_km=haversine_km(
            reference["latitude"], reference["longitude"], pool["latitude"].to_numpy(), pool["longitude"].to_numpy()
        )
    ).sort_values("distance_km")
    for radius in RADII_KM:
        within = pool[pool["distance_km"] <= radius]
        if len(within) >= MIN_POOL:
            return within.head(MAX_POOL)
    return pool.head(MAX_POOL)


# ---------------------------------------------------------------- payload


def _clean(value: Any) -> Any:
    if value is None or (isinstance(value, float) and math.isnan(value)):
        return None
    if isinstance(value, (np.integer,)):
        return int(value)
    if isinstance(value, (np.floating,)):
        return round(float(value), 2)
    return value


def spot_payload(row: pd.Series, reference_area: float | None = None, distance_km: float | None = None) -> dict:
    description = row["description"] if isinstance(row["description"], str) else ""
    payload = {
        "spot_id": int(row["spot_id"]),
        "sector": SECTOR_NAMES.get(int(row["sector_id"]), str(row["sector_id"])),
        "modality": row["modality"],
        "settlement": _clean(row["settlement"]),
        "municipality": _clean(row["municipality"]),
        "area_sqm": _clean(row["area_sqm"]),
        "rent_total_mxn": _clean(row["rent_total_mxn"]),
        "rent_sqm_mxn": _clean(row["rent_sqm_mxn"]),
        "sale_total_mxn": _clean(row["sale_total_mxn"]),
        "sale_sqm_mxn": _clean(row["sale_sqm_mxn"]),
        "created_date": _clean(row["created_date"]),
        "parking_spaces": _clean(row.get("parking_spaces")),
        "building_status": _clean(row.get("building_status")),
        "security_type": _clean(row.get("security_type")),
        "floor_level": _clean(row.get("floor_level")),
        "elevators": _clean(row.get("elevators")),
        "vertical_height_m": _clean(row.get("vertical_height_m")),
        "charging_ports": _clean(row.get("charging_ports")),
        "natural_light": _clean(row.get("natural_light")),
        "floor_material": _clean(row.get("floor_material")),
        "title": _clean(row["title"]),
        "description": description[:DESCRIPTION_CHARS],
    }
    if distance_km is not None:
        payload["distance_km"] = round(float(distance_km), 2)
        area = payload["area_sqm"]
        payload["area_ratio"] = round(area / reference_area, 2) if area and reference_area else None
    return {key: value for key, value in payload.items() if value is not None or key in ("area_sqm", "area_ratio")}


def build_request(reference: pd.Series, pool: pd.DataFrame) -> dict:
    reference_area = _clean(reference["area_sqm"])
    return {
        "reference": spot_payload(reference),
        "candidates": [spot_payload(row, reference_area, row["distance_km"]) for _, row in pool.iterrows()],
    }


# ---------------------------------------------------------------- model


def grade(client: OpenAI, model: str, system_prompt: str, request: dict, retries: int = 5) -> tuple[list[dict], dict]:
    """Asks the model once; returns (recommendations, usage). Retries on transient errors with backoff."""
    delay = 2.0
    for attempt in range(retries):
        try:
            response = client.chat.completions.create(
                model=model,
                temperature=0,
                messages=[
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": json.dumps(request, ensure_ascii=False)},
                ],
                response_format={"type": "json_schema", "json_schema": RESPONSE_SCHEMA},
            )
            content = json.loads(response.choices[0].message.content or "{}")
            usage = response.usage.model_dump() if response.usage else {}
            return content.get("recommendations", []), usage
        except Exception as error:  # noqa: BLE001 - rate limits, timeouts, 5xx
            if attempt == retries - 1:
                raise
            print(f"  retry {attempt + 1}/{retries} after error: {error}", file=sys.stderr)
            time.sleep(delay)
            delay *= 2
    return [], {}


def validate(recommendations: list[dict], pool_ids: set[int]) -> list[dict]:
    """Keeps only ids from the pool with a grade in 1..3, one row per id, at most ten."""
    seen: set[int] = set()
    kept: list[dict] = []
    for item in recommendations:
        spot_id, relevance = int(item["spot_id"]), int(item["relevance"])
        if spot_id in pool_ids and relevance in GRADES and spot_id not in seen:
            seen.add(spot_id)
            kept.append({"spot_id": spot_id, "relevance": relevance, "reason": item.get("reason", "")})
    kept.sort(key=lambda item: (-item["relevance"], item["spot_id"]))
    return kept[:10]


# ---------------------------------------------------------------- run


def load_progress(path: Path) -> dict[int, dict]:
    done: dict[int, dict] = {}
    if path.exists():
        for line in path.read_text().splitlines():
            if line.strip():
                record = json.loads(line)
                done[int(record["spot_id"])] = record
    return done


def write_csv(progress: dict[int, dict], out_path: Path) -> int:
    rows = [
        {"spot_id": spot_id, "recommended_spot_id": item["spot_id"], "relevance": item["relevance"]}
        for spot_id, record in sorted(progress.items())
        for item in record["recommendations"]
    ]
    pd.DataFrame(rows, columns=["spot_id", "recommended_spot_id", "relevance"]).to_csv(out_path, index=False)
    return len(rows)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--data", type=Path, default=ROOT / "data" / "data.csv")
    parser.add_argument("--attributes", type=Path, default=ROOT / "data" / "data_at.csv")
    parser.add_argument("--prompt", type=Path, default=HERE / "prompt.txt")
    parser.add_argument("--out", type=Path, default=HERE / "benchmark.csv")
    parser.add_argument("--progress", type=Path, default=HERE / "progress.jsonl")
    parser.add_argument("--model", default="gpt-4o-mini")
    parser.add_argument("--sample", type=int, default=None, help="grade only N random spots (default: all)")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--include-complex", action="store_true", help="allow Complex spots as candidates")
    parser.add_argument("--dry-run", action="store_true", help="build one request, print it, call nothing")
    args = parser.parse_args()

    spots = load_spots(args.data, args.attributes)
    system_prompt = args.prompt.read_text(encoding="utf-8")
    queries = spots["spot_id"].tolist()
    if args.sample:
        random.Random(args.seed).shuffle(queries)
        queries = sorted(queries[: args.sample])

    if args.dry_run:
        reference = spots.loc[queries[0]]
        pool = candidate_pool(spots, reference, args.include_complex)
        print(json.dumps(build_request(reference, pool), ensure_ascii=False, indent=1))
        return

    if not os.environ.get("OPENAI_API_KEY"):
        sys.exit("OPENAI_API_KEY is not set")
    client = OpenAI()

    progress = load_progress(args.progress)
    pending = [spot_id for spot_id in queries if spot_id not in progress]
    print(f"{len(queries)} queries, {len(progress)} already done, {len(pending)} pending, model {args.model}")

    totals = {"prompt_tokens": 0, "completion_tokens": 0}

    def work(spot_id: int) -> dict:
        reference = spots.loc[spot_id]
        pool = candidate_pool(spots, reference, args.include_complex)
        if pool.empty:
            return {"spot_id": spot_id, "pool": [], "recommendations": [], "usage": {}}
        recommendations, usage = grade(client, args.model, system_prompt, build_request(reference, pool))
        return {
            "spot_id": spot_id,
            "pool": [int(value) for value in pool["spot_id"]],
            "recommendations": validate(recommendations, set(pool["spot_id"].astype(int))),
            "usage": usage,
        }

    with args.progress.open("a", encoding="utf-8") as log, ThreadPoolExecutor(max_workers=args.workers) as executor:
        futures = {executor.submit(work, spot_id): spot_id for spot_id in pending}
        for index, future in enumerate(as_completed(futures), start=1):
            record = future.result()
            progress[record["spot_id"]] = record
            log.write(json.dumps(record, ensure_ascii=False) + "\n")
            log.flush()
            for key in totals:
                totals[key] += record["usage"].get(key, 0)
            if index % 25 == 0 or index == len(pending):
                print(f"  {index}/{len(pending)} done, tokens in {totals['prompt_tokens']:,} out {totals['completion_tokens']:,}")

    rows = write_csv({spot_id: progress[spot_id] for spot_id in queries if spot_id in progress}, args.out)
    graded = sum(1 for spot_id in queries if progress.get(spot_id, {}).get("recommendations"))
    print(f"wrote {args.out}: {rows} rows, {graded}/{len(queries)} spots with at least one recommendation")


if __name__ == "__main__":
    main()
