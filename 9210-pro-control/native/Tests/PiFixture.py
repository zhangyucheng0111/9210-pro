"""Run the Swift checks with the installed Pi and a loopback-only fake provider."""
import json
import os
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        if self.path != "/v1/chat/completions" or self.headers.get("Authorization") != "Bearer local-fixture":
            self.send_error(403)
            return
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        tools = {t["function"]["name"] for t in body.get("tools", [])}
        messages = body["messages"]
        calls = [m for m in messages if m["role"] == "tool"]
        users = [m for m in messages if m["role"] == "user"]
        assert tools in (set(), {"studio_steps", "studio_preview_steps", "studio_question"},
                         {"studio_catalog", "studio_read", "studio_preview", "studio_question"})
        assert body["stream"] and len(calls) <= 4
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def send(delta, finish=None):
            event = dict(id="chatcmpl-local", object="chat.completion.chunk", model="test",
                         created=int(time.time()), choices=[dict(index=0, delta=delta, finish_reason=finish)])
            self.wfile.write(b"data: " + json.dumps(event).encode() + b"\n\n")
            self.wfile.flush()

        def call(name, **args):
            invoked = dict(index=0, id=f"call_{len(calls)}", type="function",
                           function=dict(name=name, arguments=json.dumps(args, ensure_ascii=False)))
            send(dict(role="assistant", tool_calls=[invoked]))
            send({}, "tool_calls")

        def reply(text):
            send(dict(role="assistant", content=text[:2]))
            send(dict(content=text[2:]))
            send({}, "stop")

        if not tools:
            reply("聊天完成")
        elif "studio_steps" in tools and "验证吹样字段" in json.dumps(users, ensure_ascii=False):
            assert "pre_blow_wait_s" in json.dumps(messages[0])
            if not calls:
                call("studio_steps")
            elif len(calls) == 1:
                assert "blowout" in json.dumps(calls[-1])
                call("studio_preview_steps", edits=[
                    dict(op="set", rows=[1], values={"blowout": 2, "pre_blow_wait_s": 0.5}),
                    dict(op="set", rows=[2], children=[1], values={"blowout": 1}),
                    dict(op="motion", values={"BlowSpeed": {"speed": 32}})])
            else:
                reply("参数预览完成")
        elif "studio_steps" in tools:
            if not calls:
                call("studio_steps")
            elif len(calls) == 1:
                call("studio_preview_steps", edits=[dict(op="set", rows=[2], values={"wait_time": 6})])
            else:
                reply("预览完成")
        elif not calls:
            call("studio_catalog")
        elif len(calls) == 1:
            call("studio_read", refs=["P1"])
        elif len(calls) == 2:
            call("studio_preview", plans=[dict(op="copy", source="P1", name="测试副本")])
        elif len(users) == 1:
            reply("已生成测试副本草稿。")
        elif len(calls) == 3:
            call("studio_question", question="你要继续吗？", choices=["继续", "停止"])
        elif len(users) == 2:
            reply("请选择。")
        else:
            reply("查阅中 <tool_call_1234><function=read>...</function></tool_call_1234>")
        self.wfile.write(b"data: [DONE]\n\n")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as path, ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        provider = dict(baseUrl=f"http://127.0.0.1:{server.server_port}/v1",
                        api="openai-completions", apiKey="local-fixture",
                        models=[dict(id="test", contextWindow=65536, maxTokens=4096)])
        settings = dict(defaultProvider="localfixture", defaultModel="test", retry={"enabled": False})
        (Path(path) / "models.json").write_text(json.dumps({"providers": {"localfixture": provider}}))
        (Path(path) / "settings.json").write_text(json.dumps(settings))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run(["bash", "test-ai.sh"], check=True, cwd=Path(__file__).resolve().parents[1],
                           env=dict(os.environ, STUDIO_PI_TEST_DIRECTORY=path, TEST_KEYCHAIN="0"))
        finally:
            server.shutdown()
