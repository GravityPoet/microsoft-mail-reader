#!/usr/bin/env python3
from __future__ import annotations

import argparse
import html
import json
import secrets
import subprocess
import sys
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

from ms_graph_mail_reader import (
    Config,
    ConfigError,
    MicrosoftApiError,
    exchange_refresh_token,
    list_messages,
    load_config,
    sender_address,
    write_cached_refresh_token,
    DEFAULT_CACHE_FILE,
    read_cached_refresh_token,
    merged_env,
)


DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 8765
MAX_JSON_BODY_BYTES = 4096


def clamp_int(value: Any, default: int, minimum: int, maximum: int) -> int:
    if isinstance(value, bool):
        return default
    if isinstance(value, int):
        return max(minimum, min(value, maximum))
    if isinstance(value, str) and value.isdigit():
        return max(minimum, min(int(value), maximum))
    return default


def bool_value(value: Any) -> bool:
    return value is True or value == "true" or value == "1"


def safe_folder(value: Any) -> str:
    if not isinstance(value, str):
        return "inbox"
    value = value.strip()
    if not value:
        return "inbox"
    if len(value) > 200:
        raise ConfigError("folder 过长")
    if any(char in value for char in "\r\n\t"):
        raise ConfigError("folder 包含非法控制字符")
    return value


def mask_client_id(client_id: str) -> str:
    if len(client_id) <= 12:
        return "***"
    return f"{client_id[:8]}...{client_id[-4:]}"


def open_browser(url: str) -> None:
    if sys.platform == "darwin":
        try:
            subprocess.Popen(
                ["/usr/bin/open", url],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return
        except OSError:
            pass
    webbrowser.open(url)


def normalize_message(message: dict[str, Any]) -> dict[str, Any]:
    body = message.get("body")
    body_content = ""
    if isinstance(body, dict) and isinstance(body.get("content"), str):
        body_content = body["content"]

    return {
        "id": message.get("id") if isinstance(message.get("id"), str) else "",
        "receivedDateTime": message.get("receivedDateTime") if isinstance(message.get("receivedDateTime"), str) else "",
        "subject": message.get("subject") if isinstance(message.get("subject"), str) else "(no subject)",
        "from": sender_address(message),
        "isRead": bool_value(message.get("isRead")),
        "webLink": message.get("webLink") if isinstance(message.get("webLink"), str) else "",
        "bodyPreview": message.get("bodyPreview") if isinstance(message.get("bodyPreview"), str) else "",
        "body": body_content,
    }


class MailGuiServer(ThreadingHTTPServer):
    def __init__(self, server_address: tuple[str, int], handler_class: type[BaseHTTPRequestHandler], env_file: Path, cache_file: Path | None) -> None:
        super().__init__(server_address, handler_class)
        self.env_file = env_file
        self.cache_file = cache_file
        self.session_token = secrets.token_urlsafe(32)


class MailGuiHandler(BaseHTTPRequestHandler):
    server: MailGuiServer

    def do_HEAD(self) -> None:
        if not self.allow_request_host():
            return
        parsed = urlparse(self.path)
        if parsed.path == "/":
            self.send_response(200)
            self.send_common_headers("text/html; charset=utf-8")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(404)
        self.send_common_headers("application/json; charset=utf-8")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self) -> None:
        if not self.allow_request_host():
            return
        parsed = urlparse(self.path)
        if parsed.path == "/":
            self.write_html(index_html(self.server.session_token, self.server.env_file))
            return
        if parsed.path == "/api/status":
            if not self.check_session():
                return
            self.write_json(self.status_payload())
            return
        if parsed.path == "/favicon.ico":
            self.send_response(204)
            self.end_headers()
            return
        self.write_json({"ok": False, "error": "not found"}, status=404)

    def do_POST(self) -> None:
        if not self.allow_request_host():
            return
        parsed = urlparse(self.path)
        if parsed.path not in ("/api/messages", "/api/config"):
            self.write_json({"ok": False, "error": "not found"}, status=404)
            return
        if not self.check_session():
            return
        try:
            payload = self.read_json_body()
            if parsed.path == "/api/messages":
                self.write_json(self.messages_payload(payload))
            elif parsed.path == "/api/config":
                self.write_json(self.save_config_payload(payload))
        except (ConfigError, MicrosoftApiError, ValueError) as exc:
            self.write_json({"ok": False, "error": str(exc)}, status=400)

    def status_payload(self) -> dict[str, Any]:
        raw_env = {}
        try:
            raw_env = merged_env(self.server.env_file)
        except Exception:
            pass

        cache_file = self.server.cache_file or self.server.env_file.parent / DEFAULT_CACHE_FILE
        has_cached_token = False
        try:
            has_cached_token = bool(read_cached_refresh_token(cache_file))
        except Exception:
            pass

        configured = False
        error_msg = ""
        try:
            load_config(self.server.env_file, self.server.cache_file)
            configured = True
        except ConfigError as exc:
            error_msg = str(exc)

        return {
            "ok": True,
            "configured": configured,
            "envFile": str(self.server.env_file),
            "clientId": raw_env.get("MS_CLIENT_ID", ""),
            "clientSecret": raw_env.get("MS_CLIENT_SECRET", ""),
            "tenant": raw_env.get("MS_TENANT", "common"),
            "scope": raw_env.get("MS_SCOPE", "https://graph.microsoft.com/Mail.Read"),
            "hasRefreshToken": has_cached_token or bool(raw_env.get("MS_REFRESH_TOKEN")),
            "cacheFile": str(cache_file),
            "cacheExists": cache_file.exists(),
            "error": error_msg,
        }

    def messages_payload(self, payload: dict[str, Any]) -> dict[str, Any]:
        config = load_config(self.server.env_file, self.server.cache_file)
        token_response = exchange_refresh_token(config)
        self.save_rotated_refresh_token(config, token_response)

        access_token = token_response.get("access_token")
        if not isinstance(access_token, str) or not access_token:
            raise MicrosoftApiError("token 响应里没有 access_token")

        messages = list_messages(
            access_token=access_token,
            folder=safe_folder(payload.get("folder")),
            top=clamp_int(payload.get("top"), default=10, minimum=1, maximum=50),
            pages=clamp_int(payload.get("pages"), default=1, minimum=1, maximum=5),
            include_body=bool_value(payload.get("includeBody")),
            unread_only=bool_value(payload.get("unreadOnly")),
        )
        return {
            "ok": True,
            "messages": [normalize_message(message) for message in messages],
        }

    @staticmethod
    def save_rotated_refresh_token(config: Config, token_response: dict[str, Any]) -> None:
        new_refresh_token = token_response.get("refresh_token")
        if isinstance(new_refresh_token, str) and new_refresh_token:
            write_cached_refresh_token(config.cache_file, new_refresh_token)

    def save_config_payload(self, payload: dict[str, Any]) -> dict[str, Any]:
        client_id = payload.get("clientId", "").strip()
        tenant = payload.get("tenant", "").strip() or "common"
        scope = payload.get("scope", "").strip() or "https://graph.microsoft.com/Mail.Read"
        client_secret = payload.get("optionalCredential", "").strip() or None
        refresh_token = payload.get("refreshToken", "").strip()

        from ms_graph_mail_reader import validate_client_id, validate_tenant

        try:
            validate_client_id(client_id)
        except ConfigError as exc:
            raise ConfigError(f"Client ID 格式错误: {exc}")

        try:
            validate_tenant(tenant)
        except ConfigError as exc:
            raise ConfigError(f"Tenant 格式错误: {exc}")

        if not scope.startswith("https://graph.microsoft.com/"):
            raise ConfigError("Scope 必须以 https://graph.microsoft.com/ 开头")

        cache_file = self.server.cache_file or self.server.env_file.parent / DEFAULT_CACHE_FILE

        final_refresh_token = refresh_token
        if not final_refresh_token:
            cached = read_cached_refresh_token(cache_file)
            if cached:
                final_refresh_token = cached
            else:
                try:
                    env_vals = merged_env(self.server.env_file)
                    final_refresh_token = env_vals.get("MS_REFRESH_TOKEN", "")
                except Exception:
                    pass

        if not final_refresh_token or len(final_refresh_token) < 40:
            raise ConfigError("缺少 Refresh Token，或格式不正确（长度应至少为 40 字符）")

        test_config = Config(
            client_id=client_id,
            refresh_token=final_refresh_token,
            tenant=tenant,
            scope=scope,
            client_secret=client_secret,
            cache_file=cache_file,
        )

        token_response = exchange_refresh_token(test_config)

        new_env_vals = {
            "MS_CLIENT_ID": client_id,
            "MS_TENANT": tenant,
            "MS_SCOPE": scope,
        }
        if client_secret is not None:
            new_env_vals["MS_CLIENT_SECRET"] = client_secret
        else:
            new_env_vals["MS_CLIENT_SECRET"] = ""

        if refresh_token:
            new_env_vals["MS_REFRESH_TOKEN"] = refresh_token
            write_cached_refresh_token(cache_file, refresh_token)

        self.write_env_file(self.server.env_file, new_env_vals)

        new_refresh_token = token_response.get("refresh_token")
        if isinstance(new_refresh_token, str) and new_refresh_token:
            write_cached_refresh_token(cache_file, new_refresh_token)

        return {
            "ok": True,
            "message": "配置保存并验证成功",
        }

    @staticmethod
    def write_env_file(path: Path, new_values: dict[str, str]) -> None:
        lines = []
        if path.exists():
            try:
                lines = path.read_text(encoding="utf-8").splitlines()
            except OSError:
                pass

        updated_keys = set()
        new_lines = []
        for line in lines:
            stripped = line.strip()
            if stripped and not stripped.startswith("#") and "=" in line:
                key, val = line.split("=", 1)
                key_strip = key.strip()
                if key_strip in new_values:
                    new_lines.append(f"{key_strip}={new_values[key_strip]}")
                    updated_keys.add(key_strip)
                    continue
            new_lines.append(line)

        for key, val in new_values.items():
            if key not in updated_keys:
                new_lines.append(f"{key}={val}")

        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("\n".join(new_lines) + "\n", encoding="utf-8")

    def read_json_body(self) -> dict[str, Any]:
        content_length = self.headers.get("Content-Length")
        try:
            size = int(content_length or "0")
        except ValueError as exc:
            raise ValueError("Content-Length 不合法") from exc
        if size < 0 or size > MAX_JSON_BODY_BYTES:
            raise ValueError("请求体过大")
        raw_body = self.rfile.read(size)
        try:
            parsed = json.loads(raw_body.decode("utf-8") or "{}")
        except json.JSONDecodeError as exc:
            raise ValueError("请求体不是有效 JSON") from exc
        if not isinstance(parsed, dict):
            raise ValueError("请求体必须是 JSON 对象")
        return parsed

    def check_session(self) -> bool:
        supplied = self.headers.get("X-Local-Session", "")
        if not secrets.compare_digest(supplied, self.server.session_token):
            self.write_json({"ok": False, "error": "invalid local session"}, status=403)
            return False
        return True

    def allow_request_host(self) -> bool:
        host_header = self.headers.get("Host", "")
        host = host_header.split(":", 1)[0].strip("[]").lower()
        allowed_hosts = {"127.0.0.1", "localhost"}
        if host in allowed_hosts:
            return True
        self.write_json({"ok": False, "error": "host not allowed"}, status=403)
        return False

    def write_json(self, payload: dict[str, Any], status: int = 200) -> None:
        encoded = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_common_headers("application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def write_html(self, body: str) -> None:
        encoded = body.encode("utf-8")
        self.send_response(200)
        self.send_common_headers("text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def send_common_headers(self, content_type: str) -> None:
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
            "connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'",
        )

    def log_message(self, format_string: str, *args: Any) -> None:
        sys.stderr.write("%s - %s\n" % (self.log_date_time_string(), format_string % args))


def index_html(session_token: str, env_file: Path) -> str:
    escaped_token = html.escape(session_token, quote=True)
    escaped_env = html.escape(str(env_file), quote=True)
    return f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Microsoft Mail Reader</title>
  <style>
    :root {{
      color-scheme: light;
      --bg: #ffffff;
      --panel: #ffffff;
      --ink: #171717;
      --muted: #5f6368;
      --soft: #f6f6f6;
      --line: rgba(0, 0, 0, 0.08);
      --line-strong: rgba(0, 0, 0, 0.16);
      --blue: #0a72ef;
      --danger: #b42318;
      --ok: #067647;
      --shadow: 0 0 0 1px var(--line), 0 2px 2px rgba(0, 0, 0, 0.04), 0 8px 8px -8px rgba(0, 0, 0, 0.04);
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      min-height: 100vh;
      background: var(--bg);
      color: var(--ink);
      font-family: Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      letter-spacing: 0;
    }}
    button, input, select {{
      font: inherit;
      letter-spacing: 0;
    }}
    button:focus-visible, input:focus-visible, select:focus-visible, a:focus-visible {{
      outline: 2px solid var(--blue);
      outline-offset: 2px;
    }}
    .shell {{
      min-height: 100vh;
      display: grid;
      grid-template-rows: auto 1fr;
    }}
    header {{
      height: 56px;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 16px;
      padding: 0 18px;
      box-shadow: 0 1px 0 var(--line);
      background: #fff;
      position: sticky;
      top: 0;
      z-index: 10;
    }}
    .brand {{
      display: flex;
      align-items: center;
      gap: 10px;
      min-width: 0;
      font-weight: 600;
    }}
    .mark {{
      width: 24px;
      height: 24px;
      display: grid;
      grid-template-columns: 1fr 1fr;
      gap: 2px;
    }}
    .mark span {{ border-radius: 2px; }}
    .mark span:nth-child(1) {{ background: #f25022; }}
    .mark span:nth-child(2) {{ background: #7fba00; }}
    .mark span:nth-child(3) {{ background: #00a4ef; }}
    .mark span:nth-child(4) {{ background: #ffb900; }}
    .subtitle {{
      color: var(--muted);
      font-size: 13px;
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
      min-width: 0;
    }}
    .subtitle.mono {{
      overflow-wrap: anywhere;
    }}
    main {{
      display: grid;
      grid-template-columns: 320px minmax(0, 1fr);
      min-height: calc(100vh - 56px);
      min-width: 0;
    }}
    aside {{
      padding: 16px;
      box-shadow: 1px 0 0 var(--line);
      background: #fafafa;
      min-width: 0;
    }}
    .content {{
      padding: 16px;
      min-width: 0;
      display: grid;
      grid-template-rows: auto minmax(0, 1fr);
      gap: 12px;
    }}
    .panel {{
      background: var(--panel);
      border-radius: 8px;
      box-shadow: var(--shadow);
      min-width: 0;
    }}
    .panel-pad {{ padding: 14px; }}
    .label {{
      display: block;
      color: var(--muted);
      font-size: 12px;
      font-weight: 500;
      margin-bottom: 6px;
    }}
    input, select {{
      width: 100%;
      height: 34px;
      border: 0;
      border-radius: 6px;
      padding: 0 10px;
      background: #fff;
      color: var(--ink);
      box-shadow: 0 0 0 1px var(--line-strong);
    }}
    .stack {{ display: grid; gap: 12px; }}
    .row {{ display: flex; gap: 10px; align-items: center; }}
    .row-wrap {{ display: flex; flex-wrap: wrap; gap: 10px; align-items: center; }}
    .grow {{ flex: 1; }}
    .check {{
      display: flex;
      align-items: center;
      gap: 8px;
      color: var(--ink);
      font-size: 14px;
    }}
    .check input {{
      width: 16px;
      height: 16px;
      box-shadow: none;
    }}
    button {{
      min-height: 34px;
      border: 0;
      border-radius: 6px;
      padding: 0 12px;
      cursor: pointer;
      background: #fff;
      color: var(--ink);
      box-shadow: 0 0 0 1px var(--line-strong);
      font-weight: 500;
    }}
    button.primary {{
      background: var(--ink);
      color: #fff;
      box-shadow: 0 0 0 1px var(--ink);
    }}
    button:hover {{ background: #f3f3f3; }}
    button.primary:hover {{ background: #000; }}
    button:disabled {{
      opacity: 0.55;
      cursor: not-allowed;
    }}
    .badge {{
      display: inline-flex;
      align-items: center;
      min-height: 22px;
      padding: 0 10px;
      border-radius: 999px;
      background: #ebf5ff;
      color: #0068d6;
      font-size: 12px;
      font-weight: 500;
    }}
    .badge.ok {{ background: #ecfdf3; color: var(--ok); }}
    .badge.bad {{ background: #fef3f2; color: var(--danger); }}
    .note {{
      color: var(--muted);
      font-size: 13px;
      line-height: 1.5;
    }}
    .mono {{
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, "Liberation Mono", monospace;
      font-size: 12px;
      word-break: break-all;
    }}
    .toolbar {{
      display: flex;
      justify-content: space-between;
      gap: 12px;
      align-items: center;
      padding: 12px;
    }}
    .mail-grid {{
      min-height: 0;
      display: grid;
      grid-template-columns: minmax(320px, 42%) minmax(0, 1fr);
      overflow: hidden;
    }}
    .message-list {{
      min-height: 0;
      overflow: auto;
      box-shadow: 1px 0 0 var(--line);
    }}
    .message-item {{
      width: 100%;
      text-align: left;
      display: grid;
      gap: 5px;
      padding: 12px;
      border-radius: 0;
      box-shadow: 0 1px 0 var(--line);
      background: #fff;
    }}
    .message-item:hover, .message-item.active {{ background: #f7f7f7; }}
    .message-item.unread .subject {{ font-weight: 600; }}
    .subject {{
      color: var(--ink);
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }}
    .meta {{
      color: var(--muted);
      font-size: 12px;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }}
    .meta-row {{
      min-width: 0;
      display: flex;
      align-items: center;
      gap: 6px;
      color: var(--muted);
      font-size: 12px;
    }}
    .meta-row .time {{
      flex: none;
      font-variant-numeric: tabular-nums;
      white-space: nowrap;
    }}
    .meta-row .sender {{
      min-width: 0;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }}
    .preview {{
      color: var(--muted);
      font-size: 13px;
      line-height: 1.4;
      display: -webkit-box;
      -webkit-line-clamp: 2;
      -webkit-box-orient: vertical;
      overflow: hidden;
    }}
    .detail {{
      min-height: 0;
      overflow: auto;
      padding: 18px;
    }}
    .detail-empty {{
      height: 100%;
      display: grid;
      place-items: center;
      color: var(--muted);
      text-align: center;
      padding: 24px;
    }}
    .detail h1 {{
      margin: 0 0 10px;
      font-size: 24px;
      line-height: 1.25;
      letter-spacing: 0;
    }}
    .detail-meta {{
      display: grid;
      gap: 4px;
      color: var(--muted);
      font-size: 13px;
    }}
    .detail-meta .time {{
      font-variant-numeric: tabular-nums;
    }}
    .detail-body {{
      margin-top: 18px;
      white-space: pre-wrap;
      line-height: 1.6;
      color: #262626;
    }}
    .error {{
      color: var(--danger);
      background: #fef3f2;
      box-shadow: 0 0 0 1px rgba(180, 35, 24, 0.18);
      border-radius: 8px;
      padding: 10px 12px;
      font-size: 13px;
      display: none;
    }}
    .error.show {{ display: block; }}
    @media (max-width: 860px) {{
      header {{ height: auto; min-height: 56px; align-items: flex-start; flex-direction: column; padding: 12px; }}
      header .subtitle.mono {{ width: 100%; white-space: normal; }}
      main {{ grid-template-columns: 1fr; }}
      aside {{ box-shadow: 0 1px 0 var(--line); }}
      .mail-grid {{ grid-template-columns: 1fr; }}
      .message-list {{ max-height: 42vh; box-shadow: 0 1px 0 var(--line); }}
      .detail {{ min-height: 300px; }}
      .toolbar {{ align-items: flex-start; flex-direction: column; }}
    }}
  </style>
</head>
<body>
  <div class="shell">
    <header>
      <div class="brand">
        <div class="mark" aria-hidden="true"><span></span><span></span><span></span><span></span></div>
        <div>
          <div>Microsoft Mail Reader</div>
          <div class="subtitle">Local Graph API GUI</div>
        </div>
      </div>
      <div class="subtitle mono">{escaped_env}</div>
    </header>
    <main>
      <aside>
        <div class="stack">
          <section class="panel panel-pad stack">
            <div class="row-wrap" style="justify-content: space-between; align-items: center;">
              <div class="row" style="gap: 8px;">
                <span id="statusBadge" class="badge">checking</span>
                <span style="font-weight: 500; font-size: 13px;">API 配置</span>
              </div>
              <button id="toggleConfigBtn" type="button" style="font-size: 11px; padding: 2px 8px; min-height: 24px; box-shadow: none;">展开配置</button>
            </div>
            <div id="configForm" class="stack" style="display: none; border-top: 1px solid var(--line); padding-top: 12px; margin-top: 4px;">
              <div>
                <label class="label" for="configClientId">Client ID</label>
                <input id="configClientId" placeholder="Azure App Client ID (GUID)" autocomplete="off">
              </div>
              <div>
                <label class="label" for="configRefreshToken">Refresh Token</label>
                <input id="configRefreshToken" type="password" placeholder="留空表示不修改" autocomplete="off">
              </div>

              <!-- 高级设置子面板 -->
              <div style="border-top: 1px dashed var(--line); padding-top: 8px; margin-top: 4px;">
                <div class="row-wrap" style="justify-content: space-between; align-items: center; cursor: pointer; user-select: none;" id="toggleAdvancedBtn">
                  <span style="font-size: 11px; color: var(--muted); font-weight: 500;">高级设置 (Tenant / Scope)</span>
                  <span id="advancedArrow" style="font-size: 10px; color: var(--muted);">➕</span>
                </div>
                <div id="advancedConfigFields" class="stack" style="display: none; margin-top: 8px; gap: 8px;">
                  <div>
                    <label class="label" for="configTenant">Tenant</label>
                    <input id="configTenant" value="common" autocomplete="off" style="height: 30px; font-size: 13px;">
                  </div>
                  <div>
                    <label class="label" for="configClientSecret">Client Secret (可选)</label>
                    <input id="configClientSecret" type="password" placeholder="如果是公共/原生客户端可不填" autocomplete="off" style="height: 30px; font-size: 13px;">
                  </div>
                  <div>
                    <label class="label" for="configScope">Scope</label>
                    <input id="configScope" value="https://graph.microsoft.com/Mail.Read" autocomplete="off" style="height: 30px; font-size: 13px;">
                  </div>
                </div>
              </div>

              <div class="row" style="margin-top: 6px;">
                <button id="saveConfig" class="primary grow" type="button">保存配置</button>
              </div>
            </div>
            <div id="statusText" class="note">读取本机 .env，不会在页面显示 refresh token。</div>
          </section>
          <section class="panel panel-pad stack">
            <div>
              <label class="label" for="folder">文件夹</label>
              <input id="folder" value="inbox" autocomplete="off">
            </div>
            <div class="row">
              <div class="grow">
                <label class="label" for="top">每页数量</label>
                <input id="top" type="number" min="1" max="50" value="10">
              </div>
              <div class="grow">
                <label class="label" for="pages">页数</label>
                <input id="pages" type="number" min="1" max="5" value="1">
              </div>
            </div>
            <label class="check"><input id="unreadOnly" type="checkbox">只看未读</label>
            <label class="check"><input id="includeBody" type="checkbox" checked>读取完整正文</label>
            <button id="loadMessages" class="primary" type="button">读取邮件列表</button>
          </section>
          <section class="panel panel-pad">
            <div class="note">
              refresh token 只由本机后端读取。GUI 不支持删除、发信、标记已读；这能把权限面控制在收件箱只读。
            </div>
          </section>
        </div>
      </aside>
      <section class="content">
        <div id="errorBox" class="error"></div>
        <section class="panel mail-grid">
          <div id="messageList" class="message-list"></div>
          <article id="detail" class="detail">
            <div class="detail-empty">读取邮件后，在左侧选择一封查看详情。</div>
          </article>
        </section>
      </section>
    </main>
  </div>
  <script>
    const SESSION = "{escaped_token}";
    const state = {{ messages: [], activeIndex: -1, viewedIds: new Set() }};
    const elements = {{
      statusBadge: document.getElementById("statusBadge"),
      statusText: document.getElementById("statusText"),
      toggleConfigBtn: document.getElementById("toggleConfigBtn"),
      configForm: document.getElementById("configForm"),
      configClientId: document.getElementById("configClientId"),
      configTenant: document.getElementById("configTenant"),
      configClientSecret: document.getElementById("configClientSecret"),
      configScope: document.getElementById("configScope"),
      configRefreshToken: document.getElementById("configRefreshToken"),
      saveConfig: document.getElementById("saveConfig"),
      toggleAdvancedBtn: document.getElementById("toggleAdvancedBtn"),
      advancedArrow: document.getElementById("advancedArrow"),
      advancedConfigFields: document.getElementById("advancedConfigFields"),
      loadMessages: document.getElementById("loadMessages"),
      messageList: document.getElementById("messageList"),
      detail: document.getElementById("detail"),
      errorBox: document.getElementById("errorBox"),
      folder: document.getElementById("folder"),
      top: document.getElementById("top"),
      pages: document.getElementById("pages"),
      unreadOnly: document.getElementById("unreadOnly"),
      includeBody: document.getElementById("includeBody")
    }};

    function setText(node, value) {{
      node.textContent = value == null ? "" : String(value);
    }}

    function pad2(value) {{
      return String(value).padStart(2, "0");
    }}

    function formatUtc8DateTime(value) {{
      if (!value) {{
        return "时间未知";
      }}
      const date = new Date(value);
      if (Number.isNaN(date.getTime())) {{
        return value;
      }}
      const utc8Date = new Date(date.getTime() + 8 * 60 * 60 * 1000);
      const year = utc8Date.getUTCFullYear();
      const month = pad2(utc8Date.getUTCMonth() + 1);
      const day = pad2(utc8Date.getUTCDate());
      const hour = pad2(utc8Date.getUTCHours());
      const minute = pad2(utc8Date.getUTCMinutes());
      return `UTC+8 ${{year}}-${{month}}-${{day}} ${{hour}}:${{minute}}`;
    }}

    function messageKey(message, index) {{
      return message.id || String(index);
    }}

    function markViewed(index) {{
      const message = state.messages[index];
      if (message && message.isRead === false) {{
        state.viewedIds.add(messageKey(message, index));
      }}
    }}

    function isUnread(message, index) {{
      return message.isRead === false && !state.viewedIds.has(messageKey(message, index));
    }}

    function readStatusText(message, index) {{
      if (message.isRead) {{
        return "已读";
      }}
      return isUnread(message, index) ? "未读" : "本机已查看";
    }}

    function showError(message) {{
      setText(elements.errorBox, message || "");
      elements.errorBox.classList.toggle("show", Boolean(message));
    }}

    async function api(path, options = {{}}) {{
      const response = await fetch(path, {{
        ...options,
        headers: {{
          "X-Local-Session": SESSION,
          "Content-Type": "application/json",
          ...(options.headers || {{}})
        }}
      }});
      const data = await response.json();
      if (!response.ok || !data.ok) {{
        throw new Error(data.error || `HTTP ${{response.status}}`);
      }}
      return data;
    }}

    async function checkStatus() {{
      showError("");
      elements.statusBadge.textContent = "checking";
      elements.statusBadge.className = "badge";
      try {{
        const data = await api("/api/status");

        if (document.activeElement !== elements.configClientId) {{
          elements.configClientId.value = data.clientId || "";
        }}
        if (document.activeElement !== elements.configTenant) {{
          elements.configTenant.value = data.tenant || "common";
        }}
        if (document.activeElement !== elements.configClientSecret) {{
          elements.configClientSecret.value = data.clientSecret || "";
        }}
        if (document.activeElement !== elements.configScope) {{
          elements.configScope.value = data.scope || "https://graph.microsoft.com/Mail.Read";
        }}

        elements.configRefreshToken.value = "";
        if (data.hasRefreshToken) {{
          elements.configRefreshToken.placeholder = "已配置 (留空表示不修改)";
        }} else {{
          elements.configRefreshToken.placeholder = "未配置，请输入 MS_REFRESH_TOKEN";
        }}

        if (data.configured) {{
          elements.statusBadge.textContent = "ready";
          elements.statusBadge.className = "badge ok";
          setText(elements.statusText, `Client: ${{data.clientId}} | Tenant: ${{data.tenant}} | Scope: ${{data.scope}}`);
          elements.configForm.style.display = "none";
          elements.toggleConfigBtn.textContent = "展开配置";
        }} else {{
          elements.statusBadge.textContent = "config needed";
          elements.statusBadge.className = "badge bad";
          setText(elements.statusText, `未配置 API。当前状态: ${{data.error || "缺少配置参数"}}`);
          elements.configForm.style.display = "grid";
          elements.toggleConfigBtn.textContent = "收起配置";
        }}
      }} catch (error) {{
        elements.statusBadge.textContent = "config needed";
        elements.statusBadge.className = "badge bad";
        setText(elements.statusText, error.message);

        elements.configForm.style.display = "grid";
        elements.toggleConfigBtn.textContent = "收起配置";
      }}
    }}

    function toggleConfig() {{
      const isHidden = elements.configForm.style.display === "none";
      if (isHidden) {{
        elements.configForm.style.display = "grid";
        elements.toggleConfigBtn.textContent = "收起配置";
      }} else {{
        elements.configForm.style.display = "none";
        elements.toggleConfigBtn.textContent = "展开配置";
      }}
    }}

    function toggleAdvanced() {{
      const isHidden = elements.advancedConfigFields.style.display === "none";
      if (isHidden) {{
        elements.advancedConfigFields.style.display = "grid";
        elements.advancedArrow.textContent = "➖";
      }} else {{
        elements.advancedConfigFields.style.display = "none";
        elements.advancedArrow.textContent = "➕";
      }}
    }}

    async function saveConfig() {{
      showError("");
      elements.saveConfig.disabled = true;
      elements.saveConfig.textContent = "保存中...";
      try {{
        const payload = {{
          clientId: elements.configClientId.value,
          tenant: elements.configTenant.value,
          optionalCredential: elements.configClientSecret.value,
          scope: elements.configScope.value,
          refreshToken: elements.configRefreshToken.value
        }};
        const data = await api("/api/config", {{
          method: "POST",
          body: JSON.stringify(payload)
        }});
        await checkStatus();
      }} catch (error) {{
        showError(error.message);
      }} finally {{
        elements.saveConfig.disabled = false;
        elements.saveConfig.textContent = "保存配置";
      }}
    }}

    async function loadMessages() {{
      showError("");
      elements.loadMessages.disabled = true;
      elements.loadMessages.textContent = "读取中...";
      try {{
        const data = await api("/api/messages", {{
          method: "POST",
          body: JSON.stringify({{
            folder: elements.folder.value,
            top: elements.top.value,
            pages: elements.pages.value,
            unreadOnly: elements.unreadOnly.checked,
            includeBody: elements.includeBody.checked
          }})
        }});
        state.messages = data.messages || [];
        state.viewedIds = new Set();
        state.activeIndex = state.messages.length ? 0 : -1;
        markViewed(state.activeIndex);
        renderList();
        renderDetail();
      }} catch (error) {{
        showError(error.message);
      }} finally {{
        elements.loadMessages.disabled = false;
        elements.loadMessages.textContent = "读取邮件列表";
      }}
    }}

    function renderList() {{
      elements.messageList.replaceChildren();
      if (!state.messages.length) {{
        const empty = document.createElement("div");
        empty.className = "detail-empty";
        empty.textContent = "没有读取到邮件。";
        elements.messageList.appendChild(empty);
        return;
      }}
      state.messages.forEach((message, index) => {{
        const button = document.createElement("button");
        button.type = "button";
        button.className = `message-item ${{isUnread(message, index) ? "unread" : ""}} ${{index === state.activeIndex ? "active" : ""}}`;
        button.addEventListener("click", () => {{
          state.activeIndex = index;
          markViewed(index);
          renderList();
          renderDetail();
        }});
        const subject = document.createElement("div");
        subject.className = "subject";
        subject.textContent = message.subject || "(no subject)";
        const meta = document.createElement("div");
        meta.className = "meta-row";
        const time = document.createElement("span");
        time.className = "time";
        time.textContent = formatUtc8DateTime(message.receivedDateTime);
        const sender = document.createElement("span");
        sender.className = "sender";
        sender.textContent = message.from || "发件人未知";
        meta.append(time, sender);
        const preview = document.createElement("div");
        preview.className = "preview";
        preview.textContent = message.bodyPreview || "";
        button.append(subject, meta, preview);
        elements.messageList.appendChild(button);
      }});
    }}

    function renderDetail() {{
      elements.detail.replaceChildren();
      const message = state.messages[state.activeIndex];
      if (!message) {{
        const empty = document.createElement("div");
        empty.className = "detail-empty";
        empty.textContent = "读取邮件后，在左侧选择一封查看详情。";
        elements.detail.appendChild(empty);
        return;
      }}
      const title = document.createElement("h1");
      title.textContent = message.subject || "(no subject)";
      const meta = document.createElement("div");
      meta.className = "detail-meta";
      const time = document.createElement("div");
      time.className = "time";
      time.textContent = formatUtc8DateTime(message.receivedDateTime);
      const sender = document.createElement("div");
      sender.textContent = message.from || "发件人未知";
      const status = document.createElement("div");
      status.textContent = readStatusText(message, state.activeIndex);
      meta.append(time, sender, status);
      const actions = document.createElement("div");
      actions.className = "row-wrap";
      actions.style.marginTop = "12px";
      if (message.webLink && message.webLink.startsWith("https://")) {{
        const link = document.createElement("a");
        link.href = message.webLink;
        link.target = "_blank";
        link.rel = "noreferrer";
        link.textContent = "在 Outlook 打开";
        link.className = "badge";
        actions.appendChild(link);
      }}
      const body = document.createElement("div");
      body.className = "detail-body";
      body.textContent = message.body || message.bodyPreview || "没有正文内容。勾选“读取完整正文”后重新读取可查看详情正文。";
      elements.detail.append(title, meta, actions, body);
    }}

    elements.toggleConfigBtn.addEventListener("click", toggleConfig);
    elements.toggleAdvancedBtn.addEventListener("click", toggleAdvanced);
    elements.saveConfig.addEventListener("click", saveConfig);
    elements.loadMessages.addEventListener("click", loadMessages);
    checkStatus();
  </script>
</body>
</html>"""


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Local web GUI for Microsoft Graph Mail Reader.")
    parser.add_argument("--env", default=".env", help="配置文件路径，默认 .env")
    parser.add_argument("--cache-file", default=None, help="refresh token 缓存路径")
    parser.add_argument("--host", default=DEFAULT_HOST, help="监听地址，默认 127.0.0.1")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="监听端口，默认 8765；传 0 表示自动选择空闲端口")
    parser.add_argument("--open", action="store_true", help="启动后自动打开浏览器")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    env_file = Path(args.env).expanduser().resolve()
    cache_file = Path(args.cache_file).expanduser().resolve() if args.cache_file else None
    if args.host not in {"127.0.0.1", "localhost"}:
        print("错误: GUI 默认只允许绑定 127.0.0.1 或 localhost", file=sys.stderr)
        return 2
    if args.port != 0 and (args.port < 1024 or args.port > 65535):
        print("错误: --port 必须是 0，或在 1024 到 65535 之间", file=sys.stderr)
        return 2

    server = MailGuiServer((args.host, args.port), MailGuiHandler, env_file, cache_file)
    actual_host, actual_port = server.server_address[:2]
    url = f"http://{actual_host}:{actual_port}/"
    print(f"Microsoft Mail Reader GUI: {url}")
    print(f"Env file: {env_file}")
    print("Press Ctrl+C to stop.")
    if args.open:
        open_browser(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping.")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
