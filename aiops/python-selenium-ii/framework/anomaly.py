"""Rolling z-score anomaly detection."""
import statistics


def zscore_anomalies(values, window=10, threshold=3.0):
    """Return a list of booleans, one per value.

    For each point after the first `window` points, compare it with the mean and
    standard deviation of the previous `window` values. std == 0 means
    'flag only if x != mean'.
    """
    flags = [False] * len(values)
    for i in range(window, len(values)):
        prev = values[i - window:i]
        mean = statistics.fmean(prev)
        std = statistics.pstdev(prev)
        x = values[i]
        if std == 0:
            flags[i] = x != mean
        else:
            flags[i] = abs(x - mean) / std > threshold
    return flags
