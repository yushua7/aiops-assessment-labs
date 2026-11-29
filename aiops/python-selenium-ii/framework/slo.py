"""SLO evaluation for synthetic journeys."""


def evaluate_slo(steps, slo):
    breaches = []
    for name, threshold in slo.items():
        value = steps.get(name)
        if value is None or value > threshold:
            breaches.append({"step": name, "value": value, "threshold": threshold})
    return breaches
