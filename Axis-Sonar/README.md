# Axis-Sonar

Local SonarQube analysis and security reports for `../Axis-ERP` (Simon's Axis
code), kept in their own folder so `Axis-ERP` stays an untouched copy of
`main`. Nothing is ever written into `Axis-ERP`'s tracked files.

This folder is tracked in the workspace repo, so it reaches every Mac with a
`git pull`. Kept out of git (see the workspace `.gitignore`): `.env.sonar` (the
token), `Gemfile.lock` (rebuilt on every run) and `reports/`.

## Day to day

```sh
git -C ../Axis-ERP pull          # Simon's latest (never conflicts: nothing here edits it)
bin/sonar up                     # only if the server isn't running (OrbStack must be)
bin/sonar scan                   # gems, tests with coverage, RuboCop, Brakeman, analysis, export
bin/sonar open                   # dashboard: http://localhost:9000/dashboard?id=xzibit-axis
bin/sonar export                 # save the results to reports/sonar.json (scan does this itself)
```

`bin/sonar scan` starts the server first if it isn't running.

From Claude Code (in a session started in `Xzibit_Workspace/`), `/scan-code`
does all of this and reports the results; `/scan-code pull` updates Axis-ERP
first, and `/scan-code --skip-tests` is the quick version.

`bin/sonar scan --skip-tests` reuses the last coverage; `--system` adds the
system tests (needs Chrome). `bin/sonar help` lists everything.

## Results for other tools (`bin/sonar export`)

SonarQube needs the token for every result, and the token stays here. So
`bin/sonar export` (run at the end of every `bin/sonar scan` too) reads the
results with it and saves them to `reports/sonar.json`: the quality gate, the
measures, every open issue with its rule's name, the hotspots to review, the
tests of the last test run and what the last scan scanned. Who wrote each line
(author, assignee) is left out. Tools without the token read that file: the
**SonarQube** page of `../Axis-UI-Testing` (`npm run ui` there) and
`npm run sonar` there. Each export after a new analysis also adds a line to
`reports/sonar-history.jsonl`, for a trend.

The analysis token `bin/sonar setup` makes may send scans but not read
everything: the hotspot list, the past analyses and SonarQube's own history
are refused (HTTP 403), so the export leaves them out and lists them under
`unreadable`. The page still shows the hotspot count, and builds its own trend
from `reports/sonar-history.jsonl`. To read those too, make a **user** token
in SonarQube (My Account, Security, Generate Tokens, type User token) and add
it to `.env.sonar` yourself as `SONAR_READ_TOKEN=...`; the export then reads
with it.

## Security reports

`bin/security` runs free security scanners against Axis-ERP and writes their
reports to `reports/security/<date_time>/`, with a `summary.md` that's also
printed at the end. It doesn't need the SonarQube server, only Docker
(OrbStack) and Axis-ERP's Ruby.

```sh
bin/security scan                # code, gems and secrets: the everyday run, a few minutes
bin/security scan image          # the same plus the Docker image (5 to 10 minutes more)
bin/security summary             # print the latest summary again
open reports/security/latest     # the folder with every report
```

| Command | Tools | What it finds | Reports |
| --- | --- | --- | --- |
| `code` | Brakeman 8.1.1 (Simon's version) and Semgrep CE | Rails security flaws; risky patterns in Ruby, JavaScript, the Dockerfile and GitHub workflows | `brakeman.html`, `brakeman.json`, `semgrep.json`, `semgrep.sarif` |
| `gems` | bundler-audit 0.9.3 and OSV-Scanner | Gems with published vulnerabilities, from the Ruby Advisory Database and the OSV / GitHub databases | `bundler-audit.json`, `osv.json` |
| `secrets` | Gitleaks | Passwords, keys and tokens in any commit on any branch, values redacted | `gitleaks.json` |
| `image` | Docker build, Syft, Grype | Vulnerable Debian packages and gems inside the image Simon's Dockerfile builds | `sbom.cdx.json`, `grype.txt`, `grype.json` |
| `web URL` | ZAP baseline | Missing security headers, cookie flags and similar, from a passive look at a running Axis | `zap.html`, `zap.json` |

`scan` is `code gems secrets`. Commands combine into one run, for example
`bin/security code gems`. Each tool's output is in `<tool>.log` in the run folder.

The **Security scans** page of `../Axis-UI-Testing` (`npm run ui` there) starts
the same scans (never `web`) and shows what every run found, read from
`reports/security/` in place; `npm run security` there prints it in Terminal.

**How the scans are kept safe**

- The scanners never see Axis-ERP itself. Each run takes a snapshot of the
  committed code (`git archive HEAD`, so no `.env`, keys, `log/` or `tmp/`).
  Gitleaks reads only `.git`, mounted read-only, with no network.
- Every scanner image is pinned by digest in `bin/security`. The containers
  run as you, with all Linux capabilities dropped, and get no secrets.
- No Axis code leaves the Mac. The network is used only to download Semgrep's
  rules (metrics off) and the vulnerability databases; OSV-Scanner and Grype
  then check the gems and packages locally.
- Gitleaks findings are redacted, but they still show where a secret was
  committed. Keep `reports/` on this Mac (it's git-ignored) and don't paste
  `gitleaks.json` anywhere.
- Trivy is not used: its March 2026 releases were reported compromised in a
  supply-chain attack. Syft and Grype do the same job.

**The web scan (`bin/security web`)**

- Only `axis-dev.xzibit.com.au`, or a local Axis on `localhost`. Production
  (`axis.xzibit.com.au`) is refused, and so is any other host.
- Only once Simon has agreed. For axis-dev it asks you to confirm that, so it
  runs only in your own terminal, not through Claude.
- Passive and gentle: a 2-thread crawl of at most 2 minutes that follows links
  only, then ZAP's passive checks on what came back. No form is filled in or
  submitted, so no sign-in attempts and no password-reset emails. It isn't
  logged in, so it sees the sign-in page and public routes only.
- ZAP's image is 3.6 GB and downloads on the first run.

**Upkeep**

- `bin/security pull` downloads the pinned images (all but ZAP's), on a new Mac
  or before going offline.
- To upgrade a scanner: `docker pull <name>:<new tag>`, then
  `docker inspect --format '{{index .RepoDigests 0}}' <name>:<new tag>`, and
  paste the new tag and digest into `bin/security`.
- Brakeman and bundler-audit come from Axis-ERP's own lock, so they move
  when Simon updates them.
- `bin/security image` leaves the built image `axis-erp-security-scan` behind
  so the next build is quicker. `docker image rm axis-erp-security-scan` removes it.
- The vulnerability databases are cached in `reports/security/.cache/`.

## What's here

| File | What it does |
| --- | --- |
| `bin/sonar` | Every SonarQube command. Runs Ruby inside `Axis-ERP`, with this folder's Gemfile |
| `bin/security` | Every security report command, and the pinned scanner images |
| `security_summary.rb` | Turns one security run's reports into its `summary.md` |
| `sonar_export.rb` | `bin/sonar export`: SonarQube's results into `reports/sonar.json` and `reports/sonar-history.jsonl` |
| `compose.yml` | The server: SonarQube Community Build plus its own Postgres, on 127.0.0.1 only |
| `sonar-project.properties` | What's analysed, excluded, and left out of coverage (paths relative to `Axis-ERP`) |
| `Gemfile` | `Axis-ERP`'s Gemfile plus SimpleCov |
| `Gemfile.lock` | Copy of `Axis-ERP`'s lock, refreshed on every run, plus SimpleCov |
| `coverage.rb` | Starts SimpleCov before Rails, instead of editing `test_helper.rb` |
| `.env.sonar` | `SONAR_HOST_URL`, the analysis token and optionally `SONAR_READ_TOKEN`. Owner-only, never share |
| `reports/` | Output of each run: `coverage/` (open `coverage/index.html`), `rubocop.json`, `brakeman.json`, `tests.log` (the last test run's output), `sonar-scan.txt` (what the last scan scanned), `sonar.json` and `sonar-history.jsonl` (`bin/sonar export`), scanner work files, and `security/` (one folder per `bin/security` run) |

## How it leaves Axis-ERP alone

- **Gems:** `Axis-ERP`'s lock doesn't list this Mac's platform, so using its
  own Gemfile could make Bundler rewrite `Gemfile.lock`. Every Ruby command
  runs with `BUNDLE_GEMFILE` pointing here instead, and the lock here starts as
  a copy of `Axis-ERP`'s, so the gem versions are exactly `main`'s.
- **Coverage:** the tests run as `ruby -rbundler/setup -r coverage.rb bin/rails test`,
  so SimpleCov starts before the app loads, with no edit to `test_helper.rb`.
- **Output:** reports go to `reports/` here. The test run's own `log/` and
  `tmp/` files in `Axis-ERP` are ones its `.gitignore` already ignores.
- **Analysis:** the scanner reads the settings file here and treats `Axis-ERP`
  as the project root, so file paths and git blame are the real ones.

`AXIS_DIR=/path/to/another/checkout bin/sonar scan` analyses a different copy.

## Server and history

The compose project is `axis-sonarqube`, the same name the old
`Vendor/LaunchAssembly/Axis` copy used, so it's the same server with every
earlier analysis. The history lives in Docker volumes, not in any folder, so
deleting the old copies of the code doesn't lose it. Project key `xzibit-axis`,
quality gate "Sonar way" (judges code changed in the last 30 days).

- `bin/sonar down` stops it, keeping everything. `bin/sonar logs` follows its log.
- Starting over (deletes every analysis and the admin password):
  `docker compose -f compose.yml down -v`, delete `.env.sonar`, then
  `bin/sonar up` and `bin/sonar setup`.
- Upgrading: back up first
  (`docker compose -f compose.yml exec -T db pg_dump -U sonar sonar > reports/backups/sonarqube-<version>.sql`,
  git-ignored), then change the pinned `sonarqube:` tag in `compose.yml` and run
  `bin/sonar up`. If it stops at `DB_MIGRATION_NEEDED`, start the migration with
  `curl -X POST http://localhost:9000/api/system/migrate_db`. A migrated database
  can't be opened by the older version again: going back means restoring the backup.
- **Stay on 26.9 for now.** From 26.11 the Community Build no longer includes the
  Ruby analyzer ([release notes](https://docs.sonarsource.com/sonarqube-community-build/server-update-and-maintenance/release-notes)),
  so most of Axis goes unanalysed, RuboCop and coverage aren't imported, and the
  Ruby issues close on the next scan. Ruby is now a community plugin from GitHub,
  not vetted here. Tried on 1 Dec 2026 and rolled back from the backup. The
  "latest Community Build" banner is turned off (`SONAR_UPDATECENTER_ACTIVATE:
  "false"` in `compose.yml`); remove that line to see new versions again.

## On another Mac (the Mac mini)

This folder comes with the workspace repo, but the server and its history
don't: they live in Docker on the Mac that ran `bin/sonar up`. A second Mac
gets its own server, with its own history, set up once:

```sh
git -C ~/_Work/Xzibit/40_Code/Xzibit_Workspace pull
brew install sonar-scanner                          # and OrbStack, if it isn't there
rbenv install -s $(cat ../Axis-ERP/.ruby-version)   # run from Axis-Sonar/
bin/sonar up                                        # first boot takes a few minutes
bin/sonar setup                                     # new admin password, project, token -> .env.sonar
bin/sonar scan                                      # or /scan-code in Claude
```

`bin/sonar setup` asks for passwords, so run it in your own terminal, not
through Claude.

## Troubleshooting

- **`rbenv: version ... is not installed`**: Simon moved Ruby.
  `rbenv install -s $(cat ../Axis-ERP/.ruby-version)`, then scan again.
- **`401` from the scanner**: the token in `.env.sonar` was revoked or is for
  another server. `bin/sonar setup` makes a new one.
- **PDF tests fail with `Errno::ENOENT` in `Pdfs::ChromeRenderer`**: no
  Chrome found on this Mac. **`uninitialized constant Vips::Image`**:
  `brew install vips`. Either way coverage is still counted from the other tests.
- **"Invalid character encountered in ... emails/ingestor.rb"**: that file
  holds a U+FFFD character on purpose. Harmless.
- **"External issues were imported with a deprecated format"**: Brakeman's
  Sonar format. Still imported; nothing to do.
