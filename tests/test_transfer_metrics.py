import json

from imagefind.transfer_metrics import TransferRates, public_metrics


def test_speed_resets_for_stage_retry_and_stale_samples(monkeypatch):
    clock = [10.0]
    monkeypatch.setattr("imagefind.transfer_metrics.time.monotonic", lambda: clock[0])
    monkeypatch.setattr("imagefind.transfer_metrics.time.time", lambda: clock[0])
    rates = TransferRates()
    assert json.loads(rates.sample("a", "receiving", 100, 1000))["transfer_speed"] is None
    clock[0] = 11
    result = json.loads(rates.sample("a", "receiving", 300, 1000))
    assert result["transfer_speed"] == 200
    clock[0] = 15
    assert public_metrics({"transfer_metrics_json": json.dumps(result)}, active=True)["transfer_speed"] == 0
    assert public_metrics({"transfer_metrics_json": json.dumps(result)}, active=False)["transfer_speed"] is None
    assert json.loads(rates.sample("a", "transferring", 300, 1000))["transfer_speed"] is None
    clock[0] = 16
    assert json.loads(rates.sample("a", "transferring", 100, 1000))["transfer_speed"] is None
