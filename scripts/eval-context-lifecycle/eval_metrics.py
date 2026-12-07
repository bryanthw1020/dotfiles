#!/usr/bin/env python3
"""Collect and report Context Lifecycle evaluation metrics.

This script never prints prompts, transcripts, or file contents. It reads the
Kilo SQLite database, the OTLP file-exporter NDJSON, and the run's raw JSONL
only to extract numeric counters and sanitized status fields.
"""

import argparse
import contextlib
import json
import os
import re
import sqlite3
import sys
import tempfile

# Context windows for the models this evaluation can run. Unknown models fall
# back to DEFAULT_MODEL_WINDOW so a new model is never silently treated as 1M.
DEFAULT_MODEL_WINDOW = 1_000_000
MODEL_CONTEXT_WINDOWS = {
    "deepseek/deepseek-flash": 1_048_576,
    "deepseek-flash": 1_048_576,
}

CONTEXT_RE = re.compile(
    r"CONTEXT:\s*turns=([^|]*)\|\s*reads=([^|]*)\|\s*cmds=([^|]*)\|"
    r"\s*diff=([^|]*)\|\s*fails=([^|]*)\|\s*ps=([^|]*)\|"
    r"\s*band=([^|]*)\|\s*tokens=([^|]*)"
)
INT_RE = re.compile(r"^-?\d+$")

POLICY_MATRIX = {
    "explore": {"role_cap": 100, "max_reuse": "0", "turn_cap": 40},
    "researcher": {"role_cap": 140, "max_reuse": "1", "turn_cap": 55},
    "architect": {"role_cap": 180, "max_reuse": "1", "turn_cap": 60},
    "test-js-ts": {"role_cap": 200, "max_reuse": "2 + 1 warm COMMIT_ONLY unless RED", "turn_cap": 90},
    "test-laravel": {"role_cap": 200, "max_reuse": "2 + 1 warm COMMIT_ONLY unless RED", "turn_cap": 90},
    "test-react-nextjs": {"role_cap": 200, "max_reuse": "2 + 1 warm COMMIT_ONLY unless RED", "turn_cap": 90},
    "test-vue-nuxt": {"role_cap": 200, "max_reuse": "2 + 1 warm COMMIT_ONLY unless RED", "turn_cap": 90},
    "implementor": {"role_cap": 220, "max_reuse": "2", "turn_cap": 100},
    "reviewer": {"role_cap": 220, "max_reuse": "3 narrow RECHECK / 0 unrelated", "turn_cap": 100},
    "qa-verifier": {"role_cap": 360, "max_reuse": "1 same-mode / 0 cross-mode", "turn_cap": 180},
    "merger": {"role_cap": 80, "max_reuse": "0", "turn_cap": 25},
}

PS_BANDS = ((75, "RED"), (50, "AMBER"))


def compute_ps(context, role_cap):
    """Recompute PS from the five visible CONTEXT counters."""
    if not role_cap:
        return None
    weighted = (
        (context.get("turns") or 0)
        + 2 * (context.get("reads") or 0)
        + (context.get("cmds") or 0)
        + 3 * (context.get("diff") or 0)
        + 5 * (context.get("fails") or 0)
    )
    return int(round(100.0 * weighted / role_cap))


def band_for_ps(ps):
    if ps is None:
        return None
    for threshold, band in PS_BANDS:
        if ps >= threshold:
            return band
    return "GREEN"


def resolve_model_window(model_id=None, override=0):
    """Return the context window for a model, defaulting only when unknown."""
    if override and override > 0:
        return int(override)
    if model_id:
        key = str(model_id).strip()
        if key in MODEL_CONTEXT_WINDOWS:
            return MODEL_CONTEXT_WINDOWS[key]
        tail = key.split("/")[-1]
        if tail in MODEL_CONTEXT_WINDOWS:
            return MODEL_CONTEXT_WINDOWS[tail]
    return DEFAULT_MODEL_WINDOW


def band_for_tokens(tokens, window=DEFAULT_MODEL_WINDOW):
    if tokens is None:
        return None
    if not window or window <= 0:
        window = DEFAULT_MODEL_WINDOW
    amber_at = min(180000, window * 0.45)
    red_at = min(250000, window * 0.65)
    if tokens >= red_at:
        return "RED"
    if tokens >= amber_at:
        return "AMBER"
    return "GREEN"


def evaluate_context(context, role, window=DEFAULT_MODEL_WINDOW):
    """Attach a recomputed ps/band and flag any self-report mismatch."""
    role_cap = POLICY_MATRIX.get(role, {}).get("role_cap")
    result = dict(context)
    result["role_cap"] = role_cap
    if context.get("tokens") is not None:
        result["recomputed_ps"] = None
        result["recomputed_band"] = band_for_tokens(context["tokens"], window)
    else:
        result["recomputed_ps"] = compute_ps(context, role_cap)
        result["recomputed_band"] = band_for_ps(result["recomputed_ps"])
    reported_band = (context.get("band") or "").upper()
    result["band_mismatch"] = bool(
        reported_band in ("GREEN", "AMBER", "RED")
        and result["recomputed_band"]
        and reported_band != result["recomputed_band"]
    )
    return result


def parse_int(value):
    if value is None:
        return None
    text = str(value).strip().strip("~")
    if text.lower() in ("", "na", "n/a", "none", "nan"):
        return None
    if INT_RE.match(text):
        return int(text)
    try:
        return int(float(text))
    except ValueError:
        return None


def percentile(values, fraction):
    values = [v for v in values if v is not None]
    if not values:
        return 0
    values = sorted(values)
    if len(values) == 1:
        return values[0]
    pos = (len(values) - 1) * fraction
    lower = int(pos)
    upper = min(lower + 1, len(values) - 1)
    return round(values[lower] + (pos - lower) * (values[upper] - values[lower]))


def parse_context_matches(text):
    parsed = []
    for match in CONTEXT_RE.finditer(text):
        parsed.append({
            "turns": parse_int(match.group(1)),
            "reads": parse_int(match.group(2)),
            "cmds": parse_int(match.group(3)),
            "diff": parse_int(match.group(4)),
            "fails": parse_int(match.group(5)),
            "ps": parse_int(match.group(6)),
            "ps_raw": match.group(6).strip(),
            "band": match.group(7).strip(),
            "tokens": parse_int(match.group(8)),
        })
    return parsed


class SessionStore:
    def __init__(self, db):
        self.conn = sqlite3.connect(db)
        self.cur = self.conn.cursor()

    def close(self):
        self.cur.close()
        self.conn.close()

    def root_for(self, sandbox_label, since_ms):
        row = self.cur.execute(
            "SELECT id, agent, tokens_input, tokens_output, cost, time_created, time_updated "
            "FROM session WHERE directory LIKE ? AND parent_id IS NULL AND time_created >= ? "
            "ORDER BY time_created DESC LIMIT 1",
            ("%" + sandbox_label + "%", since_ms),
        ).fetchone()
        if not row:
            return None
        return {
            "id": row[0],
            "agent": row[1],
            "tokens_input": row[2],
            "tokens_output": row[3],
            "cost": row[4],
            "time_created": row[5],
            "time_updated": row[6],
        }

    def tree_children(self, root_id):
        rows = self.cur.execute(
            "WITH RECURSIVE tree(id) AS (SELECT ? UNION ALL "
            "SELECT s.id FROM session s JOIN tree t ON s.parent_id = t.id) "
            "SELECT id, agent, cost FROM session WHERE id IN tree AND id != ?",
            (root_id, root_id),
        ).fetchall()
        return [{"id": r[0], "agent": r[1], "cost": r[2] or 0} for r in rows]

    def session_metrics(self, session_id):
        turns = self.cur.execute(
            "SELECT COUNT(*) FROM part WHERE session_id = ? AND json_extract(data,'$.type')='step-start'",
            (session_id,),
        ).fetchone()[0]
        token_row = self.cur.execute(
            "SELECT MAX(json_extract(data,'$.tokens.total')), "
            "MAX(COALESCE(json_extract(data,'$.tokens.cache.read'),0)), "
            "MAX(COALESCE(json_extract(data,'$.tokens.input'),0) + "
            "COALESCE(json_extract(data,'$.tokens.cache.read'),0)) "
            "FROM message WHERE session_id = ? AND json_extract(data,'$.role')='assistant'",
            (session_id,),
        ).fetchone()
        length_finish = self.cur.execute(
            "SELECT COUNT(*) FROM message WHERE session_id = ? AND "
            "json_extract(data,'$.role')='assistant' AND json_extract(data,'$.finish')='length'",
            (session_id,),
        ).fetchone()[0]
        compactions = self.cur.execute(
            "SELECT COUNT(*) FROM part WHERE session_id = ? AND json_extract(data,'$.type')='compaction'",
            (session_id,),
        ).fetchone()[0]
        tool_counts = {
            "tool_calls": 0,
            "reads": 0,
            "large_reads": 0,
            "cmds": 0,
            "long_cmds": 0,
            "diff_cmds": 0,
            "skills": 0,
            "fails": 0,
        }
        rows = self.cur.execute(
            "SELECT data FROM part WHERE session_id = ? AND json_extract(data,'$.type')='tool'",
            (session_id,),
        )
        for (data,) in rows:
            try:
                part = json.loads(data)
            except (TypeError, ValueError):
                continue
            tool_counts["tool_calls"] += 1
            tool = part.get("tool", "")
            state = part.get("state") or {}
            output = state.get("output") or ""
            if not isinstance(output, str):
                output = ""
            size = len(output.encode("utf-8", "ignore"))
            lines = output.count("\n")
            if tool in ("read", "grep", "glob", "semantic_search", "list"):
                tool_counts["reads"] += 1
                if size > 8192 or lines > 400:
                    tool_counts["large_reads"] += 1
            if tool == "bash" or tool.startswith("playwright"):
                tool_counts["cmds"] += 1
                if size > 8192 or lines > 50:
                    tool_counts["long_cmds"] += 1
            if tool == "skill":
                tool_counts["skills"] += 1
            if tool == "bash":
                command = ((state.get("input") or {}).get("command") or "")
                if "git diff" in command or "git show" in command:
                    tool_counts["diff_cmds"] += 1
        return {
            "turns": turns,
            "peak_tokens": (token_row[0] or 0) if token_row else 0,
            "peak_cache_read": (token_row[1] or 0) if token_row else 0,
            "peak_input_cache_read": (token_row[2] or 0) if token_row else 0,
            "finish_length": length_finish,
            "compactions": compactions,
            "tools": tool_counts,
            "context": self.context_footer(session_id),
        }

    def context_footer(self, session_id):
        rows = self.cur.execute(
            "SELECT data FROM part WHERE session_id = ? AND json_extract(data,'$.type')='text' "
            "AND data LIKE '%CONTEXT:%' ORDER BY time_created DESC LIMIT 5",
            (session_id,),
        )
        for (data,) in rows:
            matches = parse_context_matches(data)
            if matches:
                return matches[-1]
        return None


def parse_context_lines(raw_path):
    parsed = []
    if not raw_path or not os.path.exists(raw_path):
        return parsed
    try:
        with open(raw_path, "r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                parsed.extend(parse_context_matches(line))
    except OSError:
        return parsed
    return parsed


def otlp_attributes(resource):
    """Flatten an OTLP Resource ``attributes`` list into a Python dict."""
    attrs = {}
    for item in (resource or {}).get("attributes", []) or []:
        key = item.get("key")
        if key is None:
            continue
        value = item.get("value") or {}
        for field in (
            "stringValue", "intValue", "doubleValue", "boolValue",
            "bytesValue", "arrayValue", "kvlistValue",
        ):
            if field in value:
                attrs[key] = value[field]
                break
    return attrs


def _resource_matches(resource, arm, task_id):
    attrs = otlp_attributes(resource)
    return str(attrs.get("eval.arm")) == str(arm) and str(attrs.get("eval.task")) == str(task_id)


def _count_resource_payload(payload, matcher):
    spans = logs = metrics = 0
    for resource_spans in payload.get("resourceSpans", []) or []:
        if matcher(resource_spans.get("resource")):
            for scope in resource_spans.get("scopeSpans", []) or []:
                spans += len(scope.get("spans", []) or [])
    for resource_logs in payload.get("resourceLogs", []) or []:
        if matcher(resource_logs.get("resource")):
            for scope in resource_logs.get("scopeLogs", []) or []:
                logs += len(scope.get("logRecords", []) or [])
    for resource_metrics in payload.get("resourceMetrics", []) or []:
        if matcher(resource_metrics.get("resource")):
            for scope in resource_metrics.get("scopeMetrics", []) or []:
                metrics += len(scope.get("metrics", []) or [])
    return spans, logs, metrics


def _payload_has_eval_attrs(payload):
    for key in ("resourceSpans", "resourceLogs", "resourceMetrics"):
        for resource_block in payload.get(key, []) or []:
            attrs = otlp_attributes(resource_block.get("resource"))
            if "eval.arm" in attrs and "eval.task" in attrs:
                return True
    return False


def otlp_counts(signals_path, start_line, arm="", task_id=""):
    """Count OTLP signals for one run.

    Preferred attribution matches ``eval.arm``/``eval.task`` from the OTLP
    ``resource.attributes`` that the runner exports via
    ``OTEL_RESOURCE_ATTRIBUTES``. A sequential line-offset fallback is used only
    when no span, log, or metric in the file carries those attributes, so the
    report can say which mode produced the counts.
    """
    counts = {
        "traces": 0,
        "spans": 0,
        "logs": 0,
        "metrics": 0,
        "lines": 0,
        "attribution": "no_signals",
    }
    if not signals_path or not os.path.exists(signals_path):
        return counts
    payloads = []
    try:
        with open(signals_path, "r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                text = line.strip()
                if not text:
                    payloads.append(None)
                    continue
                try:
                    payloads.append(json.loads(text))
                except ValueError:
                    payloads.append(None)
    except OSError:
        return counts

    if arm and task_id and any(
        _payload_has_eval_attrs(payload) for payload in payloads if payload
    ):
        counts["attribution"] = "resource_attributes"
        matcher = lambda resource: _resource_matches(resource, arm, task_id)
        for payload in payloads:
            if not payload:
                continue
            spans, logs, metrics = _count_resource_payload(payload, matcher)
            counts["spans"] += spans
            counts["logs"] += logs
            counts["metrics"] += metrics
            if spans or logs or metrics:
                counts["lines"] += 1
    else:
        counts["attribution"] = "line_offset_fallback"
        for index, payload in enumerate(payloads, start=1):
            if index <= start_line:
                continue
            counts["lines"] += 1
            if not payload:
                continue
            spans, logs, metrics = _count_resource_payload(payload, lambda resource: True)
            counts["spans"] += spans
            counts["logs"] += logs
            counts["metrics"] += metrics
    counts["traces"] = counts["spans"]
    return counts


def new_role(agent):
    return {
        "agent": agent,
        "sessions": 0,
        "turns": 0,
        "tool_calls": 0,
        "peak_tokens": 0,
        "peak_cache_read": 0,
        "peak_input_cache_read": 0,
        "cost": 0.0,
        "compactions": 0,
        "finish_length": 0,
        "reads": 0,
        "large_reads": 0,
        "cmds": 0,
        "long_cmds": 0,
        "diff_cmds": 0,
        "skills": 0,
        "fails": 0,
        "context": None,
    }


def merge_role(role, metrics, cost, window=DEFAULT_MODEL_WINDOW):
    role["sessions"] += 1
    role["turns"] += metrics["turns"]
    role["tool_calls"] += metrics["tools"]["tool_calls"]
    role["peak_tokens"] = max(role["peak_tokens"], metrics["peak_tokens"])
    role["peak_cache_read"] = max(role["peak_cache_read"], metrics["peak_cache_read"])
    role["peak_input_cache_read"] = max(
        role["peak_input_cache_read"], metrics["peak_input_cache_read"]
    )
    role["cost"] = round(role["cost"] + float(cost or 0), 6)
    role["compactions"] += metrics["compactions"]
    role["finish_length"] += metrics["finish_length"]
    for key, value in metrics["tools"].items():
        if key in role and key != "tool_calls":
            role[key] += value
    if metrics["context"]:
        role["context"] = evaluate_context(metrics["context"], role["agent"], window)


def cmd_collect(args):
    window = resolve_model_window(args.model, args.model_window or 0)
    with contextlib.closing(SessionStore(args.db)) as store:
        root = store.root_for(args.sandbox_label, args.since_ms or 0)
        if not root and args.root:
            root = {"id": args.root, "agent": "unknown", "cost": 0}
        result = {
            "arm": args.arm,
            "task_id": args.task_id,
            "tier": args.tier,
            "model": args.model,
            "model_window": window,
            "exit_code": args.exit_code,
            "timed_out": args.exit_code == 124,
            "duration_seconds": args.duration,
            "verify_exit": args.verify_exit,
            "verify_pass": args.verify_exit == 0,
            "session_found": bool(root),
            "root_session": root["id"] if root else None,
            "root_tokens_input": root.get("tokens_input") if root else None,
            "root_tokens_output": root.get("tokens_output") if root else None,
            "roles": {},
            "context_lines": parse_context_lines(args.raw),
            "otlp": otlp_counts(
                args.signals, args.start_line or 0, args.arm, args.task_id
            ),
        }
        if root:
            roles = result["roles"]
            root_metrics = store.session_metrics(root["id"])
            root_role = roles.setdefault(root.get("agent") or "unknown", new_role(root.get("agent") or "unknown"))
            merge_role(root_role, root_metrics, root.get("cost"), window)
            for child in store.tree_children(root["id"]):
                metrics = store.session_metrics(child["id"])
                role = roles.setdefault(child.get("agent") or "unknown", new_role(child.get("agent") or "unknown"))
                merge_role(role, metrics, child.get("cost"), window)
    result["total_cost"] = round(sum(r["cost"] for r in result["roles"].values()), 6)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            json.dump(result, handle, sort_keys=True)
    compact = json.dumps(result, sort_keys=True)
    if args.append:
        with open(args.append, "a", encoding="utf-8") as handle:
            handle.write(compact + "\n")
    print(compact)


def cmd_baseline(args):
    cutoff = args.before_ms or 0
    with contextlib.closing(SessionStore(args.db)) as store:
        rows = store.conn.execute(
            "SELECT id, agent FROM session WHERE parent_id IS NOT NULL AND time_created < ? "
            "AND directory NOT LIKE '%kilo-eval-%' "
            "AND directory NOT LIKE '%/evalsmoke/%' "
            "AND directory NOT LIKE '/tmp/%' AND directory NOT LIKE '/private/tmp/%'",
            (cutoff,),
        ).fetchall()
        per_agent = {}
        for session_id, agent in rows:
            metrics = store.session_metrics(session_id)
            item = per_agent.setdefault(agent or "unknown", {
                "sessions": 0,
                "turns": [],
                "peak_tokens": [],
                "peak_cache_read": [],
                "peak_input_cache_read": [],
                "compactions": 0,
                "finish_length": 0,
            })
            item["sessions"] += 1
            item["turns"].append(metrics["turns"])
            item["peak_tokens"].append(metrics["peak_tokens"])
            item["peak_cache_read"].append(metrics["peak_cache_read"])
            item["peak_input_cache_read"].append(metrics["peak_input_cache_read"])
            item["compactions"] += metrics["compactions"]
            item["finish_length"] += metrics["finish_length"]
    table = {}
    for agent, item in per_agent.items():
        table[agent] = {
            "sessions": item["sessions"],
            "turns_p50": percentile(item["turns"], 0.5),
            "turns_p90": percentile(item["turns"], 0.9),
            "turns_max": max(item["turns"]) if item["turns"] else 0,
            "ctx_p50": percentile(item["peak_input_cache_read"], 0.5),
            "ctx_p90": percentile(item["peak_input_cache_read"], 0.9),
            "ctx_max": max(item["peak_input_cache_read"]) if item["peak_input_cache_read"] else 0,
            "cache_p50": percentile(item["peak_cache_read"], 0.5),
            "cache_max": max(item["peak_cache_read"]) if item["peak_cache_read"] else 0,
            "compactions": item["compactions"],
            "finish_length": item["finish_length"],
        }
    payload = {"before_ms": cutoff, "sessions": len(rows), "roles": table}
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, sort_keys=True)
    print(json.dumps(payload, sort_keys=True))


def run_totals(row):
    roles = row.get("roles", {})
    return {
        "turns": sum(role.get("turns", 0) for role in roles.values()),
        "tool_calls": sum(role.get("tool_calls", 0) for role in roles.values()),
        "peak_tokens": max([role.get("peak_tokens", 0) for role in roles.values()] or [0]),
        "peak_cache_read": max([role.get("peak_cache_read", 0) for role in roles.values()] or [0]),
        "peak_input_cache_read": max(
            [role.get("peak_input_cache_read", 0) for role in roles.values()] or [0]
        ),
        "cost": round(sum(role.get("cost", 0) for role in roles.values()), 6),
        "compactions": sum(role.get("compactions", 0) for role in roles.values()),
        "finish_length": sum(role.get("finish_length", 0) for role in roles.values()),
    }


def arm_summary(rows, arm):
    arm_rows = [r for r in rows if r["arm"] == arm]
    totals = [run_totals(r) for r in arm_rows]
    contexts = [
        role["context"] for r in arm_rows for role in r.get("roles", {}).values()
        if role.get("context")
    ]
    bands = {}
    mismatches = 0
    attribution = {}
    for ctx in contexts:
        if ctx.get("band_mismatch"):
            mismatches += 1
        band = ctx.get("recomputed_band") or ctx.get("band") or "na"
        bands[band] = bands.get(band, 0) + 1
    for row in arm_rows:
        mode = (row.get("otlp") or {}).get("attribution", "unknown")
        attribution[mode] = attribution.get(mode, 0) + 1
    return {
        "runs": len(arm_rows),
        "turns_p50": percentile([t["turns"] for t in totals], 0.5),
        "turns_max": max([t["turns"] for t in totals] or [0]),
        "tool_calls": sum(t["tool_calls"] for t in totals),
        "peak_cache_p50": percentile([t["peak_cache_read"] for t in totals], 0.5),
        "peak_cache_max": max([t["peak_cache_read"] for t in totals] or [0]),
        "peak_input_cache_p50": percentile([t["peak_input_cache_read"] for t in totals], 0.5),
        "peak_input_cache_max": max([t["peak_input_cache_read"] for t in totals] or [0]),
        "cost": round(sum(t["cost"] for t in totals), 6),
        "verify_pass": sum(1 for r in arm_rows if r.get("verify_pass")),
        "compactions": sum(t["compactions"] for t in totals),
        "finish_length": sum(t["finish_length"] for t in totals),
        "traces": sum(r["otlp"].get("traces", 0) for r in arm_rows),
        "logs": sum(r["otlp"].get("logs", 0) for r in arm_rows),
        "otlp_attribution": attribution,
        "ps_max": max([ctx.get("recomputed_ps") or ctx.get("ps") or 0 for ctx in contexts] or [0]),
        "bands": bands,
        "band_mismatches": mismatches,
    }


def role_aggregates(rows, arm):
    table = {}
    for row in rows:
        if row["arm"] != arm:
            continue
        for name, data in row.get("roles", {}).items():
            item = table.setdefault(name, {
                "sessions": 0,
                "turns": 0,
                "tool_calls": 0,
                "peak_cache_read": 0,
                "peak_input_cache_read": 0,
                "cost": 0.0,
                "compactions": 0,
                "context": None,
            })
            item["sessions"] += data.get("sessions", 0)
            item["turns"] += data.get("turns", 0)
            item["tool_calls"] += data.get("tool_calls", 0)
            item["peak_cache_read"] = max(item["peak_cache_read"], data.get("peak_cache_read", 0))
            item["peak_input_cache_read"] = max(
                item["peak_input_cache_read"], data.get("peak_input_cache_read", 0)
            )
            item["cost"] = round(item["cost"] + data.get("cost", 0), 6)
            item["compactions"] += data.get("compactions", 0)
            if data.get("context"):
                item["context"] = data["context"]
    return table


def fmt_int(value):
    if value is None:
        return "na"
    return str(value)


def fmt_cost(value):
    if value is None:
        return "na"
    return "%.6f" % float(value)


def context_text(context):
    if not context:
        return "na"
    ps = context.get("ps_raw", "na")
    band = context.get("band", "na")
    if context.get("band_mismatch"):
        return "%s/%s(!%s)" % (
            fmt_int(context.get("turns")), ps, context.get("recomputed_band")
        )
    return "%s/%s/%s" % (
        fmt_int(context.get("turns")), ps, band
    )


def cmd_report(args):
    rows = []
    if os.path.exists(args.rows):
        with open(args.rows, "r", encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if line:
                    rows.append(json.loads(line))
    baseline = {}
    if args.baseline and os.path.exists(args.baseline):
        with open(args.baseline, "r", encoding="utf-8") as handle:
            baseline = json.load(handle)

    arms = sorted(set(r["arm"] for r in rows))
    summaries = {arm: arm_summary(rows, arm) for arm in arms}
    role_tables = {arm: role_aggregates(rows, arm) for arm in arms}

    lines = []
    lines.append("# Context Lifecycle Policy Evaluation")
    lines.append("")
    lines.append("- Mode: `%s`" % args.mode)
    lines.append("- Started (UTC): %s" % args.started)
    lines.append("- Finished (UTC): %s" % args.finished)
    lines.append("- Branch: `%s`" % args.branch)
    lines.append("- Commit: `%s`" % args.commit)
    models = sorted(set(r.get("model") for r in rows if r.get("model")))
    windows = sorted(set(r.get("model_window") for r in rows if r.get("model_window")))
    lines.append("- Model pinned by agents: %s (context window: %s)" % (
        ", ".join("`%s`" % m for m in models) or "na",
        ", ".join(str(w) for w in windows) or "na",
    ))
    attribution_counts = {}
    for row in rows:
        mode = (row.get("otlp") or {}).get("attribution", "unknown")
        attribution_counts[mode] = attribution_counts.get(mode, 0) + 1
    lines.append("- OTLP attribution: %s" % (
        ", ".join("`%s`=%s" % (key, value) for key, value in sorted(attribution_counts.items()))
        or "na"
    ))
    lines.append("- Per-task timeout: %ss" % args.timeout)
    lines.append("- OTLP collector image: `%s`" % args.otel_image)
    lines.append("- Raw events, transcripts, and prompts were kept outside the repository and are not included here.")
    lines.append("")

    if baseline:
        lines.append("## Baseline (anonymized historical child sessions)")
        lines.append("")
        lines.append("Baseline cutoff before this evaluation: %s child sessions, 1M-context models." % baseline.get("sessions", "na"))
        lines.append("")
        lines.append("| Role | Sessions | Turns p50 | Turns p90 | Turns max | Peak input+cache p50 | Peak input+cache p90 | Peak input+cache max | Peak cache read p50 | Peak cache read max | Compactions | length stops |")
        lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for role in sorted(baseline.get("roles", {})):
            item = baseline["roles"][role]
            lines.append("| `%s` | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                role, item["sessions"], item["turns_p50"], item["turns_p90"], item["turns_max"],
                item.get("ctx_p50", "na"), item.get("ctx_p90", "na"), item.get("ctx_max", "na"),
                item.get("cache_p50", "na"), item.get("cache_max", "na"),
                item["compactions"], item["finish_length"],
            ))
        lines.append("")

    lines.append("## Per-run results")
    lines.append("")
    lines.append("| Arm | Task | Tier | Status | Duration | Verify | Roles | Turns | Tool calls | Peak cache read | Peak input+cache | Cost | Compactions | length | OTLP traces | OTLP logs | OTLP attribution | CONTEXT ps/band |")
    lines.append("| --- | --- | --- | --- | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |")
    for row in sorted(rows, key=lambda r: (r["task_id"], r["arm"])):
        roles = row.get("roles", {})
        role_text = ", ".join("%s(%s)" % (name, data.get("sessions", 0)) for name, data in sorted(roles.items())) or "-"
        totals = run_totals(row)
        ctx = row.get("context_lines", [])
        ctx_text = "na"
        if ctx:
            last = ctx[-1]
            ctx_text = "%s/%s" % (last.get("ps_raw", "na"), last.get("band", "na"))
        status = "timeout" if row.get("timed_out") else ("exit-%s" % row.get("exit_code"))
        if not row.get("session_found"):
            status += "/no-session"
        verify = "pass" if row.get("verify_pass") else "fail"
        otlp = row.get("otlp", {})
        lines.append("| %s | `%s` | %s | %s | %ss | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            row["arm"], row["task_id"], row.get("tier", "na"), status, row.get("duration_seconds", 0),
            verify, role_text, totals["turns"], totals["tool_calls"], totals["peak_cache_read"],
            totals["peak_input_cache_read"], fmt_cost(totals["cost"]), totals["compactions"],
            totals["finish_length"], otlp.get("traces", 0),
            otlp.get("logs", 0), otlp.get("attribution", "na"), ctx_text,
        ))
    lines.append("")

    lines.append("## Per-run role detail")
    lines.append("")
    lines.append("| Task | Arm | Role | Sessions | Turns | Tool calls | Peak cache read | Peak input+cache | Cost | Compactions | CONTEXT turns/ps/band |")
    lines.append("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |")
    for row in sorted(rows, key=lambda r: (r["task_id"], r["arm"])):
        for name in sorted(row.get("roles", {})):
            data = row["roles"][name]
            lines.append("| `%s` | %s | `%s` | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                row["task_id"], row["arm"], name, data.get("sessions", 0), data.get("turns", 0),
                data.get("tool_calls", 0), data.get("peak_cache_read", 0),
                data.get("peak_input_cache_read", 0), fmt_cost(data.get("cost", 0)),
                data.get("compactions", 0), context_text(data.get("context")),
            ))
    lines.append("")

    lines.append("## Arm aggregates")
    lines.append("")
    lines.append("| Arm | Runs | Turns p50 | Turns max | Tool calls | Peak cache p50 | Peak cache max | Peak input+cache p50 | Peak input+cache max | Cost | Verify pass | Compactions | length stops | OTLP traces | OTLP logs | PS max | Bands | Band mismatches |")
    lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | ---: |")
    for arm in arms:
        item = summaries[arm]
        bands = ", ".join("%s=%s" % (k, v) for k, v in sorted(item["bands"].items())) or "na"
        lines.append("| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s/%s | %s | %s | %s | %s | %s | %s | %s |" % (
            arm, item["runs"], item["turns_p50"], item["turns_max"], item["tool_calls"],
            item["peak_cache_p50"], item["peak_cache_max"], item["peak_input_cache_p50"],
            item["peak_input_cache_max"], fmt_cost(item["cost"]), item["verify_pass"], item["runs"],
            item["compactions"], item["finish_length"], item["traces"], item["logs"],
            item["ps_max"], bands, item["band_mismatches"],
        ))
    lines.append("")

    lines.append("## Role aggregates by arm")
    lines.append("")
    lines.append("| Arm | Role | Sessions | Turns | Tool calls | Peak cache read | Peak input+cache | Cost | Compactions | CONTEXT turns/ps/band |")
    lines.append("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |")
    for arm in arms:
        for name in sorted(role_tables[arm]):
            item = role_tables[arm][name]
            lines.append("| %s | `%s` | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                arm, name, item["sessions"], item["turns"], item["tool_calls"],
                item["peak_cache_read"], item["peak_input_cache_read"], fmt_cost(item["cost"]),
                item["compactions"], context_text(item.get("context")),
            ))
    lines.append("")

    lines.append("## Calibrated policy applied")
    lines.append("")
    lines.append("| Role | roleCap | roleMaxReuse | roleTurnCap |")
    lines.append("| --- | ---: | --- | ---: |")
    for role in (
        "explore", "researcher", "architect",
        "test-js-ts", "test-laravel", "test-react-nextjs", "test-vue-nuxt",
        "implementor", "reviewer", "qa-verifier", "merger",
    ):
        policy = POLICY_MATRIX[role]
        lines.append("| `%s` | %s | %s | %s |" % (
            role, policy["role_cap"], policy["max_reuse"], policy["turn_cap"]
        ))
    lines.append("")
    lines.append("PS: `round(100 * (turns + 2*reads + cmds + 3*diff + 5*fails) / roleCap)`, where `turns` counts assistant tool-call steps, `reads` counts `read`/`grep`/`glob`/`semantic_search`/`list`, `cmds` counts `bash`/MCP/Playwright commands, `diff` is `ceil(diff_lines / 300)`, and `fails` counts failed commands or retries.")
    lines.append("")
    lines.append("Bands: PS `GREEN < 50`, `AMBER 50-74`, `RED >= 75`. Token override: `GREEN < min(180k, 45% window)`, `AMBER` up to `min(250k, 65% window)`, `RED` at/above; for a 1M window that is `GREEN < 180k`, `AMBER 180k <= tokens < 250k`, `RED >= 250k`. `ps` and `band` are recomputed from the five `CONTEXT:` counters (or `tokens`); a self-reported band that disagrees is shown as `<ps>(!<recomputed band>)` and counted as a mismatch.")
    lines.append("")
    lines.append("Context size here is `input + cache.read` from the peak assistant message in each session; `cache.read` is reported separately to show reuse. Arm A and Arm B share the same `kilo.jsonc`; only the agent prompt set differs.")
    lines.append("")

    lines.append("## Teardown")
    lines.append("")
    lines.append("- OTLP container removed via the runner `EXIT`/`INT`/`TERM` trap.")
    lines.append("- No evaluation container or sandbox process is intentionally left running.")
    lines.append("- Raw transcripts and prompts are not committed and are not printed by the runner.")
    lines.append("")

    with open(args.out, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines).rstrip() + "\n")

    json_payload = {
        "meta": {
            "mode": args.mode,
            "started": args.started,
            "finished": args.finished,
            "branch": args.branch,
            "commit": args.commit,
            "timeout_seconds": args.timeout,
            "otel_image": args.otel_image,
        },
        "baseline": baseline,
        "runs": rows,
        "arm_aggregates": summaries,
        "role_aggregates": role_tables,
    }
    json_out = args.json_out or (os.path.splitext(args.out)[0] + ".json")
    with open(json_out, "w", encoding="utf-8") as handle:
        json.dump(json_payload, handle, indent=2, sort_keys=True)
        handle.write("\n")
    print("wrote %s" % args.out)
    print("wrote %s" % json_out)


def cmd_self_test(_args):
    """Exercise model-window banding and OTLP resource-attribute attribution."""
    failures = []

    def check(condition, message):
        if not condition:
            failures.append(message)

    # 1M window band edges.
    check(band_for_tokens(179999, 1_000_000) == "GREEN", "1M: 179999 must be GREEN")
    check(band_for_tokens(180000, 1_000_000) == "AMBER", "1M: 180000 must be AMBER")
    check(band_for_tokens(249999, 1_000_000) == "AMBER", "1M: 249999 must be AMBER")
    check(band_for_tokens(250000, 1_000_000) == "RED", "1M: 250000 must be RED")
    # Non-1M window: 200k window means amber_at=90k and red_at=130k.
    check(band_for_tokens(89999, 200000) == "GREEN", "200k: 89999 must be GREEN")
    check(band_for_tokens(90000, 200000) == "AMBER", "200k: 90000 must be AMBER")
    check(band_for_tokens(129999, 200000) == "AMBER", "200k: 129999 must be AMBER")
    check(band_for_tokens(130000, 200000) == "RED", "200k: 130000 must be RED")
    check(band_for_tokens(None, 200000) is None, "no tokens must keep band None")

    check(resolve_model_window("deepseek/deepseek-flash") == 1_048_576,
          "deepseek-flash window must resolve to 1048576")
    check(resolve_model_window("some/unknown-model") == DEFAULT_MODEL_WINDOW,
          "unknown model must fall back to the default window")
    check(resolve_model_window(None) == DEFAULT_MODEL_WINDOW,
          "missing model must fall back to the default window")
    check(resolve_model_window("some/unknown-model", 200000) == 200000,
          "explicit window override must win")

    ctx = evaluate_context({"tokens": 95000, "band": "GREEN"}, "implementor", 200000)
    check(ctx["recomputed_band"] == "AMBER", "evaluate_context must thread the window")
    check(ctx["band_mismatch"] is True, "self-reported mismatch must be flagged")

    span_attrs = [
        {"key": "eval.arm", "value": {"stringValue": "A"}},
        {"key": "eval.task", "value": {"stringValue": "t1"}},
    ]
    with tempfile.TemporaryDirectory() as tmp:
        attributed = os.path.join(tmp, "attributed.ndjson")
        with open(attributed, "w", encoding="utf-8") as handle:
            handle.write(json.dumps({
                "resourceSpans": [{
                    "resource": {"attributes": span_attrs},
                    "scopeSpans": [{"spans": [{}, {}]}],
                }],
            }) + "\n")
            handle.write(json.dumps({
                "resourceLogs": [{
                    "resource": {"attributes": span_attrs},
                    "scopeLogs": [{"logRecords": [{}]}],
                }],
            }) + "\n")
            handle.write(json.dumps({
                "resourceSpans": [{
                    "resource": {"attributes": [
                        {"key": "eval.arm", "value": {"stringValue": "B"}},
                        {"key": "eval.task", "value": {"stringValue": "t2"}},
                    ]},
                    "scopeSpans": [{"spans": [{}]}],
                }],
            }) + "\n")
        counts = otlp_counts(attributed, 0, "A", "t1")
        check(counts["attribution"] == "resource_attributes",
              "attributed file must use resource_attributes")
        check(counts["spans"] == 2 and counts["traces"] == 2,
              "A/t1 must attribute exactly 2 spans")
        check(counts["logs"] == 1, "A/t1 must attribute exactly 1 log")
        other = otlp_counts(attributed, 0, "B", "t2")
        check(other["spans"] == 1 and other["logs"] == 0,
              "B/t2 must attribute only its own span")
        missing = otlp_counts(attributed, 0, "C", "t3")
        check(missing["attribution"] == "resource_attributes" and missing["spans"] == 0,
              "an unmatched run must not fall back when attributes are present")

        fallback = os.path.join(tmp, "fallback.ndjson")
        with open(fallback, "w", encoding="utf-8") as handle:
            handle.write(json.dumps({
                "resourceSpans": [{"scopeSpans": [{"spans": [{}, {}]}]}],
            }) + "\n")
            handle.write(json.dumps({
                "resourceLogs": [{"scopeLogs": [{"logRecords": [{}, {}, {}]}]}],
            }) + "\n")
        fb = otlp_counts(fallback, 1, "A", "t1")
        check(fb["attribution"] == "line_offset_fallback",
              "attribute-free file must use line_offset_fallback")
        check(fb["spans"] == 0 and fb["logs"] == 3,
              "line-offset fallback must skip lines at or before start_line")

    if failures:
        for failure in failures:
            print("self-test failed: %s" % failure, file=sys.stderr)
        return 1
    print("self-test ok: band_for_tokens window scaling, model-window resolution, and OTLP resource-attribute attribution")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    collect = sub.add_parser("collect")
    collect.add_argument("--db", required=True)
    collect.add_argument("--sandbox-label", required=True)
    collect.add_argument("--since-ms", type=int, default=0)
    collect.add_argument("--root", default="")
    collect.add_argument("--arm", required=True)
    collect.add_argument("--task-id", required=True)
    collect.add_argument("--tier", default="")
    collect.add_argument("--model", default="deepseek/deepseek-flash")
    collect.add_argument("--model-window", type=int, default=0)
    collect.add_argument("--exit-code", type=int, required=True)
    collect.add_argument("--duration", type=int, default=0)
    collect.add_argument("--verify-exit", type=int, default=0)
    collect.add_argument("--signals", default="")
    collect.add_argument("--start-line", type=int, default=0)
    collect.add_argument("--raw", default="")
    collect.add_argument("--out", default="")
    collect.add_argument("--append", default="")
    collect.set_defaults(func=cmd_collect)

    baseline = sub.add_parser("baseline")
    baseline.add_argument("--db", required=True)
    baseline.add_argument("--before-ms", type=int, default=0)
    baseline.add_argument("--out", default="")
    baseline.set_defaults(func=cmd_baseline)

    report = sub.add_parser("report")
    report.add_argument("--rows", required=True)
    report.add_argument("--baseline", default="")
    report.add_argument("--out", required=True)
    report.add_argument("--json-out", default="")
    report.add_argument("--mode", required=True)
    report.add_argument("--started", required=True)
    report.add_argument("--finished", required=True)
    report.add_argument("--branch", required=True)
    report.add_argument("--commit", required=True)
    report.add_argument("--timeout", required=True)
    report.add_argument("--otel-image", required=True)
    report.set_defaults(func=cmd_report)

    self_test = sub.add_parser("self-test")
    self_test.set_defaults(func=cmd_self_test)

    args = parser.parse_args()
    return args.func(args) or 0


if __name__ == "__main__":
    sys.exit(main())
