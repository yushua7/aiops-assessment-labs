# Task 3 notes
1. The supervised model sees labelled incidents, IsolationForest does not. In production you need labelled incident history from post-mortems.
2. For paging, recall catches incidents early but precision limits alert fatigue. Lowering the threshold raises recall at the cost of precision.
3. Z-score and raw cpu/mem/latency features dominate because the injected anomalies shift those metrics away from each host's recent history.
# Task 7 notes
1. Without labels, take "normal" data from periods with no incident tickets and filter obvious outliers before training.
2. A slowly rising reconstruction error indicates concept drift. Monitor it, then retrain on recent data on a schedule or when drift thresholds trip.
