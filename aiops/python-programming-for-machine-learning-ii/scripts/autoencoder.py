"""Train a small reconstruction autoencoder on normal training rows."""
import json

import numpy as np
import pandas as pd
import torch
from sklearn.preprocessing import StandardScaler
from torch import nn
from torch.utils.data import DataLoader, TensorDataset

from metricsad.data import load_csv, time_split
from metricsad.features import RollingFeatures
from metricsad.model import (best_f1_threshold, build_iforest_pipeline, evaluate,
                             iforest_scores, split_xy)

torch.manual_seed(42)
np.random.seed(42)
torch.set_num_threads(2)

df = load_csv("data/metrics.csv")
train, val, test = time_split(df)

feat = RollingFeatures(window=12).fit(train)
F_tr = feat.transform(train).to_numpy()
F_val = feat.transform(val).to_numpy()
F_te = feat.transform(test).to_numpy()
normal = train["label"].to_numpy() == 0           # semi-supervised: normals only

scaler = StandardScaler().fit(F_tr[normal])
Z_tr = scaler.transform(F_tr[normal]).astype(np.float32)
Z_val = scaler.transform(F_val).astype(np.float32)
Z_te = scaler.transform(F_te).astype(np.float32)


class AutoEncoder(nn.Module):
    def __init__(self, d):
        super().__init__()
        self.encoder = nn.Sequential(nn.Linear(d, 16), nn.ReLU(), nn.Linear(16, 6), nn.ReLU())
        self.decoder = nn.Sequential(nn.Linear(6, 16), nn.ReLU(), nn.Linear(16, d))

    def forward(self, x):
        return self.decoder(self.encoder(x))


model = AutoEncoder(Z_tr.shape[1])
opt = torch.optim.Adam(model.parameters(), lr=1e-3)
loss_fn = nn.MSELoss()
loader = DataLoader(TensorDataset(torch.from_numpy(Z_tr)), batch_size=256, shuffle=True)

for epoch in range(1, 21):
    model.train()
    total = 0.0
    for (xb,) in loader:
        opt.zero_grad()
        loss = loss_fn(model(xb), xb)
        loss.backward()
        opt.step()
        total += loss.item() * len(xb)
    if epoch % 5 == 0:
        print(f"epoch {epoch:2d}  train MSE {total / len(Z_tr):.4f}")


def recon_error(Z):
    model.eval()
    with torch.no_grad():
        x = torch.from_numpy(Z)
        return ((model(x) - x) ** 2).mean(dim=1).numpy()


y_val, y_te = val["label"].to_numpy(), test["label"].to_numpy()
thr, _ = best_f1_threshold(y_val, recon_error(Z_val))
results = {"autoencoder": evaluate(y_te, recon_error(Z_te), thr)}

X_tr, _ = split_xy(train)
X_val, _ = split_xy(val)
X_te, _ = split_xy(test)
iso = build_iforest_pipeline().fit(X_tr)
s_val, _ = iforest_scores(iso, X_val)
iso_thr, _ = best_f1_threshold(y_val, s_val)
s_te, _ = iforest_scores(iso, X_te)
results["isolation_forest"] = evaluate(y_te, s_te, iso_thr)

results["random_forest_tuned"] = json.load(open("reports/metrics.json"))["test"]

torch.save(model.state_dict(), "models/autoencoder.pt")
with open("reports/comparison.json", "w") as f:
    json.dump(results, f, indent=2)

print("\nTest period comparison (thresholds chosen on validation):")
print(pd.DataFrame(results).T[["precision", "recall", "f1", "roc_auc",
                               "average_precision"]].round(3).to_string())
