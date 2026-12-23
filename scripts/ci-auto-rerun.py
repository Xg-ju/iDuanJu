#!/usr/bin/env python3
"""排队被取消（一个步骤都没跑）时自动重排构建。

用法：由 .github/workflows/auto-rerun.yml 调用。
- workflow_run 事件：只处理该次运行（RUN_ID / ATTEMPT）。
- 定时兜底：扫描 build-core-ipa.yml 最近几次运行，挑出同样是「0 步就被取消」的重排。

只重排「任何一个 job 都没有执行过步骤」的运行，最多 3 次尝试，避免死循环。
"""
import json
import os
import urllib.error
import urllib.request

TOKEN = os.environ["GH_TOKEN"]
REPO = os.environ["GITHUB_REPOSITORY"]
API = f"https://api.github.com/repos/{REPO}"
WORKFLOWS = [("build-core-ipa.yml", "build core + IPA"),
             ("build-ipa-prebuild.yml", "build IPA (prebuilt core)")]
MAX_ATTEMPTS = 3
SCAN_LIMIT = 5


def call(path: str, method: str = "GET"):
    req = urllib.request.Request(
        API + path,
        method=method,
        headers={
            "Authorization": f"token {TOKEN}",
            "Accept": "application/vnd.github+json",
            "User-Agent": "auto-rerun",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            body = r.read().decode() or "{}"
            return r.status, json.loads(body)
    except urllib.error.HTTPError as e:
        return e.code, {}


def ran_steps(run_id: int) -> int:
    """真正执行过步骤的 job 数；0 表示还在排队就被取消了。"""
    status, data = call(f"/actions/runs/{run_id}/jobs?per_page=20")
    if status != 200:
        raise RuntimeError(f"jobs {status}")
    return sum(1 for j in (data.get("jobs") or []) if j.get("steps"))


def consider(run: dict, source: str) -> None:
    run_id = run["id"]
    conclusion = run.get("conclusion")
    attempt = int(run.get("run_attempt") or 1)
    if conclusion not in ("cancelled", "failure"):
        return
    if attempt >= MAX_ATTEMPTS:
        print(f"skip {run_id}: 已尝试 {attempt} 次")
        return
    try:
        if ran_steps(run_id) != 0:
            print(f"skip {run_id}: 有 job 真正跑过步骤，不自动重排")
            return
    except Exception as exc:  # noqa: BLE001
        print(f"skip {run_id}: 读取 jobs 失败 {exc}")
        return
    status, _ = call(f"/actions/runs/{run_id}/rerun-failed-jobs", "POST")
    print(f"{source}: rerun {run_id} (attempt {attempt}) -> {status}")


def main() -> None:
    event = os.environ.get("EVENT", "")
    run_id = (os.environ.get("RUN_ID") or "").strip()
    if event == "workflow_run" and run_id:
        print(f"workflow_run {run_id} attempt {os.environ.get('ATTEMPT')}")
        status, run = call(f"/actions/runs/{run_id}")
        if status == 200:
            consider(run, "event")
        else:
            print(f"读取运行失败 {status}")
        return

    for workflow_file, workflow_name in WORKFLOWS:
        status, data = call(f"/actions/workflows/{workflow_file}/runs?per_page={SCAN_LIMIT}")
        if status != 200:
            print(f"读取 {workflow_file} 运行列表失败 {status}")
            continue
        runs = [r for r in (data.get("workflow_runs") or []) if r.get("name") == workflow_name]
        print(f"schedule sweep {workflow_name}: {len(runs)} runs")
        for run in runs:
            consider(run, "sweep")


if __name__ == "__main__":
    main()
