from __future__ import annotations

from collections.abc import Collection
from typing import Any
from urllib.parse import urlsplit


def _fail(message: str, error_cls: type[Exception]) -> Exception:
    return error_cls(message)


def require_non_empty_str(
    value: object,
    field: str,
    *,
    error_cls: type[Exception] = ValueError,
) -> str:
    if not isinstance(value, str) or not value:
        raise _fail(f"{field} must be a non-empty string", error_cls)
    return value


def require_safe_basename(
    value: object,
    field: str,
    *,
    error_cls: type[Exception] = ValueError,
) -> str:
    text = require_non_empty_str(value, field, error_cls=error_cls)
    if "/" in text or "\\" in text or text in {".", ".."} or "\x00" in text:
        raise _fail(f"{field} must be a safe basename without path separators", error_cls)
    return text


def require_https_url(
    value: object,
    field: str,
    *,
    allow_query: bool = True,
    allow_fragment: bool = True,
    error_cls: type[Exception] = ValueError,
) -> str:
    text = require_non_empty_str(value, field, error_cls=error_cls)
    if any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7F for ch in text):
        raise _fail(f"{field} must not contain whitespace or control characters", error_cls)
    try:
        parsed = urlsplit(text)
    except ValueError as exc:
        raise _fail(f"{field} is not a valid URL", error_cls) from exc
    if parsed.scheme != "https":
        raise _fail(f"{field} must use HTTPS (credential-free HTTPS URL)", error_cls)
    if (
        not parsed.netloc
        or parsed.hostname is None
        or parsed.username is not None
        or parsed.password is not None
    ):
        raise _fail(f"{field} must be a credential-free HTTPS URL", error_cls)
    if not allow_query and parsed.query:
        raise _fail(f"{field} must not include a query string", error_cls)
    if not allow_fragment and parsed.fragment:
        raise _fail(f"{field} must not include a URL fragment", error_cls)
    return text


def require_exact_int(
    value: object,
    field: str,
    *,
    minimum: int | None = None,
    maximum: int | None = None,
    error_cls: type[Exception] = ValueError,
) -> int:
    if type(value) is not int:
        raise _fail(f"{field} must be an integer", error_cls)
    if minimum is not None and value < minimum:
        raise _fail(f"{field} must be >= {minimum}", error_cls)
    if maximum is not None and value > maximum:
        raise _fail(f"{field} must be <= {maximum}", error_cls)
    return value


def require_bool(
    value: object,
    field: str,
    *,
    error_cls: type[Exception] = ValueError,
) -> bool:
    if type(value) is not bool:
        raise _fail(f"{field} must be a boolean", error_cls)
    return value


def require_string_list(
    value: object,
    field: str,
    *,
    allow_empty: bool = True,
    error_cls: type[Exception] = ValueError,
) -> tuple[str, ...]:
    if not isinstance(value, list) or (not allow_empty and not value) or any(
        not isinstance(item, str) or not item for item in value
    ):
        qualifier = "string list" if allow_empty else "non-empty string list"
        raise _fail(f"{field} must be a {qualifier}", error_cls)
    return tuple(value)


def require_unique_string_list(
    value: object,
    field: str,
    *,
    allow_empty: bool = True,
    error_cls: type[Exception] = ValueError,
) -> tuple[str, ...]:
    items = require_string_list(value, field, allow_empty=allow_empty, error_cls=error_cls)
    if len(set(items)) != len(items):
        raise _fail(f"{field} must contain unique values", error_cls)
    return items


def require_versioned_mapping(
    value: object,
    *,
    label: str,
    schema_version: int = 1,
    required_keys: Collection[str] | None = None,
    optional_keys: Collection[str] | None = None,
    error_cls: type[Exception] = ValueError,
) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise _fail(f"{label} must be a JSON object", error_cls)
    version = value.get("schemaVersion")
    if type(version) is not int or version != schema_version:
        raise _fail(f"Unsupported {label} schemaVersion (expected {schema_version})", error_cls)
    if required_keys is not None:
        required = set(required_keys)
        optional = set(optional_keys or ())
        actual = set(value)
        if not required.issubset(actual) or actual - required - optional:
            raise _fail(f"{label} has unknown or incomplete shape", error_cls)
    return value
