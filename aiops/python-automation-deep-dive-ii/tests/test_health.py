import httpx
import respx

from aiops_bot.config import HttpConfig, ServiceTarget
from aiops_bot.health import TransientHTTPError, check_one, is_retryable

URL = "http://svc.test/health"
SVC = ServiceTarget(name="svc", container="svc", health_url=URL)
HTTP = HttpConfig(timeout_seconds=1, retries=3, backoff_base=0.01)


def test_retry_classification():
    assert is_retryable(httpx.ConnectError("refused"))
    assert is_retryable(httpx.ReadTimeout("slow"))
    assert is_retryable(TransientHTTPError("HTTP 503"))
    assert not is_retryable(ValueError("bug"))


async def test_healthy_on_first_attempt():
    with respx.mock() as mock:
        route = mock.get(URL).mock(return_value=httpx.Response(200, json={"status": "ok"}))
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert result.healthy and result.attempts == 1 and route.call_count == 1


async def test_transient_503_is_retried_until_success():
    with respx.mock() as mock:
        route = mock.get(URL).mock(side_effect=[httpx.Response(503), httpx.Response(503), httpx.Response(200)])
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert result.healthy
    assert result.attempts == 3 and route.call_count == 3


async def test_404_is_not_retried():
    with respx.mock() as mock:
        route = mock.get(URL).mock(return_value=httpx.Response(404))
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert not result.healthy
    assert result.status_code == 404 and route.call_count == 1


async def test_connection_refused_exhausts_retries():
    with respx.mock() as mock:
        route = mock.get(URL).mock(side_effect=httpx.ConnectError("refused"))
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert not result.healthy
    assert result.attempts == 3 and route.call_count == 3
    assert "ConnectError" in result.error and result.status_code is None
