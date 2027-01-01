# Deploying to the server

## What this document covers and its status

Steps 1-18, from a fresh server to a running stack behind a Let's Encrypt staging certificate with the database filled, ran on 2026-10-19 on the real server. Steps 19-36 ran on 2026-10-20: the switch to the production certificate (19-27), then the first admin, the shared demo member, one real chat question, the published-only count and the log check (28-36). Every step ended as expected, except that the first run of step 21, from a phone hotspot, timed out and then passed from the usual network. Step 37 is a written-down recovery command and was not run. The site is live at https://demo.cropcms.com behind a Let's Encrypt production certificate. [What was verified on the server](#what-was-verified-on-the-server) lists the measurements and what is still unconfirmed. Steps 38-44 put the frontend on the server and checked it; they ran on 2026-10-23 to 2026-10-26, and the app is live at the same address. Steps 38-42 ran four more times, on 2026-11-03, 2026-11-05, 2026-11-08 and 2026-11-12, and the live build is now `c7c0028`; the copy of `robots.txt` in step 40 and the check of it in step 42 ran on the server in all four ([What was verified on the server](#what-was-verified-on-the-server) has the entry). Step 45 (the prune) was not run, and [Deploying the frontend](#deploying-the-frontend) lists the rest that is still unconfirmed. Steps 46-52 change the running Caddy configuration; they ran on the real server on 2026-10-31, and the site now sends `Cache-Control: no-cache` for the page ([Changing the Caddy configuration](#changing-the-caddy-configuration)). Redeploying a later backend release is still an outline.

The commands are shown in fenced blocks, and `bash prod/check.sh` lints them: a `docker compose` command must carry `-f docker-compose.prod.yaml` and `--env-file /opt/cms/.env` (only `docker compose version` is exempt); there is no `compose run`, no `down -v`, no `--force-recreate` without `--no-deps` and no `config` without `-q`; `read` never gets a `-p` flag; and every fence closes. A block marked `text` is output and is not linted. Commands for the laptop work in zsh and bash; commands for the server are written for bash.

### Stop rules

Stop and ask rather than guess when any of these holds:

- The resolvers disagree about the domain (step 5): do not start Caddy.
- The answer to question (a) in step 5 is yes, or the answer to (b) is a number near 50: the production certificate cannot be requested on time; re-plan the timing first.
- `/opt/cms/.env` fails a check in step 4, above all if `ACME_CA` is not the single active staging line: the template's default is production, and a forgotten edit starts production.
- `sudo ufw status` says the firewall is active (step 2): ports 80 and 443 may be blocked on the host itself.
- The build is killed or `dmesg` shows out-of-memory lines (step 6): wait if CPU credits are the cause and retry once; a second failure is a decision for the owner, not a third try.
- `df -h /` shows more than 85 percent used: `docker builder prune -f`, then `docker image prune -f` (dangling images only).
- The readiness request in step 10 is not 200: the database is not reachable, so do not go on; check `DB_HOST`, that `DB_PASSWORD` is hex or alphanumeric only, the security group and `PGSSLMODE`.
- Either provider console (OpenAI, Anthropic) shows no monthly spend limit, or the owner cannot read one (the gate before step 13): do not start the database steps.
- The dry run in step 16 reports more than 100 chunks to embed: do not embed; the corpus is not the one expected (about 62).
- `no-draft` fails in step 18: either the unpublished draft is public (a data-exposure defect) or `/api/items` gave no 200 body to inspect; do not go on.
- Before step 19, a gate of "Switching to the production certificate" does not hold: do not change `ACME_CA`.
- Production certificate starts: at most 2 in all, one planned (step 20) and one repair. Any failed production start means `docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env stop caddy` at once, then stop and ask; after a second failure, re-plan with the owner instead of trying a third time.
- The Caddy log after step 20 says `too many certificates`: stop Caddy as above; the limit cannot be reset early (see the table in "Switching to the production certificate").
- The strict run of step 21 still reports a STAGING issuer after the wait the step names: do not restart Caddy again and again; see the table.
- From a network outside `ssh_cidr`, port 22, 5432, 8000 or 8081 answers (step 23), or `ss` shows a listener on 5432, 8000 or 8081 (step 24): stop and read the security group.
- Before step 28, either provider console shows no monthly spend limit, or the owner cannot say, for each limit, whether it is enforced or only shown: do not start step 28. A limit that is only shown and has no decision recorded by the owner: do not send the question of step 34.
- The chat question of step 34 has been asked three times: stop and ask, whatever the answers were.
- A count in step 36 is above 0 (a token in the Caddy log, or member-insert SQL in the `cms` log): stop and ask; do not paste the lines.
- Any stop rule of [Deploying the frontend](#stop-rules-for-the-frontend-deploy): do not copy, record or prune further.
- Any stop rule of [Changing the Caddy configuration](#stop-rules-for-the-caddy-change): do not recreate `caddy` a second time.

Never run `down -v` or delete the `cms_caddy_data` volume (the certificates are in it), never recreate the certificate "to try again" after a production certificate was obtained, never run a compose command without `--env-file /opt/cms/.env`, never use `docker compose run` (the image's entrypoint is the web server, so the command that follows becomes its arguments), never run `alembic downgrade` except the rollback in "Database migration and seed", and never print the rendered configuration (`config` without `-q` shows every secret).

Do not paste into a chat or a ticket: the contents of `/opt/cms/.env`, `docker compose config` output, `docker inspect`, `printenv` or `ps e` output, API keys, passwords, invite codes, tokens, `Authorization` headers, or unfiltered `docker compose logs` (they hold client addresses). Safe to share: exit codes, `free -m`, `df -h /`, `docker compose ps`, `grep`-filtered certificate and error lines, HTTP status lines.

## Before you start

The server and the database must exist ([infra README](../infra/README.md#steps-in-order)), the app role must be created ([the database](../infra/README.md#the-database)), and a DNS record must point the domain at the server's fixed address; this repo does not create the record (step 5).

**Step 1, on the laptop.** Sign in to AWS and read the server's fixed address. Do not paste the address anywhere; compare your current public address with `ssh_cidr` in `infra/terraform.tfvars` by eye (inside it: yes or no). If it is outside, change `ssh_cidr` first ([if your IP changes](../infra/README.md#if-your-ip-changes)).

```sh
aws login --profile cropcms
export AWS_PROFILE=cropcms
cd infra
terraform output -raw elastic_ip; echo
curl https://checkip.amazonaws.com
```

**Step 2, log in and look around (read-only).** Write down the Compose version (the infra README records the one from an earlier server; read this server's own), the memory and swap figures, how full `/` is, and whether `cloud-init` says `done`. The two `/opt/cms` directories should belong to `ubuntu`. The host firewall was inactive on the first run (`Status: inactive`); if `ufw` says `active`, see the stop rules. The last command prints the server's own public address: it should equal the fixed address from step 1 (answer yes or no, do not paste it).

Run the `ssh` line in the terminal of step 1: still in `infra/`, with `AWS_PROFILE` exported, because it reads the address from Terraform. The key file is the private key made in step 5 of the infra README; its name is your choice, so use yours in place of `cropcms_ed25519_v2`.

```sh
ssh -i ~/.ssh/cropcms_ed25519_v2 ubuntu@"$(terraform output -raw elastic_ip)"
```

```sh
docker --version
docker compose version
free -m
swapon --show
df -h /
cloud-init status
ls -ld /opt/cms /opt/cms/site
sudo ufw status
curl -s https://checkip.amazonaws.com
```

**Step 3, on the server.** Clone the repo and note the commit.

```sh
git clone https://github.com/KyuHongCho/crop-cms-backend /opt/cms/app
git -C /opt/cms/app log --oneline -1
```

## The secret env file at /opt/cms/.env

It is created on the server from [`.env.prod.example`](../.env.prod.example), and every compose command is pointed at it with `--env-file /opt/cms/.env`, because compose does not read it by itself; each variable is described in [the variable table](operations.md#environment-variables).

**Step 4, on the server.** Copy the template with mode 600, then fill it in with an editor of your choice (for example `nano /opt/cms/.env`):

```sh
install -m 600 /opt/cms/app/.env.prod.example /opt/cms/.env
openssl rand -hex 32
```

Fill in `DB_HOST` (the output of `terraform output -raw db_endpoint` in `infra/`, run on the laptop), `DB_PASSWORD` (the app role's password, from your password manager; hex or alphanumeric only), `SECRET_KEY` (the `openssl rand -hex 32` output above, shown once), both API keys, and `SITE_ADDRESS=demo.cropcms.com`. Then make the staging line the only active `ACME_CA`: put `#` in front of the production line and remove the `# ` (hash and space) in front of the staging line.

Checks, all on the server. The first prints `600 ubuntu`; the second prints `1`; the third prints one line that contains `staging`; the fourth prints nothing; the fifth prints nothing, and the `0` printed by the last is its exit code.

```sh
stat -c '%a %U' /opt/cms/.env
grep -c '^ACME_CA=' /opt/cms/.env
grep '^ACME_CA=' /opt/cms/.env
grep -E '^(DB_HOST|DB_PASSWORD|SECRET_KEY|OPENAI_API_KEY|ANTHROPIC_API_KEY|SITE_ADDRESS)=$' /opt/cms/.env
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env config -q
echo $?
```

## Choosing the certificate authority

The `ACME_CA` line of the env file picks the authority: the Let's Encrypt staging address for testing, then the production address, which is also the default. The first start uses staging, whose limits are far larger than production's, so a retry costs nothing. A staging certificate is not trusted by browsers or by `curl` without `-k`; that is expected.

**Step 5, on the laptop: the DNS record, then a gate.** At the registrar (Namecheap, Advanced DNS) create one `A` record, host `demo`, value the fixed address, the lowest TTL offered. Create no `AAAA` record and remove any other `demo` record.

Production limits, from [Let's Encrypt](https://letsencrypt.org/docs/rate-limits/) as read on 2026-10-18: 5 certificates per 7 days for one exact set of names, and 50 per 7 days for one registered domain; neither can be reset early. They do not bite on staging, but they decide the later production start, so answer now: (a) was a production certificate for exactly `demo.cropcms.com` requested in the last 7 days? (b) roughly how many production certificates for other names under `cropcms.com` in the last 7 days? See the stop rules for what the answers mean.

The gate: all of the following agree before step 7. The first, second and fifth print the fixed address; the third prints the name servers, and the fourth stores the first of them in `ns` and prints nothing; the sixth prints nothing; the last two print nothing or name Let's Encrypt (a CAA record at the subdomain takes precedence over the one at the parent).

```sh
dig +short demo.cropcms.com @one.one.one.one
dig +short demo.cropcms.com @dns.google
dig +short NS cropcms.com
ns=$(dig +short NS cropcms.com | head -1)
dig +short demo.cropcms.com @"$ns"
dig +short AAAA demo.cropcms.com
dig +short CAA demo.cropcms.com
dig +short CAA cropcms.com
```

## First start

The first start builds the image and brings up `cms` and `caddy` from `docker-compose.prod.yaml`. Every command here runs on the server from `/opt/cms/app`.

**Step 6, build alone in the background** so a dropped SSH session cannot kill it. The `time` line at the end of the log is the wall time. Watch memory and CPU in two more SSH sessions, one command each (both run until Ctrl-C, which does not touch the build); in the AWS console (read-only) note the instance's `CPUCreditBalance` before and after.

```sh
cd /opt/cms/app
nohup bash -c 'time docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env build' > /opt/cms/build.log 2>&1 &
tail -f /opt/cms/build.log
```

Ctrl-C ends the `tail`, not the build.

```sh
vmstat 5
```

```sh
free -m -s 5
```

Afterwards record the wall time, the lowest `available` figure, the swap used, the `st` column of `vmstat`, and the credit balance before and after. Then run these; the first count is expected to be 0.

```sh
sudo dmesg | grep -ci 'out of memory'
df -h /
docker system df
```

**Step 7, start and wait.** `--wait` proves the processes are healthy, not that a certificate was issued; both services should show `healthy`.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env up -d --wait
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env ps
```

**Step 8, which authority Caddy uses.** The container holds only `SITE_ADDRESS` and `ACME_CA`, so nothing secret prints. Expect the staging address.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T caddy sh -c 'echo $ACME_CA'
```

**Step 9, the certificate lines.** Read only the filtered lines and share only those. Once the site is live the log holds client addresses, so the `sed` masks IPv4 addresses and the address fields; IPv6 addresses are not masked, so look before you share.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env logs caddy | grep -iE 'certificate|acme|error' | sed -E 's/"(client_ip|remote_ip|remote_addr)":"[^"]*"/"\1":"<ip>"/g; s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ip>/g'
```

Expect the line `certificate obtained successfully` with `"issuer":"acme-staging-v02.api.letsencrypt.org-directory"`. Before it, Caddy registers a new ACME account and runs a challenge, which the certificate authority's validation servers check five times. The staging run validated with `http-01` (port 80), where each request was answered with `status 200`; the production run (step 20) validated with `tls-alpn-01` (port 443). Either may be chosen. The match on `error` also hits one harmless info line on the first start, "creating new account ... open /data/caddy/acme/.../default.json: no such file or directory".

**Step 10, readiness from inside.** The proxy blocks `/health/ready` from outside, so ask the app directly. The first command prints `200` and is the first proof that the app role reaches the database over TLS; the second exits 0 and, on an empty database, prints no revision.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -c "import urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8000/health/ready').status)"
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms alembic current
echo $?
```

**Step 11, what the stack costs in memory.** Record the numbers. The volume list should include `cms_caddy_data`.

```sh
free -m
docker stats --no-stream
docker volume ls
```

To undo this stage, stop the stack without removing volumes (there is no valuable data yet), and delete the DNS record if you are abandoning the deploy:

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env down
```

### Memory and disk

The server has 1 GiB of RAM plus 1 GiB of swap and a 10 GB root disk, and its CPU credits are in `standard` mode (`infra/main.tf`), where a drained balance slows everything instead of billing extra. The image build and the running stack fit in that memory on the real server; the figures are in [What was verified on the server](#what-was-verified-on-the-server).

**Disk budget.** The root file system is 8.7 GB. After the first deploy it read 6.9 GB used and 1.9 GB free (80 percent), and the 85 percent stop rule stops at about 7.4 GB used, so there is about 0.5 GB of room. How much one rebuild after a code change adds was not measured, so how many redeploys the disk holds is not known and no number is given. At the next redeploy run `df -h /` and `docker system df` before and after the rebuild and write both down. At step 39 of redeploy #4 (after three frontend redeploys) the disk read 7.2G used, 1.5G available (83 percent), about 0.2 GB below that stop line, while the site held 5112 KB (`du -sk`) and `docker system df` was unchanged; that growth is not explained (see the later frontend builds under [What was verified on the server](#what-was-verified-on-the-server)). After the first build only 1.278 MB of the 1.837 GB build cache was reclaimable, so `docker builder prune -f` may free little; run the pruning of the stop rules only when `df -h /` is above 85 percent, and record what it freed.

## Database migration and seed

The tables, the seed data and the embeddings are created on the new database once, from inside the `cms` container. Step 12 (in [Checks from outside the network](#checks-from-outside-the-network)) must have passed first. Steps 13-17 run on the server from `/opt/cms/app`; step 18 runs on the laptop.

**The gate, before step 13 (the owner reads, nothing is typed on the server).** The only paid call here is the embedding in step 17: about 62 short documents, a fraction of a cent at OpenAI's listed price (not re-read here). Open the billing or limits page of both provider consoles (OpenAI and Anthropic; the second is for the chat call later). Each must show a monthly spend limit. The owner records both amounts. If either limit is missing or unreadable, stop (see the stop rules); an amount noted earlier is not a reading.

**Step 13, the app has the OpenAI key.** This prints `True` or `False` and never the key. `False` means the key line in `/opt/cms/.env` is empty: stop, fill it in, repeat step 7 (it recreates `cms` with the new environment), then repeat this step.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -c "import os;print(bool(os.environ.get('OPENAI_API_KEY')))"
```

**Step 14, create the tables.** The first command exits 0. Its output has INFO lines about the migration context and then one `Running upgrade` line for each of the nine migrations; the first run printed exactly nine and exit code 0. The second prints a revision id followed by `(head)`; on the first run it was `c5e8a2f41d70 (head)`, and a later release prints its own id. The migrations do not create the `vector` extension; it comes from [the database](../infra/README.md#the-database) set-up.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms alembic upgrade head
echo $?
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms alembic current
```

**Step 15, load the seed data.** First read the memory: `scripts.seed` and `scripts.reindex` each start a second Python process beside the app. Record the `available` figure (514 MiB, with 91 MiB of swap used, on the first run). If the seed prints `Killed`, the process was an out-of-memory kill: stop, read `sudo dmesg | grep -i 'out of memory'` and ask. The seed prints nothing and exits 0, and running it again is safe (it updates what exists and adds what is missing). It includes one unpublished draft on purpose; step 18 checks that it is not public.

```sh
free -m
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -m scripts.seed
echo $?
```

**Step 16, count before the paid call.** The dry run reads the database and embeds nothing; it needs no key and costs nothing. It prints two lines: `N documents, M chunks; K to embed with text-embedding-3-small, 0 stale to delete`, then `dry run: nothing embedded, nothing written`. On a fresh database K equals M, and about 62 is expected; the first run printed `62 documents, 62 chunks; 62 to embed with text-embedding-3-small, 0 stale to delete`. Up to 100: go on. Above 100: stop and ask. `0 documents` means step 15 did not fill the table: stop.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -m scripts.reindex --dry-run
```

**Step 17, embed.** This is the paid OpenAI call, and the owner runs it. It prints the same count line, then `embedded K chunks, deleted 0 stale chunks` (on the first run `embedded 62 chunks, deleted 0 stale chunks`). The second command must then report `0 to embed` (on the first run `62 documents, 62 chunks; 0 to embed ...`), which shows every chunk is stored with a matching hash and model; if it does not, stop and ask. If the embedding prints `Killed`, it was an out-of-memory kill: stop, read `sudo dmesg | grep -i 'out of memory'` and ask. Read the memory again and record `available` (517 MiB, with 98 MiB of swap used, on the first run). An authentication error can quote part of the key, so read it before pasting it anywhere.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -m scripts.reindex
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -m scripts.reindex --dry-run
free -m
```

**Step 18, the site shows the data.** On the laptop, from the repository root, on a network that is not the server's, run all groups against the staging certificate (see step 12 for the script and its options):

```sh
bash prod/outside-check.sh --staging demo.cropcms.com
```

Every row passes: the ten rows are the seven of step 12 plus the three data rows below, and the summary is `10 passed, 0 failed, 0 skipped` then `ALL PASS`. The first run printed the three data rows below, and the summary line above. Any `FAIL` other than `no-draft` (which is a stop rule): stop and share the rows.

```text
PASS items         200 and a non-empty JSON list
PASS no-draft      draft marker absent
PASS retrieval     200 and 3 documents
```

The `retrieval` row reads the published documents of one topic from the database; it does not touch the embeddings. The proof of the embeddings is the `0 to embed` of step 17.

### If a database step fails

- The dry run in step 16 is the brake before the paid call; nothing is billed before step 17.
- If `alembic upgrade head` fails, share only the last error line and the exit code (the full output may name the database host). An error that names `vector` points at the database set-up; one about a connection points at step 10.
- If step 17 stops midway, run its first command again: a chunk whose stored hash and model match is skipped, and each document is written in one transaction.
- `no-draft` failing is a stop rule: do not go on.
- To roll the migrations back, use the line below. It drops every table, the seed data and the embeddings with them, and it is allowed only before any member exists (no member exists until "The first admin and the demo member"). `ALEMBIC_ALLOW_DESTRUCTIVE=1` is needed because the database is not named `*_test`. Afterwards repeat from step 14.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T -e ALEMBIC_ALLOW_DESTRUCTIVE=1 cms alembic downgrade base
```

Once a member exists, never run it: undoing the migrations would delete the members. The recovery then is a restore of the database from its automated backup, which no step here covers yet.

## Checks from outside the network

The public address is checked from a machine outside the server's network, and only ports 80 and 443 should answer.

**Step 12, on the laptop, from the repository root, on a network that is not the server's** (a phone hotspot is enough, but a slow one can make a request time out, see "If something fails" at the end). `prod/outside-check.sh` sends only GET requests, logs in nowhere, makes no paid call and needs only `curl`, `openssl` and `nc`. It runs every selected check, prints one row each (`PASS`, `FAIL`, or `SKIP` with its reason), ends with `ALL PASS` or `FAILED`, and exits 1 if any row failed and 2 on a usage error. The domain and the flags may come in any order. The groups are `tls` (certificate issuer, trust, the HTTP redirect, `/api/health`), `edge` (blocked paths, the trailing-slash redirect), `data` (the item list, the unpublished draft, one retrieval) and `ports` (5432, 8000 and 8081 must not answer). A fifth group, `spa`, is opt-in: it runs only when named, so a run without `--only` still prints the ten rows of the other four groups, and its four rows (in the table after the output below) read the front end the server serves. Alone on a staging certificate it needs `--staging`, because `trust` does not run then. Until the database is filled, leave `data` out with `--only`. Always include `tls` in a strict run: without it, an untrusted certificate shows as plain `FAIL` rows (a status of `000` or a `curl exit 60`) instead of one `trust` failure with the rest skipped. A `closed` PASS means only that nothing answered from this network, not that the ports are shut: a mistyped domain or a network that blocks outbound ports passes too, so the check on the server itself (`ss -ltnup`) stays the proof.

The first run is strict, as the production certificate will be checked. The server still has the staging certificate, so it must fail on `issuer` and `trust` and nowhere else, and the rows that would need `-k` are skipped:

```sh
bash prod/outside-check.sh demo.cropcms.com --only tls
```

```text
outside-check demo.cropcms.com (strict)
FAIL issuer        STAGING certificate on a strict run; issuer: C=US, O=Let's Encrypt, CN=(STAGING) Artificial Amaranth YE1; notAfter: ...
FAIL trust         curl exit 60 without -k
PASS http-redirect 308 to https://demo.cropcms.com/api/health
SKIP health        skipped: trust failed, so this request would need -k
1 passed, 2 failed, 1 skipped
FAILED
```

The second run expects the staging certificate, so every row passes and the exit code is 0:

```sh
bash prod/outside-check.sh --staging --only tls,edge,ports demo.cropcms.com
```

| Row | Result | What it shows |
|---|---|---|
| `issuer` | PASS | the certificate's issuer name contains `STAGING` |
| `trust` | PASS | `curl` without `-k` fails with exit 60, because the staging certificate is not trusted |
| `http-redirect` | PASS | port 80 redirects to `https://demo.cropcms.com` |
| `health` | PASS | `/api/health` is 200 with `status` `ok` |
| `blocked` | PASS | the readiness, docs, redoc and openapi paths answer 404 |
| `slash` | PASS | `/api/items/` redirects with 307 to `https://demo.cropcms.com/api/items` |
| `closed` | PASS | 5432, 8000 and 8081 refuse or time out within 5 seconds |

The output of that run:

```text
outside-check demo.cropcms.com (staging)
PASS issuer        issuer: C=US, O=Let's Encrypt, CN=(STAGING) Artificial Amaranth YE1; notAfter: ...
PASS trust         curl exit 60: the staging certificate is untrusted, as expected
PASS http-redirect 308 to https://demo.cropcms.com/api/health
PASS health        200 and status ok
PASS blocked       6 paths answer 404
PASS slash         307 to https://demo.cropcms.com/api/items
PASS closed        5432 8000 8081 refuse or time out
7 passed, 0 failed, 0 skipped
ALL PASS
```

Stop if the first run fails anywhere but `issuer` and `trust`, or the second run shows any `FAIL`. If the laptop's resolver still holds an old answer for the domain, add `--ip "$(cd infra && terraform output -raw elastic_ip)"` to point both `curl` and `openssl` at the server directly. The table holds only public facts (issuer, expiry, status codes), so it is safe to share.

The opt-in `spa` group (`--only spa`) checks the front end the server serves, again with GET requests only, no login and no paid call. It prints these rows after any other selected group:

| Row | Result | What it shows |
|---|---|---|
| `shell` | PASS | `/` is 200 with `Content-Type` `text/html`, and the page holds `id="root"` and `<script type="module"`; a page without `id="root"` (such as the placeholder) fails |
| `deep-link` | PASS | `/library/spa-check`, a made-up route, is 200 and byte-for-byte the same page as `/`; it compares the two pages and does not judge them, so `shell` is the row that rejects a wrong page |
| `asset-js` | PASS | the first `src="/assets/...js"` in the page is fetched: 200 and `Content-Type` `text/javascript` or `application/javascript`; a page that names no such file, or a type of `text/html`, `application/octet-stream` or none, fails |
| `asset-css` | PASS | the first `href="/assets/...css"` in the page is fetched: 200 and `Content-Type` `text/css`; the same failures as `asset-js` |

The type is checked because the proxy answers a missing file under `/assets/` with 200 and the page itself, so the status alone cannot tell a built file from a fallback.

## Switching to the production certificate

Steps 19-27 run after steps 1-18. They change `ACME_CA` from the staging address to the production one, so that Caddy asks Let's Encrypt for a certificate that browsers trust, then check the result from outside, check the open ports, and survive a reboot. Steps 19, 20 and 24-27 are typed on the server (from `/opt/cms/app`, except the edit of step 19), steps 21 and 23 on the laptop from the repository root, step 22 on the phone; steps 25 and 27 end with a run of the script on the laptop. The strict runs of steps 21, 25 and 27 need only a network that is not the server's; the phone hotspot is needed only for step 23, because port 22 is open from the owner's usual network and the laptop must be outside `ssh_cidr` for that step.

The limits that shape these steps, from [Let's Encrypt](https://letsencrypt.org/docs/rate-limits/) as read again on 2026-10-19: 5 certificates per 7 days for one exact set of names (so for `demo.cropcms.com`) and 50 per 7 days for one registered domain, neither resettable; separately, 5 authorization failures per name per account per hour, one of them refilled every 12 minutes. A failed attempt uses the hourly failure allowance; only an issued certificate uses one of the weekly 5. A production start is each time Caddy runs with the production line active while no production certificate is stored; there are at most two, the planned one in step 20 and one repair.

**The gates, before step 19 (the owner confirms each; if one fails, stop).**

- Steps 1-18 passed, including the `10 passed, 0 failed, 0 skipped` of step 18.
- Run the gate block of step 5 again: its first, second and fifth commands must still print the fixed address.
- The answers to the two questions of step 5 still hold. Count every production certificate for exactly `demo.cropcms.com` requested in the last 7 days against the 5; if unsure, wait.
- The owner accepts at most 2 production starts, as the stop rules say.

**Step 19, on the server: make production the only active authority.** In the editor, put `#` in front of the staging line and remove the `#` (and the space after it, if there is one) in front of the production line. The first command below prints `1` (compose takes the last `ACME_CA` line, so two active lines are a mistake); the second prints the one line, `ACME_CA=https://acme-v02.api.letsencrypt.org/directory`; the third prints `0` (no active line mentions `staging`); the fifth prints nothing, and the `0` printed by the last is its exit code. If any of this is different, fix the file before step 20.

```sh
grep -c '^ACME_CA=' /opt/cms/.env
grep '^ACME_CA=' /opt/cms/.env
grep -c '^ACME_CA=.*staging' /opt/cms/.env
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env config -q
echo $?
```

**Step 20, on the server: start Caddy with the production authority.** This is the planned production start. The environment of `caddy` changed, so `up` recreates only `caddy`, and `--no-deps` keeps `cms` as it is; the certificate volume is kept. The second command prints the production address, with no `staging` in it.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env up -d --no-deps --wait caddy
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T caddy sh -c 'echo $ACME_CA'
```

Wait about a minute, then read the certificate lines with the same masking as step 9. The recreated container has a fresh log, so the staging lines are gone. Do not restart Caddy while you wait.

```sh
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env logs caddy | grep -iE 'certificate|acme|error' | sed -E 's/"(client_ip|remote_ip|remote_addr)":"[^"]*"/"\1":"<ip>"/g; s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ip>/g'
```

Expect, as on the staging run, the line `certificate obtained successfully`. On the real run it carried `"issuer":"acme-v02.api.letsencrypt.org-directory"`, with no `staging` in it. Caddy created a new account for the new authority: the harmless "creating new account" line did appear again. This run validated the name with `tls-alpn-01` (port 443) and the authority checked it five times from its servers; the staging run used `http-01` (port 80), and either may be chosen. The renewal information in the log gave a renewal window that starts about 59 days after the issuance (about 2026-12-18), and the certificate lasts about 90 days (`notAfter` 2027-01-18). Caddy renews by itself; a real renewal has not been seen yet, so that is unconfirmed. If the log shows an error about a challenge or about too many certificates, go to the stop rules and stop Caddy at once. If after two minutes the log shows neither a success nor an error, run the log command once more and go on to step 21, whose issuer row settles it.

**Step 21, on the laptop, on a network that is not the server's: the certificate seen from outside.** The strict run, with all four groups, must end `ALL PASS`; check the exit code with `echo $?` (it prints `0`). The hotspot is not needed here. On a phone hotspot the run failed once with `curl exit 28`: the script gives each request 10 seconds, and the hotspot took 2.6 s to connect and 8.3 s to finish the handshake, so a slow hotspot can time out; run it again from the usual network, where it passed with 10 rows. The issuer and the expiry date are public; the real run printed the issuer row below.

```sh
bash prod/outside-check.sh demo.cropcms.com
echo $?
```

```text
outside-check demo.cropcms.com (strict)
PASS issuer        issuer: C=US, O=Let's Encrypt, CN=YE2; notAfter: Jan 18 01:52:54 2027 GMT
PASS trust         curl accepted the certificate without -k
PASS http-redirect 308 to https://demo.cropcms.com/api/health
PASS health        200 and status ok
PASS blocked       6 paths answer 404
PASS slash         307 to https://demo.cropcms.com/api/items
PASS items         200 and a non-empty JSON list
PASS no-draft      draft marker absent
PASS retrieval     200 and 3 documents
PASS closed        5432 8000 8081 refuse or time out
10 passed, 0 failed, 0 skipped
ALL PASS
```

Then run it once more in staging mode. The certificate is no longer a staging one, so exactly two rows must fail, `issuer` and `trust`, and the exit code is 1. This shows the check can tell the two apart. The real run gave exactly that: `issuer` and `trust` FAIL, the other eight rows PASS, `8 passed, 2 failed, 0 skipped`, and exit code 1.

```sh
bash prod/outside-check.sh --staging demo.cropcms.com
echo $?
```

```text
FAIL issuer        expected a STAGING issuer; issuer: ...
FAIL trust         expected curl exit 60 (untrusted), got 0
8 passed, 2 failed, 0 skipped
FAILED
```

If the strict run still reports a STAGING issuer, see the table below before doing anything on the server. If the laptop's resolver holds an old answer, use `--ip` as in step 12. Both tables hold only public facts, so they are safe to share.

**Step 22, on the phone, on mobile data (Wi-Fi off).** Open `https://demo.cropcms.com/api/health` in the browser. Expect a padlock, no warning page, and a short JSON answer with `status` `ok`. On the run Safari showed a secure connection and the JSON with `status` `ok`.

**Step 23, on the laptop (hotspot): which ports answer.** The check is of the owner's own server only, on a short fixed list, with no timing options. The address stays in a shell variable and is never printed; each `nc` prints nothing, and the loop prints a port and an exit code (`0` means the port answered, `1` means it refused or timed out). Sign in again as in step 1 if the session has expired. On macOS `-G 5` bounds each connect to 5 seconds; on Linux write `-w 5`. Report only which ports answered.

```sh
export AWS_PROFILE=cropcms
ip="$(cd infra && terraform output -raw elastic_ip)"
for p in 22 5432 8000 8081 80 443; do nc -z -G 5 "$ip" "$p" >/dev/null 2>&1; echo "$p $?"; done
```

Expect `22 1`, `5432 1`, `8000 1` and `8081 1`, then `80 0` and `443 0`; the run printed exactly these six lines. Port 22 is limited to `ssh_cidr` in the security group, and the laptop's usual network is inside it, so there port 22 answers: that is why this step uses the hotspot, whose address is outside `ssh_cidr` (compare it with the file by eye, as in step 1). Ports 80 and 443 answering show that this network lets connections out, so a port that does not answer means something. UDP 443 (HTTP/3) is not scanned from outside, and `nmap` is neither installed nor needed.

**Step 24, on the server: ground truth on the host.** The first command lists the listening sockets and masks every address except `0.0.0.0`, `*`, `[::]` and the `127.x` ones (replace by hand any other address that remains before you paste); the second prints `0`.

```sh
sudo ss -ltnup | sed -E '/ (0\.0\.0\.0|127\.[0-9.]+)(%[A-Za-z0-9]+)?:[0-9]+ /!s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ip>/g; s/\[[0-9a-fA-F:]*[0-9a-fA-F]\]/[<ip>]/g'
sudo ss -ltn | grep -cE ':(5432|8000|8081) '
```

Expect listeners on TCP 80 and 443 and UDP 443 (held by Docker's proxy process or by Caddy), on TCP 22 (held by `sshd`, or by `systemd` when SSH is socket-activated), and the system resolver on a loopback address. A DHCP client or time-sync socket may also show. On the run the listeners were `docker-proxy` on 80/tcp, 443/tcp and 443/udp (IPv4 and IPv6), `sshd` and `systemd` on 22, `systemd-resolve` on two loopback addresses, `chronyd`, and `systemd-network` (DHCP, UDP 68); the count of listeners on 5432, 8000 and 8081 was `0`. What must hold is that nothing listens on 8000, 8081 or 5432.

**Step 25, on the server: the recreate check.** Recreating `cms` must not disturb Caddy or its certificate. Note the `STATUS` of `caddy` (for example `Up 20 minutes (healthy)`), recreate only `cms`, wait until it is healthy, and read the status again: the uptime of `caddy` must have kept counting, not restarted. Requests get a 502 for a few seconds while `cms` is replaced.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env ps caddy
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env up -d --force-recreate --no-deps --wait cms
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env ps
```

Then on the laptop run the certificate and edge groups, strict. Expect six `PASS` rows (`issuer`, `trust`, `http-redirect`, `health`, `blocked`, `slash`), `6 passed, 0 failed, 0 skipped`, `ALL PASS`. On the run the uptime of `caddy` kept counting (44 minutes, then 54) while `cms` was recreated, and the six rows passed.

```sh
bash prod/outside-check.sh demo.cropcms.com --only tls,edge
```

**Step 26, on the server: a placeholder page.** Caddy serves `/opt/cms/site` at `/` (mounted read-only at `/srv`, with `/index.html` as the fallback), and the directory is empty. Put one line in it, then open `https://demo.cropcms.com/` in a browser (or run the `curl` below on the laptop; it prints `200`).

```sh
echo 'Crop CMS API. Health check at /api/health.' > /opt/cms/site/index.html
```

```sh
curl -s -o /dev/null -w '%{http_code}\n' https://demo.cropcms.com/
```

The `curl` printed `200` on the run, as the Caddyfile predicts (`root * /srv`, then `try_files {path} /index.html` and `file_server`; the directory is a bind mount, so no restart is needed). The same fallback answers 200 with this page for any unknown path outside `/api`, so look at `/` only. Step 40 later replaced it with the real front end; the placeholder is kept as `index.placeholder.html` in the history folder.

**Step 27, the reboot check, last.** Run it only when steps 20-26 passed. Reboot the server and wait about two minutes; `ssh` drops at once, and the same `ssh` line as in step 2 (from `infra/` on the laptop, `AWS_PROFILE` exported) logs in again.

```sh
sudo reboot
```

Then, on the server, without starting anything by hand: `uptime -p` shows a few minutes (the reboot happened); `systemctl is-enabled docker` prints `enabled`; `swapon --show` lists `/swapfile` of 1G (the `/etc/fstab` entry comes from the server's first-boot script); both services show `healthy` in `ps` (allow up to a minute, as `cms` has a start period of 30 seconds); the `grep -ciE` line prints `0`, since the certificate is in the volume and the reboot must not ask for a new one (it can be above 0 only if the command runs within ten minutes of step 20, because `--since 10m` counts back from the moment the command runs). Record `available` from `free -m`.

```sh
uptime -p
systemctl is-enabled docker
swapon --show
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env ps
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env logs --since 10m caddy | grep -ciE 'obtaining|obtained'
free -m
```

That both services come back `healthy` on their own relies on `restart: unless-stopped` together with Docker being enabled at boot. On the run `uptime -p` said "up 1 minute", Docker was `enabled`, `/swapfile` was 1024M, both services were `healthy` without any command, the obtain/obtained count was `0`, and `free -m` showed 484 MiB available with swap at 0. Finish on the laptop with the strict run of step 21 (all groups): it must still end `ALL PASS`, and on the run it did.

### If a production-certificate step fails

None of these was seen on the real run; the certificate rows come from Let's Encrypt's published limits and Caddy's documented behaviour, and the port and reboot rows are the expected repairs, not seen either. The only failure met in steps 19-27, the hotspot timeout of step 21, is under "If something fails" at the end.

| Situation | Seen as | Repair |
|---|---|---|
| Typo in the `ACME_CA` URL | issuance errors in the log; the strict run fails | Stop Caddy as in the stop rules, fix the line, then `up -d --no-deps --wait caddy` as in step 20. This is the repair start. The attempt may count as a failure. |
| The staging certificate is still served after the switch | the strict `issuer` row says STAGING, and the log has no `certificate obtained successfully` | Not seen: the strict run that passed after step 20 showed the production issuer. Wait two more minutes and read the log again. An offline test with Caddy 2.11.7, made while the production-certificate steps were being checked and not on the real server, showed that Caddy ignores a staging certificate once the authority is production, so the volume steps below are probably never needed (unconfirmed); stop and ask before using them. |
| Production issuance fails (DNS, port 80 or 443, wrong name) | a challenge failure in the log | Stop Caddy at once so it stops retrying. Each failed authorization uses the hourly failure allowance (5 per name per hour, one refilled every 12 minutes); wait 12 minutes for every failure the log shows, fix the cause, then the repair start. It is not a weekly slot. |
| `too many certificates` for the exact set of names | log text with a retry time | Stop Caddy. The exact-set limit (5 per 7 days for exactly these names) refills one certificate per 34 hours and has no override; the registered-domain limit (50 per 7 days) has an override request, per the Let's Encrypt page. Put the staging line back and run `up -d --no-deps --wait caddy`, so the API answers (untrusted) meanwhile. `acme_ca` makes Let's Encrypt the only authority (see the `ACME_CA` row of [the variable table](operations.md#environment-variables)), and changing the set of names to get around the limit is deliberately not done. Re-plan the timing. |
| 22 (from a network outside `ssh_cidr`), 5432, 8000 or 8081 answers | step 23 or 24 | Stop. Read the security group in the console (read-only) and the `ss` listing again. |
| The server does not come back cleanly | a service is down, no swap, or SSH refused | Look at the instance status checks in the console and run `sudo journalctl -u docker`, then `up -d` from `/opt/cms/app` with the two flags. The data is on the database and in the volumes, so nothing is lost. |

**If the staging certificate persists (not seen, probably never needed).** Only while no production certificate exists, and as the repair start. Stop Caddy and copy the volume out first (the copy holds the certificate's private key: keep it on the server, never paste it; the first `docker run` downloads the small `busybox` image):

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env stop caddy
docker run --rm -v cms_caddy_data:/data -v /opt/cms:/out busybox tar czf /out/caddy_data.tgz /data
sudo chmod 600 /opt/cms/caddy_data.tgz
docker run --rm -v cms_caddy_data:/data busybox ls /data/caddy/certificates
```

The listing shows one directory per authority. Remove only the one whose name contains `staging` (the staging log line named it `acme-staging-v02.api.letsencrypt.org-directory`; use the exact name the listing shows), then start Caddy and go back to the log check of step 20:

```sh
docker run --rm -v cms_caddy_data:/data busybox rm -r /data/caddy/certificates/acme-staging-v02.api.letsencrypt.org-directory
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env up -d --no-deps --wait caddy
```

Whether Caddy keeps a staging certificate in storage after the switch is unconfirmed: it did not happen on the real run, and the per-authority directory layout above is expected from Caddy's behaviour but was not seen. Never delete the volume, never run `down -v`, and once a production certificate has been obtained never remove anything from the volume or recreate the certificate "to try again".

## The first admin and the demo member

The first admin and the shared demo member are created after the app is up; invites, roles and the starting budget are in [members and the token budget](operations.md#members-and-the-token-budget). Steps 28-37 create the admin and the demo member and put one question to the chat. Each step says where it is typed: on the server (bash, from `/opt/cms/app`) or on the laptop (zsh or bash, on any network that reaches the site; the hotspot is not needed). The laptop steps run in one terminal, in order, because the shell variables carry from one step to the next.

**How the secrets are handled.** A password or an invite code is read at a silent prompt (`read -rs`); an e-mail address is read at a visible one (`read -r`) and is never written in this document. The JSON body is built by `python3` from exported variables and sent from standard input (`curl --data @-`), and the `Authorization` header is handed to `curl` as a config stream (`-K <(...)`), so no secret is ever an argument of a command: none is in the shell history or on the command line of a process (a running `python3` does hold the exported variables in its environment, which is why `ps e` output is never pasted). A token is held in a shell variable only. A token lives 30 minutes: when a request answers `401`, log in again with the matching login block under "If a step of this section fails". Each laptop command prints only a status code (`000` means no answer at all) or a few non-secret fields, never a response body (a `422` body echoes back the values you sent).

**Do not paste into a chat or a ticket (this section):** invite codes, passwords, tokens, the admin's and the demo member's e-mail addresses, any response body, and the output of `unlock_login` (its error stream names the database host). Safe to share: HTTP status codes, the row count printed in steps 30 and 35, `tokens_budget_daily` and `tokens_used_today`, the time of the chat call, the `abstained` and `truncated` values, the number of documents and their citation keys (`S1`, ...), `free -m` and `docker compose ps`. The text of the chat answer may be shared only if the owner chooses.

**The gate, before step 28 (the owner reads and states; nothing is typed).** The chat call of step 34 is the only paid call of this section: one Anthropic call to classify the question, one to write the answer, and one OpenAI call to embed the question. The provider limits were last stated before the database steps, so state them again now. Both provider consoles (OpenAI and Anthropic) must show a monthly spend limit, and for each the owner says whether the limit is enforced (the provider refuses calls at the limit) or only shown (it informs, and the spending goes on). A limit that is shown but not enforced is a decision the owner records, with the reason, before step 34; it is never assumed to hold. A figure or a statement from an earlier day is not a reading. If a limit is missing or unreadable, or the owner cannot say whether it is enforced, stop (see the stop rules).

**Step 28, on the server: the invite for the admin.** `make_invite` prints the code once and stores only its hash, so copy it from the terminal (select it with the mouse) and paste it only at the silent prompt of step 29. It is one line of 43 characters (letters, digits, `-` and `_`), valid for one day and good for one signup. An invite makes a `member`, never an admin: step 30 promotes.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -m scripts.make_invite --days 1
```

**Step 29, on the laptop: sign up the admin.** Use your own address and a password from your password manager (8 to 128 characters). The command prints the status code only: expect `201`. The address is stored in lower case.

```sh
printf 'Invite code: '; read -rs INVITE_CODE; echo
printf 'Admin e-mail: '; read -r MEMBER_EMAIL
printf 'Admin password: '; read -rs MEMBER_PASSWORD; echo
export INVITE_CODE MEMBER_EMAIL MEMBER_PASSWORD
python3 -c 'import json,os;print(json.dumps({"email":os.environ["MEMBER_EMAIL"],"password":os.environ["MEMBER_PASSWORD"],"invite_code":os.environ["INVITE_CODE"]}))' | curl -s -o /dev/null -w '%{http_code}\n' -H 'content-type: application/json' --data @- https://demo.cropcms.com/api/members/signup
unset INVITE_CODE
```

**Step 30, on the server: make that member the admin.** The API never grants the admin role, so one `UPDATE` does it, from inside the running `cms` container. The address is typed at the prompt and reaches the container through standard input; the same letter case as in step 29 is not needed, because the command lower-cases it as signup did. It prints the number of rows changed: expect `1`. `0` means no member has that address (a typo, or step 29 did not print `201`): run this step again.

```sh
cd /opt/cms/app
printf 'Admin e-mail: '; read -r ADMIN_EMAIL
printf '%s\n' "$ADMIN_EMAIL" | docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -c 'import sys; from sqlalchemy import text; from app.auth.invite import normalise_email; from app.db.migrate_db import engine; c = engine.connect(); r = c.execute(text("UPDATE members SET role = :r WHERE email = :e"), {"r": "admin", "e": normalise_email(sys.stdin.readline())}); c.commit(); print(r.rowcount)'
```

**Step 31, on the laptop: log in as the admin and make the invite for the demo member.** The first command keeps the token in `ADMIN_TOKEN` and prints only its length: a number above 100. The second asks for a one-day invite for a plain `member` and keeps the code in `DEMO_INVITE`; it prints the length, `43`. A length of `0` means the request failed: see the table below.

```sh
ADMIN_TOKEN=$(python3 -c 'import json,os;print(json.dumps({"email":os.environ["MEMBER_EMAIL"],"password":os.environ["MEMBER_PASSWORD"]}))' | curl -s -H 'content-type: application/json' --data @- https://demo.cropcms.com/api/members/login | python3 -c 'import json,sys;print(json.load(sys.stdin).get("access_token",""))')
printf '%s\n' "${#ADMIN_TOKEN}"
DEMO_INVITE=$(curl -s -K <(printf 'header = "Authorization: Bearer %s"\n' "$ADMIN_TOKEN") -H 'content-type: application/json' --data '{"role":"member","expires_in_days":1}' https://demo.cropcms.com/api/members/invites | python3 -c 'import json,sys;print(json.load(sys.stdin).get("code",""))')
printf '%s\n' "${#DEMO_INVITE}"
```

**Step 32, on the laptop: sign up the shared demo member.** The address is a role-style one on your own domain; it needs no mailbox. The password comes from your password manager, is never written in the repo, the chat or a command line, and is shared by you alone with the people you let try the demo. Expect `201`.

```sh
printf 'Demo e-mail: '; read -r MEMBER_EMAIL
printf 'Demo password: '; read -rs MEMBER_PASSWORD; echo
INVITE_CODE=$DEMO_INVITE
export INVITE_CODE MEMBER_EMAIL MEMBER_PASSWORD
python3 -c 'import json,os;print(json.dumps({"email":os.environ["MEMBER_EMAIL"],"password":os.environ["MEMBER_PASSWORD"],"invite_code":os.environ["INVITE_CODE"]}))' | curl -s -o /dev/null -w '%{http_code}\n' -H 'content-type: application/json' --data @- https://demo.cropcms.com/api/members/signup
unset INVITE_CODE DEMO_INVITE
```

**Step 33, on the laptop: log in as the demo member and read the budget.** The second command prints `tokens_budget_daily` and `tokens_used_today` and nothing else: expect `100000 0`. The last line clears the e-mail and password; to log in again later, use the demo member's login block under "If a step of this section fails". The server stamps the budget from `TOKENS_BUDGET_DAILY` when the member signs up; `20000 0` means `cms` was started before that line was in `/opt/cms/.env` (see the table).

```sh
DEMO_TOKEN=$(python3 -c 'import json,os;print(json.dumps({"email":os.environ["MEMBER_EMAIL"],"password":os.environ["MEMBER_PASSWORD"]}))' | curl -s -H 'content-type: application/json' --data @- https://demo.cropcms.com/api/members/login | python3 -c 'import json,sys;print(json.load(sys.stdin).get("access_token",""))')
printf '%s\n' "${#DEMO_TOKEN}"
curl -s -K <(printf 'header = "Authorization: Bearer %s"\n' "$DEMO_TOKEN") https://demo.cropcms.com/api/members/me | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d.get("tokens_budget_daily"),d.get("tokens_used_today"))'
unset MEMBER_EMAIL MEMBER_PASSWORD
```

**Step 34, one chat question (the paid call; the owner sends it).** The decision about a limit that is only shown must already be recorded (the gate). On the server, read the memory before the call:

```sh
free -m
```

Then, on the laptop, put exactly one question as the demo member. `curl` prints the status and the time of the call (`time_total`, in seconds) and writes the answer to a private temporary file; the `python3` line prints the non-secret fields, then the answer text for you to read. Expect `status 200`, `abstained` `null`, `truncated` `false`, a non-empty `documents` list and keys such as `S1`. Caddy waits up to 120 seconds for the answer, and the command gives up after 150. On the real run the status was 200 after 18.149 s, with `abstained` `null`, `truncated` `false` and 7 documents (`S1` to `S7`).

```sh
CHAT_OUT=$(mktemp)
curl -s --max-time 150 -o "$CHAT_OUT" -w 'status %{http_code}, time_total %{time_total} s\n' -K <(printf 'header = "Authorization: Bearer %s"\n' "$DEMO_TOKEN") -H 'content-type: application/json' --data '{"question":"how hot should basil be?"}' https://demo.cropcms.com/api/chat
python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(json.dumps({"abstained":d.get("abstained"),"truncated":d.get("truncated"),"documents":len(d.get("documents",[])),"keys":[x["key"] for x in d.get("documents",[])]}));print(d.get("answer") or d.get("detail"))' "$CHAT_OUT"
rm -f "$CHAT_OUT"
```

Then read the budget again: `tokens_used_today` must be above 0, and `tokens_budget_daily` is still `100000`. A second question is allowed only if the first looks odd or slow, and three in all is the most. Then, on the server, read `free -m` again and record both `available` figures.

```sh
curl -s -K <(printf 'header = "Authorization: Bearer %s"\n' "$DEMO_TOKEN") https://demo.cropcms.com/api/members/me | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d.get("tokens_budget_daily"),d.get("tokens_used_today"))'
```

```sh
free -m
```

**Step 35, the published-only count.** On the server this prints the number of published documents, and on the laptop the number of documents the public list returns; the two numbers must be equal (61 on a freshly seeded database: the seed has 62 documents, and the unpublished draft is in neither number). Equal numbers show that the list holds published documents only; on the real server both printed 61.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -c 'from sqlalchemy import text; from app.db.migrate_db import engine; c = engine.connect(); print(c.execute(text("SELECT count(*) FROM items WHERE published")).scalar())'
```

```sh
curl -s https://demo.cropcms.com/api/items | python3 -c 'import json,sys;print(len(json.load(sys.stdin)))'
```

**Step 36, log hygiene, then clear the secrets.** On the server, both commands print a count and no log line: the first counts requests in the Caddy log that carry a token after the word `Bearer` (a `401` answer shows the bare word `Bearer` in its `WWW-Authenticate` header, which does not match), the second counts SQL text of a member insert in the `cms` log. Both must print `0`. Caddy writes the `Authorization` header of a request as `REDACTED` in its request log (seen in a local test of this Caddyfile); on the real server both counts were 0.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env logs caddy | grep -c 'Bearer [A-Za-z0-9_-]'
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env logs cms | grep -ci 'insert into members'
unset ADMIN_EMAIL
```

Then, on the laptop, remove every secret from the shell, and close the terminal:

```sh
unset ADMIN_TOKEN DEMO_TOKEN DEMO_INVITE INVITE_CODE MEMBER_EMAIL MEMBER_PASSWORD CHAT_OUT
```

**Step 37, on the server: the unlock command, written down.** Anyone who knows the demo member's address can lock the account with ten wrong logins within 900 seconds (the answer is then `429`, even for the right password); that is accepted, and this is the way out ([the lock and its recovery](operations.md#login-throttling)). Do not run it now. It prints `unlocked` or `nothing to unlock`, and an error line that names the database host (do not paste it); an admin's `POST /api/members/{id}/unlock` does the same. The address is an argument of this command (the script reads no standard input), so it shows in a process listing while the command runs; the shared demo address is not a secret.

```sh
cd /opt/cms/app
printf 'Locked e-mail: '; read -r LOCKED_EMAIL
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T cms python -m scripts.unlock_login "$LOCKED_EMAIL"
unset LOCKED_EMAIL
```

### What the chat costs and what it needs in memory

One question is one paid call to each provider. The classifier answers at most 256 tokens and the generator at most 1024 (`app/chat/llm.py`), and the measured median is 2771 tokens per question on the previous model (`docs/live-eval.md`; the current default has not been measured here, but the first real question counted 4021 tokens, so about 24 such questions fit in the 100000 a day). At the listed Haiku 5.5 price of $0.50 per million output tokens, which was read on 2026-10-12 and is unverified since, one question costs about $0.002 even if every token were billed at the output rate; the embedding of the question adds a few hundred tokens at $0.02 per million. The demo member's cap of 100000 tokens a day is therefore at most about $0.05 a day (concurrent requests can overshoot the cap), and the provider limits of the gate are the second bound. The cost per question is not confirmed: the month's total on the provider's usage page was accounted for by the earlier live-evaluation runs, and the usage rows after the first real question showed only "under one cent" for each provider, so its cost stays an unverified estimate.

Each login hashes the password with Argon2, about 64 MiB, and at most four hashes run at once, so a burst of logins stays near 325 MiB; that is a figure from a laptop and unconfirmed on the server. The steps hash four passwords, one after the other (two signups, two logins). On the real server `available` was 519 MiB before step 34 and 392 MiB after it (484 MiB after the reboot of step 27).

### If a step of this section fails

| Situation | Seen as | Repair |
|---|---|---|
| Signup `400` | step 29 or 32 prints `400` | The invite is unknown, used or expired, or the address is already registered. Make a new invite (step 28, or step 31 for the demo member); if the address is registered, the member exists, so go on. |
| Signup `422` | `422` | A field is refused: the password is under 8 characters, or the code is under 20. Never paste the body. |
| Step 30 prints `0` | no row changed | Wrong address, or step 29 failed: repeat step 30 with the address of step 29. |
| Admin login prints a length of `0` | step 31 | Wrong address or password (one `401` answer covers both), a lock (`429`), or an app error (an empty `SECRET_KEY` in `/opt/cms/.env` gives `500`). Each wrong login counts toward the lock, so retry once at most: repeat the first two lines of step 31, because `MEMBER_EMAIL` and `MEMBER_PASSWORD` are still set after step 29. If they were cleared or the terminal was replaced, use the admin's login block below the table. When the whole of step 31 was pasted as one block, the failed login also left `DEMO_INVITE` empty: once the admin token works, run the last two lines of step 31 again. If the retry also fails, stop and ask: the password cannot be changed through the API, and the last admin cannot be deleted. |
| Admin token length above 100, invite length `0` | step 31 | The login worked but the invite request failed: the member is not an admin (the route answers `403`; check that step 30 printed `1`, and repeat it if not), or the body was refused (`422`) or the app failed (`500`). Repeat the last two lines of step 31 after the cause is fixed. |
| Demo login prints a length of `0` | step 33 | Wrong address or password (one `401` answer covers both), a deleted member, a lock (`429`), or an app error (an empty `SECRET_KEY` in `/opt/cms/.env` gives `500`). Each wrong login counts toward the lock, so retry once at most, with the demo member's login block below the table, because step 33 cleared the variables. If the retry also fails, the demo password may have been mistyped at step 32: use the row "Wrong role, or a wrong demo account" below (delete the member as admin, then sign up again with a new invite). |
| Login or any call answers `429` | status `429` | The account is locked (ten wrong logins in 900 seconds), or the chat budget is spent. For the lock use step 37; the chat budget resets when the day changes in the database. |
| Token calls answer `401` | status `401` | The token is older than 30 minutes: log in again with the matching block below the table (the demo member's for `DEMO_TOKEN`, the admin's for `ADMIN_TOKEN`). |
| Step 32 failed after it cleared `DEMO_INVITE` | the signup printed anything but `201` | Make a new demo invite first: run the last two lines of step 31 (they need `ADMIN_TOKEN`; if it is unset or older than 30 minutes, run the admin's login block below the table first), then repeat step 32. |
| `tokens_budget_daily` is `20000` | step 33 | Log in as the admin and raise this member's budget to 100000 (the blocks below). For members who sign up later, first run the `up -d --no-deps --wait` command of step 20 with `cms` in place of `caddy`, so the new value is read. |
| Chat `503` | `status 503` | A provider key is missing or invalid, or a provider limit is reached; the cause is in the `cms` log, not in the answer. Do not retry in a loop. Step 13 shows whether the OpenAI key is there. |
| Chat `200` with `abstained` set | `abstained` is not `null` | The question matched no topic: not an outage. Check that step 17 still reports `0 to embed` before a second question. |
| Chat `413` | `status 413` | Not expected for this corpus; stop and ask. |
| Wrong role, or a wrong demo account | the wrong member shows in the list | Delete it as admin (the block below), which is audited, then make a new invite. There is no route that changes a password: to rotate the demo password, delete the member and sign up again with a new invite. |

To log in as the demo member again (after step 33 cleared the variables, or when the token is older than 30 minutes), type the address and password again. The block keeps only the token in `DEMO_TOKEN`, clears the e-mail and password, and prints the token's length (a number above 100; `0` means the login failed).

```sh
printf 'Demo e-mail: '; read -r MEMBER_EMAIL
printf 'Demo password: '; read -rs MEMBER_PASSWORD; echo
export MEMBER_EMAIL MEMBER_PASSWORD
DEMO_TOKEN=$(python3 -c 'import json,os;print(json.dumps({"email":os.environ["MEMBER_EMAIL"],"password":os.environ["MEMBER_PASSWORD"]}))' | curl -s -H 'content-type: application/json' --data @- https://demo.cropcms.com/api/members/login | python3 -c 'import json,sys;print(json.load(sys.stdin).get("access_token",""))')
printf '%s\n' "${#DEMO_TOKEN}"
unset MEMBER_EMAIL MEMBER_PASSWORD
```

To find a member's number, raise a budget or delete a member, log in as the admin again; the first block does that and lists the members. The list shows each member's number, role, whether the member is active, and the address (on your screen only). An admin cannot delete themselves, and the last admin cannot be deleted.

```sh
printf 'Admin e-mail: '; read -r MEMBER_EMAIL
printf 'Admin password: '; read -rs MEMBER_PASSWORD; echo
export MEMBER_EMAIL MEMBER_PASSWORD
ADMIN_TOKEN=$(python3 -c 'import json,os;print(json.dumps({"email":os.environ["MEMBER_EMAIL"],"password":os.environ["MEMBER_PASSWORD"]}))' | curl -s -H 'content-type: application/json' --data @- https://demo.cropcms.com/api/members/login | python3 -c 'import json,sys;print(json.load(sys.stdin).get("access_token",""))')
curl -s -K <(printf 'header = "Authorization: Bearer %s"\n' "$ADMIN_TOKEN") https://demo.cropcms.com/api/members | python3 -c 'import json,sys;[print(m["id"],m["role"],m["is_active"],m["email"]) for m in json.load(sys.stdin)]'
```

To raise a budget to 100000, type the number at the prompt (the answer is `200`):

```sh
printf 'Member number: '; read -r MEMBER_ID
curl -s -o /dev/null -w '%{http_code}\n' -X PATCH -K <(printf 'header = "Authorization: Bearer %s"\n' "$ADMIN_TOKEN") -H 'content-type: application/json' --data '{"tokens_budget_daily":100000}' https://demo.cropcms.com/api/members/"$MEMBER_ID"
```

To delete a wrong member (the answer is `204`), type its number at the prompt:

```sh
printf 'Member number: '; read -r MEMBER_ID
curl -s -o /dev/null -w '%{http_code}\n' -X DELETE -K <(printf 'header = "Authorization: Bearer %s"\n' "$ADMIN_TOKEN") https://demo.cropcms.com/api/members/"$MEMBER_ID"
```

When done, clear the shell again:

```sh
unset ADMIN_TOKEN MEMBER_EMAIL MEMBER_PASSWORD MEMBER_ID
```

## Deploying the frontend

Steps 38-45 put the built app of the `crop-cms-frontend` repository on the server, check it, and rehearse the way back. No container changes: Caddy serves `/opt/cms/site` (mounted read-only at `/srv`), so a deploy only copies files into that directory.

**Status: run on the real server.** Steps 38-44 were run by the owner, except the outside check of step 42, which an AI assistant ran for the owner (the build on 2026-10-23, the checks and the rollback rehearsal by 2026-10-26), and https://demo.cropcms.com serves the real frontend (the first deploy was build commit `b857200`; the live build is `c7c0028`, after four later runs of steps 38-42 on 2026-11-03, 2026-11-05, 2026-11-08 and 2026-11-12, called redeploy #1 to #4 below). The first run found five defects in this text, now fixed in it: a laptop with no `nvm`, the direction of the `rsync` itemize symbol on a push (`<f`, not `>f`), the commit guard of step 41 (b) that fired when the frontend checkout had moved to another branch, the mode of `index.html` in step 41 (f), and the session-expiry row of step 43. The corrected blocks of steps 38 and 41 (a) and (b) were first tested on a scratch copy only; steps 38-42 then ran on the server four more times (redeploy #1 to #4). Not run: step 45, and [the tar fallback](#if-the-server-has-no-rsync). The handling of `robots.txt` in step 40 and step 42 ran on the server in redeploy #1 to #4: the live `/robots.txt` is a real file and answers `HTTP/2 200` with `content-type: text/plain; charset=utf-8` and with two lines, `User-agent: *` and an empty `Disallow:` (recorded in all four). Its copy in the tar fallback was checked on scratch copies on the laptop only (a local `rsync` between two folders, a local web server). Before redeploy #1 the live `/robots.txt` answered with the page (observed on 2026-11-03: `200`, `text/html`, 900 bytes). Not confirmed: that the server's `rsync` writes each file under a temporary name and renames it. The measurements and the browser results are under [What was verified on the server](#what-was-verified-on-the-server).

How it works. The build happens on the laptop from a clean, pulled `main`; the copy is `rsync` over SSH, because SSH is open only from `ssh_cidr`, so CI cannot deploy. The copies are chained with `&&` in this order: `assets/` (hashed names: a file with a new name is new, and one with an old name has the old contents), then `favicon.svg`, then `robots.txt`, then `index.html` last, so a failed copy stops the next one and a visitor gets either the old page with its old files or the new page with its new files. Old files are never deleted in a normal deploy: a stale tab keeps working and a rollback is one file swap. The server keeps `/opt/cms/index-history/`, outside the served directory: one copy of each page (`index.html`) that has been live, named for the commit of the build it contains (`index.b857200.html`; `index.placeholder.html` for the first one), a list of what those pages name, and an append-only `deployed.log` (UTC time and commit per deploy).

Every laptop command uses the variables defined in these steps (`INFRA`, `FRONT`, `SSH_KEY`, `SITE_HOST`, `SHA`) and none contains a `<...>` placeholder, so it pastes into zsh and bash. Use one laptop terminal for steps 38-42, so the variables stay set. A failed connection must not look like a clean result, so the copies and check 41 (a) print their exit code, and check 41 (d) ends with a line of its own.

**Step 38, on the laptop: build.** Start in `infra/` (the terminal of step 1, with `AWS_PROFILE` exported). The first block finds the frontend checkout next to this repository (type its path instead if yours is elsewhere, for example `FRONT=/Users/you/code/crop-cms-frontend`), moves to a clean, pulled `main` and stores the build's 7-character commit in `SHA`, which names the build everywhere below. `git status --porcelain` must print nothing and the last line prints the 7 characters: write them down. `SHA` must stay the value printed here; never compute it again from the checkout later, which may by then be on another branch.

```sh
unset SHA
INFRA=$(pwd)
FRONT=$(cd ../../crop-cms-frontend && pwd)
test -n "$FRONT" && cd "$FRONT" && git switch main && git pull --ff-only && git status --porcelain && SHA=$(git rev-parse --short=7 HEAD) && echo "$SHA"
```

The build needs the Node version in the frontend's `.nvmrc`. The block runs `nvm use` if `nvm` is installed (the owner's laptop has none), then builds only if `node -v` equals the version in `.nvmrc`; otherwise it prints a `STOP` with both versions: stop and ask, and do not build with another Node. The block stops with a `STOP` if `FRONT` is empty or not a folder; otherwise it removes `dist/` first, so after a Node `STOP` (or a failed `npm ci` or build) no old build is left for the guards below to pass; they then print `No such file or directory` errors and counts of `0` (a `none` printed beside those errors means nothing), which is also a stop. A carriage return at the end of `.nvmrc` is ignored. `npm ci` may print `EBADENGINE` warnings (development tools that want a newer Node than `.nvmrc`) and a count of vulnerabilities; neither blocks the build, and `npm audit fix` must not be run, because it would change the lockfile.

```sh
if test -n "$FRONT" && cd "$FRONT"; then
  rm -rf ./dist
  if command -v nvm >/dev/null 2>&1; then nvm use; fi
  if [ "v$(tr -d 'v \r\n' < .nvmrc)" = "$(node -v)" ]; then npm ci && npm run build; else echo "STOP: node $(node -v) is not the version in .nvmrc, $(cat .nvmrc)"; fi
else
  echo "STOP: FRONT is not set to the frontend folder"
fi
```

Then the guards. In order, they print the number of files (96 at commit b857200; write it down), the size in kilobytes, `none` (the bundle holds no secret or local address), `1` (the number of script files) and the names of the two files the page loads (`index-BfahRFuG.js` and `index-C9vu6WXt.css` at commit b857200; write them down). On macOS `wc` pads its number with spaces.

```sh
find dist -type f | wc -l
du -sk dist
grep -rlE 'VITE_|127\.0\.0\.1|localhost:8000' dist || echo none
find dist/assets -name '*.js' | wc -l
ls dist/assets | grep -E '^index-'
```

Stop if the block printed `STOP` or the build failed, if the checkout is not clean, if the `grep` prints a file name instead of `none`, or if the script count is not `1`. The count matters because the list of names that step 41 (c) builds reads only the page and the stylesheets: a second script file (a code-split chunk) would not be on it, and checks 41 (d) and 45 would report a live file as unreferenced.

**Step 39, on the server: read-only checks, then make sure the live page is saved.** Log in as in step 2. The first block prints: the path of `rsync` (`/usr/bin/rsync`; if nothing prints, use [the fallback](#if-the-server-has-no-rsync)); the directory (`drwxr-xr-x ... ubuntu ubuntu`, so no `sudo` is needed); the contents (on the first deploy only `index.html`); and the disk, the memory and Docker's usage, to compare with step 41 (f). Stop if `df` shows more than 85 percent used.

```sh
command -v rsync
ls -ld /opt/cms/site
ls -la /opt/cms/site
df -h /
du -sk /opt/cms/site
docker system df
free -m
```

The history folder comes next. The loop prints a line for each history file whose bytes equal the live page, so it prints one line when the live page is already saved, two when two history files hold identical bytes (fine), and none when it is not saved. On the first deploy the folder is empty and the live page is the placeholder, so nothing prints.

```sh
H=/opt/cms/index-history
mkdir -p "$H"
ls -la "$H"
for f in "$H"/index.*.html; do [ -e "$f" ] && cmp -s "$f" /opt/cms/site/index.html && echo "live page is saved as $f"; done
```

If the loop printed nothing, save the live page. On the first deploy (the folder was empty), run this; it refuses if `index.placeholder.html` exists or the live page is an app build:

```sh
H=/opt/cms/index-history
if [ ! -e "$H/index.placeholder.html" ] && ! grep -q 'id="root"' /opt/cms/site/index.html; then cp -p /opt/cms/site/index.html "$H/index.placeholder.html" && echo "saved as index.placeholder.html"; else echo "STOP: this is not the first deploy"; fi
```

On a later deploy, a page with no history file means someone changed it by hand or an earlier run was interrupted; do not guess its build, save it under the time instead:

```sh
H=/opt/cms/index-history
cp -p /opt/cms/site/index.html "$H/index.unsaved-$(date -u +%Y%m%dT%H%M%SZ).html"
```

**Step 40, on the laptop: dry run, then copy.** `terraform output` needs the AWS profile as in step 2 (run the `aws login` line of step 1 again if the session has expired). The key file is the one of step 2: its name is your choice, so use yours in place of `cropcms_ed25519_v2`. The server address stays in `SITE_HOST` and is never printed: the last line prints `SITE_HOST is set` and nothing else. If the key has a passphrase, load it into the agent with `ssh-add "$SSH_KEY"` right after this block, before the dry run. On the real run the first copy failed once before `ssh-add` and passed after it; the cause was not established, and `ssh` and `rsync` still asked for the passphrase afterwards.

```sh
export AWS_PROFILE=cropcms
cd "$INFRA"
SSH_KEY=~/.ssh/cropcms_ed25519_v2
SITE_HOST=ubuntu@"$(terraform output -raw elastic_ip)"
test "${#SITE_HOST}" -gt 7 && echo "SITE_HOST is set"
```

The dry run changes nothing and has no `--delete`, so it cannot remove a file. `-c` compares contents, so a font file that the build rewrote unchanged (with a new modification time) is not sent again. The dry run lists the files that would be copied, each as a line starting with `<f` (all of them on the first deploy, 96 at commit b857200; on a later one the page and, only if the build changed them, the new script and the new stylesheet, and `robots.txt` the first time a build that has it is deployed, as at commit `fe6614b`, plus the fonts only if the build changed them; a scratch copy listed exactly those four files, and the real server's lists were seen in all four redeploys (counts and the symbols of `index.html` are under [What was verified on the server](#what-was-verified-on-the-server)); a push prints `<`, where a copy between two folders on one machine prints `>`), with a line for each new directory (lines starting `.f` or `.d` only set a time and copy nothing), and ends with `exit: 0`. Stop if any line says `deleting` or the exit code is not `0`.

```sh
rsync -rltcn --itemize-changes -e "ssh -i $SSH_KEY" "$FRONT/dist/" "$SITE_HOST:/opt/cms/site/"; echo "exit: $?"
```

The copy is one chained line. It must end with `exit: 0`; `--stats` prints the number of files and bytes sent (write them down, with the clock time the copy took). Any other code means a copy failed and the copies after it did not run; in particular, if the last line is not `exit: 0`, `index.html` was not copied. The order is `assets/`, `favicon.svg`, `robots.txt`, `index.html`; a checkout older than the build that added `robots.txt` has no such file, and then the third `rsync` exits `23` and `index.html` is not copied (seen on scratch copies with the laptop's `rsync`, not on the server); the Caddy rule that serves the page for any unknown path also serves it for `/robots.txt` until the file is on the server. If a copy or a login fails, paste only the `exit:` number: the error line can contain the server address, which this document says never to paste. On the real run `ssh-add` had not been run in that terminal: `assets/` copied, the next `rsync` failed with exit 255 and `index.html` was not copied, and the same line ended `exit: 0` after `ssh-add`. The cause was not established.

```sh
rsync -rltc --stats -e "ssh -i $SSH_KEY" "$FRONT/dist/assets/" "$SITE_HOST:/opt/cms/site/assets/" && rsync -lt -e "ssh -i $SSH_KEY" "$FRONT/dist/favicon.svg" "$SITE_HOST:/opt/cms/site/favicon.svg" && rsync -lt -e "ssh -i $SSH_KEY" "$FRONT/dist/robots.txt" "$SITE_HOST:/opt/cms/site/robots.txt" && rsync -lt -e "ssh -i $SSH_KEY" "$FRONT/dist/index.html" "$SITE_HOST:/opt/cms/site/index.html"; echo "exit: $?"
```

**Step 41, verify, then record.** Six parts, each with its limit. (a) and (b) are on the laptop, (c) on the server, (d) on the laptop, (e) and (f) on the server.

*(a) Laptop, content check.* It compares file contents (`-c`, modification times are ignored). It prints `exit: 0` and `no file differs` (that line is printed only when the exit code is `0`); any line starting with `<` is a file of the build that is missing or different on the server (a `<f+++++++ robots.txt`, a new file, means the file is not on the server, so the chain of step 40 did not copy it; the block also catches `>`, which a copy between two folders on one machine prints). It does not see extra files on the server; that is (d).

```sh
CHECK=$(rsync -rlcn --itemize-changes -e "ssh -i $SSH_KEY" "$FRONT/dist/" "$SITE_HOST:/opt/cms/site/"); RC=$?; echo "exit: $RC"
printf '%s\n' "$CHECK" | grep '^[<>]' || test "$RC" -ne 0 || echo "no file differs"
```

*(b) Laptop, record the page under the build's name,* only after (a) passed. The commit comes from `SHA`, the value step 38 printed (never compute it again from the checkout, which may be on another branch by now), so nothing is typed. The laptop sends the SHA-256 of `dist/index.html` with it, and the script on the server refuses unless the live page has the same SHA-256, so the guard rests on the files and not on the state of the checkout. The script also refuses a name that is not 7 lowercase hexadecimal characters (an unset `SHA` is refused too; the letters are listed one by one, because in some locales the range `a-f` also matches capitals), and a name whose history file already exists with different bytes (the name belongs to another build, or `SHA` is stale). It prints `saved as index.` followed by the commit and `.html`, and adds a line with the UTC time and the commit to `deployed.log`. The laptop hashes with `shasum -a 256` and the Ubuntu server with `sha256sum`; both print the 64 hexadecimal characters first, and `cut` keeps only those.

```sh
DIST_SUM=$(shasum -a 256 "$FRONT/dist/index.html" | cut -d' ' -f1)
ssh -i "$SSH_KEY" "$SITE_HOST" bash -s "$SHA" "$DIST_SUM" <<'EOF'
SHA=$1
DIST_SUM=$2
H=/opt/cms/index-history
case "$SHA" in
  [0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef]) ;;
  *) echo "STOP: the build name is not 7 hex characters"; exit 1 ;;
esac
LIVE_SUM=$(sha256sum /opt/cms/site/index.html | cut -d' ' -f1)
if [ -z "$DIST_SUM" ] || [ "$LIVE_SUM" != "$DIST_SUM" ]; then
  echo "STOP: the live page is not the same file as dist/index.html"; exit 1
fi
if [ -e "$H/index.$SHA.html" ] && ! cmp -s "$H/index.$SHA.html" /opt/cms/site/index.html; then
  echo "STOP: index.$SHA.html exists and differs from the live page"; exit 1
fi
cp -p /opt/cms/site/index.html "$H/index.$SHA.html" && echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $SHA" >> "$H/deployed.log" && echo "saved as index.$SHA.html"
EOF
```

*(c) Server, the list of names the history refers to.* It collects every `/assets/...` name in the live page and in every history page, adds every name those stylesheets load (the fonts), then `./index.html` and `./favicon.svg`, in C order. `robots.txt` is left off on purpose: no page names it, and (d) already subtracts the build's own files, so a `robots.txt` that a later build drops shows up there as an extra to read. The last command prints the number of names: 96 after the first deploy of a build with 96 files (b857200, which had no `robots.txt`); with `robots.txt` in the build, a first deploy gives a count one below the file count of step 38 (inferred from this logic and a scratch copy, not seen on the server; a later deploy also lists the earlier builds' names). It is the list that (d), (e) and the prune of step 45 compare against.

```sh
H=/opt/cms/index-history
cd /opt/cms/site
grep -ho '/assets/[A-Za-z0-9._-]*' index.html "$H"/index.*.html | LC_ALL=C sort -u > "$H/referenced.top"
grep -ho '/assets/[A-Za-z0-9._-]*' $(grep '\.css$' "$H/referenced.top" | sed 's#^/##') </dev/null | cat "$H/referenced.top" - | sed 's#^/#./#' | LC_ALL=C sort -u > "$H/referenced.txt"
printf './index.html\n./favicon.svg\n' >> "$H/referenced.txt"
LC_ALL=C sort -u -o "$H/referenced.txt" "$H/referenced.txt"
wc -l "$H/referenced.txt"
```

*(d) Laptop, extras check.* The laptop sends its sorted list of the build's files to the server, which prints the files that are on the server, not in the build and not in the list of (c). It must print nothing except its last line, `extras check finished`; without that line the check did not run to the end. Empty means every extra file is an asset of the live build or of a build whose page is in the history. It does not show that an extra file's content is unchanged since its own deploy ((a) covers only the current build's files). Every `sort` and `comm` runs with `LC_ALL=C` on both sides, because in another locale the sort orders differ and `comm` then prints false names (in check (e), the two `index-` files).

```sh
(cd "$FRONT/dist" && find . -type f | LC_ALL=C sort) | ssh -i "$SSH_KEY" "$SITE_HOST" 'H=/opt/cms/index-history; T=$(mktemp) && (cd /opt/cms/site && find . -type f | LC_ALL=C sort > "$T") && LC_ALL=C comm -13 - "$T" | LC_ALL=C comm -23 - "$H/referenced.txt" && echo "extras check finished"; rm -f "$T"'
```

*(e) Server, rollback-safe check.* It prints the names in the list of (c) that are not on disk. It must print nothing: every remembered build's files are present by name (not necessarily intact).

```sh
H=/opt/cms/index-history
cd /opt/cms/site && find . -type f | LC_ALL=C sort | LC_ALL=C comm -13 - "$H/referenced.txt"
```

*(f) Server, measurements.* The file count equals step 38's number on the first deploy (a later deploy leaves the earlier builds' files in place, so it is higher). The second count must be `0`: no file lacks read permission for everyone. On the real run `index.html` kept the placeholder's mode (`ubuntu:ubuntu 664`), because `rsync -rlt` without `-p` leaves an existing file's mode alone; a file the copy creates takes the build's mode. Both pass the check, and the Caddy container runs as root anyway. Record the file count, `df` before (step 39) and after, the site's `du`, rsync's byte count and the time the copy took. `docker system df` must be unchanged: no image is built.

```sh
find /opt/cms/site -type f | wc -l
find /opt/cms/site -type f ! -perm -444 | wc -l
stat -c '%U:%G %a' /opt/cms/site /opt/cms/site/index.html
df -h /
du -sk /opt/cms/site
docker system df
```

**Step 42, on the laptop, from the repository root: from outside.** Step 40 left the terminal in `infra/`, so `cd ..` first. The first command must end with `ALL PASS` (four rows: `shell`, `deep-link`, `asset-js`, `asset-css`; see the table under step 12). The second reads the live page and compares the script it names with the one in the build: it prints `the live page names this build's script`, or a `STOP`.

```sh
cd ..
bash prod/outside-check.sh demo.cropcms.com --only spa
test "$(curl -s https://demo.cropcms.com/ | grep -o '/assets/index-[A-Za-z0-9_-]*\.js')" = "/assets/$(ls "$FRONT/dist/assets" | grep -E '^index-.*\.js$')" && echo "the live page names this build's script" || echo "STOP: the live page names another script"
```

Then `robots.txt`, with `curl` only (a `GET`; `FRONT` is still set from step 38). The first command prints the status line, the content type and the two lines of the file, and nothing else. The second compares the live file with the build's, byte for byte apart from trailing newlines.

```sh
curl -s -i https://demo.cropcms.com/robots.txt | tr -d '\r' | grep -iE '^(HTTP|content-type:|user-agent:|disallow:)'
test "$(curl -s https://demo.cropcms.com/robots.txt)" = "$(cat "$FRONT/dist/robots.txt")" && echo "robots.txt is this build's file" || echo "STOP: robots.txt is not this build's file"
```

Expected, and seen on the live site after the copy in all four redeploys:

```text
HTTP/2 200
content-type: text/plain; charset=utf-8
User-agent: *
Disallow:
robots.txt is this build's file
```

The content type was seen on a local Caddy of the same image as the server's (`text/plain; charset=utf-8` for `/robots.txt`); on the live site after the copy the status line `HTTP/2 200` and the same type were observed in redeploy #1 to #4 (with `cache-control: no-cache` in redeploy #1). A scratch run of the two commands against a local web server printed the two lines and `robots.txt is this build's file` for the file, and `STOP` when the path answered with other content. Before redeploy #1 the live site answered `200` with the page for this path (a public `GET` on 2026-11-03 returned `HTTP/2 200`, `content-type: text/html; charset=utf-8`, `cache-control: no-cache` and 900 bytes), so the two lines were missing and the `STOP` would have printed (inferred, not run). If `STOP` prints after the copy of step 40, the file did not reach the server: run step 41 (a).

**Step 43, the owner's browser checklist.** Use a private window, so a placeholder page cached earlier is not shown (until the Caddy change of [steps 46-52](#changing-the-caddy-configuration) was rolled out on 2026-10-31, the proxy sent no `Cache-Control` header for the page, so a browser that loaded the placeholder, or any earlier build, could keep showing it for hours, and after a later deploy a private window or a hard reload was needed too; after the rollout the header is `no-cache` and the browser asks the server before it reuses the page; a copy stored before the rollout has no `no-cache`, so the first visit after the rollout may still need a hard reload or a private window; this is read from the HTTP caching rules and was not tested in a browser). Do it on a laptop and on a phone, in light and in dark. The questions are paid calls of about 4,000 tokens each: ask one per device, not more (step 34 shows what the budget allows).

| Check | You should see |
|---|---|
| Open `https://demo.cropcms.com/` | the login page, not the line "Crop CMS API. Health check at /api/health." Expected for build `c7c0028`: under the logo two lines, "Ask about growing crops." then "Answers mostly from journal articles and FAO data."; in the card above the form an `Info` icon and "Demo login? Use the provided credentials." (one line on a normal phone or laptop width, two lines only below about 349 px wide). What was seen on the live build is under [What was verified on the server](#what-was-verified-on-the-server). The owner's browser result for this row on `c7c0028` is not reported. |
| Paste the e-mail and password of the demo member made in step 32, from where you keep them. At most two wrong attempts in all: ten wrong logins within 900 seconds lock the account for everyone (step 37). | the Ask page with "Signed in as" and "Tokens used today: N / M" |
| Ask one question, for example the one of step 34 | the wait (about 18 seconds on the first real question, with "Waiting for the answer..."; expected, read from the frontend's code and tests and not yet seen on the live site: at about 8 seconds the line changes once to "Still working on your answer. This can take a while."), then an answer with citations and a "Sources" heading; "Tokens used today" has gone up |
| Open Library; open a crop and a topic; reload the page on `/library/basil/watering-needs` | the crops, then the topic, and the reload still loads the app (the deep link works) |
| Choose Dark in the account menu, then reload | the choice stays, with no flash of the light page |
| 30 minutes after the login, reload the page (or ask a question) | back to the login page with "Your session expired. Please log in again." |
| Open the browser console during all of the above | no errors |

The browser checklist has not been reported for redeploy #1 to #4, except the owner's report on build `f3753b0` (told once under [What was verified on the server](#what-was-verified-on-the-server)).

The token lives a fixed 30 minutes from the login, with no refresh, and the frontend ends the session when a call that checks the token answers 401. Clicking Library does not do that, because the Library reads (`/crops`, `/items`, `/retrieval/...`) are public, and the Ask page makes no call when it opens; a reload asks `/members/me`, and the first question would be refused before the paid call (read from the code, not tried). An iPhone returned to the login page after 30 minutes in a background tab without the notice. The notice is state held in memory, set only by a 401 during that page load, so the tab's `sessionStorage` (which holds the token) was most likely gone; this is not verified, and it is a note for the frontend, not a deploy defect.

Record the device, the browser and the result of each row. Optional: the passes of `docs/manual-checks.md` in the frontend repository in Safari and Firefox (Firefox has not been tested), and a pass with a screen reader.

**Step 44, on the server: rehearse the rollback once.** A rollback copies a history page beside `index.html` and renames it over the live page, so it is one atomic swap and no asset is touched. The block takes the build name from `SHA`; for the rehearsal the name is `placeholder`. For a later rollback set `SHA` to the build's 7 characters (`ls /opt/cms/index-history` and `deployed.log` list the builds, in order) and check afterwards that step 41 (e) still prints nothing. The page is copied without `-p`, so its modification time is now.

```sh
H=/opt/cms/index-history
SHA=placeholder
if [ -f "$H/index.$SHA.html" ]; then cp "$H/index.$SHA.html" /opt/cms/site/.index.tmp && mv -f /opt/cms/site/.index.tmp /opt/cms/site/index.html && echo "live page is now index.$SHA.html"; else echo "STOP: $H/index.$SHA.html does not exist"; ls "$H"; fi
```

On the laptop, `curl -s https://demo.cropcms.com/` now prints the placeholder line. Before the link is sent to anyone, a minute of placeholder is acceptable. Then put the build back with the `index.html` copy of step 40 on its own (on the laptop, in the terminal of steps 38-42):

```sh
rsync -lt -e "ssh -i $SSH_KEY" "$FRONT/dist/index.html" "$SITE_HOST:/opt/cms/site/index.html"; echo "exit: $?"
```

Check `exit: 0`, then step 41 (a), then the history block of step 39 (it sets `H`), whose loop must print the line for the build's history file. Do not repeat 41 (b): the build's page is already saved.

**Step 45, on the server: prune, only when needed.** Never in a normal deploy. Run it only when `du -sk /opt/cms/site` is above 51200 (50 MB) or `df` shows more than 85 percent used. Run step 41 (c) first, so the list of names is current; the listing below reads it as (c) last left it. It lists the files under `assets/` that no live or history page, and no stylesheet they load, names. To forget a build, delete its history file first and run step 41 (c) again: its files are then unreferenced. Read the list before anything is removed; the first block prints its length and the names.

```sh
H=/opt/cms/index-history
cd /opt/cms/site && find ./assets -type f | LC_ALL=C sort | LC_ALL=C comm -23 - "$H/referenced.txt" > "$H/prune.txt"
wc -l "$H/prune.txt"
cat "$H/prune.txt"
```

Only if every name in the list is a file you mean to lose, remove them, then run step 41 (c), (d) and (e) again; (e) must still print nothing. Files outside `assets/` are never in this list; remove an extra from (d) by hand after reading it.

```sh
H=/opt/cms/index-history
cd /opt/cms/site && while IFS= read -r f; do rm -f -- "$f"; done < "$H/prune.txt"
```

### Deploying with spa-deploy.sh

`prod/spa-deploy.sh` does the server's part of steps 39-41 and the rollback of step 44, one command per action, on a tarball of the build. `check` reads a tarball and changes nothing; `deploy` saves an unsaved live page as step 39 does, copies in the order of step 40 (`assets/`, then `favicon.svg` and `robots.txt`, then `index.html` last, each file written under a temporary name in its own folder and renamed into place), then runs checks 41 (a) to (f) and records the page as 41 (b) does. Check (a) runs twice: (a1) compares every file other than `index.html` before the page is swapped, (a2) compares the page after. Check (f) skips `docker system df`: the script never runs Docker. Steps 38-45 stay as the fallback.

**Status: tested in a container only.** `bash prod/check.sh` runs `prod/spa-deploy.test.sh`, which deploys, refuses and rolls back test builds in a throwaway `ubuntu:24.04` container, as user `ubuntu`, on the `/opt/cms` paths below. It has not yet run on the real server.

What it keeps:

- `/opt/cms/deploy-state/`: `LIVE` (the build last deployed or rolled back to), `PIN` (written by `rollback`), `STOP` (the time and the reason a safety check failed) and `lock`. Every command except `status` takes the lock; a second command while it is held prints `busy` and exits `75` without changing anything.
- `/opt/cms/spa-staging/`: one folder per run, removed when the run ends. A run killed with `kill -9` leaves its folder behind, and may leave a `.spa-deploy.tmp` in `/opt/cms/site`, `/opt/cms/site/assets` or `/opt/cms/index-history`; delete it by hand. Check (d) of the next deploy stops on one left in `/opt/cms/site` or its `assets/` folder, but nothing reports one left in `/opt/cms/index-history`. Caddy does not serve the staging folder.
- It never deletes anything under `/opt/cms/site` or `/opt/cms/index-history` except its own `.spa-deploy.tmp`.

`deploy` refuses while `STOP` is set, and while `PIN` is set unless it is given `--override-pin` (the PIN then stays). It writes `STOP` and stops when:

- before anything on the site changes: `df` shows more than 85 percent of `/` used; the tarball's SHA-256 is not the one given; the tarball unpacks to more than 20 MiB; it holds anything but the folders `./` and `./assets/` and the plain files `./index.html`, `./favicon.svg`, `./robots.txt` and `./assets/` followed by a name of letters, digits, `.`, `_` and `-` that starts with a letter or digit; it has no `./index.html` or no `./favicon.svg`; `index.<commit>.html` exists in the history with other bytes; or an asset of the build exists on the site with other bytes;
- after the copies, before the swap: check (a1) fails, so the old page keeps loading its old files;
- after the swap: check (a2) or (b) to (f) fails. The new page then stays live, and the reason says which check failed;
- at any point after the STOP and PIN refusals, the run ends in an error no check names, or gets a hangup, an interrupt, a `kill` or a broken pipe (for example an `ssh` connection that drops mid-deploy): the reason is then `deploy ended unexpectedly` with the exit code. A `kill -9` or an out-of-memory kill cannot be caught: it leaves no `STOP`, so after one read `status` and compare the live page with step 42.

The exit codes are `0` (done), `1` (refused or failed), `2` (wrong arguments) and `75` (busy). `SPA_DEPLOY_TEST_DF` and `SPA_DEPLOY_TEST_ALTER_A1` exist for the test only; never set them on the server.

**Install, once, on the server.** The script runs as a copy, so a later `git pull` does not change the deploy logic; run the last line again to update it. `status` then prints `LIVE: none (no LIVE file)`, `PIN: none`, `STOP: none`, the last `deployed.log` line, `df` and the size of the site.

```sh
git -C /opt/cms/app pull --ff-only
install -d -o ubuntu -g ubuntu /opt/cms/bin /opt/cms/deploy-state /opt/cms/spa-staging
install -m 755 /opt/cms/app/prod/spa-deploy.sh /opt/cms/bin/spa-deploy.sh
/opt/cms/bin/spa-deploy.sh status
```

**On the laptop: build, pack, upload.** Run step 38 (the build and its guards, which set `INFRA`, `FRONT` and `SHA`), then the first block of step 40 (it sets `SSH_KEY` and `SITE_HOST`). The tarball is written outside both checkouts, so the frontend stays clean for the next step 38. `--no-xattrs` keeps macOS from adding extended-attribute headers, which the server's GNU `tar` warns about once per file; `COPYFILE_DISABLE=1` keeps it from adding `._` files, which the script refuses. The first block prints the tarball's SHA-256; the copy must end with `exit: 0` (if it fails, paste only that number: the error can contain the server address).

```sh
TARBALL="$(mktemp -d)/spa.tar.gz"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$FRONT/dist" -czf "$TARBALL" . && TAR_SUM=$(shasum -a 256 "$TARBALL" | cut -d' ' -f1) && echo "$TAR_SUM"
scp -i "$SSH_KEY" "$TARBALL" "${SITE_HOST}:spa-$SHA.tar.gz"; echo "exit: $?"
```

**Check, then deploy.** `check` prints `LIVE`, `PIN`, `STOP`, the disk, the number of new assets and their names, whether `favicon.svg`, `robots.txt` and `index.html` would change, whether `index.$SHA.html` is already in the history, and whether the live page is saved (if it is not, `deploy` first saves it as `index.unsaved-` followed by the UTC time). It ends with `check: OK` and `exit: 0`. Do not deploy after `check: NOT OK` or any `conflict:` line.

```sh
ssh -i "$SSH_KEY" "$SITE_HOST" /opt/cms/bin/spa-deploy.sh check "spa-$SHA.tar.gz" "$SHA" "$TAR_SUM"; echo "exit: $?"
```

The deploy prints a line per step and ends with `deployed` and the commit, then `exit: 0`. If a check fails, the output ends instead with a `STOP:` line naming it and `exit: 1`; when that check ran after the swap, the new page stays live. Never read a non-zero exit as a finished deploy. Run `status` after every deploy: it must print `STOP: none` and `LIVE:` with the commit. The last line removes the uploaded tarball from the server's home folder.

```sh
ssh -i "$SSH_KEY" "$SITE_HOST" /opt/cms/bin/spa-deploy.sh deploy "spa-$SHA.tar.gz" "$SHA" "$TAR_SUM"; echo "exit: $?"
ssh -i "$SSH_KEY" "$SITE_HOST" /opt/cms/bin/spa-deploy.sh status
ssh -i "$SSH_KEY" "$SITE_HOST" rm -f "spa-$SHA.tar.gz"
```

Then step 42 from the laptop, from `infra/` (`cd "$INFRA"` first, because the block starts with `cd ..`).

**Roll back, unpin, clear a stop.** `rollback` swaps the live page for a history page in one rename, as step 44 does, and writes `PIN` and `LIVE`; it works while `STOP` or `PIN` is set and removes neither, and it appends no `deployed.log` line. Set `BACK` to the build's 7 characters, or to `placeholder` (`ls /opt/cms/index-history` and `deployed.log` list the builds). Then run `status`.

```sh
BACK=f3753b0
ssh -i "$SSH_KEY" "$SITE_HOST" /opt/cms/bin/spa-deploy.sh rollback "$BACK"; echo "exit: $?"
```

After a rollback, step 42 does not fit as written: its second command compares the live page with the laptop's `dist/`, so after a rollback to another build it prints `STOP: the live page names another script`, which is then expected. Run only its first command, `bash prod/outside-check.sh demo.cropcms.com --only spa` from the repository root: it must end with `ALL PASS` for a rolled-back build, and after `rollback placeholder` its `shell`, `asset-js` and `asset-css` rows fail, because the placeholder is not the app. Then compare the live page with the history page, byte for byte (Caddy serves the file as it is). It prints `the live page is index.` followed by `BACK` and `.html`, or a `STOP`.

```sh
test "$(curl -s https://demo.cropcms.com/ | shasum -a 256 | cut -d' ' -f1)" = "$(ssh -i "$SSH_KEY" "$SITE_HOST" sha256sum "/opt/cms/index-history/index.$BACK.html" | cut -d' ' -f1)" && echo "the live page is index.$BACK.html" || echo "STOP: the live page is not index.$BACK.html"
```

`unpin` removes `PIN`, so `deploy` works again without `--override-pin`. Run it only when the next deploy is wanted.

```sh
ssh -i "$SSH_KEY" "$SITE_HOST" /opt/cms/bin/spa-deploy.sh unpin
```

`clear-stop` prints the reason and removes `STOP`. Read the reason with `status` and fix its cause first.

```sh
ssh -i "$SSH_KEY" "$SITE_HOST" /opt/cms/bin/spa-deploy.sh clear-stop
```

### Deploying a later frontend build

About ten commands, no container change. File counts are not compared with a fixed number: (a) and (d) of step 41 are the comparisons.

1. Step 38, in a terminal in `infra/`: the build and its guards. Write down the commit.
2. Step 39 on the server: the loop must print a line (the live page is saved); if it prints nothing, save the page as the step says.
3. Step 40: variables, dry run, then the chained copy (`exit: 0`).
4. Step 41 (a) to (f): (a), then (b), then (c) on the server, (d), (e) and (f).
5. Step 42: `--only spa`, the script-name check and the two `robots.txt` commands. Repeat the first four rows of step 43 once on a laptop, in a private window as in step 43.

To go back to an earlier build, use the block of step 44 with that build's name, then check 41 (e), step 42's first command and the live page's script name against that build's script.

### Stop rules for the frontend deploy

Stop and ask rather than guess when any of these holds:

- `rsync` is missing on the server (step 39): use [the fallback](#if-the-server-has-no-rsync).
- The build block of step 38 prints `STOP` (Node differs, or `FRONT` is not set), the build fails, the checkout of step 38 is not clean or not on `main`, the `grep` guard prints a file name, or the script count is not `1`.
- `df -h /` shows more than 85 percent used (step 39).
- The dry run lists a line with `deleting`, or any `rsync` or `ssh` exit code is not `0`: run no other copy, and paste only the exit code, because the error text names the server address.
- Check 41 (a) prints a line starting with `<` or `>`, check 41 (d) prints any line before `extras check finished` (or does not print that line), or check 41 (e) prints a line.
- The count of unreadable files in step 41 (f) is not `0`, or `docker system df` changed.
- Step 42 does not end with `ALL PASS`, the script name is another one, or the `robots.txt` check prints `STOP`.
- The prune list of step 45 names the script or the stylesheet that the live page loads, or anything you want to keep able to roll back to: delete nothing and read the history folder again.

Paste only public data: exit codes, file counts, sizes, `df` and the hashed file names of the build. Never the server address, the key or the demo credentials.

### If the server has no rsync

Untested: this path was not needed, because the server has `rsync` (the two commands with the `robots.txt` move were run once on scratch folders on the laptop, with local paths in place of `ssh`). Use it also if the laptop's `rsync` misbehaves against the server. The first command streams the build to a new folder (it fails if the folder exists, so remove an old `/opt/cms/site.new` only after reading what is in it); the second block runs on the server and moves the files in the same order as step 40, assets first and `index.html` last (`robots.txt` just before it; a build without that file needs its `mv` taken out, or the chain stops there), each `mv` a rename on one file system. Then go on with step 41. The `mkdir -p` covers the first deploy, where `assets/` does not exist.

```sh
COPYFILE_DISABLE=1 tar -C "$FRONT/dist" -cf - . | ssh -i "$SSH_KEY" "$SITE_HOST" 'mkdir /opt/cms/site.new && tar -C /opt/cms/site.new -xf -'; echo "exit: $?"
```

```sh
mkdir -p /opt/cms/site/assets && cp -a /opt/cms/site.new/assets/. /opt/cms/site/assets/ && mv -f /opt/cms/site.new/favicon.svg /opt/cms/site/ && mv -f /opt/cms/site.new/robots.txt /opt/cms/site/ && mv -f /opt/cms/site.new/index.html /opt/cms/site/ && rm -rf /opt/cms/site.new
```

## Changing the Caddy configuration

Steps 46-52 put a changed `proxy/Caddyfile` into the running `caddy` container. The first change is one line: the proxy sends `Cache-Control: no-cache` for the page and for every other path that is not under `/assets/`, so a browser that comes back after a redeploy asks the server whether the page changed before it reuses its stored copy (an unchanged page answers `304` with no body). Without the header a browser may reuse the stored page for a time it picks from the file's age (heuristic freshness), and `rsync -t` makes that age count from the build time; how long that is in a given browser was not measured. The hashed files under `/assets/` get no header, because their names change with their contents. The API keeps its own headers (`/api/health` sends `Cache-Control: no-store`).

**Status: run on the real server on 2026-10-31 (UTC).** The owner ran steps 47-51 on the server and the "before" block of step 46 on the laptop; an AI assistant ran the laptop checks of step 52 for the owner (public `GET` requests only). Before that, the new Caddyfile had been run on the laptop only, in a throwaway `caddy:2.11.7-alpine` container (plain HTTP on a local port, no `cms`, a copy of a built frontend with the file names of the live build), where `/`, a deep link, `/favicon.svg`, `/favicon.ico` and `/robots.txt` answered with `Cache-Control: no-cache` and the script, the stylesheet, `/assets/nope.js` and the proxy's own 404s answered with none; the new assertions of `proxy/check.sh` had been run as hand-typed copies of its expressions against that container (the script itself drives the dev stack and was not run); the `STOP` and `VALID` lines and the rollback blocks had been run in a scratch clone with a stub `docker`; and the log pattern of step 51 on throwaway Caddy containers with no network, one with an unreachable authority and one on plain HTTP. On the server every step ended as expected: the commit before was `8a57479`, `git pull --ff-only` took the checkout to `fe0afa5`, `caddy validate` printed `VALID`, the recreate made `caddy` healthy, no certificate was obtained, and the page, a deep link and the favicon now send `no-cache` (the numbers are under [What was verified on the server](#what-was-verified-on-the-server)). The run found three things in this text, fixed here: `proxy/check.sh` lies under `proxy/` and is listed by the `git diff --stat` of step 48 next to `proxy/Caddyfile` (Caddy never reads it), a terminal where `PREV` is unset makes step 48 stop (see step 47), and the silence is not "a few seconds" but was not measured (see "How it works"). Not run: the rollback ([the undo section](#if-the-caddy-change-must-be-undone); the backup file remains on the server), and any browser. Not confirmed: how a browser behaves once the page carries `no-cache` (read from the HTTP caching rules, not observed), and a real certificate renewal.

How it works. Caddy reads `/etc/caddy/Caddyfile` only when it starts, and the file is mounted as a single file (`docker-compose.prod.yaml`), so a merge and a `git pull` change nothing that visitors see. Recreating only `caddy` (`--no-deps` leaves `cms` as it is) is the whole rollout. `caddy reload` is not used: on the run the host and the container hashed different files (observed), which means the pull replaced the file with a new inode (inferred), so the container still held the old one when it was hashed and a reload would have read the old text (see [the single-file mount](design-notes.md#traps)). The certificates are in the `cms_caddy_data` volume, which a recreate keeps; never run `down -v`. Between the stop of the old container and the health of the new one nothing can answer on ports 80 and 443; on the run the recreate command, from the first `date` to the second, took 7 s and `--wait` reported the container healthy after 6.5 s. That is only an upper bound for the silence, because the start-up and the health check are inside it; the silent time itself was not measured. The loop of step 50 (a sample about every 1.3 s) saw no failed request, and one request slower than the rest (about 2 s, inferred from a 3 s gap between two lines; the response time was not measured). A sample about every 1.3 s cannot see an outage shorter than that, so "no failed request seen" is not "zero downtime". Steps 46 and 52 are on the laptop, steps 47, 48, 49 and 51 on the server, and step 50 is one server command plus a loop in a second laptop terminal. Use one server terminal for steps 47-51, so that `PREV` stays set from step 47 to step 48.

**Step 46, on the laptop: look before.** Any terminal. It prints the status line and the `Cache-Control` header (if there is one) for the page, a deep link, the favicon, the script the page names, a missing file under `/assets/` and the API. Before the rollout expect `200` and no `cache-control` line for the first five paths, and `cache-control: no-store` for `/api/health`. Write the output down. It sends GET requests: a `HEAD` of the API route is refused.

```sh
JS=$(curl -s https://demo.cropcms.com/ | grep -o '/assets/index-[A-Za-z0-9_-]*\.js')
test -n "$JS" || echo "STOP: the page names no script"
for p in / /library/basil/watering-needs /favicon.svg "$JS" /assets/nope.js /api/health; do
  echo "$p"
  curl -s -o /dev/null -D - "https://demo.cropcms.com$p" | tr -d '\r' | grep -iE '^(HTTP/|cache-control:)'
done
```

**Step 47, on the server: record the commit and keep the current Caddyfile.** Log in as in step 2. The block copies nothing and prints a `STOP` line if the working tree is not clean (the rollback leaves it dirty on purpose, see [the undo section](#if-the-caddy-change-must-be-undone)), if the commit name is not 7 lowercase hexadecimal characters (the letters are listed one by one, because in some locales the range `a-f` also matches capitals), or if a backup of that name already exists with other contents. Otherwise it keeps a copy named for the commit it came from, outside the repository, and prints the 7 characters and then the same hash twice. Write the 7 characters down. After a `STOP`, go no further. `PREV` lives only in the terminal that ran this block: in a terminal where `PREV` is unset step 48 prints its `STOP` line and pulls nothing (it did, on the run, and the guard worked). Running this block again in that terminal is safe **before** the pull: HEAD has not moved, the backup equals `proxy/Caddyfile`, so the block copies it again and prints the same 7 characters (read from the block; on the run it was re-run this way and step 48 then ran). **After** the pull, do not run it: HEAD is then the new commit, no backup has its name, so the block would name the new commit `PREV` and back up the new `proxy/Caddyfile` under that name (read from the block, not run); `PREV` must stay the old commit, because the undo section restores the backup of that name. If the 7 characters it prints differ from the ones written down, the pull has happened: do not go on with that `PREV`, set it again to the ones written down. The extra backup it leaves, named for the new commit, is harmless.

```sh
cd /opt/cms/app
PREV=$(git rev-parse --short=7 HEAD)
DIRTY=$(git status --porcelain)
BACKUP="/opt/cms/Caddyfile.$PREV"
case "$PREV" in
  [0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef]) NAME_OK=yes ;;
  *) NAME_OK=no ;;
esac
if [ -n "$DIRTY" ]; then
  echo "STOP: the working tree is not clean:"; echo "$DIRTY"
elif [ "$NAME_OK" != yes ]; then
  echo "STOP: the commit name is not 7 lowercase hex characters"
elif [ -e "$BACKUP" ] && ! cmp -s "$BACKUP" proxy/Caddyfile; then
  echo "STOP: $BACKUP exists and differs from proxy/Caddyfile"
else
  cp -p proxy/Caddyfile "$BACKUP" && echo "$PREV" && sha256sum proxy/Caddyfile "$BACKUP"
fi
```

**Step 48, on the server: pull, then compare with what the container sees.** The block first checks that `PREV` still holds the 7 characters of step 47 and that the backup of step 47 exists; if not it prints one `STOP` line and does not pull. `git diff --stat` must list `proxy/Caddyfile` and not `docker-compose.prod.yaml` (a changed compose file would be applied to `caddy` by the recreate too: stop and read it first). It may list `proxy/check.sh` as well, as on the run: that file lies under `proxy/` and Caddy never reads it, so a second file there is not a stop. The `grep` must print the `header @shell Cache-Control no-cache` line. Then the host and the container hash the file. Different hashes confirm the trap: the container still holds the old file, and only a recreate mounts the new one. Equal hashes mean the container already sees the new file; Caddy has still loaded the old text, so go on in both cases.

```sh
cd /opt/cms/app
case "$PREV" in
  [0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef][0-9abcdef]) NAME_OK=yes ;;
  *) NAME_OK=no ;;
esac
if [ "$NAME_OK" = yes ] && [ -f "/opt/cms/Caddyfile.$PREV" ]; then
  git pull --ff-only
  git diff --stat "$PREV" HEAD -- proxy docker-compose.prod.yaml
  grep -n 'Cache-Control' proxy/Caddyfile
  sha256sum proxy/Caddyfile
  docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env exec -T caddy sha256sum /etc/caddy/Caddyfile
else
  echo "STOP: PREV is not the 7 characters of step 47, or its backup is missing; do not pull"
fi
```

**Step 49, on the server: validate the new file with the live environment.** A fresh container with no network reads the pulled file, so a typo is found before the live container is touched. The values are those of the live site (the domain and the production authority); the image must be the one `docker-compose.prod.yaml` names, which the first command prints. The second command prints `Valid configuration` and then the line `VALID: go on to step 50`; if it prints `STOP: do not recreate` instead (a configuration error, or `docker run` could not start, for example because the image is missing), do not start step 50: fix the file, or use [the undo section](#if-the-caddy-change-must-be-undone), which puts the backup of step 47 back.

```sh
cd /opt/cms/app
grep 'image: caddy' docker-compose.prod.yaml
docker run --rm --pull never --network none \
  -e SITE_ADDRESS=demo.cropcms.com \
  -e ACME_CA=https://acme-v02.api.letsencrypt.org/directory \
  -v /opt/cms/app/proxy/Caddyfile:/etc/caddy/Caddyfile:ro \
  caddy:2.11.7-alpine caddy validate --config /etc/caddy/Caddyfile \
  && echo "VALID: go on to step 50" \
  || echo "STOP: do not recreate; fix the file, or use the undo section"
```

**Step 50, on the server: recreate `caddy`,** only after the `VALID` line of step 49. To measure the silence, first start this loop in a second laptop terminal (it prints the time and the status code of `/` about once a second, a 1 s sleep plus the request; `000` means no answer) and stop it with Ctrl-C after the server command has finished and the codes are `200` again. Count the `000` lines.

```sh
while true; do printf '%s %s\n' "$(date -u +%H:%M:%S)" "$(curl -s -o /dev/null -m 2 -w '%{http_code}' https://demo.cropcms.com/)"; sleep 1; done
```

On the server, one recreate, with the time before and after. `--wait` returns when the container is healthy; `ps` must then show `caddy` as `healthy`.

```sh
cd /opt/cms/app
date -u +%H:%M:%S
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env up -d --force-recreate --no-deps --wait caddy
date -u +%H:%M:%S
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env ps caddy
```

**Step 51, on the server: certificate and resources after.** The recreated container has a fresh log, so the first command (the form of the reboot check in step 27, run within ten minutes of step 50) counts the lines that say Caddy is obtaining or has obtained a certificate: it must print `0`, since the certificate is in the volume. It counts attempts and not only successes, because a failed or rate-limited attempt logs `obtaining` and never `obtained`, and it still counts against the limits. A renewal logs `renewing` and `renewed` instead and is not counted. The volume list must still include `cms_caddy_data`. Record Caddy's memory, the disk and the memory of the host to compare with step 11 and with the figures under [What was verified on the server](#what-was-verified-on-the-server). Paste only the count and the numbers.

```sh
cd /opt/cms/app
docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env logs --since 10m caddy | grep -ciE 'obtaining|obtained'
docker volume ls | grep caddy
docker stats --no-stream
df -h /
free -m
```

**Step 52, on the laptop, from the repository root: look after.** The first command must end with `ALL PASS`. Its `notAfter` is expected to be `Jan 18 01:52:54 2027 GMT`, as recorded under [What was verified on the server](#what-was-verified-on-the-server); the run showed the same date. A different date with a step 51 count of `0` means Caddy renewed the certificate, which it does inside the renewal window (from about 2026-12-18) and can do at the moment it starts: that is not a stop; write the new date down. A different date with a step 51 count above `0` means a certificate was obtained anew: stop.

```sh
bash prod/outside-check.sh demo.cropcms.com --only tls
```

Then run the block of step 46 again: `cache-control: no-cache` for `/`, `/library/basil/watering-needs` and `/favicon.svg`; no `cache-control` line for the script and for `/assets/nope.js`; `cache-control: no-store` for `/api/health`. Then the front end checks of step 42, which must end `ALL PASS`:

```sh
bash prod/outside-check.sh demo.cropcms.com --only spa
```

In a normal (not private) browser window, a reload after a later deploy should now show the new build; that was not observed here. A copy of the page that a browser stored before the rollout carries no `no-cache`, so the first visit after the rollout may need a hard reload (or a private window) and later visits should not; this is read from the HTTP caching rules, not tested in a browser.

### Stop rules for the Caddy change

Stop and ask rather than guess when any of these holds:

- Step 47 prints a `STOP` line, or the two hashes that step 47 itself prints differ (the host and container hashes of step 48 are expected to differ).
- `git pull --ff-only` fails, `git diff --stat` lists `docker-compose.prod.yaml` (a second file under `proxy/` such as `proxy/check.sh` is not a stop), or the `grep` of step 48 prints nothing.
- Step 49 prints the `STOP` line instead of `VALID`, or the image tag differs from the one in `docker-compose.prod.yaml`: do not start step 50; fix the file, or use [the undo section](#if-the-caddy-change-must-be-undone).
- After step 50, `ps` does not show `caddy` as `healthy`, or the loop is still printing `000` after a minute: use [the rollback](#if-the-caddy-change-must-be-undone), once.
- The count in step 51 is not `0` (any obtaining or obtained line is an attempt, even a failed one), or `cms_caddy_data` is missing from the volume list: do not recreate again and do not touch the volume (never `down -v`); a new certificate counts against the limits under "Switching to the production certificate".
- The block of step 46 after the rollout shows `no-cache` on the script or on `/assets/nope.js`, or does not show it on `/`.

### If the Caddy change must be undone

Use it when a stop rule above says so. Set `PREV` to the 7 characters step 47 printed the first time, the ones written down before the pull (the example value is refused if no backup has that name). The copy writes into the existing file, then the same recreate as step 50 starts the old text. Afterwards run the block of step 46: the first five paths must show no `cache-control` line again.

```sh
cd /opt/cms/app
PREV=0000000
if [ -f "/opt/cms/Caddyfile.$PREV" ]; then
  cp "/opt/cms/Caddyfile.$PREV" /opt/cms/app/proxy/Caddyfile && docker compose -f docker-compose.prod.yaml --env-file /opt/cms/.env up -d --force-recreate --no-deps --wait caddy
else
  echo "STOP: no backup named Caddyfile.$PREV"; ls /opt/cms/Caddyfile.*
fi
```

The working tree now differs from git on that one file, and the repository still says the new text, so any later recreate of `caddy` would apply the new text again until a revert is merged on `main`. When that revert is merged, restore the repository's version of the file before step 47, because step 47 stops on a dirty tree (and a changed file would block the pull of step 48 too), then run steps 47 to 52 as usual. `git checkout -- proxy/Caddyfile` restores the file only; never run `git checkout` with a commit on `/opt/cms/app`, which would detach `HEAD`.

```sh
git -C /opt/cms/app checkout -- proxy/Caddyfile
git -C /opt/cms/app status --porcelain
```

## What was verified on the server

Measured on the real server (1 GiB of RAM, 904 MiB usable, and 1023 MiB of swap) while running the steps of this document, on 2026-10-19 (steps 1-18), 2026-10-20 (steps 19-36) and between 2026-10-23 and 2026-10-26 (steps 38-44; these dates are from the times of the build's files and the owner's notes), and on 2026-11-03, 2026-11-05, 2026-11-08 and 2026-11-12 (steps 38-42 again).

- **Software.** Docker 29.9.1 and Docker Compose v5.6.0.
- **Image build.** 1m13s on the 1 GiB host. The lowest `available` figure was 433 MiB, swap use at most 47 MiB, CPU steal (`st`) at most 4, and the out-of-memory count in `dmesg` 0. The CPU credit balance was 288 before the build and still 288 about a day later (the cap for this size is believed to be 288, unconfirmed).
- **Disk.** The root file system is 8.7 GB. Used: 3.8 GB before the build, 6.8 GB (78 percent) after it, 6.9 GB (79 percent) with the stack up after the first start, and 6.9 GB used with 1.9 GB free (80 percent) 18 hours after the reboot. `docker system df` after the build: images 1.836 GB, build cache 1.837 GB (15 entries) with 1.278 MB reclaimable. Later: 2 images 1.925 GB, 2 containers 1.7 MB, 2 volumes 14.49 kB, build cache 1.837 GB (1.278 MB reclaimable). The budget drawn from this is under [Memory and disk](#memory-and-disk).
- **Memory.** Idle stack right after the start: about 428 MiB used and 475 MiB available, `cms` 102.5 MiB and `caddy` 13 MiB. At the database steps `available` was 514 MiB (swap 91 MiB) before the seed and 517 MiB (swap 98 MiB) after the reindex. After the reboot: 484 MiB available and swap 0. Around the first chat question `available` was 519 MiB before and 392 MiB after (swap 79 to 82 MiB). 18 hours after the reboot (uptime 18 h 8 min): 502 MiB used, 401 MiB available, swap 87 MiB, and in `docker stats` `cms` 191.5 MiB and `caddy` 32.7 MiB with CPU at 0.15 and 0.00 percent.
- **Database.** The migrations ran up to `c5e8a2f41d70` (nine). The 62 documents and 62 chunks were embedded in one call, and the second dry run reported 0 to embed. The published count was 61 and `/api/items` returned 61 documents (one unpublished draft).
- **Certificates.** The staging issuer was `C=US, O=Let's Encrypt, CN=(STAGING) Artificial Amaranth YE1` (challenge `http-01`). The production issuer is `C=US, O=Let's Encrypt, CN=YE2`, issued on 2026-10-20 (challenge `tls-alpn-01`), `notAfter` Jan 18 01:52:54 2027 GMT. Port 80 redirects with status 308. The renewal window starts about 2026-12-18 (from the renewal information in the log); a real renewal has not been seen.
- **From outside.** The strict run of `prod/outside-check.sh` passed all 10 rows (`ALL PASS`) from the usual network. On a phone hotspot the first strict run failed with `curl exit 28`: the script gives each request 10 s, and the hotspot took 2.6 s to connect and 8.3 s to finish the TLS handshake. With `--staging` against the production certificate exactly `issuer` and `trust` fail. Ports 5432, 8000, 8081 and 22 (from a network outside `ssh_cidr`) are closed, and 80 and 443 are open. On the host, `ss` lists `docker-proxy` on 80/tcp, 443/tcp and 443/udp (IPv4 and IPv6), `sshd` and `systemd` on 22, `systemd-resolve`, `chronyd` and `systemd-network`.
- **Recreate and reboot.** Recreating `cms` left the uptime of `caddy` counting (44 to 54 minutes). After the reboot Docker was enabled, `/swapfile` was 1024M, both services were healthy without any command, and no new certificate was requested.
- **The first chat question.** Status 200 in `time_total` 18.149 s, `abstained` null, `truncated` false, 7 documents (`S1` to `S7`). `tokens_used_today` was 4021 afterwards against a budget of 100000, so about 24 such questions a day fit on the shared account. Both provider spend limits were confirmed to be enforced before the paid call. The usage rows of the providers showed under one cent each after it, consistent with the estimate of at most about $0.002 a question; the exact cost is not confirmed.
- **Log hygiene.** Both counts of step 36 were 0.
- **The frontend build (step 38, laptop).** Commit `b857200`, built on 2026-10-23 (from the times of the files in `dist/`). `dist/` held 96 files (`du -sk` 3612), the `grep` for `VITE_`, `127.0.0.1` and `localhost:8000` printed `none`, and there was exactly one `.js` file: the script `index-BfahRFuG.js` and the stylesheet `index-C9vu6WXt.css`. Node v22.11.0 equalled the frontend's `.nvmrc` at that time. The owner's `npm ci` output showed `EBADENGINE` warnings (development tools want Node 22.13 or newer while the laptop had v22.11.0) and "10 vulnerabilities"; neither blocked the build.
- **Before the copy (step 39, server).** `rsync` was `/usr/bin/rsync`; `/opt/cms/site` was `drwxr-xr-x ubuntu ubuntu` and held only the 43-byte `index.html`, saved as `index.placeholder.html`. `df -h /`: 8.7G, 6.9G used, 1.9G available, 80 percent. `du -sk /opt/cms/site`: 8. `docker system df`: images 2 (1.925 GB), containers 2, volumes 2, build cache 15 entries (1.837 GB, 1.278 MB reclaimable). `free -m`: total 904, used 375, free 114, available 528, swap 205 of 1023.
- **The copy (step 40, laptop to server).** The dry run listed 96 file lines, one `.d..t.... ./` and `cd+++++++ assets/`, no `deleting`, and ended `exit: 0`. The first real chain stopped by itself: `assets/` copied (94 files, 3,489,527 bytes) and the second `rsync` failed with the connection closed (exit 255); the key has a passphrase and `ssh-add` had not been run in that terminal, but the cause was not established. `index.html` was not copied, and a public `curl` right after the failure showed the site still serving the placeholder (43 bytes, status 200). After `ssh-add` the same chain ended `exit: 0`. The time the copy took was not recorded.
- **Checks (step 41).** (a) `exit: 0` and `no file differs`. (b) The first attempt stopped on the old checkout guard, because the owner's frontend checkout had moved to another branch (`chore/node-22.23.4`, commit `3ae00d4`) after the build while `dist/` still held the `b857200` build; (a) had shown that the server equalled `dist/`, and the block run without the guard printed `saved as index.b857200.html`. The exact UTC time is in `deployed.log` on the server; it was between 2026-10-25 and 2026-10-26. (c) 96 names in `referenced.txt`. (d) only `extras check finished`. (e) nothing. (f) 96 files, 0 without read permission, `ubuntu:ubuntu 755` for `/opt/cms/site` and `664` for `index.html` (the page kept the placeholder's mode); `df -h /` 8.7G, 7.0G used, 1.8G available, 81 percent; `du -sk /opt/cms/site` 3628; `docker system df` unchanged from step 39. The `ssh` forms of (b) (the earlier form, without the checksum) and (d), and GNU `comm` in (c), (d) and (e), worked.
- **From outside (step 42, `--only spa`).** Four `PASS` rows (`shell` 200 `text/html` with the app root and a module script; `deep-link` 200 and the same page as `/`; `asset-js` 200 `text/javascript` for `/assets/index-BfahRFuG.js`; `asset-css` 200 `text/css` for `/assets/index-C9vu6WXt.css`), `4 passed, 0 failed, 0 skipped`, `ALL PASS`, exit 0, and `the live page names this build's script`. This is the first run of the `spa` rows against the real site, which answered over HTTP/2 (a `curl -sI` after the copy showed `HTTP/2 200`, and the page's title is `Crop CMS`); before it only a stub with HTTP/2-style lowercase header names and CRLF line endings had covered them. After the rollback rehearsal the live page's bytes equalled `dist/index.html` (SHA-256 starting `2593a2cc91d5bf76` for both, 900 bytes).
- **The browser checklist (step 43).** Rows 1 to 5 and 7 passed on a MacBook (Chrome, private window) and an iPhone (Safari), in light and dark, and the dark choice stayed. Row 6 (session expiry), reported by the owner on the MacBook (Chrome, private window): after more than 30 minutes on `/library/basil/optimal-temperature` without a refresh, the Ask tab opened, then the Library tab opened (back to that topic page), and only a page reload gave the login page with "Your session expired. Please log in again." That neither tab calls a route that checks the token is read from the code. The row's text was corrected in step 43. On the iPhone, Safari returned to the login page without the notice after more than 30 minutes in a background tab (not verified why; see the note under step 43).
- **The rollback (step 44).** Rehearsed once, between 2026-10-25 and 2026-10-26: the block printed `live page is now index.placeholder.html`, `curl -s https://demo.cropcms.com/` printed the placeholder line, the `rsync -lt` copy of `index.html` printed `exit: 0`, step 41 (a) printed `exit: 0` and `no file differs`, and the history loop printed `live page is saved as /opt/cms/index-history/index.b857200.html`. The placeholder was served until the copy-back; how long that was was not recorded.
- **The Caddy change (steps 46-52, 2026-10-31).** Before (step 46, laptop): `/`, `/library/basil/watering-needs`, `/favicon.svg`, the script `/assets/index-BfahRFuG.js` and `/assets/nope.js` all `HTTP/2 200` with no `cache-control`; `/api/health` `HTTP/2 200` with `cache-control: no-store`.
  - Step 47: previous commit `8a57479` (of 2026-10-18), backup `/opt/cms/Caddyfile.8a57479`, SHA-256 of `proxy/Caddyfile` and of the backup equal (`efd01e2b06b6ddd56cb7ffb6da43450749c9141284b60dfe2d08405d7e3c4392`). The first run of step 48, in a terminal where `PREV` was unset, printed the `STOP: PREV is not the 7 characters of step 47` line and pulled nothing; step 47 was run again in that terminal and step 48 then ran.
  - Step 48: `git pull --ff-only` took `8a57479..fe0afa5` (9 files changed, 1137 insertions, 45 deletions; no app code and no `docker-compose.prod.yaml`); `git diff --stat PREV HEAD -- proxy docker-compose.prod.yaml` listed `proxy/Caddyfile` (+4) and `proxy/check.sh` (+16) and not the compose file; the `grep` printed line 50, `header @shell Cache-Control no-cache`. The host hash of `proxy/Caddyfile` was `a4c683e5452ffd2c39a118cbf95814b812f432e962bc8a706b82e12f4b9257ec`, and the container, still running, hashed `/etc/caddy/Caddyfile` as `efd01e2b…c4392`, the old file (observed). That means the pull replaced the file with a new inode (inferred), so the container still held the old one when it was hashed.
  - Step 49: `image: caddy:2.11.7-alpine`, `Valid configuration`, `VALID: go on to step 50`, no warnings.
  - Step 50: the loop (laptop) printed a status about every 1.3 s from 08:49:50 to 08:50:47 UTC, every line `200` and no `000`; one gap of 3 s (08:50:26 to 08:50:29) while the others are 1 to 2 s, consistent with one request of about 2 s (inferred from the timestamps; the response time was not measured). On the server `date` printed 08:50:25 before and 08:50:32 after the recreate, `up -d --force-recreate --no-deps --wait caddy` printed `Container cms-caddy-1 Healthy 6.5s`, and `ps caddy` showed `Up 5 seconds (healthy)`, image `caddy:2.11.7-alpine`, ports 80, 443 (tcp and udp) and 2019/tcp.
  - Step 51: the count of `obtaining|obtained` in the log of the last 10 minutes was `0`; the volumes `cms_caddy_config` and `cms_caddy_data` were present; `docker stats --no-stream`: `cms-caddy-1` 18.95 MiB of 904.2 MiB (2.10 percent), CPU 0.01 percent, 8 pids, and `cms-cms-1` 66.98 MiB (7.41 percent), CPU 14.46 percent (one snapshot), 3 pids; `df -h /` 8.7G, 7.0G used, 1.8G available, 81 percent; `free -m` total 904, used 421, free 36, buff/cache 541, available 482, swap 213 of 1023. Caddy was 13 MiB right after a start and 32.7 MiB after 18 h; the lower `cms` figure than the earlier 102.5 MiB and 191.5 MiB has no established cause (`--no-deps` is meant to leave `cms` as it is; its uptime was not recorded).
  - Step 52 (laptop, repository at `fe0afa5`): `--only tls` `ALL PASS` 4/4, issuer Let's Encrypt `YE2`, `notAfter` Jan 18 01:52:54 2027 GMT, the same date as before, so the recreate neither renewed nor obtained a certificate; the block of step 46 again: `/`, `/library/basil/watering-needs` and `/favicon.svg` each `HTTP/2 200` with `cache-control: no-cache`, the script and `/assets/nope.js` `HTTP/2 200` with no `cache-control`, `/api/health` `HTTP/2 200` with `cache-control: no-store`; `--only spa` `ALL PASS` 4/4 (`shell`, `deep-link`, `asset-js` `index-BfahRFuG.js`, `asset-css` `index-C9vu6WXt.css`). The live build was still `b857200` on that day. The rollback was not run.
- **Later frontend builds (redeploy #1 to #4).** Steps 38 to 42 ran four more times and each run is recorded; the four `PASS` rows of step 42 are recorded for redeploy #1, #3 and #4 but not for #2. The owner pasted the outputs of steps 38 to 41 for all four runs and of step 42 for redeploy #2 to #4; the AI assistant ran step 42 itself in redeploy #1 (public requests only). Times are the laptop terminal's clock (redeploy #1 printed them with `date -u`, so they are UTC; the clock of the others is not stated).

  | Redeploy | Date | Build | What the build changed | Step 38: files, `du -sk dist`, script | Step 40 copy | 41 (c) names, (f) files | After: `df`, `du -sk` | Step 42 |
  |---|---|---|---|---|---|---|---|---|
  | #1 | 2026-11-03 | `fe6614b` | frontend PRs #8 to #13: the Node 22.23.4 pin, regenerated API types, the header surface and active underline fix, first impression, failure texts, the wait; the first build with `robots.txt` | 97 files, 3616, `index-BntNfDl2.js` 441.04 kB | 20:36:08 to 20:36:12; 2 files, 533,330 bytes transferred, 541,162 bytes sent | 98, 99 | 81 percent (1.7G free), 4156 | `4 passed, 0 failed, 0 skipped`; `ALL PASS` |
  | #2 | 2026-11-05 | `fcbe455` | frontend PR #14: the tagline moved above the login and sign-up cards, the sources named, the demo hint shortened | 97 files, 3616, `index-B31OJQAp.js` 441.09 kB | 18:00:40 to 18:00:45; 2 files, 533,447 bytes transferred, 541,279 bytes sent | 100, 101 | 81 percent, 4680 | `ALL PASS` |
  | #3 | 2026-11-08 | `f3753b0` | frontend PR #15: login and sign-up front-door copy (new tagline "Ask about growing crops. Answers mostly from journal articles and FAO data.", hint "Demo login? Use the provided credentials." with an `Info` icon, logo gap) | 97 files, 3616, `index-672UGBpb.js` 441.13 kB | 16:44:39 to 16:44:43; 1 file, 441,126 bytes transferred, 448,910 bytes sent | 101, 102 | 81 percent, 5112 | `4 passed, 0 failed, 0 skipped`; `ALL PASS` |
  | #4 | 2026-11-12 | `c7c0028` | frontend PR #16: the tagline breaks after its first sentence and the hint's icon gap is 4px; this build also contains PR #17, merged first, a CI-only change: the frontend's e2e job runs in the Playwright Docker image | 97 files, 3616, `index-DuGOj6Bg.js` 441.15 kB | 22:18:38 to 22:18:42; 1 file, 441,150 bytes transferred, 448,934 bytes sent | 102, 103 | 83 percent, 5544 | `4 passed, 0 failed, 0 skipped`; `ALL PASS` |

  - Same in all four runs (observed): `rsync` was `/usr/bin/rsync` and `/opt/cms/site` was `drwxr-xr-x ubuntu ubuntu` (step 39); step 38 printed `none` and 1 script file; every copy ended `exit: 0`; 41 (a) to (f) and the script-name check of step 42 matched what the steps predict; 41 (b) saved `index.fe6614b.html`, `index.fcbe455.html`, `index.f3753b0.html` and `index.c7c0028.html`.
  - Dry run: #1 had 4 `<f` lines (the page, `robots.txt`, the new script and the new stylesheet), 93 time-only `.f..t` lines and 2 `.d` lines; #2 had 3 `<f` (the page and the two new assets), 94 `.f..t` and 2 `.d`; #3 and #4 each had 2 `<f` (the page and the new script), 95 `.f..t` and 2 `.d`. The page read `<fcst....` in #1 to #3 and `<fc.t....` in #4: in #4 the old and the new script name have the same length and nothing else in the page changed, so its size stayed; in #3 the names also have the same length, but the page's description text changed too, so its size changed. Each ended `exit: 0`.
  - Disk (observed): `docker system df` read images 2 at 1.925GB, containers 2 at 1.7MB, build cache 15 at 1.837GB with 1.278MB reclaimable, at step 39 and at 41 (f) of all four runs; the volumes figure read 14.62 kB every time except 14.61 kB after the copy of redeploy #3 (a 10-byte change, inferred not to come from the deploy). The end of redeploy #3 read 7.0G used, 1.7G available, 81 percent; step 39 of redeploy #4, four days later, read `/dev/root` 8.7G, 7.2G used, 1.5G available, 83 percent. `du -sk /opt/cms/site` (5112) and `docker system df` (images, containers, volumes, build cache) did not change, so the 0.2G is not in those; the rest of the disk (container logs, system logs, packages) was not looked at (not confirmed). The stop rule is above 85 percent.
  - The live `robots.txt` is 24 bytes on the server (`ls -la` in step 39 of redeploy #2 to #4): `User-agent: *` and `Disallow:` with an empty value, which blocks nothing. The frontend's README (its Status table) says `public/robots.txt` blocks nothing and that `index.html` has `noindex`; the live page carried `<meta name="robots" content="noindex" />` when it was fetched in redeploy #1. In all four runs the first command printed `HTTP/2 200`, `content-type: text/plain; charset=utf-8`, `User-agent: *` and `Disallow:`, and the second printed `robots.txt is this build's file`; in redeploy #1 the file also sent `cache-control: no-cache`.
  - Seen by an AI assistant, not by the owner's browser: on 2026-11-12, after redeploy #4, it loaded the public login page read-only with browser automation in Chromium and WebKit at 1280 and 390 px wide. The page names `/assets/index-DuGOj6Bg.js`; the tagline is 2 lines (the first sentence, then the second); the hint is 1 line with a 4px gap between its icon and text and has no `role`.
  - The owner's browser results (step 43) are not reported for redeploy #1 to #4, except one: on the live build `f3753b0` (redeploy #3) the owner looked at the login page in a desktop Chrome private window (from the screenshot the owner sent) and reported that the tagline broke as "Ask about growing crops. Answers" and "mostly from journal articles and FAO data." and that the gap between the `Info` icon and the hint text was too wide. Both were changed in `c7c0028` (redeploy #4).
- **Step 45** was not run; the numbers (`du -sk` 3628 and `df` 81 percent) were below the thresholds that the step names (51200 and 85 percent). After redeploy #4 they were `du -sk` 5544 and `df` 83 percent, still below 51200 and 85 percent, but `df` is 2 points from the stop line.

Not confirmed:

- A real certificate renewal (expected from Caddy's behaviour and the renewal window above).
- The memory burst of several Argon2 hashes on the server (the 325 MiB figure is from a laptop).
- The exact cost of a chat question. The estimate in [the section on chat costs](#what-the-chat-costs-and-what-it-needs-in-memory) comes from listed prices that are unverified since 2026-10-12, and the usage rows showed only "under one cent" for each provider.
- That the server's `rsync` writes each file under a temporary name and renames it, so that `index.html` is never half written (no observation was made).
- The Caddy change of [steps 46-52](#changing-the-caddy-configuration) ran on the server; still not done or not confirmed: the rollback was not run, how a browser behaves once the page carries `no-cache` (no browser was used), and a real certificate renewal (the date did not change on this run). The lower memory of `cms` after the run has no established cause.
- The cause of the disk growth of about 0.2G between the end of redeploy #3 and step 39 of redeploy #4: `du -sk` of the site and `docker system df` did not change, so it is not in those; the rest of the disk (container logs, system logs, packages) was not looked at.
- The browser checklist (step 43) for the builds of redeploy #1 to #4: not reported, except the owner's report on `f3753b0` (the login page in a desktop Chrome private window).
- [The tar fallback](#if-the-server-has-no-rsync) (untested), and step 45, the prune (not run on the server; the rehearsal was on a scratch copy only).
- The cause of the iPhone's login page without the notice after 30 minutes (see the note under step 43).
- The CPU credit cap of 288 for this size.
- How much one rebuild adds to the disk (see the budget under Memory and disk).

## Redeploying

A later build of the frontend is deployed as in [Deploying a later frontend build](#deploying-a-later-frontend-build); it changes no container. A change to `proxy/Caddyfile` reaches visitors only through the recreate of `caddy` in [Changing the Caddy configuration](#changing-the-caddy-configuration). A later release of the backend has to be deployed without losing the certificates kept in the `cms_caddy_data` volume. Measure `df -h /` and `docker system df` before and after the rebuild, as in the disk budget under [Memory and disk](#memory-and-disk).

## If something fails

Server and database problems are listed in the [infra README](../infra/README.md#if-something-fails). For the app, the stop rules above, the tables under "If a database step fails", "If a production-certificate step fails" and "If a step of this section fails" cover each stage.

The one failure the real runs met: a strict run of `prod/outside-check.sh` from a phone hotspot failed with `curl exit 28` (a timeout). The script gives each request 10 seconds, and a slow hotspot can take longer to finish the TLS handshake. Run it again from the usual network; no change on the server is needed.
