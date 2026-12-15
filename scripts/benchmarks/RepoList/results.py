"""从本地测量记录生成可离线查看的数据页。只嵌入隔离窗口的三张合成卡片截图。"""
import base64
import csv
import json
import statistics
from pathlib import Path

from analyze import measure


root = Path(__file__).resolve().parents[3] / "build" / "repo-list-lab"
renderers = {"S": "SwiftUI", "A": "混合", "B": "原生卡片"}


def collect(folder):
    """保留失败或偏移样本供复核，只让完整的可见窗口参与汇总。"""
    records = []
    for file in sorted(folder.glob("*.json")):
        data = json.loads(file.read_text())
        assert data["scale"] == 2 and data["visible"] == 8 and data["hz"] == 60
        assert data["heights"] == [85, 100, 85, 100, 100, 100, 100, 100]
        for item in measure(file):
            item.update(loaded=data["loaded"], appends=data["appends"], occluded=data.get("occluded"))
            if item["phase"] == "fixed":
                assert data["fixed_last"] == data["count"] - (1850 if data["mode"] == "regular" else 500)
            if data["mode"] == "hot":
                assert data["initial"] == data["loaded"] == 2000 and not data["appends"]
            item["source"] = str(file.relative_to(root.parent))
            records.append(item)
    return records


def section(label, context, rows, metrics):
    """数值、范围和单轮明细共用 CSV 数据，不通过手工抄数生成图表。"""
    valid = [row for row in rows if row["valid"]]
    groups = {variant: [row for row in valid if row["variant"] == variant] for variant in renderers}
    assert all(len(group) == 5 for group in groups.values()), (label, [len(group) for group in groups.values()])
    body = [f"<section><h2>{label}</h2><p>{context}</p>"]
    for metric, name, unit in metrics:
        values = {key: [row[metric] for row in group] for key, group in groups.items()}
        medians = {key: statistics.median(samples) for key, samples in values.items()}
        maximum = max(medians.values()) or 1
        print(label, name, {key: round(value, 4) for key, value in medians.items()})
        body.append(f"<h3>{name} <small>{unit}</small></h3>")
        for key, value in medians.items():
            width = value / maximum * 100
            body.append(f'<div class="row"><span>{key} · {renderers[key]}</span>'
                        f'<i><b class="{key}" style="width:{width:.2f}%"></b></i>'
                        f'<strong>{value:,.3f}</strong><small>{min(values[key]):,.3f} – {max(values[key]):,.3f}</small></div>')
    body.append("<details><summary>查看每轮原值和排除记录</summary><div class='wide'><table><tr><th>轮次与组别</th>")
    for _, name, unit in metrics:
        body.append(f"<th>{name} ({unit})</th>")
    body.append("<th>计入</th></tr>")
    for row in rows:
        body.append(f"<tr><td>{row['run']}</td>")
        for metric, _, _ in metrics:
            body.append(f"<td>{row[metric]:,.4f}</td>")
        body.append("<td>是</td></tr>" if row["valid"] else "<td>否</td></tr>")
    return "".join(body) + "</table></div></details></section>"


def image(key):
    """截图为 CuaDriver 针对指定实验进程的窗口截图，不包含系统桌面。"""
    encoded = base64.b64encode((root / f"{key}-select.png").read_bytes()).decode("ascii")
    return f'<figure><figcaption>{key} · {renderers[key]}</figcaption><img alt="{key} 选中第 3 行" src="data:image/png;base64,{encoded}"></figure>'


def generate():
    """固定数据集与驱动方式，防止把整屏跳转和常规滚动的结果混合。"""
    traces = collect(root / "results/trace-2000")
    full = collect(root.parent / "repo-list-lab-hot/results/hot-2000")
    paged = collect(root.parent / "repo-list-lab-pixel/results/pixel-2000")
    large = {size: collect(root / f"results/regular-{size}") for size in [10000, 50000]}
    extras = collect(root / "results/idle-2000") + collect(root / "results/bench-2000")
    records = traces + full + paged + large[10000] + large[50000] + extras
    with (root / "measurements.csv").open("w", newline="") as output:
        writer = csv.DictWriter(output, fieldnames=list(records[0]))
        writer.writeheader()
        writer.writerows(records)

    layout = """<!doctype html><html lang="zh-Hans"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Starcat · PERF-02 列表实测数据</title><style>
*{box-sizing:border-box}body{font:16px/1.6 -apple-system,BlinkMacSystemFont,sans-serif;background:#f5f6f8;color:#192335;max-width:1090px;margin:auto;padding:36px 20px;font-variant-numeric:tabular-nums}
header{padding:10px 8px}h1,h2,h3,p{margin:0 0 12px}h1{font-size:clamp(24px,4vw,39px);letter-spacing:-.04em}h2{font-size:22px}h3{font-size:16px;margin-top:22px}
section{background:white;border:1px solid #dce1e9;border-radius:16px;padding:24px;margin:16px 0}p,small{color:#526078}small{font-size:13px;font-weight:400}
.row{display:grid;grid-template-columns:119px 1fr 98px 186px;align-items:center;gap:12px;padding:4px 0}i,b{display:block;height:12px;border-radius:4px}i{background:#f1f3f7}
.S{background:#586880}.A{background:#087a69}.B{background:#6255aa}strong,.row small{text-align:right}details{margin-top:22px}summary{cursor:pointer;color:#075d91;font-weight:500}
.wide{overflow:auto}table{width:100%;border-collapse:collapse;font-size:14px;white-space:nowrap}th,td{text-align:right;padding:8px;border-bottom:1px solid #e1e6eb}th:first-child,td:first-child{text-align:left}
.views{display:grid;grid-template-columns:repeat(3,1fr);gap:12px}img{width:100%;display:block}figure{margin:0}figcaption{padding:6px 0}
@media(max-width:680px){body{padding:14px 10px}section{padding:14px}.row{grid-template-columns:104px 1fr 85px;gap:6px;font-size:14px}.row small{grid-column:2/4}.views{grid-template-columns:1fr}}
</style><header><small>STARCAT　/　2.0.0　/　PERF-02　·　M2 Ultra　·　60 Hz</small>
<h1>仓库列表渲染实测数据</h1>
<p>S 使用现有 SwiftUI 卡片与列表组件，A 用 NSTableView 托管相同卡片，B 用同一表格和 AppKit 自绘卡片。仅比较独立窗口。每项粗体数字为 5 次有效运行的中位数，右侧为最小和最大值，均为越低越好。</p>
<p>窗口 440 × 736 pt，2×，Swift 6.4.2 优化构建。三组采用同一组 2,142 个公开星标的描述长度，标题、正文、数值与内存头像均由本地生成。卡顿为 Instruments 对目标进程标记的卡顿时间除以回放时长。每步等待下一次显示回调，耗时受刷新率限制。</p></header>"""
    basic = [("duration_ms", "回放耗时", "ms"), ("cpu_s", "进程 CPU 时间", "s")]
    metrics = [("ms_per_s", "卡顿时间", "ms/s"), ("worst_ms", "最长卡顿", "ms")] + basic
    layout += section("01　快滚 · 固定距离", "预装 2,000 行。每次 240 pt，向下 190 步，再回滚 40 步。回放驱动不读取行位置，检查每步偏移与遮挡。就绪时间从建窗到列表出现可见行，包含首次布局，不代表正式客户端启动时间。", full, metrics + [("p95_ms", "显示回调间隔 P95", "ms"), ("ready_ms", "预装列表就绪", "ms"), ("max_rss_mib", "进程峰值 RSS", "MiB")])
    layout += section("02　连续滚动", "预装 2,000 行。每步 40 pt，向下 135 步再回滚 45 步。三组净位移均为 3,600 pt。", [row for row in traces if row["phase"] == "steady"], metrics)
    layout += section("03　跨屏定位压力", "每次定位 10 行，走到第 1,900 行附近，再回到第 1,500 行附近。含表格查询行位置的开销，不能换算成触控板滚动速度。峰值内存是整轮进程的最高驻留量。", [row for row in traces if row["phase"] == "fixed"], metrics + [("max_rss_mib", "进程峰值 RSS", "MiB"), ("selection_p95_ms", "选择至下一显示回调 P95", "ms")])
    for size, records in large.items():
        layout += section(f"预装 {size:,} 行 · 深页", "未连接 Instruments。接近列表末端后，逐行前进 190 步再回退 40 步。排除结束时窗口不可见的运行。预装规模代表极限压力，日常启动只加载首批。", [row for row in records if row["phase"] == "fixed"], basic + [("max_rss_mib", "进程峰值 RSS", "MiB")])
    layout += "<section><h2>自动翻页 · 仅作诊断</h2><p>从 48 行开始，每次设置 240 pt 位移。记录了不同加载量和位置校正，不能用它推算框架提速。表中为每轮最后的加载行数。</p><div class='wide'><table>"
    for key in renderers:
        samples = [row for row in paged if row["variant"] == key]
        layout += f"<tr><th>{key}</th>" + "".join(f"<td>{row['run']}　{row['loaded']} 行</td>" for row in samples) + "</tr>"
    layout += "</table></div></section><section><h2>对照截图 · 点选第三行</h2><p>检查选中行左侧色条、顶部留白、斑马纹与描述截断。两种候选均未通过完整视觉验收。</p><div class='views'>"
    layout += "".join(image(key) for key in renderers)
    layout += """</div></section><section><h2>结果适用范围</h2>
<p>实验未加载登录、网络、数据库、真实头像解码与 README。S 在启动阶段报告过 NSTableView 重入警告，不能据此推断正式应用有同样的问题。选择反馈的时间只表示显示回调，不能代替肉眼看到最终内容的时间。</p>
<p>有效和剔除的测量记录可在同一目录的 <a href="measurements.csv">measurements.csv</a> 中查看。以 mode、size、phase 和 run 区分轮次。valid 为 0 表示偏移超限或窗口可见性不符。没有接入 Instruments 的组别留空卡顿列。预跑和超时未产出有效数据的尝试不计入。</p></section></html>"""
    (root / "measurements.html").write_text(layout, encoding="utf-8")


if __name__ == "__main__":
    generate()
