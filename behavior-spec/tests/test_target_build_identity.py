import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from verify_target_build_identity import verify_target_build_identity


class TargetBuildIdentityTests(unittest.TestCase):
    def server(self, payload, status=200, content_type="application/json", redirect=None, cache_control="no-store"):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if redirect:
                    self.send_response(302)
                    self.send_header("Location", redirect)
                    self.end_headers()
                    return
                raw=json.dumps(payload).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type",content_type)
                if cache_control is not None:
                    self.send_header("Cache-Control",cache_control)
                self.send_header("Content-Length",str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def log_message(self,format,*args):
                return
        server=ThreadingHTTPServer(("127.0.0.1",0),Handler)
        thread=threading.Thread(target=server.serve_forever,daemon=True)
        thread.start()
        return server,thread,f"http://127.0.0.1:{server.server_port}"

    def payload(self):
        return {
            "schema_version":"1.0.0",
            "variant":"java",
            "build_ref":"sha256:"+"a"*64,
            "environment_id":"isolated-staging-01"
        }

    def verify(self,url):
        return verify_target_build_identity(
            url,"java","sha256:"+"a"*64,"isolated-staging-01",timeout=3
        )

    def test_accepts_exact_runtime_identity_and_returns_digest_only(self):
        server,thread,url=self.server(self.payload())
        try:
            report=self.verify(url)
            self.assertTrue(report["verified"])
            self.assertEqual(report["variant"],"java")
            self.assertEqual(report["build_ref"],"sha256:"+"a"*64)
            self.assertEqual(report["environment_id"],"isolated-staging-01")
            self.assertEqual(len(report["identity_sha256"]),64)
            self.assertNotIn("response_body",report)
        finally:
            server.shutdown();server.server_close();thread.join(timeout=3)

    def test_rejects_mutable_build_tags_as_expected_identity(self):
        server,thread,url=self.server(self.payload())
        try:
            with self.assertRaisesRegex(ValueError,"full Git commit SHA or sha256 image digest"):
                verify_target_build_identity(url,"java","release-2026.11.29","isolated-staging-01",timeout=3)
        finally:
            server.shutdown();server.server_close();thread.join(timeout=3)

    def test_rejects_cacheable_runtime_identity_responses(self):
        server,thread,url=self.server(self.payload(),cache_control="public, max-age=300")
        try:
            with self.assertRaisesRegex(ValueError,"Cache-Control: no-store"):
                self.verify(url)
        finally:
            server.shutdown();server.server_close();thread.join(timeout=3)

    def test_rejects_mismatched_deployed_build_ref(self):
        payload=self.payload();payload["build_ref"]="java-old-build"
        server,thread,url=self.server(payload)
        try:
            with self.assertRaisesRegex(ValueError,"build_ref does not match"):
                self.verify(url)
        finally:
            server.shutdown();server.server_close();thread.join(timeout=3)

    def test_rejects_mismatched_environment_and_variant(self):
        for field,value in (("environment_id","production"),("variant","go")):
            with self.subTest(field=field):
                payload=self.payload();payload[field]=value
                server,thread,url=self.server(payload)
                try:
                    with self.assertRaises(ValueError):
                        self.verify(url)
                finally:
                    server.shutdown();server.server_close();thread.join(timeout=3)

    def test_rejects_extra_fields_that_could_leak_service_metadata(self):
        payload=self.payload();payload["database_host"]="db.internal"
        server,thread,url=self.server(payload)
        try:
            with self.assertRaisesRegex(ValueError,"only the four required fields"):
                self.verify(url)
        finally:
            server.shutdown();server.server_close();thread.join(timeout=3)

    def test_rejects_non_json_and_oversized_identity_responses(self):
        server,thread,url=self.server(self.payload(),content_type="text/plain")
        try:
            with self.assertRaisesRegex(ValueError,"application/json"):
                self.verify(url)
        finally:
            server.shutdown();server.server_close();thread.join(timeout=3)

        class LargeHandler(BaseHTTPRequestHandler):
            def do_GET(self):
                raw=b" "*(8193)
                self.send_response(200)
                self.send_header("Content-Type","application/json")
                self.send_header("Cache-Control","no-store")
                self.send_header("Content-Length",str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
            def log_message(self,format,*args):
                return
        large=ThreadingHTTPServer(("127.0.0.1",0),LargeHandler)
        large_thread=threading.Thread(target=large.serve_forever,daemon=True)
        large_thread.start()
        try:
            with self.assertRaisesRegex(ValueError,"exceeds 8192"):
                self.verify(f"http://127.0.0.1:{large.server_port}")
        finally:
            large.shutdown();large.server_close();large_thread.join(timeout=3)

    def test_refuses_redirects(self):
        server,thread,url=self.server(self.payload(),redirect="https://example.invalid/redirect")
        try:
            with self.assertRaises(ValueError):
                self.verify(url)
        finally:
            server.shutdown();server.server_close();thread.join(timeout=3)


if __name__ == "__main__":
    unittest.main()
