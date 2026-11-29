from pathlib import Path

from typer.testing import CliRunner

from aiops_bot.cli import app

runner = CliRunner()
PROJECT_CONFIG = Path(__file__).resolve().parents[1] / "config.yaml"


def test_validate_config_ok():
    result = runner.invoke(app, ["validate-config", "-c", str(PROJECT_CONFIG)])
    assert result.exit_code == 0
    assert '"valid": true' in result.output


def test_validate_config_rejects_bad_url(tmp_path):
    bad = tmp_path / "bad.yaml"
    bad.write_text(PROJECT_CONFIG.read_text().replace("http://127.0.0.1:8002/health", "127.0.0.1:8002/health"))
    result = runner.invoke(app, ["validate-config", "-c", str(bad)])
    assert result.exit_code == 2
    assert "services.1.health_url" in result.output
