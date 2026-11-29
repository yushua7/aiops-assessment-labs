"""Synthetic server-metric generation, loading and time-based splitting."""
import argparse

import numpy as np
import pandas as pd

METRICS = ["cpu", "mem", "disk_io", "net", "latency"]
COLUMNS = ["timestamp", "host", *METRICS, "label"]


def generate(n_hosts=6, days=14, freq_min=5, anomaly_rate=0.03, seed=42,
             start="2024-01-01"):
    """Return a DataFrame of per-host metrics with labelled anomaly episodes."""
    rng = np.random.default_rng(seed)
    periods = days * 24 * 60 // freq_min
    ts = pd.date_range(start, periods=periods, freq=f"{freq_min}min")
    hour = ts.hour.to_numpy() + ts.minute.to_numpy() / 60.0
    daily = np.sin(2 * np.pi * (hour - 6) / 24)  # peak in the afternoon

    frames = []
    for h in range(n_hosts):
        cpu = rng.uniform(20, 40) + 15 * daily + rng.normal(0, 3, periods)
        mem = rng.uniform(40, 60) + 5 * daily + rng.normal(0, 1.5, periods)
        disk = rng.uniform(50, 150) + 20 * daily + rng.gamma(2.0, 5.0, periods)
        net = rng.uniform(100, 300) * (1 + 0.4 * daily) + rng.normal(0, 15, periods)
        extra_lat = np.zeros(periods)
        label = np.zeros(periods, dtype=int)

        n_events = max(1, int(periods * anomaly_rate / 15))
        for _ in range(n_events):
            length = int(rng.integers(6, 24))
            s = int(rng.integers(12, periods - length))
            e = s + length
            kind = rng.choice(["cpu", "mem", "io"])
            if kind == "cpu":
                cpu[s:e] += rng.uniform(35, 55)
            elif kind == "mem":
                mem[s:e] += np.linspace(8, 35, length)
            else:
                disk[s:e] *= rng.uniform(3, 5)
                extra_lat[s:e] += rng.uniform(30, 60)
            label[s:e] = 1

        cpu = np.clip(cpu, 0, 100)
        mem = np.clip(mem, 0, 100)
        latency = 20 + 0.3 * cpu + extra_lat + rng.normal(0, 2, periods)

        frames.append(pd.DataFrame({
            "timestamp": ts,
            "host": f"web-{h + 1:02d}",
            "cpu": cpu.round(2),
            "mem": mem.round(2),
            "disk_io": disk.round(2),
            "net": net.round(2),
            "latency": latency.round(2),
            "label": label,
        }))

    df = pd.concat(frames, ignore_index=True)
    return df.sort_values(["timestamp", "host"], kind="mergesort").reset_index(drop=True)


def load_csv(path):
    """Load a metrics CSV and parse timestamps."""
    return pd.read_csv(path, parse_dates=["timestamp"])


def time_split(df, train_days=8, val_days=2):
    """Split chronologically into train / validation / test (no shuffling)."""
    t0 = df["timestamp"].min()
    t1 = t0 + pd.Timedelta(days=train_days)
    t2 = t1 + pd.Timedelta(days=val_days)
    train = df[df["timestamp"] < t1]
    val = df[(df["timestamp"] >= t1) & (df["timestamp"] < t2)]
    test = df[df["timestamp"] >= t2]
    return train, val, test


def main(argv=None):
    p = argparse.ArgumentParser(description="Generate synthetic server metrics")
    p.add_argument("--out", required=True)
    p.add_argument("--hosts", type=int, default=6)
    p.add_argument("--days", type=int, default=14)
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--start", default="2024-01-01")
    a = p.parse_args(argv)
    df = generate(n_hosts=a.hosts, days=a.days, seed=a.seed, start=a.start)
    df.to_csv(a.out, index=False)
    print(f"wrote {len(df)} rows, {df['host'].nunique()} hosts, "
          f"anomaly rate {df['label'].mean():.4f} -> {a.out}")
    return 0
