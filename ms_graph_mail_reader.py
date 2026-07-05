#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import os
import re
import stat
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any


GRAPH_BASE_URL = "https://graph.microsoft.com/v1.0"
DEFAULT_SCOPE = "https://graph.microsoft.com/Mail.Read"
DEFAULT_ENV_FILE = ".env"
DEFAULT_CACHE_FILE = ".ms-mail-token-cache.json"


class ConfigError(Exception):
    pass


class MicrosoftApiError(Exception):
    pass


@dataclass(frozen=True)
class Config:
    client_id: str
    refresh_token: str
    tenant: str
    scope: str
    client_secret: str | None
    cache_file: Path


def load_env_file(path: Path) -> dict[str, str]:
    if not path.exists():
        return {}

    values: dict[str, str] = {}
    for line_no, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            raise ConfigError(f"{path}:{line_no} 不是 KEY=VALUE 格式")
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip().strip('"').strip("'")
        if not re.fullmatch(r"[A-Z0-9_]+", key):
            raise ConfigError(f"{path}:{line_no} 环境变量名不合法: {key!r}")
        values[key] = value
    return values


def merged_env(env_file: Path) -> dict[str, str]:
    values = load_env_file(env_file)
    for key, value in os.environ.items():
        if key.startswith("MS_"):
            values[key] = value
    return values


def read_cached_refresh_token(cache_file: Path) -> str | None:
    if not cache_file.exists():
        return None
    try:
        data = json.loads(cache_file.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    token = data.get("refresh_token")
    return token if isinstance(token, str) and token else None


def write_cached_refresh_token(cache_file: Path, refresh_token: str) -> None:
    cache_file.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "refresh_token": refresh_token,
        "note": "Sensitive token cache. Do not commit or share this file.",
    }
    fd, temp_name = tempfile.mkstemp(prefix=f".{cache_file.name}.", dir=str(cache_file.parent))
    temp_path = Path(temp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as temp_file:
            json.dump(payload, temp_file, indent=2)
            temp_file.write("\n")
        os.chmod(temp_path, stat.S_IRUSR | stat.S_IWUSR)
        os.replace(temp_path, cache_file)
    finally:
        if temp_path.exists():
            temp_path.unlink()


def validate_tenant(value: str) -> str:
    if value in {"common", "organizations", "consumers"}:
        return value
    if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{1,250}[A-Za-z0-9]", value):
        return value
    raise ConfigError("MS_TENANT 不合法；可用 common、consumers、organizations、租户域名或 tenant id")


def validate_client_id(value: str) -> str:
    if re.fullmatch(
        r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}",
        value,
    ):
        return value
    raise ConfigError("MS_CLIENT_ID 应该是 Azure/Microsoft Entra 应用的 GUID")


def load_config(env_file: Path, cache_file_override: Path | None) -> Config:
    values = merged_env(env_file)
    missing = [key for key in ("MS_CLIENT_ID", "MS_REFRESH_TOKEN") if not values.get(key)]
    if missing:
        raise ConfigError(f"缺少必填配置: {', '.join(missing)}")

    tenant = validate_tenant(values.get("MS_TENANT", "common"))
    client_id = validate_client_id(values["MS_CLIENT_ID"])
    cache_file = cache_file_override or env_file.parent / DEFAULT_CACHE_FILE
    cached_token = read_cached_refresh_token(cache_file)
    refresh_token = cached_token or values["MS_REFRESH_TOKEN"]

    if len(refresh_token) < 40:
        raise ConfigError("MS_REFRESH_TOKEN 看起来过短；请确认没有复制截断")

    scope = values.get("MS_SCOPE", DEFAULT_SCOPE).strip()
    if not scope.startswith("https://graph.microsoft.com/"):
        raise ConfigError("MS_SCOPE 必须是 Microsoft Graph scope，例如 https://graph.microsoft.com/Mail.Read")

    client_secret = values.get("MS_CLIENT_SECRET") or None
    return Config(
        client_id=client_id,
        refresh_token=refresh_token,
        tenant=tenant,
        scope=scope,
        client_secret=client_secret,
        cache_file=cache_file,
    )


def request_json(url: str, *, data: dict[str, str] | None = None, headers: dict[str, str] | None = None) -> dict[str, Any]:
    encoded_data = None
    request_headers = dict(headers or {})
    if data is not None:
        encoded_data = urllib.parse.urlencode(data).encode("utf-8")
        request_headers["Content-Type"] = "application/x-www-form-urlencoded"

    request = urllib.request.Request(url, data=encoded_data, headers=request_headers, method="POST" if data else "GET")
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            body = response.read().decode("utf-8")
    except urllib.error.HTTPError as exc:
        error_body = exc.read().decode("utf-8", errors="replace")
        raise MicrosoftApiError(parse_api_error(error_body, exc.code)) from exc
    except urllib.error.URLError as exc:
        raise MicrosoftApiError(f"网络请求失败: {exc.reason}") from exc

    try:
        parsed = json.loads(body)
    except json.JSONDecodeError as exc:
        raise MicrosoftApiError("Microsoft 返回了非 JSON 响应") from exc
    if not isinstance(parsed, dict):
        raise MicrosoftApiError("Microsoft 返回的 JSON 结构不是对象")
    return parsed


def parse_api_error(body: str, status_code: int) -> str:
    try:
        parsed = json.loads(body)
    except json.JSONDecodeError:
        return f"HTTP {status_code}: {body[:500]}"

    error = parsed.get("error")
    if isinstance(error, dict):
        code = error.get("code") or error.get("error")
        message = error.get("message") or error.get("error_description")
        if code or message:
            return friendly_api_error(status_code, str(code or "error"), str(message or "no message"))
    if isinstance(error, str):
        description = parsed.get("error_description")
        return friendly_api_error(status_code, error, str(description or "no description"))
    return f"HTTP {status_code}: {body[:500]}"


def friendly_api_error(status_code: int, code: str, message: str) -> str:
    if code == "invalid_grant" and "AADSTS70000" in message:
        return "\n".join(
            [
                f"HTTP {status_code}: Microsoft 登录授权已失效或未授权 Mail.Read。",
                "请用同一个 Client ID 重新登录并授权 https://graph.microsoft.com/Mail.Read 后，换用新的 Refresh Token。",
                f"原始错误: {code} - {message}",
            ]
        )
    return f"HTTP {status_code}: {code} - {message}"


def exchange_refresh_token(config: Config) -> dict[str, Any]:
    token_url = f"https://login.microsoftonline.com/{config.tenant}/oauth2/v2.0/token"
    form = {
        "client_id": config.client_id,
        "grant_type": "refresh_token",
        "refresh_token": config.refresh_token,
        "scope": config.scope,
    }
    if config.client_secret:
        form["client_secret"] = config.client_secret
    token_response = request_json(token_url, data=form)
    if not isinstance(token_response.get("access_token"), str):
        raise MicrosoftApiError("token 响应里没有 access_token；请检查 client_id、tenant、scope 和 refresh token")
    return token_response


def graph_get(access_token: str, path_or_url: str, query: dict[str, str] | None = None) -> dict[str, Any]:
    if path_or_url.startswith("https://"):
        url = path_or_url
    else:
        query_string = urllib.parse.urlencode(query or {})
        url = f"{GRAPH_BASE_URL}{path_or_url}"
        if query_string:
            url = f"{url}?{query_string}"
    return request_json(
        url,
        headers={
            "Authorization": f"Bearer {access_token}",
            "Accept": "application/json",
            "Prefer": 'outlook.body-content-type="text"',
        },
    )


def build_messages_query(top: int, include_body: bool, unread_only: bool) -> dict[str, str]:
    fields = ["id", "receivedDateTime", "subject", "from", "isRead", "webLink", "bodyPreview"]
    if include_body:
        fields.append("body")

    query = {
        "$top": str(max(1, min(top, 50))),
        "$select": ",".join(fields),
    }
    if unread_only:
        query["$filter"] = "isRead eq false"
    else:
        query["$orderby"] = "receivedDateTime desc"
    return query


def list_messages(access_token: str, folder: str, top: int, pages: int, include_body: bool, unread_only: bool) -> list[dict[str, Any]]:
    safe_folder = urllib.parse.quote(folder, safe="")
    path = f"/me/mailFolders/{safe_folder}/messages"
    query = build_messages_query(top, include_body, unread_only)
    messages: list[dict[str, Any]] = []
    next_url: str | None = None

    for _ in range(max(1, min(pages, 5))):
        response = graph_get(access_token, next_url or path, None if next_url else query)
        values = response.get("value")
        if not isinstance(values, list):
            raise MicrosoftApiError("Graph messages 响应里没有 value 数组")
        for item in values:
            if isinstance(item, dict):
                messages.append(item)
        raw_next_url = response.get("@odata.nextLink")
        next_url = raw_next_url if isinstance(raw_next_url, str) else None
        if not next_url:
            break
    return messages


def sender_address(message: dict[str, Any]) -> str:
    sender = message.get("from")
    if not isinstance(sender, dict):
        return ""
    email_address = sender.get("emailAddress")
    if not isinstance(email_address, dict):
        return ""
    name = email_address.get("name")
    mailbox = email_address.get("address")
    if isinstance(name, str) and isinstance(mailbox, str) and name and name != mailbox:
        return f"{name} <{mailbox}>"
    return mailbox if isinstance(mailbox, str) else ""


def compact_text(value: Any, limit: int) -> str:
    if not isinstance(value, str):
        return ""
    normalized = " ".join(value.split())
    return normalized if len(normalized) <= limit else f"{normalized[: limit - 1]}…"


def print_messages(messages: list[dict[str, Any]], include_body: bool) -> None:
    if not messages:
        print("没有读取到邮件。")
        return

    for index, message in enumerate(messages, start=1):
        status = "unread" if message.get("isRead") is False else "read"
        received_at = compact_text(message.get("receivedDateTime"), 32)
        subject = compact_text(message.get("subject"), 120) or "(no subject)"
        preview = compact_text(message.get("bodyPreview"), 220)
        print(f"[{index}] {received_at} [{status}] {subject}")
        print(f"    From: {sender_address(message)}")
        if preview:
            print(f"    Preview: {preview}")
        web_link = message.get("webLink")
        if isinstance(web_link, str) and web_link:
            print(f"    Web: {web_link}")
        if include_body:
            body = message.get("body")
            if isinstance(body, dict):
                print(f"    Body: {compact_text(body.get('content'), 1200)}")
        print()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Read Microsoft mailbox messages through Microsoft Graph using a refresh token.")
    parser.add_argument("--env", default=DEFAULT_ENV_FILE, help="配置文件路径，默认 .env")
    parser.add_argument("--cache-file", default=None, help="刷新后的 refresh token 缓存路径，默认 .env 同目录下的 .ms-mail-token-cache.json")
    parser.add_argument("--folder", default="inbox", help="Graph mail folder id 或 well-known folder name，默认 inbox")
    parser.add_argument("--top", type=int, default=10, help="每页读取数量，范围 1-50，默认 10")
    parser.add_argument("--pages", type=int, default=1, help="最多读取页数，范围 1-5，默认 1")
    parser.add_argument("--include-body", action="store_true", help="读取完整正文文本；默认只打印列表预览")
    parser.add_argument("--unread-only", action="store_true", help="只读取未读邮件")
    parser.add_argument("--json", action="store_true", help="以 JSON 输出邮件列表")
    parser.add_argument("--no-save-token", action="store_true", help="不缓存 Microsoft 返回的新 refresh token")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    env_file = Path(args.env).expanduser().resolve()
    cache_file = Path(args.cache_file).expanduser().resolve() if args.cache_file else None

    try:
        config = load_config(env_file, cache_file)
        token_response = exchange_refresh_token(config)
        new_refresh_token = token_response.get("refresh_token")
        if isinstance(new_refresh_token, str) and new_refresh_token and not args.no_save_token:
            write_cached_refresh_token(config.cache_file, new_refresh_token)
        access_token = token_response["access_token"]
        messages = list_messages(
            access_token=access_token,
            folder=args.folder,
            top=args.top,
            pages=args.pages,
            include_body=args.include_body,
            unread_only=args.unread_only,
        )
    except (ConfigError, MicrosoftApiError) as exc:
        print(f"错误: {exc}", file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(messages, indent=2, ensure_ascii=False))
    else:
        print_messages(messages, include_body=args.include_body)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
