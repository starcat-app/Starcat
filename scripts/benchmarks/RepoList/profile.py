"""定位 PERF-02 的主线程采样。统计包含特定调用的样本数，各项可能重叠。"""
from collections import Counter
import sys
from pathlib import Path
from xml.etree import ElementTree

from analyze import ranges


def summarize(prefix):
    """按 signpost 归属到两个滚动区间，保留回放驱动本身的采样，避免误归因。"""
    intervals = ranges(Path(str(prefix) + ".os-signpost.xml"))
    stacks = {}
    threads = {}
    frames = {}
    instants = {}
    counts = {name: Counter() for name in intervals}
    background = {name: Counter() for name in intervals}
    symbols = {
        "直接读取行位置": ("rectOfRow:", "rowsInRect:"),
        "SwiftUI 行差异": ("recursivelyDiffRows", "diffRows(of:"),
        "SwiftUI 卡片": ("UnifiedRepoRow", "RepoRowSurface", "RepoCardRowViewportModifier"),
        "SwiftUI 排版": ("sizeThatFits", "measure(in:", "placeSubviews", "layoutSubviews"),
        "表格创建视图": ("viewForTableColumn", "viewFor:row:", "_makeViewFor", "_createPreparedCell"),
        "视口回调": ("RepoCardViewport.", "RepoCardViewportProbe"),
        "实验原生行绘制": ("CandidateCell.draw",),
        "AppKit 绘制": ("drawRect:", "drawLayer:inContext:"),
    }
    for _, element in ElementTree.iterparse(str(prefix) + ".profile.xml", events=("end",)):
        ident = element.get("id")
        if element.tag == "sample-time" and ident:
            instants[ident] = int(element.text)
        if element.tag == "frame" and ident:
            frames[ident] = element.get("name", "")
        if element.tag == "thread" and ident:
            threads[ident] = element.get("fmt", "").startswith("Main Thread")
        if element.tag == "tagged-backtrace" and ident:
            names = [frames[frame.get("id") or frame.get("ref")] for frame in element if frame.tag == "frame"]
            chain = "\n".join(names)
            tags = [label for label, fragments in symbols.items() if any(word in chain for word in fragments)]
            stacks[ident] = tags, names[:10]
        if element.tag != "row":
            continue
        thread = element.find("thread")
        stack = element.find("tagged-backtrace")
        if stack is not None and thread is not None:
            sample = element.find("sample-time")
            instant = instants[sample.get("id") or sample.get("ref")]
            for label, period in intervals.items():
                if period["Begin"] <= instant < period["End"]:
                    tags, names = stacks[stack.get("id") or stack.get("ref")]
                    if threads.get(thread.get("id") or thread.get("ref")):
                        counts[label]["总计"] += 1
                        counts[label].update(tags)
                    else:
                        background[label]["总计"] += 1
                        background[label].update(set(names))
        element.clear()
    for label, count in counts.items():
        print(prefix.name, label, dict(count.most_common()))
        print("其他线程", background[label].most_common(5))


for filename in sys.argv[1:]:
    summarize(Path(filename))
