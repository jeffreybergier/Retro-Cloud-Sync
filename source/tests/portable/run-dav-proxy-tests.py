#!/usr/bin/env python3
"""Offline TLS/DAV interoperability and security regressions.

Optional --host runs the same production C listener on an explicitly selected
Mac below ~/Desktop; SSH forwards the synthetic HTTPS upstream and local client.
No native accounts, live credentials, Contacts stores, or iCloud are accessed.
"""
import argparse
import base64
import gzip
import http.client
import http.server
import os
from pathlib import Path
import shlex
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as ET

LOCAL = "Basic " + base64.b64encode(b"rcloud:local-secret-0123456789").decode()
UPSTREAM = "Basic " + base64.b64encode(b"synthetic:upstream-secret").decode()
CARD = b"BEGIN:VCARD\r\nVERSION:3.0\r\nUID:offline-test\r\nFN:Synthetic\r\nX-UNKNOWN;P=unchanged:opaque\r\nEND:VCARD\r\n"
EVENT = b"BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:offline-event\r\nEXDATE:20260101T120000Z\r\nATTENDEE;RSVP=TRUE:mailto:synthetic@example.invalid\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
records = []
record_lock = threading.Lock()
resource = CARD
upstream_port = 0


def run(*args, **kwargs):
    return subprocess.run(*args, check=True, **kwargs)


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Upstream(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
            # The TLS rejection cases deliberately abandon the connection.
            pass

    def respond(self, status, body=b"", **headers):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close, X-Upstream-Hop")
        self.send_header("X-Upstream-Hop", "must-not-escape")
        for key, value in headers.items():
            self.send_header(key.replace("_", "-"), value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
        self.close_connection = True

    def handle_dav(self):
        global resource
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        with record_lock:
            records.append((self.command, self.path, dict(self.headers), body))
        if self.headers.get("Authorization") != UPSTREAM:
            self.respond(401)
            return
        if self.path == "/lost-write":
            self.connection.shutdown(socket.SHUT_RDWR)
            self.close_connection = True
            return
        if self.path == "/redirect":
            self.respond(307, Location=f"https://localhost:{upstream_port}/resource")
            return
        if self.path == "/hostile":
            self.respond(307, Location="https://credentials-must-not-go.invalid/resource")
            return
        if self.path == "/bad-auth":
            self.respond(401, WWW_Authenticate='Basic realm="upstream"')
            return
        if self.path in ("/forbidden", "/gone", "/conflict"):
            self.respond({"/forbidden": 403, "/gone": 404, "/conflict": 412}[self.path])
            return
        if self.path == "/bad-xml":
            self.respond(207, b"<broken", Content_Type="application/xml")
            return
        if self.path == "/entity":
            self.respond(207, b"<!DOCTYPE x [<!ENTITY e SYSTEM 'file:///etc/passwd'>]><x>&e;</x>", Content_Type="application/xml")
            return
        if self.command in ("PROPFIND", "REPORT") or self.path == "/gzip":
            xml = (f'<D:multistatus xmlns:D="DAV:"><D:response>'
                   f'<D:href>https://localhost:{upstream_port}/resource</D:href>'
                   '<D:propstat><D:prop><D:current-user-principal><D:href>/principal/</D:href>'
                   '</D:current-user-principal><D:sync-token>https://opaque.invalid/token</D:sync-token>'
                   '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
                   '</D:response></D:multistatus>').encode()
            if self.path == "/gzip":
                self.respond(207, gzip.compress(xml), Content_Type="application/xml", Content_Encoding="gzip")
            else:
                self.respond(207, xml, Content_Type="application/xml", ETag='"collection-etag"')
            return
        if self.command in ("GET", "HEAD"):
            self.respond(200, resource, Content_Type="text/vcard", ETag='"resource-etag"',
                         Schedule_Tag='"schedule-etag"')
        elif self.command == "OPTIONS":
            self.respond(200, DAV="1, 2, calendar-access, calendar-schedule, addressbook", Allow="GET, PUT, PROPFIND, REPORT")
        elif self.command == "PUT":
            if self.headers.get("If-Match") == '"stale"':
                self.respond(412)
            else:
                resource = body
                self.respond(201, ETag='"new-etag"', Location=f"https://localhost:{upstream_port}/resource")
        elif self.command in ("MOVE", "COPY"):
            self.respond(201, Location=self.headers.get("Destination", "/resource"))
        elif self.command == "DELETE":
            self.respond(204)
        else:
            self.respond(200, body, Content_Type=self.headers.get("Content-Type", "text/calendar"))

    do_GET = do_HEAD = do_OPTIONS = do_PROPFIND = do_REPORT = handle_dav
    do_PUT = do_DELETE = do_MOVE = do_COPY = do_POST = handle_dav
    do_PROPPATCH = do_MKCOL = do_MKCALENDAR = do_ACL = handle_dav


def main():
    global upstream_port
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("--host")
    args = parser.parse_args()
    binary = args.binary.resolve()
    tunnels = []
    process = None
    remote_pid = None
    remote_root = None
    server = None
    with tempfile.TemporaryDirectory(prefix="dav-fixture-", dir=binary.parent) as temp:
        root = Path(temp)
        cert = root / "certificate.pem"
        key = root / "key.pem"
        config = root / "openssl.cnf"
        config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost\nbasicConstraints=critical,CA:TRUE\n"
                          f"[ca]\ndefault_ca=fixture\n[fixture]\ndatabase={root}/index\nserial={root}/serial\nnew_certs_dir={root}\ndefault_md=sha256\npolicy=policy\nx509_extensions=ext\n[policy]\ncommonName=supplied\n")
        quiet = dict(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-config", str(config),
             "-keyout", str(key), "-out", str(cert)], **quiet)
        # Disposable VMs can have old clocks. Issue a synthetic certificate
        # valid across their test dates rather than weakening TLS validation
        # or changing the VM clock. This CA is trusted only by this fixture.
        (root / "index").write_text("")
        (root / "serial").write_text("01\n")
        csr = root / "request.pem"
        run(["openssl", "req", "-new", "-key", str(key), "-config", str(config), "-out", str(csr)], **quiet)
        issued = root / "issued.pem"
        run(["openssl", "ca", "-batch", "-selfsign", "-notext", "-config", str(config), "-keyfile", str(key),
             "-cert", str(cert), "-in", str(csr), "-out", str(issued), "-startdate", "20200101000000Z",
             "-enddate", "20350101000000Z"], **quiet)
        cert.write_bytes(issued.read_bytes())
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Upstream)
        ssl_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ssl_context.minimum_version = ssl.TLSVersion.TLSv1_2
        ssl_context.load_cert_chain(cert, key)
        active_context = [ssl_context]
        ssl_context.set_servername_callback(lambda sock, name, initial: setattr(sock, "context", active_context[0]))
        server.socket = ssl_context.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        upstream_port = server.server_port
        ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
        try:
            executable = str(binary)
            certificate = str(cert)
            if args.host:
                remote_root = "Desktop/RetroCloudDAVTests-" + uuid.uuid4().hex[:12]
                run(ssh + [args.host, f"mkdir -p {remote_root}"])
                run(["scp", "-O", str(binary), f"{args.host}:{remote_root}/DAVProxyTests"])
                run(["scp", "-O", str(cert), f"{args.host}:{remote_root}/certificate.pem"])
                run(ssh + [args.host, f"chmod 700 {remote_root}/DAVProxyTests; {remote_root}/DAVProxyTests"])
                upstream_port = int(subprocess.check_output(ssh + [args.host,
                    "python -c 'import socket; s=socket.socket(); s.bind((\"127.0.0.1\",0)); print(s.getsockname()[1]); s.close()'"], text=True).strip())
                tunnel = subprocess.Popen(ssh + ["-o", "ExitOnForwardFailure=yes", "-N", "-R",
                    f"127.0.0.1:{upstream_port}:127.0.0.1:{server.server_port}", args.host], stderr=subprocess.PIPE)
                tunnels.append(tunnel)
                time.sleep(0.5)
                if tunnel.poll() is not None:
                    raise RuntimeError(tunnel.stderr.read().decode())
                executable = f"{remote_root}/DAVProxyTests"
                certificate = f"{remote_root}/certificate.pem"
                command = ssh + [args.host, "exec " + " ".join(map(shlex.quote,
                    [executable, "--serve", f"https://localhost:{upstream_port}/", certificate]))]
            else:
                run([executable])
                command = [executable, "--serve", f"https://localhost:{upstream_port}/", certificate]
            process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            # The driver emits no secrets; this line identifies only our listener.
            line = process.stdout.readline().strip()
            if not line.startswith("PORT "):
                raise RuntimeError(f"Listener did not start: {line} {process.stderr.read()}")
            proxy_port = int(line.split()[1])
            if len(line.split()) >= 4:
                remote_pid = int(line.split()[3])
            client_port = proxy_port
            if args.host:
                client_port = port()
                tunnel = subprocess.Popen(ssh + ["-o", "ExitOnForwardFailure=yes", "-N", "-L",
                    f"127.0.0.1:{client_port}:127.0.0.1:{proxy_port}", args.host], stderr=subprocess.PIPE)
                tunnels.append(tunnel)
                time.sleep(0.5)
                if tunnel.poll() is not None:
                    raise RuntimeError(tunnel.stderr.read().decode())
            local_origin = f"http://127.0.0.1:{proxy_port}"
            route = f"/dav/localhost:{upstream_port}"

            def request(method, target="/", body=None, headers=None, auth=True, expected=200):
                fields = {"Host": f"127.0.0.1:{proxy_port}"}
                if auth:
                    fields["Authorization"] = LOCAL
                fields.update(headers or {})
                connection = http.client.HTTPConnection("127.0.0.1", client_port, timeout=25)
                connection.request(method, target, body, fields)
                response = connection.getresponse()
                data = response.read()
                result = dict(response.getheaders())
                assert response.status == expected, (method, target, response.status, data)
                assert "X-Upstream-Hop" not in result
                connection.close()
                return result, data

            request("PROPFIND", auth=False, expected=401)
            assert not records, "Unauthenticated request reached upstream"
            request("OPTIONS", headers={"Authorization": "Basic wrong"}, expected=401)
            request("GET", headers={"Origin": "http://example.invalid"}, expected=403)
            request("GET", headers={"Host": "evil.invalid"}, expected=403)
            request("CONNECT", expected=405)
            request("GET", "/dav/evil.invalid/a", expected=403)
            assert not records
            headers, body = request("PROPFIND", body=b'<d:propfind xmlns:d="DAV:"><d:allprop/></d:propfind>',
                                    headers={"Depth": "0", "Content-Type": "application/xml"}, expected=207)
            tree = ET.fromstring(body)
            href = tree.find(".//{DAV:}href").text
            assert href == local_origin + route + "/resource"
            assert tree.find(".//{DAV:}sync-token").text == "https://opaque.invalid/token"
            assert records[-1][2]["Depth"] == "0"
            assert records[-1][2]["Authorization"] == UPSTREAM
            headers, body = request("GET", route + "/resource")
            assert body == CARD and headers["ETag"] == '"resource-etag"'
            assert headers["Schedule-Tag"] == '"schedule-etag"'
            headers, body = request("HEAD", route + "/resource")
            assert not body and int(headers["Content-Length"]) == len(CARD)
            headers, _ = request("OPTIONS")
            assert "calendar-schedule" in headers["DAV"]
            headers, _ = request("PUT", route + "/resource", EVENT,
                {"Content-Type": "text/calendar", "If-Match": '"resource-etag"',
                 "If-Schedule-Tag-Match": '"schedule-etag"', "Connection": "close, X-Hop", "X-Hop": "not-forwarded"}, expected=201)
            assert headers["ETag"] == '"new-etag"'
            assert headers["Location"] == local_origin + route + "/resource"
            assert records[-1][3] == EVENT
            assert records[-1][2]["If-Match"] == '"resource-etag"'
            assert records[-1][2]["If-Schedule-Tag-Match"] == '"schedule-etag"'
            assert "X-Hop" not in records[-1][2]
            request("PUT", route + "/resource", CARD, {"If-Match": '"stale"'}, expected=412)
            request("PUT", route + "/new", CARD, {"If-None-Match": "*"}, expected=201)
            assert records[-1][2]["If-None-Match"] == "*"
            destination = local_origin + route + "/moved"
            request("MOVE", route + "/resource", headers={"Destination": destination,
                "If-Match": '"new-etag"', "Overwrite": "F"}, expected=201)
            assert records[-1][2]["Destination"] == f"https://localhost:{upstream_port}/moved"
            request("DELETE", route + "/moved", headers={"If-Match": '"new-etag"'}, expected=204)
            report = f'<d:report xmlns:d="DAV:"><d:href>{local_origin}{route}/resource</d:href><d:sync-token>https://opaque.invalid/token</d:sync-token></d:report>'.encode()
            request("REPORT", route + "/", report, {"Content-Type": "application/xml"}, expected=207)
            report_tree = ET.fromstring(records[-1][3])
            assert report_tree.find("{DAV:}href").text == f"https://localhost:{upstream_port}/resource"
            assert report_tree.find("{DAV:}sync-token").text == "https://opaque.invalid/token"
            request("POST", route + "/outbox", EVENT, {"Content-Type": "text/calendar", "Originator": "mailto:a@example.invalid", "Recipient": "mailto:b@example.invalid"})
            assert records[-1][3] == EVENT and records[-1][2]["Recipient"] == "mailto:b@example.invalid"
            before = len(records)
            headers, _ = request("GET", route + "/redirect", expected=307)
            assert headers["Location"] == local_origin + route + "/resource"
            assert len(records) == before + 1, "Proxy followed a redirect instead of routing it"
            for target, status in (("hostile", 502), ("bad-auth", 502), ("bad-xml", 502), ("entity", 502),
                                   ("forbidden", 403), ("gone", 404), ("conflict", 412)):
                request("GET", route + "/" + target, expected=status)
            headers, body = request("GET", route + "/gzip", expected=207)
            assert "Content-Encoding" not in headers
            assert ET.fromstring(body).find(".//{DAV:}href").text.startswith(local_origin)
            before = len(records)
            request("PUT", route + "/lost-write", CARD, {"If-Match": '"base"'}, expected=502)
            assert len(records) == before + 1, "Uncertain write was retried"
            before = len(records)
            request("PUT", route + "/resource", CARD, {"If-Match": '"base"', "Connection": "If-Match"}, expected=400)
            assert len(records) == before
            # Decode chunked uploads without changing their resource bytes.
            wire = (f"PUT {route}/resource HTTP/1.1\r\nHost: 127.0.0.1:{proxy_port}\r\nAuthorization: {LOCAL}\r\n"
                    "Transfer-Encoding: chunked\r\nIf-None-Match: *\r\nContent-Type: text/vcard\r\n\r\n").encode()
            with socket.create_connection(("127.0.0.1", client_port), timeout=10) as sock:
                sock.sendall(wire + f"{len(CARD):x}\r\n".encode() + CARD + b"\r\n0\r\n\r\n")
                response = http.client.HTTPResponse(sock)
                response.begin(); response.read(); assert response.status == 201
            assert records[-1][3] == CARD
            check = [executable, "--check", str(proxy_port), certificate]
            if args.host:
                check = ssh + [args.host, " ".join(map(shlex.quote, check))]
            run(check)
            # A trusted issuer with the wrong hostname must still fail TLS.
            wrong_key, wrong_csr, wrong_cert = (root / name for name in ("wrong.key", "wrong.csr", "wrong.pem"))
            with config.open("a") as stream:
                stream.write("[wrong]\nsubjectAltName=DNS:wrong.invalid\nbasicConstraints=critical,CA:FALSE\n")
            run(["openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=wrong.invalid",
                 "-keyout", str(wrong_key), "-out", str(wrong_csr)], **quiet)
            run(["openssl", "ca", "-batch", "-notext", "-config", str(config), "-keyfile", str(key),
                 "-cert", str(cert), "-in", str(wrong_csr), "-out", str(wrong_cert), "-extensions", "wrong",
                 "-startdate", "20200101000000Z", "-enddate", "20350101000000Z"], **quiet)
            wrong_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            wrong_context.load_cert_chain(wrong_cert, wrong_key)
            active_context[0] = wrong_context
            before = len(records)
            request("GET", route + "/resource", expected=502)
            assert len(records) == before, "Request passed hostname verification incorrectly"
            # Also reject an unrelated self-signed certificate for localhost.
            run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-config", str(config),
                 "-keyout", str(wrong_key), "-out", str(wrong_cert)], **quiet)
            untrusted_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            untrusted_context.load_cert_chain(wrong_cert, wrong_key)
            active_context[0] = untrusted_context
            request("GET", route + "/resource", expected=502)
            assert len(records) == before, "Request passed issuer verification incorrectly"
            active_context[0] = ssl_context
            print("PASS: authenticated discovery, URL/XML routing, opaque bodies/tokens, conditional writes, scheduling headers, redirects, compression, framing, errors, TLS issuer/hostname rejection, and no write replay")
            if args.host:
                print(f"Native artifacts retained at {args.host}:~/{remote_root}")
        finally:
            if process and process.poll() is None:
                if args.host and remote_pid:
                    subprocess.run(ssh + [args.host, f"kill -TERM {remote_pid}"], check=False)
                else:
                    process.terminate()
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
                if process.returncode not in (0, -signal.SIGTERM):
                    print("Listener shutdown:", process.returncode, process.stderr.read())
            for tunnel in reversed(tunnels):
                tunnel.terminate()
                try:
                    tunnel.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    tunnel.kill(); tunnel.wait()
            if server:
                server.shutdown(); server.server_close()


if __name__ == "__main__":
    main()
