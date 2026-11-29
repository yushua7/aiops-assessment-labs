"""Build notebooks/report.ipynb with nbformat (no Jupyter UI needed)."""
import nbformat as nbf

nb = nbf.v4.new_notebook()
nb["metadata"]["kernelspec"] = {"name": "metricsad", "display_name": "Python (metricsad)",
                                "language": "python"}
nb["cells"] = [
    nbf.v4.new_markdown_cell("# Server-metric anomaly detection report"),
    nbf.v4.new_code_cell("""import json
import pandas as pd
from IPython.display import Image, display
meta = json.load(open('../models/model_meta.json'))
print('threshold:', round(meta['threshold'], 3))
print('versions:', meta['versions'])"""),
    nbf.v4.new_code_cell("""comp = json.load(open('../reports/comparison.json'))
pd.DataFrame(comp).T[['precision','recall','f1','roc_auc','average_precision']].round(3)"""),
    nbf.v4.new_code_cell("display(Image(filename='../reports/pr_curve.png'))"),
    nbf.v4.new_code_cell("display(Image(filename='../reports/timeline_web-01.png'))"),
]
nbf.write(nb, "notebooks/report.ipynb")
print("wrote notebooks/report.ipynb with", len(nb["cells"]), "cells")
