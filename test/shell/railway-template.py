"""Exercise the Railway blueprint against the disposable Docker smoke database."""

from concurrent.futures import ThreadPoolExecutor
import http.client
import json
import os
from pathlib import Path
import re
import secrets
import select
import subprocess
import sys
import time


def docker(*args, env=None):
    return subprocess.check_output(["docker", *args], env=env, text=True).strip()


def generate(match):
    length, alphabet = match.groups()
    return "".join(secrets.choice(alphabet) for _ in range(int(length)))


def render(service, references):
    values = {
        name: re.sub(r'\$\{\{secret\((\d+), "([^"]+)"\)\}\}', generate, spec["defaultValue"])
        for name, spec in service["variables"].items()
    }
    result = {}
    for name, value in values.items():
        for ref, replacement in {**references, **values}.items():
            value = value.replace("${{" + ref + "}}", replacement)
        assert "${{" not in value, name
        result[name] = value
    return result


def install(config):
    services = {s["name"]: s for s in config["services"].values()}
    app = services["VxPipe"]
    db = services["Postgres"]
    for service, cpu in ((app, 1), (db, 0.5)):
        limits = service["deploy"]["limitOverride"]["containers"]
        assert limits["cpu"] == cpu, service["name"]
        assert limits["memoryBytes"] == 1_000_000_000, service["name"]
    assert [b["name"] for b in config["buckets"].values()] == ["Bucket"]
    assert not db["networking"] and db["volumeMounts"]
    assert app["deploy"]["preDeployCommand"] == ["/app/bin/migrate"]
    assert app["deploy"]["healthcheckPath"] == "/healthz"
    assert app["networking"]["serviceDomains"]["<hasDomain>:4000"]["port"] == 4000
    pg = render(db, {"RAILWAY_PRIVATE_DOMAIN": "db"})
    assert pg["DATABASE_URL"] == f"postgresql://postgres:{pg['POSTGRES_PASSWORD']}@db:5432/railway"
    env = render(app, {
        "RAILWAY_PUBLIC_DOMAIN": "smoke.example.test",
        "Postgres.DATABASE_URL": os.environ["DATABASE_URL"],
        "Bucket.BUCKET": "calls", "Bucket.REGION": "auto",
        "Bucket.ENDPOINT": "https://objects.example.test",
        "Bucket.ACCESS_KEY_ID": secrets.token_hex(16),
        "Bucket.SECRET_ACCESS_KEY": secrets.token_hex(32),
    })
    assert "VXPIPE_CREDENTIAL_KEYS" not in env and "VXPIPE_CREDENTIAL_KEY_ID" not in env
    assert re.fullmatch("[0-9a-f]{64}", env["VXPIPE_ENCRYPTION_KEY"])
    assert len(env["SECRET_KEY_BASE"]) >= 64 and len(env["VXPIPE_SETUP_TOKEN"]) >= 32
    assert env["STORAGE_BUCKET"] == "calls" and env["AWS_REGION"] == "auto"
    assert env["AWS_ENDPOINT_URL_S3"] == "https://objects.example.test"
    return env, pg["POSTGRES_PASSWORD"]


def check_setup(address, env, phase):
    host, port = address.split(":")
    headers = {"Host": env["APP_HOST"], "X-Forwarded-Proto": "https",
               "X-Real-IP": "203.0.113.8", "Content-Type": "application/json"}

    def request(method, path, body=None, forwarded=True):
        conn = http.client.HTTPConnection(host, int(port), timeout=5)
        try:
            conn.request(method, path, body, headers if forwarded else {"Host": env["APP_HOST"]})
            response = conn.getresponse()
            if path == "/auth/setup" and forwarded:
                cookie = response.getheader("Set-Cookie")
                assert cookie and "; secure" in cookie.lower()
                headers["Cookie"] = cookie.split(";", 1)[0]
            return response.status, response.read()
        finally:
            conn.close()

    for _ in range(60):
        try:
            if request("GET", "/healthz", forwarded=False)[0] == 200:
                break
        except OSError:
            pass
        time.sleep(1)
    assert request("GET", "/auth/setup", forwarded=False)[0] == 404
    status, page = request("GET", "/auth/setup")
    assert status == 200
    headers["X-CSRF-Token"] = re.search(r'name="csrf-token" content="([^"]+)"', page.decode())[1]
    status, data = request("GET", "/auth/api/status")
    if phase == "complete":
        assert json.loads(data)["status"] == "complete"
        return
    password = secrets.token_hex(16) + "Aa1!"
    body = dict(email="owner@example.test", password=password, password_confirmation=password,
                public_url="https://" + env["APP_HOST"])
    def submit(proof):
        return request("POST", "/auth/api/setup", json.dumps(dict(body, proof=proof)))

    if phase == "missing":
        assert status == 503
        assert submit(None)[0] == 503
        assert submit("anything")[0] == 503
        return

    assert json.loads(data)["status"] == "pending_operator_proof"
    for proof in (None, "wrong"):
        status, response = submit(proof)
        assert status == 403
        assert json.loads(response)["error"]["code"] == ("invalid_proof" if proof else "proof_required")

    token = env["VXPIPE_SETUP_TOKEN"]
    with ThreadPoolExecutor(max_workers=2) as pool:
        assert sorted(status for status, _ in pool.map(submit, [token, token])) == [200, 409]
    assert submit(token)[0] == 409


def main(image, *options):
    config = json.loads(Path("deploy/railway/template.json").read_text())
    env, password = install(config)
    other, other_password = install(config)
    assert password != other_password
    for name in ("SECRET_KEY_BASE", "VXPIPE_SETUP_TOKEN", "VXPIPE_ENCRYPTION_KEY"):
        assert env[name] != other[name], name

    args = ["run", *options]
    for name in env:
        args.extend(["-e", name])
    process_env = {**os.environ, **env}
    docker(*args, "--rm", "--entrypoint", "/app/bin/migrate", image, env=process_env)
    docker(*args, "--rm", "--entrypoint", "/app/bin/vxpipe", image, "eval",
           Path("test/shell/installation-keys.exs").read_text(), env=process_env)

    def boot(phase):
        container = docker(*args, "-d", "-p", "127.0.0.1::4000", image, env=process_env)
        try:
            check_setup(docker("port", container, "4000/tcp"), env, phase)
        finally:
            docker("rm", "-fv", container)

    process_env.pop("VXPIPE_SETUP_TOKEN")
    boot("missing")
    process_env.update(env)
    boot("protected")
    process_env.pop("VXPIPE_SETUP_TOKEN")
    boot("complete")
    common = """
      alias Vxpipe.Persistence.{InstallationKeyStore, Repo, TenantWebhookKeys}
      alias Vxpipe.Persistence.Schema.Tenant
      root = Application.fetch_env!(:vxpipe_persistence, :installation_key)
      {:ok, :ok, _} = Ecto.Migrator.with_repo(Repo, fn repo ->
        {:ok, ring} = InstallationKeyStore.load(repo, root)
    """
    docker(*args, "--rm", "--entrypoint", "/app/bin/vxpipe", image,
           "eval", common + """
          settings = Application.fetch_env!(:vxpipe_console, :recording)
          {:ok, docs} = Vxpipe.Artifacts.S3DocumentConfiguration.build(settings)
          {:ok, ^docs} = Vxpipe.Console.RecordingConfiguration.playback(settings)
          "calls" = docs[:bucket]
          true = docs[:client_options][:request_options][:virtual_host]
          "objects.example.test" = docs[:client_options][:request_options][:host]
          tenant = repo.insert!(%Tenant{key: "smoketest-tenant", name: "test"})
          :ok = TenantWebhookKeys.provision([repo: repo, keyring: ring], tenant)
        end)
        """, env=process_env)
    def keys(*command, settings=None, expect_error=None):
        target = settings or process_env
        result = subprocess.run(
            ["docker", *args, "--rm", "--entrypoint", "/app/bin/keys", image, *command],
            env=target, capture_output=True, text=True, timeout=90,
        )
        output = result.stdout + result.stderr
        for name in ("VXPIPE_ENCRYPTION_KEY", "DATABASE_URL", "SECRET_KEY_BASE"):
            assert target[name] not in output, name
        assert (result.returncode != 0) == bool(expect_error), command[0]
        if expect_error:
            assert expect_error in result.stderr, command[0]
            return
        return json.loads(result.stdout.strip().splitlines()[-1])

    db = os.environ["SMOKE_POSTGRES"]

    def restore(name, active):
        docker("exec", db, "createdb", "-U", "postgres", name)
        dump = subprocess.check_output(["docker", "exec", db, "pg_dump", "-Fc", "-U", "postgres", "railway"])
        subprocess.run(["docker", "exec", "-i", db, "pg_restore", "-e", "-U", "postgres", "-d", name],
                       input=dump, check=True)
        target = {**process_env, "DATABASE_URL": env["DATABASE_URL"].rsplit("/", 1)[0] + "/" + name}
        keys("verify", settings={**target, "VXPIPE_ENCRYPTION_KEY": other["VXPIPE_ENCRYPTION_KEY"]},
             expect_error="unreadable_keyring")
        assert keys("status", settings=target)["counts"]["tenant_webhook_keys"] == {active: 1}
        assert keys("verify", settings=target)["verified"]

    old = keys("status")["active"]
    restore("before_rotation", old)
    new = keys("rotate", old)["active"]
    assert new != old
    keys("rotate", old, expect_error="stale_key_id")
    keys("retire", old, expect_error="key_in_use")
    assert keys("reencrypt", "--dry-run")["counts"]["tenant_webhook_keys"] == {old: 1}
    # Keep one row busy in another PostgreSQL session. A skipped row must
    # still be counted and block retirement until a subsequent batch.
    with subprocess.Popen(["docker", "exec", "-i", db, "psql", "-qAt", "-X", "-v",
                           "ON_ERROR_STOP=1", "-U", "postgres", "railway"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as locker:
        locker.stdin.write("BEGIN; SELECT 1 FROM tenant_webhook_keys FOR UPDATE;\n")
        locker.stdin.flush()
        assert select.select([locker.stdout], [], [], 10)[0], "lock session timed out"
        assert locker.stdout.readline().strip() == "1"
        skipped = keys("reencrypt", "10")
        assert skipped["processed"] == 0
        assert skipped["counts"]["tenant_webhook_keys"] == {old: 1}
        locker.communicate("ROLLBACK;\n", timeout=10)
        assert locker.returncode == 0
    assert keys("reencrypt", "10")["processed"] == 1
    assert keys("prune", "10")["processed"] == 0
    assert keys("retire", old)["keys"] == [new]
    boot("complete")
    restore("after_rotation", new)
    print("Release rotation, retirement, wrong-key rejection and both restore checks passed")
    print("Managed HTTPS, setup protection and persistent credential key passed")


if __name__ == "__main__":
    main(*sys.argv[1:])
