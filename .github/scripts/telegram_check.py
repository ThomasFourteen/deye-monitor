"""Telegram self-test for the setup: is the token valid, can the bot write to the configured chat,
and are the pending messages really coming from that chat?

Prints verdicts only. The token, chat ids, usernames and message texts never reach the log:
Actions logs of a public repository are readable by anyone.
"""
import json
import os
import sys
import urllib.error
import urllib.request


def call(token, method, **params):
    try:
        req = urllib.request.Request(f"https://api.telegram.org/bot{token}/{method}",
                                     data=json.dumps(params).encode(),
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=20) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as exc:  # Telegram explains the error in the body
        try:
            return json.load(exc)
        except Exception:
            return {"ok": False, "description": f"HTTP {exc.code}"}
    except Exception as exc:  # the exception text may contain the URL with the token
        return {"ok": False, "description": type(exc).__name__}


def main(env=os.environ, call=call, out=print):
    raw_token, raw_chat = env.get("TELEGRAM_BOT_TOKEN", ""), env.get("TELEGRAM_CHAT_ID", "")
    token, chat = raw_token.strip(), raw_chat.strip()
    problems = 0

    if not token:
        out("Token: MISSING - add the TELEGRAM_BOT_TOKEN secret")
        return 1
    if raw_token != token or " " in token:
        out("Token: has spaces or line breaks around or inside it - re-enter the secret")
        problems += 1
    if ":" not in token:
        out("Token: does not look like a bot token (no colon) - copy it again from @BotFather")
        problems += 1

    me = call(token, "getMe")
    if me.get("ok"):
        out("Token: OK (Telegram accepts it)")
    else:
        out(f"Token: REJECTED by Telegram - {me.get('description')}")
        return 1

    if not chat:
        out("Chat id: MISSING - add the TELEGRAM_CHAT_ID secret")
        return 1
    if not chat.lstrip("-").isdigit():
        out("Chat id: must be digits only - re-enter the TELEGRAM_CHAT_ID secret")
        return 1
    out("Chat id: digits only, OK")

    hook = call(token, "getWebhookInfo")
    if hook.get("ok") and (hook.get("result") or {}).get("url"):
        out("Webhook: SET - the bot cannot read commands by polling while a webhook is set")
        problems += 1
    else:
        out("Webhook: not set, OK")

    upd = call(token, "getUpdates", timeout=0, allowed_updates=["message"])
    if upd.get("ok"):
        mine = other = commands = plain = 0
        for u in upd.get("result") or []:
            msg = u.get("message") or {}
            if str((msg.get("chat") or {}).get("id")) == chat:
                mine += 1
                if str(msg.get("text") or "").startswith("/"):
                    commands += 1
                else:
                    plain += 1
            else:
                other += 1
        out(f"Pending messages: {mine} from the configured chat "
            f"({commands} commands starting with '/', {plain} other), {other} from OTHER chats")
        if other and not mine:
            out("-> messages arrive from a chat whose id differs from TELEGRAM_CHAT_ID: the id is wrong")
            problems += 1
        if plain and not commands:
            out("-> the bot only answers commands that start with a slash, e.g. /status")
    else:
        out(f"Pending messages: could not read - {upd.get('description')}")
        problems += 1

    sent = call(token, "sendMessage", chat_id=int(chat),
                text="✅ Перевірка: бот може писати в цей чат")
    if sent.get("ok"):
        out("Send test: OK - a test message was delivered to the configured chat")
    else:
        out(f"Send test: FAILED - {sent.get('description')}")
        out("-> 'chat not found' means a wrong id, or Start was never pressed in this bot")
        problems += 1

    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
