import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = sys.argv[2]
TEXT = ["```lua\n", "local x", " = 2\n", "return x\n", "```"]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        # Copilot token exchange: `gho_short` gets a token that is already near expiry.
        auth = self.headers.get("Authorization", "")
        with open(LOG, "a") as f:
            f.write(json.dumps({"path": self.path, "headers": dict(self.headers)}) + "\n")
        if not auth.startswith("token gho_"):
            self.send_response(401)
            self.end_headers()
            self.wfile.write(json.dumps({"message": "Bad credentials", "auth": auth}).encode())
            return
        if auth.endswith("gho_hang"):
            time.sleep(5)
            return
        ttl = 30 if auth.endswith("gho_short") else 1800
        body = {
            "token": "tid=copilot-" + auth.split()[-1],
            "expires_at": int(time.time()) + ttl,
            "refresh_in": ttl - 300,
            "endpoints": {"api": f"http://127.0.0.1:{self.server.server_port}/copilot"},
        }
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        with open(LOG, "a") as f:
            f.write(json.dumps({"path": self.path, "headers": dict(self.headers), "body": body}) + "\n")
        instruction = body["messages"][-1]["content"]
        if instruction.endswith("REJECT"):
            self.send_response(401)
            self.end_headers()
            self.wfile.write(json.dumps({"error": self.headers.get("Authorization")}).encode())
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        if instruction.endswith("HANG"):
            time.sleep(5)
            return
        openai = self.path.endswith("/chat/completions")
        slow = instruction.endswith("SLOW")
        parts = [] if instruction.endswith("EMPTY") else TEXT * (200 if slow else 1)
        for piece in parts:
            if openai:
                event = {"choices": [{"delta": {"content": piece}}]}
                lines = f"data: {json.dumps(event)}\n\n"
            else:
                event = {"type": "content_block_delta", "delta": {"type": "text_delta", "text": piece}}
                lines = f"event: content_block_delta\r\ndata: {json.dumps(event)}\r\n\r\n"
            raw = lines.encode()
            # Split events mid-line to exercise partial-chunk buffering.
            for part in (raw[:7], raw[7:]):
                self.wfile.write(part)
                self.wfile.flush()
                time.sleep(0.01 if not slow else 0.05)
        if instruction.endswith("TRUNCATED"):
            return
        if instruction.endswith("LIMIT"):
            event = (
                {"choices": [{"finish_reason": "length"}]} if openai
                else {"type": "message_delta", "delta": {"stop_reason": "max_tokens"}}
            )
            self.wfile.write(f"data: {json.dumps(event)}\n\n".encode())
        if instruction.endswith("REFUSAL"):
            self.wfile.write(b'data: {"choices":[{"delta":{"refusal":"Declined"}}]}\n\n')
        if instruction.endswith("INVALID"):
            self.wfile.write(b"data: {bad json}\n\n")
        if instruction.endswith("API_ERROR"):
            self.wfile.write(b'data: {"error":{"message":"Busy"}}\n\n')
        if instruction.endswith("BAD_DELTA"):
            event = (
                {"choices": [{"delta": " extra"}]} if openai
                else {"type": "content_block_delta", "delta": {"type": "text_delta", "text": None}}
            )
            self.wfile.write(f"data: {json.dumps(event)}\n\n".encode())
        if instruction.endswith("WRONG_END"):
            self.wfile.write(b"data: [DONE]\n\n")
            return
        if instruction.endswith("WITH_USAGE"):
            self.wfile.write(b'data: {"choices":[{"delta":{"content":"!"},"finish_reason":"stop"}]}\n\n')
            self.wfile.write(b'data: {"choices":[],"usage":{"total_tokens":12}}\n\n')
        if openai:
            self.wfile.write(b"data: [DONE]\n\n")
        else:
            self.wfile.write(b'data: {"type":"message_stop"}\n\n')
        if instruction.endswith("AFTER_END"):
            self.wfile.write(lines.encode())


server = ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler)
print(server.server_port, flush=True)
server.serve_forever()
