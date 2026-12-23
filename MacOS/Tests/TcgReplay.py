#!/usr/bin/env python3
"""按人工标注回放七圣截图。默认只读本地文件，--fetch 单独使用时只在临时目录保存图片。"""

import argparse
import hashlib
import json
import subprocess
import sys
import tempfile
import urllib.request
from collections import Counter
from http.client import HTTPException
from pathlib import Path


def check_file(folder, frame, fetch):
    """仅请求清单中缺失的公开图片。内容变化时拒绝使用，不覆盖已有素材。"""
    path = folder / frame["file"]
    if not path.exists() and fetch:
        with urllib.request.urlopen(frame["url"], timeout=20) as response:
            data = response.read(16 * 1024 * 1024)
        if hashlib.sha256(data).hexdigest() != frame["sha256"]:
            raise ValueError("下载文件的 SHA-256 与清单不符")
        with path.open("xb") as stream:
            stream.write(data)
    if hashlib.sha256(path.read_bytes()).hexdigest() != frame["sha256"]:
        raise ValueError("本地文件的 SHA-256 与清单不符")
    return str(path)


def observations(result):
    """只解码识别结果，不用预测值补出缺失的卡或骰子。"""
    cards = result["cards"]
    active = [card["index"] for card in cards if card["active"]]
    return {
        "phase": result["phase"],
        "opening": result["opening"],
        "dice": [die["element"] for die in result["dice"]],
        "activeIndex": active[0] if len(active) == 1 else (active or None),
        "defeated": [card["index"] for card in cards if card["defeated"]],
        "reroll": result["reroll"],
        "rollMarkers": result.get("rollMarkers"),
    }


def replay(folder, resources, fetch, limit_to_720p):
    """批量运行独立视觉进程，按清单顺序逐行比较，任何缺图或不符都返回非零。"""
    manifest = json.loads(Path(__file__).with_suffix(".json").read_text(encoding="utf-8"))
    frames = manifest["frames"]
    if not frames or len({frame["sha256"] for frame in frames}) != len(frames):
        raise ValueError("清单为空或存在重复图片")
    assets = resources / "Tcg"
    worker = resources / "Recognition" / "BetterFI.Mac.Recognition"
    scripts = list((assets / "Strategies").glob(manifest["strategy"]))
    if len(scripts) != 1 or not worker.is_file():
        raise ValueError("未找到识别子进程或唯一的 8 号策略，请检查 --resources 参数")

    # 缺少单个样本时继续验证其余图片，报告中单独计数。
    available = []
    paths = []
    for frame in frames:
        try:
            paths.append(check_file(folder, frame, fetch))
            available.append(frame)
        except (OSError, ValueError, HTTPException) as error:
            print(f'{frame["file"]} 未测，{error}', file=sys.stderr)
    if not available:
        return 1

    mode = "--tcg-replay-720p" if limit_to_720p else "--tcg-offline"
    command = [str(worker), mode, str(assets), str(scripts[0]), *paths]
    run = subprocess.run(command, stdout=subprocess.PIPE, check=True, timeout=180)
    lines = run.stdout.splitlines()
    if len(lines) != len(available):
        raise ValueError(f"送入 {len(available)} 帧，仅返回 {len(lines)} 行结果")

    passed = 0
    totals = Counter()
    failures = Counter()
    for frame, line in zip(available, lines):
        result = json.loads(line)
        actual = observations(result)
        expected = frame["expected"]
        # 只断言清单中标注的字段。应能判定角色时，空卡框不能当作无人阵亡。
        totals.update(expected.keys())
        errors = {key: f"{key} 预期 {value}，得到 {actual[key]}"
                  for key, value in expected.items() if actual[key] != value}
        if "defeated" in expected and [card["index"] for card in result["cards"]] != [1, 2, 3]:
            errors["defeated"] = f'未能完整定位我方三张角色卡，预期阵亡 {expected["defeated"]}'
        if errors:
            failures.update(errors.keys())
            print(frame["file"], "，".join(errors.values()))
        else:
            passed += 1
    print("，".join(f"{key} {total - failures[key]}/{total}" for key, total in totals.items()))
    print(f"共 {len(frames)} 帧，通过 {passed}，不符 {len(available) - passed}，未测 {len(frames) - len(available)}")
    return int(passed != len(frames))


def main():
    """指定目录可重复离线回放。只在显式传入 --fetch 时联网。"""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, nargs="?", help="本地图片目录，文件名与清单一致")
    parser.add_argument("--resources", type=Path,
                        default=Path(__file__).resolve().parents[1] / "bin/Build.noindex/BetterFI.app/Contents/Resources",
                        help="BetterFI.app/Contents/Resources 目录")
    parser.add_argument("--fetch", action="store_true", help="允许从清单中的公开来源下载缺失素材")
    parser.add_argument("--limit-to-720p", action="store_true", help="以最高 720p 等比缩小后复测相同标注")
    args = parser.parse_args()
    if args.folder is None:
        if not args.fetch:
            parser.error("请指定本地图片目录，或使用 --fetch 临时获取样本")
        with tempfile.TemporaryDirectory(prefix="tcg-replay-") as folder:
            return replay(Path(folder), args.resources, True, args.limit_to_720p)
    if args.fetch:
        args.folder.mkdir(parents=True, exist_ok=True)
    return replay(args.folder, args.resources, args.fetch, args.limit_to_720p)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(f"七圣回放失败，{error}")
