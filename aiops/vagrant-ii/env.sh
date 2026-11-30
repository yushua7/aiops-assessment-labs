# Source this in every new shell:  source ~/vagrant2-lab/env.sh
source "$HOME/vagrant2-lab/.venv/bin/activate"
# The Docker provider is never auto-selected by Vagrant; make it the default.
export VAGRANT_DEFAULT_PROVIDER=docker
