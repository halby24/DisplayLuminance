#!/usr/bin/env python3
"""時刻に基づいてモニター輝度を自動調整（TOML設定ファイル使用）"""

from __future__ import annotations

import subprocess
import sys
from datetime import datetime
from pathlib import Path
from typing import Any

if sys.version_info >= (3, 11):
    import tomllib
else:
    import tomli as tomllib


def load_config(config_path: Path) -> dict[str, Any]:
    """TOML設定ファイルを読み込む"""
    with open(config_path, "rb") as f:
        return tomllib.load(f)


def time_to_minutes(time_str: str) -> int:
    """時刻文字列(HH:MM)を分数に変換"""
    hours, minutes = map(int, time_str.split(":"))
    return hours * 60 + minutes


def get_interpolated_brightness(current_minutes: int, schedule: list[dict[str, Any]]) -> int | None:
    """現在時刻に応じた輝度を線形補間で計算"""
    if not schedule:
        return None
    if len(schedule) == 1:
        return schedule[0]["brightness"]

    # 時刻順にソート
    sorted_schedule = sorted(schedule, key=lambda x: time_to_minutes(x["time"]))

    for i, current in enumerate(sorted_schedule):
        next_entry = sorted_schedule[(i + 1) % len(sorted_schedule)]

        current_min = time_to_minutes(current["time"])
        next_min = time_to_minutes(next_entry["time"])

        # 日をまたぐ場合
        if next_min <= current_min:
            next_min += 1440  # 24時間 = 1440分

        check_time = current_minutes
        # 最後のエントリで、現在時刻が開始時刻より前の場合
        if i == len(sorted_schedule) - 1 and current_minutes < current_min:
            check_time += 1440

        if current_min <= check_time < next_min:
            # 線形補間
            ratio = (check_time - current_min) / (next_min - current_min)
            brightness = current["brightness"] + (next_entry["brightness"] - current["brightness"]) * ratio
            return round(brightness)

    # フォールバック
    return sorted_schedule[0]["brightness"]


def set_brightness(ddc_path: str, display: int | None, brightness: int) -> bool:
    """ddc.exeで輝度を設定"""
    try:
        if display is None:
            cmd = [ddc_path, "setall", str(brightness)]
        else:
            cmd = [ddc_path, "set", str(display), str(brightness)]
        result = subprocess.run(cmd, capture_output=True, text=True)
        return result.returncode == 0
    except Exception as e:
        print(f"Error: {e}", file=sys.stderr)
        return False


def main():
    # 設定ファイルパス（スクリプトと同じディレクトリ）
    script_dir = Path(__file__).parent
    config_path = script_dir / "config.toml"

    if len(sys.argv) > 1:
        config_path = Path(sys.argv[1])

    if not config_path.exists():
        print(f"Config file not found: {config_path}", file=sys.stderr)
        sys.exit(1)

    config = load_config(config_path)

    # ddc.exeパス確認
    ddc_path = config.get("ddc_path", "")
    if not Path(ddc_path).exists():
        print(f"ddc.exe not found: {ddc_path}", file=sys.stderr)
        sys.exit(1)

    # 現在時刻
    now = datetime.now()
    current_minutes = now.hour * 60 + now.minute

    # 輝度計算
    schedule = config.get("schedule", [])
    target_brightness = get_interpolated_brightness(current_minutes, schedule)

    if target_brightness is None:
        print("Warning: No schedule found", file=sys.stderr)
        sys.exit(0)

    # 有効なモニターのみ
    monitors = config.get("monitors", [])
    enabled_monitors = [m for m in monitors if m.get("enabled", False)]

    print(f"[{now.strftime('%Y-%m-%d %H:%M:%S')}] Setting brightness to {target_brightness}%")

    has_error = False

    if not enabled_monitors:
        # モニター指定がない場合は全モニター
        if not set_brightness(ddc_path, None, target_brightness):
            has_error = True
    else:
        for monitor in enabled_monitors:
            if not set_brightness(ddc_path, monitor["display"], target_brightness):
                print(f"Warning: Failed to set brightness for monitor {monitor['display']} ({monitor.get('name', 'unknown')})", file=sys.stderr)
                has_error = True

    if has_error:
        print("Warning: Some monitors may not support DDC-CI", file=sys.stderr)

    print("Done")


if __name__ == "__main__":
    main()
