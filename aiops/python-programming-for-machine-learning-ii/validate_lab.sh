#!/usr/bin/env bash
cd ~/aiops-lab/metricsad-project || exit 1
source .venv/bin/activate
cut -d, -f1-6 data/new_week.csv > /tmp/broken.csv
pass=0; fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

check "T0 venv python 3.12"        'python -c "import sys; assert sys.version_info[:2]==(3,12)"'
check "T0 torch CPU build"         'python -c "import torch; assert not torch.cuda.is_available()"'
check "T1 package installed"       'pip show metricsad'
check "T1 dataset 24192 rows"      'test $(wc -l < data/metrics.csv) -eq 24193'
check "T2 27 features"             'test $(python -c "import sys; from metricsad.data import load_csv as L; from metricsad.features import RollingFeatures as R; print(R().fit_transform(L(sys.argv[1]).head(2000)).shape[1])" data/metrics.csv) -eq 27'
check "T3 baseline report"         'test -s reports/baseline.json'
check "T4 tuned model + metadata"  'test -s models/model.joblib && test -s models/model_meta.json'
check "T4 plots exist"             'test -s reports/pr_curve.png && test -s reports/timeline_web-01.png'
check "T5 CLI scores new week"     'metricsad-score --input data/new_week.csv --output /tmp/v.csv'
check "T5 CLI rejects bad input"   '! metricsad-score --input /tmp/broken.csv --output /tmp/v2.csv'
check "T6 pytest all green"        'pytest -q'
check "T7 comparison + AE weights" 'test -s reports/comparison.json && test -s models/autoencoder.pt'
check "T8 HTML report with images" 'grep -q "<img" reports/report.html'
check "T8 wheel built"             'test -f dist/metricsad-0.1.0-py3-none-any.whl'
check "T8 git tag v0.1.0"          'git rev-parse v0.1.0'

echo "----"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
