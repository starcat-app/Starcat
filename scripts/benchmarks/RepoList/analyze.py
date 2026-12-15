"""PERF-02。按本次实验的两个 signpost 截取目标进程卡顿，汇总每轮原始结果。"""
import csv
import json
import math
import statistics
import sys
from pathlib import Path
from xml.etree import ElementTree


def rows(file, names):
    """xctrace 会用 ref 复用前面出现的标量与进程，必须解析后才能按时间过滤。"""
    known = {}
    for _, element in ElementTree.iterparse(file, events=("end",)):
        if element.tag in names and element.get("id"):
            known[element.get("id")] = element.get("fmt") if element.tag == "process" else element.text
        if element.tag != "row":
            continue
        record = {}
        for field in element:
            if field.tag not in names:
                continue
            if "ref" in field.attrib:
                value = known[field.attrib["ref"]]
            else:
                value = field.get("fmt") if field.tag == "process" else field.text
            record[field.tag] = value
        element.clear()
        yield record


def percentile(values, fraction):
    """按最接近的秩计算，保留毫秒原值，不把显示回调间隔当成逐帧展示时间。"""
    return sorted(values)[math.ceil(len(values) * fraction) - 1]


def ranges(file):
    """只统计实验 signpost 内的目标进程时段，排除启动、切换与窗口关闭。"""
    intervals = {}
    for row in rows(file, {"event-time", "event-type", "subsystem", "signpost-name", "process"}):
        if row.get("subsystem") != "local.starcat.perf02":
            continue
        if not row["process"].startswith("StarcatListLab ("):
            raise ValueError(row["process"])
        intervals.setdefault(row["signpost-name"], {})[row["event-type"]] = int(row["event-time"])
    return intervals


def hitches(file, start, end):
    """同一时间窗发生重叠时只计一次。分别保留事件数、累计时长与最长事件。"""
    events = []
    for row in rows(file, {"process", "start-time", "duration", "boolean"}):
        if not row["process"].startswith("StarcatListLab (") or row["boolean"] != "0":
            continue
        begin = int(row["start-time"])
        finish = begin + int(row["duration"])
        if begin < end and finish > start:
            events.append((max(begin, start), min(finish, end)))
    total, longest, cursor = 0, 0, start
    for begin, finish in sorted(events):
        longest = max(longest, finish - begin)
        total += max(0, finish - max(begin, cursor))
        cursor = max(cursor, finish)
    return dict(events=len(events), hitch_ms=total / 1e6, worst_ms=longest / 1e6, ms_per_s=1000 * total / (end - start))


def measure(file):
    """检查驱动是否完成同等行程。正式轨迹与无 profiler 的补充样本分开处理。"""
    data = json.loads(file.read_text())
    trace = data["mode"] in ("trace", "pixel", "hot")
    intervals = ranges(file.with_suffix(".os-signpost.xml")) if trace else {}
    expected = {"Pixel"} if data["mode"] in ("pixel", "hot") else {"Steady", "Scroll"}
    if trace and set(intervals) != expected:
        raise ValueError(f"{file} has incomplete signposts")
    for key in ["steady", "fixed", "paged", "deep", "pixel"]:
        values = data.get(key + "_ms")
        if not values:
            continue
        steady = key == "steady"
        duration = sum(values)
        if len(values) != (180 if steady else 230):
            raise ValueError(f"{file} incomplete replay")
        validity = data["onscreen"] and data["hz"] == 60 and data["width"] == 440 and not data["reduced"]
        if steady:
            error = abs(data["steady_pixels"] - 3600)
        else:
            error = max(data[key + "_errors"])
        if key == "pixel":
            expected_count = data["count"] if data["mode"] == "hot" else 48
            validity = validity and data["initial"] == expected_count and data["occluded"] == 0
        item = dict(
            run=file.stem, mode=data["mode"], size=data["count"], variant=data["renderer"], phase=key,
            valid=int(validity and error <= 1), drift=error, duration_ms=duration, cpu_s=data[key + "_cpu"],
            p95_ms=percentile(values, .95), p99_ms=percentile(values, .99), over25=sum(value > 25 for value in values),
            ready_ms=data["ready_ms"], max_rss_mib=data["max_rss_mib"],
            selection_p95_ms=percentile(data["bottom_select_ms"], .95) if "bottom_select_ms" in data else None,
            layout_p95_ms=percentile(data["bottom_submit_ms"], .95) if "bottom_submit_ms" in data else None,
            select_cpu=data.get("bottom_select_cpu"), update_cpu=data.get("update_cpu"),
            idle_cpu=data.get("idle_cpu"), idle_mib=data.get("idle_mib"),
            switches_ms=statistics.median(data["switch_ms"]) if data.get("switch_ms") else None,
        )
        if trace:
            period = intervals[{"steady": "Steady", "pixel": "Pixel", "fixed": "Scroll"}[key]]
            elapsed = (period["End"] - period["Begin"]) / 1e6
            if abs(elapsed - duration) > 250:
                raise ValueError(f"{file} interval mismatch {elapsed} {duration}")
            item.update(hitches(file.with_suffix(".hitches.xml"), period["Begin"], period["End"]))
        yield item


if __name__ == "__main__":
    # 只读取指定批次，排除试跑、失败或未导出完成的文件。
    writer = None
    for argument in sys.argv[1:]:
        for result in measure(Path(argument)):
            if writer is None:
                writer = csv.DictWriter(sys.stdout, fieldnames=list(result))
                writer.writeheader()
            writer.writerow({name: round(value, 4) if isinstance(value, float) else value for name, value in result.items()})
