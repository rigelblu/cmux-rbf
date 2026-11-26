#!/usr/bin/env python3
"""A11a differential: recorded Claude hook payloads for AskUserQuestion and ExitPlanMode through two CLI binaries
against a recording socket; diff everything the CLI did (socket lines, stdout, exit status, session record).
usage: a11a.py <label-a>=<cli-a> <label-b>=<cli-b> <outdir>   (run with python3 -I)"""
import json, os, re, shutil, socket, subprocess, sys, tempfile, threading, time

WS = "11111111-1111-1111-1111-111111111111"
SF = "22222222-2222-2222-2222-222222222222"
TOOLS = {
    "AskUserQuestion": {"questions": [{"question": "Which color?", "header": "Color",
                                       "options": [{"label": "Red"}, {"label": "Blue"}]}]},
    "ExitPlanMode": {"plan": "# Plan: echo hi\n\n## Step\n1. Run echo hi"},
}
MODES = ["auto", "default", "bypassPermissions"]

class Server:
    def __init__(self, path):
        self.path = path
        self.lines = []
        self.lock = threading.Lock()
        if os.path.exists(path): os.unlink(path)
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.bind(path); self.sock.listen(32)
        self.stop = False
        threading.Thread(target=self.accept, daemon=True).start()
    def accept(self):
        while not self.stop:
            try: c, _ = self.sock.accept()
            except OSError: return
            threading.Thread(target=self.serve, args=(c,), daemon=True).start()
    def serve(self, c):
        buf = b""
        try:
            while True:
                data = c.recv(65536)
                if not data: return
                buf += data
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    text = line.decode("utf8", "replace")
                    with self.lock: self.lines.append(text)
                    c.sendall((self.reply(text) + "\n").encode())
        except OSError:
            return
        finally:
            c.close()
    def reply(self, text):
        try: obj = json.loads(text)
        except Exception: return "OK"
        if not isinstance(obj, dict): return "OK"
        rid, method = obj.get("id"), obj.get("method")
        if rid is None or method is None:
            return json.dumps({"id": obj.get("id", "unknown"), "ok": False,
                               "error": {"code": "malformed_request", "message": "invalid or non-JSON payload", "raw": text}})
        ok = lambda r: json.dumps({"id": rid, "ok": True, "result": r})
        if method == "surface.list": return ok({"surfaces": [{"id": SF, "ref": "surface:1", "index": 1, "focused": True}]})
        if method == "feed.push": return ok({})
        # cm-142.1 (diag-b, 2026-11-23): upstream's Feed resolves its target and passes the hook barrier before a blocking
        # card; unanswered, the CLI drops the card and the next PostToolUse resolves nothing, which hides in the diff.
        if method == "agent.resolve_delivery_target": return ok({"source": "surface", "workspace_id": WS, "surface_id": SF})
        if method == "agent.hook.barrier": return ok({})
        if method == "surface.resume.set": return ok({"resume_binding": {}})
        if method == "surface.resume.clear": return ok({"cleared": True})
        return json.dumps({"id": rid, "ok": False, "error": {"code": "unrecognized_method", "message": "unexpected method: " + method}})
    def snapshot(self):
        with self.lock: return list(self.lines)

def canon_value(v, root, sock):
    if isinstance(v, dict): return {k: canon_value(x, root, sock) for k, x in v.items()}
    if isinstance(v, list): return [canon_value(x, root, sock) for x in v]
    if isinstance(v, str):
        t = v.strip()
        if t[:1] in "{[" and t[-1:] in "}]":
            try: return canon_value(json.loads(t), root, sock)
            except Exception: pass
        return v.replace(root, "<ROOT>").replace(sock, "<SOCK>").replace(os.path.basename(root), "<ROOTNAME>")
    return v

def canon_line(line, root, sock):
    for prefix in ("agent_journal_append ",):
        if line.startswith(prefix):
            try: return prefix + json.dumps(canon_value(json.loads(line[len(prefix):]), root, sock), sort_keys=True)
            except Exception: pass
    if line[:1] == "{":
        try: return json.dumps(canon_value(json.loads(line), root, sock), sort_keys=True)
        except Exception: pass
    return line.replace(root, "<ROOT>").replace(sock, "<SOCK>").replace(os.path.basename(root), "<ROOTNAME>")

def canon_text(t, root, sock):
    return t.replace(root, "<ROOT>").replace(sock, "<SOCK>").replace(os.path.basename(root), "<ROOTNAME>")

def run_scenario(cli, tool, mode, outdir_label):
    root = tempfile.mkdtemp(prefix="a11a-", dir="/private/tmp")
    sockpath = os.path.join(root, "s")
    srv = Server(sockpath)
    env = {"HOME": root, "CFFIXED_USER_HOME": root, "PWD": root, "TMPDIR": root,
           "XDG_CONFIG_HOME": root + "/.config", "CLAUDE_CONFIG_DIR": root + "/.claude",
           "CMUX_AGENT_JOURNAL_DEAD_LETTER_PATH": root + "/dead-letter.jsonl",
           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CMUX_SOCKET_PATH": sockpath,
           "CMUX_WORKSPACE_ID": WS, "CMUX_SURFACE_ID": SF,
           "CMUX_CLAUDE_HOOK_STATE_PATH": root + "/claude-hook-sessions.json",
           "CMUX_AGENT_HOOK_STATE_DIR": root,
           "CMUX_CLI_SENTRY_DISABLED": "1", "CMUX_CLAUDE_HOOK_SENTRY_DISABLED": "1"}
    if outdir_label in os.environ.get("A11A_STAMP_LABELS", "").split(","):  # control: the harness must see a stamp
        env["CMUX_AGENT_TOOL_MEANS"] = os.environ.get("A11A_STAMP", "question")
    if outdir_label in os.environ.get("A11A_ROW_LABELS", "").split(","):  # control: the harness must see a file row
        os.makedirs(root + "/.config/cmux", exist_ok=True)
        open(root + "/.config/cmux/cmux.json", "w").write(json.dumps({"agentEvents": [{"agent": "claude", "tool": tool, "means": "plan-review" if tool == "AskUserQuestion" else "question"}]}))
    sid = "s-%s-%s" % (tool, mode)
    base = {"session_id": sid, "cwd": root, "permission_mode": mode, "tool_name": tool, "tool_use_id": "toolu_1"}
    steps = [
        ("session-start", ["hooks", "claude", "session-start"], {"hook_event_name": "SessionStart", "source": "startup"}),
        ("pre-tool-use", ["hooks", "claude", "pre-tool-use"], {"hook_event_name": "PreToolUse", "tool_input": TOOLS[tool]}),
        ("permission-request", ["hooks", "feed", "--source", "claude"], {"hook_event_name": "PermissionRequest", "tool_input": TOOLS[tool]}),
        ("notification", ["hooks", "claude", "notification"], {"hook_event_name": "Notification", "notification_type": "permission_prompt",
                          "message": "Claude needs your permission to use " + tool}),
        ("post-tool-use-feed", ["hooks", "feed", "--source", "claude"], {"hook_event_name": "PostToolUse", "tool_input": TOOLS[tool], "tool_response": {"ok": True}}),
        ("post-tool-use", ["hooks", "claude", "post-tool-use"], {"hook_event_name": "PostToolUse", "tool_input": TOOLS[tool], "tool_response": {"ok": True}}),
        ("notification-late", ["hooks", "claude", "notification"], {"hook_event_name": "Notification", "notification_type": "permission_prompt",
                          "message": "Claude needs your permission to use " + tool}),
    ]
    record = []
    for name, argv, extra in steps:
        before = len(srv.snapshot())
        payload = dict(base); payload.update(extra)
        t0 = time.time()
        p = subprocess.run([cli] + argv, input=json.dumps(payload).encode(), env=env, cwd=root,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
        record.append({"step": name, "argv": argv, "status": p.returncode,
                       "stdout": canon_text(p.stdout.decode("utf8", "replace"), root, sockpath),
                       "stderr": canon_text(p.stderr.decode("utf8", "replace"), root, sockpath),
                       "socket": [canon_line(l, root, sockpath) for l in srv.snapshot()[before:]]})
        time.sleep(0.05)
    sess = {}
    try: sess = json.load(open(root + "/claude-hook-sessions.json"))
    except Exception as e: sess = {"error": str(e)}
    srv.stop = True; srv.sock.close()
    text = json.dumps({"steps": record, "session": canon_value(sess, root, sockpath)}, sort_keys=True, indent=1)
    shutil.rmtree(root, ignore_errors=True)
    return text

def normalize(text):
    text = re.sub(r'(?i)(?<![0-9a-f-])[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?![0-9a-f-])',
                  lambda m: m.group(0) if m.group(0).upper() in (WS.upper(), SF.upper()) else "<UUID>", text)
    text = re.sub(r'(wait_timeout_seconds\\*": )1[01][0-9]\.[0-9]+', r'\1<WAIT>', text)
    text = re.sub(r'(?<![0-9.])1[0-9]{12}(?![0-9])', "<MS>", text)
    text = re.sub(r'(?<![0-9.])(1[0-9]{9}|7[0-9]{8})\.[0-9]+', "<T>", text)
    text = re.sub(r'\\"(updatedAt|startedAt|createdAt|lastSeenAt|timestamp)\\":\s*[0-9.e+]+', r'\\"\1\\":<T>', text)
    text = re.sub(r'"(updatedAt|startedAt|createdAt|lastSeenAt|timestamp)": [0-9.e+]+', r'"\1": <T>', text)
    return text

def main():
    (la, ca), (lb, cb) = [a.split("=", 1) for a in sys.argv[1:3]]
    out = sys.argv[3]; os.makedirs(out, exist_ok=True)
    diffs = 0; total = 0
    for tool in TOOLS:
        for mode in MODES:
            ta = normalize(run_scenario(ca, tool, mode, la)); tb = normalize(run_scenario(cb, tool, mode, lb))
            name = "%s-%s" % (tool, mode)
            open("%s/%s.%s.json" % (out, name, la), "w").write(ta)
            open("%s/%s.%s.json" % (out, name, lb), "w").write(tb)
            total += 1
            same = ta == tb
            diffs += 0 if same else 1
            print("%-36s %s  (%d bytes, socket lines a=%d b=%d)" % (name, "IDENTICAL" if same else "DIFFERENT", len(ta),
                  ta.count('"socket"'), tb.count('"socket"')))
    print("scenarios=%d different=%d" % (total, diffs))
    sys.exit(1 if diffs else 0)
main()
