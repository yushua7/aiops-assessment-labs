package dockerfile

import rego.v1

deny contains msg if {
    some instr in input
    instr.Cmd == "from"
    some v in instr.Value
    endswith(v, ":latest")
    msg := sprintf("base image %s uses :latest", [v])
}

deny contains msg if {
    some instr in input
    instr.Cmd == "from"
    some v in instr.Value
    not contains(v, ":")
    msg := sprintf("base image %s has no tag", [v])
}

has_nonroot_user if {
    some instr in input
    instr.Cmd == "user"
    some v in instr.Value
    not v in {"root", "0", "0:0"}
}

deny contains "Dockerfile must switch to a non-root USER" if not has_nonroot_user
