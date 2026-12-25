#!/usr/bin/env python3
"""Aggregate today's DeepSeek token usage from local omp session logs.

DeepSeek's API publishes no usage endpoint; this mirrors the local ledger
behind `omp stats --json`, filtered to today (local time) and to the
deepseek provider. Output is one small JSON object on stdout.
"""

import json
import math
import os
import sys
import time
from datetime import date, datetime, time as dt_time, timedelta, timezone


# DeepSeek API pricing (https://api-docs.deepseek.com/zh-cn/quick_start/pricing):
# Beijing time, Monday through Friday excluding Chinese statutory holidays:
# 09:00-12:00 and 14:00-18:00 are peak (standard price); all other times are
# off-peak (half price). The holiday ranges below follow the State Council
# notices for 2026 and 2027; add each new year's notice when it is published.
BEIJING_TZ = timezone(timedelta(hours=8), "北京时间")
PEAK_WINDOWS = ((9 * 60, 12 * 60), (14 * 60, 18 * 60))
WEEKDAY_NAMES = ("周一", "周二", "周三", "周四", "周五", "周六", "周日")
HOLIDAY_RANGES = (
    (date(2026, 1, 1), date(2026, 1, 3), "元旦"),
    (date(2026, 2, 15), date(2026, 2, 23), "春节"),
    (date(2026, 4, 4), date(2026, 4, 6), "清明节"),
    (date(2026, 5, 1), date(2026, 5, 5), "劳动节"),
    (date(2026, 6, 19), date(2026, 6, 21), "端午节"),
    (date(2026, 9, 25), date(2026, 9, 27), "中秋节"),
    (date(2026, 10, 1), date(2026, 10, 7), "国庆节"),
    (date(2027, 1, 1), date(2027, 1, 3), "元旦"),
    (date(2027, 2, 5), date(2027, 2, 13), "春节"),
    (date(2027, 4, 3), date(2027, 4, 5), "清明节"),
    (date(2027, 5, 1), date(2027, 5, 5), "劳动节"),
    (date(2027, 6, 9), date(2027, 6, 9), "端午节"),
    (date(2027, 9, 15), date(2027, 9, 15), "中秋节"),
    (date(2027, 10, 1), date(2027, 10, 7), "国庆节"),
)


def holiday_name(day):
    for start, end, name in HOLIDAY_RANGES:
        if start <= day <= end:
            return name
    return None


def is_peak_day(day):
    return day.weekday() < 5 and holiday_name(day) is None


def next_peak_day(after_day):
    day = after_day
    for _ in range(366):
        if is_peak_day(day):
            return day
        day += timedelta(days=1)
    return after_day


def pricing_status(now=None):
    """Return the current DeepSeek billing period and the next transition."""
    if now is None:
        now = datetime.now(timezone.utc)
    elif now.tzinfo is None:
        now = now.replace(tzinfo=timezone.utc)
    beijing = now.astimezone(BEIJING_TZ)
    day = beijing.date()
    minute = beijing.hour * 60 + beijing.minute
    holiday = holiday_name(day)

    peak_window = None
    if is_peak_day(day):
        for start, end in PEAK_WINDOWS:
            if start <= minute < end:
                peak_window = (start, end)
                break

    if peak_window is not None:
        period = "peak"
        short = "高峰"
        official = "高峰时段"
        tier = "高峰价"
        discount = "标准价"
        reason = "工作日"
        end = peak_window[1]
        next_dt = datetime.combine(day, dt_time(end // 60, end % 60), tzinfo=BEIJING_TZ)
        next_period = "offpeak"
        next_short = "低谷"
    else:
        period = "offpeak"
        short = "低谷"
        official = "空闲时段"
        tier = "低谷价"
        discount = "5 折"
        reason = holiday or ("周末" if day.weekday() >= 5 else "工作日")
        if is_peak_day(day) and minute < 9 * 60:
            next_day = day
            next_hour = 9
        elif is_peak_day(day) and minute < 14 * 60:
            next_day = day
            next_hour = 14
        else:
            next_day = next_peak_day(day + timedelta(days=1))
            next_hour = 9
        next_dt = datetime.combine(next_day, dt_time(next_hour, 0), tzinfo=BEIJING_TZ)
        next_period = "peak"
        next_short = "高峰"

    days_diff = (next_dt.date() - day).days
    if days_diff == 0:
        next_at = "今天 " + next_dt.strftime("%H:%M")
    elif days_diff == 1:
        next_at = "明天 " + next_dt.strftime("%H:%M")
    else:
        next_at = next_dt.strftime("%m-%d") + " " + WEEKDAY_NAMES[next_dt.weekday()] + " " + next_dt.strftime("%H:%M")
    minutes = max(0, math.ceil((next_dt - beijing).total_seconds() / 60))

    status = {
        "period": period,
        "short": short,
        "official": official,
        "tier": tier,
        "discount": discount,
        "reason": reason,
        "weekday": WEEKDAY_NAMES[day.weekday()],
        "beijingTime": beijing.strftime("%Y-%m-%d %H:%M"),
        "beijingClock": beijing.strftime("%H:%M"),
        "nextPeriod": next_period,
        "nextShort": next_short,
        "nextAt": next_at,
        "nextInMinutes": minutes,
    }
    if holiday is not None:
        status["holiday"] = holiday
    return status


def parse_ts(value):
    if isinstance(value, (int, float)):
        return datetime.fromtimestamp(value / 1000.0, tz=timezone.utc)
    if isinstance(value, str):
        text = value.strip()
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        try:
            dt = datetime.fromisoformat(text)
        except ValueError:
            return None
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    return None


def sessions_root():
    override = os.environ.get("OMP_SESSION_DIR")
    if override:
        return override
    home = os.environ.get("HOME") or os.environ.get("USERPROFILE") or os.path.expanduser("~")
    return os.path.join(home, ".omp", "agent", "sessions")


def main():
    now_local = datetime.now().astimezone()
    day_start_local = now_local.replace(hour=0, minute=0, second=0, microsecond=0)
    day_end_local = day_start_local + timedelta(days=1)
    day_start = day_start_local.astimezone(timezone.utc)
    day_end = day_end_local.astimezone(timezone.utc)
    min_mtime = day_start.timestamp()

    requests = 0
    tokens = {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0}
    cost = 0.0

    root = sessions_root()
    files = []
    if os.path.isdir(root):
        for dirpath, _dirnames, filenames in os.walk(root):
            for name in filenames:
                if not name.endswith(".jsonl"):
                    continue
                path = os.path.join(dirpath, name)
                try:
                    if os.path.getmtime(path) < min_mtime:
                        continue
                except OSError:
                    continue
                files.append(path)

    for path in files:
        try:
            handle = open(path, "r", encoding="utf-8", errors="replace")
        except OSError:
            continue
        with handle:
            for line in handle:
                if '"usage"' not in line:
                    continue
                try:
                    record = json.loads(line)
                except ValueError:
                    continue
                kind = record.get("type")
                if kind == "message":
                    message = record.get("message") or {}
                    usage = message.get("usage")
                    provider = message.get("provider")
                    model = message.get("model")
                elif kind == "model_usage":
                    usage = record.get("usage")
                    provider = record.get("provider")
                    model = record.get("model")
                else:
                    continue
                if not isinstance(usage, dict):
                    continue
                if provider is not None:
                    if provider != "deepseek":
                        continue
                elif not (isinstance(model, str) and model.startswith("deepseek")):
                    continue
                when = parse_ts(record.get("timestamp"))
                if when is None or when < day_start or when >= day_end:
                    continue

                requests += 1
                for key in tokens:
                    value = usage.get(key)
                    if isinstance(value, (int, float)):
                        tokens[key] += value
                usage_cost = usage.get("cost")
                if isinstance(usage_cost, dict):
                    total = usage_cost.get("total")
                    if isinstance(total, (int, float)):
                        cost += total

    result = {
        "day": day_start_local.strftime("%Y-%m-%d"),
        "requests": requests,
        "input": tokens["input"],
        "output": tokens["output"],
        "cacheRead": tokens["cacheRead"],
        "cacheWrite": tokens["cacheWrite"],
        "cost": round(cost, 6),
        "generatedAt": int(time.time()),
        "pricing": pricing_status(),
    }
    sys.stdout.buffer.write(
        json.dumps(result, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    )
    sys.stdout.buffer.write(b"\n")


if __name__ == "__main__":
    main()
