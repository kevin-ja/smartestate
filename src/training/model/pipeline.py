"""
T2 · Modeling pipeline: Spots FS offline -> K-means, GeoIndex, re-ranker params and cluster_id.

    Read candidates -> K-means per sector -> GeoIndex -> Evaluate vs champion -> Benchmark scores -> Artifacts
    -> MLflow -> cluster_id

Evaluation (criterion 6): the champion's models (runs/champion.json) are scored on these same candidates and
metrics.json records whether this run wins. T3 promotes it only after its table passes the smoke test.

Benchmark scores (docs/monitorizacion.md): the cascade runs offline on every spot of ref/benchmark/benchmark.csv and
benchmark_scores.csv keeps Recall@10 and NDCG@10 per spot. Only a record: without the file, the stage is skipped.

cluster_id is written last: if anything fails before, the table keeps T1's output and a repair run
repeats this task alone (docs/entrenamiento.md §4.3).

Run (Databricks, bundles/data/resources/data_pipeline_job.yml):
    run_modeling.py --run-id {{job.run_id}} --runs-root s3://<lake>/runs \
        --fs-table smartestate.feature_store_offline.spots_fs_offline \
        --ref-root s3://<lake>/ref --experiment /Shared/smartestate-train
"""

from __future__ import annotations

import argparse
import logging
from pathlib import Path

import mlflow
import pandas as pd
import yaml
from pyspark.sql import SparkSession

from src.training.common import logs, run_monitor
from src.training.common.run_monitor import stage
from src.training.common.tracking import log_environment, start_run
from src.common import ranking_metrics
from src.training.model import benchmark, evaluation, materialization, modeling, storage

logger = logging.getLogger(__name__)

RERANKER_PARAMS = Path(__file__).resolve().parents[1] / "config" / "reranker_params.yml"
LOCAL_DIR = Path("/local_disk0/smartestate/modeling")
BENCHMARK_PATH = "benchmark/benchmark.csv"  # under ref/, uploaded by hand (docs/monitorizacion.md)

# Spark's default is 200, for a table of ~2,500 rows. Set per task, as T1 does.
SHUFFLE_PARTITIONS = 8


def evaluate(spark: SparkSession, args: argparse.Namespace, candidates, result: modeling.ClusteringResult) -> dict:
    """metrics.json: this run's and the champion's weighted silhouette on the same candidates, and who wins."""
    pointer = storage.read_runs_file(spark, args.runs_root, materialization.CHAMPION_FILE)
    champion = materialization.champion_run_id(pointer) if pointer is not None else None
    champion_scores = None
    if champion is not None:
        champion_dir = f"{args.runs_root.rstrip('/')}/{champion}"
        models = storage.read_joblib(spark, f"{champion_dir}/kmeans.joblib", LOCAL_DIR / "champion" / "kmeans.joblib")
        pcas = storage.read_joblib(spark, f"{champion_dir}/pca.joblib", LOCAL_DIR / "champion" / "pca.joblib")
        champion_scores = modeling.score_models(models, pcas, candidates)
    report = evaluation.report(args.run_id, result.scores, result.candidates, champion, champion_scores)
    logger.info("evaluation: %s", report)
    return report


def score_benchmark(spark: SparkSession, args: argparse.Namespace, geo_index, clusters, params) -> tuple[pd.DataFrame, dict[str, float]]:
    """benchmark_scores.csv rows and their summary. Empty when ref/ has no benchmark: the metric is a record, not a gate."""
    text = storage.read_ref_file(spark, args.ref_root, BENCHMARK_PATH)
    if text is None:
        logger.warning("benchmark: %s/%s does not exist, no scores for this run", args.ref_root, BENCHMARK_PATH)
        return pd.DataFrame(columns=benchmark.SCORES_COLUMNS), {}
    ground_truth = ranking_metrics.read_benchmark_csv(text)
    store = benchmark.OfflineStore(storage.read_spots(spark, args.fs_table, benchmark.STORE_COLUMNS), clusters)
    scores = benchmark.score_run(args.run_id, ground_truth, geo_index, store, params)
    summary = benchmark.summary(scores, len(ground_truth))
    logger.info("benchmark: %s", summary)
    return scores, summary


def run(spark: SparkSession, args: argparse.Namespace) -> dict[str, float]:
    """Returns the run's metrics."""
    run_dir = f"{args.runs_root.rstrip('/')}/{args.run_id}"
    reranker_params = yaml.safe_load(RERANKER_PARAMS.read_text())

    with stage("read_candidates"):
        candidates = storage.read_candidates(spark, args.fs_table)

    with stage("kmeans_fit"):
        result = modeling.cluster_candidates(candidates)
    with stage("build_geo_index"):
        geo_index = modeling.build_geo_index(candidates)
    with stage("evaluate"):
        report = evaluate(spark, args, candidates, result)
    with stage("benchmark_scores"):
        scores, benchmark_summary = score_benchmark(spark, args, geo_index, result.clusters, reranker_params)

    with stage("write_artifacts"):
        if benchmark_summary:
            storage.write_csv(spark, scores, LOCAL_DIR / benchmark.SCORES_FILE, f"{run_dir}/{benchmark.SCORES_FILE}")
        storage.write_joblib(spark, geo_index, LOCAL_DIR / "geo_index.joblib", f"{run_dir}/geo_index.joblib")
        storage.write_joblib(spark, result.models, LOCAL_DIR / "kmeans.joblib", f"{run_dir}/kmeans.joblib")
        storage.write_joblib(spark, result.pcas, LOCAL_DIR / "pca.joblib", f"{run_dir}/pca.joblib")
        storage.write_json(spark, reranker_params, LOCAL_DIR / "reranker_params.json", f"{run_dir}/reranker_params.json")
        storage.write_json(spark, report, LOCAL_DIR / evaluation.METRICS_FILE, f"{run_dir}/{evaluation.METRICS_FILE}")

    metrics = {"modeling_candidates": len(candidates), "silhouette_weighted": report["silhouette_weighted"],
               **result.metrics, **benchmark_summary}
    if report["champion"] and report["champion"]["silhouette_weighted"] is not None:
        metrics["champion_silhouette_weighted"] = report["champion"]["silhouette_weighted"]
    with start_run(args.experiment, args.run_id, args.git_commit):
        mlflow.log_params(reranker_params)
        mlflow.log_params(modeling.hyperparameters())
        log_environment(spark)  # T2 may run alone on a new cluster (repair run)
        mlflow.log_metrics(metrics)
        # Shows whether rows without text pile up in a few clusters (plan 0.4).
        mlflow.log_dict(result.spread, "cluster_spread.json")
        mlflow.set_tag("artifacts_uri", run_dir)
        mlflow.set_tags({"wins_champion": str(report["wins"]).lower(),
                         "compared_with": report["champion"]["run_id"] if report["champion"] else "none"})

        with stage("write_cluster_id"):
            clusters = spark.createDataFrame(result.clusters, "spot_id long, cluster_id int")
            # localCheckpoint: the write must not depend on the table it overwrites.
            fs = modeling.with_cluster_id(spark.table(args.fs_table), clusters).localCheckpoint()
            fs_version = storage.write_fs_offline(fs, args.fs_table)

        mlflow.set_tag("fs_offline_version", fs_version)
        mlflow.log_metrics({f"duration_{name}_s": seconds for name, seconds in run_monitor.durations().items()})
    return {**metrics, "fs_offline_version": fs_version}


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description="T2 · Spots FS offline -> K-means, GeoIndex and cluster_id")
    parser.add_argument("--run-id", required=True, help="Databricks {{job.run_id}}")
    parser.add_argument("--runs-root", required=True, help="e.g. s3://<bucket>/runs")
    parser.add_argument("--fs-table", required=True)
    parser.add_argument("--ref-root", required=True, help="e.g. s3://<bucket>/ref: holds benchmark/benchmark.csv")
    parser.add_argument("--experiment", required=True, help="MLflow experiment path")
    parser.add_argument("--git-commit", required=True, help="${bundle.git.commit}: code the bundle was deployed from")
    args = parser.parse_args(argv)

    logs.configure()
    spark = SparkSession.builder.getOrCreate()
    spark.conf.set("spark.sql.shuffle.partitions", SHUFFLE_PARTITIONS)
    run_monitor.log_environment(spark)
    with run_monitor.sample_resources():
        try:
            metrics = run(spark, args)
        finally:
            run_monitor.log_summary()  # also when the run fails: shows how far it got
    logger.info("modeling: %s", " · ".join(f"{k} {v}" for k, v in metrics.items()))


if __name__ == "__main__":
    main()
