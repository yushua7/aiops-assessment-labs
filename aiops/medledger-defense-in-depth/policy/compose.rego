package compose

import rego.v1

svc_nets(svc) := nets if {
    is_array(svc.networks)
    nets := {n | some n in svc.networks}
}

svc_nets(svc) := nets if {
    is_object(svc.networks)
    nets := {n | some n, _ in svc.networks}
}

deny contains msg if {
    some name, svc in input.services
    svc.privileged == true
    msg := sprintf("%s: privileged mode is forbidden", [name])
}

deny contains msg if {
    some name, svc in input.services
    not "no-new-privileges:true" in object.get(svc, "security_opt", [])
    msg := sprintf("%s: security_opt must include no-new-privileges:true", [name])
}

deny contains msg if {
    some name, svc in input.services
    not "ALL" in object.get(svc, "cap_drop", [])
    msg := sprintf("%s: cap_drop must include ALL", [name])
}

deny contains msg if {
    some name, svc in input.services
    img := object.get(svc, "image", "")
    not regex.match(`^[^@]+:[A-Za-z0-9._-]+$`, img)
    msg := sprintf("%s: image '%s' must have an explicit tag", [name, img])
}

deny contains msg if {
    some name, svc in input.services
    endswith(object.get(svc, "image", ""), ":latest")
    msg := sprintf("%s: ':latest' tag is forbidden", [name])
}

deny contains msg if {
    some name, svc in input.services
    some key, _ in object.get(svc, "environment", {})
    contains(upper(key), "PASSWORD")
    not endswith(upper(key), "_FILE")
    msg := sprintf("%s: secret in plain environment variable %s, use a *_FILE secret", [name, key])
}

deny contains msg if {
    some name, svc in input.services
    some p in object.get(svc, "ports", [])
    not startswith(sprintf("%v", [p]), "127.0.0.1:")
    msg := sprintf("%s: port %v must bind to 127.0.0.1", [name, p])
}

deny contains msg if {
    some name, svc in input.services
    nets := svc_nets(svc)
    "dmz" in nets
    "data" in nets
    msg := sprintf("%s: attaches to dmz and data (zone skipping)", [name])
}

warn contains msg if {
    some name, svc in input.services
    not svc.read_only == true
    msg := sprintf("%s: consider read_only: true root filesystem", [name])
}
