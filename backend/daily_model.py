"""Model access for 6767 only. Keep credentials and vendor responses off the wire to iOS."""

import hashlib
import http.client
import re
import threading
import time
import urllib.error
import urllib.request

CLASSIC = "https://dashscope.aliyuncs.com/compatible-mode/v1"
_LOCK = threading.Lock()
_cache = None


def provider():
    from echoo_gateway.providers import QwenProvider
    return QwenProvider()


def reason(exc):
    # Only known classifications may enter job files or diagnostics. In
    # particular never persist the exception message, HTTP body or a URL.
    code = str(exc)
    if re.fullmatch(r"qwen_http_[45][0-9]{2}", code) or code in {
        "qwen_not_configured", "invalid_qwen_endpoint", "qwen_incomplete",
        "qwen_timeout", "qwen_dns_failed", "qwen_tls_failed", "qwen_connection_failed",
        "qwen_response_too_large", "qwen_invalid_response", "model_response_incomplete",
        "model_response_truncated", "model_refusal",
        "batch_order", "invalid_model_response", "admission_unknown", "analysis_incomplete",
        "invalid_quality", "invalid_region_kind", "invalid_region_evidence",
        "invalid_fit", "invalid_refinement", "invalid_region", "invalid_contour", "review_unknown",
    }:
        return code
    return "generation_failed"


def _identity(client):
    return hashlib.sha256((client.base_url + "\0" + client.api_key).encode()).digest()


def _probe(client):
    from echoo_gateway.providers import NoRedirect
    if not client.api_key:
        return "qwen_not_configured"
    base = client.base_url.rstrip("/")
    if base != CLASSIC and not re.fullmatch(
        r"https://ws-[a-z0-9-]+\.cn-beijing\.maas\.aliyuncs\.com/compatible-mode/v1", base
    ):
        return "invalid_qwen_endpoint"
    url = base.removesuffix("/compatible-mode/v1") + "/api/v1/models"
    request = urllib.request.Request(url, headers={"Authorization": "Bearer " + client.api_key})
    try:
        with urllib.request.build_opener(NoRedirect()).open(request, timeout=2) as response:
            return None if response.status == 200 else "qwen_unavailable"
    except urllib.error.HTTPError as exc:
        exc.close()
        return "qwen_http_" + str(exc.code)
    except (OSError, ValueError, http.client.HTTPException):
        return "qwen_unavailable"


def unavailable():
    """No photos, completions or charges. Check the same account used by model_call."""
    global _cache
    try:
        client = provider()
        identity = _identity(client)
        with _LOCK:
            if _cache and _cache[0] == identity and _cache[1] > time.monotonic():
                return _cache[2]
            problem = _probe(client)
            _cache = (identity, time.monotonic() + (15 if problem else 60), problem)
            return problem
    except Exception as exc:
        return reason(exc)


def record_rejection(code):
    global _cache
    if code not in ("qwen_http_401", "qwen_http_403", "qwen_http_429"):
        return
    with _LOCK:
        if _cache:
            _cache = (_cache[0], time.monotonic() + 30, code)
