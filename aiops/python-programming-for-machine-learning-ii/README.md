# Python Programming for Machine Learning II: Building, Tuning and Packaging an Anomaly-Detection Pipeline

Hands-on lab from the AIOps Additional Assessment Labs at Al Nafi.

## Scenario
The SRE group exports 5-minute server metrics (CPU, memory, disk I/O, network, latency) from a fleet of web servers. Incident reviews showed that CPU runaways, memory leaks and I/O stalls were visible in the metrics before customers complained. The job was to turn this into a reproducible, tested and packaged ML component: an installable Python package with leakage-free features, tuned models, a validated scoring CLI, a headless report and a tagged release.

## What I did
1. **Package and data:** a `src/` layout package (`metricsad`) with `pyproject.toml` and a seeded generator (24,192 rows, 6 hosts, 14 days, three labelled anomaly types).
2. **Features:** a custom scikit-learn transformer producing 27 per-host rolling features using only past values.
3. **Baselines:** IsolationForest (unsupervised) and RandomForest (supervised) on a chronological split.
4. **Tuning:** a randomized search with `TimeSeriesSplit`, a threshold chosen on validation only, and headless plots.
5. **Scoring CLI:** a command that validates its input, loads the persisted model and writes scores.
6. **Tests:** 13 pytest tests, including a look-ahead leakage test.
7. **Deep learning comparison:** a PyTorch (CPU) autoencoder trained on normal rows.
8. **Release:** a notebook executed headlessly into HTML, a built wheel installed into a clean environment, and a git tag.

## Results

### Data
| Item | Value |
|------|-------|
| Rows | 24,192 (6 hosts) |
| Anomaly rate | 0.0307 |
| Split (rows) | train 13,824 / validation 3,456 / test 6,912 |
| Positives | 398 / 156 / 189 |

Anomalous rows had clearly higher CPU, memory, disk I/O and latency (for example disk I/O 265 against 120 on average).

### Baselines (validation, days 9-10)
| Model | Precision | Recall | F1 | ROC-AUC | Avg. precision |
|-------|-----------|--------|----|---------|----------------|
| IsolationForest | 0.597 | 0.731 | 0.657 | 0.967 | 0.699 |
| RandomForest | 0.993 | 0.917 | 0.953 | 1.000 | 0.994 |

Latency, disk I/O, memory and CPU were the top RandomForest features.

### Tuned model
The best pipeline used a 24-point window, 300 trees, depth 8, min leaf 5 and balanced subsample weights (best CV average precision 0.978). The threshold chosen on validation was 0.485.

| Set | Precision | Recall | F1 | Avg. precision |
|-----|-----------|--------|----|----------------|
| Validation | 1.000 | 0.929 | 0.963 | 0.968 |
| Test | 1.000 | 0.937 | 0.967 | 0.994 |

The tuned threshold (0.485) gave the same test result as the default 0.5. The search took about 2 min 23 s.

### Scoring a new week
On an unseen week the CLI scored 12,096 rows and flagged 309 (true anomalies: 348). With labels present, precision was 1.000 and recall 0.888. Input missing the `latency` column was rejected with a clear message and exit code 2. Uninstalling the package made `joblib.load` fail with `ModuleNotFoundError`, which shows that a pickled model needs the code and pinned versions.

### Model comparison (test period, thresholds chosen on validation)
| Model | Precision | Recall | F1 | ROC-AUC | Avg. precision |
|-------|-----------|--------|----|---------|----------------|
| Autoencoder | 0.566 | 0.407 | 0.474 | 0.974 | 0.488 |
| IsolationForest | 0.495 | 0.582 | 0.535 | 0.953 | 0.539 |
| RandomForest (tuned) | 1.000 | 0.937 | 0.967 | 1.000 | 0.994 |

The supervised model won clearly. The autoencoder had the better ROC-AUC of the two unsupervised models, but a worse F1 and average precision than IsolationForest on this run, so I do not claim it beat IsolationForest overall. The autoencoder's training error was still falling at epoch 20 (0.617 to 0.409), so more epochs might help.

### Tests and release
- All **13 tests** passed. When I replaced the past-only rolling mean with a centred window, the leakage test failed, and restoring the file made it pass again.
- The wheel built and installed into a clean environment, and its scores were identical to the source install. The commits ended with the tag `v0.1.0`.

### Validation
The final validation passed all **15 checks** (the first run passed 14).

## Problems I ran into
**HTML report export failed (the one failing check).** `nbconvert` crashed with `AttributeError: 'MathBlockParser' object has no attribute 'parse_axt_heading'`, which came from a newer `mistune` release (3.4.0) that does not match `nbconvert` 7.16.4. I installed `mistune` 3.0.2, which let the export finish, and the report contained 2 images and the model comparison. I also tried 2.0.5 afterwards and the export worked there as well. After this the validation script passed 15 of 15. The fix is not recorded in `requirements.txt` yet, so a fresh install would hit the same error unless `mistune` is pinned.

**Environment notes.** `matplotlib 3.9.1` was reported as a yanked release on PyPI (the reason concerned Windows wheels), and it still installed and worked on Linux. The server had Python 3.12 as the lab expects.

## What I learned
- A `src/` layout with pinned dependencies turns notebook code into something another team can install.
- Time series need chronological splits and `TimeSeriesSplit`, and rolling features must use only past values. A perturbation test catches look-ahead leakage cheaply.
- With about 3% positives, use precision, recall, F1 and average precision, and pick the threshold on validation data only.
- A supervised model trained on labelled incidents greatly outperformed the unsupervised ones, so incident history is worth recording.
- A persisted model is a contract with the code and library versions, so record versions in metadata and validate input at the CLI boundary.
- A transitive dependency can break an otherwise working tool. Pin it (here `mistune`) so the report builds on a fresh install.

## Repo contents
- `src/metricsad/`: data, features, model and CLI modules
- `scripts/`: baseline, tuning, autoencoder and notebook scripts
- `tests/`: the pytest suite
- `notebooks/report.ipynb`, `reports/` (metrics JSON files and notes), `pyproject.toml`, `requirements.txt`, `validate_lab.sh`

Course-provided starter files are not included. Data, models, plots and the built wheel are not included.

## Tools
Python, pandas, NumPy, scikit-learn, PyTorch (CPU), matplotlib, pytest, nbconvert, build, git
