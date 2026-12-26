import tempfile
import unittest
from hashlib import sha256
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from werkzeug.security import generate_password_hash

from . import access, create_app
from .common import atomic, db


class AccessTests(unittest.TestCase):
    ops = "https://ops.example.test"
    memory = "https://memory.example.test"
    api = "https://api.example.test"
    device = "7a150def-b3bf-4bb0-b5ac-69740c1aaa07"

    def setUp(self):
        temp = self.enterContext(tempfile.TemporaryDirectory())
        self.app = create_app({
            "TESTING": True, "DATABASE": str(Path(temp) / "test.sqlite"),
            "OPS_HOST": urlsplit(self.ops).netloc, "MEMORY_HOST": urlsplit(self.memory).netloc,
            "API_HOST": urlsplit(self.api).netloc,
            **{key: generate_password_hash(value, method="pbkdf2:sha256:1000") for key, value in (
                ("ADMIN_HASH", "ops-test"), ("VISITOR_HASH", "visit-test"), ("PREVIEW_HASH", "preview-test"))},
        })
        self.client = self.app.test_client()

    def login(self, site, credential, **headers):
        kind, field = ("admin", "password") if site == self.ops else ("memory", "passphrase")
        return self.client.post(f"/api/{kind}/login", base_url=site, json={field: credential},
                                headers={"Origin": site, **headers})

    def test_admin_session_logout_and_origin(self):
        self.assertEqual(self.login(self.ops, "ops-test", Origin=self.memory).status_code, 403)
        self.assertEqual(self.login(self.ops, "visit-test").status_code, 401)
        response = self.login(self.ops, "ops-test")
        self.assertEqual(response.json, {"role": "admin"})
        cookie = response.headers["Set-Cookie"]
        for attr in ("__Host-", "Secure", "HttpOnly", "Path=/", "SameSite=Strict"):
            self.assertIn(attr, cookie)
        self.assertNotIn("Domain=", cookie)
        session_path = "/api/admin/session"
        self.assertEqual(self.client.get(session_path, base_url=self.ops).status_code, 200)
        self.assertEqual(self.client.get(session_path, base_url=self.memory).status_code, 404)
        logout = "/api/admin/logout"
        self.assertEqual(self.client.post(logout, base_url=self.ops).status_code, 403)
        self.assertEqual(self.client.post(logout, base_url=self.ops, headers={"Origin": self.memory}).status_code, 403)
        self.assertEqual(self.client.post(logout, base_url=self.ops, headers={"Origin": self.ops}).status_code, 204)
        self.assertEqual(self.client.get(session_path, base_url=self.ops).status_code, 401)

    def test_two_memory_roles_and_host_cookie_isolation(self):
        self.assertEqual(self.login(self.memory, "visit-test").json["role"], "visitor")
        self.assertEqual(self.login(self.memory, "preview-test").json["role"], "preview")
        self.assertEqual(self.client.get("/api/admin/session", base_url=self.ops).status_code, 401)
        # A memory session token can only identify a memory role.
        memory_cookie = self.client.get_cookie(access.MEMORY_COOKIE, domain=urlsplit(self.memory).netloc)
        self.client.set_cookie(access.ADMIN_COOKIE, memory_cookie.value, domain=urlsplit(self.ops).netloc)
        self.assertEqual(self.client.get("/api/admin/session", base_url=self.ops).status_code, 401)
        self.assertEqual(self.client.get("/api/memory/session", base_url=self.memory).json, {"role": "preview"})

    def test_rate_limit_is_separate_for_ops_and_memory(self):
        for _ in range(10):
            self.assertEqual(self.login(self.memory, "incorrect").status_code, 401)
        self.assertEqual(self.login(self.memory, "visit-test").status_code, 429)
        self.assertEqual(self.login(self.ops, "ops-test").status_code, 200)

    def issue(self, role="visitor", level=3):
        token = "access-test-device-token"
        with self.app.app_context(), atomic():
            db().execute("INSERT INTO devices(id,token_hash,role,save_json) VALUES(?,?,?,?)",
                         (self.device, sha256(token.encode()).hexdigest(), role, '{"maxUnlockedLevel":%d}' % level))
        return self.client.get("/api/pet/memory-url", base_url=self.api, headers={"X-Pet-Token": token})

    def redeem(self, client, token):
        return client.post("/api/memory/redeem", base_url=self.memory, data={"ticket": token},
                           headers={"Origin": self.memory})

    def test_ticket_requires_level_three(self):
        self.assertEqual(self.issue(level=2).status_code, 403)

    def test_ticket_redeems_once_and_only_on_memory_host(self):
        result = self.issue("preview")
        self.assertEqual(result.status_code, 200)
        url = urlsplit(result.json["url"])
        self.assertEqual((url.scheme, url.netloc, url.path, url.query), ("https", "memory.example.test", "/enter", ""))
        token = parse_qs(url.fragment)["ticket"][0]
        landing = self.client.get(url.path, base_url=self.memory)
        self.assertEqual(landing.status_code, 200)
        self.assertIn(landing.headers["Referrer-Policy"], ("same-origin", "no-referrer"))
        self.assertNotIn(self.ops.encode(), landing.data)
        self.assertNotIn(token.encode(), landing.data)
        self.assertEqual(self.client.post("/api/memory/redeem", base_url=self.ops, data={"ticket": token},
                                          headers={"Origin": self.ops}).status_code, 404)
        with ThreadPoolExecutor(2) as executor:
            clients = [self.client, self.app.test_client()]
            results = list(executor.map(lambda client: self.redeem(client, token), clients))
        self.assertEqual(sorted(response.status_code for response in results), [303, 401])
        winner = [response.status_code for response in results].index(303)
        self.assertEqual(results[winner].location, "/")
        self.assertEqual(results[winner].headers["Referrer-Policy"], "no-referrer")
        self.assertEqual(clients[winner].get("/api/memory/session", base_url=self.memory).json["role"], "preview")

    def test_ticket_expiration(self):
        url = self.issue().json["url"]
        token = parse_qs(urlsplit(url).fragment)["ticket"][0]
        with self.app.app_context(), atomic():
            db().execute("UPDATE access_tickets SET expires=0")
        self.assertEqual(self.redeem(self.client, token).status_code, 401)
