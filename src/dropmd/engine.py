"""供 macOS Swift 界面调用的命令行引擎。

协议：标准输出只输出 JSON（每行一个对象），日志等其他输出一律重定向到标准错误。

  dropmd-engine --engine status [--formula] [--xiaomi]
      → {"pandoc", "ocr_engines", "default_ocr", "models_dir",
         "missing": [{"key","title","source","size_mb","repo_id","revision","folder","marker"}]}
      macOS 界面用这些信息通过系统网络（URLSession）自行下载模型。

  dropmd-engine --engine convert   （从标准输入读取一个 JSON 对象）
      输入：{"jobs":[{"src","dst"}], "options":{"mode","word_engine","ocr_engine","vision_lang","formulas"}}
      → {"event":"start","index"} / {"event":"page","index","i","n"} / {"event":"result","index","ok","info"} ... {"event":"finished"}

取消：向引擎进程组发送 SIGTERM，由当前任务清理自己的暂存区。
"""

from __future__ import annotations

import contextlib
import json
import os
import signal
import sys
import traceback
from pathlib import Path


class _Out:
    def __init__(self):
        # 保存真正的标准输出，然后把文件描述符 1 指向标准错误，
        # 这样任何库（包括原生代码）的打印都不会混入 JSON。
        self._f = os.fdopen(os.dup(1), "w", encoding="utf-8", buffering=1)
        sys.stdout.flush()
        os.dup2(2, 1)
        sys.stdout = sys.stderr

    def send(self, obj: dict) -> None:
        self._f.write(json.dumps(obj, ensure_ascii=False) + "\n")
        self._f.flush()


def _status(out: _Out, args: list[str]) -> int:
    from . import hq, models
    from .model_manifest import FILES
    from .paths import models_dir, pandoc_path

    keys = models.required_components("--formula" in args, "--xiaomi" in args)
    out.send({
        "pandoc": bool(pandoc_path()),
        "ocr_engines": hq.available_ocr_engines(),
        "default_ocr": hq.default_ocr_engine(),
        "models_dir": str(models_dir()),
        "missing": [
            {"key": c.key, "title": c.title, "source": c.source, "size_mb": c.size_mb,
             "repo_id": c.repo_id, "revision": c.revision or "main",
             "folder": c.repo_id.replace("/", "--"), "marker": c.marker,
             "files": FILES.get(c.key, [])}
            for c in models.missing_components(keys)
        ],
    })
    return 0


def _convert(out: _Out) -> int:
    from .converters import Options, convert
    from .errors import ConversionError, describe

    req = json.loads(sys.stdin.read() or "{}")
    o = req.get("options", {})
    options = Options(
        mode=o.get("mode", "fast"),
        word_engine=o.get("word_engine", "markitdown"),
        ocr_engine=o.get("ocr_engine", ""),
        vision_lang=o.get("vision_lang", "zh-Hans"),
        formulas=bool(o.get("formulas", False)),
        inline_images=bool(o.get("inline_images", False)),
    )
    for i, job in enumerate(req.get("jobs", [])):
        out.send({"event": "start", "index": i})
        options.on_page = lambda page, pages, i=i: out.send({"event": "page", "index": i, "i": page, "n": pages})
        try:
            info = convert(Path(job["src"]), Path(job["dst"]), options)
            out.send({"event": "result", "index": i, "ok": True, "info": info})
        except Exception as exc:  # noqa: BLE001 — 任何错误都以中文反馈
            if not isinstance(exc, ConversionError):
                with contextlib.suppress(OSError):   # 磁盘满时写日志也会失败，不能因此不报结果
                    traceback.print_exc(file=sys.stderr)   # 意外错误：出错位置写进日志，界面只显示简短说明
            out.send({"event": "result", "index": i, "ok": False, "info": describe(exc)})
    out.send({"event": "finished"})
    return 0


def _stop(signum, _frame) -> None:
    # Python 的 finally 负责暂存清理；重复点击不应打断清理。
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise SystemExit(128 + signum)


def run(args: list[str]) -> int:
    import datetime

    # 自成一个进程组：界面点“停止”时结束整组，正在跑的 Pandoc 跟着结束（Engine.swift 的 terminate）。
    with contextlib.suppress(OSError):   # 已是会话首进程等情况下建不了组：不影响转换，只是停止时 Pandoc 不跟着停
        os.setpgid(0, 0)
    out = _Out()
    cmd = args[0] if args else ""
    with contextlib.suppress(OSError):   # 磁盘满时写日志失败不应中断引擎启动
        print(f"===== {datetime.datetime.now():%Y-%m-%d %H:%M:%S} dropmd-engine {' '.join(args)}", file=sys.stderr, flush=True)
    if cmd == "status":
        return _status(out, args[1:])
    if cmd == "convert":
        signal.signal(signal.SIGTERM, _stop)
        return _convert(out)
    out.send({"error": f"未知命令：{cmd}"})
    return 2
